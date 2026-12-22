import Foundation

/// Ein vom Menschen beurteiltes Testbild.
public struct CalibrationSample: Sendable, Equatable {
    public let similarity: Double?
    public let isPerson: Bool

    public init(similarity: Double?, isPerson: Bool) {
        self.similarity = similarity
        self.isPerson = isPerson
    }
}

public struct CalibrationReport: Sendable, Equatable {
    public let positives: Int
    public let negatives: Int
    /// Bilder mit der Person, in denen kein vergleichbares Gesicht gefunden wurde. Kein Schwellwert kann sie retten.
    public let positivesWithoutScore: Int
    public let current: Rates
    public let suggestion: Suggestion?

    public struct Rates: Sendable, Equatable {
        public let correctMatches: Int
        public let falseMatches: Int
        public let toReview: Int
        public let missed: Int
    }

    public struct Suggestion: Sendable, Equatable {
        public let thresholds: Thresholds
        public let expected: Rates
        /// Bilder mit und ohne Person überlappen sich so weit, dass einzelne Fotos trotzdem verloren gehen.
        public let losesPositives: Bool
    }
}

public enum CalibrationAdvisor {
    /// Darunter wäre ein Vorschlag Zufall.
    public static let minimumPerClass = 5
    static let safetyMargin = 0.03
    /// Tiefer geht der Vorschlag nie. Wenige Testbilder zeigen nicht, wie ähnlich andere Menschen im Gesamtbestand sind.
    static let lowestMatch = 0.40
    /// Knappe Fälle sollen immer beim Menschen landen, auch wenn der Testlauf keine enthielt.
    static let reviewZone = 0.10

    public static func rates(_ samples: [CalibrationSample], thresholds: Thresholds) -> CalibrationReport.Rates {
        var correct = 0, wrong = 0, review = 0, missed = 0
        for sample in samples {
            let score = sample.similarity ?? -1
            switch (score >= thresholds.match, score >= thresholds.uncertain, sample.isPerson) {
            case (true, _, true): correct += 1
            case (true, _, false): wrong += 1
            case (false, true, _): review += 1
            case (false, false, true): missed += 1
            case (false, false, false): break
            }
        }
        return .init(correctMatches: correct, falseMatches: wrong, toReview: review, missed: missed)
    }

    /// Trefferschwelle: knapp über dem ähnlichsten Fremden, damit nichts Falsches automatisch kopiert wird.
    /// Prüfschwelle: knapp unter dem unähnlichsten eigenen Bild, mindestens aber eine Prüfzone unter der Trefferschwelle.
    public static func evaluate(_ samples: [CalibrationSample], current: Thresholds) -> CalibrationReport {
        let positives = samples.filter(\.isPerson)
        let negatives = samples.filter { !$0.isPerson }
        let positiveScores = positives.compactMap(\.similarity).sorted()
        let negativeScores = negatives.compactMap(\.similarity).sorted()

        var suggestion: CalibrationReport.Suggestion?
        if positiveScores.count >= minimumPerClass, negativeScores.count >= minimumPerClass,
           let lowestPositive = positiveScores.first, let highestNegative = negativeScores.last {
            let match = max(highestNegative + safetyMargin, lowestMatch)
            let uncertain = max(min(lowestPositive - safetyMargin, match - reviewZone), 0.20)
            let thresholds = Thresholds(match: match, uncertain: uncertain)
            let expected = rates(samples, thresholds: thresholds)
            suggestion = .init(thresholds: thresholds, expected: expected,
                               losesPositives: expected.missed > positives.count - positiveScores.count)
        }
        return CalibrationReport(
            positives: positives.count, negatives: negatives.count,
            positivesWithoutScore: positives.count - positiveScores.count,
            current: rates(samples, thresholds: current), suggestion: suggestion)
    }
}
