import Foundation

/// Ein bestätigtes Gesicht, das als weitere Referenz taugt.
public struct LearnableFace: Sendable, Equatable, Identifiable {
    public let item: JobItem
    public let faces: [AnalyzedFace]
    public let faceIndex: Int
    public var id: Int64 { item.id }
    public var face: AnalyzedFace { faces[faceIndex] }
}

public struct LearningProposal: Sendable, Equatable {
    /// So viele bestätigte Bilder teilen sich dieselbe vermutete Referenz.
    public let confirmations: Int
    public let faces: [LearnableFace]
}

/// Vergleichswerte aller Bilder eines Auftrags, um Schwellen ohne Wartezeit auszuprobieren.
public struct JobScores: Sendable {
    public struct Entry: Sendable, Identifiable {
        public let item: JobItem
        public let faces: [AnalyzedFace]
        public let score: FaceScore
        public var id: Int64 { item.id }
        public var similarity: Double? { score.strongest?.similarity }
    }

    /// Der gespeicherte Stand vor jeder Änderung.
    public let current: JobCounts
    /// Bilder, deren Ergebnis sich mit den Schwellen ändert, nach Ähnlichkeit absteigend.
    public let open: [Entry]
    /// Alles, was feststeht: beurteilte, schon kopierte, übersprungene und fehlerhafte Bilder.
    public let settled: JobCounts
    public let similarities: [Double]
    /// Ähnlichkeit der vom Menschen bestätigten Bilder.
    public let confirmed: [Double]

    public func counts(_ thresholds: Thresholds) -> JobCounts {
        var counts = settled
        for entry in open { counts[entry.score.classify(thresholds).outcome] += 1 }
        return counts
    }

    /// Bisher unsichere Bilder, die nur schon abgelehnte Personen zeigen.
    public func knownOthers(_ thresholds: Thresholds) -> Int {
        open.count { $0.item.outcome == .uncertain && $0.score.classify(thresholds).issue == .knownOther }
    }

    /// Die Bilder, die gerade noch oberhalb einer Grenze liegen.
    public func justAbove(_ limit: Double, count: Int) -> [Entry] {
        Array(open.filter { ($0.similarity ?? -1) >= limit }.suffix(count).reversed())
    }
}

public struct RematchSummary: Sendable, Equatable {
    public let before: JobCounts
    public let after: JobCounts
    /// Bilder, die eine schon abgelehnte Person zeigen und deshalb nicht mehr vorgelegt werden.
    public let knownOthers: Int
    /// Kopien, die jetzt ausstehen.
    public let queuedCopies: Int

    public var newMatches: Int { max(0, after.match - before.match) }
}

public enum RematchError: Error, Sendable, Equatable {
    case modelChanged, noReferences
    /// Die gespeicherten Gesichtsdaten wurden gelöscht.
    case noFaceData
}

/// Ordnet die Bilder eines Auftrags neu ein, mit weiteren Referenzen oder anderen Schwellen.
///
/// Verglichen werden die bei der Analyse gespeicherten Gesichter, die Fotos selbst werden nicht noch einmal untersucht.
/// Entscheidungen des Menschen und schon kopierte Bilder bleiben unverändert.
public struct RematchService: Sendable {
    /// So viele Bestätigungen mit derselben vermuteten Referenz lösen einen Vorschlag aus.
    public static let minimumConfirmations = 3
    /// Mehr Gesichter überblickt man vor dem Zustimmen nicht.
    static let maximumFaces = 12
    /// Fast gleiche Aufnahmen bringen nichts Neues.
    static let redundant = 0.80
    /// So deutlich muss sich das vermutete Gesicht auf Gruppenbildern von den übrigen abheben.
    static let clearLead = 0.10
    private static let batch = 500

    private let store: Store

    public init(store: Store) { self.store = store }

    // MARK: Dazulernen

    /// Schlägt bestätigte Gesichter als Referenzen vor. `nil`, solange es dafür zu wenige Bestätigungen gibt.
    @concurrent
    public func proposal(_ jobID: Int64, minimum: Int = minimumConfirmations) async throws -> LearningProposal? {
        let confirmations = try await store.confirmationsPerReference(jobID)
        guard confirmations >= minimum, let job = try await store.job(jobID) else { return nil }
        let references = try await store.jobReferences(jobID)
        let rejected = try await rejectedFaces(job, references: references)
        let fresh = try await store.unlearnedConfirmations(jobID)
        let known = try await store.referenceHashes()

        let candidates = try await store.judgedItems(job, .confirmed).compactMap { item, data -> LearnableFace? in
            guard fresh.contains(item.id), let sha256 = item.sha256, !known.contains(sha256),
                  let faces = Self.decode(data), let index = item.bestFaceIndex, faces.indices.contains(index) else { return nil }
            let candidate = LearnableFace(item: item, faces: faces, faceIndex: index)
            return Self.isClear(candidate, references: references, rejected: rejected) ? candidate : nil
        }
        var chosen: [LearnableFace] = []
        let largestFirst = candidates.sorted { ($0.face.pixelSize, $1.id) > ($1.face.pixelSize, $0.id) }
        for candidate in largestFirst where chosen.count < Self.maximumFaces {
            let embedding = candidate.face.embedding
            let isRedundant = references.contains { $0.embedding.similarity(to: embedding) >= Self.redundant }
                || chosen.contains { $0.face.embedding.similarity(to: embedding) >= Self.redundant }
            if !isRedundant { chosen.append(candidate) }
        }
        return chosen.isEmpty ? nil : LearningProposal(confirmations: confirmations, faces: chosen)
    }

    /// Eine falsche Referenz verdirbt alle weiteren Ergebnisse. Deshalb zählen nur Gesichter in guter Qualität,
    /// bei denen außer Zweifel steht, wen die Bestätigung meint.
    static func isClear(_ candidate: LearnableFace, references: [ReferenceEmbedding], rejected: [Embedding]) -> Bool {
        guard ReferenceQuality.issues(candidate.face).allSatisfy({ $0 == .faceSmall }) else { return false }
        let embedding = candidate.face.embedding
        guard Classifier.votes(for: embedding, in: rejected, minimum: Classifier.knownOtherMinimum) < Classifier.knownOtherVotes else { return false }
        guard candidate.faces.count > 1, !references.isEmpty else { return true }
        let scores = candidate.faces.map { face in references.map { $0.embedding.similarity(to: face.embedding) }.max() ?? -1 }
        let runnerUp = scores.enumerated().filter { $0.offset != candidate.faceIndex }.map(\.element).max() ?? -1
        return scores[candidate.faceIndex] >= runnerUp + clearLead
    }

    /// Die bisherigen Bestätigungen lösen keinen weiteren Vorschlag mehr aus.
    public func markLearned(_ jobID: Int64) async throws { try await store.markLearned(jobID) }

    // MARK: Neu einordnen

    /// Berechnet die Vergleichswerte aller offenen Bilder mit den Referenzen des Auftrags.
    @concurrent
    public func scores(_ jobID: Int64) async throws -> JobScores {
        guard let job = try await store.job(jobID) else { throw RematchError.noFaceData }
        return try await scores(job, references: try await store.jobReferences(jobID))
    }

    @concurrent
    private func scores(_ job: Job, references: [ReferenceEmbedding]) async throws -> JobScores {
        guard !references.isEmpty else { throw RematchError.noReferences }
        let rejected = try await rejectedFaces(job, references: references)
        let current = try await store.counts(job.id)
        var settled = current
        var open: [JobScores.Entry] = []
        var cursor: Int64 = 0, isMissing = false
        while true {
            let rows = try await store.openItems(job, after: cursor, limit: Self.batch)
            guard let last = rows.last else { break }
            cursor = last.item.id
            for (item, data) in rows {
                // Ohne gespeicherte Gesichter bleibt das Bild, wie es ist.
                guard let faces = data.flatMap(Self.decode), let outcome = item.outcome else { isMissing = true; continue }
                open.append(.init(item: item, faces: faces, score: Classifier.score(faces: faces, references: references, rejected: rejected)))
                settled[outcome] -= 1
            }
        }
        guard !open.isEmpty || !isMissing else { throw RematchError.noFaceData }
        open.sort { ($0.similarity ?? -1, $1.id) > ($1.similarity ?? -1, $0.id) }
        let similarities = try await store.similarities(job.id)
        return JobScores(current: current, open: open, settled: settled, similarities: similarities.map(\.similarity),
                         confirmed: similarities.filter { $0.review == .confirmed }.map(\.similarity))
    }

    /// - Parameters:
    ///   - references: Neue Referenzen, `nil` behält die des Auftrags.
    ///   - thresholds: Neue Schwellen, `nil` behält die des Auftrags.
    @concurrent
    public func apply(_ jobID: Int64, references: [ReferenceEmbedding]? = nil, modelKey: String? = nil,
                      sensitivity: Sensitivity? = nil, thresholds: Thresholds? = nil) async throws -> RematchSummary {
        guard let job = try await store.job(jobID) else { throw RematchError.noFaceData }
        // Vergleichswerte verschiedener Modellversionen passen nicht zusammen.
        if let modelKey, modelKey != job.modelKey { throw RematchError.modelChanged }
        var configuration = job.configuration
        if let thresholds { configuration.thresholds = thresholds }
        if let sensitivity { configuration.sensitivity = sensitivity }
        let used: [ReferenceEmbedding] = if let references { references } else { try await store.jobReferences(jobID) }

        let before = try await store.counts(jobID)
        let scores = try await scores(job, references: used)
        var changes: [RematchChange] = [], knownOthers = 0, queued = 0
        for entry in scores.open {
            let result = entry.score.classify(configuration.thresholds)
            let copy = Self.copyChange(entry.item, result.outcome, configuration)
            if result.issue == .knownOther, entry.item.outcome == .uncertain { knownOthers += 1 }
            if case .queue = copy { queued += 1 }
            let isUnchanged = copy == .keep && result.outcome == entry.item.outcome && result.issue == entry.item.issue
                && result.best?.similarity == entry.item.similarity && result.best?.referenceID == entry.item.bestReferenceID
                && result.best?.faceIndex == entry.item.bestFaceIndex
            if !isUnchanged { changes.append(.init(itemID: entry.id, result: result, copy: copy)) }
        }
        try await store.saveRematch(job, configuration: configuration, references: used, changes: changes)
        return RematchSummary(before: before, after: try await store.counts(jobID), knownOthers: knownOthers, queuedCopies: queued)
    }

    static func copyChange(_ item: JobItem, _ outcome: Outcome, _ configuration: JobConfiguration) -> RematchChange.Copy {
        let target = CopyTarget(outcome).flatMap { target in
            (target == .confirmed ? configuration.destinationPath : configuration.uncertainPath) == nil ? nil : target
        }
        guard let target else { return [.pending, .failed, .skippedCollision].contains(item.copyState) ? .cancel : .keep }
        return item.copyTarget == target && item.copyState != .none ? .keep : .queue(target)
    }

    /// Abgelehnte Gesichter. Sieht eines den Referenzen sehr ähnlich, war die Ablehnung wohl ein Versehen und zählt nicht.
    private func rejectedFaces(_ job: Job, references: [ReferenceEmbedding]) async throws -> [Embedding] {
        try await store.judgedItems(job, .rejected).compactMap { item, data in
            guard let faces = Self.decode(data), let index = item.bestFaceIndex, faces.indices.contains(index),
                  faces[index].isAssessable else { return nil }
            let embedding = faces[index].embedding
            return references.contains { $0.embedding.similarity(to: embedding) >= Classifier.knownOtherMinimum } ? nil : embedding
        }
    }

    private static func decode(_ data: Data) -> [AnalyzedFace]? { try? PropertyListDecoder().decode([AnalyzedFace].self, from: data) }
}
