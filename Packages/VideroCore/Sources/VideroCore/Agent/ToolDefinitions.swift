import Foundation

public enum ToolName: String, CaseIterable, Sendable {
    // Projects
    case manageProject = "manage_project"

    // Timelines
    case getTimeline = "get_timeline"
    case inspectTimeline = "inspect_timeline"
    case createTimeline = "create_timeline"
    case setActiveTimeline = "set_active_timeline"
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

    // Multicam
    case manageMulticam = "manage_multicam"
    case changeCam = "change_cam"
    case getMulticam = "get_multicam"

    // Transcript
    case getTranscript = "get_transcript"
    case removeWords = "remove_words"
    case removeSilence = "remove_silence"
    case checkCuts = "check_cuts"
    case analyzeGaze = "analyze_gaze"
    case detectBeats = "detect_beats"

    // Text & captions
    case addTexts = "add_texts"
    case updateText = "update_text"
    case addCaptions = "add_captions"

    // Color & effects
    case applyColor = "apply_color"
    case applyEffect = "apply_effect"
    case setMasks = "set_masks"
    case setSpeedRamp = "set_speed_ramp"
    case inspectColor = "inspect_color"
    case denoiseAudio = "denoise_audio"

    // Profiles
    case editingProfiles = "editing_profiles"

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
    public static let all: [AgentTool] = [getTimeline, splitClips, removeClips, moveClips, rippleDeleteRanges, undo, getTranscript, removeWords]

    public static let getTimeline = AgentTool(
        name: .getTimeline,
        description: "Always call at the start of a session. Returns project settings (fps, resolution, totalFrames, durationSeconds), tracks with a stable trackId, their current index (what every trackIndex parameter takes), type, and clips. Clip ids are accepted by clip mutation tools; trackId is accepted by manage_tracks.\n\nEvery clip occupies frames: [start, end) — timeline frames, end exclusive, duration = end − start. gaps on a track lists its empty [start, end) spans; no gaps key means contiguous. A video clip's linked audio partner is folded into it as audio: {id, track, …} carrying only what deviates (volumeDb, effects, differing trims); the partner is not repeated on its own track, which instead reports linkedClips (its folded count). Address the audio side by its nested id.\n\nFields equal to their defaults are omitted: mediaType 'video', sourceClipType = mediaType, speed 1, volumeDb 0, opacity 1, edgeRounding 0, edgeSoftness 0, trims/fades 0, identity transform/crop, default textStyle, track muted/hidden false. Text clips never report trims. Keyframe tracks that animate nothing are shown as what they are: identity tracks are dropped, constant ones appear as the static field (e.g. crop: {left: 0.31}). A graded clip carries `color` — its grade in apply_color's own vocabulary, pasteable to other clips via apply_color's color parameter. Other effects appear as effects: [{type, params}], the exact shape apply_effect accepts.\n\nCaption clips (sharing a captionGroupId) come back per track as captionGroups summaries: clipCount, frameRange, shared style, and a textPreview — individual caption clips and their ids are NOT listed. That summary is all you need to restyle (update_text with captionGroupId) or judge coverage; the spoken words live in get_transcript. Only when you must touch individual caption clips (retime one, delete one, fix one word's style), re-read with captionDetail:true — ideally windowed — to get [clipId, startFrame, endFrame, text] rows, capped at 200 per group. Caption clips whose properties deviate from the group always appear individually in clips.\n\nmarkers contains persistent review notes with markerId, name, comment, color, startFrame, endFrame, and durationFrames. Point markers have durationFrames 0; range markers use half-open [startFrame, endFrame). Windowed reads include only markers in or intersecting the window.",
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
        description: "Reverts the latest action from the editor's shared undo history, whether the user or agent made it. Call only when that latest action should be reversed. For example, verify a cut with get_transcript, then undo if it overshot and retry with corrected ranges. After undoing, ids and frames returned by the reverted action may be invalid; re-read with get_timeline or get_transcript before editing again. Takes no arguments.",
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
