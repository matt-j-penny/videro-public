#!/usr/bin/env node
// Usage: node windows/scripts/release-windows.mjs <Videro_<version>_x64-setup.exe> [--notes "<text>"] [--dry-run]
// Publishes an NSIS installer built on Windows for the in-app updater: signs it with the updater key in the login
// Keychain, writes latest.json and uploads the installer, then latest.json, to R2 under videro/windows/.
// Runs on the Mac that holds the key and .env.release. Bump "version" in windows/src-tauri/tauri.conf.json first;
// installs only update to a newer version. --dry-run signs and prints latest.json without uploading.
import { execFileSync } from 'node:child_process';
import { createHash, createPublicKey, verify } from 'node:crypto';
import { copyFileSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const KEYCHAIN_SERVICE = 'videro-windows-updater';
const KEYCHAIN_ACCOUNT = 'videro';
const PREFIX = 'videro/windows';
const ED25519_SPKI_PREFIX = Buffer.from('302a300506032b6570032100', 'hex');

export function parseVersion(version) {
  const match = /^(\d+)\.(\d+)\.(\d+)$/.exec(version ?? '');
  if (!match) throw new Error(`"${version}" is not a MAJOR.MINOR.PATCH version`);
  return match.slice(1).map(Number);
}

export function isNewer(candidate, published) {
  const [a, b] = [parseVersion(candidate), parseVersion(published)];
  const index = a.findIndex((part, i) => part !== b[i]);
  return index >= 0 && a[index] > b[index];
}

export function installerName(version) {
  return `Videro_${version}_x64-setup.exe`;
}

export function latestJson({ version, notes, pubDate, url, signature }) {
  return {
    version,
    notes,
    pub_date: pubDate.toISOString().replace(/\.\d{3}Z$/, 'Z'),
    platforms: { 'windows-x86_64': { signature, url } },
  };
}

export function parseEnv(text) {
  const values = {};
  for (const line of text.split(/\r?\n/)) {
    const match = /^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/.exec(line);
    if (match) values[match[1]] = match[2].replace(/^(['"])(.*)\1$/, '$2');
  }
  return values;
}

/// The R2 credentials and public URL from `.env.release` at the repository root.
export function readReleaseEnv(root) {
  const env = parseEnv(readFileSync(join(root, '.env.release'), 'utf8'));
  for (const key of ['R2_ACCOUNT_ID', 'R2_ACCESS_KEY_ID', 'R2_SECRET_ACCESS_KEY', 'R2_BUCKET', 'R2_PUBLIC_BASE_URL']) {
    if (!env[key]) throw new Error(`${key} is missing from .env.release`);
  }
  return env;
}

/// Uploads into, and copies within, one folder of the release bucket.
export function r2Folder(env, prefix) {
  const folder = `https://${env.R2_ACCOUNT_ID}.r2.cloudflarestorage.com/${env.R2_BUCKET}/${prefix}`;
  const auth = ['--aws-sigv4', 'aws:amz:auto:s3', '--user', `${env.R2_ACCESS_KEY_ID}:${env.R2_SECRET_ACCESS_KEY}`];
  const headers = (contentType, cacheControl) => ['-H', `Content-Type: ${contentType}`, '-H', `Cache-Control: ${cacheControl}`];
  return {
    upload: (file, contentType, cacheControl) => execFileSync('curl', [
      '-sSf', ...auth, ...headers(contentType, cacheControl), '-T', file, `${folder}/${basename(file)}`,
    ], { stdio: 'inherit' }),
    copy: (from, to, contentType, cacheControl) => execFileSync('curl', [
      '-sSf', '-X', 'PUT', ...auth, ...headers(contentType, cacheControl),
      '-H', `x-amz-copy-source: /${env.R2_BUCKET}/${prefix}/${from}`, '-H', 'x-amz-metadata-directive: REPLACE',
      `${folder}/${to}`,
    ], { stdio: ['ignore', 'ignore', 'inherit'] }),
  };
}

/// Minisign data as Tauri writes it: base64 of "untrusted comment: …\n<base64 payload>\n…"; returns each payload line.
function minisignPayloads(encoded) {
  return Buffer.from(encoded.trim(), 'base64').toString('utf8').split('\n')
    .filter((line) => line && !line.includes('comment:')).map((line) => Buffer.from(line, 'base64'));
}

/// Checks the signature against the app's public key, so a mismatched key never reaches installed copies.
export function verifySignature(file, signature, pubkey) {
  const [key] = minisignPayloads(pubkey);
  const [sig] = minisignPayloads(signature);
  if (key.length !== 42 || sig.length !== 74) throw new Error('unreadable public key or signature');
  if (!key.subarray(2, 10).equals(sig.subarray(2, 10))) {
    throw new Error('the Keychain key is not the one whose public key is in tauri.conf.json');
  }
  const algorithm = sig.subarray(0, 2).toString();
  const message = algorithm === 'ED' ? createHash('blake2b512').update(readFileSync(file)).digest() : readFileSync(file);
  const publicKey = createPublicKey({ key: Buffer.concat([ED25519_SPKI_PREFIX, key.subarray(10)]), format: 'der', type: 'spki' });
  if (!verify(null, message, publicKey, sig.subarray(10))) throw new Error('the installer signature does not verify');
}

async function publishedVersion(endpoint) {
  const response = await fetch(endpoint, { cache: 'no-store' });
  if (response.status === 404 || response.status === 403) return null;
  if (!response.ok) throw new Error(`reading ${endpoint} failed with HTTP ${response.status}`);
  return (await response.json()).version;
}

function fail(message) {
  console.error(`!! ${message}`);
  process.exit(1);
}

function parseArgs(argv) {
  const args = { installer: null, notes: null, dryRun: false };
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--dry-run') args.dryRun = true;
    else if (argv[i] === '--notes') args.notes = argv[++i] ?? fail('--notes needs text');
    else if (!args.installer) args.installer = resolve(argv[i]);
    else fail(`unexpected argument ${argv[i]}`);
  }
  if (!args.installer) fail('usage: release-windows.mjs <Videro_<version>_x64-setup.exe> [--notes "<text>"] [--dry-run]');
  return args;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const windowsDir = resolve(dirname(fileURLToPath(import.meta.url)), '..');
  const root = resolve(windowsDir, '..');
  const config = JSON.parse(readFileSync(join(windowsDir, 'src-tauri/tauri.conf.json'), 'utf8'));
  const { version } = config;
  const [endpoint] = config.plugins.updater.endpoints;
  const publicFolder = endpoint.replace(/\/latest\.json$/, '');
  const name = installerName(version);

  if (!existsSync(args.installer)) fail(`${args.installer} does not exist`);
  if (basename(args.installer) !== name) fail(`expected ${name} for version ${version}, got ${basename(args.installer)}`);
  const tauri = join(windowsDir, 'node_modules/.bin/tauri');
  if (!existsSync(tauri)) fail('run npm install in windows/ first; signing uses the Tauri CLI');

  const published = await publishedVersion(endpoint);
  if (published && !isNewer(version, published)) {
    fail(`version ${version} is not newer than published ${published}; bump "version" in tauri.conf.json`);
  }

  const staging = mkdtempSync(join(tmpdir(), 'videro-windows-release-'));
  try {
    const installer = join(staging, name);
    copyFileSync(args.installer, installer);

    console.log(`==> Signing ${name}`);
    const privateKey = execFileSync('security', ['find-generic-password', '-s', KEYCHAIN_SERVICE, '-a', KEYCHAIN_ACCOUNT, '-w'],
      { encoding: 'utf8' }).trim();
    execFileSync(tauri, ['signer', 'sign', installer], {
      env: { ...process.env, TAURI_SIGNING_PRIVATE_KEY: privateKey, TAURI_SIGNING_PRIVATE_KEY_PASSWORD: '' },
      stdio: ['ignore', 'ignore', 'inherit'],
    });
    const signature = readFileSync(`${installer}.sig`, 'utf8').trim();
    verifySignature(installer, signature, config.plugins.updater.pubkey);

    const manifest = latestJson({
      version, notes: args.notes ?? `Videro ${version}`, pubDate: new Date(), url: `${publicFolder}/${name}`, signature,
    });
    const manifestPath = join(staging, 'latest.json');
    writeFileSync(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`);

    if (args.dryRun) {
      console.log(readFileSync(manifestPath, 'utf8'));
      console.log(`==> Dry run: Videro ${version} signed and verified; nothing uploaded`);
      return;
    }

    const env = readReleaseEnv(root);
    if (`${env.R2_PUBLIC_BASE_URL}/${PREFIX}` !== publicFolder) {
      throw new Error(`the updater endpoint is ${endpoint} but releases publish to ${env.R2_PUBLIC_BASE_URL}/${PREFIX}/latest.json`);
    }
    const { upload } = r2Folder(env, PREFIX);

    // The installer goes up first so latest.json never points at a missing file.
    console.log(`==> Uploading ${name}`);
    upload(installer, 'application/octet-stream', 'public, max-age=31536000, immutable');
    console.log('==> Uploading latest.json');
    upload(manifestPath, 'application/json', 'no-cache');
    console.log(`==> Published Videro for Windows ${version}: ${endpoint}`);
  } finally {
    rmSync(staging, { recursive: true, force: true });
  }
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch((error) => fail(error.message));
}
