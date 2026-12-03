import { createHash, generateKeyPairSync, randomBytes, sign } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { installerName, isNewer, latestJson, parseEnv, parseVersion, verifySignature } from './release-windows.mjs';

for (const [candidate, published, expected] of [
  ['0.2.0', '0.1.0', true],
  ['0.1.1', '0.1.0', true],
  ['1.0.0', '0.9.9', true],
  ['0.10.0', '0.9.0', true],
  ['0.1.0', '0.1.0', false],
  ['0.1.0', '0.2.0', false],
  ['0.9.9', '1.0.0', false],
]) {
  test(`${candidate} is ${expected ? '' : 'not '}newer than ${published}`, () => {
    assert.equal(isNewer(candidate, published), expected);
  });
}

for (const version of ['0.1', 'v0.1.0', '0.1.0-beta.1', '', undefined]) {
  test(`rejects version ${JSON.stringify(version)}`, () => {
    assert.throws(() => parseVersion(version));
  });
}

test('latest.json names the installer and signature for windows-x86_64', () => {
  const manifest = latestJson({
    version: '0.2.0', notes: 'Fixes', pubDate: new Date(Date.UTC(2026, 11, 2, 9, 30, 0, 123)),
    url: `https://example.test/videro/windows/${installerName('0.2.0')}`, signature: 'c2ln',
  });
  assert.deepEqual(manifest, {
    version: '0.2.0',
    notes: 'Fixes',
    pub_date: '2026-12-02T09:30:00Z',
    platforms: { 'windows-x86_64': { signature: 'c2ln', url: 'https://example.test/videro/windows/Videro_0.2.0_x64-setup.exe' } },
  });
});

test('reads .env.release values with or without quotes and export', () => {
  assert.deepEqual(parseEnv('# comment\nR2_BUCKET=media\nexport R2_ACCOUNT_ID="abc"\nR2_PUBLIC_BASE_URL=\'https://x.test\'\n\n'), {
    R2_BUCKET: 'media', R2_ACCOUNT_ID: 'abc', R2_PUBLIC_BASE_URL: 'https://x.test',
  });
});

function minisign(comment, payloads) {
  const lines = payloads.map(([label, bytes]) => (label ? `${label}\n` : '') + Buffer.from(bytes).toString('base64'));
  return Buffer.from(`untrusted comment: ${comment}\n${lines.join('\n')}\n`).toString('base64');
}

function signedFixture(signingKeyId) {
  const dir = mkdtempSync(join(tmpdir(), 'videro-release-test-'));
  const file = join(dir, 'installer.exe');
  writeFileSync(file, randomBytes(1024));
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  const raw = Buffer.from(publicKey.export({ format: 'jwk' }).x, 'base64url');
  const keyId = randomBytes(8);
  const pubkey = minisign('public key', [[null, Buffer.concat([Buffer.from('Ed'), keyId, raw])]]);
  const digest = createHash('blake2b512').update(readFileSync(file)).digest();
  const signatureBytes = sign(null, digest, privateKey);
  const signature = minisign('signature', [
    [null, Buffer.concat([Buffer.from('ED'), signingKeyId ?? keyId, signatureBytes])],
    ['trusted comment: file:installer.exe', randomBytes(64)],
  ]);
  return { dir, file, pubkey, signature };
}

test('accepts a signature made with the configured key', () => {
  const { dir, file, pubkey, signature } = signedFixture();
  try {
    assert.doesNotThrow(() => verifySignature(file, signature, pubkey));
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('refuses a signature from a different key', () => {
  const { dir, file, pubkey, signature } = signedFixture(randomBytes(8));
  try {
    assert.throws(() => verifySignature(file, signature, pubkey), /Keychain key/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('refuses a signature over different bytes', () => {
  const { dir, file, pubkey, signature } = signedFixture();
  try {
    writeFileSync(file, randomBytes(1024));
    assert.throws(() => verifySignature(file, signature, pubkey), /does not verify/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
