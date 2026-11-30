import Foundation

/// Runs an agent turn through OpenAI's Codex CLI on the user's ChatGPT subscription; Codex edits through
/// Videro's local MCP server.
public enum Codex {
    public static func arguments(system: String, settings: AgentRunSettings, threadID: String?, imagePaths: [String], mcpURL: String) -> [String] {
        var arguments = ["exec"]
        if let threadID { arguments += ["resume", threadID] }
        arguments += [
            "--json",
            "--skip-git-repo-check",
            "-m", settings.model.codexModelID,
            "-c", "sandbox_mode=\"read-only\"",
            "-c", "mcp_servers.\(ClaudeCode.mcpServerName).url=\"\(mcpURL)\"",
            // Codex refuses tool calls nobody is there to approve; the user asked for these edits by chatting.
            "-c", "mcp_servers.\(ClaudeCode.mcpServerName).default_tools_approval_mode=\"approve\"",
            "-c", "developer_instructions=\(tomlString(system))",
        ]
        if settings.model.supportedReasoningEfforts.contains(settings.reasoningEffort) {
            arguments += ["-c", "model_reasoning_effort=\"\(settings.reasoningEffort.rawValue)\""]
        }
        for path in imagePaths { arguments += ["-i", path] }
        // "-" reads the prompt from standard input, which has no length limit.
        arguments.append("-")
        return arguments
    }

    /// A TOML basic string. JSON escaping is close but writes `\\/`, which TOML rejects.
    public static func tomlString(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    /// The newest user message; a chat Codex has no thread for also carries the earlier conversation.
    /// Nil when there is no user message to send.
    public static func prompt(messages: [AgentRequestMessage], includeHistory: Bool) -> String? {
        guard let lastUserIndex = messages.lastIndex(where: { $0.role == .user && !$0.text.isEmpty }) else { return nil }
        var parts: [String] = []
        if includeHistory {
            let history = messages[..<lastUserIndex].compactMap { message -> String? in
                message.text.isEmpty ? nil : "\(message.role == .user ? "User" : "Assistant"): \(message.text)"
            }
            if !history.isEmpty {
                parts.append("Earlier in this conversation:\n\n" + history.joined(separator: "\n\n"))
            }
        }
        parts.append(messages[lastUserIndex].text)
        return parts.joined(separator: "\n\n")
    }

    /// Whether Codex's error means it needs signing in.
    public static func isSignedOut(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return lowered.contains("not logged in") || lowered.contains("codex login") || lowered.contains("401")
    }
}

/// Turns Codex's `--json` lines into chat events.
public struct CodexStreamParser {
    public private(set) var threadID: String?
    public private(set) var failure: String?
    public private(set) var sawTurnEnd = false
    private var wroteText = false

    public init() {}

    public mutating func consume(line: String) -> [AgentStreamEvent] {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return [] }

        switch type {
        case "thread.started":
            threadID = object["thread_id"] as? String
            return []
        case "item.started":
            guard let item = object["item"] as? [String: Any],
                  item["type"] as? String == "mcp_tool_call",
                  let tool = item["tool"] as? String else { return [] }
            return [text(AgentToolLine.markdown(tool: tool))]
        case "item.completed":
            guard let item = object["item"] as? [String: Any],
                  item["type"] as? String == "agent_message",
                  let message = item["text"] as? String, !message.isEmpty else { return [] }
            return [text(message)]
        case "turn.completed":
            sawTurnEnd = true
            return []
        case "turn.failed", "error":
            sawTurnEnd = true
            let nested = (object["error"] as? [String: Any])?["message"] as? String
            failure = nested ?? object["message"] as? String ?? "Codex reported an error."
            return []
        default:
            return []
        }
    }

    /// Each reply or tool line is its own paragraph.
    private mutating func text(_ paragraph: String) -> AgentStreamEvent {
        defer { wroteText = true }
        return .textDelta((wroteText ? "\n\n" : "") + paragraph)
    }
}
