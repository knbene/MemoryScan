import Accelerate
import CoreGraphics
import Foundation

/// Ergebnis der automatischen Klassifizierung eines Bildes.
public enum Outcome: String, Codable, Sendable, CaseIterable {
    case match, uncertain, noMatch, noFace, skipped, failed
}

/// Entscheidung des Menschen. Sie überstimmt das automatische Ergebnis, ersetzt es aber nicht in der Datenbank.
public enum ReviewDecision: String, Codable, Sendable {
    case none, confirmed, rejected
}

/// Ein auf Länge 1 normiertes Gesichts-Embedding.
public struct Embedding: Sendable, Equatable {
    public static let length = 128
    public let values: [Float]

    public init?(_ values: [Float]) {
        guard values.count == Self.length else { return nil }
        let norm = vDSP.sumOfSquares(values).squareRoot()
        guard norm.isFinite, norm > 1e-6 else { return nil }
        self.values = vDSP.divide(values, norm)
    }

    /// Liest gespeicherte Bytes. Gibt `nil` zurück, wenn Länge oder Inhalt nicht passen.
    public init?(data: Data) {
        guard data.count == Self.length * MemoryLayout<Float>.size else { return nil }
        var values = [Float](repeating: 0, count: Self.length)
        _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        self.init(values)
    }

    public var data: Data { values.withUnsafeBytes { Data($0) } }

    /// Kosinus-Ähnlichkeit, −1 bis 1. Kein Prozentwert und keine Wahrscheinlichkeit.
    public func similarity(to other: Embedding) -> Double {
        Double(max(-1, min(1, vDSP.dot(values, other.values))))
    }
}

extension Embedding: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let value = Embedding(data: try container.decode(Data.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Embedding ungültig")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(data)
    }
}

/// Ein gefundenes Gesicht. Koordinaten sind auf 0…1 normiert und beziehen sich auf das aufrecht gedrehte Bild.
public struct AnalyzedFace: Codable, Sendable, Equatable {
    public var box: CGRect
    /// Detektionskonfidenz: Wie sicher ist das überhaupt ein Gesicht? Sagt nichts über die Person.
    public var confidence: Double
    /// Kürzere Kante des Gesichts in Pixeln des analysierten Bildes.
    public var pixelSize: Double
    public var sharpness: Double
    public var brightness: Double
    /// Seitliche Abweichung der Nase von der Augenmitte, relativ zum Augenabstand. 0 = frontal.
    public var yawRatio: Double
    public var embedding: Embedding

    public init(box: CGRect, confidence: Double, pixelSize: Double, sharpness: Double,
                brightness: Double, yawRatio: Double, embedding: Embedding) {
        self.box = box
        self.confidence = confidence
        self.pixelSize = pixelSize
        self.sharpness = sharpness
        self.brightness = brightness
        self.yawRatio = yawRatio
        self.embedding = embedding
    }

    /// Nur auswertbare Gesichter dürfen zu einem sicheren Ergebnis führen.
    public var isAssessable: Bool {
        confidence >= QualityLimits.minimumConfidence && pixelSize >= QualityLimits.minimumFaceSize
    }
}

public enum QualityLimits {
    /// Unterhalb davon ist unklar, ob es ein Gesicht ist.
    public static let minimumConfidence = 0.75
    /// SFace erwartet 112×112. Kleinere Gesichter werden hochskaliert und verlieren Details.
    public static let minimumFaceSize = 32.0
    public static let referenceMinimumFaceSize = 48.0
    public static let referenceGoodFaceSize = 90.0
    public static let referenceMinimumConfidence = 0.75
    public static let referenceMinimumSharpness = 40.0
    public static let referenceBrightness = 45.0...215.0
    public static let referenceMaximumYaw = 0.55
}

/// Wie gründlich ein Bild untersucht wird. Teil des Cache-Schlüssels.
public enum AnalysisProfile: String, Codable, Sendable, CaseIterable {
    case fast, balanced, thorough

    /// Längste Kante, auf die ein Bild dekodiert wird.
    public var maximumDecodeSize: Int {
        switch self {
        case .fast: 1024
        case .balanced: 1600
        case .thorough: 2560
        }
    }

    /// Längste Kanten der Detektionsdurchgänge. YuNet findet Gesichter von etwa 10 bis 300 Pixeln:
    /// Der kleine Durchgang findet große Gesichter, der große findet kleine.
    var detectionSizes: [Int] {
        switch self {
        case .fast: [1024]
        case .balanced: [640, 1600]
        case .thorough: [640, 1280, 2560]
        }
    }

    /// Bilder ohne Fund zusätzlich gedreht prüfen (alte Scans ohne EXIF-Ausrichtung).
    var triesRotations: Bool { self != .fast }

    /// Ändert sich die Verarbeitung, muss sich dieser Schlüssel ändern, sonst werden alte Embeddings weiterverwendet.
    public var cacheKey: String { "\(rawValue)-v1" }
}

/// Schwellwerte für die Kosinus-Ähnlichkeit.
public struct Thresholds: Codable, Sendable, Equatable {
    public private(set) var match: Double
    public private(set) var uncertain: Double

    /// Vom OpenCV-Projekt genannte Schwelle für „gleiche Person“, ermittelt an Fotos Erwachsener.
    public static let openCVReference = 0.363
    public static let allowedRange = 0.10...0.90

    public init(match: Double, uncertain: Double) {
        let range = Self.allowedRange
        let safeMatch = min(max(match.isFinite ? match : range.upperBound, range.lowerBound), range.upperBound)
        let safeUncertain = min(max(uncertain.isFinite ? uncertain : range.lowerBound, range.lowerBound), range.upperBound)
        self.match = safeMatch
        self.uncertain = min(safeUncertain, safeMatch)
    }
}

public enum Sensitivity: String, Codable, Sendable, CaseIterable {
    case strict, balanced, generous, custom

    /// Startwerte ohne Kalibrierung. Der Testlauf passt sie an den eigenen Bestand an.
    public var preset: Thresholds? {
        switch self {
        case .strict: Thresholds(match: 0.52, uncertain: 0.38)
        case .balanced: Thresholds(match: 0.46, uncertain: 0.32)
        case .generous: Thresholds(match: 0.40, uncertain: 0.27)
        case .custom: nil
        }
    }
}
