import Foundation

/// A skill is a folder under `~/.videro/skills/<id>/` with a `SKILL.md` file
public struct Skill: Identifiable, Sendable {
    public enum Limits {
        public static let maximumNameLength = 120
        public static let maximumDescriptionLength = 500
        public static let maximumInstructionsLength = 50_000
    }

    public let id: String  // folder name
    public let name: String
    public let description: String
    public let path: URL  // the SKILL.md file
    /// The `community` frontmatter field, naming who publishes the skill.
    public var community: String? = nil

    public init(id: String, name: String, description: String, path: URL, community: String? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.path = path
        self.community = community
    }
}

extension Skill {
    /// A skill from its SKILL.md text, with its instructions; nil without a name and description.
    public static func parse(id: String, path: URL, text: String) -> (skill: Skill, body: String)? {
        guard let parsed = SkillFrontmatter.requiredFields(text) else { return nil }
        let skill = Skill(id: id, name: parsed.name, description: parsed.description, path: path,
                          community: SkillFrontmatter.parse(text).fields["community"])
        return (skill, parsed.body)
    }

    /// A folder name for a new skill called `name`: lowercase words joined by hyphens.
    public static func suggestedID(for name: String) -> String {
        let words = name.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let candidate = String(words.joined(separator: "-").prefix(64))
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return candidate.isEmpty ? "new-skill" : candidate
    }

    /// Whether `id` is a single safe folder name under the skills folder.
    public static func isValidID(_ id: String) -> Bool {
        guard !id.isEmpty, id != ".", id != ".." else { return false }
        return !id.contains("/") && !id.contains("\\") && !id.contains(":")
    }
}

/// read_skill: lists skills, or returns one skill's instructions.
public enum SkillTools {
    /// Skills in `<directory>/<id>/SKILL.md` folders, sorted by id; an earlier directory wins on the same id.
    public static func scan(_ directories: [URL]) -> [(skill: Skill, body: String, text: String)] {
        var found: [String: (skill: Skill, body: String, text: String)] = [:]
        for directory in directories.reversed() {
            let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            for dir in entries {
                let md = dir.appendingPathComponent("SKILL.md")
                guard let text = try? String(contentsOf: md, encoding: .utf8),
                      let parsed = Skill.parse(id: dir.lastPathComponent, path: md, text: text) else { continue }
                found[dir.lastPathComponent] = (parsed.skill, parsed.body, text)
            }
        }
        return found.values.sorted { $0.skill.id < $1.skill.id }
    }

    public static func readSkill(_ args: [String: Any], skills: [Skill], body: (String) -> String?) throws -> String {
        try validateUnknownKeys(args, allowed: ["id"], path: "read_skill")
        guard let rawID = args["id"] else {
            let list = skills.map { ["id": $0.id, "name": $0.name, "description": $0.description] }
            return agentJSONString(["skills": list]) ?? "{}"
        }
        guard let id = rawID as? String, !id.isEmpty else {
            throw ToolError("read_skill.id: expected a non-empty skill id. Omit id to list skills.")
        }
        guard let text = body(id) else {
            throw ToolError("Unknown skill: \(id). Call read_skill with no id to list skills.")
        }
        return text
    }

    /// One-line list of skills for the system prompt; full instructions load through read_skill.
    public static func index(_ skills: [Skill]) -> String {
        skills.map { "- \($0.id): \($0.description)" }.joined(separator: "\n")
    }
}

public enum SkillFrontmatter {
    public static func contents(name: String, description: String, instructions: String) -> String {
        """
        ---
        name: \(name)
        description: \(description)
        ---

        \(instructions)
        """
    }

    /// Splits a SKILL.md into its frontmatter fields and body
    public static func parse(_ text: String) -> (fields: [String: String], body: String) {
        var fields: [String: String] = [:]
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else {
            return (fields, text)
        }
        var i = 1
        while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces) != "---" {
            let line = lines[i]
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                    value = String(value.dropFirst().dropLast())
                }
                if !key.isEmpty { fields[key] = value }
            }
            i += 1
        }
        let body = i + 1 < lines.count
            ? lines[(i + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        return (fields, body)
    }

    public static func requiredFields(_ text: String) -> (name: String, description: String, body: String)? {
        let parsed = parse(text)
        guard let name = parsed.fields["name"], !name.trimmingCharacters(in: .whitespaces).isEmpty,
              let description = parsed.fields["description"],
              !description.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return (name, description, parsed.body)
    }

    public static func replacingFields(
        _ text: String,
        name: String? = nil,
        description: String? = nil,
        instructions: String? = nil
    ) -> String {
        var lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              var closingIndex = lines.indices.dropFirst().first(where: {
                  lines[$0].trimmingCharacters(in: .whitespaces) == "---"
              }) else {
            let parsed = parse(text)
            return contents(
                name: name ?? parsed.fields["name"] ?? "New skill",
                description: description ?? parsed.fields["description"] ?? "Describe when to use this skill.",
                instructions: instructions ?? parsed.body
            )
        }

        func replace(_ key: String, with value: String) {
            if let index = (1..<closingIndex).first(where: { index in
                guard let colon = lines[index].firstIndex(of: ":") else { return false }
                return lines[index][..<colon].trimmingCharacters(in: .whitespaces) == key
            }) {
                lines[index] = "\(key): \(value)"
            } else {
                lines.insert("\(key): \(value)", at: closingIndex)
                closingIndex += 1
            }
        }

        if let name { replace("name", with: name) }
        if let description { replace("description", with: description) }
        guard let instructions else { return lines.joined(separator: "\n") }
        return lines[...closingIndex].joined(separator: "\n") + "\n\n" + instructions
    }
}
