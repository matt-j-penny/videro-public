import Foundation

extension ToolExecutor {
    /// Lists the user's editing profiles, or returns one in full. Needs no open project.
    func editingProfiles(_ args: [String: Any], store: EditingProfileStore = .shared) -> ToolResult {
        do {
            try validateUnknownKeys(args, allowed: ["action", "profile"], path: "editing_profiles")
        } catch let error as ToolError {
            return .error(error.message)
        } catch {
            return .error(error.localizedDescription)
        }
        store.reload()
        let action = args.string("action") ?? (args["profile"] == nil ? "list" : "get")

        switch action {
        case "list":
            let rows: [[String: Any]] = store.profiles.map { profile in
                var row: [String: Any] = [
                    "id": profile.id,
                    "name": profile.name,
                    "active": profile.id == store.activeProfileID,
                    "sections": profile.orderedSectionKeys,
                ]
                if !profile.variants.isEmpty { row["variants"] = profile.variants.keys.sorted() }
                if case .object(let identity)? = profile.sections["identity"],
                   case .string(let summary)? = identity["summary"] {
                    row["summary"] = summary
                }
                return row
            }
            var payload: [String: Any] = ["profiles": rows]
            if rows.isEmpty {
                payload["note"] = "No editing profiles yet. The user can create or import one in Settings, Profiles."
            }
            return .ok(Self.jsonString(payload) ?? "{}")
        case "get":
            let profile: EditingProfile?
            if let reference = args.string("profile"), !reference.isEmpty {
                profile = store.profile(matching: reference)
                guard profile != nil else {
                    let names = store.profiles.map(\.name).joined(separator: ", ")
                    return .error("No editing profile named '\(reference)'. Available: \(names.isEmpty ? "none" : names).")
                }
            } else {
                profile = store.activeProfile
            }
            guard let profile else {
                return .error("There is no active editing profile. The user can create or import one in Settings, Profiles.")
            }
            var payload: [String: Any] = [
                "id": profile.id,
                "name": profile.name,
                "active": profile.id == store.activeProfileID,
                "sections": profile.sections.mapValues(\.foundationObject),
            ]
            if !profile.variants.isEmpty {
                payload["variants"] = profile.variants.mapValues(\.foundationObject)
                payload["note"] = "Each variant overrides the matching section values for that platform or format; everything it doesn't mention comes from sections."
            }
            return .ok(Self.jsonString(payload) ?? "{}")
        default:
            return .error("editing_profiles.action must be 'list' or 'get'.")
        }
    }
}
