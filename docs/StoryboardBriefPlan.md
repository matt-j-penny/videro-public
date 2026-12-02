# Storyboard brief plan

Add a **Brief** step to the Storyboard sheet, based on Frame Pilot's "Edit by transcript". The sheet shows the timeline transcript. You highlight a passage and attach a **direction** to it: a template, a description of what you want, or both. **Create Storyboard** then sends the brief to the agent. The agent must answer every direction with a part on the board. After that the sheet becomes the board you already have.

## Flow

```mermaid
flowchart LR
  T[Storyboard button] --> S{Board has parts?}
  S -- no --> B[Brief: transcript + directions]
  B -->|highlight words| D[Direction: template and/or description]
  D --> B
  B -->|Create Storyboard| A[Agent + storyboard skill]
  A -->|get_storyboard: directions| A
  A -->|write_storyboard: every direction covered| BD[Board]
  S -- yes --> BD
```

## Model (source of truth)

The directions are stored on the existing `Storyboard`, so they have one owner and one persistence field, and `get_storyboard` returns them to the agent.

```
Storyboard { timelineId, directionsOnly: Bool, directions: [Direction], parts: [Part] }
Direction  { id "D1", startFrame, endFrame, line, instruction, template? }
Part       { ..., direction: "D1"? }
```

- **Frames are the anchor, not word indices.** The modal reads the timeline transcript, so frames are already on the cut timeline. Frame Pilot needed its source-to-cut index mapping only because it cut after the instructions were written.
- `line` is the selected text when the direction was added. If `StoryboardWriter.line(in:words:)` no longer matches it, the direction is stale. This is the same check `timelineChanged` uses.
- Before any part exists, the board can hold directions only. Adding the first direction creates `Storyboard(timelineId:)`. `startOver: true` keeps the directions, because they are the user's brief, not the agent's work.
- Directions are not undoable, the same as verdicts and notes: the board is a review document. Every change calls `onProjectCheckpointRequired`.
- `directionsOnly` is set when Create is clicked with **Only my directions**. It is stored on the board so the writer can enforce it, not only the prompt.
- Directions can't overlap. Adding one that overlaps an existing direction is refused in the UI, with the reason shown.

## One word source

Move `storyboardWords` from `ToolExecutor+Storyboard` to `EditorViewModel+Storyboard`. The modal and both tools then share one word list, so the range you see and select is exactly the range the writer validates against. The `TranscriptTools.timelineTranscript` transform runs `@concurrent` over an `agentProjectState` snapshot. The result is applied only if `hasSameWordMapping` still holds.

## UI (`Sources/Videro/Storyboard/`)

- **`StoryboardBriefView.swift`** replaces `emptyState`. Layout, top to bottom:
  - the transcript
  - the direction composer
  - the directions list
  - the footer holds a **Cover** picker and the Create button. The picker replaces today's "Selected range only" checkbox and has three choices:
    - **Whole video**, the default
    - **Selected range**, shown only when there's a valid timeline selection
    - **Only my directions**, enabled once there is at least one direction

    Under the first two, every direction is still a required part. The picker's state is view state and resets when the sheet opens.
- **`TranscriptSelectionView.swift`** is a read-only, selectable `NSTextView` (via `NSViewRepresentable`). Native text selection gives drag, Shift-click, keyboard selection, scrolling and VoiceOver for long transcripts with no custom gesture code.
  - The selection snaps outward to whole words.
  - Existing directions show as tinted ranges, and clicking one selects it.
  - Snapping uses a pure function from character range to word range, built from per-word character offsets made with the attributed string.
- **Composer:**
  - a caption showing the selected time range and the quoted line, rendered verbatim
  - a multi-line "Describe the graphic" field
  - a **Template** button that opens a popover grid from `MotionTemplateCatalog`, filtered to the timeline's orientation and reusing `TemplateThumbnail`
  - **Add Direction**, enabled once there is a selection plus a description, a template, or both
- **Directions list:** each row shows the quoted line, a template chip, the description and Remove. A stale row shows "Timeline changed". Create stays disabled until the stale row is removed or reselected.
- **No transcript yet:** the brief shows **Transcribe** with progress. The task is owned by the view through `.task`, so closing the sheet cancels it.
- **Once the board has parts,** the brief is hidden. A part made from a direction shows a small "Your direction" line with the instruction on its card.
- All copy uses `L10n.string`, and user text is shown verbatim. All values come from `AppTheme`; new sizes go in `AppTheme.Storyboard`. Run `scripts/localization/sync.sh` afterwards.

## Agent contract

- **`get_storyboard`** adds `directions: [{id, startFrame, endFrame, line, instruction, template?, coveredBy?, stale?}]`.
- **`write_storyboard`:** `NewPart` adds an optional `direction` key. All checks run before anything changes:
  - the direction exists and isn't stale
  - the part's range covers the direction's range
  - if the direction names a template, every option in that part uses that template
  - only one part per direction
  - **when the board is created, every direction must be covered.** Otherwise the write is refused and the missing IDs are listed. That avoids a success-looking receipt that leaves something out.
  - with `directionsOnly`, any new part without a `direction` is refused
- **`get_storyboard`** also returns `directionsOnly`.
- **`requestStoryboard(cover:)`** takes `.timeline`, `.selection` or `.directions`. It sets `directionsOnly` before sending, then sends one fixed prompt per case:
  - **Whole video:** "Create a storyboard for this timeline, including my N directions."
  - **Selected range:** "Create a storyboard for frames A to B, including my N directions."
  - **Only my directions:** "Create a storyboard of only my N directions."

  The agent reads the directions through `get_storyboard`, so they never need to fit in the chat text.
- **Skill** (`Resources/Skills/storyboard/SKILL.md`): before building, call `get_storyboard`. Each direction gets its own part, linked with `direction`. A direction's template and description beat the profile. With a template and no description, fill the template's copy from the spoken line.

## Edge cases

| Case | Behaviour |
|---|---|
| Timeline edited after directions were added | The row is marked stale and Create is disabled. The writer refuses stale directions. |
| Template doesn't fit the timeline's orientation | It is filtered out of the picker. The writer already checks template IDs. |
| Overlapping selection | Add is refused with "Overlaps D2". |
| Selection crosses a clip boundary | Allowed: frames are timeline frames. |
| Agent busy, or no model connected | Create is disabled, as it is today. |
| Sheet closed mid-transcription | The task is cancelled and nothing is committed. |
| Board belongs to another timeline | The brief isn't shown. The existing banner applies. |
| Selected range plus directions outside that range | The directions are still covered: they were asked for explicitly. |
| Agent removes a direction's part | The write is refused: after every write, each direction has exactly one live part. |
| Only my directions, then every direction is removed | The choice disables itself and the picker falls back to Whole video. |
| Agent fails to cover a direction | The write is refused and the missing IDs are named. The agent retries in the same turn. |

## Build order (each step ships working)

1. **Model, contract and skill (done).** `directions` and `directionsOnly` on the model, the writer validation, the `get_storyboard` payload, the tool descriptions and the skill.
   - Unit tests cover:
     - coverage, template match, unknown and duplicate directions
     - stale directions
     - `directionsOnly`
     - refusing removal of a direction's part
     - `startOver` keeping or dropping the brief
   - The MCP test seeds directions, then checks that uncovered and wrong-template writes are refused, the covering write reads back with `coveredBy`, and `directionsOnly` refuses an extra part.
2. **Brief UI with descriptions only (done).**
   - `TranscriptSelectionView` (a read-only `NSTextView` that snaps every selection to whole words) and the snapping test.
   - `StoryboardBriefView`: the composer (refuses overlaps), the directions list, the Cover picker and Create.
   - `EditorViewModel.storyboardTranscript(transcribing:)` is the one word source for the sheet and both tools. The sheet reads cached transcripts only, and transcribes when you click **Transcribe**.
3. **Template picker popover (done).** The Profiles `TemplatePicker` moved to `MediaPanel/TemplatesTab/` with an orientation filter, and the composer and Profiles both use it. A direction needs a description, a template or both. Rows show a template chip, and a part's card shows "Your direction".

4. **Own entry point (done).** The toolbar's **Storyboard** button opens the board, or a plain Create when there is none. **Plan Storyboard from Transcript** opens the brief. If the active timeline already has directions, Storyboard opens the brief too. The brief transcript starts each sentence on a new line.

## Skipped (add when needed)

- Adding directions to a board that already has parts. For now, Create starts the board from the brief.
- Directions that point at footage or effects. Templates and descriptions only, as asked.
- Agent tools that write directions. The brief is the user's instruction to the agent.
