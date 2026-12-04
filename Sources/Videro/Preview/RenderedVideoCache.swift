import Foundation

/// Videos Videro renders to stand in for stills, Lottie and HTML templates. They render again on demand,
/// so the least recently used are deleted at launch to keep the cache bounded.
enum RenderedVideoCache {
    static let caches = [ImageVideoGenerator.cache, LottieVideoGenerator.cache, TemplateVideoGenerator.cache]
    static let maxBytes: Int64 = 5 * 1024 * 1024 * 1024
    static let maxAge: TimeInterval = 14 * 24 * 60 * 60

    @concurrent
    static func trim() async {
        let freed = DiskCache.trim(caches, maxBytes: maxBytes, maxAge: maxAge)
        if freed > 0 { Log.preview.notice("rendered video cache trimmed bytes=\(freed)") }
    }
}
