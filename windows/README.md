# Videro for Windows

Windows editor for `.videro` projects: opens a project, shows its timelines, previews and plays them, and edits with split, delete, undo and redo and save. Edit rules and undo snapshots come from VideroCore, so a project saved here opens the same on the Mac.

- `engine/`: `videro-engine`, a Swift program over `Packages/VideroCore`. One JSON request and one JSON response per line on stdin/stdout: `open`, `frame`, `sourceTimes`, `timecodes`, `split`, `delete`, `undo`, `redo`, `save`. All timing, placement, labels and edits come from here.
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

`VIDERO_ENGINE_PATH` overrides where the app looks for the engine binary. A `.videro` path passed on the command line opens at launch.

## Editing

| Action | Keys |
|---|---|
| Select a clip and its linked clips | Click; Shift-click to add |
| Split selected clips at the playhead | Ctrl+K |
| Razor / select tool | B / A (razor: click a clip to split it there) |
| Delete selected clips | Delete or Backspace |
| Undo / redo | Ctrl+Z / Ctrl+Shift+Z or Ctrl+Y |
| Save | Ctrl+S |

Closing or opening another project with unsaved changes asks first. Don't edit the same project in the Mac app and here at the same time: the last save wins.

## Tests

```bash
cd windows/engine && swift test
```

```bash
cd windows/src-tauri && cargo test --release
```

## Not there yet

- Trim, move, ripple and other edits beyond split and delete.
- Importing media and creating projects.
- Text, nested timelines, Lottie and subtitles in the preview; effects, crop, masks and blend modes.
- Audio playback.
- Clip details in the inspector.
- Export.
