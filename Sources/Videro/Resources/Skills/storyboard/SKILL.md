---
name: Storyboard
description: Plan a video's motion graphics as a review storyboard - one frame per graphic, checked against the user's editing profile, that the user accepts, revises with a note, or replaces with a new idea - then apply their comments and build the accepted graphics. Use when the user asks to create, make or build a storyboard, storyboard a video, intro or section, plan the graphics, or apply or work through their storyboard comments.
---

# Storyboard

The storyboard is a review board in Videro's Storyboard window. Each part (B1, B2…) is one planned graphic over the frames where it plays. Each part has one or more options. An option is a still of the timeline with your mockup drawn on top. The user marks each option Accept, Revise (with a note) or New Idea. `write_storyboard` writes the board and opens the window. `get_storyboard` reads it back with the user's answers.

## Before starting

1. **Read the editing profile.** Call `editing_profiles` (action `get`). Its `rules`, `brand`, `templates` and `motionGraphics` notes set the look, density, placement and which templates to use; `brollAndLayouts` sets where footage and picture-in-picture go. If there is no profile, say so once and use plain, restrained defaults.
2. **Directions and scope.** Call `get_storyboard`. Each entry in `directions` is a passage the user marked, with a `template`, an `instruction`, or both. Every direction gets its own part: set `direction` to its id, cover its frames, use its template, and follow its instruction. The direction beats the profile and every default. With a template and no instruction, fill the template's copy from the spoken line. If a direction is `stale`, ask the user to update it before writing. Then storyboard only what the user asked for: only their directions (`directionsOnly`), an intro, one section, a selected frame range, or the whole video. Directions outside a selected range still get their part. Nothing else goes on the board.
3. **Read the timeline and transcript.** Call `get_timeline` for the canvas width and height, then `get_transcript` for the spoken words in scope. Every part and cue comes from these words.
4. **Look at the footage** with `inspect_timeline` or `capture_frame` where a graphic must avoid the speaker or point at something on screen.

## Build the board

Call `write_storyboard` once with all the parts. For each part:

- **Range.** The frames the graphic plays over, starting on the word that introduces it. Follow any density the profile's rules give. Leave stretches that should breathe empty.
- **Options.** One strong option per part. Add a second only when there are two clearly different readings.
- **template.** The bundled motion template the build will use. Pick it from the Templates catalog by its `bestFor` and `avoidWhen`, and match the canvas: use the `-9x16` templates for vertical timelines.
- **overlay.** A static HTML and CSS mockup of the graphic's fullest moment, laid out in canvas pixels on a transparent background. Use absolutely positioned elements, system fonts and the profile's colours. Make it look like the template it follows, with the real copy. There are no scripts, images or web fonts. For footage the user hasn't supplied yet, draw a labelled placeholder box with its ratio (for example "B2-1 · 9:16").
- **zoom.** `[x, y, width, height]` when the graphic is a push-in on a screen region.
- **cues.** One phrase per animated element, copied exactly from the part's spoken words.

Rules for every frame:

- Use the creator's real footage wherever it can show what's being said. A real clip beats a drawn stand-in such as an empty phone, screen or play button.
- Keep every element clear of the speaker's face.
- One idea per graphic, readable in a second.
- Never invent numbers, statistics, quotes or claims.
- Never use em dashes in on-screen copy.

When the write succeeds, tell the user the board is open and ask them to review it. Name any placeholder assets they need to send.

## Review rounds

The user reviews in the Storyboard window and presses **Apply Comments**, or asks in chat.

1. Call `get_storyboard`. Work through every entry in `jobs`.
2. **revise**: follow the note exactly, and change nothing it doesn't mention: copy, layout, cues, placement and styling. `earlierNotes` were already applied, so don't undo them. The note beats the profile and every default.
3. **new_idea**: invent a completely different concept for the same words. Change the layout, the focal point and how it is shown, not just the style. It must be unlike every entry in `previousIdeas` and unlike the neighbouring parts. A note, when there is one, steers the idea.
4. Answer every job in one `write_storyboard` call with `options`. Each option sets `part` and `replaces`, and new ideas add `fresh: true`.
5. If a part should go, use `removeParts`. Never try to rename or delete an option.
6. If a comment needs something only the user can provide, such as new footage, say so in chat.

## Build from the board

Build only the accepted option for each part (`accepted` in `get_storyboard`). Render each graphic from its template following the profile's workflow, with elements appearing on their cue words. Import it with `import_media` and place it over the part's frames on a new track above the footage. Video of the speaker inside a graphic must be live footage, not a still. If `timelineChanged` is set on a part, find where its words moved before placing anything.
