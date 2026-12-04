import Foundation
import Testing
import VideroCore

@Suite("import_media request rules")
struct ImportRequestTests {
    @Test func aPathRequestCarriesNameAndFolder() throws {
        let request = try ImportTools.request(["source": ["path": "/r/a.mp4"], "name": "Intro", "folder": "Renders"])
        guard case .path(let path) = request.source else { Issue.record("expected a path source"); return }
        #expect((path, request.name, request.folderPath) == ("/r/a.mp4", "Intro", "Renders"))
    }

    @Test(arguments: [
        (#"{"source":{"path":"/a","bytes":"AA"}}"#, "exactly one"),
        (#"{"source":{}}"#, "exactly one"),
        (#"{"source":{"bytes":"AA"}}"#, "mimeType is required"),
        (#"{"source":{"path":"/a","codec":"h264"}}"#, "codec"),
        (#"{"path":"/a"}"#, "path"),
    ])
    func malformedRequestsAreRefused(argumentsJSON: String, message: String) throws {
        let args = try #require(JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8)) as? [String: Any])
        #expect { try ImportTools.request(args) } throws: { ($0 as? ToolError)?.message.contains(message) == true }
    }

    @Test func bytesDecodeToTheMimeTypesExtension() throws {
        let decoded = try ImportTools.decodeBytes(base64: Data("png".utf8).base64EncodedString(), mimeType: "IMAGE/PNG")
        #expect(decoded.data == Data("png".utf8) && decoded.fileExtension == "png")
        #expect(throws: ToolError.self) { try ImportTools.decodeBytes(base64: "AAAA", mimeType: "video/x-matroska") }
        #expect(throws: ToolError.self) { try ImportTools.decodeBytes(base64: "", mimeType: "image/png") }
    }

    @Test func unsupportedExtensionsAreRefused() throws {
        #expect(try ImportTools.clipType(ofFile: URL(fileURLWithPath: "/r/a.MOV")) == .video)
        #expect(throws: ToolError.self) { try ImportTools.clipType(ofFile: URL(fileURLWithPath: "/r/a.mkv")) }
    }

    @Test func resolveOrCreateReusesExistingFoldersAndCreatesTheRest() throws {
        let broll = MediaFolder(name: "B-roll")
        var folders = [broll]
        let result = try FolderPaths.resolveOrCreate("b-roll/Sunset/Wide", folders: folders) { name, parent in
            let folder = MediaFolder(name: name, parentFolderId: parent)
            folders.append(folder)
            return folder.id
        }
        #expect(result.created == ["b-roll/Sunset", "b-roll/Sunset/Wide"])
        #expect(FolderPaths.pathString(result.id, folders: folders) == "B-roll/Sunset/Wide")
        #expect(folders.count == 3)
    }
}

@Suite("Mention context")
struct MentionContextTests {
    @Test func anAttachedFileSendsItsTextOnceAndKeepsOnlyItsPathInHistory() throws {
        let file = AgentFileMention(name: "brief.md", path: "/Users/x/brief.md", contents: "Open on the product shot.")
        let mention = AgentMention(displayName: "brief.md", file: file)
        let hint = MentionContext.hint([mention], timeline: nil) { $0.id }
        #expect(hint.contains("Open on the product shot.") && hint.contains("\"kind\":\"file\""))

        let saved = try JSONDecoder().decode(AgentMention.self, from: JSONEncoder().encode(mention))
        #expect(saved.file?.path == "/Users/x/brief.md")
        #expect(saved.file?.contents == nil)
    }

    @Test func aLongFileIsCutShortAndSaysSo() {
        let file = AgentFileMention(name: "log.txt", path: "/l", contents: String(repeating: "a", count: AgentFileMention.maxCharacters + 1))
        #expect(file.contents?.count == AgentFileMention.maxCharacters)
        #expect(file.entry["truncated"] as? Bool == true)
    }

    @Test func aTemplateEntryCarriesItsHTMLPathAndTheRegistryNote() throws {
        let template = AgentMotionTemplateMention(id: "lower-third", name: "Lower Third", htmlPath: "/T/registry/lower-third/index.html")
        let hint = MentionContext.hint(
            entries: [MentionContext.entry(for: template)],
            notes: MentionContext.notes(referencesClips: false, referencesRanges: false, referencesTemplates: true)
        )
        let prefix = "Referenced assets and timeline context in this message: "
        #expect(hint.hasPrefix(prefix))
        let json = try #require(hint.dropFirst(prefix.count).components(separatedBy: "]. ").first).appending("]")
        let entries = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: String]])
        #expect(entries == [[
            "mention": "@lower-third", "kind": "motionTemplate", "templateId": "lower-third",
            "name": "Lower Third", "htmlPath": "/T/registry/lower-third/index.html",
        ]])
        #expect(hint.contains("registry-item.json") && hint.contains("TEMPLATE.md"))
        #expect(!hint.contains("clipId"))
    }

    @Test func onlyMentionsStillInTheTextAreReferenced() {
        #expect(MentionContext.isReferenced("lower-third", in: "Use @lower-third here"))
        #expect(!MentionContext.isReferenced("lower-third", in: "Use lower-third here"))
    }
}
