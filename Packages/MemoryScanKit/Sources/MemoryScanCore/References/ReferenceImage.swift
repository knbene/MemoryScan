import CoreGraphics
import Foundation

public enum ReferenceIssue: Sendable, Equatable, CaseIterable {
    case faceTooSmall, lowConfidence
    case faceSmall, blurry, tooDark, tooBright, turnedAway
    case outlier

    /// Blockierende Mängel schließen das Bild vom Vergleich aus, die übrigen sind Hinweise.
    public var isBlocking: Bool { self == .faceTooSmall || self == .lowConfidence }
}

public struct ReferenceImage: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let fileName: String
    public let originalName: String
    public var capturedAt: Date?
    /// Aufnahmejahr, aus EXIF übernommen oder vom Menschen gesetzt.
    public var year: Int?
    /// `nil`, wenn die Embeddings fehlen oder zu einer anderen Modellversion gehören.
    public var faces: [AnalyzedFace]?
    public var selectedFace: Int?
    /// Beim Prüfen aus einem bestätigten Bild übernommen.
    public var isLearned = false

    public enum Status: Sendable, Equatable { case ready, needsSelection, unusable, needsAnalysis }

    public var chosenFace: AnalyzedFace? {
        guard let faces, let selectedFace, faces.indices.contains(selectedFace) else { return nil }
        return faces[selectedFace]
    }

    public var issues: [ReferenceIssue] { chosenFace.map(ReferenceQuality.issues) ?? [] }

    public var status: Status {
        guard let faces else { return .needsAnalysis }
        guard !faces.isEmpty else { return .unusable }
        guard chosenFace != nil else { return .needsSelection }
        return issues.contains(where: \.isBlocking) ? .unusable : .ready
    }
}

public enum ReferenceQuality {
    public static func issues(_ face: AnalyzedFace) -> [ReferenceIssue] {
        var issues: [ReferenceIssue] = []
        if face.confidence < QualityLimits.referenceMinimumConfidence { issues.append(.lowConfidence) }
        if face.pixelSize < QualityLimits.referenceMinimumFaceSize {
            issues.append(.faceTooSmall)
        } else if face.pixelSize < QualityLimits.referenceGoodFaceSize {
            issues.append(.faceSmall)
        }
        if face.sharpness < QualityLimits.referenceMinimumSharpness { issues.append(.blurry) }
        if face.brightness < QualityLimits.referenceBrightness.lowerBound { issues.append(.tooDark) }
        if face.brightness > QualityLimits.referenceBrightness.upperBound { issues.append(.tooBright) }
        if face.yawRatio > QualityLimits.referenceMaximumYaw { issues.append(.turnedAway) }
        return issues
    }

    /// Referenzen, die zu keiner anderen passen. Häufigste Ursache: das falsche Gesicht wurde ausgewählt.
    public static func outliers(_ references: [ReferenceEmbedding]) -> Set<Int64> {
        guard references.count >= 4 else { return [] }
        return Set(references.filter { candidate in
            let best = references.filter { $0.referenceID != candidate.referenceID }
                .map { $0.embedding.similarity(to: candidate.embedding) }
                .sorted(by: >).prefix(2)
            return best.reduce(0, +) / Double(best.count) < 0.20
        }.map(\.referenceID))
    }
}

public enum ReferenceImportFailure: Error, Sendable, Equatable {
    case image(ImageError)
    case noFace
    case duplicate
    case unreadable
    case analysis(AnalyzerError)
    case storage
}

public struct ReferenceImportResult: Sendable {
    public let originalName: String
    public let result: Result<ReferenceImage, ReferenceImportFailure>
}
