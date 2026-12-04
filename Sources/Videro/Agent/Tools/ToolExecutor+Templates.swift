import Foundation

// manage_templates, add_template and edit_template: the motion template library and templates on the timeline.
extension ToolExecutor {
    func manageTemplates(_ args: [String: Any]) async throws -> ToolResult {
        let catalog = MotionTemplateCatalog.shared
        switch args.string("action") ?? "list" {
        case "list":
            try validateUnknownKeys(args, allowed: ["action", "query", "mine"], path: "manage_templates")
            let library = try await catalog.load()
            let query = args.string("query") ?? ""
            let mineOnly = args.bool("mine") ?? false
            let entries = library.templates
                .filter { $0.matches(query) && (!mineOnly || library.isUserTemplate($0)) }
                .map { Self.templateEntry($0, library) }
            return .ok(agentJSONString(["count": entries.count, "templates": entries]) ?? "{}")
        case "save":
            try validateUnknownKeys(args, allowed: ["action", "path", "html", "name", "description"], path: "manage_templates")
            let name = try Self.templateName(args)
            let description = args.string("description")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let template: MotionTemplate
            switch (args.string("path"), args.string("html")) {
            case (let path?, nil):
                guard path.hasPrefix("/") else { throw ToolError("manage_templates.path must be an absolute path.") }
                template = try await catalog.importTemplate(from: URL(fileURLWithPath: path), name: name, description: description)
            case (nil, let html?):
                let folder = try await Self.stagePage(html)
                do {
                    template = try await catalog.importTemplate(from: folder, name: name, description: description)
                } catch {
                    await Self.removeStaged(folder)
                    throw error
                }
                await Self.removeStaged(folder)
            default:
                throw ToolError("manage_templates save needs exactly one of path or html.")
            }
            return .ok(agentJSONString(["status": "saved", "template": Self.templateEntry(template, try await catalog.load())]) ?? "{}")
        case "update":
            try validateUnknownKeys(args, allowed: ["action", "id", "name", "description"], path: "manage_templates")
            let id = try args.requireString("id")
            let library = try await catalog.load()
            guard let current = library.template(id: id) else { throw ToolError("No template with id \(id). Call manage_templates list.") }
            guard library.isUserTemplate(current) else { throw ToolError("\(current.name) comes with Videro and can't be changed. Save a copy with manage_templates save.") }
            let name = args["name"] == nil ? current.name : try Self.templateName(args)
            let description = args.string("description")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? current.description
            guard name != current.name || description != current.description else {
                return .ok(agentJSONString(["status": "unchanged", "template": Self.templateEntry(current, library)]) ?? "{}")
            }
            let updated = try await catalog.updateUserTemplate(id: id, name: name, description: description)
            return .ok(agentJSONString(["status": "updated", "template": Self.templateEntry(updated, try await catalog.load())]) ?? "{}")
        case "remove":
            try validateUnknownKeys(args, allowed: ["action", "id"], path: "manage_templates")
            let id = try args.requireString("id")
            let library = try await catalog.load()
            guard let current = library.template(id: id) else { throw ToolError("No template with id \(id). Call manage_templates list.") }
            guard library.isUserTemplate(current) else { throw ToolError("\(current.name) comes with Videro and can't be removed.") }
            try await catalog.removeUserTemplate(id: id)
            return .ok(agentJSONString(["status": "removed", "id": id, "name": current.name]) ?? "{}")
        case let action:
            throw ToolError("manage_templates.action must be list, save, update or remove, not \(action).")
        }
    }

    func addTemplate(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        try validateUnknownKeys(args, allowed: ["templateId", "html", "startFrame"], path: "add_template")
        let id = try args.requireString("templateId")
        let startFrame = args.int("startFrame")
        if let startFrame, startFrame < 0 { throw ToolError("add_template.startFrame must be 0 or later.") }
        let library = try await MotionTemplateCatalog.shared.load()
        guard let template = library.template(id: id) else { throw ToolError("No template with id \(id). Call manage_templates list.") }
        let before = timelineSnapshot(editor)
        let placed = try await editor.addTemplate(template, page: args.string("html"), at: startFrame)
        return mutationResult(
            editor, since: before, touched: [placed.clipId] + placed.soundClipIds,
            extra: ["clipId": placed.clipId, "soundClipIds": placed.soundClipIds]
        )
    }

    func editTemplate(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        try validateUnknownKeys(args, allowed: ["clipId", "html"], path: "edit_template")
        let clipId = try args.requireString("clipId")
        guard let html = args.string("html") else {
            let page = try await editor.templatePage(ofClip: clipId)
            return .ok(agentJSONString(["clipId": clipId, "html": page]) ?? "{}")
        }
        let before = timelineSnapshot(editor)
        guard let soundIds = try await editor.setTemplatePage(clipId: clipId, page: html) else {
            return .ok(agentJSONString(["status": "unchanged", "clipId": clipId]) ?? "{}")
        }
        return mutationResult(
            editor, since: before, touched: [clipId] + soundIds,
            extra: ["status": "updated", "clipId": clipId, "soundClipIds": soundIds]
        )
    }

    private static func templateName(_ args: [String: Any]) throws -> String {
        let name = try args.requireString("name").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ToolError("manage_templates.name can't be empty.") }
        return name
    }

    private static func templateEntry(_ template: MotionTemplate, _ library: MotionTemplateLibrary) -> [String: Any] {
        [
            "id": template.id,
            "name": template.name,
            "description": template.description,
            "width": template.technical.width,
            "height": template.technical.height,
            "htmlPath": library.pageURL(for: template).path,
            "mine": library.isUserTemplate(template),
        ]
    }

    @concurrent
    private static func stagePage(_ html: String) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "videro-template-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(html.utf8).write(to: folder.appending(path: "index.html"))
        return folder
    }

    @concurrent
    private static func removeStaged(_ folder: URL) async {
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            Log.agent.warning("staged template not removed: \(Log.detail(error))")
        }
    }
}
