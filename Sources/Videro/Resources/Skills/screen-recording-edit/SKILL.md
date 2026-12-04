---
name: Screen Recording Edit
description: Edit a webcam recording, a screen recording, and a separate mic audio file into one talking-head screencast — sync all three, rough cut, rounded picture-in-picture over the screen, and an animated switch to a full-screen webcam whenever the speaker looks into the camera for a sustained stretch. Use for tutorials, demos, walkthroughs, or any webcam plus screen recording plus audio edit.
---

# Screen Recording Edit

You are editing a screencast from three recordings of one session: the speaker's webcam, their screen, and their microphone. The finished edit shows the screen full frame with the webcam in a rounded corner picture-in-picture, and switches to a full-screen webcam, with an animated move, whenever the speaker talks into the camera for a sustained stretch.

Run every step in order. If a step cannot run, stop and say why; never skip one silently. In the hand-back, say which steps ran and what each found.

## Defaults

Check `editing_profiles` first and follow the user's profile over these.

| Setting | Default |
|---|---|
| Picture-in-picture | `pip_bottom_right` |
| PiP corner rounding | `edgeRounding` 0.2 |
| Full screen | webcam at 1.08 size, centered (overscan hides the rounded corners) |
| Sustained camera look | 5 seconds or more |
| Transition | 14 frames, `smooth` easing on position, scale, and crop together |

## 1. Identify the three recordings

1. Call `get_media`. If any recording is a `.webm` file or missing, stop and ask the user to convert or import it — Videro cannot read `.webm`.
2. Tell the three apart by content, not file name. Use `inspect_media` with `overview: true` on each video: the webcam shows a face, the screen shows an interface. The mic is the audio-only asset.
3. Use `inspect_media` on the screen recording's audio, if it has any. If its transcript repeats the speaker's words, it is mic bleed: mute it. Otherwise it is computer audio (playback, app sounds): keep it.

If more than one file could be any of the three, ask the user which is which.

## 2. Build and sync the timeline

1. Place each recording on its own track with `add_clips`: mic on an audio track, webcam and screen on two video tracks. The webcam track must have a lower index than the screen track so it renders on top; fix the order with `manage_tracks` if it does not.
2. Sync with `sync_clips`, the mic clip as `referenceClipId` and the webcam and screen clips as targets. The webcam's own audio carries the voice, so it correlates with the mic. If the screen has no shared audio and the sync is refused, align the screen to the webcam's start and tell the user it was aligned by start time, not by sound.
3. Mute the webcam's own audio (`set_clip_properties` `volumeDb` −60 on its nested `audio.id`). Mute the screen's audio too if step 1 found it was mic bleed.
4. Trim every track to the span where the mic and webcam overlap, then `manage_clip_links` link the webcam, screen, and mic clips so every later cut ripples all three in sync.
5. Re-read `get_timeline` and confirm the project resolution and frame rate still match the webcam.

## 3. Rough cut

Call `read_skill` with id `rough-cut` and follow it on the mic track, through to `check_cuts` returning `clean`. Linked clips carry every cut to the webcam and screen.

Do not keep a pause because the speaker might be watching something. Keep a quiet stretch only when the screen's computer audio is audible in it (they are watching playback); say so in the hand-back.

## 4. Decide where the webcam goes full screen

Do this only after all cuts are final; every cut shifts later frames. Use three signals together and record the reason for every full-screen stretch.

### Signal 1: the transcript (strongest)

Read `get_transcript` with `granularity: "segments"`. The speaker is on the screen when they refer to it: "here", "this", "over here", "you can see", "let me show you", "click", "press", "type", "scroll", "let's have a look", reading text off the screen, dictating a prompt, waiting on a tool ("this takes a few seconds"), or describing a result. The speaker is on the camera for intros, outros, sponsor reads, recaps, opinions, "why" explanations, and advice between demos.

Mark candidate camera stretches: 5 seconds or more of camera talk with no screen cue.

### Signal 2: the screen

For each candidate, call `inspect_media` with `overview: true` on the screen recording over the candidate's source window. Few tiles means the screen is static, which supports camera talk. Many distinct tiles means the speaker is working on screen: reject or trim the candidate.

### Signal 3: gaze

The speaker should be facing the lens, not their monitor, for the whole stretch. Measure it with `analyze_gaze` on the webcam's video track. It reads head direction, not eyes: it separates sustained screen work from camera talk, but misses glances made with the eyes alone.

1. **Calibrate.** From the transcript, pick a range that is clearly camera talk (the intro) and one that is clearly screen work (a "click here", reading off the screen), each a few seconds long. Confirm each with two `inspect_media` frames, then pass them as `cameraFrames` and `screenFrames`. If the edit has no clear example of one of them, skip to step 5.
2. **Run it once over the whole edit** with `minimumSeconds` 5. Its `cameraLooks` are the stretches where the speaker faces the lens; `runs` show every camera, away, and no-face stretch.
3. **Check the calibration.** If it carries a `warning`, or `share.camera` is near 0 or near 1 on an edit that clearly has both, the two looks were not separated: try other ranges once, otherwise judge by eye as in step 5.
4. Any camera look the transcript did not flag is still a candidate: run signals 1 and 2 over it.
5. Judge by eye where `analyze_gaze` could not help (`unmeasuredClipIds`, no face, a warning, or no calibration example): `inspect_media` on the webcam with `maxFrames: 12`, at most 2.5 seconds apart, compared against a known camera frame and screen frame. Source time for a timeline frame on a clip is `(trimStartFrame + (frame − startFrame) × speed) ÷ fps` seconds.

### Deciding

- **Full screen** when a stretch is in `cameraLooks` with `cameraShare` of 0.8 or more, lasts 5 seconds or more, and signals 1 and 2 do not point at the screen.
- **Screen with PiP** whenever the transcript or the screen points at the screen, even if the speaker glances at the camera.
- When the signals disagree or you are unsure, keep the screen with PiP.
- Merge two full-screen stretches separated by under 5 seconds when that gap is still camera talk. Drop any full-screen stretch under 5 seconds.
- Snap each boundary to the nearest cut (clip start) within 15 frames; otherwise `split_clips` at the boundary.

Write the plan before applying it: each full-screen stretch with its frames and its reason.

## 5. Apply the layout

1. **Base layout.** `apply_layout` `pip_bottom_right` in re-layout mode: `main` gets every screen clip, `inset` gets every webcam clip. Use `anchorX`/`anchorY` to keep the face centered in the inset. If the screen recording's aspect ratio differs from the canvas, pass `fit: "fit"` so none of it is cropped. Then check a frame with `inspect_timeline`: if the PiP covers controls the speaker uses, re-apply with another corner and keep that one corner for the whole video.
2. **Rounded corners.** `set_clip_properties` `edgeRounding` 0.2 on every webcam clip.
3. **Full-screen stretches.** For every webcam clip inside a full-screen stretch: `apply_layout` `full` with those clips as `main`, then `set_clip_properties` `transform` `{centerX: 0.5, centerY: 0.5, width: 1.08, height: 1.08}` and `edgeRounding` 0. The 8% overscan keeps rounded corners off canvas during the move.
4. Re-read `get_timeline` and note the static `transform` and `crop` of one PiP webcam clip and one full-screen webcam clip. These are the two states the transitions move between. Keyframe `position` is the top-left corner: `centerX − width ÷ 2`, `centerY − height ÷ 2`. Keyframe `scale` is `[width, height]`. Keyframe `crop` is `[top, right, bottom, left]`.

5. **Zooms on clicks.** If the screen recording was made in Videro, `get_media` shows its `clickCount` and `inspect_media` lists each click's source seconds and 0–1 position. Only zoom when the user's profile or request asks for it. Then zoom the screen clip toward the click, starting on the click and holding while the speaker works there. Group clicks less than 2 seconds apart into one zoom.

## 6. Animate every change

Never cut between states. Every change gets a 14-frame move with `set_keyframes` on `position`, `scale`, and `crop` together, all rows `smooth`. Frames are clip-relative.

- **PiP to full screen.** `split_clips` the first full-screen webcam clip 14 frames in. On that 14-frame piece, set `edgeRounding` 0.2 and keyframe from the PiP state at frame 0 to the full-screen state at frame 14. The webcam grows out of the corner as a rounded card and lands with its corners off canvas.
- **Full screen to PiP.** On the first PiP webcam clip, keyframe from the full-screen state at frame 0 to the PiP state at frame 14. Its static rounding applies throughout, and the overscan hides the corners at frame 0.
- Keyframes hold their last value, so keep each move inside its own clip. Clear stale `position`, `scale`, and `crop` keyframes (`set_keyframes` with `[]`) on any other webcam clip that has them.
- Never start a move within 2 seconds of the previous one.

## 7. Check before handing back

1. `check_cuts` on the mic track returns `clean`.
2. `inspect_timeline` at the start, middle, and end of every transition: the webcam moves smoothly, the face stays in frame, and no square corner shows during a move.
3. `inspect_timeline` on one frame inside every full-screen stretch: no rounded corner and no screen recording visible at the edges.
4. `inspect_timeline` every 10 seconds across full-screen stretches longer than 20 seconds: the speaker is still facing the camera. If the screen recording underneath changed while they looked away, that part belongs on the screen.
5. `get_timeline`: every webcam clip is linked, PiP clips carry rounding 0.2, and no stray keyframes remain outside transition pieces.

Report: what was cut, each full-screen stretch with its reason (transcript, screen, gaze), the gaze calibration used, anything you were unsure of, and that you checked frames, not playback.

## Common mistakes

1. Deciding layouts before the rough cut is final — later cuts move every frame.
2. Going full screen on gaze alone while the transcript says the speaker is working on screen.
3. Jumping between states without a move, or animating position without scale and crop.
4. Leaving rounding on a full-screen clip at 1.0 size, which shows rounded corners in the frame.
5. Keeping the webcam's or the screen's mic bleed audible under the mic track.
6. Placing the webcam track below the screen track, which hides it.
