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

var engine = Engine(host: .standardIO)
while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty else { continue }
    write(engine.handle(line: line))
}
