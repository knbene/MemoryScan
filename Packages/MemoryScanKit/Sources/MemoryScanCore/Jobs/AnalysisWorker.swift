import Foundation

/// Bearbeitet ein Bild nach dem anderen mit einer eigenen OpenCV-Instanz auf einer eigenen Queue.
actor AnalysisWorker {
    struct Context: Sendable {
        let modelKey: String
        let profile: AnalysisProfile
        let thresholds: Thresholds
        let references: [ReferenceEmbedding]
        let dateRange: DateRange?
        let usesCache: Bool
        /// Ordner, für die ein Kopierziel eingerichtet ist.
        let copyTargets: Set<CopyTarget>
    }

    enum ReadError: Error { case missing, denied, unreadable, changed }

    private let queue: DispatchSerialQueue
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let analyzer: any FaceAnalyzing
    private let store: Store

    init(index: Int, models: LoadedModels, store: Store, makeAnalyzer: AnalyzerFactory) throws(AnalyzerError) {
        queue = DispatchSerialQueue(label: "MemoryScan.Worker.\(index)", qos: .userInitiated)
        analyzer = try makeAnalyzer(models)
        self.store = store
    }

    /// Wirft nur bei Datenbankfehlern oder wenn die Datei fehlt. Alles andere wird zum Ergebnis dieses Bildes.
    func process(_ url: URL, context: Context) async throws -> (result: ItemResult, stages: StageSeconds) {
        let clock = SuspendingClock()
        let start = clock.now
        var stages = StageSeconds()

        func finish(_ result: ItemResult) -> (ItemResult, StageSeconds) {
            var result = result
            result.processingSeconds = (clock.now - start) / .seconds(1)
            return (result, stages)
        }

        let data: Data
        do {
            data = try Self.read(url)
        } catch ReadError.missing {
            throw ReadError.missing
        } catch {
            let issue: ItemIssue = switch error { case .denied: .permissionDenied; case .changed: .changedDuringRead; default: .unreadable }
            return finish(ItemResult(outcome: .failed, issue: issue))
        }
        let sha256 = FileHash.sha256(data)
        stages.read = (clock.now - start) / .seconds(1)

        var result = ItemResult(outcome: .failed)
        result.sha256 = sha256
        do {
            let decoder = try ImageDecoder(data: data)
            result.capturedAt = decoder.metadata.capturedAt
            if let range = context.dateRange, !range.contains(result.capturedAt) {
                (result.outcome, result.issue) = (.skipped, .outsideDateRange)
                return finish(result)
            }

            let faces: [AnalyzedFace]
            if context.usesCache, let cached = try await store.cachedFaces(sha256: sha256, modelKey: context.modelKey, profile: context.profile) {
                faces = cached
            } else {
                let decodeStart = clock.now
                let (analyzed, timing) = try autoreleasepool {
                    let image = try decoder.decode(maximumSize: context.profile.maximumDecodeSize)
                    stages.decode = (clock.now - decodeStart) / .seconds(1)
                    return try analyzer.analyze(image, profile: context.profile)
                }
                stages.detection = timing.detection / .seconds(1)
                stages.embedding = timing.embedding / .seconds(1)
                faces = analyzed
                try await store.cacheFaces(faces, sha256: sha256, modelKey: context.modelKey, profile: context.profile)
            }
            Self.apply(faces, context, to: &result)
        } catch let error as ImageError {
            result.issue = switch error {
            case .empty: .empty
            case .notAnImage: .notAnImage
            case .truncated: .truncated
            case .tooLarge: .tooLarge
            case .decodingFailed: .decodingFailed
            }
        } catch is AnalyzerError {
            result.issue = .inferenceFailed
        }
        return finish(result)
    }

    private static func apply(_ faces: [AnalyzedFace], _ context: Context, to result: inout ItemResult) {
        result.faceCount = faces.count
        guard !context.references.isEmpty else {
            // Nur beim Benchmark ohne Referenzen: Es gibt nichts zu vergleichen.
            result.outcome = faces.isEmpty ? .noFace : .noMatch
            return
        }
        let classification = Classifier.classify(faces: faces, references: context.references, thresholds: context.thresholds)
        result.outcome = classification.outcome
        result.best = classification.best
        result.hasUnassessableFaces = classification.hasUnassessableFaces
        let target: CopyTarget? = switch classification.outcome {
        case .match: .confirmed
        case .uncertain: .uncertain
        default: nil
        }
        result.copyTarget = target.flatMap { context.copyTargets.contains($0) ? $0 : nil }
    }

    /// Liest die Datei vollständig und stellt sicher, dass sie sich dabei nicht verändert hat.
    static func read(_ url: URL) throws(ReadError) -> Data {
        func fingerprint() -> (Int64, Int, Int)? {
            var info = stat()
            guard stat(url.path(percentEncoded: false), &info) == 0 else { return nil }
            return (Int64(info.st_size), info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
        }
        guard let before = fingerprint() else { throw errno == EACCES || errno == EPERM ? .denied : .missing }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw .denied
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            throw .missing
        } catch {
            throw .unreadable
        }
        guard let after = fingerprint(), before == after, Int64(data.count) == after.0 else { throw .changed }
        return data
    }
}
