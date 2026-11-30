import Foundation

/// Runs an agent turn through the user's Claude Code CLI, which edits through Videro's local MCP server.
public enum ClaudeCode {
    public static let mcpServerName = "videro"
    public static let toolPrefix = "mcp__\(mcpServerName)__"
    /// The Claude Code built-in tools a chat uses most: the web, files, and the shell.
    public static let builtInTools = ["WebFetch", "WebSearch", "Read", "Glob", "Grep", "Edit", "Write", "Bash"]

    /// What each `--model` alias pointed at when this was written; replaced by what Claude Code reports once it runs.
    public static let knownModelIDs = ["sonnet": "claude-sonnet-5", "opus": "claude-opus-5-5", "fable": "claude-fable-5-1"]

    /// "claude-opus-5-5" → "Opus 5.5"; a trailing release date is dropped.
    public static func modelName(forID id: String) -> String {
        var parts = id.split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().filter { $0.count <= 2 && Int($0) != nil }
        let name = family.prefix(1).uppercased() + family.dropFirst()
        return version.isEmpty ? name : "\(name) \(version.joined(separator: "."))"
    }

    public static func arguments(system: String, modelAlias: String, effort: String?, resumeID: String?, mcpURL: String) -> [String] {
        let mcpConfig: [String: Any] = ["mcpServers": [mcpServerName: ["type": "http", "url": mcpURL]]]
        var arguments = [
            "--print",
            "--output-format", "stream-json",
            "--input-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--tools", "default",
            "--mcp-config", agentJSONString(mcpConfig) ?? "{}",
            // The user's own tool servers and plugins load, but not their hooks or CLAUDE.md instructions.
            "--setting-sources", "user",
            "--settings", #"{"disableAllHooks":true,"claudeMdExcludes":["**/CLAUDE.md"]}"#,
            // Nothing can answer a permission prompt here; the user asked for this work by chatting.
            "--permission-mode", "bypassPermissions",
            "--system-prompt", system + "\n\nVidero's tools are available to you with the prefix \(toolPrefix), for example \(toolPrefix)get_timeline." + externalServicesRule,
            "--model", modelAlias,
        ]
        if let effort { arguments += ["--effort", effort] }
        if let resumeID { arguments += ["--resume", resumeID] }
        return arguments
    }

    static let externalServicesRule = """


        The user's own Claude Code tool servers are loaded next to Videro's, and many of their tools are deferred. \
        Before telling the user you can't use an outside service (ElevenLabs, an AI image or video generator, a \
        stock library, any API), search your tools for it with ToolSearch. If none match, check with Bash for its \
        API key in the environment, ~/.claude/settings.json and the user's shell profile, and for an installed \
        CLI. Say you can't only after both checks find nothing, and say what you checked.
        """

    /// The process environment for a turn, from the app's own.
    public static func environment(_ base: [String: String]) -> [String: String] {
        var environment = base
        // Timeline reads can be long; let them through instead of being saved to a file Claude Code can't open here.
        environment["MAX_MCP_OUTPUT_TOKENS"] = "150000"
        environment["CLAUDECODE"] = nil
        environment["CLAUDE_CODE_ENTRYPOINT"] = nil
        return environment
    }

    /// Earlier messages as one text block, for a chat Claude Code has no session for yet.
    public static func historyBlock(_ history: [(isUser: Bool, text: String)]) -> [String: Any]? {
        let lines = history.filter { !$0.text.isEmpty }.map { "\($0.isUser ? "User" : "Assistant"): \($0.text)" }
        guard !lines.isEmpty else { return nil }
        return ["type": "text", "text": "Earlier in this conversation:\n\n" + lines.joined(separator: "\n\n")]
    }

    /// One user message as a stream-json input line.
    public static func userLine(content: [[String: Any]]) throws -> Data {
        let line: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        return try JSONSerialization.data(withJSONObject: line) + Data("\n".utf8)
    }

    /// Whether Claude Code's error means it needs signing in.
    public static func isSignedOut(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return lowered.contains("/login") || lowered.contains("not logged in") || lowered.contains("invalid api key")
    }
}

/// The dimmed line a chat shows for a tool call, e.g. "_Using get_timeline…_".
public enum AgentToolLine {
    private static let prefix = "_Using ", suffix = "…_"

    public static func markdown(tool: String) -> String { prefix + tool + suffix }

    public static func tool(in line: String) -> String? {
        guard line.hasPrefix(prefix), line.hasSuffix(suffix), line.count > prefix.count + suffix.count else { return nil }
        return String(line.dropFirst(prefix.count).dropLast(suffix.count))
    }

    /// One line for a run of calls, in first-use order: "_Using Bash ×3, Read…_".
    public static func markdown(tools: [String]) -> String {
        var order: [String] = []
        var counts: [String: Int] = [:]
        for tool in tools {
            if counts[tool] == nil { order.append(tool) }
            counts[tool, default: 0] += 1
        }
        let names = order.map { counts[$0] == 1 ? $0 : "\($0) ×\(counts[$0]!)" }
        return markdown(tool: names.joined(separator: ", "))
    }
}

/// Turns Claude Code's stream-json lines into the chat text they add.
public struct ClaudeCodeStreamParser {
    public private(set) var sessionID: String?
    /// The exact model Claude Code says it is running.
    public private(set) var modelID: String?
    public private(set) var failure: String?
    public private(set) var sawResult = false
    private var wroteText = false
    /// A tool line is its own paragraph; the break after it is owed by whatever comes next.
    private var owesBreakAfterToolLine = false

    public init() {}

    public mutating func consume(line: String) -> [String] {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return [] }
        if let id = object["session_id"] as? String { sessionID = id }

        switch type {
        case "system":
            if object["subtype"] as? String == "init", let model = object["model"] as? String { modelID = model }
            return []
        case "stream_event":
            guard let event = object["event"] as? [String: Any], let kind = event["type"] as? String else { return [] }
            if kind == "content_block_delta",
               let delta = event["delta"] as? [String: Any],
               delta["type"] as? String == "text_delta",
               var text = delta["text"] as? String, !text.isEmpty {
                if owesBreakAfterToolLine {
                    text = String(text.drop(while: \.isNewline))
                    guard !text.isEmpty else { return [] }
                    text = "\n\n" + text
                    owesBreakAfterToolLine = false
                }
                wroteText = true
                return [text]
            }
            if kind == "content_block_start",
               let block = event["content_block"] as? [String: Any],
               block["type"] as? String == "tool_use",
               let name = block["name"] as? String {
                let tool = name.hasPrefix(ClaudeCode.toolPrefix)
                    ? String(name.dropFirst(ClaudeCode.toolPrefix.count))
                    : name
                let lead = wroteText ? "\n\n" : ""
                wroteText = true
                owesBreakAfterToolLine = true
                return [lead + AgentToolLine.markdown(tool: tool)]
            }
            return []
        case "result":
            sawResult = true
            if object["is_error"] as? Bool == true {
                failure = (object["result"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? "Claude Code reported an error (\(object["subtype"] as? String ?? "unknown"))."
            }
            return []
        default:
            return []
        }
    }
}
