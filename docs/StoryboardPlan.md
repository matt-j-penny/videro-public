# Storyboard plan

Bring the ContentAgent `storyboard` skill (`~/.contentagent/skills/storyboard`) into Videro as a native feature. You start it from a title-bar button or by asking in chat. The board opens in a modal sheet with one card per graphic: a still frame, the spoken line, and Accept, Revise (with a note) and New idea.

## What carries over from the skill, and what changes

| ContentAgent skill | Videro |
|---|---|
| `manifest.json` + profile | Active `EditingProfile` (already imported from manifests), read through `editing_profiles` |
| Manifest template bank | Bundled `Resources/Templates/catalog.json` (the manifest import drops `templates`) |
| `words.json` from Deepgram | The project transcript (`get_transcript`), already on the timeline clock |
| `media/cam.mp4` proxies + ffmpeg stills | The timeline compositor (`capture_frame`'s renderer) at the part's frame |
| `board.json` / `review.json` on disk | One `Storyboard` value saved in the project file |
| `storyboard.py serve` + `index.html` | A SwiftUI sheet, like `ExportView` |
| `storyboard.py check` | Validation inside the agent tool, before anything is written |
| `revise.py` (sealed `claude` CLI) | Apply comments sends a chat turn, and the agent revises with the same tool |
| `.app` launcher | Not needed |

Core rule: **the agent is the only thing that generates or revises.** The button, the chat and Apply comments all lead to one agent workflow, guided by a bundled skill, and one tool that writes the board. That gives one path, not two.

## Flow

```mermaid
flowchart LR
  B[Storyboard button] -->|no board yet: scope picker| P[Canned chat prompt + range mention]
  C[User asks in chat] --> A
  P --> A[Agent + bundled storyboard skill]
  A -->|editing_profiles, get_transcript, templates catalog| A
  A -->|write_storyboard| S[(Storyboard in project file)]
  S --> M[Storyboard sheet]
  M -->|Accept / Revise note / New idea| S
  M -->|Apply comments| P2[Chat turn: apply storyboard comments] --> A
```

1. **Create.** The button opens the sheet. With no board yet, the sheet shows a scope choice (whole timeline, or the selected range) and a Create button. Create calls `agentService.send` with a fixed prompt plus a timeline-range mention, and the agent does the rest. Asking in chat goes through the same skill.
2. **Write.** The agent calls `write_storyboard`. On success the tool sets `editor.showStoryboard = true`, so the sheet opens itself, which covers the chat trigger.
3. **Review.** Verdicts and notes write straight to the model, one field at a time, using the same one-winner-per-part rule as `apply_patch`.
4. **Apply comments.** Sends "Apply my storyboard comments" to chat. The agent calls `get_storyboard` (which returns pending jobs, like `storyboard.py next`) and then `write_storyboard` to add options with a higher `round`. The sheet shows a progress state while `agentService.isStreaming` is true.
5. **Build.** Building the accepted frames into real graphics stays an agent workflow in the skill for v1 (render the template, `import_media`, `add_clips`). There is no build tool yet.

## Model (source of truth)

`Storyboard` is stored in `ProjectFile`, so the existing save snapshot persists it without new package files. It is plain `Codable` data and a candidate for `VideroCore/Models` on this branch.

```
Storyboard { timelineId, parts: [Part] }
Part   { id "B1", startFrame, endFrame, intent, line, removed, options: [Option] }
Option { id "B1-1", round, replaces?, fresh, title, template?, layout?, overlay (HTML), zoom?, cues,
         verdict: accept|revise|new_idea|nil, note }
```

Only 8 of the 133 bundled templates declare fillable variables, so stills can't show real templates with real copy. Each option instead carries a static HTML/CSS `overlay` (the skill's `free` kind). It is drawn over the timeline frame, with no scripts, no network and system fonts only. `template` names the template the build will use.

- The editor view model owns it (`EditorViewModel.storyboard`), on the main actor. Edits mark the document dirty.
- The tool assigns IDs (`B<n>` parts, `B<n>-<k>` options), and they're never reused. Reviews live on the option, so there's no separate keyed file.
- Frames are timeline frames, end-exclusive, matching every other tool.

## Agent tools (2 new)

- **`write_storyboard`**: creates the board, or adds parts and options to it. All input is validated before any change, and the board is replaced in one atomic step. The checks are taken from `compile_board`:
  - each part's range is inside the timeline, and the IDs are unique and don't collide with existing ones
  - each layout exists in the profile's `layouts`
  - each template ID is in the catalog, with every replaceable var set
  - each cue phrase is actually spoken inside the part (word match against the transcript)

  The tool returns a receipt with the created IDs, warnings, and an explicit no-op. A failed write changes nothing.
- **`get_storyboard`**: returns the board plus its review state and pending jobs: `revise` (with the note and earlier notes), `new_idea` (with previous ideas), and `accepted`.

Both go in `ToolDefinitions.swift` and `Agent/Tools/ToolExecutor+Storyboard.swift`. Both tools go through MCP, so external agents can use them too.

## Bundled skill

`Resources/Skills/storyboard/SKILL.md` is the ContentAgent SKILL.md rewritten for Videro tools. It keeps the creative rules word for word:
- scope only what the user asked for
- cue each element on its word
- prefer real footage
- keep graphics clear of the speaker's head
- New idea means a new concept
- the note beats the profile
- no em dashes, no invented stats

It drops the Python, ffmpeg, Deepgram, proxy and launcher steps. The skill catalog already loads bundled skills.

## UI

- `Sources/Videro/Storyboard/`
  - `StoryboardView.swift`: the sheet with a header, an Apply comments button and Close, plus a grid of part rows. Each row shows the current option and a disclosure for earlier rounds.
  - `StoryboardCardView.swift`: the still, the spoken line (verbatim), Accept / Revise / New idea, and a note field.
  - `StoryboardFrameView.swift`: renders the part's midpoint frame off the main actor with `FrameCaptureRenderer.timelineImage`. Stills are shared per frame, renders already running are reused, and at most 40 are kept for one sheet presentation. The overlay is drawn on top in an inert, JavaScript-off `WKWebView`. Zoom is a scale and offset of the still.
- Button: a "Storyboard" capsule in `TitleBarTrailingView`, next to Export. No menu item or shortcut yet.
- The sheet is attached in `VideoProject.swift` beside the export sheet.
- All copy goes through `L10n.string`, and spacing and sizes come from `AppTheme`. Run `scripts/localization/sync.sh` afterwards.

## Edge cases to handle

- No transcript: the tool refuses with an action ("Transcribe the timeline first"). No active profile: the tool refuses and points to Settings, Profiles.
- The timeline is edited after storyboarding: a part's words no longer match. `get_storyboard` sets `timelineChanged` (not shown in the sheet yet). It doesn't remap automatically in v1.
- Apply comments with no notes does nothing and the button is disabled. Apply while the agent is busy is also disabled.
- The project closes while the agent is writing: the write is checked against the current project, and a write for a closed project is rejected.
- Verdicts and notes are not undoable. The board is a review document, not a timeline edit. Agent writes are not on `EditorUndo` either; options are only ever added, so the history is kept.

## Build order (each step ships working)

1. Model + `ProjectFile` field + `write_storyboard`/`get_storyboard` + tests (validation matrix, append-only IDs, one winner per part). Check end to end over MCP.
2. A sheet with plain stills (timeline frame only) and verdicts and notes. The title-bar button opens it.
3. Template and zoom overlays on stills.
4. Bundled skill, the Create flow from the button, and Apply comments through chat.
5. Building accepted frames into real graphics: a later `build_storyboard` tool, if doing it through the skill proves too fragile.

## Deliberately skipped (add when needed)

- `clips` and `free` visual kinds, `footage` lists, `hairTop` checks: add when the template and zoom kinds are working.
- Multiple boards per project: one board per project, replaced on request.
- Remapping parts after timeline edits.

## Decisions taken

1. Template bank: the bundled HyperFrames catalog.
2. Create from the button sends the request to chat straight away, covering the whole timeline or the selected range.
