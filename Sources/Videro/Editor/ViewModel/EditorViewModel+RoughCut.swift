import Foundation

extension EditorViewModel {
    func requestRoughCut() {
        let prompt: String
        if let range = validSelectedTimelineRange {
            prompt = L10n.string("Rough cut frames \(range.startFrame) to \(range.endFrame) of this timeline.")
        } else {
            prompt = L10n.string("Rough cut this timeline.")
        }
        agentPanelVisible = true
        agentService.send(text: prompt, mentions: [])
    }
}
