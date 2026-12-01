import Foundation

extension ToolExecutor {
    /// Lists the user's editing profiles, or returns one in full. Needs no open project.
    /// `templates` resolves the profile's template links; nil when the library could not be loaded.
    func editingProfiles(
        _ args: [String: Any], store: EditingProfileStore = .shared, templates: MotionTemplateLibrary? = nil
    ) -> ToolResult {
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
                ["id": profile.id, "name": profile.name, "active": profile.id == store.activeProfileID]
            }
            var payload: [String: Any] = ["profiles": rows]
            if rows.isEmpty {
                payload["note"] = "No editing profiles yet. The user can create one in Settings, Profiles."
            }
            return .ok(agentJSONString(payload) ?? "{}")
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
                return .error("There is no active editing profile. The user can create one in Settings, Profiles.")
            }
            var payload: [String: Any] = [
                "id": profile.id,
                "name": profile.name,
                "active": profile.id == store.activeProfileID,
                "rules": profile.rules,
                "brand": profile.brand.agentObject,
                "cutting": [
                    "handleBeforeFrames": profile.cutting.handles.before,
                    "handleAfterFrames": profile.cutting.handles.after,
                    "minimumPauseSeconds": profile.cutting.minimumPauseSeconds,
                    "fillerWords": profile.cutting.fillerWords,
                ] as [String: Any],
                "templates": profile.templates.map { note -> [String: Any] in
                    var entry: [String: Any] = ["templateId": note.templateID, "name": note.name, "whenToUse": note.whenToUse]
                    if let templates {
                        if let template = templates.template(id: note.templateID) {
                            entry["name"] = template.name
                            entry["htmlPath"] = templates.pageURL(for: template).path
                        } else {
                            entry["missing"] = true
                        }
                    }
                    return entry
                },
            ]
            if templates == nil, !profile.templates.isEmpty {
                payload["templatesNote"] = "The template library could not be loaded, so templates have no htmlPath."
            }
            return .ok(agentJSONString(payload) ?? "{}")
        default:
            return .error("editing_profiles.action must be 'list' or 'get'.")
        }
    }
}
