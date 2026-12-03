import Foundation
import VideroCore

/// Callbacks the engine makes to its host while handling a request: it writes one callback line,
/// then blocks reading the host's one-line answer before it continues. The final response follows later.
public struct HostLink {
    let send: (Data) -> Void
    let receive: () -> String?

    public init(send: @escaping (Data) -> Void, receive: @escaping () -> String?) {
        self.send = send
        self.receive = receive
    }

    /// Callbacks over the engine's stdout and stdin, interleaved with responses.
    public static var standardIO: HostLink {
        HostLink(send: { FileHandle.standardOutput.write($0) }, receive: { readLine(strippingNewline: true) })
    }

    /// No host: every callback fails.
    public static var unavailable: HostLink { HostLink(send: { _ in }, receive: { nil }) }

    /// The host's raw text measurement for the agent tools.
    func measureText(_ measurement: TextMeasurement, requestId: Int) throws -> TextSize {
        let reply: MeasureTextReply = try call(MeasureTextCallback(measurement, requestId: requestId))
        if let error = reply.error { throw ToolError("Videro couldn't measure text: \(error)") }
        guard let width = reply.width, let height = reply.height, width.isFinite, height.isFinite, width >= 0, height >= 0 else {
            throw ToolError("Videro couldn't measure text: the app returned no size.")
        }
        return TextSize(width: width, height: height)
    }

    /// What the host's media probe reads from each file, in order; unreadable files come back with no duration.
    func probeMedia(_ paths: [String], requestId: Int) throws -> [ImportItem] {
        let reply: ProbeMediaReply = try call(ProbeMediaCallback(id: requestId, paths: paths))
        guard reply.probes.map(\.path) == paths else {
            throw ToolError("Videro couldn't read the media: the app answered for different files.")
        }
        return reply.probes
    }

    /// Has the host write a solid-colour PNG, replacing nothing until it is complete.
    func writeMatte(_ callback: WriteMatteCallback) throws {
        let reply: HostErrorReply = try call(callback)
        if let error = reply.error { throw EngineError(code: "matte_failed", message: "Videro couldn't write the matte: \(error)") }
    }

    func call<Reply: Decodable>(_ callback: some Encodable) throws -> Reply {
        guard var line = try? JSONEncoder().encode(callback) else {
            throw ToolError("Videro couldn't encode a request to the app.")
        }
        line.append(0x0A)
        send(line)
        guard let answer = receive() else {
            throw ToolError("The Videro app stopped answering the engine.")
        }
        do {
            return try JSONDecoder().decode(Reply.self, from: Data(answer.utf8))
        } catch {
            throw ToolError("The Videro app sent an unreadable answer to the engine.")
        }
    }
}

/// `{"callback":"measureText",…}`: the bounding size of text laid out the way the app's preview draws it.
/// Sizes are render pixels; tracking and lineSpacing are already in pixels; no maxWidth means no wrapping.
struct MeasureTextCallback: Encodable, Equatable {
    var callback = "measureText"
    var id: Int
    var text: String
    var fontName: String
    var bold: Bool
    var italic: Bool
    var widthScale: Double
    var heightScale: Double
    var size: Double
    var tracking: Double
    var lineSpacing: Double
    var maxWidth: Double?

    init(_ measurement: TextMeasurement, requestId: Int) {
        let style = measurement.style
        id = requestId
        text = measurement.text
        fontName = style.fontName
        bold = style.isBold
        italic = style.isItalic
        widthScale = style.widthScale
        heightScale = style.heightScale
        size = measurement.renderSize
        tracking = measurement.trackingPixels
        lineSpacing = measurement.lineSpacingPixels
        maxWidth = measurement.maxWidth
    }
}

struct MeasureTextReply: Decodable {
    var width: Double?
    var height: Double?
    var error: String?
}

/// `{"callback":"probeMedia",…}`: each file's duration, size, frame rate and sound, read the way the Import button reads them.
struct ProbeMediaCallback: Encodable, Equatable {
    var callback = "probeMedia"
    var id: Int
    var paths: [String]
}

struct ProbeMediaReply: Decodable {
    var probes: [ImportItem]
}

/// `{"callback":"writeMatte",…}`: a width × height PNG of one opaque colour, written atomically at `path`.
struct WriteMatteCallback: Encodable, Equatable {
    var callback = "writeMatte"
    var id: Int
    var path: String
    var width: Int
    var height: Int
    /// Red, green and blue, 0–255.
    var rgb: [Int]
}

struct HostErrorReply: Decodable {
    var error: String?
}
