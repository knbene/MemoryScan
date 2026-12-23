import Foundation

public struct JobSnapshot: Sendable, Equatable {
    public var jobID: Int64
    public var kind: JobKind
    public var state: JobState
    /// Pause ist angefordert, begonnene Bilder werden noch fertig.
    public var isWindingDown = false
    public var pauseReason: PauseReason?
    public var counts = JobCounts()
    public var inFlight: [String] = []
    public var startedAt: Date?
    public var activeSeconds = 0.0
    public var currentRate = 0.0
    public var averageRate = 0.0
    public var meanItemSeconds: Double?
    public var remainingSeconds: Double?
    public var samples: [RateSample] = []

    public init(jobID: Int64, kind: JobKind, state: JobState) {
        self.jobID = jobID
        self.kind = kind
        self.state = state
    }

    public var fractionCompleted: Double {
        counts.total > 0 ? Double(counts.processed) / Double(counts.total) : 0
    }

    public var estimatedCompletion: Date? {
        guard state == .running, !isWindingDown else { return nil }
        return remainingSeconds.map { Date.now.addingTimeInterval($0) }
    }
}

/// Führt einen Auftrag aus. Ein Exemplar pro Lauf: Zum Fortsetzen nach Stopp oder Neustart entsteht ein neues.
public actor JobRunner {
    public struct Folders: Sendable {
        public let source: URL
        public let confirmed: URL?
        public let uncertain: URL?

        public init(source: URL, confirmed: URL?, uncertain: URL? = nil) {
            self.source = source
            self.confirmed = confirmed
            self.uncertain = uncertain
        }

        subscript(target: CopyTarget) -> URL? { target == .confirmed ? confirmed : uncertain }
    }

    public nonisolated let jobID: Int64
    public nonisolated let control = RunControl()
    public nonisolated let snapshots: AsyncStream<JobSnapshot>

    private let store: Store
    private let copier: SafeCopier
    private let folders: Folders
    private let loadModels: @Sendable () async throws -> LoadedModels
    private let publish: AsyncStream<JobSnapshot>.Continuation
    private let makeAnalyzer: AnalyzerFactory

    /// Nur ausstehende Kopien nachholen, ohne offene Bilder zu untersuchen.
    private let onlyCopies: Bool
    private var job: Job
    private var state: JobState
    private var counts = JobCounts()
    private var tracker: ProgressTracker
    private var stages: StageSeconds
    private var inFlight: [Int: String] = [:]
    private var liveWorkers = 0
    private var waitingWorkers = 0
    private var failure: JobFailure?

    public init(job: Job, folders: Folders, store: Store, copier: SafeCopier, onlyCopies: Bool = false,
                makeAnalyzer: @escaping AnalyzerFactory = FaceAnalyzer.factory,
                loadModels: @escaping @Sendable () async throws -> LoadedModels) {
        self.makeAnalyzer = makeAnalyzer
        jobID = job.id
        self.onlyCopies = onlyCopies
        self.job = job
        self.folders = folders
        self.store = store
        self.copier = copier
        self.loadModels = loadModels
        state = job.state
        tracker = ProgressTracker(activeSeconds: job.activeSeconds, samples: job.samples)
        stages = job.stageSeconds ?? StageSeconds()
        (snapshots, publish) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    private static func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

    // MARK: Ablauf

    /// Läuft bis zum Ende, zum Stopp oder zu einem Fehler. Abgeschlossene Bilder sind zu jedem Zeitpunkt gespeichert.
    @discardableResult
    public func run() async -> JobState {
        let ticker = Task { await self.tick() }
        do {
            try await perform()
        } catch let error as JobAbort {
            failure = error.failure
        } catch {
            failure = .database
        }
        ticker.cancel()
        tracker.pause(at: Self.now())
        await finish()
        publishSnapshot()
        publish.finish()
        return state
    }

    private struct JobAbort: Error { let failure: JobFailure }

    private func perform() async throws {
        let configuration = job.configuration
        let references = try await store.jobReferences(jobID)
        if references.isEmpty, configuration.kind != .benchmark { throw JobAbort(failure: .noReferences) }
        guard Self.isReachable(folders.source) else { throw JobAbort(failure: .sourceUnavailable) }
        for destination in [folders.confirmed, folders.uncertain].compactMap(\.self) {
            do {
                try FolderRelation.check(source: folders.source, destination: destination)
            } catch FolderConflict.missing {
                throw JobAbort(failure: .destinationUnavailable)
            } catch {
                throw JobAbort(failure: .folderConflict)
            }
        }
        if onlyCopies {
            try await change(to: .running)
            counts = try await store.counts(jobID)
            liveWorkers = 1
            return try await finishPendingCopies()
        }
        guard let models = try? await loadModels() else { throw JobAbort(failure: .modelsUnavailable) }
        // Embeddings verschiedener Modellversionen sind nicht vergleichbar.
        guard models.key == job.modelKey else { throw JobAbort(failure: .modelChanged) }

        if !job.scanCompleted {
            try await change(to: .scanning)
            try await scan()
            if control.isStopped { return }
        }
        try await change(to: .running)
        counts = try await store.counts(jobID)
        guard counts.total > 0 else { throw JobAbort(failure: .noImages) }

        let workerCount = max(1, min(configuration.workers, WorkerLimits.maximum, max(1, counts.pending)))
        let context = AnalysisWorker.Context(
            modelKey: models.key, profile: configuration.profile, thresholds: configuration.thresholds,
            references: references, dateRange: configuration.dateRange, usesCache: configuration.kind != .benchmark,
            copyTargets: Set([folders.confirmed == nil ? nil : .confirmed, folders.uncertain == nil ? nil : .uncertain].compactMap(\.self)))
        var workers: [AnalysisWorker] = []
        do {
            for index in 0..<workerCount { workers.append(try AnalysisWorker(index: index, models: models, store: store, makeAnalyzer: makeAnalyzer)) }
        } catch {
            throw JobAbort(failure: .modelsUnavailable)
        }

        tracker.resume(at: Self.now())
        await store.resetClaims(jobID)
        liveWorkers = 1
        try await finishPendingCopies()
        liveWorkers = workers.count
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, worker) in workers.enumerated() {
                group.addTask { try await self.drain(worker, index: index, context: context) }
            }
            do {
                try await group.waitForAll()
            } catch {
                // Bei einem Datenbankfehler hören alle Worker nach ihrem aktuellen Bild auf.
                control.stop()
                throw error
            }
        }
    }

    private func scan() async throws {
        let configuration = job.configuration
        let (source, control) = (folders.source, control)
        let result = await Self.scan(source, configuration, control)
        guard let result else { return }
        if result.files.isEmpty, result.unreadableFolders.contains("/") || !Self.isReachable(source) {
            throw JobAbort(failure: .sourceUnavailable)
        }
        let files = configuration.sampleSize.map { FolderScanner.sample(result.files, count: $0, seed: UInt64(bitPattern: jobID)) } ?? result.files
        try await store.saveScan(jobID, files: files, sourceImageCount: result.files.count,
                                 ignored: result.ignoredFiles, unreadable: result.unreadableFolders)
    }

    @concurrent
    private static func scan(_ source: URL, _ configuration: JobConfiguration, _ control: RunControl) async -> ScanResult? {
        FolderScanner.scan(source, recursive: configuration.recursive, formats: configuration.formats) { control.isStopped }
    }

    // MARK: Worker

    private func drain(_ worker: AnalysisWorker, index: Int, context: AnalysisWorker.Context) async throws {
        defer { inFlight[index] = nil }
        while await proceed(), let item = try await store.claimNext(jobID) {
            inFlight[index] = item.relativePath
            guard let result = try await analyze(item, worker, context) else { break }
            try await store.complete(item.id, with: result)
            tracker.recordCompletion(at: Self.now(), duration: result.processingSeconds)
            counts[result.outcome] += 1
            if let target = result.copyTarget, let sha256 = result.sha256 {
                counts.copyPending += 1
                try await copy(item, sha256: sha256, target: target)
            }
            inFlight[index] = nil
        }
        liveWorkers -= 1
        // Der letzte arbeitende Worker ist fertig, während alle übrigen schon auf das Pausenende warten.
        if liveWorkers > 0, waitingWorkers >= liveWorkers { await enterPause() }
    }

    /// Gibt `nil` zurück, wenn gestoppt wurde, bevor ein Ergebnis vorlag. Das Bild bleibt dann offen.
    private func analyze(_ item: JobItem, _ worker: AnalysisWorker, _ context: AnalysisWorker.Context) async throws -> ItemResult? {
        let url = folders.source.appending(path: item.relativePath, directoryHint: .notDirectory)
        while true {
            do {
                let (result, stages) = try await worker.process(url, context: context)
                // Lesefehler auf einem abgezogenen Laufwerk sind kein Fehler des Bildes.
                if result.outcome == .failed, result.sha256 == nil, !Self.isReachable(folders.source) {
                    control.pause(.sourceUnavailable)
                } else {
                    self.stages += stages
                    return result
                }
            } catch AnalysisWorker.ReadError.missing {
                if Self.isReachable(folders.source) { return ItemResult(outcome: .failed, issue: .fileMissing) }
                control.pause(.sourceUnavailable)
            }
            guard await proceed() else { return nil }
        }
    }

    /// Wartet während einer Pause. Die Uhr steht, sobald alle Worker warten.
    private func proceed() async -> Bool {
        guard control.pauseReason != nil else { return !control.isStopped }
        waitingWorkers += 1
        if waitingWorkers >= liveWorkers { await enterPause() }
        let shouldContinue = await control.checkpoint()
        waitingWorkers -= 1
        if state == .paused, shouldContinue { await leavePause() }
        return shouldContinue
    }

    private func enterPause() async {
        guard state == .running else { return }
        tracker.pause(at: Self.now())
        try? await change(to: .paused)
        await saveProgress()
        publishSnapshot()
    }

    private func leavePause() async {
        guard state == .paused else { return }
        state = .running
        if !onlyCopies { tracker.resume(at: Self.now()) }
        try? await store.transition(jobID, to: .running)
    }

    // MARK: Kopieren

    private func finishPendingCopies() async throws {
        for item in try await store.pendingCopies(jobID) {
            guard await proceed() else { return }
            guard let sha256 = item.sha256, let target = item.copyTarget else { continue }
            try await copy(item, sha256: sha256, target: target)
        }
    }

    private func copy(_ item: JobItem, sha256: String, target: CopyTarget) async throws {
        guard let root = folders[target] else { return }
        let source = folders.source.appending(path: item.relativePath, directoryHint: .notDirectory)
        while true {
            do {
                let outcome = try await copier.copy(source, sha256: sha256, relativePath: item.relativePath, to: root,
                                                    policy: job.configuration.collisionPolicy, token: "\(jobID)-\(item.id)")
                let (copyState, path) = Self.describe(outcome)
                try await store.setCopy(item.id, state: copyState, path: path)
                counts.copyPending -= 1
                if copyState.isInDestination { counts.copied += 1 } else { counts.copyFailed += 1 }
                return
            } catch let error as CopyError {
                switch error {
                case .insufficientSpace: control.pause(.diskFull)
                case .destinationUnavailable: control.pause(.destinationUnavailable)
                case .sourceUnavailable where !Self.isReachable(folders.source): control.pause(.sourceUnavailable)
                case .io where !Self.isReachable(root): control.pause(.destinationUnavailable)
                default:
                    try await store.setCopy(item.id, state: .failed, path: nil)
                    counts.copyPending -= 1
                    counts.copyFailed += 1
                    return
                }
            }
            // Kopierauftrag bleibt gespeichert und wird nach Pause oder Neustart nachgeholt.
            guard await proceed() else { return }
        }
    }

    static func describe(_ outcome: CopyOutcome) -> (CopyState, String) {
        switch outcome {
        case .copied(let path): (.copied, path)
        case .alreadyPresent(let path): (.alreadyPresent, path)
        case .skipped(let path): (.skippedCollision, path)
        }
    }

    // MARK: Zustand

    private func change(to next: JobState) async throws {
        guard state != next else { return }
        try await store.transition(jobID, to: next)
        state = next
        if job.startedAt == nil { job.startedAt = .now }
        publishSnapshot()
    }

    private func finish() async {
        await saveProgress()
        counts = (try? await store.counts(jobID)) ?? counts
        let final: JobState = if failure != nil {
            .failed
        } else if counts.pending == 0, counts.copyPending == 0, counts.total > 0 {
            .completed
        } else {
            .stopped
        }
        // Ein sofort gescheiterter Start ändert zuerst den Zustand, damit der Übergang erlaubt ist.
        if state == .stopped || state == .failed || state == .completed { try? await store.transition(jobID, to: .running) }
        try? await store.transition(jobID, to: final, failure: failure)
        state = final
    }

    private func saveProgress() async {
        try? await store.saveProgress(jobID, activeSeconds: tracker.activeSeconds(at: Self.now()), samples: tracker.samples, stages: stages)
    }

    private func tick() async {
        var ticks = 0
        while !Task.isCancelled {
            tracker.sampleIfNeeded(at: Self.now())
            publishSnapshot()
            ticks += 1
            if ticks.isMultiple(of: 12), state == .running { await saveProgress() }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    private func publishSnapshot() {
        let now = Self.now()
        var snapshot = JobSnapshot(jobID: jobID, kind: job.configuration.kind, state: state)
        snapshot.pauseReason = control.pauseReason
        snapshot.isWindingDown = state == .running && (control.pauseReason != nil || control.isStopped)
        snapshot.counts = counts
        snapshot.inFlight = inFlight.sorted { $0.key < $1.key }.map(\.value)
        snapshot.startedAt = job.startedAt
        snapshot.activeSeconds = tracker.activeSeconds(at: now)
        snapshot.currentRate = state == .running ? tracker.currentRate(at: now) : 0
        snapshot.averageRate = tracker.averageRate(processed: counts.processed, at: now)
        snapshot.meanItemSeconds = tracker.meanItemSeconds
        snapshot.remainingSeconds = tracker.remainingSeconds(pending: counts.pending, at: now)
        snapshot.samples = tracker.samples
        publish.yield(snapshot)
    }

    private static func isReachable(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path(percentEncoded: false), &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && access(url.path(percentEncoded: false), R_OK) == 0
    }
}
