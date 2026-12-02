import Foundation
import Testing
@testable import VideroCore

@Suite("Project registry")
struct ProjectRegistryEntriesTests {
    private let project = URL(fileURLWithPath: "/tmp/Example Project.videro")

    @Test func registeringTwiceKeepsOneEntryAndMarksItOpened() {
        var entries: [ProjectEntry] = []
        entries.register(project, now: Date(timeIntervalSince1970: 1))
        entries.register(URL(string: "file:///tmp//Example%20Project.videro")!, now: Date(timeIntervalSince1970: 5))
        #expect(entries.count == 1)
        #expect(entries[0].createdDate == Date(timeIntervalSince1970: 1))
        #expect(entries[0].lastOpenedDate == Date(timeIntervalSince1970: 5))
        #expect(entries[0].name == "Example Project")
    }

    @Test func listsNewestOpenedFirstAndSearchesNamesIgnoringCaseAndAccents() {
        var entries: [ProjectEntry] = []
        entries.register(URL(fileURLWithPath: "/tmp/Café Vlog.videro"), now: Date(timeIntervalSince1970: 1))
        entries.register(URL(fileURLWithPath: "/tmp/Podcast.videro"), now: Date(timeIntervalSince1970: 2))
        #expect(entries.sortedByLastOpened.map(\.name) == ["Podcast", "Café Vlog"])
        #expect(entries.matching("  cafe ").map(\.name) == ["Café Vlog"])
        #expect(entries.matching("").count == 2)
    }

    @Test func removingAndMovingFollowTheStandardizedPath() {
        var entries: [ProjectEntry] = []
        entries.register(project)
        let moved = URL(fileURLWithPath: "/tmp/Renamed.videro")
        entries.updateURL(from: project, to: moved)
        #expect(entries.id(for: moved) != nil && entries.id(for: project) == nil)
        entries.remove(URL(fileURLWithPath: "/tmp/./Renamed.videro"))
        #expect(entries.isEmpty)
    }

    @Test func registryFilesRoundTripAndUnreadableOnesReadAsEmpty() throws {
        var entries: [ProjectEntry] = []
        entries.register(project, now: Date(timeIntervalSince1970: 10))
        #expect([ProjectEntry].decodeRegistry(try entries.encodedRegistry()) == entries)
        #expect([ProjectEntry].decodeRegistry(Data("not json".utf8)).isEmpty)
    }
}

@Suite("Sample projects")
struct SampleProjectTests {
    @Test func resolvesTheProjectManifestAndEveryDownloadIncludingChats() throws {
        let json = #"""
        {"title":"Cooking: Pasta","posterUrl":"https://example.com/p.jpg","project":{"timelines":[]},"manifest":{"entries":[]},
         "downloads":[{"id":"m1","relativePath":"media/a.mp4","url":"https://example.com/a.mp4"}],
         "chat":[{"name":"c1.json","url":"https://example.com/c1.json"}]}
        """#
        let package = try SampleProjectPackage.parse(Data(json.utf8))
        #expect(package.packageName == "Cooking  Pasta.videro")
        #expect(package.downloads.map(\.relativePath) == ["media/a.mp4", "chat/c1.json"])
        #expect(package.posterURL?.absoluteString == "https://example.com/p.jpg")
    }

    @Test(arguments: ["../escape.mp4", "/abs.mp4", "media/../../x", "C:\\x.mp4", ""])
    func refusesDownloadsThatLeaveThePackage(_ path: String) {
        let json = #"{"title":"T","project":{},"manifest":{},"downloads":[{"id":"m","relativePath":"\#(path.replacingOccurrences(of: "\\", with: "\\\\"))","url":"https://example.com/a"}]}"#
        #expect(throws: SampleProjectError.malformed) { try SampleProjectPackage.parse(Data(json.utf8)) }
    }

    @Test func resolveAsksForTheSlug() throws {
        let url = try SampleProjectPackage.resolveURL(base: URL(string: "https://example.com")!, slug: "a b")
        #expect(url.absoluteString == "https://example.com/v1/samples/resolve?slug=a%20b")
    }
}

@Suite("Deepgram")
struct DeepgramTests {
    private static let response = Data(#"""
    {"results":{"channels":[{"detected_language":"en","alternatives":[{"transcript":"This this one, uh, workflow.","words":[
      {"word":"this","punctuated_word":"This","start":17.62,"end":17.9},
      {"word":"this","punctuated_word":"this","start":18.5,"end":18.7},
      {"word":"one","start":18.7,"end":18.9},
      {"word":"uh","punctuated_word":"uh,","start":19.3,"end":19.5},
      {"word":"workflow","punctuated_word":"workflow.","start":19.6,"end":20.1}]}]}],
     "utterances":[{"transcript":"This this one, uh, workflow.","start":17.62,"end":20.1}]}}
    """#.utf8)

    @Test func keepsRepeatsFillersAndTheGapsBetweenWords() throws {
        let result = try Deepgram.decode(Self.response, requestedLanguage: nil)
        #expect(result.words.map(\.text) == ["This", "this", "one", "uh,", "workflow."])
        #expect(result.words[1].start == 18.5 && result.words[0].end == 17.9)
        #expect(result.segments.count == 1 && result.segments[0].end == 20.1)
        #expect(result.language == "en")
    }

    @Test func rejectsAResponseWithoutAChannel() {
        #expect(throws: DeepgramError.self) {
            try Deepgram.decode(Data(#"{"results":{"channels":[]}}"#.utf8), requestedLanguage: nil)
        }
    }

    @Test func mapsStatusesToErrors() {
        #expect(Deepgram.error(status: 200, body: Data(), statusText: "OK") == nil)
        #expect(Deepgram.error(status: 401, body: Data(), statusText: "Unauthorized") == .rejectedKey)
        #expect(Deepgram.error(status: 400, body: Data(#"{"err_msg":"Bad audio"}"#.utf8), statusText: "Bad Request")
            == .requestFailed(status: 400, message: "Bad audio"))
    }
}

@Suite("Editing profiles")
struct EditingProfileListTests {
    @Test func namesStayUniqueAndUpdatesKeepAName() {
        var first = EditingProfile(name: "Vlog")
        first.id = "a"
        let profiles = [first]
        #expect(profiles.uniqueName("vlog", excluding: "b") == "vlog 2")
        #expect(profiles.duplicate("a")?.name == "Vlog Copy")
        var renamed = first
        renamed.name = "   "
        #expect(profiles.normalizedUpdate(renamed) == nil)
        renamed.name = " Shorts "
        #expect(profiles.normalizedUpdate(renamed)?.name == "Shorts")
    }

    @Test func unreadableProfileFilesAreSkipped() throws {
        let profile = EditingProfile(name: "B")
        let decoded = [EditingProfile].decodeProfiles([Data("{}".utf8), try profile.encodedFile()])
        #expect(decoded == [profile])
    }

    @Test func soundEffectCopiesKeepTheSourceExtension() {
        let effect = EditingProfile.SoundEffect.copy(of: "Whoosh.WAV")
        #expect(effect.name == "Whoosh" && effect.fileName == "\(effect.id).wav")
    }
}

@Suite("Skill ids")
struct SkillIDTests {
    @Test func suggestsHyphenatedIDsAndRefusesPathEscapes() {
        #expect(Skill.suggestedID(for: "  Interview Cleanup & Pacing  ") == "interview-cleanup-pacing")
        #expect(Skill.suggestedID(for: "///") == "new-skill")
        #expect(!Skill.isValidID("..") && !Skill.isValidID("a/b") && Skill.isValidID("rough-cut"))
    }
}
