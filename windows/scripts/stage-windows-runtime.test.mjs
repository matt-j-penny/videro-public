import { existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { peImports, stage, systemDllTest, verify } from './stage-windows-runtime.mjs';

/** A minimal PE32+ image whose one section holds the import and delay-import tables. */
function pe(imports, delayed = []) {
  const buffer = Buffer.alloc(0x400);
  buffer.write('MZ', 0, 'latin1');
  buffer.writeUInt32LE(0x40, 0x3c);
  buffer.write('PE\0\0', 0x40, 'latin1');
  buffer.writeUInt16LE(1, 0x46);
  buffer.writeUInt16LE(240, 0x54);
  buffer.writeUInt16LE(0x20b, 0x58);
  buffer.writeUInt32LE(16, 0x58 + 108);
  for (const [field, value] of [[8, 0x200], [12, 0x1000], [16, 0x200], [20, 0x200]]) buffer.writeUInt32LE(value, 0x148 + field);
  const delayTable = 20 * (imports.length + 1);
  let name = delayTable + 32 * (delayed.length + 1);
  const put = (descriptor, field, dll) => {
    buffer.writeUInt32LE(0x1000 + name, 0x200 + descriptor + field);
    buffer.write(`${dll}\0`, 0x200 + name, 'latin1');
    name += dll.length + 1;
  };
  imports.forEach((dll, i) => put(i * 20, 12, dll));
  delayed.forEach((dll, i) => put(delayTable + i * 32, 4, dll));
  buffer.writeUInt32LE(0x1000, 0xc8 + 8);
  if (delayed.length) buffer.writeUInt32LE(0x1000 + delayTable, 0xc8 + 13 * 8);
  return buffer;
}

function fixture(t, files) {
  const root = mkdtempSync(join(tmpdir(), 'videro-stage-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  for (const [file, imports] of Object.entries(files)) {
    mkdirSync(join(root, file, '..'), { recursive: true });
    writeFileSync(join(root, file), pe(imports));
  }
  return root;
}

function toolchain(t, extra = {}) {
  const root = fixture(t, {
    'System32/KERNEL32.dll': [], 'System32/vcruntime140.dll': [], 'System32/ucrtbase.dll': [],
    'swift/swiftCore.dll': ['KERNEL32.dll', 'VCRUNTIME140.dll', 'api-ms-win-crt-heap-l1-1-0.dll'],
    'swift/Foundation.dll': ['swiftCore.dll'],
    'swift/swiftUnused.dll': [],
    'ffmpeg/bin/avcodec-62.dll': ['avutil-60.dll', 'KERNEL32.dll'],
    'ffmpeg/bin/avutil-60.dll': ['ucrtbase.dll'],
    'vc/vcruntime140.dll': ['KERNEL32.dll'],
    'vc/msvcp140.dll': ['VCRUNTIME140.dll'],
    'engine/videro-engine.exe': ['Foundation.dll', 'swiftCore.dll', 'KERNEL32.dll'],
    ...extra,
  });
  writeFileSync(join(root, 'ffmpeg/bin/ffmpeg.exe'), pe(['avcodec-62.dll']));
  return {
    root,
    options: {
      engine: join(root, 'engine/videro-engine.exe'), ffmpegBin: join(root, 'ffmpeg/bin'), swiftRuntime: join(root, 'swift'),
      vcRedist: join(root, 'vc'), isSystem: systemDllTest(join(root, 'System32')), out: join(root, 'runtime'),
    },
  };
}

test('reads imported and delay-loaded DLL names', () => {
  assert.deepEqual(peImports(pe(['KERNEL32.dll', 'swiftCore.dll'], ['avcodec-62.dll'])), ['KERNEL32.dll', 'swiftCore.dll', 'avcodec-62.dll']);
});

test('refuses a file that is not a PE image', () => {
  assert.throws(() => peImports(Buffer.alloc(0x100)), /not a PE image/);
});

test('stages FFmpeg and what the engine loads, with the VC++ runtime from the redistributable', (t) => {
  const { root, options } = toolchain(t);
  stage(options);
  assert.deepEqual(readdirSync(options.out).sort(), ['Foundation.dll', 'avcodec-62.dll', 'avutil-60.dll', 'swiftCore.dll', 'vcruntime140.dll']);
  const files = stage({ ...options, dryRun: true });
  assert.ok(files.includes(join(root, 'vc/vcruntime140.dll')));
});

test('a dry run stages nothing', (t) => {
  const { options } = toolchain(t);
  stage({ ...options, dryRun: true });
  assert.equal(existsSync(options.out), false);
});

test('refuses to stage when a DLL the engine loads is nowhere to be found', (t) => {
  const { options } = toolchain(t, { 'swift/Foundation.dll': ['swiftCore.dll', 'FoundationICU.dll'] });
  assert.throws(() => stage(options), /FoundationICU\.dll \(imported by Foundation\.dll\)/);
  assert.equal(existsSync(options.out), false);
});

test('verify fails when videro.exe loads a DLL that is not staged', (t) => {
  const { root, options } = toolchain(t, { 'release/videro.exe': ['avcodec-62.dll', 'WebView2Loader.dll'] });
  stage(options);
  const check = (executables) => verify({ executables, runtime: options.out, isSystem: options.isSystem });
  assert.throws(() => check([join(root, 'release/videro.exe')]), /WebView2Loader\.dll \(imported by videro\.exe\)/);
  writeFileSync(join(root, 'release/videro.exe'), pe(['avcodec-62.dll', 'VCRUNTIME140.dll', 'KERNEL32.dll']));
  check([join(root, 'release/videro.exe'), options.engine]);
});
