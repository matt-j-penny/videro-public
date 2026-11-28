# Videro for Windows

Read-only Windows editor: opens a `.videro` project, shows its timelines, and previews and plays them. Editing comes once the edit operations live in VideroCore (see `docs/WindowsPlan.md`).

- `engine/`: `videro-engine`, a Swift program over `Packages/VideroCore`. One JSON request and one JSON response per line on stdin/stdout. All timing, placement and labels come from here.
- `src-tauri/`: Rust backend. Starts the engine, decodes preview frames, filmstrip thumbnails and waveforms with FFmpeg.
- `ui/`: the window. Styles follow `AppTheme` (`ui/theme.css`); it draws what the engine reports and never computes edit timing itself.

## Build and run

Requirements: Swift 6.2, Rust, Node.js, and FFmpeg with its development libraries.

- macOS: `brew install ffmpeg`.
- Windows:
  - Install Visual Studio 2022 Build Tools with "Desktop development with C++".
  - Install the Swift toolchain: `winget install --id Swift.Toolchain -e`.
  - Install LLVM: `winget install LLVM.LLVM`.
  - Install a shared FFmpeg build (for example from gyan.dev) and set `FFMPEG_DIR` to its folder.

```bash
cd windows/engine && swift build -c release
```

```bash
cd windows && npm install && npx tauri dev --release
```

`VIDERO_ENGINE_PATH` overrides where the app looks for the engine binary.

## Tests

```bash
cd windows/engine && swift test
```

```bash
cd windows/src-tauri && cargo test --release
```

## Not shown yet

- Text, nested timelines, Lottie and subtitles in the preview.
- Effects, crop, masks and blend modes.
- Audio playback.
- Clip selection details in the inspector.
- Any editing.
