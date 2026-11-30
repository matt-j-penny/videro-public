import Foundation

/// Caches parsed .cube LUTs (VideroCore `CubeLUT`) as CIColorCube-ready RGBA float data.
enum LUTLoader {

    struct CubeLUT {
        let dimension: Int
        let data: Data
    }

    /// Validates a .cube file and copies it into the project's LUT storage. Shared by the agent and the inspector.
    static func store(path: String, projectId: String?) throws -> String {
        let stored = try LUTStore.store(path: path, projectId: projectId, supportDirectory: LUTStore.defaultSupportDirectory)
        if let lut = VideroCore.CubeLUT.load(path: stored) { cache(CubeLUT(lut), path: stored) }
        return stored
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedLUTs: [String: CubeLUT] = [:]

    static func load(path: String) -> CubeLUT? {
        lock.lock()
        if let lut = cachedLUTs[path] {
            lock.unlock()
            return lut
        }
        lock.unlock()

        guard let lut = VideroCore.CubeLUT.load(path: path) else { return nil }
        return cacheIfAbsent(CubeLUT(lut), path: path)
    }

    private static func cache(_ lut: CubeLUT, path: String) {
        lock.lock()
        cachedLUTs[path] = lut
        lock.unlock()
    }

    private static func cacheIfAbsent(_ lut: CubeLUT, path: String) -> CubeLUT {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cachedLUTs[path] { return cached }
        cachedLUTs[path] = lut
        return lut
    }

    static func parse(_ text: String) -> CubeLUT? {
        VideroCore.CubeLUT.parse(text).map(CubeLUT.init)
    }
}

extension LUTLoader.CubeLUT {
    init(_ lut: VideroCore.CubeLUT) {
        self.init(dimension: lut.dimension, data: lut.rgba.withUnsafeBufferPointer { Data(buffer: $0) })
    }
}
