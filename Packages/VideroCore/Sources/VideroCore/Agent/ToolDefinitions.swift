import Foundation

public enum ToolName: String, CaseIterable, Sendable {
    // Projects
    case manageProject = "manage_project"

    // Timelines
    case getTimeline = "get_timeline"
    case inspectTimeline = "inspect_timeline"
    case createTimeline = "create_timeline"
    case setActiveTimeline = "set_active_timeline"
    case manageTimelines = "manage_timelines"
    case setPlayhead = "set_playhead"
    case manageMarkers = "manage_markers"
    case setProjectSettings = "set_project_settings"
    case exportProject = "export_project"
    case manageExports = "manage_exports"

    // Media library
    case getMedia = "get_media"
    case inspectMedia = "inspect_media"
    case searchMedia = "search_media"
    case importMedia = "import_media"
    case captureFrame = "capture_frame"
    case organizeMedia = "organize_media"

    // Clips
    case manageTracks = "manage_tracks"
    case manageClipLinks = "manage_clip_links"
    case addClips = "add_clips"
    case insertClips = "insert_clips"
    case moveClips = "move_clips"
    case removeClips = "remove_clips"
    case splitClips = "split_clips"
    case rippleDeleteRanges = "ripple_delete_ranges"
    case swapClipMedia = "swap_clip_media"
    case setClipProperties = "set_clip_properties"
    case copyClipSettings = "copy_clip_settings"
    case setKeyframes = "set_keyframes"
    case applyLayout = "apply_layout"
    case syncClips = "sync_clips"
    case undo = "undo"
    case redo = "redo"

    // Multicam
    case manageMulticam = "manage_multicam"
    case changeCam = "change_cam"
    case getMulticam = "get_multicam"

    // Transcript
    case getTranscript = "get_transcript"
    case removeWords = "remove_words"
    case removeSilence = "remove_silence"
    case checkCuts = "check_cuts"
    case tightenCuts = "tighten_cuts"
    case analyzeGaze = "analyze_gaze"
    case detectBeats = "detect_beats"

    // Text & captions
    case addTexts = "add_texts"
    case updateText = "update_text"
    case addCaptions = "add_captions"

    // Shapes
    case addShapes = "add_shapes"
    case updateShapes = "update_shapes"

    // Color & effects
    case applyColor = "apply_color"
    case applyEffect = "apply_effect"
    case setMasks = "set_masks"
    case setSpeedRamp = "set_speed_ramp"
    case inspectColor = "inspect_color"
    case denoiseAudio = "denoise_audio"

    // Profiles and templates
    case editingProfiles = "editing_profiles"
    case manageTemplates = "manage_templates"
    case addTemplate = "add_template"
    case editTemplate = "edit_template"

    // Storyboard
    case writeStoryboard = "write_storyboard"
    case getStoryboard = "get_storyboard"

    // Meta
    case readSkill = "read_skill"
    case manageSkills = "manage_skills"
}

/// A tool's contract as agents see it: its name, when to use it, and its JSON input schema.
public struct AgentTool: @unchecked Sendable {
    public let name: ToolName
    public let description: String
    public let inputSchema: [String: Any]

    public init(name: ToolName, description: String, inputSchema: [String: Any]) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }

    /// The MCP tools/list entry.
    public var listing: [String: Any] {
        ["name": name.rawValue, "description": description, "inputSchema": inputSchema]
    }
}


/// Tools whose contracts and implementations both platforms share.
public enum SharedToolDefinitions {
    public static let all: [AgentTool] = [
        getTimeline, getMedia, splitClips, removeClips, moveClips, rippleDeleteRanges, setClipProperties, setKeyframes, manageMarkers,
        undo, getTranscript, removeWords, removeSilence, checkCuts, tightenCuts, readSkill, addClips, insertClips, manageTracks, setProjectSettings, addTexts, updateText, addCaptions, addShapes, updateShapes,
        importMedia, createTimeline, setActiveTimeline, manageClipLinks, swapClipMedia, copyClipSettings, applyLayout, setSpeedRamp,
        applyColor, applyEffect, setMasks, inspectColor, exportProject, manageExports,
    ]

    public static let exportProject = AgentTool(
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
    )

    public static let manageExports = AgentTool(
        name: .manageExports,
        description: "Lists or cancels exports for the current project. action=list returns newest first with jobId, filename, path, status, progress percent, and any warnings/result. action=cancel requires the exact jobId returned by export_project or list; a waiting job is removed from the queue and an active job begins canceling. Cancel only when the user asks, or to undo an export just queued with incorrect settings. Never infer that an export is stuck from elapsed time alone.",
        inputSchema: objectSchema(
            properties: [
                "action": ["type": "string", "enum": ["list", "cancel"]],
                "jobId": ["type": "string", "description": "Required for cancel. Exact jobId from export_project or manage_exports list."],
            ],
            required: ["action"]
        )
    )

    public static let importMedia = AgentTool(
        name: .importMedia,
        description: "Imports external media into the project's library — the bridge for assets coming from other MCP servers (stock libraries, music services, web search) or local files the user already has. The 'source' object must set exactly one of: url (HTTPS only — downloaded in the background, the dominant case; max 1 GB), path (absolute local file path — referenced in place and not copied into the project; may also be a directory, which is imported recursively, mirroring its subfolder structure as media folders), bytes (base64-encoded inline data — max ~15 MB of base64 ≈ 11 MB binary; use url/path for anything larger), or matte (a generated solid-color PNG). For url, type is inferred from the URL path's file extension unless source.mimeType is set as an override (needed for signed URLs whose path has no usable extension). For bytes, source.mimeType is required.\n\nSupported types and extensions: video (mov, mp4, m4v), audio (mp3, wav, aac, m4a, aiff, aifc, caf, flac), image (png, jpg, jpeg, tiff, heic), subtitle (srt, vtt — becomes a subtitle asset; place its cues as caption clips at their timecodes via add_captions subtitleMediaRef or a user drag onto the timeline; not placeable via add_clips). Anything else is rejected — the caller must transcode externally.\n\nURL imports run in the background and return {mediaRef, status:'downloading'} — poll get_media with ids:[mediaRef] until generationStatus clears, then the asset is usable in add_clips. Path, directory, bytes, and matte imports finish inline with status:'ready'. Costs nothing.",
        inputSchema: objectSchema(
            properties: [
                "source": [
                    "type": "object",
                    "description": "Exactly one of url, path, bytes, or matte must be set. mimeType is required when bytes is set; for url it acts as a type-inference override.",
                    "properties": [
                        "url": ["type": "string", "description": "HTTPS URL. Pre-signed URLs are fine but must not expire mid-download."],
                        "path": ["type": "string", "description": "Absolute local file or directory path, readable by the Videro process. Files are referenced in place and must remain available. A directory is imported recursively and its folder structure is replicated as media folders."],
                        "bytes": ["type": "string", "description": "Base64-encoded media data. Prefer url or path for anything over ~10MB."],
                        "matte": [
                            "type": "object",
                            "description": "Generates a solid-color PNG matte instead of importing a file.",
                            "properties": [
                                "hex": ["type": "string", "description": "Hex color, e.g. '#000000' or '#FFFFFF'."],
                                "aspectRatio": [
                                    "type": "string",
                                    "enum": ["Project", "16:9", "9:16", "1:1", "4:3", "9:14", "2.4:1"],
                                    "description": "Defaults to Project (timeline resolution). Other values use the project's short edge.",
                                ],
                            ],
                            "required": ["hex"],
                        ],
                        "mimeType": ["type": "string", "description": "Required when bytes is set. Optional override for url when its path has no usable extension (e.g. signed URLs). Accepted: video/mp4, video/quicktime, audio/mpeg, audio/wav, audio/aac, audio/mp4, image/png, image/jpeg, image/tiff, image/heic, application/x-subrip, text/vtt."],
                    ],
                ],
                "name": ["type": "string", "description": "Display name in the library. Defaults to the filename derived from url/path, or 'Imported asset' for bytes."],
                "folder": ["type": "string", "description": "Optional destination folder path, e.g. 'B-roll/Sunset'. Created if missing. Omit for the project root."],
            ],
            required: ["source"]
        )
    )

    public static let removeSilence = AgentTool(
        name: .removeSilence,
        description: "Remove dead air — quiet, speech-free sections — from the timeline's audio, ripple-closing the gaps. Sections come from on-device speech detection (the same spans marked red on waveforms): non-speech runs whose level sits well below the recording's own speech level, so music beds and loud ambience are never cut. Cuts linked A/V partners and honors sync lock; the whole pass is one undoable action.\n\nOmit clipIds to process the whole timeline, or pass clip IDs from get_timeline to process only those clips. A scoped selection must include audio from exactly one track, and all selected clips must share one track or belong to one linked A/V unit. By default, this uses the current Minimum Pause and Speech Padding controls. Pass either optional value as a one-shot override without changing those controls. Use this to tighten pacing (long pauses, dead space between takes) before or instead of word-level edits: remove_silence handles pauses, remove_words handles fillers and flubbed lines. No transcript needed. If it reports no dead air, speech analysis may still be running in the background — wait a moment and retry. After cutting, run check_cuts to catch pauses speech detection missed.",
        inputSchema: objectSchema(
            properties: [
                "clipIds": [
                    "type": "array",
                    "items": ["type": "string"],
                    "minItems": 1,
                    "description": "Optional timeline clip IDs from get_timeline. Restricts removal to these clips; linked A/V partners are cut with them. Include audio clips from exactly one track, and select clips from one track or one link group. Omit to process the whole timeline.",
                ],
                "minimumPauseSeconds": [
                    "type": "number",
                    "minimum": SilenceRemovalSettings.minimumPauseRange.lowerBound,
                    "maximum": SilenceRemovalSettings.minimumPauseRange.upperBound,
                    "description": "Minimum quiet, speech-free pause to remove. Omit to use the current Minimum Pause control.",
                ],
                "speechPaddingSeconds": [
                    "type": "number",
                    "minimum": SilenceRemovalSettings.speechPaddingRange.lowerBound,
                    "maximum": SilenceRemovalSettings.speechPaddingRange.upperBound,
                    "description": "Audio to keep before and after detected speech. Omit to use the current Speech Padding control.",
                ],
            ],
            required: []
        )
    )

    public static let checkCuts = AgentTool(
        name: .checkCuts,
        description: "Check a cut dialogue track for bad edit points and missed pauses. Run it after remove_words, remove_silence, or any cutting pass, before calling an edit done. It measures the track's audio loudness on every frame against the recording's own levels (the same quiet threshold remove_words snaps its cuts to) and reports two lists in project frames:\n• loudCuts — edit points (trimmed clip edges) where audio is loud just before the cut ('before'), just after it ('after'), or on both sides ('both'). Speech is likely clipped mid-word there. Read the words around that frame with get_transcript, then undo and retry with different word indices; accept it only when the transcript shows the speaker ran one line straight into the next with no breath.\n• longPauses — quiet stretches at least minimumPauseSeconds long that are still on the track, as [startFrame, endFrame). Empty stretches with no clip count as quiet. Confirm with get_transcript that no word falls inside, then remove it with ripple_delete_ranges on this trackIndex, leaving about 0.1s of quiet on each side.\n\nstatus is 'clean', 'issues', or 'incomplete' when some clips' audio could not be read (unmeasuredClipIds). Read-only: it changes nothing. Each list returns at most 100 entries, with totalLoudCuts/totalLongPauses when capped.",
        inputSchema: objectSchema(
            properties: [
                "trackIndex": ["type": "integer", "description": "Audio track to check, from get_timeline. Omit to check the first audio track with clips; the result names the track checked."],
                "minimumPauseSeconds": [
                    "type": "number",
                    "minimum": SilenceRemovalSettings.minimumPauseRange.lowerBound,
                    "maximum": SilenceRemovalSettings.minimumPauseRange.upperBound,
                    "description": "Shortest quiet stretch to report. Omit to use the current Minimum Pause control.",
                ],
            ]
        )
    )

    public static let tightenCuts = AgentTool(
        name: .tightenCuts,
        description: "Finish a dialogue track from its waveform alone, after remove_words has taken out the bad takes. It measures the track's audio loudness on every frame and, in one undoable action: removes every pause inside a clip longer than the minimum pause, keeping the handles either side; trims the quiet before each clip's first sound and after its last sound to the handles, so every join plays as the outgoing clip's after-handle of quiet + the incoming clip's before-handle; and removes clips under one second with no audible sound. On the Mac it also finds coughs, throat clears and sneezes with the system sound classifier and treats them as quiet, so one between pauses is cut like a pause; one in the middle of a sentence stays. The minimum pause and handles come from the user's active editing profile; pass minimumPauseSeconds or handleFrames only when the user asks for something different in this request. Edges where one clip plays straight on into the next from the same source are not edit points. Pauses inside multicam clips are left, because another mic may be speaking. Cuts linked A/V partners and honors sync lock.\n\nRun it once per dialogue track, after every transcript-based cut. On the Mac it then checks the result: check.loudCuts lists edit points in loud audio, which usually means a cut clipped a word; check.status is clean when there are none. It cannot restore a word an earlier cut clipped. Returns handleBeforeFrames, handleAfterFrames, minimumPauseSeconds, pausesRemoved, vocalNoisesFound (Mac), edgesTrimmed, removedFrames, scrapsRemoved and scrapClipIds; changed:false when nothing needed trimming.",
        inputSchema: objectSchema(
            properties: [
                "trackIndex": ["type": "integer", "description": "Dialogue audio track to tighten, from get_timeline. Omit to use the first audio track with clips; the result names the track."],
                "handleFrames": [
                    "type": "integer",
                    "minimum": CutHandles.range.lowerBound,
                    "maximum": CutHandles.range.upperBound,
                    "description": "Overrides both handles for this call: frames of quiet to keep before a clip's first sound and after its last sound. Omit to use the active editing profile's handles.",
                ],
                "minimumPauseSeconds": [
                    "type": "number",
                    "minimum": SilenceRemovalSettings.minimumPauseRange.lowerBound,
                    "maximum": SilenceRemovalSettings.minimumPauseRange.upperBound,
                    "description": "Overrides the shortest pause to remove for this call. Omit to use the active editing profile's minimum pause.",
                ],
            ]
        )
    )

    public static let getTimeline = AgentTool(
        name: .getTimeline,
        description: "Always call at the start of a session. Returns project settings (fps, resolution, totalFrames, durationSeconds), tracks with a stable trackId, their current index (what every trackIndex parameter takes), type, and clips. Clip ids are accepted by clip mutation tools; trackId is accepted by manage_tracks.\n\nEvery clip occupies frames: [start, end) — timeline frames, end exclusive, duration = end − start. gaps on a track lists its empty [start, end) spans; no gaps key means contiguous. A video clip's linked audio partner is folded into it as audio: {id, track, …} carrying only what deviates (volumeDb, effects, differing trims); the partner is not repeated on its own track, which instead reports linkedClips (its folded count). Address the audio side by its nested id.\n\nFields equal to their defaults are omitted: mediaType 'video', sourceClipType = mediaType, speed 1, volumeDb 0, opacity 1, edgeRounding 0, edgeSoftness 0, trims/fades 0, identity transform/crop, default textStyle, track muted/hidden false. Text clips never report trims. Keyframe tracks that animate nothing are shown as what they are: identity tracks are dropped, constant ones appear as the static field (e.g. crop: {left: 0.31}). A graded clip carries `color` — its grade in apply_color's own vocabulary, pasteable to other clips via apply_color's color parameter. Other effects appear as effects: [{type, params}], the exact shape apply_effect accepts.\n\nCaption clips (sharing a captionGroupId) come back per track as captionGroups summaries: clipCount, frameRange, shared style, and a textPreview — individual caption clips and their ids are NOT listed. That summary is all you need to restyle (update_text with captionGroupId) or judge coverage; the spoken words live in get_transcript. Only when you must touch individual caption clips (retime one, delete one, fix one word's style), re-read with captionDetail:true — ideally windowed — to get [clipId, startFrame, endFrame, text] rows, capped at 200 per group. Caption clips whose properties deviate from the group always appear individually in clips.\n\nmarkers contains persistent review notes with markerId, name, comment, color, startFrame, endFrame, and durationFrames. Point markers have durationFrames 0; range markers use half-open [startFrame, endFrame). Windowed reads include only markers in or intersecting the window.\n\ncurrentFrame is the playhead. selectedClipIds and selectedRange ([startFrame, endFrame)) appear only while the user has clips or a range selected — they resolve requests like \"this clip\", \"these\", \"here\", or \"this section\". Move the playhead with set_playhead.",
        inputSchema: objectSchema(
            properties: [
                "startFrame": ["type": "integer", "description": "Optional. Window start (inclusive); only clips intersecting [startFrame, endFrame) are returned. Omit both startFrame and endFrame for the whole timeline — never pass a zero-width window. Tracks report totalClips when the window hides some."],
                "endFrame": ["type": "integer", "description": "Optional. Window end (exclusive); must be greater than startFrame. Omit for the whole timeline."],
                "captionDetail": ["type": "boolean", "description": "Optional. true expands captionGroups into per-clip [clipId, startFrame, endFrame, text] rows. Combine with a window; only needed to edit individual caption clips."],
            ]
        )
    )

    public static let moveClips = AgentTool(
        name: .moveClips,
        description: "Moves one or more clips to a new track and/or frame position. Single undoable action. Each move specifies the clip ID and at least one of toTrack (must be compatible with the clip's media type) and toFrame. Overlap on the destination is resolved as in add_clips (existing clips on the destination track are trimmed/split/removed). Linked partners follow the named clip: startFrame propagates as a delta to preserve l-cut / j-cut offsets; tracks stay with the named clip. Multicam clips must move as a whole group; partial group moves and camera lane changes are refused.",
        inputSchema: objectSchema(
            properties: [
                "moves": [
                    "type": "array",
                    "description": "Per-clip move requests. At least one of toTrack or toFrame is required per entry.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "clipId": ["type": "string", "description": "The clip ID to move."],
                            "toTrack": ["type": "integer", "description": "Destination track index (0-based). Omit to keep the clip on its current track."],
                            "toFrame": ["type": "integer", "description": "Destination start frame. Omit to keep the clip at its current start."],
                        ],
                        "required": ["clipId"],
                    ],
                ],
            ],
            required: ["moves"]
        )
    )

    public static let removeClips = AgentTool(
        name: .removeClips,
        description: "Removes one or more clips by ID as a single undoable action. Any clip that belongs to a link group (e.g. a video with its paired audio) takes its whole group with it, matching the UI's linked-delete behavior.",
        inputSchema: objectSchema(
            properties: [
                "clipIds": [
                    "type": "array",
                    "description": "Clip IDs to remove.",
                    "items": ["type": "string"],
                ],
            ],
            required: ["clipIds"]
        )
    )

    public static let splitClips = AgentTool(
        name: .splitClips,
        description: "Splits clips into two at one or more cut points, all in a single undoable action. A split only inserts a boundary — it never trims media or moves clips, so unlike ripple_delete_ranges nothing shifts and there's no gap to close.\n\nTwo modes — pass exactly one:\n• splits: an array of {clipId, atFrame} (project frames). Use when you know the clip IDs.\n• trackIndex + frames: cut one track at the given project frames; each frame is matched to whichever clip on that track contains it. Pairs naturally with get_transcript / get_timeline project frames.\n\nEvery frame must fall strictly between a clip's start and end. Multiple cuts on the SAME clip are allowed — pass all the frames at once and each is resolved against the current sub-clips. Duplicate cut points are ignored. Linked audio/video partners are split at the same frame so A/V stays in sync, and the right halves are regrouped into their own link pair. One bad cut point rejects the whole call with no partial state.",
        inputSchema: objectSchema(
            properties: [
                "splits": [
                    "type": "array",
                    "description": "Explicit cuts. Each item is {clipId, atFrame}.",
                    "items": objectSchema(
                        properties: [
                            "clipId": ["type": "string", "description": "The clip ID to split"],
                            "atFrame": ["type": "integer", "description": "Project frame to split at (strictly between clip start and end)"],
                        ],
                        required: ["clipId", "atFrame"]
                    ),
                ],
                "trackIndex": ["type": "integer", "description": "Track to cut (use with 'frames')"],
                "frames": [
                    "type": "array",
                    "description": "Project frames to cut on trackIndex; each is matched to the clip containing it.",
                    "items": ["type": "integer"],
                ],
            ],
            required: []
        )
    )

    public static let rippleDeleteRanges = AgentTool(
        name: .rippleDeleteRanges,
        description: "Cuts one or more ranges out and closes the gaps in one undoable action — the fast path for filler-word/dead-air removal. Replaces hand-cranked split_clips → remove_clips → move_clips loops: pass every range at once.\n\nTwo modes — pass exactly one of clipId or trackIndex:\n• trackIndex (preferred for transcript-driven cuts): ranges are PROJECT frames and may span any number of clips on that track. get_transcript returns a clips array with nested words in project frames — collect every cut across the whole timeline and pass them in ONE call, no per-clip splitting and no re-reading the timeline between cuts. units must be 'frames'.\n• clipId: ranges are cut within that single clip only, clamped to its visible span. Allows units 'seconds' (source-media seconds, e.g. inspect_media WITHOUT a clipId or search_media hits); 'frames' = project frames. Use when you already have one clip's per-word timestamps.\n\nOverlapping ranges merge. Linked audio/video partners of every touched clip are cut on the same span so A/V stays in sync. Remaining clips shift left to close every gap; sync-locked tracks shift along to preserve alignment (their content isn't cut). Refuses without changing anything if a sync-locked track can't absorb the shift (e.g. it would move past frame 0). The refusal names the blocking track (e.g. \"V2\") — map it to its index via get_timeline and pass that index in ignoreSyncLockedTracks to cut anyway, leaving that track's clips in place. Returns the anchor track's post-cut layout (clip ids/frames) so you don't need to re-read.",
        inputSchema: objectSchema(
            properties: [
                "trackIndex": ["type": "integer", "description": "Cut project-frame ranges spanning every clip they cross on this track, in one call. From get_transcript's clips array. Mutually exclusive with clipId; requires units 'frames'."],
                "clipId": ["type": "string", "description": "Cut ranges within this single clip only, clamped to its visible span. Mutually exclusive with trackIndex."],
                "ranges": [
                    "type": "array",
                    "description": "Ranges to remove, each a [start, end] pair (end > start). In the unit given by 'units'.",
                    "items": ["type": "array", "items": ["type": "number"], "minItems": 2, "maxItems": 2],
                ],
                "units": ["type": "string", "enum": ["seconds", "frames"], "description": "Interpretation of range values. 'frames' (default) = project/timeline frames, matching get_transcript and inspect_media-with-clipId. 'seconds' = source-media seconds (clipId mode only)."],
                "ignoreSyncLockedTracks": [
                    "type": "array",
                    "items": ["type": "integer"],
                    "description": "Track indices to exempt from sync-lock for this call only. Their clips stay put instead of shifting to close the gap. Use to get past a refusal naming a sync-locked overlay track (e.g. a text track that can't absorb the shift) when the cut doesn't touch that track's content.",
                ],
            ],
            required: ["ranges"]
        )
    )

    public static let undo = AgentTool(
        name: .undo,
        description: "Reverts the latest action from the editor's shared undo history, whether the user or agent made it. Call only when that latest action should be reversed. For example, verify a cut with get_transcript, then undo if it overshot and retry with corrected ranges. After undoing, ids and frames returned by the reverted action may be invalid; re-read with get_timeline or get_transcript before editing again. redo re-applies an undone action. Takes no arguments.",
        inputSchema: objectSchema()
    )

    public static let getTranscript = AgentTool(
        name: .getTranscript,
        description: "Returns the spoken transcript of the CURRENT timeline in project frames — the post-edit caption track in one call. Unlike inspect_media (which transcribes one source asset in isolation, in source seconds), this walks every audio/video clip on the timeline, maps each word through that clip's trim/speed/position, and concatenates in timeline order. Deleted ranges are gone by construction, so after cuts this always reflects what's actually audible — no stale results, no per-clip frame math. Pass trackIndex to isolate one dialogue or multicam mic track; omit it to read every eligible timeline source (multicam defaults to its master mic). Transcription runs on-device.\n\nReturns clips in timeline order, each with its words as compact [index, text, startFrame, endFrame] rows, end exclusive. The span from one word's endFrame to the next word's startFrame is non-speech: a pause, breath, or dead air. The index is a stable, 0-based position in the requested transcript; pass it straight to remove_words to cut that word (the intuitive path for text-based editing). Indices stay stable when paged with a window. Capped at 10000 words; page with startFrame/endFrame using nextStartFrame.\n\nFor comprehension rather than cutting — summarizing, finding a topic, take selection on long media — pass granularity='segments': sentence rows [firstWordIndex, text, start, end] at a fraction of the tokens, whose firstWordIndex jumps you back into word mode for the cut window.\n\nUse for transcript-driven edits (filler-word / dead-air removal, locating a quote, take selection) and to verify what remains after cutting. To cut, prefer remove_words (give it the indices); drop to ripple_delete_ranges only for non-word-aligned spans. After cutting, run check_cuts.",
        inputSchema: objectSchema(
            properties: [
                "startFrame": ["type": "integer", "description": "Optional. Only return words ending after this project frame. Use with the returned nextStartFrame to page a long timeline."],
                "endFrame": ["type": "integer", "description": "Optional. Only return words starting before this project frame."],
                "clipId": ["type": "string", "description": "Scope the transcript to a single clip — returns only what that clip says, in project frames. Answers \"what's in clip X?\" without scanning the whole timeline."],
                "trackIndex": ["type": "integer", "description": "Scope transcription to one current timeline track from get_timeline. Use this to choose a dialogue or multicam mic lane. Mutually exclusive with clipId."],
                "granularity": ["type": "string", "enum": ["words", "segments"], "description": "words (default) for cutting with remove_words; segments for cheap sentence-level reading — rows carry firstWordIndex to drill back into words."],
                "language": ["type": "string", "description": "Optional BCP-47 speech language."],
            ]
        )
    )

    public static let removeWords = AgentTool(
        name: .removeWords,
        description: "Cut speech by the word, Descript-style — the primary tool for text-based editing (filler words, flubbed sentences, dropped retakes, tightening a ramble). Pass words for precise get_transcript indices/ranges, or matches for exact filler tokens like \"um\" and \"uh\". This resolves them to frames, removes the surrounding pause so survivors don't end up double-spaced, merges adjacent removals, cuts linked A/V partners, and closes the gaps. You never deal in frame numbers — that's the whole point versus ripple_delete_ranges.\n\nWorkflow: call get_transcript, read it as prose, then pass the indices of the words to drop. Omit language by default; remove_words reuses the previous get_transcript track selection so word indices stay aligned. Words across multiple clips on ONE track are handled in a single undoable action, and any linked A/V partner (e.g. the video paired with this audio) is cut automatically. Edit one track at a time: if your indices span multiple unlinked tracks (e.g. two separate mics), the call is refused — cut each track in its own call, or link the tracks into one unit first. After it runs, indices have shifted — re-read get_transcript before another remove_words.\n\nWhen to use which: words for selective edits after reading the transcript; matches for removing every exact filler token; ripple_delete_ranges only for spans that aren't word-aligned. Verify reworded retakes and sub-frame seam fragments against the word list, not a summary.",
        inputSchema: objectSchema(
            properties: [
                "words": [
                    "type": "array",
                    "description": "Words to remove, by get_transcript index. Each element is either a single index (e.g. 42) or an inclusive [startIndex, endIndex] span (e.g. [12, 18]). Mutually exclusive with matches. Re-read after any edit.",
                    "items": ["type": ["integer", "array"]],
                ],
                "matches": [
                    "type": "array",
                    "items": ["type": "string"],
                    "description": "Exact single-word tokens to remove everywhere, case-insensitive with surrounding punctuation ignored, e.g. [\"um\", \"uh\", \"hmm\"]. Mutually exclusive with words. Avoid broad words like \"like\" unless the user explicitly wants every occurrence removed.",
                ],
                "cutAggressiveness": [
                    "type": "string",
                    "enum": ["tight", "balanced", "loose"],
                    "description": "How much silence to leave between the words on either side of a cut. 'tight' butts them close (snappy, can feel clipped), 'balanced' (default) keeps a natural beat, 'loose' leaves more breathing room. The removed words' own frames always go regardless.",
                ],
                "language": ["type": "string", "description": "Optional BCP-47 speech language for local transcription. Omit to reuse the previous get_transcript language."],
            ],
            required: []
        )
    )

    public static let manageMarkers = AgentTool(
        name: .manageMarkers,
        description: "Creates, updates, or deletes one persistent timeline marker. A zero duration marks one frame; a positive duration is half-open. Status tracks the review workflow: open is awaiting work, review is ready for user approval, and resolved is accepted. Set review only after applying and verifying the requested edit. Set resolved only when the user explicitly approves or requests it.",
        inputSchema: objectSchema(
            properties: [
                "action": ["type": "string", "enum": ["create", "update", "delete"]],
                "markerId": ["type": "string", "description": "Required for update/delete. From get_timeline."],
                "name": ["type": "string", "description": "Omit or leave empty to use the next default name, such as Marker 3."],
                "startFrame": ["type": "integer", "description": "Timeline frame."],
                "durationFrames": ["type": "integer", "description": "0 for a point; positive for a range."],
                "color": ["type": "string", "description": "#RGB, #RRGGBB, or #RRGGBBAA."],
                "comment": ["type": "string"],
                "status": ["type": "string", "enum": ["open", "review", "resolved"]],
            ],
            required: ["action"]
        )
    )

    public static let setClipProperties = AgentTool(
        name: .setClipProperties,
        description: "Apply the same generic clip property values to one or more clips in a single undoable action. Pass any combination of durationFrames, trimStartFrame, trimEndFrame, speed, volumeDb, opacity, fades, edgeRounding, edgeSoftness, transform, crop, or blendMode (video/image clips only). For text content, typography, captions, and text animation, use update_text.\n\nNOT for preview layout — split screen, picture-in-picture, grid, sidebar, and any multi-clip canvas arrangement belong to apply_layout, which sets transform and crop together. Do not use transform or crop here (or set_keyframes position/scale/crop) to build those layouts.\n\nAll values apply to every clip in clipIds; for per-clip differences, make separate calls. trimStartFrame/trimEndFrame are offsets from the source media, not the timeline. Trims and length always span the clip's source: trimStartFrame + durationFrames × speed + trimEndFrame = source length, so the field you omit is derived — trimEndFrame follows durationFrames and trimStartFrame, passing trimEndFrame without durationFrames sets the length, and passing all three must add up exactly. A request that runs past either end of the source is refused. speed 1.0 is normal, <1.0 slows (clip gets longer on the timeline), >1.0 speeds up. volumeDb is −60 through +15 dB; 0 dB keeps source level and −60 dB is mute. opacity is 0.0–1.0. fadeInFrames/fadeOutFrames are clip-relative lengths; 0 clears that fade, and their sum must fit within the resulting clip duration. Fades multiply existing opacity or volume keyframes instead of replacing them: visual/text clips fade opacity, while audio clips fade gain. Fades are per-clip and don't propagate to linked media — include both the visual clip id and its nested audio.id from get_timeline to fade picture and sound together. edgeRounding and edgeSoftness are 0.0–1.0, where 1 reaches half the shorter visible edge. transform is for rare single-clip tweaks only — 0–1 normalized canvas coords, partial merge; rotation is clockwise degrees; flipHorizontal/flipVertical mirror across the axis.\n\nFor moves and start-frame changes, use move_clips. For animated values (keyframes), use set_keyframes — setting volumeDb, opacity, transform.rotation, or crop here clears any existing keyframe track on that property.\n\nTiming changes (durationFrames, trimStartFrame, trimEndFrame, speed) on a linked clip carry over to its linked partner so audio/video stay in sync — same as the timeline UI. Per-clip fields (volumeDb, opacity, fades, edgeRounding, edgeSoftness, transform, crop, blendMode) don't propagate. trim and speed are skipped for text partners.\n\nTiming fields (trims, durationFrames, speed) are refused on multicam clips — they would slip the clip out of sync; property fields stay editable, and angle changes go through change_cam.",
        inputSchema: objectSchema(
            properties: [
                "clipIds": [
                    "type": "array",
                    "description": "Clip IDs to update. The property values below apply to every clip in this list.",
                    "items": ["type": "string"],
                ],
                "durationFrames": ["type": "integer", "description": "New duration in frames. The clip keeps its start; the tail extends into or gives back unused source, adjusting trimEndFrame."],
                "trimStartFrame": ["type": "integer", "description": "SOURCE-media offset, NOT a timeline frame: frames trimmed off the start of the source — measured in PROJECT frames (the timeline's fps, same units as startFrame/durationFrames; never the source's own fps). To turn a get_transcript project frame P into this clip's source offset, use trimStartFrame + (P − startFrame) × speed; setting trimStartFrame to that value makes the clip begin at P's source content."],
                "trimEndFrame": ["type": "integer", "description": "SOURCE-media offset, NOT a timeline frame: frames trimmed off the end of the source, in PROJECT frames. Without durationFrames it sets the clip's length; usually omit it and let it be derived."],
                "speed": ["type": "number", "description": "Playback speed multiplier (default 1.0). >1 speeds up, <1 slows down. The clip's timeline length is rescaled to keep the same source content (2x speed → half the frames), unless you also pass durationFrames to set the length explicitly."],
                "volumeDb": [
                    "type": "number",
                    "minimum": VolumeScale.floorDb,
                    "maximum": VolumeScale.ceilingDb,
                    "description": "Volume in decibels from −60 through +15. 0 dB keeps source level; −60 dB is mute. Clears existing volume keyframes.",
                ],
                "opacity": ["type": "number", "description": "Opacity 0.0-1.0. Clears any existing opacity keyframes."],
                "fadeInFrames": ["type": "integer", "minimum": 0, "description": "Fade length from the clip's first frame. 0 clears it. Multiplies existing opacity/volume keyframes."],
                "fadeOutFrames": ["type": "integer", "minimum": 0, "description": "Fade length ending at the clip's last frame. 0 clears it. fadeInFrames + fadeOutFrames must not exceed the resulting clip duration."],
                "fadeInInterpolation": ["type": "string", "enum": ["linear", "smooth"], "description": "Curve for the fade in. Omit to keep the current curve."],
                "fadeOutInterpolation": ["type": "string", "enum": ["linear", "smooth"], "description": "Curve for the fade out. Omit to keep the current curve."],
                "edgeRounding": ["type": "number", "minimum": 0, "maximum": 1, "description": "Video, image, Lottie, and nested timeline clips only. Uniform edge rounding from 0 (square) to 1 (half the shorter visible edge)."],
                "edgeSoftness": ["type": "number", "minimum": 0, "maximum": 1, "description": "Video, image, Lottie, and nested timeline clips only. Edge feathering from 0 (crisp) to 1 (half the shorter visible edge)."],
                "transform": [
                    "type": "object",
                    "description": "Single-clip only — not for split screen, PIP, or grid (use apply_layout). Partial transform; omitted fields keep current values. Static rotation uses clockwise degrees and clears rotation keyframes.",
                    "properties": [
                        "centerX": ["type": "number"],
                        "centerY": ["type": "number"],
                        "width": ["type": "number"],
                        "height": ["type": "number"],
                        "rotation": ["type": "number", "description": "Clockwise degrees."],
                        "flipHorizontal": ["type": "boolean", "description": "Mirror across the vertical axis."],
                        "flipVertical": ["type": "boolean", "description": "Mirror across the horizontal axis."],
                    ],
                ],
                "crop": [
                    "type": "object",
                    "description": "Static source crop for video, image, Lottie, and nested timeline clips. Partial; omitted edges keep current values. Insets are 0–1 of the source (left/top/right/bottom). All zeros restore the full source. Clears crop keyframes. Not for split screen/PIP/grid — use apply_layout.",
                    "properties": [
                        "left": ["type": "number", "description": "Inset from the source left edge, 0–1."],
                        "top": ["type": "number", "description": "Inset from the source top edge, 0–1."],
                        "right": ["type": "number", "description": "Inset from the source right edge, 0–1."],
                        "bottom": ["type": "number", "description": "Inset from the source bottom edge, 0–1."],
                    ],
                ],
                "blendMode": [
                    "type": "string",
                    "enum": BlendMode.allCases.map(\.rawValue),
                    "description": "Video/image clips only. How the clip composites over the tracks below it (Premiere/Photoshop blend modes). 'normal' is the default (source-over) and clears any blend. Rejected on text/audio clips.",
                ],
            ],
            required: ["clipIds"]
        )
    )

    public static let setKeyframes = AgentTool(
        name: .setKeyframes,
        description: "Set animated keyframes on one property of one clip. Replaces the existing keyframe track for that property (pass an empty array to clear). Frames are CLIP-RELATIVE offsets (0 = first frame of the clip), so keyframes follow the clip when it moves. Rows are sorted by frame internally and the LAST row for any duplicate frame wins. Values must be finite numbers. Each row is `[frame, ...values, interp?]` where interp ∈ {linear, hold, smooth} (default smooth).\n\nProperties and their value layouts:\n  • volumeDb `[frame, decibels]` — −60 through +15 dB; 0 dB keeps source level and −60 dB is mute\n  • opacity `[frame, value]` — value 0.0–1.0\n  • rotation `[frame, degrees]` — clockwise degrees\n  • position `[frame, topLeftX, topLeftY]` — TOP-LEFT corner in 0–1 normalized canvas coords. NOT the center. (Default static transform centers a full-canvas clip, so top-left of the static is (0, 0); a centered half-size clip has top-left (0.25, 0.25).)\n  • scale `[frame, width, height]` — clip's normalized width and height in 0–1 canvas coords (1.0 = fills the canvas axis), NOT a scale factor. Text clips use this same track; use matching width/height ratios for uniform text scale.\n  • crop `[frame, top, right, bottom, left]` — animated side insets in 0–1 of the source media. Constant crop belongs on set_clip_properties.\n  • blur `[frame, radius]` — whole-layer Gaussian blur from 0–100 px; supported by visual clips including video, images, text, and nested timelines.\n\nMotion keyframes (position/scale/rotation) override the static `transform` value when active.",
        inputSchema: objectSchema(
            properties: [
                "clipId": ["type": "string", "description": "The clip ID."],
                "property": [
                    "type": "string",
                    "enum": ["volumeDb", "opacity", "rotation", "position", "scale", "crop", "blur"],
                    "description": "Which property's keyframe track to set.",
                ],
                "keyframes": [
                    "type": "array",
                    "description": "Replacement keyframe rows. Empty array clears the track. Row shape depends on property — see tool description.",
                    "items": [
                        "type": "array",
                        "minItems": 2,
                        "items": [
                            "anyOf": [
                                ["type": "number"],
                                ["type": "string", "enum": ["linear", "hold", "smooth"]],
                            ],
                        ],
                    ],
                ],
            ],
            required: ["clipId", "property", "keyframes"]
        )
    )

    public static let getMedia = AgentTool(
        name: .getMedia,
        description: "The library inventory: media assets, folders, and timelines. Call before referencing any asset — every mediaRef in other tools comes from the asset ids returned here. Assets report name, type, durationSeconds, width/height/fps, hasAudio, and folder path. generationStatus appears only while an import, render, or recording is unresolved (generating | downloading | rendering | failed) — its absence means the asset is ready.\n\nFilters: ids (poll specific placeholders cheaply), folder (a path; includes subfolders), pending:true (only unresolved imports and renders). Filtered reads return just the matching assets; unfiltered reads also include folders (as paths) and timelines. Each asset also reports path (its file on disk, for handing to other tools) and offline: true when that file is missing.",
        inputSchema: objectSchema(
            properties: [
                "ids": [
                    "type": "array",
                    "items": ["type": "string"],
                    "description": "Optional. Return only these asset ids — the cheap way to poll an import placeholder.",
                ],
                "folder": ["type": "string", "description": "Optional folder path filter, e.g. 'B-roll/Sunset'. Includes subfolders."],
                "pending": ["type": "boolean", "description": "Optional. true returns only assets with an unresolved generationStatus."],
            ]
        )
    )

    public static let setProjectSettings = AgentTool(
        name: .setProjectSettings,
        description: "Change the project's frame rate, resolution, or aspect ratio. Pass fps, explicit width+height, aspectRatio, or quality. aspectRatio accepts presets or a custom width:height value and preserves the current short-edge resolution unless quality is also supplied. Explicit width/height can't be combined with aspectRatio or quality. The timeline's existing clips are re-fitted automatically: auto-fit transforms recalculate for the new canvas size, and all frame positions/durations rescale when fps changes. Undoable.",
        inputSchema: objectSchema(
            properties: [
                "fps": ["type": "integer", "description": "Frame rate in frames per second. Common values: 24, 25, 30, 48, 50, 60."],
                "width": ["type": "integer", "description": "Canvas width in pixels. Requires height for an exact resolution. Mutually exclusive with aspectRatio and quality."],
                "height": ["type": "integer", "description": "Canvas height in pixels. Requires width for an exact resolution. Mutually exclusive with aspectRatio and quality."],
                "aspectRatio": ["type": "string", "description": "Canvas aspect ratio as width:height, such as '16:9', '3:2', or '2.39:1'. Preserves the current short edge, or uses quality when supplied. Mutually exclusive with width/height."],
                "quality": ["type": "string", "enum": ["720p", "1080p", "2K", "4K"], "description": "Resolution quality preset — scales the short edge to the target while preserving the current (or specified) aspect ratio."],
            ]
        )
    )

    public static let addClips = AgentTool(
        name: .addClips,
        description: "Places one or more media assets on the timeline as a single undoable action. Each entry's asset type must be compatible with its target track (video/image are interchangeable across video/image tracks; audio requires an audio track). When a video asset with audio is placed on a video track, a linked audio clip is automatically created on an audio track (an existing one if available, otherwise a new one). The whole batch is one undo step.\n\ntrackIndex is optional. Omit it on all entries and the tool auto-creates the needed tracks — one shared video track for visual entries (above existing visuals) and one shared audio track for audio entries (appended below existing audio, so linked dialogue on A1 stays put and music/VO land on A2+). To target existing tracks, set trackIndex on every entry. Mixing (some entries specify, others omit) is rejected — split into two calls.\n\nTracks work as layers: clips on the SAME track are sequential — if a new clip's range overlaps an existing clip on that track, the existing clip is trimmed/split/removed to make room, matching the UI's drag-onto-track overwrite behavior.\n\nNESTING: mediaRef may also be a timelineId — the timeline is placed as a single live nested clip (mediaType 'sequence'), with a linked audio clip when the child has audio. Duration defaults to the child's full length; source and endFrame work as for video. Cycles (a timeline containing itself) and empty timelines are rejected.",
        inputSchema: objectSchema(
            properties: [
                "entries": [
                    "type": "array",
                    "description": "Clips to add. Each entry is validated up front; one bad entry rejects the whole call with no partial state.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "mediaRef": ["type": "string", "description": "ID of the media asset from get_media"],
                            "trackIndex": ["type": "integer", "description": "Optional. Track index (0-based). Omit on every entry to auto-create one shared track per asset zone (video/audio)."],
                            "startFrame": ["type": "integer", "description": "Timeline frame position to place the clip (project frames)."],
                            "endFrame": ["type": "integer", "description": "Optional. Occupy timeline frames [startFrame, endFrame) — a gap from get_timeline copies straight in. For stills and frame-exact fills. Mutually exclusive with source."],
                            "source": ["type": "array", "items": ["type": "number"], "description": "Optional. [startSeconds, endSeconds] — which span of the source to use, in the source seconds search_media hits and inspect_media segments speak. For stills this is the display length in seconds. Omit both for the whole asset. Mutually exclusive with endFrame."],
                        ],
                        "required": ["mediaRef", "startFrame"],
                    ],
                ],
            ],
            required: ["entries"]
        )
    )

    public static let insertClips = AgentTool(
        name: .insertClips,
        description: "Inserts one or more media assets at a single point and RIPPLES: every clip at or after atFrame is pushed right to open a gap, so nothing is overwritten. This is the non-destructive counterpart to add_clips (which clears the landing region, trimming/splitting/removing whatever's there). Use insert_clips to splice footage in without losing existing clips; use add_clips to fill empty space or deliberately overwrite.\n\nEntries are laid end-to-end starting at atFrame on the target track (entry[0] at atFrame, entry[1] immediately after, ...). The push equals the sum of the entries' durations and is applied to the target track, every sync-locked track, AND the audio track any auto-created linked audio lands on — so a clip and its linked audio stay aligned. As in add_clips, a video asset with audio spawns a linked audio clip. One undoable action; one bad entry rejects the whole call with no partial state.\n\ntrackIndex is required — ripple needs an existing track to push. For placement into empty space, use add_clips.\n\nAs in add_clips, mediaRef may be a timelineId to splice in a nested timeline.",
        inputSchema: objectSchema(
            properties: [
                "trackIndex": ["type": "integer", "description": "Track index (0-based, from get_timeline) to insert into and ripple."],
                "atFrame": ["type": "integer", "description": "Timeline frame (project frames) where insertion begins. Every clip at or after this frame on rippled tracks shifts right by the total inserted duration."],
                "entries": [
                    "type": "array",
                    "description": "Clips to insert, placed sequentially from atFrame. Validated up front; one bad entry rejects the whole call.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "mediaRef": ["type": "string", "description": "ID of the media asset from get_media."],
                            "source": ["type": "array", "items": ["type": "number"], "description": "Optional. [startSeconds, endSeconds] — which span of the source to use, in source seconds; for stills, the display length. Omit for the whole asset. Mutually exclusive with durationFrames."],
                            "durationFrames": ["type": "integer", "description": "Optional. Exact length in project frames (entries stack end-to-end, so they have lengths, not positions). Mutually exclusive with source."],
                        ],
                        "required": ["mediaRef"],
                    ],
                ],
            ],
            required: ["trackIndex", "atFrame", "entries"]
        )
    )

    public static let manageTracks = AgentTool(
        name: .manageTracks,
        description: "Reorders, names, configures, or removes tracks in one undoable action. Prefer stable trackId selectors; numeric indexes use the order at call time. Index 0 renders on top, and reorder destinations must stay within the track's video/audio zone. Arrays run reorder → set → remove. User-authored names are returned separately from generated V1/A1 labels. Returns receipts and the resulting track order. Tracks holding multicam clips can't be removed or sync-unlocked.",
        inputSchema: objectSchema(
            properties: [
                "reorder": [
                    "type": "array",
                    "description": "Moves, applied in order. Use to fix stacking, e.g. bring a PIP inset's track to index 0.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "trackId": ["type": "string", "description": "Stable track ID from get_timeline."],
                            "index": ["type": "integer", "description": "Track to move (0-based, current order)."],
                            "to": ["type": "integer", "description": "Exact destination index in the same type zone."],
                        ],
                        "required": ["to"],
                    ],
                ],
                "set": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "trackId": ["type": "string", "description": "Stable track ID from get_timeline."],
                            "index": ["type": "integer", "description": "Track to change (0-based, current order)."],
                            "muted": ["type": "boolean", "description": "Silence/unsilence the track's audio."],
                            "hidden": ["type": "boolean", "description": "Exclude/include a video track in the render."],
                            "syncLocked": ["type": "boolean", "description": "Whether ripple edits shift this track along."],
                            "name": [
                                "type": "string",
                                "maxLength": TrackName.maximumLength,
                                "description": "Prefer exactly one short word with no spaces. Avoid generic suffixes: use Main, Brand, Headline, Outro, Product, Dialogue, Music, SFX, Ambience, or Foley; not Main Video, Brand Text, Outro Video, or Audio Bed. Preserve an exact user-supplied name and pass an empty string to clear it.",
                            ],
                        ],
                    ],
                ],
                "remove": [
                    "type": "array",
                    "description": "Tracks to remove with all their clips. Prefer {trackId}; bare integers are legacy current indexes.",
                    "items": ["type": ["integer", "object"], "properties": ["trackId": ["type": "string"]]],
                ],
            ]
        )
    )

    public static let addTexts = AgentTool(
        name: .addTexts,
        description: "Adds text clips as timeline layers. Omit trackIndex on every entry to create one new top video track; otherwise set trackIndex on every entry. Text boxes auto-fit their content; transform optionally sets their alignment-relative horizontal anchor, vertical center, Z rotation, and static X/Y perspective tilt. Left-aligned text grows rightward from x, centered text grows around x, and right-aligned text grows leftward from x. Use style widthScale and heightScale to stretch glyphs. Use the nested style object for typography, outline, shadow, background, and whole-layer Gaussian blur. fillMode 'footage' stencils layers below through the letter shapes over a matte set by style.color; it defaults to black when color is omitted. 'inverted' renders white glyphs with Difference blending and ignores color, outline, shadow, and background while active. Use add_captions for spoken audio captions. Unknown fields are rejected.",
        inputSchema: objectSchema(
            properties: [
                "entries": [
                    "type": "array",
                    "description": "Text clips to add.",
                    "items": [
                        "type": "object",
                        "properties": mergedProperties([
                            "trackIndex": ["type": "integer", "description": "Existing non-audio track. Omit on all entries to create a new top track."],
                            "startFrame": ["type": "integer", "description": "Timeline start frame."],
                            "endFrame": ["type": "integer", "description": "Occupy timeline frames [startFrame, endFrame) — copy a clip's frames pair to title exactly that span."],
                            "content": ["type": "string", "description": "Text. Supports \\n."],
                            "transform": [
                                "type": "object",
                                "description": "Optional position and rotation. Omitted x or y uses the default centered position. Size always auto-fits the text.",
                                "properties": textTransformProperties(),
                            ],
                        ], textStyleProperties(detailed: false), [
                            "animation": ["type": "string", "enum": TextAnimation.Preset.agentValues, "description": "Animation preset; off clears."],
                            "highlightColor": ["type": "string", "description": "Active-word hex."],
                            "fillMode": ["type": "string", "enum": TextFillMode.allCases.map(\.rawValue), "description": "color = solid typography (default). footage = stencil layers below through the letter shapes over a matte set by style.color, defaulting to black when color is omitted. inverted = white Difference-blended glyphs; color, outline, shadow, and background are ignored while active."],
                        ]),
                        "required": ["startFrame", "endFrame", "content"],
                    ],
                ],
            ],
            required: ["entries"]
        )
    )

    public static let updateText = AgentTool(
        name: .updateText,
        description: "Updates text clips or a captionGroupId. The nested style object is a partial patch: omitted values stay unchanged. Use it for typography, color, outline, shadow, background, and whole-layer Gaussian blur. style.blur is measured in 1080p canvas pixels, scales with output resolution, and 0 removes it; setting it clears blur keyframes. Use style widthScale and heightScale to stretch glyphs. fillMode 'footage' stencils layers below through the glyphs over a matte set by style.color; entering it defaults to black when color is omitted. 'inverted' renders white glyphs with Difference blending and ignores color, outline, shadow, and background while active. Content and layout-affecting style changes auto-fit the box while preserving its alignment-relative x anchor. transform can reposition, rotate, or apply static X/Y perspective tilt without changing its size. Static Z rotation uses clockwise degrees and clears rotation keyframes. Unknown fields are rejected.",
        inputSchema: objectSchema(
            properties: mergedProperties([
                "clipIds": [
                    "type": "array",
                    "items": ["type": "string"],
                    "description": "Text clip IDs. Optional if captionGroupId is given.",
                ],
                "captionGroupId": ["type": "string", "description": "Caption group id from get_timeline."],
                "content": ["type": "string", "description": "Replacement text. Supports \\n."],
                "transform": [
                    "type": "object",
                    "description": "Partial position and rotation; omitted fields keep current values. Size remains auto-fit.",
                    "properties": textTransformProperties(),
                ],
            ], textStyleProperties(detailed: true), [
                "animation": ["type": "string", "enum": TextAnimation.Preset.agentValues, "description": "Animation preset; off clears."],
                "highlightColor": ["type": "string", "description": "Active-word hex."],
                "wordStyles": [
                    "type": "array",
                    "description": "Static look for individual words, by 0-based word index in the clip's text. Each entry replaces that word's style; an entry with only `word` clears it; an empty array clears every word style. Styles are dropped for words that no longer exist after a content change.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "word": ["type": "integer", "minimum": 0, "description": "0-based word index."],
                            "color": ["type": "string", "description": "Text hex for this word."],
                            "background": ["type": "string", "description": "Block hex behind this word."],
                            "opacity": ["type": "number", "minimum": 0, "maximum": 1],
                        ],
                        "required": ["word"],
                    ],
                ],
                "fillMode": ["type": "string", "enum": TextFillMode.allCases.map(\.rawValue), "description": "color = solid typography. footage = stencil layers below through the letter shapes over a matte set by style.color, defaulting to black when entering without color. inverted = white Difference-blended glyphs; color, outline, shadow, and background are ignored while active."],
            ]),
            required: []
        )
    )

    public static let addShapes = AgentTool(
        name: .addShapes,
        description: "Adds rectangles, ellipses and lines as timeline clips, for building graphics out of editable parts: panels, cards, bars, dividers, rings, underlines, dots. Each shape is its own clip, so it can be moved, restyled, keyframed with set_keyframes (position, scale, rotation, opacity), blurred, masked and blended like any visual clip. Omit trackIndex on every entry to stack the shapes on new top tracks in the order given: later entries paint over earlier ones they share frames with, so list background first. Otherwise set trackIndex on every entry; that track's clips under the shape are overwritten. Positions and sizes are fractions of the canvas (0–1, origin top-left); a rectangle or ellipse with only width or only height is drawn square or circular in pixels. Put text on top with add_texts. Restyle later with update_shapes and move or resize with set_clip_properties transform. Unknown fields are rejected.",
        inputSchema: objectSchema(
            properties: [
                "entries": [
                    "type": "array",
                    "description": "Shapes to add, bottom of the stack first.",
                    "items": [
                        "type": "object",
                        "properties": mergedProperties([
                            "kind": ["type": "string", "enum": ClipShape.Kind.allCases.map(\.rawValue), "description": "rectangle and ellipse are placed by x, y, width, height and rotation. line is placed by from, to and thickness."],
                            "trackIndex": ["type": "integer", "description": "Existing video track. Omit on all entries to stack on new top tracks."],
                            "startFrame": ["type": "integer", "description": "Timeline start frame."],
                            "endFrame": ["type": "integer", "description": "Occupy timeline frames [startFrame, endFrame)."],
                            "x": ["type": "number", "description": "Rectangle/ellipse centre, 0 left to 1 right. Default 0.5."],
                            "y": ["type": "number", "description": "Rectangle/ellipse centre, 0 top to 1 bottom. Default 0.5."],
                            "width": ["type": "number", "description": "Rectangle/ellipse width as a fraction of canvas width."],
                            "height": ["type": "number", "description": "Rectangle/ellipse height as a fraction of canvas height."],
                            "rotation": ["type": "number", "description": "Rectangle/ellipse clockwise degrees."],
                            "from": ["type": "array", "items": ["type": "number"], "description": "Line start [x, y] in 0–1 canvas coordinates."],
                            "to": ["type": "array", "items": ["type": "number"], "description": "Line end [x, y] in 0–1 canvas coordinates."],
                            "thickness": ["type": "number", "description": "Line weight in 1080p canvas pixels; scales with output resolution. Default 8."],
                            "opacity": ["type": "number", "minimum": 0, "maximum": 1],
                        ], shapeStyleProperties()),
                        "required": ["kind", "startFrame", "endFrame"],
                    ],
                ],
            ],
            required: ["entries"]
        )
    )

    public static let updateShapes = AgentTool(
        name: .updateShapes,
        description: "Restyles shape clips made with add_shapes. A partial patch: omitted values stay unchanged, and the same patch applies to every clip in clipIds. Changes the look only; move, resize, rotate or fade a shape with set_clip_properties, and animate it with set_keyframes. A shape must keep a fill or a stroke. Unknown fields are rejected.",
        inputSchema: objectSchema(
            properties: mergedProperties([
                "clipIds": ["type": "array", "items": ["type": "string"], "description": "Shape clip IDs."],
                "kind": ["type": "string", "enum": ClipShape.Kind.allCases.map(\.rawValue), "description": "Swaps the drawn shape inside the same box. A line drops its stroke; an ellipse drops its corner radius."],
            ], shapeStyleProperties()),
            required: ["clipIds"]
        )
    )

    private static func shapeStyleProperties() -> [String: [String: Any]] {
        [
            "fill": ["type": "string", "description": "Fill hex ('#RGB', '#RRGGBB' or '#RRGGBBAA'), or 'none' for an outline only. New shapes default to white. A line's colour."],
            "stroke": ["type": "string", "description": "Outline hex, or 'none' to remove it. Rectangle and ellipse only; drawn inside the box."],
            "strokeWidth": ["type": "number", "description": "Outline weight in 1080p canvas pixels; scales with output resolution. Default 4 when stroke is set."],
            "cornerRadius": ["type": "number", "minimum": 0, "maximum": 1, "description": "0 square corners to 1 fully rounded ends (a pill). Rectangle and line only."],
        ]
    }

    public static let addCaptions = AgentTool(
        name: .addCaptions,
        description: "Transcribes spoken audio and creates caption text clips on their own track. Style, animation, and transform are optional overrides: omit them ALL for the app's clean default captions (plain white Helvetica, lower-third) — do not invent fonts, colors, outlines, backgrounds, blur, or animations the user didn't ask for. style.blur adds whole-layer Gaussian blur. Pass trackIndex to caption one dialogue or multicam mic track; omit it to automatically choose the timeline track with the most speech. Transcription runs on-device. Per-word animations are timed from the transcript. Alternatively, pass subtitleMediaRef (a subtitle asset from import_media/get_media) to place that SRT/WebVTT file's cues as captions at their authored timecodes — no transcription; the file's text, timing, and default styling are used as-is (overlapping cues are trimmed so clips never overlap on the track), so subtitleMediaRef can't be combined with any other parameter. Returns the caption group summary (captionGroupId, clipCount, frameRange, shared style, textPreview) — restyle it later with update_text and that captionGroupId.",
        inputSchema: objectSchema(
            properties: mergedProperties([
                "subtitleMediaRef": ["type": "string", "description": "Subtitle asset id (type 'subtitle'). Places the file's cues at their timecodes instead of transcribing. Mutually exclusive with every other parameter."],
                "language": ["type": "string", "description": "BCP-47 speech language."],
                "trackIndex": ["type": "integer", "description": "Caption one current timeline track from get_timeline. Omit to auto-detect the dominant speech track."],
                "transform": [
                    "type": "object",
                    "description": "Caption position and rotation; size is auto-fit per caption. x uses the selected text alignment edge.",
                    "properties": textTransformProperties(),
                ],
                "censorProfanity": ["type": "boolean", "description": "Mask profanity."],
                "maxWords": ["type": "integer", "minimum": 1, "description": "Max words per caption."],
                "maxCharacters": [
                    "type": "integer",
                    "minimum": 1,
                    "description": "Max characters per caption, including spaces and punctuation. A single word may exceed this limit.",
                ],
                "maximumGapSeconds": [
                    "type": "number",
                    "minimum": CaptionGapSettings.maximumGapRange.lowerBound,
                    "maximum": CaptionGapSettings.maximumGapRange.upperBound,
                    "description": "Extend captions to close shorter gaps and hold the final caption for up to this duration. Default 0.5 seconds; 0 disables.",
                ],
            ], textStyleProperties(detailed: false), [
                "animation": ["type": "string", "enum": TextAnimation.Preset.agentValues, "description": "Caption animation preset. Omit for static captions; set only when the user asks for animation."],
                "highlightColor": ["type": "string", "description": "Active-word hex."],
            ])
        )
    )

    private static func textTransformProperties() -> [String: [String: Any]] {
        [
            "x": ["type": "number", "description": "Normalized horizontal anchor of the unrotated text box: the left edge for left alignment, center for center alignment, or right edge for right alignment."],
            "y": ["type": "number", "description": "Normalized vertical center."],
            "rotation": ["type": "number", "description": "Clockwise Z-axis degrees."],
            "rotationX": ["type": "number", "minimum": Transform.tiltRotationRange.lowerBound, "maximum": Transform.tiltRotationRange.upperBound, "description": "Static X-axis perspective rotation in degrees. Positive tips the top edge away from the viewer."],
            "rotationY": ["type": "number", "minimum": Transform.tiltRotationRange.lowerBound, "maximum": Transform.tiltRotationRange.upperBound, "description": "Static Y-axis perspective rotation in degrees. Positive brings the right edge toward the viewer."],
        ]
    }

    private static func textStyleProperties(detailed: Bool) -> [String: [String: Any]] {
        let properties: [String: [String: Any]] = [
            "style": [
                "type": "object",
                "description": "Partial text-style patch. Omitted properties keep existing values (updates) or the app's default style (new text and captions). Set only what the user asked for; omit the whole object when they didn't specify a look.",
                "properties": [
                    "fontName": ["type": "string", "description": "Font PostScript name."],
                    "fontSize": ["type": "number", "minimum": 12, "maximum": 300, "description": "Font size in canvas points."],
                    "widthScale": ["type": "number", "minimum": TextStyle.axisScaleRange.lowerBound, "maximum": TextStyle.axisScaleRange.upperBound, "description": "Glyph width multiplier. 1 preserves the font's original width."],
                    "heightScale": ["type": "number", "minimum": TextStyle.axisScaleRange.lowerBound, "maximum": TextStyle.axisScaleRange.upperBound, "description": "Glyph height multiplier. 1 preserves the font's original height."],
                    "bold": ["type": "boolean", "description": "Bold font trait."],
                    "italic": ["type": "boolean", "description": "Italic font trait."],
                    "underline": ["type": "boolean", "description": "Draw a line below the text."],
                    "strikethrough": ["type": "boolean", "description": "Draw a line through the text."],
                    "overline": ["type": "boolean", "description": "Draw a line above the text."],
                    "tracking": ["type": "number", "minimum": -20, "maximum": 100, "description": "Spacing between characters in canvas points."],
                    "lineSpacing": ["type": "number", "minimum": -100, "maximum": 300, "description": "Additional spacing between lines in canvas points."],
                    "fontCase": ["type": "string", "enum": ["mixed", "uppercase", "lowercase"], "description": "Non-destructive display casing."],
                    "alignment": ["type": "string", "enum": ["left", "center", "right"], "description": "Text alignment."],
                    "color": ["type": "string", "description": "Text color as #RGB, #RRGGBB, or #RRGGBBAA."],
                    "blur": ["type": "number", "minimum": 0, "maximum": 100, "description": "Whole-layer Gaussian blur in 1080p canvas pixels. Blurs glyphs, outline, shadow, and background; 0 removes it."],
                    "outline": [
                        "type": "object",
                        "properties": [
                            "enabled": ["type": "boolean"],
                            "color": ["type": "string", "description": "Outline color hex."],
                            "width": ["type": "number", "minimum": 0, "maximum": 40, "description": "Width in canvas points."],
                        ],
                    ],
                    "shadow": [
                        "type": "object",
                        "properties": [
                            "enabled": ["type": "boolean"],
                            "color": ["type": "string", "description": "Shadow color hex. Six-digit colors preserve the current opacity."],
                            "opacity": ["type": "number", "minimum": 0, "maximum": 1],
                            "offset": [
                                "type": "object",
                                "properties": [
                                    "x": ["type": "number", "minimum": -200, "maximum": 200],
                                    "y": ["type": "number", "minimum": -200, "maximum": 200],
                                ],
                            ],
                            "blur": ["type": "number", "minimum": 0, "maximum": 100, "description": "Blur radius in canvas points."],
                        ],
                    ],
                    "background": [
                        "type": "object",
                        "properties": [
                            "enabled": ["type": "boolean"],
                            "color": ["type": "string", "description": "Background color hex. Six-digit colors preserve the current opacity."],
                            "opacity": ["type": "number", "minimum": 0, "maximum": 1],
                            "padding": [
                                "type": "object",
                                "properties": [
                                    "x": ["type": "number", "minimum": 0, "maximum": 300],
                                    "y": ["type": "number", "minimum": 0, "maximum": 300],
                                ],
                            ],
                            "center": [
                                "type": "object",
                                "properties": [
                                    "x": ["type": "number", "minimum": -500, "maximum": 500],
                                    "y": ["type": "number", "minimum": -500, "maximum": 500],
                                ],
                            ],
                            "cornerRadius": ["type": "number", "minimum": 0, "maximum": 300, "description": "Corner radius in canvas points."],
                            "outline": [
                                "type": "object",
                                "properties": [
                                    "color": ["type": "string", "description": "Background outline color hex."],
                                    "width": ["type": "number", "minimum": 0, "maximum": 40, "description": "Background outline width in canvas points."],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
        ]
        guard !detailed, var style = properties["style"] else { return properties }
        style = schemaWithoutDescriptions(style)
        style["description"] = "Same partial style patch as update_text. Omit entirely unless the user asked for specific styling; omitted = app default style."
        return ["style": style]
    }

    private static func schemaWithoutDescriptions(_ schema: [String: Any]) -> [String: Any] {
        schema.reduce(into: [:]) { result, entry in
            guard entry.key != "description" else { return }
            if let nested = entry.value as? [String: Any] {
                result[entry.key] = schemaWithoutDescriptions(nested)
            } else if let items = entry.value as? [Any] {
                result[entry.key] = items.map { item in
                    guard let nested = item as? [String: Any] else { return item }
                    return schemaWithoutDescriptions(nested)
                }
            } else {
                result[entry.key] = entry.value
            }
        }
    }

    private static func mergedProperties(_ chunks: [String: [String: Any]]...) -> [String: [String: Any]] {
        chunks.reduce(into: [:]) { merged, chunk in
            merged.merge(chunk) { _, new in new }
        }
    }

    public static let readSkill = AgentTool(
        name: .readSkill,
        description: "Videro's skills are step-by-step playbooks for editing tasks such as a rough cut. Call with no id to list the installed skills (id, name, description); call with an id to load that skill's full instructions. Before starting a task that matches a skill's description, load it and follow the returned procedure. Works with no project open.",
        inputSchema: objectSchema(
            properties: [
                "id": ["type": "string", "description": "Optional. The skill id, exactly as listed. Omit to list skills."],
            ]
        )
    )

    public static let applyColor = AgentTool(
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
    )

    public static let setMasks = AgentTool(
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
    )

    public static let applyEffect = AgentTool(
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
        \(EffectCatalog.agentCatalog())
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
    )

    public static let inspectColor = AgentTool(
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
    )

    static func objectSchema(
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
