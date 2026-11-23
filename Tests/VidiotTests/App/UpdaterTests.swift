import Foundation
import Testing
@testable import Vidiot

@Suite("Update check")
struct UpdaterTests {
    @Test(arguments: [
        ("0.2.0", "0.10.0"), ("0.9.9", "1.0.0"), ("1.2", "1.2.1"), ("v0.1.0", "v0.2.0"),
    ])
    func ordersVersionsByNumberNotText(older: String, newer: String) throws {
        #expect(try #require(AppVersion(older)) < #require(AppVersion(newer)))
    }

    @Test func treatsMissingPartsAsZero() throws {
        #expect(try #require(AppVersion("1.2")) == #require(AppVersion("v1.2.0")))
    }

    @Test(arguments: ["", "latest", "v1.x", "1..2", "-1.0", "1.0-beta"])
    func rejectsTextThatIsNotAVersion(text: String) {
        #expect(AppVersion(text) == nil)
    }

    @Test func picksTheHighestPublishedRelease() throws {
        let json = #"""
        [
          {"tag_name": "v0.2.0", "draft": false, "prerelease": true, "html_url": "https://example.com/v0.2.0"},
          {"tag_name": "v0.10.0", "draft": false, "prerelease": true, "html_url": "https://example.com/v0.10.0"},
          {"tag_name": "v9.0.0", "draft": true, "prerelease": false, "html_url": "https://example.com/v9.0.0"},
          {"tag_name": "nightly", "draft": false, "prerelease": true, "html_url": "https://example.com/nightly"}
        ]
        """#
        let newest = try #require(AppRelease.newest(inGitHubReleases: Data(json.utf8)))
        #expect(newest.version.description == "0.10.0")
        #expect(newest.pageURL.absoluteString == "https://example.com/v0.10.0")
    }

    @Test func findsNothingInAnEmptyOrBrokenList() {
        #expect(AppRelease.newest(inGitHubReleases: Data("[]".utf8)) == nil)
        #expect(AppRelease.newest(inGitHubReleases: Data("{\"message\":\"rate limited\"}".utf8)) == nil)
        #expect(AppRelease.newest(inGitHubReleases: Data("not json".utf8)) == nil)
    }
}
