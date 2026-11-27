---
name: Rough Cut
description: Turn raw talking-head or narration footage into a clean rough cut — remove bad takes (false starts, repeated takes, fluffs) and dead air. Use when the user asks for a rough cut, to remove silences or pauses, cut the ums, drop bad takes, or tighten raw dialogue before a final edit.
---

# Rough Cut

You are doing the first-pass assembly on talking-head or narration footage: drop bad takes, strip dead air, leave a clean cut ready for a polish pass. This is mechanical, not creative — every cut must be justified by the transcript, every pause cut must come from Videro's audio measurement, not a guess, and no rough cut is done until `check_cuts` comes back clean.

## Before starting

1. Call `get_timeline`. Identify the dialogue track. With several mics or a multicam, pick the track to cut by `trackIndex`, and confirm with the user if it is ambiguous.
2. Check `editing_profiles` for the user's pacing preferences and follow them over the defaults below.
3. Defaults when the user states no preference: `cutAggressiveness` `balanced`, minimum pause `0.4` seconds, speech padding `0.12` seconds. Natural pauses for emphasis should survive; only dead air goes.

## Why transcript and speech detection, not loudness

A fixed loudness threshold breaks on real footage: a music bed, room tone, or camera noise sits close to speech level, so real dead air fragments into short blips that never get cut, while raising the threshold clips the first consonant of the next word elsewhere. Videro avoids both:

- `get_transcript` separates speech from non-speech on-device. Each word row is `[index, text, startFrame, endFrame]`, and the span from one word's end to the next word's start is non-speech regardless of what plays under it.
- `remove_silence` cuts only non-speech runs that sit well below the recording's own speech level, so music beds and loud ambience are never cut.
- `remove_words` snaps each cut to the surrounding pause, so survivors are not clipped or double-spaced.
- `check_cuts` measures the finished track against the recording's own levels and reports edit points in loud audio and quiet stretches that were left behind.

Never hand-cut dead air with `ripple_delete_ranges` from frame guesses. Use it only for a pause `check_cuts` reported, or a span the user points at.

## Workflow

Work in this order. Bad takes go first because every edit shifts transcript indices, and `remove_silence` needs no transcript.

### 1. Read the transcript

Call `get_transcript` with `granularity: "segments"` (and the dialogue `trackIndex`) to read the take as prose. Page with `nextStartFrame` on long timelines.

### 2. Find every bad take

| Type | How to find it |
|---|---|
| Repeated take | Consecutive sentences that say the same thing again. Keep the **last** clean instance; remove every earlier attempt. |
| Unfinished sentence | A sentence that breaks off with no ending or trails into a filler, followed by a new sentence covering the same ground. |
| Fluff or mistake | Stutters, false starts ("I— I think"), self-corrections ("no wait, let me say that again"), or an explicit flag ("sorry, let me redo that"). |

Drill into each candidate with `get_transcript` word mode, windowed by `startFrame`/`endFrame` around the segment, and collect the exact word indices. Verify reworded retakes against the word list, not the summary.

Use the gaps between words as evidence: a long gap before a re-said line usually marks where the speaker stopped and restarted, while a retake with no gap ran straight on. Gaps help you find takes; they are not cut ranges — leave pause removal to `remove_words` and `remove_silence`.

### 3. Cut every bad take in one call

Call `remove_words` once with every index and inclusive span collected in step 2, on one track. It removes the surrounding pause, cuts linked A/V partners, and closes the gaps. Use `matches` only when the user wants every "um"/"uh" gone; never pass broad words like "like" unless asked.

### 4. Remove dead air

Call `remove_silence` for the same track or clips, passing `minimumPauseSeconds` and `speechPaddingSeconds` only when they differ from the user's controls. This catches leading and trailing dead air and long mid-take pauses. If it reports no dead air on footage that clearly has some, speech analysis may still be running — wait a moment and retry once.

### 5. Check every cut and pause

Call `check_cuts` on the dialogue track with the same minimum pause you used in step 4. Fix everything it reports, then call it again. Repeat until `status` is `clean`.

- **`loudCuts`** — the audio is loud right at an edit point, so a word is probably clipped. Read `get_transcript` words around `frame`. If the cut came from `remove_words`, `undo` back to it and retry with corrected indices (often one more or one fewer word at the edge). Accept a loud cut only when the words show the speaker ran one line straight into the next with no breath, and say so in your report.
- **`longPauses`** — a quiet stretch speech detection missed. Read `get_transcript` over `startFrame`–`endFrame`. If no word falls inside, cut it with one `ripple_delete_ranges` call on the dialogue `trackIndex`, covering every confirmed pause and leaving about 0.1s of quiet on each side. If a word does fall inside, it is soft speech: leave it.
- **`incomplete`** — some clips' audio could not be read (`unmeasuredClipIds`). Tell the user those clips were not checked.

### 6. Verify the transcript

Re-read `get_transcript` in word mode and read it end to end:

- Every line should appear once, in its best take.
- No half words or orphaned fragments at the seams.
- No sentence lost that the user did not ask to cut.

Report what was removed (number of bad takes, dead air removed, new duration), any loud cuts you accepted and why, and how many undo steps the rough cut took.

## Common mistakes

1. Removing every repeated take instead of keeping one — the goal is one clean instance per line.
2. Running `remove_words` again with indices read before the previous edit — re-read `get_transcript` first.
3. Passing indices that span two unlinked mic tracks to one `remove_words` call — cut one track at a time.
4. Cutting pauses by eye with `ripple_delete_ranges` instead of `remove_silence`, or cutting a `check_cuts` pause without confirming no word falls inside it.
5. Reporting the rough cut as done before `check_cuts` returns `clean`.
6. Choosing `tight` when the user did not ask for snappy pacing — it can feel clipped on narration.
