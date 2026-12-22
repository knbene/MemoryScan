import AppKit
import MemoryScanCore

/// Lädt Vorschaubilder nacheinander in wenigen Aufgaben und hält höchstens rund 120 MB im Speicher.
final class ThumbnailLoader: Sendable {
    private let cache = ImageCache()
    private let gate = Gate(limit: 4)

    func image(at url: URL, size: Int, face: CGRect? = nil) async -> NSImage? {
        let key = "\(url.path)|\(size)|\(face.map { "\($0)" } ?? "")"
        if let hit = cache[key] { return hit }
        await gate.enter()
        defer { Task { await gate.leave() } }
        guard !Task.isCancelled, let image = await Self.render(url, size, face) else { return nil }
        let result = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        cache.insert(result, for: key, cost: image.bytesPerRow * image.height)
        return result
    }

    func removeAll() { cache.removeAll() }

    @concurrent
    private static func render(_ url: URL, _ size: Int, _ face: CGRect?) async -> CGImage? {
        guard let face else { return Thumbnail.image(at: url, maximumSize: size) }
        return Thumbnail.image(at: url, maximumSize: size * 4).flatMap { Thumbnail.face(in: $0, box: face) }
    }

    /// `NSCache` ist threadsicher, trägt diese Eigenschaft aber nicht im Typ.
    private nonisolated final class ImageCache: @unchecked Sendable {
        private let storage = NSCache<NSString, NSImage>()
        init() { storage.totalCostLimit = 120_000_000 }
        subscript(key: String) -> NSImage? { storage.object(forKey: key as NSString) }
        func insert(_ image: NSImage, for key: String, cost: Int) { storage.setObject(image, forKey: key as NSString, cost: cost) }
        func removeAll() { storage.removeAllObjects() }
    }

    private actor Gate {
        private var free: Int
        private var waiting: [CheckedContinuation<Void, Never>] = []
        init(limit: Int) { free = limit }

        func enter() async {
            if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
        }

        func leave() {
            if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
        }
    }
}
