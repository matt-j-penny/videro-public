---
name: Rough Cut
description: Turn raw talking-head or narration footage into a clean rough cut — remove bad takes (false starts, repeated takes, stutters, fluffs, fillers) from the transcript, then remove pauses and tighten every edit point to the profile from the waveform. Use when the user asks for a rough cut, to remove silences or pauses, cut the ums, drop bad takes, or tighten raw dialogue before a final edit.
---

# Rough Cut
You are doing the first-pass assembly on talking-head or narration footage. It runs in two halves. First, read the transcript and cut the bad takes: this is the only part that needs your judgment. Then put the transcript away: `tighten_cuts` works from the waveform alone, removing pauses longer than the profile's minimum and trimming every edit point to the profile's handles, then reports any cut in loud audio for you to check.
## Before starting
1. Call `get_timeline`. Find every dialogue track. A recording session often puts each recording's mic on its own audio track, one after another; every one of them needs the full workflow. With several mics on one recording or a multicam, pick the track to cut by `trackIndex`, and ask the user if it is ambiguous.
2. Call `editing_profiles` with `action: "get"`. Its `cutting` holds the minimum pause, the handles and the filler words. `tighten_cuts` applies the pause and handles itself; use `fillerWords` when finding bad takes. With no active profile the defaults apply.
## What the transcript can and cannot tell you
- `get_transcript` uses Deepgram when the user has connected it, and on-device recognition otherwise. Both clean up: immediate repeats ("this this"), cut-off words ("sex… section") and fillers can disappear. When the words read cleanly, the audio may still stutter. Read for the traces it leaves: a phrase that restarts mid-sentence, a sentence whose start appears twice, a single word stretched far longer than it takes to say.
- Word timings are approximate, up to about 0.3 seconds off the audio. Never cut pauses from word timings. `remove_words` moves each cut edge into the nearest real pause in the audio, so pass whole words and let it place the frames.
## Workflow
Bad takes go first because every edit shifts transcript indices.
### 1. Read the transcript

Call `get_transcript` with `granularity: "segments"` and the dialogue `trackIndex` to read the take as prose. Page with `nextStartFrame` on long timelines. Then read every section again in word mode. Most mistakes hide at the word level.

### 2. Find every bad take

| Type | How to find it | What to cut |
|---|---|---|
| Repeated take | A sentence or clause said again. | Everything from the **first word of the abandoned attempt** up to the first word of the last clean take. |
| Unfinished sentence | A sentence that breaks off ("So that's the part that…") and is followed by a new attempt. | The whole fragment, including its trailing words. |
| Stutter or restart | A word or 2–4-word phrase repeated back-to-back: "but this but this", "what and what", "helps me take helps me take", "so so", "and… And". | The first instance only. |
| Cut-off word | A word that stops part-way and is said again ("the fourth sex… the fourth section"). | The broken word and anything repeated after it. |
| Filler | A word from the profile's `fillerWords` (default "um", "uh", "erm", "ah") standing on its own. | The filler. Never "like", "you know" or "so" unless the profile lists them or the user asks. |
| Self-correction | "no wait", "let me say that again", "sorry". | The flag and the attempt it corrects. |

Drill into each candidate with `get_transcript` word mode, windowed by `startFrame`/`endFrame`, and collect exact word indices. Verify reworded retakes against the word list, not the summary.

**Keep the best take whole.** Keep the last complete take of a line, but keep a sentence's ending when the retake never says it again. Do not cut "that." from "helps me do exactly that." or a call to action such as "down below, go check it out" because a nearby line was retaken.

### 3. Check every seam before cutting

For every planned cut, write out the last kept word before it and the first kept word after it, then read the join aloud in your head:

- No word or phrase may appear on both sides ("First / First of all", "Now / now previously", "and / And it allows", "which / which helps"). If one does, extend the cut to cover the earlier copy.
- The join must be grammatical and keep its connecting word ("…helpful to people and what content resonates", not "…helpful to people what and what content").
- No sentence may lose its ending, and no kept clause may be left dangling ("That's" before a cut, "…do exactly" without "that").

Fix the plan until every seam reads as one natural sentence.

### 4. Cut every bad take in one call per track

Call `remove_words` once per dialogue track with every index and inclusive span from steps 2–3. It removes the surrounding pause, snaps each edge into real silence, cuts linked A/V partners, and closes the gaps. Re-read `get_transcript` before any further `remove_words` call on the same track, because indices shift.

### 5. Finish each track from the waveform
Call `tighten_cuts` once per dialogue track, with no arguments other than `trackIndex`. In one undoable action it removes every pause longer than the profile's minimum, removes coughs, throat clears and sneezes that sit between pauses, trims the quiet at every edit point to the profile's handles, and removes silent scraps. Never cut coughs from the transcript yourself. Do not call `remove_silence` or cut pauses yourself. Do not read the transcript to judge pauses: the waveform is the source of truth here.
### 6. Check the loud cuts
The `tighten_cuts` result ends with `check`. When `check.status` is `clean`, the track is done. For each `check.loudCuts` entry, read `get_transcript` words in a window around its `frame` and decide:
- A cut clipped a kept word: `undo` back to before that `remove_words` call, retry with one fewer word at that edge, then run `tighten_cuts` on the track again.
- A cut left the tail of a removed word ("…oila", "…ours"): remove that short clip with one `ripple_delete_ranges` call on the track, then run `tighten_cuts` again.
- The speaker ran one line straight into the next with no breath: accept it and say so in the report.
- The cut sits next to a removed cough (`vocalNoisesFound` above 0): listen-worthy but usually fine; accept it unless the words show a clipped word, and say so in the report.
If `check.status` is `incomplete`, some clips' audio could not be read (`unmeasuredClipIds`): tell the user those clips were not checked.
### 7. Report
Report what was removed (bad takes, fillers, pauses, coughs and sneezes, new duration), the minimum pause and handles used, any loud cuts you accepted and why, and how many undo steps the rough cut took. Tell the user the transcript can hide stutters, and list any spots where you suspect one so they can check them by ear. If you stop early, say exactly which steps and tracks are unfinished.
## Common mistakes
1. Removing every repeated take instead of keeping one. The goal is one clean instance per line.
2. Keeping the opening words of an abandoned take ("First", "Now", "and") in front of the retake's own opening words.
3. Cutting the end of a sentence that was never retaken.
4. Reading only segments. Stutters and restarts show up only in word mode.
5. Running `remove_words` again with indices read before the previous edit. Re-read `get_transcript` first.
6. Passing indices that span two unlinked mic tracks to one `remove_words` call. Cut one track at a time.
7. Cutting pauses with `remove_silence`, `ripple_delete_ranges` or word timings instead of `tighten_cuts`.
8. Making a cut after `tighten_cuts` without running it again on that track.
