import Foundation
import MCP

enum ToolDefinitions {
    static let all: [AgentTool] = [
        SharedToolDefinitions.getTimeline,
        AgentTool(
            name: .inspectTimeline,
            description: "See the composited timeline — what the user actually sees in the preview at a given frame: all video tracks stacked with their transforms, opacity, crop, edge softness, edge rounding, and keyframes applied, plus text and caption overlays baked in. Use this to verify your edits landed (a PIP's position, a title's placement, layer order) — inspect_media shows the raw source asset, not the cut.\n\nFrames are project frames (from get_timeline). Pass a single startFrame for one composited frame; add endFrame to sample maxFrames evenly across [startFrame, endFrame) for a transition or sequence. Frames past content render black. Each image carries a 0–1 coordinate grid over the canvas (origin top-left) and its frame number burned into the top-left (f157). Metadata lists, per rendered frame, the clip ids visible on screen top-down (caption clips as their captionGroupId) — so what you see maps straight back to the clips to edit.",
            inputSchema: objectSchema(
                properties: [
                    "startFrame": ["type": "integer", "description": "Project frame to render (default 0). With no endFrame, a single frame is returned."],
                    "endFrame": ["type": "integer", "description": "Optional. Sample maxFrames evenly across [startFrame, endFrame) instead of one frame."],
                    "maxFrames": ["type": "integer", "description": "Frames to sample when endFrame is set (default 6, max 12)."],
                ]
            )
        ),
        SharedToolDefinitions.createTimeline,
        SharedToolDefinitions.setActiveTimeline,
        AgentTool(
            name: .setPlayhead,
            description: "Moves the active timeline's playhead to a project frame, as clicking the ruler does, so the preview shows that moment. Use it to show the user a cut or graphic you changed, or before add_template, which places at the playhead by default. get_timeline reports the current playhead as currentFrame. Not undoable and changes nothing in the project.",
            inputSchema: objectSchema(
                properties: [
                    "frame": ["type": "integer", "minimum": 0, "description": "Project frame, from 0 to the timeline's totalFrames."],
                ],
                required: ["frame"]
            )
        ),
        AgentTool(
            name: .manageTimelines,
            description: "Lists, renames, or deletes the project's timelines — the same operations as the timeline tab bar. action='list' (default) returns every timeline with timelineId, name, settings, and which one is active. action='rename' takes timelineId and name. action='delete' takes timelineIds and removes those timelines in one undoable step; deleting the active timeline switches to another one (re-read get_timeline), the last remaining timeline can't be deleted, and nest clips that still reference a deleted timeline render black (reported in warnings). Use create_timeline to add or duplicate a timeline and set_active_timeline to switch.",
            inputSchema: objectSchema(
                properties: [
                    "action": ["type": "string", "enum": ["list", "rename", "delete"], "description": "list (default), rename, or delete."],
                    "timelineId": ["type": "string", "description": "rename: the timeline to rename."],
                    "name": ["type": "string", "description": "rename: the new name."],
                    "timelineIds": ["type": "array", "items": ["type": "string"], "description": "delete: the timelines to delete."],
                ]
            )
        ),
        SharedToolDefinitions.manageMarkers,
        SharedToolDefinitions.setProjectSettings,
        SharedToolDefinitions.exportProject,
        SharedToolDefinitions.manageExports,
        SharedToolDefinitions.getMedia,
        AgentTool(
            name: .inspectMedia,
            description: "Look at a media asset before referencing or editing it. Images: the image plus dimensions and EXIF. Video: sample frames plus a transcription of the audio track. Audio: transcription. Lottie: frames sampled evenly across the animation (over gray), plus framerate and duration — use this to verify a Lottie you wrote looks and moves right. HTML template: frames sampled across the page plus its canvas, length and sounds; with clipId it shows that clip's own edited page. Sampled frames and stills overlay a 0–1 coordinate grid (origin top-left). Overview storyboards do not include the grid. Transcription is sentence-level segments — [text, start, end] tuples, capped at 400 — in source seconds, or project frames when clipId is set. When capped, pass the returned nextStartSeconds as startSeconds for the next page. Screen recordings made in Videro also list `clicks` in the window: each mouse click's source seconds, its x and y on the same 0–1 grid, and its button. Use them to decide when and where to zoom.\n\nLong media: pass overview=true for a one-image storyboard, read the segments, then re-call with startSeconds/endSeconds to zoom — windowed calls only transcribe that span, so they are fast.",
            inputSchema: objectSchema(
                properties: [
                    "mediaRef": ["type": "string", "description": "Asset ID from get_media."],
                    "clipId": ["type": "string", "description": "Optional. A clip referencing this mediaRef; transcript times come back as project frames for that clip (out-of-range entries dropped)."],
                    "maxFrames": ["type": "integer", "description": "Video, Lottie and template. Sample frame count (default 6, max 12)."],
                    "startSeconds": ["type": "number", "description": "Video/audio. Source-time window start; scopes frames and transcription."],
                    "endSeconds": ["type": "number", "description": "Video/audio. Window end (default: asset duration)."],
                    "wordTimestamps": ["type": "boolean", "description": "Video/audio. Add word-level [text, start, end] tuples (capped at 10000 — most clips return all words at once; narrow with startSeconds/endSeconds only for very long media). Use for word-boundary edits like filler-word removal."],
                    "overview": ["type": "boolean", "description": "Video only. One storyboard grid of visually distinct, timestamped moments instead of frames — far more coverage per token; few tiles means static footage. maxFrames ignored."],
                    "language": ["type": "string", "description": "Optional BCP-47 language tag of the spoken audio (e.g. 'es', 'fr', 'ja', 'zh-Hans'). Defaults to the system language. Specify when the spoken language differs from the system locale — on-device models are language-specific and will produce garbled output if the wrong language is used."],
                ],
                required: ["mediaRef"]
            )
        ),
        AgentTool(
            name: .searchMedia,
            description: "Search the media library by content: what's on screen (visual) and what's said (spoken). Visual matching is semantic and on-device — phrase the query like an image caption ('a wide shot of a harbor at sunset'), not keywords; covers videos and stills. A visual search automatically installs a missing on-device model. Spoken matching layers exact keywords over on-device semantic matching of transcript segments — quote the words said, or paraphrase them; transcripts are created automatically while indexing (and by inspect_media and add_captions), so coverage grows as indexing completes. The two groups rank independently and are never blended. Scores are uncalibrated — use them for ordering only.\n\nHits are source-second ranges (image hits have no time range). To place exactly that moment, pass [startSeconds, endSeconds] straight to add_clips as source — no unit conversion.\n\nAn `index` object appears only while it can explain missing results (status: indexing | downloadingModel | preparing | disabled | failed, with indexedAssets vs indexableAssets). modelDownloadProgress is 0...1 while downloading; modelDownloadError reports the current failure. When present, moments may be incomplete — report that instead of concluding the footage doesn't exist, and don't poll in a loop. No index key means visual search was complete. Spoken results work regardless.",
            inputSchema: objectSchema(
                properties: [
                    "query": ["type": "string", "description": "What to find. Visual: a caption-style scene description. Spoken: the words to match."],
                    "scope": ["type": "string", "enum": ["visual", "spoken", "both"], "description": "Optional. Default both."],
                    "mediaRef": ["type": "string", "description": "Optional. Restrict the search to one asset from get_media."],
                    "limit": ["type": "integer", "description": "Optional. Max hits per group (default 10, max 50)."],
                ],
                required: ["query"]
            )
        ),
        SharedToolDefinitions.importMedia,
        AgentTool(
            name: .captureFrame,
            description: "Capture one video frame as a full-resolution PNG media asset. Use timelineFrame to capture the active timeline's final composited image, including transforms, crop, edge softness, edge rounding, color, effects, text, and captions. Use mediaRef with sourceSeconds to capture an unedited frame directly from a source video instead. Pass the asset's durationSeconds as sourceSeconds to capture its final decodable frame. Exactly one mode is allowed. The returned mediaRef is ready for add_clips or inspect_media. Every call creates one new undoable media asset.",
            inputSchema: objectSchema(
                properties: [
                    "timelineFrame": ["type": "integer", "description": "Project frame in the active timeline. Use this alone for the composited timeline image."],
                    "mediaRef": ["type": "string", "description": "Video asset ID from get_media. Use with sourceSeconds for a raw source frame."],
                    "sourceSeconds": ["type": "number", "description": "Source time in seconds for mediaRef. May equal durationSeconds to select the final decodable frame."],
                    "name": ["type": "string", "description": "Optional media-library name for the captured PNG."],
                ]
            )
        ),
        AgentTool(
            name: .organizeMedia,
            description: "Reorganizes the library in one undoable action: create folders, move items into folders, rename items, delete items. An item is a media asset id (from get_media), a timelineId, or a folder path like 'B-roll/Sunset' — the tool tells them apart. Folders are always addressed by path, never by id; destination paths are created if missing. Arrays apply in order (createFolders, moves, renames, deletes), but item references resolve against the library as it was before the call — only 'into' destinations may name folders the same call creates.\n\nDeleting an asset also removes every clip referencing it (reported as clipsRemoved). Deleting a folder deletes its subfolders and assets; timelines inside move to the root instead. Deleting a timeline leaves nest clips referencing it rendering black (a warning reports how many); the last remaining timeline can't be deleted. Returns only what actually happened — createdFolders, moved, renamed, deleted, clipsRemoved, warnings.",
            inputSchema: objectSchema(
                properties: [
                    "createFolders": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "Folder paths to ensure exist, e.g. ['Hero shots/Takes']. Existing folders are left alone. Rarely needed — moves create folders on their own.",
                    ],
                    "moves": [
                        "type": "array",
                        "description": "Each entry files items into one destination folder.",
                        "items": [
                            "type": "object",
                            "properties": [
                                "items": [
                                    "type": "array",
                                    "items": ["type": "string"],
                                    "description": "Asset ids, timeline ids, and/or folder paths to move.",
                                ],
                                "into": ["type": "string", "description": "Destination folder path; created if missing. Omit to move to the project root."],
                            ],
                            "required": ["items"],
                        ],
                    ],
                    "renames": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "item": ["type": "string", "description": "Asset id, timeline id, or folder path."],
                                "name": ["type": "string", "description": "New display name (a name, not a path — renaming never moves)."],
                            ],
                            "required": ["item", "name"],
                        ],
                    ],
                    "deletes": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "Asset ids, timeline ids, and/or folder paths to delete.",
                    ],
                ]
            )
        ),
        SharedToolDefinitions.addClips,
        SharedToolDefinitions.insertClips,
        SharedToolDefinitions.moveClips,
        SharedToolDefinitions.removeClips,
        SharedToolDefinitions.manageClipLinks,
        SharedToolDefinitions.manageTracks,
        SharedToolDefinitions.splitClips,
        SharedToolDefinitions.rippleDeleteRanges,
        SharedToolDefinitions.swapClipMedia,
        SharedToolDefinitions.setClipProperties,
        SharedToolDefinitions.copyClipSettings,
        SharedToolDefinitions.setKeyframes,
        SharedToolDefinitions.applyLayout,
        AgentTool(
            name: .syncClips,
            description: "Align one or more clips to a reference clip by shifting targets on the timeline — use for dual-system sound (camera + external audio) or multicam. Default mode 'auto' aligns by embedded source timecode when both files carry one (exact, confidence 1.0), falling back to audio cross-correlation otherwise (seeded by capture dates when present); force a method with mode. referenceClipId stays put unless a target would land before frame 0, in which case the whole group shifts right together (reported as shiftedFrames). Returns offsetFrames, confidence (0–1), and method (timecode|audio) per target; refuses weak audio matches. Refused on multicam clips — a group's members are already aligned by its sync maps (manage_multicam).",
            inputSchema: objectSchema(
                properties: [
                    "referenceClipId": ["type": "string", "description": "Clip the others align to. Stays put."],
                    "targetClipId": ["type": "string", "description": "Single clip to align. Use targetClipIds for several."],
                    "targetClipIds": ["type": "array", "items": ["type": "string"], "description": "Clips to align with the reference."],
                    "mode": ["type": "string", "enum": ["auto", "audio", "timecode"], "description": "auto (default): timecode when available, else audio. audio/timecode force that method."],
                    "searchWindowSeconds": ["type": "number", "description": "Optional max ± offset to search in seconds. Omit to search the full feasible overlap."],
                    "minConfidence": ["type": "number", "description": "Minimum audio correlation confidence 0–1 (default 0.5)."],
                ],
                required: ["referenceClipId"]
            )
        ),
        AgentTool(
            name: .manageMulticam,
            description: "Create or ungroup a multicam group. create syncs session media into ordinary stamped timeline clips: one program video track, one audio track per mic, and angle switches through change_cam. Use member kind angle for scratch-camera audio, mic for program audio, and both for a camera whose audio should play. Pin offsetSeconds when correlation cannot align a member. ungroup strips stamps and leaves clips in place.",
            inputSchema: objectSchema(
                properties: [
                    "create": objectSchema(
                        properties: [
                            "members": [
                                "type": "array",
                                "description": "Session source files, at least two.",
                                "items": objectSchema(
                                    properties: [
                                        "mediaRef": ["type": "string", "description": "Media asset id from get_media."],
                                        "kind": ["type": "string", "enum": ["angle", "mic", "both"], "description": "angle = camera scratch audio, mic = audio in the mix, both = camera plus program audio."],
                                        "angleLabel": ["type": "string", "description": "Handle used by change_cam. Default: file name."],
                                        "offsetSeconds": ["type": "number", "description": "Pin this member's group-clock offset instead of correlating."],
                                    ],
                                    required: ["mediaRef", "kind"]
                                ),
                            ],
                            "name": ["type": "string", "description": "Group name. Default: Multicam N."],
                            "master": ["type": "string", "description": "angleLabel or mediaRef whose audio clock defines the group. Default: first mic/both member."],
                            "startFrame": ["type": "integer", "description": "Timeline frame to place the group. Default: timeline end."],
                            "searchWindowSeconds": ["type": "number", "description": "Max ± audio sync search window, seconds (default 240)."],
                        ],
                        required: ["members"]
                    ),
                    "ungroup": objectSchema(
                        properties: [
                            "groupId": ["type": "string", "description": "Group to dissolve; its clips stay put, unstamped."],
                        ],
                        required: ["groupId"]
                    ),
                ]
            )
        ),
        AgentTool(
            name: .changeCam,
            description: "Switch a multicam group's camera angle over timeline frame ranges, full-frame or in a multi-angle layout. Batched entries are one undo step. Ranges where an angle was not recording clamp or skip. Returns switched count, optional clamps/skips/overlayClipIds, and program rows over the touched span.\n\nEach entry is EITHER {range, angle} — full-frame switch — or {range, layout, angles} — PiP/split/grid: angles fill the layout's slots in order (first = the full-frame program slot; fewer angles than slots leaves cells empty), extra angles land as synced overlay clips above the program. A later full-frame entry over the same range clears the layout. Overlay clips are ordinary group clips — restyle with set_clip_properties/apply_layout, remove with remove_clips.",
            inputSchema: objectSchema(
                properties: [
                    "groupId": ["type": "string", "description": "The multicam group (from manage_multicam create or get_timeline's multicamGroups). Or pass clipId."],
                    "clipId": ["type": "string", "description": "Any clip of the group on the active timeline."],
                    "entries": [
                        "type": "array",
                        "description": "Switches to apply, in order. Later entries win on overlap.",
                        "items": objectSchema(
                            properties: [
                                "range": ["type": "array", "items": ["type": "integer"], "description": "[startFrame, endFrame) in timeline frames."],
                                "angle": ["type": "string", "description": "angleLabel to show full-frame. Omit when using layout."],
                                "layout": [
                                    "type": "string",
                                    "enum": VideoLayout.allCases.filter { $0 != .full }.map(\.rawValue),
                                    "description": "Multi-angle layout. Grid cells are rNcN counting from the top-left (r1c1 is top-left, row 1 is the top row); shaped layouts name slots by role.",
                                ],
                                "angles": ["type": "array", "items": ["type": "string"], "description": "angleLabels in slot order for layout; [0] is the program slot."],
                            ],
                            required: ["range"]
                        ),
                    ],
                ],
                required: ["entries"]
            )
        ),
        AgentTool(
            name: .getMulticam,
            description: "Read a multicam group: members (angleLabel, kind, offsetSeconds, confidence, which is master), the current program cut as run-length [angle, startFrame, endFrame) rows in timeline frames, and the track indexes the group occupies. Use it to learn angle labels before change_cam, or to review the cut as one program instead of piecing it together from get_timeline's clips. Window long timelines with startFrame/endFrame.",
            inputSchema: objectSchema(
                properties: [
                    "groupId": ["type": "string", "description": "The multicam group id. Or pass clipId."],
                    "clipId": ["type": "string", "description": "Any clip of the group on the active timeline."],
                    "startFrame": ["type": "integer", "description": "Optional window start for program rows."],
                    "endFrame": ["type": "integer", "description": "Optional window end (exclusive)."],
                ]
            )
        ),
        SharedToolDefinitions.undo,
        AgentTool(
            name: .redo,
            description: "Re-applies the most recently undone action from the editor's shared undo history, whether the user or agent undid it — the same as Edit > Redo. Fails with 'Nothing to redo' once a new edit has been made after the undo. Re-read with get_timeline or get_transcript afterwards. Takes no arguments.",
            inputSchema: objectSchema()
        ),
        SharedToolDefinitions.getTranscript,
        SharedToolDefinitions.removeWords,
        SharedToolDefinitions.removeSilence,
        SharedToolDefinitions.checkCuts,
        SharedToolDefinitions.tightenCuts,
        AgentTool(
            name: .analyzeGaze,
            description: "Measure where the speaker on a webcam track is facing — toward the camera, or away toward their screen, notes, or off frame — across the timeline. Use it to decide when a screencast should switch to a full-screen webcam. It samples the webcam twice a second with on-device face detection and reads each frame's head yaw and pitch.\n\nCalibration is required: cameraFrames is a range where the speaker clearly talks into the camera, and screenFrames a range where they clearly look at their screen. Each pose is judged on the line between those two: on the camera's half it is a camera look (tilting further from the screen still counts), past halfway it is the screen, and more than 20° off the line is looking elsewhere — the last two are reported as 'away'.\n\nIt measures the head, not the eyes. Sustained screen work and camera talk separate well; quick glances made with the eyes alone, and looking up into the lens with the head still tipped down, are missed. Use cameraLooks and their cameraShare for stretches rather than trusting single frames.\n\nReturns, in project frames: cameraLooks — stretches of at least minimumSeconds (default 5) facing the camera, allowing glances away of up to 1 second, each with cameraShare; runs — every [startFrame, endFrame, 'camera'|'away'|'noFace'] stretch, at most 400 with totalRuns when capped; the share of camera, away, and noFace; the calibration (camera and screen head poses in degrees, their separation, and a warning when they are too close to separate); and unmeasuredClipIds for clips whose video could not be read. Confirm with get_transcript before changing a layout. Read-only; long timelines take a while.",
            inputSchema: objectSchema(
                properties: [
                    "trackIndex": ["type": "integer", "description": "The webcam's video track index from get_timeline."],
                    "startFrame": ["type": "integer", "description": "Optional. Analyze from this project frame. Default 0."],
                    "endFrame": ["type": "integer", "description": "Optional. Analyze up to this project frame (exclusive). Default: the end of the track."],
                    "cameraFrames": [
                        "type": "array",
                        "items": ["type": "integer"],
                        "minItems": 2,
                        "maxItems": 2,
                        "description": "[startFrame, endFrame) where the speaker clearly talks into the camera.",
                    ],
                    "screenFrames": [
                        "type": "array",
                        "items": ["type": "integer"],
                        "minItems": 2,
                        "maxItems": 2,
                        "description": "[startFrame, endFrame) where the speaker clearly looks at their screen.",
                    ],
                    "minimumSeconds": [
                        "type": "number",
                        "minimum": 1,
                        "maximum": 60,
                        "description": "Shortest camera look to report in cameraLooks. Default 5.",
                    ],
                ],
                required: ["trackIndex", "cameraFrames", "screenFrames"]
            )
        ),
        AgentTool(
            name: .detectBeats,
            description: "Detect musical beats and downbeats in a media asset's audio, on-device. Returns beats and downbeats in SOURCE seconds (multiply by fps for frame values, same convention as search_media hits) plus estimated bpm. Downbeats mark bar starts — cut on downbeats for edits that land musically; beats are fine for faster montage rhythms.\n\nUse for beat-synced editing: snapping cuts to a music bed, building montages where clip boundaries hit the beat, or timing text/caption entrances to the bar. To place a cut at a beat B on a clip, the timeline frame is startFrame + (B × fps − trimStartFrame) / speed. Works on music; speech or ambience returns few or no beats. Runs locally — no subscription needed.",
            inputSchema: objectSchema(
                properties: [
                    "mediaRef": ["type": "string", "description": "Audio or video asset id from get_media."],
                    "startSeconds": ["type": "number", "description": "Optional. Return only beats at or after this source-media second. The whole file is analyzed once and cached; windowing trims the response, not the work."],
                    "endSeconds": ["type": "number", "description": "Optional. Return only beats at or before this source-media second."],
                ],
                required: ["mediaRef"]
            )
        ),
        SharedToolDefinitions.addTexts,
        SharedToolDefinitions.updateText,
        SharedToolDefinitions.addShapes,
        SharedToolDefinitions.updateShapes,
        SharedToolDefinitions.addCaptions,
        SharedToolDefinitions.applyColor,
        SharedToolDefinitions.setSpeedRamp,
        SharedToolDefinitions.setMasks,
        SharedToolDefinitions.applyEffect,
        SharedToolDefinitions.inspectColor,
        AgentTool(
            name: .denoiseAudio,
            description: "Remove background noise from audio clips using an on-device speech-enhancement model (DeepFilterNet3). strength is a dry/wet mix 0-1: 0 leaves the audio untouched, 1 is fully denoised. Full strength can sound thin or over-gated on real-world recordings, so the default is 0.6. The bake runs in the background — the timeline updates automatically when it finishes; no need to poll. Pass enabled:false to turn denoise off. Undoable.",
            inputSchema: objectSchema(
                properties: [
                    "clipIds": ["type": "array", "items": ["type": "string"], "description": "Audio clip ids from get_timeline."],
                    "strength": ["type": "number", "description": "Dry/wet mix, 0–1 (default 0.6). Lower it if voices sound thin or over-compressed."],
                    "enabled": ["type": "boolean", "description": "Default true. false removes the denoise effect from the clips."],
                ],
                required: ["clipIds"]
            )
        ),
        AgentTool(
            name: .editingProfiles,
            description: """
            The user's editing profiles: saved descriptions of how they like their videos edited. action='list' \
            returns each profile's name and which one is active. action='get' returns one profile \
            in full: pass profile (a name or id), or omit it for the active profile.

            A profile has rules (plain-language rules that always apply), brand (colors as hex and font \
            families), cutting (handleBeforeFrames and handleAfterFrames of quiet kept at each edit point, \
            minimumPauseSeconds, and fillerWords to remove) and templates. The active profile's handles and \
            minimum pause are tighten_cuts' defaults, and its fonts and \
            colors fill in add_texts and add_captions wherever you leave them unset, so pass those only to \
            depart from the profile. Use its brand colors and fonts for graphics and templates too, and pass \
            its fillerWords to remove_words as matches when cutting fillers.

            templates lists library motion templates the user wants used, each with templateId, htmlPath and \
            whenToUse (missing:true when it has left the library). When you plan graphics or a storyboard, or \
            the user asks for an edit where a moment matches a template's whenToUse, use that template before \
            any other. Read htmlPath for its source; whenToUse overrides the catalog's general guidance.

            soundEffects lists the user's own sound effect files, each with an absolute path and whenToUse. \
            When a moment matches a sound effect's whenToUse, bring it in with import_media using that path \
            and place it there, before reaching for any other sound. transitions holds notes (free-form \
            guidance on moving between shots and sections) and templates (transition templates, same shape \
            as templates). Follow the notes for every cut and section change, and use a transition template \
            where its whenToUse fits.

            captions, motionGraphics, musicAndAudio and brollAndLayouts are free-form notes. Follow captions \
            whenever you add or restyle captions, motionGraphics whenever you plan, storyboard or build \
            graphics, musicAndAudio for music, levels and sound, and brollAndLayouts for cutaways, layouts \
            and picture-in-picture. An empty note means the profile is silent there.

            Read the profile before editing whenever the user names one ("edit this with my Shorts profile", \
            "create a video with the Tutorial profile") or asks for their usual style, and follow it for every \
            decision it covers. Where the profile is silent, use your judgement. Works \
            with no project open.
            """,
            inputSchema: objectSchema(
                properties: [
                    "action": ["type": "string", "enum": ["list", "get"], "description": "list (default without profile) or get."],
                    "profile": ["type": "string", "description": "Profile name or id for get. Omit for the active profile."],
                ]
            )
        ),
        AgentTool(
            name: .manageTemplates,
            description: """
            The motion template library: the templates that come with Videro and the user's own. action='list' \
            (default) returns each template's id, name, description (when to use it), canvas width and height, \
            htmlPath (its source page) and mine (true for the user's own); filter with query (matches name and \
            description) and mine=true.

            action='save' adds a new template to the user's own library, so it shows in the Templates tab and can \
            be added to a profile. Use it when the user asks you to create, make or save a template, or to keep a \
            graphic you built for reuse. Pass path (an absolute HTML file, or a folder holding index.html and its \
            assets) or html (the page itself, with no local assets), plus name and description. The page must be a \
            HyperFrames composition whose root sets data-width and data-height; read a bundled template's \
            htmlPath first and follow its structure. Write description as when to use it, so it can be picked later.

            action='update' renames one of the user's own templates or rewrites its description (id plus name \
            and/or description); bundled templates can't be changed.

            action='remove' deletes one of the user's own templates (id) from the library, as Remove from Library \
            does; use it only when the user asks. Library changes are app-wide and not undoable. \
            Works with no project open. To put a template on the timeline use add_template.
            """,
            inputSchema: objectSchema(
                properties: [
                    "action": ["type": "string", "enum": ["list", "save", "update", "remove"], "description": "list (default), save, update or remove."],
                    "query": ["type": "string", "description": "list: only templates whose name or description contains this."],
                    "mine": ["type": "boolean", "description": "list: only the user's own templates."],
                    "path": ["type": "string", "description": "save: absolute path to an HTML file, or a folder with index.html and its assets."],
                    "html": ["type": "string", "description": "save: the template page itself, instead of path."],
                    "name": ["type": "string", "description": "save: required. update: the new name."],
                    "description": ["type": "string", "description": "save and update: when to use the template."],
                    "id": ["type": "string", "description": "update and remove: the template's id from list."],
                ]
            )
        ),
        AgentTool(
            name: .addTemplate,
            description: """
            Puts a motion template from the library on the timeline as a template clip: Videro renders its HTML \
            page in the background to a transparent video and places the page's sound effects (its <audio> \
            elements) as audio clips linked to it. Use it for titles, lower thirds, callouts and other graphics \
            a template covers, instead of building them from text clips. Pass templateId from manage_templates \
            list. To change the words, colours or timing, read the template's htmlPath, edit a copy and pass it \
            as html; keep its structure and asset paths so its fonts, images and sounds still load. The clip goes \
            on the top video track at startFrame (default the playhead), or on a new track above when the top one \
            is taken, and lasts the page's data-duration. One undo step. Returns the clip id and its sound clip ids.
            """,
            inputSchema: objectSchema(
                properties: [
                    "templateId": ["type": "string", "description": "The template's id from manage_templates list."],
                    "html": ["type": "string", "description": "Optional. An edited copy of the template's page to place instead of the original."],
                    "startFrame": ["type": "integer", "minimum": 0, "description": "Optional. Timeline frame to start at; defaults to the playhead."],
                ],
                required: ["templateId"]
            )
        ),
        AgentTool(
            name: .editTemplate,
            description: """
            Reads or rewrites the HTML page a template clip plays. With only clipId it returns the page. With \
            html it gives that clip its own page (other clips of the same template are untouched), renders it \
            again, and places the new page's sound effects in place of the old ones. Use it to change a placed \
            template's text, colours or timing: read the page, change only what was asked, and pass it back \
            whole. One undo step; status=unchanged when the page is the same. Trim or move the clip with the \
            usual clip tools; inspect_media with its mediaRef and clipId shows rendered frames.
            """,
            inputSchema: objectSchema(
                properties: [
                    "clipId": ["type": "string", "description": "The template clip's id."],
                    "html": ["type": "string", "description": "Optional. The clip's new page, whole."],
                ],
                required: ["clipId"]
            )
        ),
        AgentTool(
            name: .writeStoryboard,
            description: """
            Creates or extends the motion-graphics storyboard for the active timeline and opens it for the user \
            in the Storyboard window. A storyboard is a review board: one part per planned graphic, each part \
            covering the frames where it plays, each with one or more options the user accepts, asks to revise \
            with a note, or asks to replace with a new idea. Read the storyboard skill (read_skill id \
            'storyboard') before the first call: it holds the creative rules.

            One call is one atomic change. parts adds new parts (ids B1, B2… are assigned and returned). \
            options adds options to existing parts, for revisions (replaces: the option being revised) and new \
            ideas (replaces plus fresh: true); they get the next round. removeParts retires parts without \
            deleting their history. Option ids are never renamed or reused. startOver: true discards the \
            existing board and starts from parts, keeping the user's directions; only use it when the user \
            asks to start again.

            Directions are passages the user marked in the Storyboard window, each with a template, an \
            instruction, or both (get_storyboard lists them). After every write, each direction must have \
            exactly one live part with direction set to its id, covering its frames, whose options use its \
            template when it names one. When the board is directionsOnly, every new part must answer a \
            direction.

            Each option is a static mockup drawn over the timeline frame at the part's midpoint: overlay is \
            HTML and CSS laid out at the timeline's canvas size in pixels (get_timeline width/height) with a \
            transparent background. No scripts, event handlers, images, links, url() or web fonts: use system \
            fonts and CSS shapes. template names the bundled motion template the build will use (ids from \
            the Templates catalog). layout is a short name for the screen layout. zoom [x, y, width, height] frames a region of the canvas as fractions. cues are phrases copied \
            exactly from the part's spoken words, one per animated element; each must be spoken inside the \
            part. Everything is validated before anything is written; any error leaves the board unchanged.
            """,
            inputSchema: objectSchema(
                properties: [
                    "startOver": ["type": "boolean", "description": "Replace the existing board. Default false."],
                    "parts": [
                        "type": "array",
                        "description": "New parts, in timeline frames [startFrame, endFrame).",
                        "items": [
                            "type": "object",
                            "properties": [
                                "startFrame": ["type": "integer"],
                                "endFrame": ["type": "integer", "description": "Exclusive."],
                                "intent": ["type": "string", "description": "What the graphic must get across. Not shown to the user."],
                                "direction": ["type": "string", "description": "The user's direction id (D1, D2…) this part answers."],
                                "options": ["type": "array", "items": storyboardOptionSchema(revision: false)],
                            ],
                            "required": ["startFrame", "endFrame", "intent", "options"],
                        ],
                    ],
                    "options": [
                        "type": "array",
                        "description": "New options for existing parts: revisions and new ideas.",
                        "items": storyboardOptionSchema(revision: true),
                    ],
                    "removeParts": ["type": "array", "items": ["type": "string"], "description": "Part ids to retire."],
                ]
            )
        ),
        AgentTool(
            name: .getStoryboard,
            description: """
            Returns the storyboard: every part with its frames, spoken line and options (overlay, template, \
            layout, zoom, cues, the user's verdict and note, and replacedBy when a later option answers it), \
            plus jobs, the comments still waiting for a new option, and accepted, the option chosen for each \
            part. Job action 'revise' means follow the note exactly and change nothing else; earlierNotes were \
            already applied. Job action 'new_idea' means a completely different concept unlike previousIdeas. \
            Answer jobs with write_storyboard options. timelineChanged marks a part whose spoken words differ \
            from when it was written. directions are the user's marked passages (template, instruction, \
            coveredBy: the part answering it, stale: its words changed); directionsOnly means the board holds \
            only parts that answer directions. Call this before creating a storyboard, and when the user asks \
            to apply their storyboard comments or to build from the storyboard.
            """,
            inputSchema: objectSchema()
        ),
    ]

    static let manageSkills = AgentTool(
        name: .manageSkills,
        description: "Create, update, or permanently remove Videro skills — the playbooks read_skill lists, shared by the in-app assistant and MCP sessions. Works with no project open. Set `action` to: `create` with name, description, and complete Markdown instructions; `update` with an exact skill id and at least one field to replace; or `remove` with an exact skill id. Updates are partial patches, but `instructions`, when present, replaces the complete Markdown body, so call read_skill first when preserving existing instructions. Use remove only when the user explicitly asks to delete that skill. The app generates and returns a stable id for created skills.",
        inputSchema: objectSchema(
            properties: [
                "action": [
                    "type": "string",
                    "enum": ["create", "update", "remove"],
                    "description": "Skill operation.",
                ],
                "id": [
                    "type": "string",
                    "description": "Update/remove only. Exact skill id listed under # Skills.",
                ],
                "name": [
                    "type": "string",
                    "maxLength": Skill.Limits.maximumNameLength,
                    "description": "Create/update. Concise skill display name on one line.",
                ],
                "description": [
                    "type": "string",
                    "maxLength": Skill.Limits.maximumDescriptionLength,
                    "description": "Create/update. One-line trigger description explaining when the assistant should use the skill.",
                ],
                "instructions": [
                    "type": "string",
                    "maxLength": Skill.Limits.maximumInstructionsLength,
                    "description": "Create/update. Complete replacement Markdown instructions without YAML frontmatter.",
                ],
            ],
            required: ["action"]
        )
    )

    /// MCP server only
    static let manageProject = AgentTool(
        name: .manageProject,
        description: "List, open, create, or close Videro projects for this MCP session. Set `action` to: `list` for known projects plus session-active and visible state; `open` with a name, id from list, or .videro path; `create` with an optional name and initial fps/aspectRatio/quality; or `close` to save and close the session project, optionally targeting another open project by name/id/path. Opening or creating changes only this session's target and loads the project in the background, without showing a window or changing the project the user is looking at; the session edits it whichever project is in front. Closing always completes a final save first. This tool never deletes projects or files.",
        inputSchema: objectSchema(
            properties: [
                "action": ["type": "string", "enum": ["list", "open", "create", "close"], "description": "Project operation."],
                "name": ["type": "string", "description": "Project name. For open/close, matched case-insensitively; for create, defaults to 'Untitled Project'."],
                "id": ["type": "string", "description": "Project id returned by action='list'. Used by open or close."],
                "path": ["type": "string", "description": "Filesystem path to a .videro package. Used by open or close."],
                "fps": ["type": "integer", "description": "Create only. Optional timeline frame rate (1-120)."],
                "aspectRatio": [
                    "type": "string",
                    "description": "Create only. Optional canvas aspect ratio as width:height, such as '16:9', '3:2', or '2.39:1'.",
                ],
                "quality": [
                    "type": "string",
                    "enum": ["720p", "1080p", "2K", "4K"],
                    "description": "Create only. Optional resolution preset applied to the aspect ratio.",
                ],
            ],
            required: ["action"]
        )
    )

    static var mcpServer: [AgentTool] { all + [SharedToolDefinitions.readSkill, manageSkills, manageProject] }
    static var inAppAgent: [AgentTool] { all + [SharedToolDefinitions.readSkill, manageSkills] }

    private static func storyboardOptionSchema(revision: Bool) -> [String: Any] {
        var properties: [String: Any] = [
            "title": ["type": "string", "description": "Short name for the idea. Not shown to the user."],
            "overlay": ["type": "string", "description": "Static HTML/CSS mockup at canvas size, transparent background."],
            "template": ["type": "string", "description": "Bundled motion template id the build will use."],
            "layout": ["type": "string", "description": "Layout id from the editing profile."],
            "zoom": ["type": "array", "items": ["type": "number"], "description": "[x, y, width, height] as canvas fractions."],
            "cues": ["type": "array", "items": ["type": "string"], "description": "Spoken phrases that bring in each element."],
        ]
        var required = ["title", "overlay"]
        if revision {
            properties["part"] = ["type": "string", "description": "Existing part id."]
            properties["replaces"] = ["type": "string", "description": "The option this one answers."]
            properties["fresh"] = ["type": "boolean", "description": "true for a new idea rather than a revision."]
            required.append("part")
        }
        return ["type": "object", "properties": properties, "required": required]
    }

    private static func objectSchema(
        properties: [String: [String: Any]] = [:],
        required: [String] = []
    ) -> [String: Any] {
        var dict: [String: Any] = ["type": "object"]
        if !properties.isEmpty {
            dict["properties"] = properties
        }
        if !required.isEmpty {
            dict["required"] = required
        }
        return dict
    }
}

extension AgentTool {
    var mcpSchemaValue: Value {
        Self.valueFromJSON(inputSchema)
    }

    private static func valueFromJSON(_ any: Any) -> Value {
        switch any {
        case let v as Value: return v
        case let s as String: return .string(s)
        case let b as Bool: return .bool(b)
        case let i as Int: return .int(i)
        case let d as Double: return .double(d)
        case let arr as [Any]: return .array(arr.map(valueFromJSON))
        case let dict as [String: Any]:
            var out: [String: Value] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict { out[k] = valueFromJSON(v) }
            return .object(out)
        default: return .null
        }
    }
}

enum ToolArgsBridge {
    static func argsFromMCP(_ args: [String: Value]) -> [String: Any] {
        var out: [String: Any] = [:]
        out.reserveCapacity(args.count)
        for (k, v) in args { out[k] = anyFromValue(v) }
        return out
    }

    static func anyFromValue(_ v: Value) -> Any {
        switch v {
        case .null: return NSNull()
        case .bool(let b): return b
        case .int(let i): return i
        case .double(let d): return d
        case .string(let s): return s
        case .data(_, let d): return d
        case .array(let arr): return arr.map(anyFromValue)
        case .object(let obj):
            var out: [String: Any] = [:]
            out.reserveCapacity(obj.count)
            for (k, v) in obj { out[k] = anyFromValue(v) }
            return out
        }
    }
}
