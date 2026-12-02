import EngineKit
import Foundation

let encoder = JSONEncoder()
let output = FileHandle.standardOutput

func write(_ value: some Encodable) {
    var data = (try? encoder.encode(value)) ?? Data(#"{"ok":false,"error":"internal"}"#.utf8)
    data.append(0x0A)
    output.write(data)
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
    await AgentTurn.run(request, runTool: { _, _, _ in
        readLine(strippingNewline: true).flatMap { try? JSONDecoder().decode(AgentTurnToolReply.self, from: Data($0.utf8)) }
    }, emit: { write($0) })
    exit(0)
}

var engine = Engine(host: .standardIO)
while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty else { continue }
    write(engine.handle(line: line))
}
