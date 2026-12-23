import Foundation

public struct ReferenceEmbedding: Sendable, Equatable {
    public let referenceID: Int64
    public let year: Int?
    public let embedding: Embedding
    /// Aus einem bestätigten Bild übernommen statt vom Menschen als Referenz ausgesucht.
    public let isLearned: Bool

    public init(referenceID: Int64, year: Int?, embedding: Embedding, isLearned: Bool = false) {
        self.referenceID = referenceID
        self.year = year
        self.embedding = embedding
        self.isLearned = isLearned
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
    public var issue: ItemIssue?
}

/// Vergleichswerte eines Bildes. Sie hängen nicht von den Schwellen ab, deshalb lassen sich Schwellen
/// ohne neue Berechnung ausprobieren.
public struct FaceScore: Sendable, Equatable {
    public let strongest: FaceMatch?
    public let strongestAssessable: FaceMatch?
    /// Das ähnlichste Gesicht, das zu einer abgelehnten Person gehört und deshalb nicht zählt.
    public let knownOther: FaceMatch?
    public let hasAssessableFaces: Bool
    public let hasUnassessableFaces: Bool

    /// Ein Bild ist ein Treffer, sobald ein auswertbares Gesicht die Trefferschwelle erreicht.
    /// Ein nicht auswertbares Gesicht kann höchstens ein unsicherer Treffer werden.
    public func classify(_ thresholds: Thresholds) -> Classification {
        if let hit = strongestAssessable, hit.similarity >= thresholds.match {
            return Classification(outcome: .match, best: hit, hasUnassessableFaces: hasUnassessableFaces)
        }
        if let hit = strongest, hit.similarity >= thresholds.uncertain {
            return Classification(outcome: .uncertain, best: hit, hasUnassessableFaces: hasUnassessableFaces)
        }
        let wasSortedOut = (knownOther?.similarity ?? -1) >= thresholds.uncertain
        return Classification(outcome: hasAssessableFaces || wasSortedOut ? .noMatch : .noFace, best: strongest,
                              hasUnassessableFaces: hasUnassessableFaces, issue: wasSortedOut ? .knownOther : nil)
    }
}

public enum Classifier {
    /// Ein gelerntes Gesicht zählt erst ab dieser Ähnlichkeit. Gelernte Referenzen werden schnell zahlreich,
    /// und mit jeder steigt sonst die Chance, dass ein Fremder zufällig zum Prüfen vorgelegt wird.
    public static let learnedMinimum = 0.40
    /// Ab hier gilt ein Gesicht als dieselbe Person wie ein abgelehntes …
    static let knownOtherMinimum = 0.55
    /// … sofern es der abgelehnten Person deutlich ähnlicher sieht als den eigenen Referenzen.
    static let knownOtherLead = 0.10
    /// Eine Ablehnung allein kann ein Klick daneben sein. Erst mehrere sortieren ein Bild ungesehen aus.
    static let knownOtherVotes = 2

    /// Vergleicht jedes Gesicht mit jeder Referenz und merkt sich je Gesicht die höchste Ähnlichkeit.
    public static func matches(faces: [AnalyzedFace], references: [ReferenceEmbedding]) -> [FaceMatch] {
        faces.enumerated().compactMap { index, face in
            var best: (similarity: Double, id: Int64)?
            for reference in references {
                let similarity = face.embedding.similarity(to: reference.embedding)
                if reference.isLearned, similarity < learnedMinimum { continue }
                // Bei Gleichstand gewinnt die kleinere ID, damit das Ergebnis nicht von der Reihenfolge abhängt.
                if let current = best, (current.similarity, -current.id) >= (similarity, -reference.referenceID) { continue }
                best = (similarity, reference.referenceID)
            }
            return best.map {
                FaceMatch(faceIndex: index, similarity: $0.similarity, referenceID: $0.id, isAssessable: face.isAssessable)
            }
        }
    }

    /// - Parameter rejected: Gesichter, zu denen der Mensch „nicht ich“ gesagt hat.
    public static func score(faces: [AnalyzedFace], references: [ReferenceEmbedding], rejected: [Embedding] = []) -> FaceScore {
        precondition(!references.isEmpty, "Ohne Referenzen gibt es kein Ergebnis")
        var own: [FaceMatch] = [], others: [FaceMatch] = []
        for match in matches(faces: faces, references: references) {
            let limit = max(knownOtherMinimum, match.similarity + knownOtherLead)
            if votes(for: faces[match.faceIndex].embedding, in: rejected, minimum: limit) >= knownOtherVotes { others.append(match) } else { own.append(match) }
        }
        func strongest(_ matches: [FaceMatch]) -> FaceMatch? {
            matches.max { ($0.similarity, -$0.faceIndex) < ($1.similarity, -$1.faceIndex) }
        }
        return FaceScore(strongest: strongest(own), strongestAssessable: strongest(own.filter(\.isAssessable)),
                         knownOther: strongest(others), hasAssessableFaces: faces.contains(where: \.isAssessable),
                         hasUnassessableFaces: faces.contains { !$0.isAssessable })
    }

    static func votes(for face: Embedding, in rejected: [Embedding], minimum: Double) -> Int {
        rejected.count { face.similarity(to: $0) >= minimum }
    }

    public static func classify(faces: [AnalyzedFace], references: [ReferenceEmbedding], thresholds: Thresholds) -> Classification {
        score(faces: faces, references: references).classify(thresholds)
    }
}
