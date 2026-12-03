// Gathers the DLLs the installed Windows app loads into src-tauri/runtime, which the release config installs beside
// videro.exe and the videro-engine sidecar, and checks that every DLL they import ships or comes with Windows.
//   node scripts/stage-windows-runtime.mjs stage [--dry-run]   builds the engine, then stages its Swift runtime, FFmpeg and the VC++ runtime
//   node scripts/stage-windows-runtime.mjs verify              checks the built videro.exe and the staged files before bundling
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const windowsDir = path.resolve(here, '..');
const runtimeDir = path.join(windowsDir, 'src-tauri/runtime');
const engineExe = path.join(windowsDir, 'engine/.build/release/videro-engine.exe');

/** Names of the DLLs a PE image imports, delay-loaded ones included. */
export function peImports(buffer) {
  if (buffer.readUInt16LE(0) !== 0x5a4d) throw new Error('not a PE image');
  const pe = buffer.readUInt32LE(0x3c);
  if (buffer.readUInt32LE(pe) !== 0x4550) throw new Error('not a PE image');
  const sectionCount = buffer.readUInt16LE(pe + 6);
  const optional = pe + 24;
  const pe32Plus = buffer.readUInt16LE(optional) === 0x20b;
  const directoryCount = buffer.readUInt32LE(optional + (pe32Plus ? 108 : 92));
  const directories = optional + (pe32Plus ? 112 : 96);
  const sections = optional + buffer.readUInt16LE(pe + 20);
  const offset = (rva) => {
    for (let i = 0; i < sectionCount; i++) {
      const section = sections + i * 40;
      const start = buffer.readUInt32LE(section + 12);
      const size = Math.max(buffer.readUInt32LE(section + 8), buffer.readUInt32LE(section + 16));
      if (rva >= start && rva < start + size) return buffer.readUInt32LE(section + 20) + rva - start;
    }
    throw new Error(`RVA 0x${rva.toString(16)} is outside every section`);
  };
  const names = [];
  const read = (directory, stride, nameField) => {
    if (directory >= directoryCount) return;
    const rva = buffer.readUInt32LE(directories + directory * 8);
    if (!rva) return;
    for (let at = offset(rva); buffer.readUInt32LE(at + nameField) !== 0; at += stride) {
      const start = offset(buffer.readUInt32LE(at + nameField));
      names.push(buffer.toString('latin1', start, buffer.indexOf(0, start)));
    }
  };
  read(1, 20, 12);
  read(13, 32, 4);
  return names;
}

const vcRuntimeName = /^(vcruntime|msvcp|concrt|vccorlib)\d/i;

/** Windows' own DLLs; the VC++ runtime is not one of them, even when a developer machine has it in System32. */
export function systemDllTest(systemDir) {
  const names = new Set(fs.readdirSync(systemDir).map((name) => name.toLowerCase()));
  return (name) => /^(api|ext)-ms-/i.test(name) || (names.has(name.toLowerCase()) && !vcRuntimeName.test(name));
}

/**
 * Follows the imports of `roots` through `searchDirs`, in order, and returns every DLL found there, keyed by lowercase
 * name, plus the imports found nowhere. Imports of a root's own name and Windows DLLs are skipped.
 */
export function resolveDlls(roots, searchDirs, isSystem) {
  const indexes = searchDirs.map((dir) => new Map(fs.readdirSync(dir).map((name) => [name.toLowerCase(), path.join(dir, name)])));
  const rootNames = new Set(roots.map((root) => path.basename(root).toLowerCase()));
  const found = new Map();
  const missing = [];
  const queue = [...roots];
  while (queue.length) {
    const file = queue.shift();
    for (const name of peImports(fs.readFileSync(file))) {
      const key = name.toLowerCase();
      if (rootNames.has(key) || found.has(key) || isSystem(name)) continue;
      const source = indexes.map((index) => index.get(key)).find(Boolean);
      if (source) {
        found.set(key, source);
        queue.push(source);
      } else if (!missing.some((entry) => entry.name.toLowerCase() === key)) {
        missing.push({ name, importedBy: path.basename(file) });
      }
    }
  }
  return { found, missing };
}

/** Copies the DLLs the engine and FFmpeg need into `out`; FFmpeg's DLLs are all roots since videro.exe isn't built yet. */
export function stage({ engine, ffmpegBin, swiftRuntime, vcRedist, isSystem, out, dryRun = false }) {
  const ffmpeg = fs.readdirSync(ffmpegBin).filter((name) => /\.dll$/i.test(name)).map((name) => path.join(ffmpegBin, name));
  if (!ffmpeg.length) throw new Error(`No FFmpeg DLLs in ${ffmpegBin}: FFMPEG_DIR must point at a shared FFmpeg build.`);
  const { found, missing } = resolveDlls([engine, ...ffmpeg], [swiftRuntime, ffmpegBin, vcRedist], isSystem);
  if (missing.length) throw new Error(missingMessage(missing));
  const files = [...ffmpeg, ...found.values()].filter((file, index, all) => all.indexOf(file) === index);
  if (!dryRun) {
    fs.rmSync(out, { recursive: true, force: true });
    fs.mkdirSync(out, { recursive: true });
    for (const file of files) fs.copyFileSync(file, path.join(out, path.basename(file)));
  }
  return files;
}

/** Checks that everything videro.exe and the engine import is staged in `runtime` or comes with Windows. */
export function verify({ executables, runtime, isSystem }) {
  const staged = fs.readdirSync(runtime).map((name) => path.join(runtime, name));
  const { missing } = resolveDlls([...executables, ...staged], [runtime], isSystem);
  if (missing.length) throw new Error(missingMessage(missing));
}

function missingMessage(missing) {
  return 'The installed app would fail to load these DLLs:\n'
    + missing.map(({ name, importedBy }) => `  ${name} (imported by ${importedBy})`).join('\n');
}

function swiftRuntimeDir() {
  if (process.env.SWIFT_RUNTIME_DIR) return process.env.SWIFT_RUNTIME_DIR;
  const dir = (process.env.PATH ?? '').split(path.delimiter).find((entry) => entry && fs.existsSync(path.join(entry, 'swiftCore.dll')));
  if (!dir) throw new Error('No swiftCore.dll on PATH: install the Swift toolchain or set SWIFT_RUNTIME_DIR to its runtime bin folder.');
  return dir;
}

function vcRedistDir() {
  if (process.env.VC_REDIST_DIR) return process.env.VC_REDIST_DIR;
  const vswhere = path.join(process.env['ProgramFiles(x86)'] ?? 'C:\\Program Files (x86)', 'Microsoft Visual Studio/Installer/vswhere.exe');
  const install = execFileSync(vswhere, ['-latest', '-products', '*', '-requires', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', '-property', 'installationPath'], { encoding: 'utf8' }).trim();
  const msvc = path.join(install, 'VC/Redist/MSVC');
  const versions = fs.readdirSync(msvc).filter((name) => /^\d/.test(name)).sort((a, b) => a.localeCompare(b, undefined, { numeric: true }));
  for (const version of versions.reverse()) {
    const crt = fs.readdirSync(path.join(msvc, version, 'x64'), { withFileTypes: true })
      .find((entry) => entry.isDirectory() && /^Microsoft\.VC\d+\.CRT$/.test(entry.name));
    if (crt) return path.join(msvc, version, 'x64', crt.name);
  }
  throw new Error(`No VC++ runtime under ${msvc}: install Visual Studio Build Tools or set VC_REDIST_DIR.`);
}

function main() {
  const [mode, ...flags] = process.argv.slice(2);
  const isSystem = systemDllTest(path.join(process.env.SystemRoot ?? 'C:\\Windows', 'System32'));
  if (mode === 'stage') {
    const dryRun = flags.includes('--dry-run');
    if (!dryRun) execFileSync('swift', ['build', '-c', 'release', '--package-path', path.join(windowsDir, 'engine')], { stdio: 'inherit' });
    if (!process.env.FFMPEG_DIR) throw new Error('FFMPEG_DIR must point at a shared FFmpeg build.');
    const files = stage({
      engine: engineExe, ffmpegBin: path.join(process.env.FFMPEG_DIR, 'bin'), swiftRuntime: swiftRuntimeDir(),
      vcRedist: vcRedistDir(), isSystem, out: runtimeDir, dryRun,
    });
    console.log(`${dryRun ? 'Would stage' : 'Staged'} ${files.length} DLLs in ${runtimeDir}:\n${files.map((f) => `  ${f}`).join('\n')}`);
  } else if (mode === 'verify') {
    const release = path.join(process.env.CARGO_TARGET_DIR ?? path.join(windowsDir, 'src-tauri/target'), 'release');
    verify({ executables: ['videro.exe', 'videro-engine.exe'].map((name) => path.join(release, name)), runtime: runtimeDir, isSystem });
    console.log(`Every DLL videro.exe and videro-engine.exe load is in ${runtimeDir} or comes with Windows.`);
  } else {
    throw new Error('Usage: node scripts/stage-windows-runtime.mjs stage [--dry-run] | verify');
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  try {
    main();
  } catch (error) {
    console.error(error.message);
    process.exit(1);
  }
}
