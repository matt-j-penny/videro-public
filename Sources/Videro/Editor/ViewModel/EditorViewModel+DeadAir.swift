import AppKit

@MainActor
final class DeadAirMaskCache {
    struct Key: Hashable {
        struct Member: Hashable {
            let id: String
            let mediaRef: String
            let offsetSeconds: Double

            init(_ member: MulticamSource.Member) {
                id = member.id
                mediaRef = member.mediaRef
                offsetSeconds = member.sync.offsetSeconds
            }
        }

        let groupID: String
        let member: Member
        let microphones: [Member]
        let minimumPauseSeconds: Double
        let speechPaddingSeconds: Double

        init(
            group: MulticamSource,
            member: MulticamSource.Member,
            settings: SilenceRemovalSettings
        ) {
            groupID = group.id
            self.member = Member(member)
            microphones = group.mics.map(Member.init)
            minimumPauseSeconds = settings.minimumPauseSeconds
            speechPaddingSeconds = settings.speechPaddingSeconds
        }
    }

    private static let capacity = 256
    private var values: [Key: [Bool]] = [:]
    private var insertionOrder: [Key] = []

    func value(for key: Key, build: () -> [Bool]?) -> [Bool]? {
        if let cached = values[key] { return cached }
        guard let value = build() else { return nil }
        if values.count >= Self.capacity, let evicted = insertionOrder.first {
            values.removeValue(forKey: evicted)
            insertionOrder.removeFirst()
        }
        values[key] = value
        insertionOrder.append(key)
        return value
    }

    func reset() {
        values.removeAll(keepingCapacity: true)
        insertionOrder.removeAll(keepingCapacity: true)
    }
}

/// Dead-air removal on the editor: session-cached masks feed DeadAirRemoval, which plans and ripples.
extension EditorViewModel {

    func setMinimumSilenceDuration(_ seconds: Double) {
        guard let settings = SilenceRemovalSettings(
            minimumPauseSeconds: seconds,
            speechPaddingSeconds: silenceRemovalSettings.speechPaddingSeconds
        ) else { return }
        silenceRemovalSettings = settings
    }

    func setSpeechPaddingDuration(_ seconds: Double) {
        guard let settings = SilenceRemovalSettings(
            minimumPauseSeconds: silenceRemovalSettings.minimumPauseSeconds,
            speechPaddingSeconds: seconds
        ) else { return }
        silenceRemovalSettings = settings
    }

    /// The dead-air span under `timelineFrame` in `clip`, as a timeline range. Nil when the frame isn't dead air.
    func deadAirSpanRange(clip: Clip, atTimelineFrame frame: Int) -> FrameRange? {
        let settings = silenceRemovalSettings
        return DeadAirRemoval.ranges(for: clip, fps: timeline.fps, settings: settings) {
            deadAirMask(for: $0, settings: settings)
        }.first { $0.start <= frame && frame < $0.end }
    }

    /// Dead-air ranges grouped by track; each track ripples its own spans.
    func allDeadAir() -> [(trackIndex: Int, ranges: [FrameRange])] {
        let settings = silenceRemovalSettings
        return DeadAirRemoval.allDeadAir(in: timeline, settings: settings) { deadAirMask(for: $0, settings: settings) }
    }

    func removeDeadAir(clipId: String, atTimelineFrame frame: Int) {
        guard let loc = findClip(id: clipId) else { return }
        let clip = timeline.tracks[loc.trackIndex].clips[loc.clipIndex]
        guard let range = deadAirSpanRange(clip: clip, atTimelineFrame: frame) else { return }
        if case .refused(let reason) = rippleDeleteRangesOnTrack(trackIndex: loc.trackIndex, ranges: [range]) {
            NSSound.beep()
            Log.editor.notice("remove dead air blocked: \(reason)")
        }
    }

    /// Ripples dead air track by track as one undoable action. Stops if a track refuses.
    func removeAllDeadAir() {
        let settings = silenceRemovalSettings
        guard let result = DeadAirRemoval.removeAll(
            from: timeline, settings: settings, ripplingMarkers: rippleTimelineMarkers, multicamGroups: multicamGroups,
            removableMask: { deadAirMask(for: $0, settings: settings) }
        ) else { return }
        if result.sections > 0 {
            undo.perform("Remove Dead Air") {
                if result.timeline.markers != timeline.markers { timelineMarkerPreview = nil }
                withTimelineSwap(actionName: "Remove Dead Air") { timeline = result.timeline }
            }
            pruneStaleSelection()
        }
        if let refusal = result.refusal { refuseRipple(reason: refusal) }
    }

    func deadAirSourceRanges(for clip: Clip, settings: SilenceRemovalSettings) -> [Range<Double>] {
        DeadAirRemoval.sourceRanges(for: clip, fps: timeline.fps, settings: settings) { deadAirMask(for: $0, settings: settings) }
    }

    /// The clip's removable VAD cells from the session caches; a multicam mic uses its group's.
    func deadAirMask(for clip: Clip, settings: SilenceRemovalSettings) -> [Bool]? {
        guard let group = multicamGroup(of: clip) else {
            return mediaVisualCache.deadAirMask(for: clip.mediaRef, settings: settings)
        }
        guard let member = group.member(mediaRef: clip.mediaRef) else { return nil }
        let key = DeadAirMaskCache.Key(group: group, member: member, settings: settings)
        return deadAirMaskCache.value(for: key) {
            DeadAirMaskResolver.mask(
                for: clip,
                in: group,
                settings: settings,
                quietMaskForMedia: { mediaVisualCache.quietNonSpeechMask(for: $0) }
            )
        }
    }
}
