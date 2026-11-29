import Foundation
import MCP

extension ToolResult {
    func toMCPResult() -> CallTool.Result {
        let mapped: [Tool.Content] = content.map { block in
            switch block {
            case .text(let s):
                return .text(text: s, annotations: nil, _meta: nil)
            case .image(let base64, let mime):
                return .image(data: base64, mimeType: mime, annotations: nil, _meta: nil)
            }
        }
        return .init(content: mapped, isError: isError ? true : nil)
    }
}
