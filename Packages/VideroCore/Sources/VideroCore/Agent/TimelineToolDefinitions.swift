import Foundation

/// Contracts for the timeline and clip tools both platforms run.
extension SharedToolDefinitions {
    public static let createTimeline = AgentTool(
        name: .createTimeline,
        description: "Creates a timeline and switches to it — every read and edit tool now targets it. Without 'from', the new timeline is empty and inherits fps/resolution from the previously active one. With 'from', it's a full copy of that timeline — the versioning primitive: copy, then edit the copy (\"keep this and make a tighter version\", \"make a 9:16 version too\") while the original stays intact; every clip and track id in the copy is NEW, so re-read get_timeline before editing. Undoable.\n\nOnly call this when the user explicitly asks for a new timeline, copy, or alternate version. Never create one to stage work (a rough cut, then a timeline of overlays or graphics) or to protect the original — edit the active timeline in place; edits are undoable. A timeline can be placed inside another as a single clip (add_clips with the timelineId as mediaRef); it then appears as a clip with mediaType 'sequence'. Rename or delete a timeline with manage_timelines.",
        inputSchema: objectSchema(
            properties: [
                "name": ["type": "string", "description": "Optional display name. Defaults to 'Timeline N', or '<source> copy' when duplicating."],
                "from": ["type": "string", "description": "Optional timelineId to duplicate instead of creating empty."],
            ]
        )
    )

    public static let setActiveTimeline = AgentTool(
        name: .setActiveTimeline,
        description: "Switches the active timeline — the one every read and edit tool targets and the one the user sees. get_media lists the project's timelines (with timelineId). Always re-read get_timeline after switching; clip and track ids from the previous timeline are no longer valid targets.\n\nTo edit the contents of a nested timeline (a clip with mediaType 'sequence'), switch to its mediaRef. manage_timelines lists, renames, and deletes timelines.",
        inputSchema: objectSchema(
            properties: [
                "timelineId": ["type": "string", "description": "Timeline id from get_media's timelines list (or a sequence clip's mediaRef)."],
            ],
            required: ["timelineId"]
        )
    )

    public static let manageClipLinks = AgentTool(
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
    )

    public static let swapClipMedia = AgentTool(
        name: .swapClipMedia,
        description: "Replace a clip's source with another library asset while preserving its edit, timing, framing, effects, and keyframes. Linked video/audio clips that share the source are updated together. The replacement must have the same source type, contain audio when a linked audio clip needs it, and cover the current source range; extra tail remains available for trimming. Text, nested timeline, and multicam clips are refused; use change_cam for multicam.",
        inputSchema: objectSchema(
            properties: ["clipId": ["type": "string", "description": "Clip ID from get_timeline."],
                         "mediaRef": ["type": "string", "description": "Replacement asset ID from get_media."]],
            required: ["clipId", "mediaRef"]
        )
    )

    public static let copyClipSettings = AgentTool(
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
    )

    public static let applyLayout = AgentTool(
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
    )

    public static let setSpeedRamp = AgentTool(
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
    )
}
