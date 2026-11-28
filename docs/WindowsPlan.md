# Windows Plan

Ship Videro on Windows by sharing one Swift "brain" (VideroCore) between the Mac app and a new Tauri app.

## Shape

```
windows/ (Tauri)
  web UI (TypeScript)   draws state, sends user intent
  Rust backend          starts the engine, decodes and exports with ffmpeg
  engine/ (Swift)       videro-engine: VideroCore behind a JSON command protocol

Packages/VideroCore     project, timeline, edits, undo, agent tools; no Apple-only imports
Sources/Videro          Mac app: SwiftUI, AppKit, AVFoundation, Metal, MLX
```

Rules:

- VideroCore is the only place that decides edits, timing, placement and undo. Rust and the web UI never compute edit math.
- Rust only decodes and encodes frames at times VideroCore gives it.
- Both apps read and write the same `.videro` project format.

## Testing on a Mac

Almost all of it runs on the Mac. Tauri, the Swift engine and ffmpeg all build for macOS, so the Windows app is developed and tried on the Mac day to day. A Windows VM (Parallels) and a Windows CI runner are only needed for Windows-specific checks: the Swift-on-Windows build, WebView2 behavior, hardware decoding, file paths and the installer.

## Phases

Each phase ends with something that works on its own.

### 0. Preview spike (throwaway, outside the repo)

Bare Tauri window that plays a 4K H.264 file with ffmpeg decoding, plus scrubbing.

Done when: playback and scrubbing feel acceptable on the Mac and in the Windows VM, or we know preview needs a native video surface under the web UI.

Mac result (spike in `~/Documents/Projects/VideroPreviewSpike`): passed. Raw RGBA frames sent over Tauri IPC to a canvas play 4K H.264 smoothly at 1280 and 1920 preview widths. Lessons for phase 5:

- Keep one decoder open in-process (libav). Starting an ffmpeg process per seek cost 300–600 ms, mostly hardware decoder setup.
- Always show the exact frame while scrubbing. Showing only keyframes was fast but looked worse with a 2 s keyframe interval.
- Moving forward, keep decoding from the current position instead of seeking: 4 ms per frame. Backward and jumps re-seek: about 60 ms. Caching the current GOP's decoded frames would make backward scrubbing as fast as forward.

Windows VM: not yet tested.

### 1. Extract VideroCore (Mac app only, own branch)

What the code looks like today:

- Good: `Timeline`, clips and keyframes use integer frames, not `CMTime`, and save as JSON. `RippleEngine` and `OverwriteEngine` are Foundation-only.
- Mixed: `TextStyle`, `Matte` and `MediaAsset` hold `NSColor`, `NSFont` and `NSImage`. Data stays in Core; the AppKit conversions move to Mac-side extensions.
- Hard: editing operations live in `EditorViewModel+*` extensions, a main-actor UI view model, and 34 agent files call `EditorViewModel` directly. These operations move into a Core editing type (working name `EditSession`) that both the view model and the agent tools call.
- Hard: `EditorUndo` wraps `UndoManager`, which swift-corelibs-foundation does not fully implement on Windows. Core gets its own undo history; the Mac app keeps menu and keyboard integration on top of it.

Steps:

1. Create `Packages/VideroCore` and depend on it from `Package.swift`.
2. Move the models, ripple and overwrite engines, and time formatting. Split out Apple-type conversions.
3. Move edit operations out of `EditorViewModel` into `EditSession`, one capability at a time (tracks, clip mutations, linking, keyframes, markers, ...). The view model becomes a thin UI wrapper.
4. Move undo history into Core.
5. Point agent tools at `EditSession` instead of `EditorViewModel`.

Done when: the Mac app behaves exactly as before, `swift test` passes, and VideroCore builds with no Apple-only imports.

### 2. VideroCore on Windows

Build and test `Packages/VideroCore` on a Windows CI runner and in the VM. Replace anything else that is Apple-only (Keychain, OSLog, CryptoKit, UniformTypeIdentifiers).

Done when: Windows CI runs the VideroCore tests green.

### 3. Engine

`windows/engine`: a small Swift program that loads a project and accepts JSON commands over stdin/stdout ("open project", "split clip", "undo", "save"). The commands mirror the agent tool contracts.

Done when: a script can open a project, make edits, undo and save on Mac and Windows, and the Mac app opens the result.

### 4. Tauri shell

Window, project open and save, media list, timeline drawn as boxes, selection, edit commands, undo. No video yet.

Done when: you can edit a real project on Windows and open it on the Mac with identical results.

### 5. Preview

Use whatever the spike chose: frames decoded by ffmpeg in Rust, either drawn in the web UI or on a native surface under it. Start with low resolution; add effects and compositing parity after.

Done when: playback, scrubbing and the playhead stay in sync with the timeline.

### 6. Export

ffmpeg render driven by VideroCore's description of the timeline.

Done when: the same project exports matching output on Mac and Windows for cuts, speed, volume and basic transforms.

### 7. Agent chat

Chat panel in the web UI that uses VideroCore's agent tools through the engine.

### 8. Ship

Windows installer (app, engine, Swift runtime DLLs, ffmpeg), code signing, Tauri updater, telemetry.

## Open decisions

- Speech models on Windows: MLX is Apple-only, so pick a runtime such as ONNX Runtime or whisper.cpp.
- ffmpeg licensing: ship an LGPL build, dynamically linked.
- Effects, color and compositing parity with the Core Image and Metal pipeline: decide what Windows v1 supports.
- Code-signing certificate for Windows.

## Biggest risks

1. Preview performance in a web view. Phase 0 answers this first.
2. The size of the phase 1 refactor, which is mostly pulling edit logic out of `EditorViewModel`.
3. Mac and Windows rendering drifting apart. Keep all timing in VideroCore.
