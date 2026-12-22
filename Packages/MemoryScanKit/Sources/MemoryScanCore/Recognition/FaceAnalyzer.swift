import Accelerate
import CVBridge
import CoreGraphics
import Foundation

public enum AnalyzerError: Error, Sendable, Equatable {
    case modelRejected(String)
    case inferenceFailed(String)
}

/// Geprüfte Modelldaten, bereit für die Inferenz.
public struct LoadedModels: Sendable {
    public let detector: Data
    public let recognizer: Data
    /// Ändert sich mit jeder Modellversion und mit OpenCV. Embeddings verschiedener Kennungen sind nicht vergleichbar.
    public let key: String

    public init(detector: Data, recognizer: Data, key: String) {
        self.detector = detector
        self.recognizer = recognizer
        self.key = key
    }
}

public struct AnalysisTiming: Sendable, Equatable {
    public var detection: Duration = .zero
    public var embedding: Duration = .zero

    public init(detection: Duration = .zero, embedding: Duration = .zero) {
        self.detection = detection
        self.embedding = embedding
    }
}

/// Findet Gesichter und berechnet Embeddings. Tests ersetzen dieses Protokoll, damit sie keine echten Gesichter brauchen.
public protocol FaceAnalyzing: AnyObject {
    func analyze(_ image: PixelImage, profile: AnalysisProfile) throws(AnalyzerError) -> (faces: [AnalyzedFace], timing: AnalysisTiming)
}

public typealias AnalyzerFactory = @Sendable (LoadedModels) throws(AnalyzerError) -> any FaceAnalyzing

/// Führt YuNet und SFace aus. Nicht threadsicher und absichtlich nicht `Sendable`: ein Exemplar pro Worker.
public final class FaceAnalyzer: FaceAnalyzing {
    static let detectionThreshold: Float = 0.6
    /// Gedrehte Bilder liefern eher Fehlfunde, deshalb gilt dort eine höhere Schwelle.
    static let rotatedDetectionThreshold: Float = 0.8
    static let maximumFaces = 200

    private let engine: MSFaceEngine

    public init(models: LoadedModels) throws(AnalyzerError) {
        do {
            engine = try MSFaceEngine(detectorModel: models.detector, recognizerModel: models.recognizer)
        } catch {
            throw .modelRejected(Self.describe(error))
        }
    }

    public static var openCVVersion: String { MSFaceEngine.openCVVersion }

    public static let factory: AnalyzerFactory = { (models) throws(AnalyzerError) in try FaceAnalyzer(models: models) }

    public func analyze(_ image: PixelImage, profile: AnalysisProfile) throws(AnalyzerError) -> (faces: [AnalyzedFace], timing: AnalysisTiming) {
        let clock = ContinuousClock()
        var timing = AnalysisTiming()

        let start = clock.now
        var working = image
        var turns = 0
        var raw = try detect(in: image, sizes: profile.detectionSizes, threshold: Self.detectionThreshold)
        if raw.isEmpty, profile.triesRotations {
            var bestScore: Float = 0
            for candidate in [1, 3, 2] {
                guard let rotated = Self.rotate(image, quarterTurns: candidate) else { continue }
                let found = try detect(in: rotated, sizes: [profile.detectionSizes[0]], threshold: Self.rotatedDetectionThreshold)
                let score = found.map(\.confidence).max() ?? 0
                if score > bestScore { (raw, working, turns, bestScore) = (found, rotated, candidate, score) }
            }
        }
        timing.detection = clock.now - start

        let embeddingStart = clock.now
        var faces: [AnalyzedFace] = []
        for face in raw.prefix(Self.maximumFaces) {
            let described = try describe(face, in: working, quarterTurns: turns)
            // Gedrehte Gesichter liefern manchmal zwei Rahmen, die beim Aufrichten zum selben Gesicht führen.
            let isDuplicate = faces.contains { $0.box.intersects(described.box) && $0.embedding.similarity(to: described.embedding) > 0.9 }
            if !isDuplicate { faces.append(described) }
        }
        timing.embedding = clock.now - embeddingStart
        return (faces, timing)
    }

    // MARK: Detektion

    private func detect(in image: PixelImage, sizes: [Int], threshold: Float) throws(AnalyzerError) -> [MSRawFace] {
        let longest = max(image.width, image.height)
        var seen: Set<Int> = []
        var all: [MSRawFace] = []
        for size in sizes {
            let effective = min(size, longest)
            guard seen.insert(effective).inserted else { continue }
            do {
                let data = try engine.detectFaces(
                    inBGRA: image.pixels, width: image.width, height: image.height, bytesPerRow: image.bytesPerRow,
                    scale: Double(effective) / Double(longest), scoreThreshold: threshold)
                all += data.withUnsafeBytes { Array($0.bindMemory(to: MSRawFace.self)) }
            } catch {
                throw .inferenceFailed(Self.describe(error))
            }
        }
        return Self.mergeDuplicates(all)
    }

    /// Fasst Funde mehrerer Durchgänge zusammen. Das sicherste Gesicht gewinnt, die Reihenfolge ist deterministisch.
    static func mergeDuplicates(_ faces: [MSRawFace]) -> [MSRawFace] {
        let ordered = faces.sorted {
            ($0.confidence, $1.box.minX, $1.box.minY) > ($1.confidence, $0.box.minX, $0.box.minY)
        }
        var kept: [MSRawFace] = []
        for face in ordered where !kept.contains(where: { overlaps($0.box, face.box) }) { kept.append(face) }
        return kept.sorted {
            let (a, b) = ($0.box.width * $0.box.height, $1.box.width * $1.box.height)
            return a != b ? a > b : ($0.box.minX, $0.box.minY) < ($1.box.minX, $1.box.minY)
        }
    }

    private static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let shared = a.intersection(b)
        guard !shared.isNull else { return false }
        let area = shared.width * shared.height
        let union = a.width * a.height + b.width * b.height - area
        let smaller = min(a.width * a.height, b.width * b.height)
        return area / union > 0.35 || area / smaller > 0.75
    }

    // MARK: Embedding

    private func describe(_ face: MSRawFace, in image: PixelImage, quarterTurns: Int) throws(AnalyzerError) -> AnalyzedFace {
        var quality = MSFaceQuality()
        let data: Data
        do {
            data = try engine.embedding(
                forBGRA: image.pixels, width: image.width, height: image.height, bytesPerRow: image.bytesPerRow,
                face: face, quality: &quality)
        } catch {
            throw .inferenceFailed(Self.describe(error))
        }
        guard let embedding = Embedding(data: data) else { throw .inferenceFailed("Embedding ungültig") }

        let unit = CGRect(x: face.box.minX / Double(image.width), y: face.box.minY / Double(image.height),
                          width: face.box.width / Double(image.width), height: face.box.height / Double(image.height))
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return AnalyzedFace(
            box: Self.unrotate(unit, quarterTurns: quarterTurns),
            confidence: Double(quality.confidence),
            pixelSize: min(face.box.width, face.box.height),
            sharpness: quality.sharpness, brightness: quality.brightness, yawRatio: quality.yawRatio,
            embedding: embedding)
    }

    // MARK: Drehung

    /// Dreht das Bild um n × 90° gegen den Uhrzeigersinn.
    static func rotate(_ image: PixelImage, quarterTurns: Int) -> PixelImage? {
        let swaps = quarterTurns % 2 == 1
        let result = PixelImage(width: swaps ? image.height : image.width, height: swaps ? image.width : image.height)
        var source = vImage_Buffer(data: image.storage, height: vImagePixelCount(image.height),
                                   width: vImagePixelCount(image.width), rowBytes: image.bytesPerRow)
        var target = vImage_Buffer(data: result.storage, height: vImagePixelCount(result.height),
                                   width: vImagePixelCount(result.width), rowBytes: result.bytesPerRow)
        let background: [UInt8] = [0, 0, 0, 255]
        let status = vImageRotate90_ARGB8888(&source, &target, UInt8(quarterTurns), background, vImage_Flags(kvImageNoFlags))
        return status == kvImageNoError ? result : nil
    }

    /// Rechnet ein normiertes Rechteck aus dem gedrehten Bild zurück ins aufrechte Original.
    static func unrotate(_ box: CGRect, quarterTurns: Int) -> CGRect {
        switch quarterTurns {
        case 1: CGRect(x: 1 - box.maxY, y: box.minX, width: box.height, height: box.width)
        case 2: CGRect(x: 1 - box.maxX, y: 1 - box.maxY, width: box.width, height: box.height)
        case 3: CGRect(x: box.minY, y: 1 - box.maxX, width: box.height, height: box.width)
        default: box
        }
    }

    private static func describe(_ error: any Error) -> String {
        (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription
    }
}
