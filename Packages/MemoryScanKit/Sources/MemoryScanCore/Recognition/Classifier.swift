import Foundation

public struct ReferenceEmbedding: Sendable, Equatable {
    public let referenceID: Int64
    public let year: Int?
    public let embedding: Embedding

    public init(referenceID: Int64, year: Int?, embedding: Embedding) {
        self.referenceID = referenceID
        self.year = year
        self.embedding = embedding
    }
}

public struct FaceMatch: Sendable, Equatable {
    public let faceIndex: Int
    public let similarity: Double
    public let referenceID: Int64
    public let isAssessable: Bool
}

public struct Classification: Sendable, Equatable {
    public let outcome: Outcome
    /// Das Gesicht, das zum Ergebnis geführt hat.
    public let best: FaceMatch?
    /// Mindestens ein Gesicht war zu klein oder zu undeutlich für ein sicheres Urteil.
    public let hasUnassessableFaces: Bool
}

public enum Classifier {
    /// Vergleicht jedes Gesicht mit jeder Referenz und merkt sich je Gesicht die höchste Ähnlichkeit.
    public static func matches(faces: [AnalyzedFace], references: [ReferenceEmbedding]) -> [FaceMatch] {
        faces.enumerated().compactMap { index, face in
            var best: (similarity: Double, id: Int64)?
            for reference in references {
                let similarity = face.embedding.similarity(to: reference.embedding)
                // Bei Gleichstand gewinnt die kleinere ID, damit das Ergebnis nicht von der Reihenfolge abhängt.
                if let current = best, (current.similarity, -current.id) >= (similarity, -reference.referenceID) { continue }
                best = (similarity, reference.referenceID)
            }
            return best.map {
                FaceMatch(faceIndex: index, similarity: $0.similarity, referenceID: $0.id, isAssessable: face.isAssessable)
            }
        }
    }

    /// Ein Bild ist ein Treffer, sobald ein auswertbares Gesicht die Trefferschwelle erreicht.
    /// Ein nicht auswertbares Gesicht kann höchstens ein unsicherer Treffer werden.
    public static func classify(faces: [AnalyzedFace], references: [ReferenceEmbedding],
                                thresholds: Thresholds) -> Classification {
        precondition(!references.isEmpty, "Ohne Referenzen gibt es kein Ergebnis")
        let hasUnassessable = faces.contains { !$0.isAssessable }
        let all = matches(faces: faces, references: references)
        let strongest = all.max { ($0.similarity, -$0.faceIndex) < ($1.similarity, -$1.faceIndex) }
        let strongestAssessable = all.filter(\.isAssessable)
            .max { ($0.similarity, -$0.faceIndex) < ($1.similarity, -$1.faceIndex) }

        if let hit = strongestAssessable, hit.similarity >= thresholds.match {
            return Classification(outcome: .match, best: hit, hasUnassessableFaces: hasUnassessable)
        }
        if let hit = strongest, hit.similarity >= thresholds.uncertain {
            return Classification(outcome: .uncertain, best: hit, hasUnassessableFaces: hasUnassessable)
        }
        guard strongestAssessable != nil else {
            return Classification(outcome: .noFace, best: strongest, hasUnassessableFaces: hasUnassessable)
        }
        return Classification(outcome: .noMatch, best: strongest, hasUnassessableFaces: hasUnassessable)
    }
}
