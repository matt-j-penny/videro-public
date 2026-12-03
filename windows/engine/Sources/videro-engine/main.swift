import EngineKit
import Foundation

/// Free of top-level state, which is main-actor isolated: an API-key turn writes from off the main actor.
@Sendable func write(_ value: some Encodable) {
    var data = (try? JSONEncoder().encode(value)) ?? Data(#"{"ok":false,"error":"internal"}"#.utf8)
    data.append(0x0A)
    FileHandle.standardOutput.write(data)
}

if CommandLine.arguments.dropFirst().first == "chat" {
    guard let line = readLine(strippingNewline: true),
          let request = try? JSONDecoder().decode(ChatTurnRequest.self, from: Data(line.utf8)) else {
        write(ChatTurnEvent.failed(message: "The chat request is malformed.", signedOut: false))
        exit(1)
    }
    ChatTurn.run(request) { write($0) }
    exit(0)
}

if CommandLine.arguments.dropFirst().first == "codex" {
    guard let line = readLine(strippingNewline: true),
          let request = try? JSONDecoder().decode(CodexTurnRequest.self, from: Data(line.utf8)) else {
        write(ChatTurnEvent.failed(message: "The chat request is malformed.", signedOut: false))
        exit(1)
    }
    CodexTurn.run(request) { write($0) }
    exit(0)
}

if CommandLine.arguments.dropFirst().first == "agent" {
    guard let line = readLine(strippingNewline: true),
          let request = try? JSONDecoder().decode(AgentTurnRequest.self, from: Data(line.utf8)) else {
        write(AgentTurnEvent.failed(message: "The chat request is malformed."))
        exit(1)
    }
    // AgentTurn calls these from whatever executor its stream resumed on, so they must not inherit main-actor isolation.
    await AgentTurn.run(request, runTool: { @Sendable _, _, _ in
        readLine(strippingNewline: true).flatMap { try? JSONDecoder().decode(AgentTurnToolReply.self, from: Data($0.utf8)) }
    }, emit: { @Sendable in write($0) })
    exit(0)
}

if CommandLine.arguments.dropFirst().first == "home" {
    write(Home.handle(line: readLine(strippingNewline: true) ?? ""))
    exit(0)
}

if CommandLine.arguments.dropFirst().first == "package" {
    guard let line = readLine(strippingNewline: true),
          let request = try? JSONDecoder().decode(PackageRequest.self, from: Data(line.utf8)) else {
        write(ProjectPackaging.Event.failed("The packaging request is malformed."))
        exit(1)
    }
    ProjectPackaging.run(request) { write($0) }
    exit(0)
}

var engine = Engine(host: .standardIO)
while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty else { continue }
    write(engine.handle(line: line))
}
