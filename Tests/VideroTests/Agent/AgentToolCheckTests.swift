import Foundation
import Testing
@testable import Videro

@Suite("Agent tool check")
struct AgentToolCheckTests {
    @Test func readsClaudeCodeServersAndToolsFromTheStatusResponse() throws {
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"mcp_status","response":{"mcpServers":[{"name":"videro","status":"connected","serverInfo":{"name":"videro","version":"1"},"scope":"dynamic","tools":[{"name":"get_timeline","annotations":{}},{"name":"split_clip","annotations":{}}]}]}}}"#
        let servers = try #require(AgentToolCheck.claudeCodeServers(fromStatusLine: line))
        #expect(servers == [AgentToolServer(name: "videro", status: .connected, tools: ["get_timeline", "split_clip"])])
        #expect(servers[0].isVidero)
    }

    @Test(arguments: [
        (#"{"name":"a","status":"failed","error":"ECONNREFUSED"}"#, AgentToolServer.Status.notConnected(detail: "ECONNREFUSED")),
        (#"{"name":"a","status":"pending"}"#, .connecting),
        (#"{"name":"a","status":"needs-auth"}"#, .needsSignIn),
        (#"{"name":"a","status":"disabled"}"#, .disabled),
    ])
    func mapsClaudeCodeServerStatuses(server: String, expected: AgentToolServer.Status) throws {
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"mcp_status","response":{"mcpServers":["# + server + "]}}}"
        let servers = try #require(AgentToolCheck.claudeCodeServers(fromStatusLine: line))
        #expect(servers.map(\.status) == [expected])
    }

    @Test(arguments: [
        #"{"type":"control_response","response":{"subtype":"success","request_id":"initialize","response":{"commands":[]}}}"#,
        #"{"type":"system","subtype":"init"}"#,
        "not json",
    ])
    func ignoresLinesThatAreNotTheStatusResponse(line: String) {
        #expect(AgentToolCheck.claudeCodeServers(fromStatusLine: line) == nil)
    }

    @Test func mapsCodexServersAndLeavesOutVideros() throws {
        let list = Data(#"""
        [
          {"name":"videro","enabled":true,"auth_status":"unsupported"},
          {"name":"node_repl","enabled":true,"disabled_reason":null,"auth_status":"unsupported"},
          {"name":"codex_app","enabled":false,"auth_status":"unsupported"},
          {"name":"linear","enabled":true,"auth_status":"not_logged_in"}
        ]
        """#.utf8)
        #expect(try AgentToolCheck.codexServers(fromList: list) == [
            AgentToolServer(name: "node_repl", status: .configured, tools: []),
            AgentToolServer(name: "codex_app", status: .disabled, tools: []),
            AgentToolServer(name: "linear", status: .needsSignIn, tools: []),
        ])
    }

    @Test func rejectsMalformedCodexOutput() {
        #expect(throws: DecodingError.self) { try AgentToolCheck.codexServers(fromList: Data("Error: no config".utf8)) }
    }

    @Test func reportsVideroOnlyWhileItsServerRuns() {
        #expect(AgentToolCheck.viderosServer(isRunning: true, tools: ["get_timeline"])
            == AgentToolServer(name: "videro", status: .connected, tools: ["get_timeline"]))
        #expect(AgentToolCheck.viderosServer(isRunning: false, tools: ["get_timeline"])
            == AgentToolServer(name: "videro", status: .notConnected(detail: nil), tools: []))
    }

    @Test func controlRequestIsOneJSONLine() throws {
        let data = AgentToolCheck.controlRequest("mcp_status")
        #expect(data.last == UInt8(ascii: "\n"))
        let object = try #require(try JSONSerialization.jsonObject(with: data.dropLast()) as? [String: Any])
        #expect(object["type"] as? String == "control_request")
        #expect(object["request_id"] as? String == "mcp_status")
        #expect((object["request"] as? [String: Any])?["subtype"] as? String == "mcp_status")
    }
}
