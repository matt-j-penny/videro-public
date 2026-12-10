# Videro for Windows

Windows editor for `.videro` projects: opens a project, shows its timelines, previews and plays them, and edits with split, trim, move, delete, undo and redo and save. Edit rules and undo snapshots come from VideroCore, so a project saved here opens the same on the Mac.

- `engine/`: `videro-engine`, a Swift program over `Packages/VideroCore`. One JSON request and one JSON response per line on stdin/stdout: `open`, `frame`, `sourceTimes`, `timecodes`, `split`, `trim`, `move`, `delete`, `undo`, `redo`, `save`. `trim` and `move` take `preview: true` to return the result without applying it, which drives the live drag. All timing, placement, labels and edits come from here.
- `src-tauri/`: Rust backend. Starts the engine, decodes preview frames, filmstrip thumbnails and waveforms with FFmpeg, and transcribes speech.
- `ui/`: the window. Styles follow `AppTheme` (`ui/theme.css`); it draws what the engine reports and never computes edit timing itself.

## Build and run

Requirements: Swift 6.2 or later, Rust, Node.js 20 or later, and FFmpeg with its development libraries.

- macOS: `brew install ffmpeg`.
- Windows:
  - Install Visual Studio 2022 Build Tools with "Desktop development with C++".
  - Install the Swift toolchain: `winget install --id Swift.Toolchain -e`.
  - Install LLVM: `winget install LLVM.LLVM`, and set `LIBCLANG_PATH` to `C:\Program Files\LLVM\bin`.
  - Install a shared FFmpeg build, set `FFMPEG_DIR` to its folder and add its `bin` folder to `PATH`.

Build the engine first; `cargo` refuses to build the app without it:

```bash
swift build -c release --package-path windows/engine
```

```bash
cd windows && npm install && npx tauri dev --release
```

The engine is a Tauri sidecar (`bundle.externalBin`). `build.rs` copies `engine/.build/release/videro-engine` to `src-tauri/binaries/videro-engine-<target triple>`, Tauri copies it beside the app's executable, and the app runs the `videro-engine` beside its own executable. That holds for `tauri dev`, `cargo run`, `cargo test`, the Mac bundle (`Contents/MacOS`) and the Windows install folder. On a Mac, SwiftPM writes every architecture to that one folder, so `build.rs` refuses an engine not built for the Rust target. Rebuild the app after rebuilding the engine. A `.videro` path passed on the command line opens at launch.

## Windows release

The installer is built on Windows with the toolchain CI uses:

| Tool | Version |
|---|---|
| Swift | 6.4.3 (`swift-6.4.3-release`); its runtime DLLs ship with the app |
| FFmpeg | BtbN `ffmpeg-n9.1-latest-win64-lgpl-shared-9.1`: LGPL, shared libraries |
| Rust | stable, `x86_64-pc-windows-msvc` |
| Node.js | 20 or later |
| Visual Studio 2022 Build Tools | "Desktop development with C++"; its VC++ runtime ships with the app |
| LLVM | for bindgen (`LIBCLANG_PATH`) |

```powershell
$env:FFMPEG_DIR = "C:\ffmpeg\ffmpeg-n9.1-latest-win64-lgpl-shared-9.1"
$env:LIBCLANG_PATH = "C:\Program Files\LLVM\bin"
cd windows
npm install
npx tauri build --config src-tauri/tauri.release.conf.json
```

The installer is `src-tauri/target/release/bundle/nsis/Videro_<version>_x64-setup.exe`; publish it from the Mac as described in Updates. The release config:

1. Before building, runs `copy-fonts.mjs`, then `stage-windows-runtime.mjs stage`: builds the engine in release, then copies every FFmpeg DLL from `%FFMPEG_DIR%\bin` and every DLL the engine and those DLLs import, followed transitively, into `src-tauri/runtime`. Swift runtime DLLs come from the folder on `PATH` holding `swiftCore.dll` (or `SWIFT_RUNTIME_DIR`), the VC++ runtime from Visual Studio's redistributable folder found with `vswhere` (or `VC_REDIST_DIR`). An import found nowhere stops the build. `stage --dry-run` lists the files without building or copying.
2. Installs `src-tauri/runtime` into the install folder (`bundle.resources`), so every DLL sits beside `videro.exe` and `videro-engine.exe`.
3. Before bundling, runs `stage-windows-runtime.mjs verify`: every DLL the built `videro.exe`, `videro-engine.exe` and the staged DLLs import must be staged or come with Windows.

The installer also installs Skills and Templates beside the executable and the WebView2 runtime when Windows lacks it. sherpa-onnx and ONNX Runtime are linked into `videro.exe`, and fonts are compiled into its assets. The speech and VAD models are not bundled: they download on first use, as below. Nothing is written to the install folder: settings, the project registry, profiles and the agent CLIs' working folders are in the app data folder (`%APPDATA%\com.videro.windows`); the speech model, samples and the WebView's data are in the local app data folder (`%LOCALAPPDATA%\com.videro.windows`), and transcripts in its `Cache` folder, the only one Clear Cache empties; API keys are in Windows Credential Manager. Windows' app cache folder is the local app data folder itself, which is why the cache has a folder of its own.

## Intel Mac release

The Mac app is Apple silicon only, so Intel Macs get this editor. `/publish` runs `node windows/scripts/release-intel.mjs` on the Apple silicon Mac after `scripts/release.sh`:

1. Builds the engine with `--arch x86_64`, and static LGPL FFmpeg for x86_64 with `scripts/build-ffmpeg-mac.sh` (system libraries and VideoToolbox only; cached in `src-tauri/target`).
2. Builds `x86_64-apple-darwin` with the `static-ffmpeg` feature and `tauri.intel.conf.json` (an ad-hoc signed `.app`), at the Mac app's version and minimum macOS from its `Info.plist`.
3. Checks both executables are x86_64 and link only system libraries, zips the app and uploads `Videro-Intel-<version>-<build>.zip` beside the Mac release in R2, pointing `Videro-Intel.zip` at it. `--dry-run` stops before uploading.

It needs `nasm`, `pkg-config` and `rustup target add x86_64-apple-darwin`. The build runs on Apple silicon under Rosetta for testing. There are no in-app updates on the Mac yet.

## Editing

| Action | Keys |
|---|---|
| Select a clip and its linked clips | Click; Shift-click to add or remove; Ctrl-click for the clip alone; drag in empty space for a marquee |
| Select all / select forward | Ctrl+A / A on the track, Shift+A on all tracks |
| Move clips (with their linked clips) | Drag a clip; drag up or down to change track, or between tracks, above the top one or below the last to drop on a new track |
| Duplicate clips | Alt-drag |
| Trim / ripple trim | Drag a clip's left or right edge / Shift-drag it |
| Pointer / razor / trim tool | V / C / T (razor: click a clip to split it there) |
| Slip / roll (trim tool) | Drag a clip's body / drag the cut between two touching clips |
| Trim start / end to playhead | Q or [ / W or ] |
| Cancel a drag; clear selection and range | Escape |
| Split selected clips at the playhead | Ctrl+K |
| Delete / ripple delete selected clips | Delete or Backspace / Shift+Backspace (Shift+Backspace on a clicked gap closes it) |
| Copy / cut / paste | Ctrl+C / Ctrl+X / Ctrl+V (pastes at the playhead; the right-click Paste lands under the pointer) |
| Mark range in / out | I / O, or Shift-drag on the ruler; drag a range edge to adjust it |
| Lift / ripple delete the range | Backspace / Shift+Backspace |
| Next / previous timeline tab | Tab / Shift+Tab |
| Undo / redo | Ctrl+Z / Ctrl+Shift+Z or Ctrl+Y |
| Save | Ctrl+S |
| Add a marker at the playhead and open its editor | M, or the flag button |
| Dictate a comment into the new marker | Hold M (needs the speech model) |
| Select / move a marker | Click / drag its flag in the ruler; Alt-drag changes its duration |
| Edit a marker | Double-click its flag; Ctrl+Enter applies, Escape cancels, clicking away keeps the edit |
| Delete selected markers | Delete or Backspace |

The flag button's menu holds Ripple Timeline Markers, which agent ripple edits follow. The wand button sends open markers with comments to the agent in a new chat and fills in as the agent sets each one to review.

Track headers: click the eye or speaker to hide or mute, the link to toggle sync lock; drag the grip to reorder (video stays above audio), drag a row's bottom edge to resize, double-click the name to rename; right-click for Add Video/Audio Track, Delete Track and Select All Clips on Track. Timeline tabs: + makes a new timeline; double-click renames; right-click for Duplicate, Close Tab, Close Other Tabs, nesting that timeline into the one in front at the playhead, and Delete Timeline; drag a tab onto the tracks to nest it there; the … menu shows or closes all tabs. Right-click clips for Select Forward, Cut, Copy, Paste, Link, Unlink, Create Nested Timeline, Open Timeline (or double-click a nested clip), Ripple Delete and Delete. Speed is in the inspector's Playback group (0.25×–4×, later clips ripple). Roll at a cut is a Windows addition; the Mac has no roll yet, and on the Mac a range has no lift or ripple delete.

Select clips to edit their position, opacity and volume in the inspector; type a value and press Enter (Escape reverts). Animated properties, shown in orange, get a keyframe at the playhead, as on the Mac.

**Export** (Ctrl+E) opens the Mac's Export sheet: Video (H.264, H.265, ProRes or HEVC 10-bit HDR at 720p, 1080p, 2K, 4K or the timeline's size), Timeline (XMEML, or FCPXML for Resolve or Final Cut at a chosen version) or a self-contained Videro Project, with the Mac's export queue beside it. VideroCore names the choices, estimates the size, picks HDR delivery from the timeline's colour space and writes FCPXML, XMEML and project packages; the engine prepares each job and the Rust queue (`exports.rs`) runs them one at a time. Video renders from a snapshot of the timeline taken when it was queued, through the preview's compositor, while the encoder (`export.rs`) works on the previous frame. It uses the first encoder of each codec that opens on the computer (VideoToolbox, Media Foundation, NVENC, Quick Sync or AMF, then libx264/libx265, prores_ks); the sheet marks codecs this FFmpeg can't encode. HDR is HEVC Main 10 tagged BT.2020 HLG or PQ, with SDR white at 75% HLG or 203 nits as on the Mac. Files are staged beside the destination and moved into place only when finished. export_project and manage_exports drive the same queue.

Closing or opening another project with unsaved changes asks first. Don't edit the same project in the Mac app and here at the same time: the last save wins.

## Agent

The Agent panel (the speech-bubble button) is the Mac's: chat tabs, history, starter prompts, a model and reasoning-effort picker, tool cards, reasoning, and Stop. It chats three ways, picked by the model:

- Claude Code on the user's Claude subscription, and Codex on their ChatGPT subscription. The CLI edits through Videro's MCP server on `127.0.0.1:19789/mcp`, the same address and tool contracts as the Mac.
- An Anthropic or OpenAI API key. `videro-engine agent` streams the provider's response and runs VideroCore's tool loop; each tool call comes back to the app over the engine's stdin and runs through the same `call_tool` as the MCP server. Keys live in Windows Credential Manager (service `Videro`), are written by `agent_set_api_key`, and never return to the window: `agent_status` reports only their last four characters.
- The model list follows the Mac's rule: models that can chat now, plus the Claude Code models, or every model when nothing is set up. The chosen model is saved per machine, and the reasoning effort per model.
- Picking a subscription that isn't signed in opens a connect sheet. `agent_connect` installs Claude Code when it's missing (Anthropic's PowerShell installer on Windows), then runs the tool's own browser sign-in, reporting `agent-connect` progress; `agent_connect_cancel` stops it.
- Agent settings (the gear button) hold the subscription sign-ins, the API keys and the MCP server status. `mountAgentSettings(container)` in `settings-agent.js` draws them into any container, for a Settings window to host; until there is one, the gear opens them in a sheet.
- Chats are saved after each turn in the project's `chat` folder in the Mac's format, tool calls included, so either app reopens them. Switching tabs or starting a new chat stops a running turn, as on the Mac.
- `VIDERO_AGENT_ENDPOINT` replaces the provider's address, for a local mock server.

- The tools are the ones VideroCore shares with the Mac: reading the timeline and media library, splitting, removing, moving, ripple deleting, adding and inserting clips, clip properties and keyframes, markers, tracks, project settings, transcripts and word cuts, dead-air removal and cut checks, titles and captions, importing media, and undo. Their code, contracts and receipts are the Mac's; the engine runs them, and each edit is one undo step in the same history as manual edits.
- Tools act on the timeline and playhead in front of the user. A tool that needs transcripts gets them from the cache in the app's cache folder, transcribing on device first when needed; without the speech model it asks the user to download it in the panel.
- Text boxes are sized from the app's bundled fonts: while a tool runs, the engine asks the app to measure text over its pipe, and Rust shapes it with rustybuzz the way the preview draws it.
- `remove_silence`, `check_cuts` and `remove_words` ask the app for audio analysis over the same pipe: `speechActivity` returns Silero VAD speech spans (512-sample cells at 16 kHz) and the Mac's normalized waveform peaks, and `loudness` returns the Mac's loudness envelope over a source span. Rust decodes each file once per size and modification time and caches the result; speech analysis uses the VAD model installed with the speech model and asks the user to download it when it's missing. The dead-air and cut-check rules are VideroCore's. The VAD model here is Silero v4 while the Mac runs v5, so speech spans, and the dead air found from them, can differ slightly.
- import_media references a local file in place, or writes inline bytes into the project's `media` folder, after the engine asks the app to probe the file over the same pipe (the Import button's FFmpeg probe). Remote URLs, mattes, folders, Lottie and subtitle files are refused with a tool error, and imports are not undo steps, as with the Import button.
- Mentions of templates send the Mac's mention context (VideroCore `MentionContext`) with the message, so Claude Code reads the template HTML at its `htmlPath`.
- `videro-engine chat` and `videro-engine codex` run one Claude Code or Codex turn with the Mac's launch arguments and stream parsing, so the app can stop the CLI itself on Stop.
- The MCP server listens on loopback only and refuses browser origins. If another app holds the port, chat refuses to start rather than reach that app. `VIDERO_MCP_PORT` moves the port for development beside the Mac app.

## Color, effects and masks

- Frames carry each layer's look, resolved by VideroCore (`Clip.look(at:)`): crop, the enabled effects in stored order with keyframes evaluated, masks, edge rounding and softness, and blend mode. `compositor.js` renders it with WebGL2 in the preview and export in the Mac's order (crop, effects, masks, edges, transform, opacity and blend), with the Mac's Metal kernels and Core Image's filter math ported to GLSL on Rec. 709 values. Without WebGL2 layers draw without their looks.
- LUTs are parsed and stored by VideroCore (`CubeLUT`, `LUTStore`) and sampled tetrahedrally as on the Mac; curve and hue-curve tables, wheel coefficients and the white-balance matrix come from VideroCore too.
- Temperature and tint use a Bradford adaptation that matches Core Image's matrix to within about 0.03; vibrance and noise reduction approximate Core Image's filters, whose exact curves aren't published.
- The inspector's Adjust tab has the Mac's Basic Correction, Curves, Color Wheels, Hue Curves, LUTs and Effects sections, and the Video tab adds crop insets, blend mode, edge softness and rounding, and masks. Drags preview through the engine's live `adjust` and each release is one undo step through VideroCore's writers.
- apply_color, apply_effect, set_masks and inspect_color are VideroCore's tools. inspect_color asks the editor window to render the frame with the clip's look (`render-look`) and measures it with VideroCore's scopes.

## Home, Settings and Help

- The home screen lists the project registry (`project-registry.json` in the app data folder, VideroCore's registry rules) as cards with each package's `thumbnail.jpg` and when it was added: search, Select and Delete (to the Recycle Bin), and a right-click menu with Open, Show in File Explorer, Remove from Recents and Delete Project. Saving writes the preview frame as the package's `thumbnail.jpg`. New Project saves into `Documents\Videro`; Ctrl+N, Ctrl+O, Ctrl+I and Ctrl+E work as on the Mac.
- Sample projects come from the backend named by `VIDERO_CONVEX_HTTP_URL` (at build time or in the environment); without it the strip is hidden, as on the Mac. A sample downloads into `Samples` in the local app data folder and opens without joining My Projects.
- `videro-engine home` answers one request per run with VideroCore's rules for the registry, sample packages, editing profiles, skills, Deepgram requests and the settings catalog, so it never waits on the open project's engine.
- Settings (Ctrl+,), Help (F1) and first-launch setup are their own windows (`settings.html`). Preferences are stored in `settings.json` in the app data folder under the Mac's key names and apply live in every window: appearance (System, Light, Dark), workspace layout (Ctrl+1/2/3), timeline clip colours, voice marker microphone, hold delay, colour, resume and keep-open, and export notifications.
- The inspector's Resolution, Frame Rate and Aspect Ratio rows open the Mac's preset menus and Custom Aspect Ratio sheet; the engine applies them as one undo step.
- Transcription: the Deepgram key is checked with Deepgram, then kept in Windows Credential Manager. With a key, agent transcripts come from Deepgram (VideroCore's request and response mapping) and fall back to the on-device model when it fails. The speech model can be removed from Settings.
- Profiles are JSON files in `Profiles` in the app data folder; skills are the user's `~/.videro/skills` (shared with the Mac) plus the ones Videro ships, which are read-only here.
- The Agent pane mounts `settings-agent.js` (`mountAgentSettings`) when the build has it.
- Not here yet: interface languages other than English, community skills, playing sound effects in a profile, and the What's New overlay. Videro for Windows sends no usage data or crash reports.

## Updates

Videro updates itself as the Mac does with Sparkle, through `tauri-plugin-updater` (`updates.rs`, `ui/updates.js`).

- An installed copy checks `videro/windows/latest.json` in the R2 bucket at launch and every hour. A found version shows the Download update card in the home sidebar and the Update badge in the editor's title bar; background check failures are only logged, so being offline never nags.
- The update sheet shows the release notes, then Skip This Version, Remind Me Later or Install Update; it downloads with progress (Cancel stops it), then Install and Relaunch runs the NSIS installer in passive mode, which closes Videro and reopens the new version. With unsaved changes it asks to save first, and a failed save stops the install.
- Settings › General › Software Update holds Check for Updates; a found update opens in the main window's sheet.
- Development and unbundled runs (`tauri dev`, `cargo run`) never check: only an NSIS install can replace itself.
- Installers are signed with the Tauri updater key; its public key is `plugins.updater.pubkey` in `tauri.conf.json`. Build the installer on Windows as in Windows release, then publish it from the Mac that holds the key with `node windows/scripts/release-windows.mjs <Videro_<version>_x64-setup.exe> --notes "…"` (`--dry-run` signs and prints `latest.json` without uploading).

## Templates

The Templates tab lists the Mac's bundled HyperFrames motion templates (`Sources/Videro/Resources/Templates`): search, stars saved per machine, a playing preview on click, and Add to chat, which puts the template's @token in the agent draft.

- The folder is a Tauri resource (`bundle.resources` in `tauri.conf.json`), copied into `Contents/Resources/Templates` in the bundle and beside the executable by `cargo build`, so both read it from the resource folder.
- The `templates` URI scheme serves files under that folder to the webview off the main thread, refusing paths that leave it, with byte ranges for video. Pages load in an iframe so their relative URLs resolve; `?autoplay` adds the Mac's script that replays their GSAP timelines.
- `templates_catalog` reads `catalog.json` and returns each template with its page's path on disk for the agent.

## Transcription

Speech is transcribed on device with Parakeet TDT 0.6B v3 (int8) through sherpa-onnx, in the transcript JSON the Mac writes, so the agent's transcript tools work unchanged.

- `transcription_model_install` downloads the model once (about 490 MB, 670 MB installed) into `TranscriptionModels/parakeet-tdt-0.6b-v3-int8` in the local app data folder, reporting `transcription-model-progress` events; `transcription_model_cancel` stops it and `transcription_model_status` reports `notInstalled`, `downloading`, `installed` or `failed`. The download is staged beside the folder and renamed into place only when every file arrived.
- `transcribe_media { path, outPath, startSeconds?, endSeconds? }` writes the transcript to `outPath`; times are seconds in the source file. `transcribe_media_cancel` cancels running and waiting transcriptions.
- Silero VAD splits the audio at pauses, and at most every 20 seconds, before recognition. Segments end at sentence punctuation or pauses of 0.8 seconds or more.
- sherpa-onnx and ONNX Runtime are linked statically from the sherpa-onnx release archives that `cargo build` downloads, so the app ships no extra DLLs.

## Tests

```bash
cd windows/engine && swift test
```

```bash
cd windows/src-tauri && cargo test --release
```

```bash
node --test windows/scripts/release-windows.test.mjs windows/scripts/stage-windows-runtime.test.mjs
```

The real-model test is opt-in; point it at an installed model folder and a clip with two sentences and a pause between them:

```bash
VIDERO_PARAKEET_MODEL_DIR=<model folder> VIDERO_SPEECH_CLIP=<clip> cargo test --release transcribes_speech -- --ignored --nocapture
```

## Not there yet

- Ripple trim, slip, duplicate-on-drag and moving to a new track.
- Trimming or moving multicam clips.
- Nested timelines, Lottie and subtitles in the preview; text animation.
- On-canvas crop and mask handles, crop aspect presets, chroma key color sampling, and the histograms behind the curve editors.
- Audio for speed-changed and nested clips.
- Scale, rotation and keyframe editing in the inspector.
- HDR export of HDR sources keeps only their SDR range: the compositor renders 8-bit Rec. 709.
- Agent tools not yet shared: speed ramps, multicam, sync, organizing media, beat detection, and inspect_media, inspect_timeline and capture_frame images.
- In the agent panel: @mentions of media, clips and ranges (the engine's `mediaMentions`, `clipMentions` and `rangeMention` are ready), edit highlights, editing profiles, skills management, and reopening the tabs that were open at the last close.
- add_captions from a subtitle file, a forced language, or censored profanity.
- remove_words cuts are not yet nudged into quiet audio as on the Mac, so edges can land a frame or two differently.
- Forcing a transcript language: the model detects it.
