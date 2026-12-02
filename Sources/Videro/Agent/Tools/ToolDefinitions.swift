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
        AgentTool(
            name: .createTimeline,
            description: "Creates a timeline and switches to it — every read and edit tool now targets it. Without 'from', the new timeline is empty and inherits fps/resolution from the previously active one. With 'from', it's a full copy of that timeline — the versioning primitive: copy, then edit the copy (\"keep this and make a tighter version\", \"make a 9:16 version too\") while the original stays intact; every clip and track id in the copy is NEW, so re-read get_timeline before editing. Undoable.\n\nOnly call this when the user explicitly asks for a new timeline, copy, or alternate version. Never create one to stage work (a rough cut, then a timeline of overlays or graphics) or to protect the original — edit the active timeline in place; edits are undoable. A timeline can be placed inside another as a single clip (add_clips with the timelineId as mediaRef); it then appears as a clip with mediaType 'sequence'.",
            inputSchema: objectSchema(
                properties: [
                    "name": ["type": "string", "description": "Optional display name. Defaults to 'Timeline N', or '<source> copy' when duplicating."],
                    "from": ["type": "string", "description": "Optional timelineId to duplicate instead of creating empty."],
                ]
            )
        ),
        AgentTool(
            name: .setActiveTimeline,
            description: "Switches the active timeline — the one every read and edit tool targets and the one the user sees. get_media lists the project's timelines (with timelineId). Always re-read get_timeline after switching; clip and track ids from the previous timeline are no longer valid targets.\n\nTo edit the contents of a nested timeline (a clip with mediaType 'sequence'), switch to its mediaRef.",
            inputSchema: objectSchema(
                properties: [
                    "timelineId": ["type": "string", "description": "Timeline id from get_media's timelines list (or a sequence clip's mediaRef)."],
                ],
                required: ["timelineId"]
            )
        ),
        SharedToolDefinitions.manageMarkers,
        SharedToolDefinitions.setProjectSettings,
        AgentTool(
            name: .exportProject,
            description: "Queues an export from the current project using the same modes as the Export dialog. mode defaults to video. video renders H.264, H.265, or ProRes; xml writes XMEML timeline XML; fcpxml writes FCPXML; videro writes a self-contained .videro project package. For timeline interchange, pick the format by the target editor: Premiere Pro -> xml; DaVinci Resolve or Final Cut Pro -> fcpxml (fcpxml also carries text, transforms, crop, opacity, and keyframes that xml cannot). Video exports render edge softness and edge rounding, Videro project exports preserve them, and xml/fcpxml interchange omits them. Omit outputPath to write a unique file to ~/Downloads. Existing direct outputPath files are overwritten by default to match the UI save flow; pass overwrite=false to refuse. Every mode returns status=started or status=queued with a jobId and destination path. Use manage_exports to check progress, warnings/results, or cancel by jobId; agent exports post a system notification on completion or failure.",
            inputSchema: objectSchema(
                properties: [
                    "mode": ["type": "string", "enum": ["video", "xml", "fcpxml", "videro"], "description": "Optional. Default video. Use xml for Premiere Pro, fcpxml for DaVinci Resolve or Final Cut Pro."],
                    "codec": ["type": "string", "enum": ["H.264", "H.265", "ProRes"], "description": "Video mode only. Optional. Default H.264."],
                    "resolution": ["type": "string", "enum": ["720p", "1080p", "2K", "4K", "Match Timeline"], "description": "Video mode only. Optional. Default Match Timeline."],
                    "outputPath": ["type": "string", "description": "Optional. Absolute destination path. If omitted, a unique project-named file is written to ~/Downloads. If no extension is provided, the mode's extension is appended."],
                    "overwrite": ["type": "boolean", "description": "Optional. Default true, matching the UI save flow. false refuses when outputPath already exists."],
                    "fcpxmlTarget": ["type": "string", "enum": ["resolve", "fcp"], "description": "fcpxml mode only. Optional, default resolve. Davinci Resolve and Final Cut interpret crop and position values differently; pick the app the file will be imported into."],
                    "timelineId": ["type": "string", "description": "Optional. Timeline to export (from get_timeline's timelines list). Defaults to the active timeline. Not valid for videro mode, which packages every timeline."],
                ]
            )
        ),
        AgentTool(
            name: .manageExports,
            description: "Lists or cancels exports for the current project. action=list returns newest first with jobId, filename, path, status, progress percent, and any warnings/result. action=cancel requires the exact jobId returned by export_project or list; a waiting job is removed from the queue and an active job begins canceling. Cancel only when the user asks, or to undo an export just queued with incorrect settings. Never infer that an export is stuck from elapsed time alone.",
            inputSchema: objectSchema(
                properties: [
                    "action": ["type": "string", "enum": ["list", "cancel"]],
                    "jobId": ["type": "string", "description": "Required for cancel. Exact jobId from export_project or manage_exports list."],
                ],
                required: ["action"]
            )
        ),
        SharedToolDefinitions.getMedia,
        AgentTool(
            name: .inspectMedia,
            description: "Look at a media asset before referencing or editing it. Images: the image plus dimensions and EXIF. Video: sample frames plus a transcription of the audio track. Audio: transcription. Lottie: frames sampled evenly across the animation (over gray), plus framerate and duration — use this to verify a Lottie you wrote looks and moves right. Sampled frames and stills overlay a 0–1 coordinate grid (origin top-left). Overview storyboards do not include the grid. Transcription is sentence-level segments — [text, start, end] tuples, capped at 400 — in source seconds, or project frames when clipId is set. When capped, pass the returned nextStartSeconds as startSeconds for the next page.\n\nLong media: pass overview=true for a one-image storyboard, read the segments, then re-call with startSeconds/endSeconds to zoom — windowed calls only transcribe that span, so they are fast.",
            inputSchema: objectSchema(
                properties: [
                    "mediaRef": ["type": "string", "description": "Asset ID from get_media."],
                    "clipId": ["type": "string", "description": "Optional. A clip referencing this mediaRef; transcript times come back as project frames for that clip (out-of-range entries dropped)."],
                    "maxFrames": ["type": "integer", "description": "Video and Lottie. Sample frame count (default 6, max 12)."],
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
        AgentTool(
            name: .manageClipLinks,
            description: "Links or unlinks clips as one undoable action without moving, trimming, or aligning them. link merges the complete existing groups touched by clipIds and requires at least two clips of different media types. unlink accepts one or more members and dissolves each member's complete link group. Use unlink before independently trimming the audio or video side of a J-cut or L-cut; relink afterward when the clips should move together again.",
            inputSchema: objectSchema(
                properties: [
                    "action": [
                        "type": "string",
                        "enum": ["link", "unlink"],
                    ],
                    "clipIds": [
                        "type": "array",
                        "items": ["type": "string"],
                    ],
                ],
                required: ["action", "clipIds"]
            )
        ),
        SharedToolDefinitions.manageTracks,
        SharedToolDefinitions.splitClips,
        SharedToolDefinitions.rippleDeleteRanges,
        AgentTool(
            name: .swapClipMedia,
            description: "Replace a clip's source with another library asset while preserving its edit, timing, framing, effects, and keyframes. Linked video/audio clips that share the source are updated together. The replacement must have the same source type, contain audio when a linked audio clip needs it, and cover the current source range; extra tail remains available for trimming. Text, nested timeline, and multicam clips are refused; use change_cam for multicam.",
            inputSchema: objectSchema(
                properties: ["clipId": ["type": "string", "description": "Clip ID from get_timeline."],
                             "mediaRef": ["type": "string", "description": "Replacement asset ID from get_media."]],
                required: ["clipId", "mediaRef"]
            )
        ),
        SharedToolDefinitions.setClipProperties,
        AgentTool(
            name: .copyClipSettings,
            description: "Copy one clip's static settings to one or more clips of the same media type in a single undoable action. Use for requests such as \"make these shots look like that one,\" \"use this title style,\" or \"give these audio clips the same treatment.\"\n\nChoose exactly one target mode. targetClipIds applies to an explicit list and refuses any mismatched media type. targetTrack selects every same-type clip on one stable trackId; add range [startFrame, endFrame) to limit it to clips intersecting that part of the timeline. Track mode excludes the source and mismatched clips, returns compact matched/changed/unchanged/incompatible counts instead of clip IDs, and refuses when no compatible clips match.\n\nVideo, image, Lottie, and nested-timeline clips copy transform, crop, opacity, edge rounding/softness, blend mode, and the complete effect stack including color. Text clips copy typography/style, text animation, fill mode, position, rotation, flips, opacity, and effects; target text, word timings, and caption membership stay intact, and the box is refit to the target content. Audio clips copy volume and effects, including denoise. Settings absent from the source clear the corresponding target setting.\n\nThis does NOT copy placement, duration, trims, speed, fades, top-level keyframes, media, links, caption groups, or multicam membership. Use set_clip_properties and set_keyframes for temporal changes. Linked audio is a separate audio clip: copy it explicitly using the nested audio.id from get_timeline.",
            inputSchema: objectSchema(
                properties: [
                    "sourceClipId": ["type": "string", "description": "Clip whose current static settings are copied."],
                    "targetClipIds": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "Explicit destination clips. Every target must have the same mediaType as the source. Use this or targetTrack, not both.",
                    ],
                    "targetTrack": objectSchema(
                        properties: [
                            "trackId": ["type": "string", "description": "Stable trackId from get_timeline."],
                            "range": [
                                "type": "array",
                                "items": ["type": "integer"],
                                "minItems": 2,
                                "maxItems": 2,
                                "description": "Optional [startFrame, endFrame) timeline range. Only intersecting clips are considered; omit for the whole track.",
                            ],
                        ],
                        required: ["trackId"]
                    ),
                ],
                required: ["sourceClipId"]
            )
        ),
        SharedToolDefinitions.setKeyframes,
        AgentTool(
            name: .applyLayout,
            description: "Arrange multiple clips into a common multi-video layout (split screen, picture-in-picture, grid) in one undoable action — the fast path for composing several videos in one frame. Use this instead of hand-setting transforms and screenshot-checking alignment with inspect_timeline.\n\nYou pick a named layout and assign a clip to each of its slots; the tool computes every transform and crop so each clip FILLS its region edge-to-edge WITHOUT stretching — the source is cropped to the slot's shape (cover), like a layout template the videos are dropped into. Pass fit='fit' to letterbox the whole source inside its slot instead (no crop, may leave bars) — use only when the full frame must stay visible (e.g. a screen recording).\n\nThe crop is centered by default. When that chops off something important (a face cropped at the forehead, a subject off to one side), bias which part survives: 'anchor' is a coarse shortcut ('top' keeps the top, etc.), while anchorX/anchorY (0–1) give continuous control for in-between framing — e.g. anchorY 0.35 moves the crop only slightly toward the top, not all the way. To nudge framing after the fact, call apply_layout again with adjusted anchorX/anchorY (clipIds mode re-crops in place).\n\nTwo modes (don't mix across slots):\n• Place new clips: give each slot a 'mediaRef' (media asset from get_media, or a timelineId to nest) plus top-level startFrame (default 0) and endFrame. Creates one stacked video track per slot at that time range; for PIP the inset is placed on top automatically. Video and nested-timeline clips bring their linked audio.\n• Re-layout existing clips: give each slot 'clipIds' — one or more existing clips (video, image, or nested timeline / mediaType 'sequence'), all framed into that slot (handy when a track holds several sequential takes). Only transforms/crop change — timing and tracks are untouched (so existing track order decides stacking).\n\nEvery slot of the chosen layout must be filled. Layouts and their slot names:\n  • full — main\n  • side_by_side — left, right\n  • top_bottom — top, bottom\n  • pip_bottom_right / pip_bottom_left / pip_top_right / pip_top_left — main, inset\n  • grid_2x2 / grid_3x3 / grid_4x4 — equal cells named rNcN, counting from the TOP-LEFT: row 1 is the top row, column 1 is the left column. So r1c1 is top-left, a 3x3's middle is r2c2, and a 3x3's bottom-right is r3c3\n  • main_sidebar — main (70%), sidebar (30%)\n  • three_up — left, center, right (three vertical columns)\n  • three_stack — top, middle, bottom (three horizontal rows)",
            inputSchema: objectSchema(
                properties: [
                    "layout": [
                        "type": "string",
                        "enum": VideoLayout.allCases.map(\.rawValue),
                        "description": "Which layout template to apply.",
                    ],
                    "slots": [
                        "type": "array",
                        "description": "One entry per slot of the chosen layout. Each entry names a 'slot' and gives exactly one of 'mediaRef' (place a new clip) or 'clipIds' (re-layout existing clip(s) into that slot). Don't mix placement (mediaRef) with re-layout (clipIds) across slots.",
                        "items": objectSchema(
                            properties: [
                                "slot": ["type": "string", "description": "Slot name for the chosen layout (e.g. 'left', 'inset', or 'r1c1' for the top-left grid cell)."],
                                "mediaRef": ["type": "string", "description": "Asset ID from get_media, or a timelineId to nest as a sequence clip. Use this OR clipIds."],
                                "clipIds": [
                                    "type": "array",
                                    "items": ["type": "string"],
                                    "description": "Existing clip(s) to frame into this slot — video, image, or nested timeline (mediaType 'sequence'). Every listed clip gets this slot's transform/crop (pass one id for a single clip, or several when a track holds sequential takes). Use this OR mediaRef. Clips sharing a slot may sit on the same track; clips in DIFFERENT slots still must not overlap on one track.",
                                ],
                                "anchor": [
                                    "type": "string",
                                    "enum": ["center", "top", "bottom", "left", "right", "top_left", "top_right", "bottom_left", "bottom_right"],
                                    "description": "Coarse shortcut for which part of the source to keep when cover-cropping (default center). For in-between framing use anchorX/anchorY instead — the named values are just shortcuts for them.",
                                ],
                                "anchorX": ["type": "number", "description": "Fine horizontal framing, 0–1: 0 keeps the left edge, 0.5 centers (default), 1 keeps the right. Only affects slots cropped horizontally. Overrides anchor's x."],
                                "anchorY": ["type": "number", "description": "Fine vertical framing, 0–1: 0 keeps the top (e.g. a forehead), 0.5 centers (default), 1 keeps the bottom. Nudge by small amounts (e.g. 0.35) to move the crop gradually. Only affects slots cropped vertically. Overrides anchor's y."],
                            ],
                            required: ["slot"]
                        ),
                    ],
                    "startFrame": ["type": "integer", "description": "Placement mode only (mediaRef slots). Project frame where the layout begins. Default 0."],
                    "endFrame": ["type": "integer", "description": "Placement mode only (mediaRef slots). The placed clips occupy [startFrame, endFrame). Required when placing new clips."],
                    "fit": [
                        "type": "string",
                        "enum": [LayoutFit.fill.rawValue, LayoutFit.fit.rawValue],
                        "description": "How each clip fills its slot. 'fill' (default) covers the slot and center-crops the source (no stretch). 'fit' letterboxes the whole source inside the slot.",
                    ],
                ],
                required: ["layout", "slots"]
            )
        ),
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
        SharedToolDefinitions.addCaptions,
        AgentTool(
            name: .applyColor,
            description: "Author/refine a color grade on video/image clips with named controls — the colorist path, distinct from apply_effect (looks/FX). Returns the clips with their resulting grade as a `color` object — the same object get_timeline shows; pass one back via the `color` parameter to copy a grade between clips (replaces the whole grade). MERGES with the clip's current grade: only the params you pass change, the rest are preserved, so you can nudge one knob at a time (pass reset:true to start from neutral). Applies as live, editable color.* effects; non-color effects untouched. Iterate: apply_color → inspect_color(clipId, reference) → read the gap → adjust → repeat. Undoable. All knobs optional. Color WHEELS use HUE (0–360°, standard) + AMOUNT per tonal zone — to push shadows teal, set shadowsHue 180 and shadowsAmount ~0.15. CURVES (master + per-channel R/G/B) give precise tone shaping — per-channel curves are tone-selective (e.g. pull the blue curve down in the highlights to tame a bright sky). HUE CURVES do secondary/qualified correction — target a source hue and shift its hue/saturation/lightness (e.g. desaturate greens, warm the skin) without a mask; pair with inspect_color's hueHistogram to find which hues are present. LUT applies a .cube film-look pack on top of the grade.",
            inputSchema: objectSchema(
                properties: [
                    "clipIds": ["type": "array", "items": ["type": "string"], "description": "Clip ids from get_timeline."],
                    "reset": ["type": "boolean", "description": "Start from neutral instead of merging onto the clip's current grade. Default false."],
                    "color": ["type": "object", "description": "A complete grade object as read from a clip's `color` key (get_timeline or an apply_color echo). Replaces the target clips' grade — the grade-copy path. Mutually exclusive with reset and individual knobs."],
                    "exposure": ["type": "number", "description": "-3…3 EV. Overall brightness in linear light."],
                    "contrast": ["type": "number", "description": "0.5…1.5 (1 = neutral)."],
                    "saturation": ["type": "number", "description": "0…2 (1 = neutral; <1 mutes)."],
                    "vibrance": ["type": "number", "description": "-1…1 (protects skin tones)."],
                    "temperature": ["type": "number", "description": "2000…11000 K. HIGHER = WARMER, lower = cooler/bluer (6500 = neutral)."],
                    "tint": ["type": "number", "description": "-100…100. Positive = green, negative = magenta."],
                    "highlights": ["type": "number", "description": "-1…1. Recover (<0) or lift (>0) highlights."],
                    "shadows": ["type": "number", "description": "-1…1. Lift (>0) or deepen (<0) shadows."],
                    "blacks": ["type": "number", "description": "-1…1. Black point. Negative deepens, positive lifts (faded look)."],
                    "whites": ["type": "number", "description": "-1…1. White point."],
                    "shadowsHue": ["type": "number", "description": "Shadow color-push hue 0–360° (0 red, 30 orange, 60 yellow, 120 green, 180 cyan, 240 blue, 300 magenta). Use with shadowsAmount."],
                    "shadowsAmount": ["type": "number", "description": "0…1 strength of the shadow color push (0 = neutral)."],
                    "shadowsLum": ["type": "number", "description": "-0.5…0.5 shadow lift (brightness)."],
                    "midsHue": ["type": "number", "description": "Midtone color-push hue 0–360° (see shadowsHue). Use with midsAmount."],
                    "midsAmount": ["type": "number", "description": "0…1 strength of the midtone color push."],
                    "midsGamma": ["type": "number", "description": "0.5…2 midtone brightness (gamma; 1 = neutral)."],
                    "highsHue": ["type": "number", "description": "Highlight color-push hue 0–360° (see shadowsHue). Use with highsAmount."],
                    "highsAmount": ["type": "number", "description": "0…1 strength of the highlight color push."],
                    "highsGain": ["type": "number", "description": "0.5…1.5 highlight brightness (gain; 1 = neutral)."],
                    "masterCurve": ["type": "array", "items": ["type": "array", "items": ["type": "number"]],
                                    "description": "Luma tone curve as [x,y] control points in 0–1 (input→output), preserves chroma. E.g. [[0,0.06],[1,0.95]] = lifted/faded film toe."],
                    "redCurve": ["type": "array", "items": ["type": "array", "items": ["type": "number"]],
                                 "description": "Red-channel tone curve, [x,y] points 0–1."],
                    "greenCurve": ["type": "array", "items": ["type": "array", "items": ["type": "number"]],
                                   "description": "Green-channel tone curve, [x,y] points 0–1."],
                    "blueCurve": ["type": "array", "items": ["type": "array", "items": ["type": "number"]],
                                  "description": "Blue-channel tone curve, [x,y] points 0–1. Tone-selective: e.g. [[0,0],[0.7,0.7],[1,0.85]] pulls blue only in the highlights (tames a sky) and leaves shadows."],
                    "hueCurves": [
                        "type": "object",
                        "description": "Secondary/qualified correction (Resolve-style Hue-vs-Hue/Sat/Lum). Targets replace any existing hue curve. Selectivity is ~±22° around each target hue.",
                        "properties": [
                            "targets": [
                                "type": "array",
                                "description": "One or more source-hue regions to adjust (e.g. skin at 30, sky at 210).",
                                "items": objectSchema(
                                    properties: [
                                        "targetHue": ["type": "number", "description": "Source hue to act on, 0–360° (0 red, 30 orange/skin, 60 yellow, 120 green, 180 cyan, 210 sky-blue, 240 blue, 300 magenta)."],
                                        "hueShift": ["type": "number", "description": "Rotate that hue by -30…30°."],
                                        "satScale": ["type": "number", "description": "Saturation multiplier for that hue, 0–2 (1 = neutral; 1.3 pops it, 0.6 mutes it, 0 fully desaturates)."],
                                        "lumShift": ["type": "number", "description": "Lightness shift for that hue, -0.5…0.5."],
                                    ],
                                    required: ["targetHue"]
                                ),
                            ],
                        ],
                    ],
                    "lut": [
                        "type": "object",
                        "description": "Apply a .cube 3D LUT (e.g. a film-look pack) on top of the primary grade; replaces any prior LUT. The agent does not author LUT data — pass a real file path.",
                        "properties": [
                            "path": ["type": "string", "description": "Absolute path to a .cube file (~ is expanded). Copied into project storage so it survives saves."],
                            "strength": ["type": "number", "description": "Dry/wet mix 0-1 (default 1)."],
                        ],
                    ],
                ],
                required: ["clipIds"]
            )
        ),
        AgentTool(
            name: .setSpeedRamp,
            description: """
            Give video or audio clips a speed ramp: the speed changes smoothly along the clip instead of staying \
            constant (slow-motion into a hit, a fast middle, easing in or out). points is a list of \
            [position, speed] pairs: position is 0 (clip start) through 1 (clip end), and speed is relative — \
            only the ratios between points matter, so [[0, 1], [1, 4]] ends four times faster than it starts. \
            Speed is linear between points and flat before the first and after the last. The clip keeps its \
            timeline length and its average speed (set that with set_clip_properties speed); the ramp only \
            changes how the same source is spread across it. Pass [] to remove the ramp. Linked audio/video \
            partners get the same ramp. Refused on multicam, text, and image clips.
            """,
            inputSchema: objectSchema(
                properties: [
                    "clipIds": ["type": "array", "items": ["type": "string"], "description": "Clips to ramp."],
                    "points": [
                        "type": "array",
                        "description": "[position, speed] pairs; [] removes the ramp.",
                        "items": [
                            "type": "array",
                            "minItems": 2,
                            "maxItems": 2,
                            "items": ["type": "number"],
                        ],
                    ],
                ],
                required: ["clipIds", "points"]
            )
        ),
        AgentTool(
            name: .setMasks,
            description: """
            Set the masks on one video or image clip. A mask is a rectangle or ellipse that limits effects to \
            part of the frame ("darken everything outside the screen", "blur this face", "brighten the product") \
            or cuts the clip out to that shape (cutOut). REPLACES the clip's whole mask list; pass [] to remove \
            all masks. Each mask needs at least one effect or cutOut:true.

            Geometry is 0–1 of the clip's own frame with origin top-left: centerX/centerY place the shape, \
            width/height size it, rotation is clockwise degrees. feather softens the edge and expansion grows \
            or shrinks the shape, both in pixels at 1080p. inverted flips the mask so effects (or the cut-out) \
            apply outside the shape. effects use the same types and params as apply_effect and apply_color's \
            slider effects, e.g. {type: "color.exposure", params: {ev: -2}} or {type: "blur.gaussian", \
            params: {radius: 30}}. Masks render after the clip's own effects.
            """,
            inputSchema: objectSchema(
                properties: [
                    "clipId": ["type": "string", "description": "The clip ID."],
                    "masks": [
                        "type": "array",
                        "description": "Replacement mask list; [] removes all masks.",
                        "items": [
                            "type": "object",
                            "properties": [
                                "shape": ["type": "string", "enum": ClipMask.Shape.allCases.map(\.rawValue)],
                                "name": ["type": "string"],
                                "enabled": ["type": "boolean"],
                                "centerX": ["type": "number", "minimum": 0, "maximum": 1],
                                "centerY": ["type": "number", "minimum": 0, "maximum": 1],
                                "width": ["type": "number", "minimum": 0.01, "maximum": 2],
                                "height": ["type": "number", "minimum": 0.01, "maximum": 2],
                                "rotation": ["type": "number", "description": "Clockwise degrees."],
                                "feather": ["type": "number", "minimum": 0, "maximum": 200],
                                "expansion": ["type": "number", "minimum": -200, "maximum": 200],
                                "inverted": ["type": "boolean"],
                                "cutOut": ["type": "boolean", "description": "Hide the clip outside the mask."],
                                "effects": [
                                    "type": "array",
                                    "items": [
                                        "type": "object",
                                        "properties": [
                                            "type": ["type": "string"],
                                            "params": ["type": "object", "additionalProperties": ["type": "number"]],
                                        ],
                                        "required": ["type"],
                                    ],
                                ],
                            ],
                            "required": ["shape"],
                        ],
                    ],
                ],
                required: ["clipId", "masks"]
            )
        ),
        AgentTool(
            name: .applyEffect,
            description: """
            Apply non-color effects (blur, sharpen, stylize, detail, key) to video/image clips as a live, \
            editable effect stack — the looks/FX path, distinct from apply_color (grading). MERGES: each effect \
            you pass is added or updated by type; effects you don't mention are left in place. Pass enabled:false \
            to bypass one without removing it, or list its type in `remove` to delete it. Out-of-range params are \
            clamped; params you omit keep their current (or default) value. Effects render in a fixed canonical \
            order regardless of the order you pass them. Setting blur.gaussian.radius clears blur keyframes. \
            Undoable. Returns the clips with their resulting \
            effects as [{type, params}] — the same shape this tool accepts, so copying effects between clips \
            is passing a clip's effects array back in.

            Available effects — type: param (range, default):
            \(Self.effectCatalog())
            """,
            inputSchema: objectSchema(
                properties: [
                    "clipIds": ["type": "array", "items": ["type": "string"], "description": "Clip ids from get_timeline."],
                    "effects": [
                        "type": "array",
                        "description": "Effects to add or update on the clips.",
                        "items": objectSchema(
                            properties: [
                                "type": ["type": "string", "description": "Effect type id, e.g. stylize.glow (see list above)."],
                                "params": ["type": "object", "description": "Param values keyed by name. Out-of-range values are clamped; omitted params keep their current/default value."],
                                "enabled": ["type": "boolean", "description": "Default true. false bypasses the effect without removing it."],
                            ],
                            required: ["type"]
                        ),
                    ],
                    "remove": ["type": "array", "items": ["type": "string"], "description": "Effect type ids to remove from the clips."],
                ],
                required: ["clipIds"]
            )
        ),
        AgentTool(
            name: .inspectColor,
            description: "Measure color scopes of a timeline clip's current graded look (clipId) OR a raw media asset (mediaRef) — black/white points, % clipping, mean & per-channel levels, shadow/mid/highlight color tilt, saturation, warm-cool / green-magenta balance, and a saturation-weighted hueHistogram (12 bins of 30° from 0°/red — shows which hues are present, e.g. an orange cluster = skin, a cyan/blue cluster = sky) — and return the rendered frame too. Use this to grade by the numbers instead of eyeballing, to find hues to target with apply_color's hueCurves, or to measure footage/references before grading. clipId applies the clip's effects (graded look); mediaRef measures the raw asset. Pass a reference image/video id to also measure it and get the subject−reference GAP plus hints that map onto apply_color knobs. The loop: apply_color → inspect_color(clipId, reference) → read the gap → adjust → repeat until the gap is small.",
            inputSchema: objectSchema(
                properties: [
                    "clipId": ["type": "string", "description": "Timeline clip to measure — returns its current GRADED look (effects applied). Provide this or mediaRef."],
                    "mediaRef": ["type": "string", "description": "Media asset id from get_media to measure RAW (no grade). Provide this or clipId."],
                    "atFrame": ["type": "integer", "description": "Optional project frame to sample a clip. Defaults to the clip's midpoint. Ignored for mediaRef."],
                    "reference": ["type": "string", "description": "Optional image/video asset id from get_media to compare against; returns its scopes + the subject−reference gap."],
                ]
            )
        ),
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

    /// One line per non-color effect for apply_effect's description, generated from the registry.
    private static func effectCatalog() -> String {
        func n(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%g", v) }
        return EffectRegistry.all
            .filter { !$0.id.hasPrefix("color.") }
            .map { d in
                let params = d.params.map { p in
                    "\(p.key) (\(n(p.range.lowerBound))…\(n(p.range.upperBound))\(p.unit), default \(n(p.defaultValue)))"
                }.joined(separator: ", ")
                return "• \(d.id) — \(d.displayName): \(params.isEmpty ? "no params" : params)"
            }
            .joined(separator: "\n")
    }

    /// In-app assistant only
    static let manageSkills = AgentTool(
        name: .manageSkills,
        description: "Create, update, or permanently remove reusable skills for the in-app assistant. Set `action` to: `create` with name, description, and complete Markdown instructions; `update` with an exact skill id and at least one field to replace; or `remove` with an exact skill id. Updates are partial patches, but `instructions`, when present, replaces the complete Markdown body, so call read_skill first when preserving existing instructions. Use remove only when the user explicitly asks to delete that skill. The app generates and returns a stable id for created skills.",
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
        description: "List, open, create, or close Videro projects for this MCP session. Set `action` to: `list` for known projects plus session-active and visible state; `open` with a name, id from list, or .videro path; `create` with an optional name and initial fps/aspectRatio/quality; or `close` to save and close the session project, optionally targeting another open project by name/id/path. Opening or creating changes only this session's target. Closing always completes a final save first. This tool never deletes projects or files.",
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

    static var mcpServer: [AgentTool] { all + [SharedToolDefinitions.readSkill, manageProject] }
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
