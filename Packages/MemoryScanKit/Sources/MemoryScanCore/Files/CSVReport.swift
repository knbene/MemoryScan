import Foundation

/// Schreibt einen Bericht nach RFC 4180 mit Semikolon und BOM, damit Numbers und ein deutsches Excel ihn direkt öffnen.
public enum CSVReport {
    public struct Labels: Sendable {
        public let header: [String]
        public let outcome: @Sendable (Outcome) -> String
        public let review: @Sendable (ReviewDecision) -> String
        public let copy: @Sendable (CopyState) -> String
        public let issue: @Sendable (ItemIssue) -> String

        public init(header: [String], outcome: @escaping @Sendable (Outcome) -> String,
                    review: @escaping @Sendable (ReviewDecision) -> String,
                    copy: @escaping @Sendable (CopyState) -> String, issue: @escaping @Sendable (ItemIssue) -> String) {
            precondition(header.count == 12)
            self.header = header
            self.outcome = outcome
            self.review = review
            self.copy = copy
            self.issue = issue
        }
    }

    public static func write(jobID: Int64, store: Store, to url: URL, labels: Labels) async throws {
        var text = "\u{FEFF}" + line(labels.header)
        let dates = Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateTimeSeparator(.space)
            .time(includingFractionalSeconds: false)
        var offset = 0
        while true {
            let items = try await store.items(jobID, filter: .all, sort: .path, limit: 1000, offset: offset)
            for item in items {
                text += line([
                    item.relativePath,
                    item.effectiveOutcome.map(labels.outcome) ?? "",
                    item.outcome.map(labels.outcome) ?? "",
                    labels.review(item.review),
                    decimal(item.similarity, digits: 4),
                    String(item.faceCount),
                    item.capturedAt?.formatted(dates) ?? "",
                    labels.copy(item.copyState),
                    item.copyPath ?? "",
                    item.issue.map(labels.issue) ?? "",
                    decimal(item.processingSeconds.map { $0 * 1000 }, digits: 0),
                    item.sha256 ?? "",
                ])
            }
            if items.count < 1000 { break }
            offset += items.count
        }
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    private static func decimal(_ value: Double?, digits: Int) -> String {
        value.map { String(format: "%.\(digits)f", locale: Locale(identifier: "de_DE"), $0) } ?? ""
    }

    static func line(_ fields: [String]) -> String {
        fields.map(escape).joined(separator: ";") + "\r\n"
    }

    static func escape(_ field: String) -> String {
        guard field.contains(where: { ";\"\r\n".contains($0) || $0 == "\r\n" }) else { return field }
        return "\"" + field.replacing("\"", with: "\"\"") + "\""
    }
}
