import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import MemoryScanCore

/// Eigener Ordner je Test, wird am Ende gelöscht.
final class TemporaryFolder: Sendable {
    let url: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "MemoryScanTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        url = URL(filePath: try #require(FolderRelation.realPath(base)), directoryHint: .isDirectory)
    }

    deinit {
        // Von Tests entzogene Rechte zurückgeben, damit sich alles löschen lässt.
        if let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) {
            for case let item as URL in items { chmod(item.path, 0o755) }
        }
        try? FileManager.default.removeItem(at: url)
    }

    func folder(_ name: String) throws -> URL {
        let folder = url.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// Inhalt eines synthetischen Bildes. Der Ersatz-Analyzer erkennt ihn an der Farbe.
enum Scene: CaseIterable {
    case person, similar, stranger, empty, tinyPerson, group

    var color: (Double, Double, Double) {
        switch self {
        case .person: (1, 0, 0)
        case .similar: (0, 1, 0)
        case .stranger: (0, 0, 1)
        case .empty: (0.5, 0.5, 0.5)
        case .tinyPerson: (1, 1, 0)
        case .group: (1, 0, 1)
        }
    }

    var faces: [AnalyzedFace] {
        switch self {
        case .person: [.make(similarity: 0.8)]
        case .similar: [.make(similarity: 0.38)]
        case .stranger: [.make(similarity: 0.05)]
        case .empty: []
        case .tinyPerson: [.make(similarity: 0.8, pixelSize: 14)]
        case .group: [.make(similarity: 0.02, x: 0.1), .make(similarity: 0.7, x: 0.4), .make(similarity: 0.1, x: 0.7)]
        }
    }

    static func recognize(_ pixels: PixelImage) -> Scene? {
        let offset = (pixels.height / 2) * pixels.bytesPerRow + (pixels.width / 2) * 4
        let (b, g, r) = (Double(pixels.pixels[offset]) / 255, Double(pixels.pixels[offset + 1]) / 255, Double(pixels.pixels[offset + 2]) / 255)
        return allCases.min { distance($0, r, g, b) < distance($1, r, g, b) }
    }

    private static func distance(_ scene: Scene, _ r: Double, _ g: Double, _ b: Double) -> Double {
        let (x, y, z) = scene.color
        return (x - r) * (x - r) + (y - g) * (y - g) + (z - b) * (z - b)
    }
}

extension Embedding {
    /// Embedding mit vorgegebener Ähnlichkeit zur Testreferenz (erste Achse).
    static func withSimilarity(_ cosine: Double) -> Embedding {
        var values = [Float](repeating: 0, count: length)
        values[0] = Float(cosine)
        values[1] = Float((1 - cosine * cosine).squareRoot())
        return Embedding(values)!
    }

    static let reference = withSimilarity(1)
}

extension AnalyzedFace {
    static func make(similarity: Double, confidence: Double = 0.95, pixelSize: Double = 150, sharpness: Double = 400,
                     brightness: Double = 120, yaw: Double = 0.05, x: Double = 0.3) -> AnalyzedFace {
        AnalyzedFace(box: CGRect(x: x, y: 0.3, width: 0.2, height: 0.2), confidence: confidence, pixelSize: pixelSize,
                     sharpness: sharpness, brightness: brightness, yawRatio: yaw, embedding: .withSimilarity(similarity))
    }
}

enum TestImage {
    static func data(_ scene: Scene, type: UTType = .jpeg, width: Int = 64, height: Int = 48, orientation: Int = 1,
                     date: String? = "2012:07:15 14:30:00", tag: String = UUID().uuidString) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let (r, g, b) = scene.color
        context.setFillColor(red: r, green: g, blue: b, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return encode(context.makeImage()!, type: type, orientation: orientation, date: date, tag: tag)
    }

    static func encode(_ image: CGImage, type: UTType, orientation: Int = 1, date: String? = nil, tag: String = "") -> Data {
        var exif: [CFString: Any] = [kCGImagePropertyExifUserComment: tag]
        if let date { exif[kCGImagePropertyExifDateTimeOriginal] = date }
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: exif,
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 52.52, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 13.405, kCGImagePropertyGPSLongitudeRef: "E",
            ] as [CFString: Any],
        ]
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @discardableResult
    static func write(_ scene: Scene, to folder: URL, _ path: String, date: String? = "2012:07:15 14:30:00") throws -> Data {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = data(scene, date: date)
        try data.write(to: url)
        return data
    }
}

/// Zählt Aufrufe und kann Bilder verzögern.
final class AnalyzerProbe: Sendable {
    private let state = Mutex((calls: 0, instances: 0))
    let delay: Double

    init(delay: Double = 0) { self.delay = delay }

    var calls: Int { state.withLock(\.calls) }
    var instances: Int { state.withLock(\.instances) }

    var factory: AnalyzerFactory {
        { [self] _ in
            state.withLock { $0.instances += 1 }
            return Stub(probe: self)
        }
    }

    private final class Stub: FaceAnalyzing {
        let probe: AnalyzerProbe
        init(probe: AnalyzerProbe) { self.probe = probe }

        func analyze(_ image: PixelImage, profile: AnalysisProfile) throws(AnalyzerError) -> (faces: [AnalyzedFace], timing: AnalysisTiming) {
            probe.state.withLock { $0.calls += 1 }
            if probe.delay > 0 { usleep(UInt32(probe.delay * 1_000_000)) }
            return (Scene.recognize(image)?.faces ?? [], AnalysisTiming())
        }
    }
}

/// Größe, Änderungszeit und Inhalt aller Dateien. Beweist, dass eine Quelle unangetastet blieb.
func fingerprint(_ folder: URL) throws -> [String: String] {
    var result: [String: String] = [:]
    let files = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
    for case let file as URL in files where !file.hasDirectoryPath {
        var info = stat()
        try #require(lstat(file.path, &info) == 0)
        let hash = (try? FileHash.sha256(of: file)) ?? "unlesbar"
        result[file.path] = "\(info.st_size)-\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)-\(info.st_mode)-\(hash)"
    }
    return result
}

func fileNames(_ folder: URL) -> Set<String> {
    guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: .producesRelativePathURLs) else { return [] }
    return Set(files.compactMap { $0 as? URL }.filter { !$0.hasDirectoryPath }.map(\.relativePath))
}

/// Wartet auf eine Bedingung, ohne feste Wartezeiten zu raten.
func eventually(_ comment: Comment, timeout: Duration = .seconds(10), _ condition: () async throws -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record(comment)
}
