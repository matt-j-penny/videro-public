import EngineKit
import Foundation

var engine = Engine()
let encoder = JSONEncoder()
let output = FileHandle.standardOutput

while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty else { continue }
    let response = engine.handle(line: line)
    var data = (try? encoder.encode(response)) ?? Data(#"{"ok":false,"error":"internal"}"#.utf8)
    data.append(0x0A)
    output.write(data)
}
