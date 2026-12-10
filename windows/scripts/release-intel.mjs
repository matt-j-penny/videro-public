#!/usr/bin/env node
// Usage: node windows/scripts/release-intel.mjs [--dry-run]
// Builds the Tauri editor for Intel Macs at the Mac app's version and uploads it to R2 beside the Mac release, as
// videro/Videro-Intel-<version>-<build>.zip plus the stable link videro/Videro-Intel.zip. Run it after
// scripts/release.sh from the same clean HEAD. Needs Xcode, Rust with the x86_64-apple-darwin target, nasm, pkg-config and git.
// --dry-run builds and checks the app without uploading.
import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { r2Folder, readReleaseEnv } from './release-windows.mjs';

const PREFIX = 'videro';

function fail(message) {
  console.error(`!! ${message}`);
  process.exit(1);
}

const run = (command, args, options = {}) => execFileSync(command, args, { stdio: 'inherit', ...options });
const read = (command, args) => execFileSync(command, args, { encoding: 'utf8' }).trim();

const dryRun = process.argv.includes('--dry-run');
const windowsDir = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const root = resolve(windowsDir, '..');
const plist = join(root, 'Sources/Videro/Resources/Info.plist');
const version = read('plutil', ['-extract', 'CFBundleShortVersionString', 'raw', plist]);
const build = read('plutil', ['-extract', 'CFBundleVersion', 'raw', plist]);
const minimumSystem = read('plutil', ['-extract', 'LSMinimumSystemVersion', 'raw', plist]);
const archiveName = `Videro-Intel-${version}-${build}.zip`;

// GPLv3: the source archive release.sh published from HEAD must be what this was built from.
if (!dryRun && read('git', ['-C', root, 'status', '--porcelain'])) fail('commit or stash every change first');
for (const tool of ['nasm', 'pkg-config', 'git']) {
  try { read('which', [tool]); } catch { fail(`${tool} is needed to build FFmpeg; brew install ${tool}`); }
}
if (!read('rustup', ['target', 'list', '--installed']).split('\n').includes('x86_64-apple-darwin')) {
  fail('run rustup target add x86_64-apple-darwin first');
}
if (!existsSync(join(windowsDir, 'node_modules/.bin/tauri'))) fail('run npm install in windows/ first');

const env = dryRun ? null : readReleaseEnv(root);
if (env) {
  const status = (await fetch(`${env.R2_PUBLIC_BASE_URL}/${PREFIX}/${archiveName}`, { method: 'HEAD' })).status;
  if (status === 200) fail(`${archiveName} is already published; bump CFBundleVersion`);
}

console.log('==> Building videro-engine for x86_64');
run('swift', ['build', '-c', 'release', '--arch', 'x86_64', '--package-path', join(windowsDir, 'engine')]);

console.log('==> Building FFmpeg for x86_64');
const ffmpeg = execFileSync(join(windowsDir, 'scripts/build-ffmpeg-mac.sh'), ['x86_64', minimumSystem],
  { encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'] }).trim();

console.log(`==> Building Videro ${version} for Intel Macs`);
const override = JSON.stringify({ version, bundle: { macOS: { minimumSystemVersion: minimumSystem } } });
const { FFMPEG_DIR, PKG_CONFIG_PATH, ...buildEnv } = process.env;
run(join(windowsDir, 'node_modules/.bin/tauri'), [
  'build', '--target', 'x86_64-apple-darwin', '--features', 'static-ffmpeg',
  '--config', 'src-tauri/tauri.intel.conf.json', '--config', override,
], { cwd: windowsDir, env: { ...buildEnv, PKG_CONFIG_LIBDIR: join(ffmpeg, 'lib/pkgconfig'), PKG_CONFIG_ALLOW_CROSS: '1' } });

const app = join(windowsDir, 'src-tauri/target/x86_64-apple-darwin/release/bundle/macos/Videro.app');
const executable = read('plutil', ['-extract', 'CFBundleExecutable', 'raw', join(app, 'Contents/Info.plist')]);
for (const binary of [executable, 'videro-engine']) {
  const path = join(app, 'Contents/MacOS', binary);
  const archs = read('lipo', ['-archs', path]);
  if (archs !== 'x86_64') fail(`${binary} is built for ${archs}, not x86_64`);
  const external = read('otool', ['-L', path]).split('\n').slice(1).map((line) => line.trim().split(' ')[0])
    .filter((lib) => !lib.startsWith('/System/') && !lib.startsWith('/usr/lib/'));
  if (external.length) fail(`${binary} links libraries a user's Mac won't have: ${external.join(', ')}`);
}

const staging = mkdtempSync(join(tmpdir(), 'videro-intel-release-'));
try {
  const archive = join(staging, archiveName);
  console.log(`==> Archiving ${archiveName}`);
  run('ditto', ['-c', '-k', '--sequesterRsrc', '--keepParent', app, archive]);

  if (dryRun) {
    console.log(`==> Dry run: ${archiveName} (${statSync(archive).size} bytes) built and checked; nothing uploaded`);
  } else {
    const { upload, copy } = r2Folder(env, PREFIX);
    console.log(`==> Uploading ${archiveName}`);
    upload(archive, 'application/zip', 'public, max-age=31536000, immutable');
    copy(archiveName, 'Videro-Intel.zip', 'application/zip', 'no-cache');
    console.log(`==> Published Videro ${version} (${build}) for Intel Macs: ${env.R2_PUBLIC_BASE_URL}/${PREFIX}/Videro-Intel.zip`);
  }
} finally {
  rmSync(staging, { recursive: true, force: true });
}
