import Foundation

/// Setzt manuelle Entscheidungen um. Ändert nie die Referenzbilder.
public struct ReviewService: Sendable {
    private let store: Store
    private let copier: SafeCopier

    public init(store: Store, copier: SafeCopier) {
        self.store = store
        self.copier = copier
    }

    public enum Effect: Sendable, Equatable {
        case saved
        case copied
        /// Entscheidung gespeichert, Kopieren steht noch aus oder schlug fehl.
        case copyFailed(CopyError)
        case copySkipped
        case withdrawn
        /// Die Kopie wurde verändert oder ist verschwunden und bleibt deshalb unangetastet.
        case withdrawalRefused
    }

    /// - Parameter withdrawCopy: Eine von der App angelegte Kopie beim Ablehnen in den Papierkorb legen.
    public func decide(_ decision: ReviewDecision, itemID: Int64, folders: JobRunner.Folders?, withdrawCopy: Bool = false) async throws -> Effect {
        guard let item = try await store.item(itemID), let job = try await store.job(item.jobID), item.outcome != nil else { return .saved }
        let isInTarget = item.copyState.isInDestination && item.copyTarget == .confirmed
        let needsCopy = decision == .confirmed && !isInTarget && job.configuration.kind == .analysis
            && job.configuration.destinationPath != nil && item.sha256 != nil
        try await store.setReview(itemID, decision, queueCopy: needsCopy)

        if needsCopy, let sha256 = item.sha256 {
            guard let folders, let root = folders.confirmed else { return .copyFailed(.destinationUnavailable) }
            do {
                let source = folders.source.appending(path: item.relativePath, directoryHint: .notDirectory)
                let outcome = try await copier.copy(source, sha256: sha256, relativePath: item.relativePath, to: root,
                                                    policy: job.configuration.collisionPolicy, token: "\(item.jobID)-\(item.id)")
                let (state, path) = JobRunner.describe(outcome)
                try await store.setCopy(itemID, state: state, path: path)
                return state == .skippedCollision ? .copySkipped : .copied
            } catch let error as CopyError {
                try await store.setCopy(itemID, state: .failed, path: nil)
                return .copyFailed(error)
            }
        }
        // Nur selbst angelegte Kopien zurücknehmen. Bereits vorhandene Dateien gehören nicht der App.
        if decision != .confirmed, withdrawCopy, item.copyState == .copied, let path = item.copyPath, let sha256 = item.sha256,
           let target = item.copyTarget, let root = folders?[target] {
            guard await copier.withdraw(relativePath: path, sha256: sha256, from: root) else { return .withdrawalRefused }
            try await store.setCopy(itemID, state: .withdrawn, path: nil)
            return .withdrawn
        }
        return .saved
    }
}

public struct BenchmarkResult: Sendable, Equatable {
    public let images: Int
    public let activeSeconds: Double
    public let imagesPerSecond: Double
    public let meanStages: StageSeconds
    public let workers: Int
    public let sourceImageCount: Int
    /// Hochrechnung auf den gesamten Quellordner.
    public let projectedSeconds: Double

    public init?(job: Job, counts: JobCounts) {
        guard job.configuration.kind == .benchmark, job.state == .completed, counts.processed > 0, job.activeSeconds > 0 else { return nil }
        images = counts.processed
        activeSeconds = job.activeSeconds
        imagesPerSecond = Double(counts.processed) / job.activeSeconds
        let stages = job.stageSeconds ?? StageSeconds()
        let count = Double(counts.processed)
        meanStages = StageSeconds(read: stages.read / count, decode: stages.decode / count,
                                  detection: stages.detection / count, embedding: stages.embedding / count)
        workers = job.configuration.workers
        sourceImageCount = job.sourceImageCount
        projectedSeconds = Double(job.sourceImageCount) / imagesPerSecond
    }
}
