import Foundation

/// A clip's start timecode: frame number at `quanta` rate with drop-frame flag.
public struct SourceTimecode: Equatable, Sendable {
    /// Exact seconds per TC frame (1001/30000 for NTSC).
    public struct Tick: Equatable, Sendable {
        public let num: Int
        public let den: Int

        public init(num: Int, den: Int) {
            self.num = num
            self.den = den
        }
    }

    public let frame: Int
    public let quanta: Int
    public let dropFrame: Bool
    /// nil falls back to 1/quanta.
    public var tick: Tick?

    public init(frame: Int, quanta: Int, dropFrame: Bool, tick: Tick? = nil) {
        self.frame = frame
        self.quanta = quanta
        self.dropFrame = dropFrame
        self.tick = tick
    }

    /// Start timecode expressed in `fps`-frame units (for a progressive source, `quanta` == `fps`).
    public func frames(atFPS fps: Int) -> Int {
        guard quanta > 0 else { return 0 }
        return Int((Double(frame) / Double(quanta) * Double(fps)).rounded())
    }

    public var seconds: Double {
        let s = rationalSeconds
        return Double(s.num) / Double(s.den)
    }

    /// Rational seconds (with exact NTSC tick if needed) to prevent drift.
    public var rationalSeconds: (num: Int, den: Int) {
        guard quanta > 0 else { return (0, 1) }
        if let tick, tick.num > 0, tick.den > 0 { return (frame * tick.num, tick.den) }
        return (frame, quanta)
    }

    /// A displayed timecode as a raw frame count: drop-frame display skips frame numbers that never occur.
    public init(hours: Int, minutes: Int, seconds: Int, frames: Int, quanta: Int, dropFrame: Bool, tick: Tick?) {
        var frame = (hours * 3600 + minutes * 60 + seconds) * quanta + frames
        if dropFrame {
            let d = Int((Double(quanta) * 0.066666).rounded())
            let mins = hours * 60 + minutes
            frame -= d * (mins - mins / 10)
        }
        self.init(frame: frame, quanta: quanta, dropFrame: dropFrame, tick: tick)
    }

    /// Parses `HH:MM:SS:FF`, with `;` or `.` before the frames for drop-frame, at a rate of `rateNum/rateDen` frames per second.
    public init?(display: String, rateNum: Int, rateDen: Int) {
        guard rateNum > 0, rateDen > 0 else { return nil }
        let dropFrame = display.contains(";") || display.contains(".")
        let parts = display.split(whereSeparator: { ":;.".contains($0) }).compactMap { Int($0) }
        let quanta = Int((Double(rateNum) / Double(rateDen)).rounded())
        guard parts.count == 4, quanta > 0, parts[0] >= 0, parts[0] < 24, (0..<60).contains(parts[1]),
              (0..<60).contains(parts[2]), (0..<quanta).contains(parts[3]) else { return nil }
        self.init(hours: parts[0], minutes: parts[1], seconds: parts[2], frames: parts[3], quanta: quanta,
                  dropFrame: dropFrame, tick: Tick(num: rateDen, den: rateNum))
    }

    /// Timecode stored in a file's bytes where AVFoundation and FFmpeg don't read it: Sony rtmd, then BWF.
    public static func embedded(in data: Data) -> SourceTimecode? {
        rtmd(in: data) ?? bwf(in: data)
    }

    // MARK: - Sony rtmd (RDD 18 metadata track)

    /// Sony XAVC stores time-of-day timecode in an `rtmd` track that AVFoundation ignores.
    /// The first sample's bytes 13–17 are hh/mm/ss/dropFlag/ff in binary.
    public static func rtmd(in data: Data) -> SourceTimecode? {
        guard let moov = mp4Children(data, in: 0..<data.count).first(where: { $0.type == "moov" })?.body
        else { return nil }
        for trak in mp4Children(data, in: moov) where trak.type == "trak" {
            guard let mdia = mp4Child("mdia", data, in: trak.body),
                  let minf = mp4Child("minf", data, in: mdia),
                  let stbl = mp4Child("stbl", data, in: minf),
                  let stsd = mp4Child("stsd", data, in: stbl),
                  fourcc(data, stsd.lowerBound + 12) == "rtmd",
                  let mdhd = mp4Child("mdhd", data, in: mdia),
                  let stts = mp4Child("stts", data, in: stbl),
                  let version = byte(data, mdhd.lowerBound),
                  let timescale = be(data, mdhd.lowerBound + (version == 1 ? 20 : 12), 4),
                  let delta = be(data, stts.lowerBound + 12, 4), timescale > 0, delta > 0
            else { continue }

            var sample: Int?
            if let stco = mp4Child("stco", data, in: stbl), let n = be(data, stco.lowerBound + 4, 4), n > 0 {
                sample = be(data, stco.lowerBound + 8, 4).map(Int.init)
            } else if let co64 = mp4Child("co64", data, in: stbl), let n = be(data, co64.lowerBound + 4, 4), n > 0 {
                sample = be(data, co64.lowerBound + 8, 8).map(Int.init)
            }
            guard let offset = sample,
                  let hh = byte(data, offset + 13), let mm = byte(data, offset + 14),
                  let ss = byte(data, offset + 15), let drop = byte(data, offset + 16),
                  let ff = byte(data, offset + 17) else { continue }

            let quanta = Int((Double(timescale) / Double(delta)).rounded())
            guard quanta > 0, hh < 24, mm < 60, ss < 60, Int(ff) < quanta else { continue }
            // NTSC-rate rtmd is drop-frame regardless of the flag byte: Sony time-of-day TC at
            // 29.97/59.94 is DF, and Resolve conforms on that reading (NDF lands ~1s/15min off).
            let ntsc = delta == 1001 && timescale % 30000 == 0
            let dropFrame = drop != 0 || (ntsc && quanta % 30 == 0)
            return SourceTimecode(hours: Int(hh), minutes: Int(mm), seconds: Int(ss), frames: Int(ff), quanta: quanta,
                                  dropFrame: dropFrame, tick: .init(num: Int(delta), den: Int(timescale)))
        }
        return nil
    }

    // MARK: - BWF (bext TimeReference)

    /// BWF start timecode is `bext.TimeReference`: samples since midnight. Returned sample-based
    /// (`quanta` = sample rate); `seconds`/`frames(atFPS:)` are exact, XMEML rescales for display.
    public static func bwf(in data: Data) -> SourceTimecode? {
        let magic = fourcc(data, 0)
        guard magic == "RIFF" || magic == "RF64", fourcc(data, 8) == "WAVE" else { return nil }
        var pos = 12
        var sampleRate = 0
        var timeReference: UInt64?
        while pos + 8 <= data.count {
            guard let type = fourcc(data, pos), let size32 = le(data, pos + 4, 4),
                  size32 != 0xFFFF_FFFF else { break }  // RF64 jumbo data chunk; fmt/bext precede it
            if type == "fmt " { sampleRate = Int(le(data, pos + 12, 4) ?? 0) }
            if type == "bext", size32 >= 346 { timeReference = le(data, pos + 8 + 338, 8) }
            if sampleRate > 0, timeReference != nil { break }
            pos += 8 + Int(size32) + (Int(size32) & 1)
        }
        guard let reference = timeReference, reference > 0, sampleRate > 0, let frame = Int(exactly: reference)
        else { return nil }
        return SourceTimecode(frame: frame, quanta: sampleRate, dropFrame: false)
    }

    // MARK: - Byte helpers

    private static func byte(_ data: Data, _ offset: Int) -> UInt8? {
        guard offset >= 0, offset < data.count else { return nil }
        return data[data.startIndex + offset]
    }

    private static func be(_ data: Data, _ offset: Int, _ count: Int) -> UInt64? {
        guard offset >= 0, offset + count <= data.count else { return nil }
        return (0..<count).reduce(0) { $0 << 8 | UInt64(data[data.startIndex + offset + $1]) }
    }

    private static func le(_ data: Data, _ offset: Int, _ count: Int) -> UInt64? {
        guard offset >= 0, offset + count <= data.count else { return nil }
        return (0..<count).reversed().reduce(0) { $0 << 8 | UInt64(data[data.startIndex + offset + $1]) }
    }

    private static func fourcc(_ data: Data, _ offset: Int) -> String? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let start = data.startIndex + offset
        return String(bytes: data[start..<start + 4], encoding: .ascii)
    }

    private static func mp4Children(_ data: Data, in range: Range<Int>) -> [(type: String, body: Range<Int>)] {
        var out: [(String, Range<Int>)] = []
        var pos = range.lowerBound
        while pos + 8 <= range.upperBound {
            guard let size32 = be(data, pos, 4), let type = fourcc(data, pos + 4) else { break }
            var body = pos + 8
            var size = Int(size32)
            if size32 == 1 {
                guard let large = be(data, pos + 8, 8), let s = Int(exactly: large) else { break }
                size = s
                body = pos + 16
            } else if size32 == 0 {
                size = range.upperBound - pos
            }
            guard size >= body - pos, pos + size <= range.upperBound else { break }
            out.append((type, body..<(pos + size)))
            pos += size
        }
        return out
    }

    private static func mp4Child(_ type: String, _ data: Data, in range: Range<Int>) -> Range<Int>? {
        mp4Children(data, in: range).first { $0.type == type }?.body
    }
}
