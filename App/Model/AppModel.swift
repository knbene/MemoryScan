import AppKit
import MemoryScanCore
import OSLog
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable {
    case overview, references, results, models, history, settings
    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .overview: "Übersicht"
        case .references: "Referenzbilder"
        case .results: "Ergebnisse"
        case .models: "KI-Modelle"
        case .history: "Verlauf"
        case .settings: "Einstellungen"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .references: "person.crop.rectangle.stack"
        case .results: "photo.on.rectangle.angled"
        case .models: "cpu"
        case .history: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }
}

/// Was vor einer Analyse noch fehlt, und wo man es behebt.
enum StartRequirement: Identifiable, Equatable {
    case models, references, source, destination, conflict(FolderConflict)

    var id: String { text }

    var text: String {
        switch self {
        case .models: String(localized: "KI-Modelle installieren")
        case .references: String(localized: "Mindestens ein verwendbares Referenzbild hinzufügen")
        case .source: String(localized: "Quellordner wählen")
        case .destination: String(localized: "Zielordner wählen")
        case .conflict(let conflict): conflict.text
        }
    }

    var section: SidebarSection? {
        switch self {
        case .models: .models
        case .references: .references
        default: nil
        }
    }
}

nonisolated struct Services: Sendable {
    let store: Store
    let models: ModelStore
    let references: ReferenceLibrary
    let copier: SafeCopier
    let review: ReviewService
    let rematch: RematchService
    let eraser: DataEraser
    let directory: URL

    /// Öffnet die Datenbank und prüft die installierten Modelle abseits des Hauptthreads.
    @concurrent
    static func open() async throws -> Services {
        let directory = URL.applicationSupportDirectory.appending(path: "MemoryScan", directoryHint: .isDirectory)
        let store = try Store(url: directory.appending(path: "MemoryScan.sqlite"))
        try await store.recoverInterruptedJobs()
        let models = ModelStore(directory: directory.appending(path: "Models", directoryHint: .isDirectory))
        await models.verifyAll()
        let references = ReferenceLibrary(store: store, models: models, directory: directory.appending(path: "References", directoryHint: .isDirectory))
        let copier = SafeCopier()
        return Services(store: store, models: models, references: references, copier: copier,
                        review: ReviewService(store: store, copier: copier), rematch: RematchService(store: store),
                        eraser: DataEraser(store: store, references: references), directory: directory)
    }
}

/// Zustand der Oberfläche. Langlaufende Arbeit liegt in den Actors aus `Services`.
@Observable
final class AppModel {
    enum Phase: Equatable { case launching, ready, failed(String) }

    private(set) var phase = Phase.launching
    var section: SidebarSection? = .overview
    var message: UserMessage?
    var isCalibrating = false
    /// Analyse, deren Grenzen gerade eingestellt werden.
    var adjustedJob: Job?
    /// Auftrag, dessen Bilder unter „Ergebnisse“ gezeigt werden.
    var selectedJobID: Int64?

    var settings = AppSettings() {
        didSet { if settings != oldValue { settingsUpdates?.yield(settings) } }
    }

    private(set) var modelStatuses: [ModelStatus] = []
    private(set) var references: [ReferenceImage] = []
    private(set) var outliers: Set<Int64> = []
    private(set) var isImporting = false
    private(set) var jobs: [Job] = []
    private(set) var snapshot: JobSnapshot?
    private(set) var isRunning = false
    /// Steigt bei jeder Änderung an Ergebnissen, damit Galerien neu laden.
    private(set) var resultsRevision = 0

    @ObservationIgnored private(set) var services: Services?
    @ObservationIgnored private var runner: JobRunner?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var settingsUpdates: AsyncStream<AppSettings>.Continuation?
    @ObservationIgnored let thumbnails = ThumbnailLoader()
    @ObservationIgnored private let log = Logger(subsystem: "de.memoryscan.app", category: "App")

    // MARK: Start

    func launch() async {
        guard services == nil else { return }
        do {
            let services = try await Services.open()
            self.services = services
            if let stored = try await services.store.setting("settings", as: AppSettings.self) { settings = stored }
            let (stream, continuation) = AsyncStream.makeStream(of: AppSettings.self, bufferingPolicy: .bufferingNewest(1))
            settingsUpdates = continuation
            Task { for await value in stream { try? await services.store.setSetting("settings", to: value) } }
            Task { for await statuses in await services.models.updates() { await modelsChanged(statuses) } }
            modelStatuses = await services.models.statuses()
            await reloadReferences()
            await reloadJobs()
            if let latest = jobs.first(where: { $0.configuration.kind == .analysis }) { await show(latest) }
            phase = .ready
        } catch {
            log.error("Start fehlgeschlagen: \(error)")
            phase = .failed(String(localized: "Die Datenbank der App lässt sich nicht öffnen. Prüfe, ob genug Speicherplatz frei ist, und starte MemoryScan neu."))
        }
    }

    // MARK: Modelle

    var modelsReady: Bool { !modelStatuses.isEmpty && modelStatuses.allSatisfy(\.installation.isUsable) }

    private func modelsChanged(_ statuses: [ModelStatus]) async {
        let wasReady = modelsReady
        modelStatuses = statuses
        // Nach Installation oder Modellwechsel fehlende Referenz-Embeddings nachholen.
        if modelsReady, !wasReady || references.contains(where: { $0.status == .needsAnalysis }) { await refreshReferenceEmbeddings() }
    }

    func installModels() async { await services?.models.installMissing() }
    func reinstallModel(_ role: ModelRole) async { await services?.models.install(role) }
    func removeModel(_ role: ModelRole) async { await services?.models.remove(role) }
    func cancelModel(_ role: ModelRole) async { await services?.models.cancel(role) }
    func verifyModels() async { await services?.models.verifyAll() }

    // MARK: Referenzen

    var usableReferenceCount: Int { references.count { $0.status == .ready } }

    func reloadReferences() async {
        guard let services else { return }
        references = (try? await services.references.all()) ?? []
        outliers = ReferenceQuality.outliers((try? await services.references.usableEmbeddings()) ?? [])
    }

    private func refreshReferenceEmbeddings() async {
        guard let services else { return }
        if let count = try? await services.references.refreshEmbeddings(), count > 0 { await reloadReferences() }
    }

    func importReferences(_ urls: [URL]) async {
        guard let services, !urls.isEmpty, !isImporting else { return }
        guard modelsReady else {
            message = UserMessage(title: String(localized: "KI-Modelle fehlen noch"),
                                  detail: String(localized: "Installiere zuerst die Modelle. Ohne sie kann MemoryScan kein Gesicht erkennen."))
            return
        }
        isImporting = true
        defer { isImporting = false }
        var problems: [String] = []
        for url in urls {
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let result = try await services.references.importImage(url)
                if case .failure(let failure) = result.result { problems.append("\(result.originalName): \(failure.text)") }
                await reloadReferences()
            } catch {
                problems.append(error.text)
                break
            }
        }
        if !problems.isEmpty {
            let shown = problems.prefix(6).joined(separator: "\n")
            let rest = problems.count - 6
            message = UserMessage(title: String(localized: "Nicht übernommene Bilder: \(problems.count) von \(urls.count)"),
                                  detail: rest > 0 ? shown + "\n" + String(localized: "und \(rest) weitere") : shown)
        }
    }

    func selectFace(_ index: Int, for reference: ReferenceImage) async {
        try? await services?.references.select(face: index, for: reference.id)
        await reloadReferences()
    }

    func setYear(_ year: Int?, for reference: ReferenceImage) async {
        try? await services?.references.setYear(year, for: reference.id)
        await reloadReferences()
    }

    func removeReferences(_ ids: Set<Int64>) async {
        for id in ids { try? await services?.references.remove(id) }
        await reloadReferences()
    }

    // MARK: Ordner

    func chooseSource() {
        guard let url = FolderPicker.chooseFolder(
            message: String(localized: "Welcher Ordner enthält deine Fotos? MemoryScan liest ihn nur und verändert nichts darin."),
            prompt: String(localized: "Als Quelle verwenden"), canCreate: false) else { return }
        assign(url, purpose: .source, to: \.source)
    }

    func chooseDestination() {
        guard let url = FolderPicker.chooseFolder(
            message: String(localized: "Wohin sollen die Bilder kopiert werden, auf denen du zu sehen bist?"),
            prompt: String(localized: "Als Ziel verwenden"), canCreate: true) else { return }
        assign(url, purpose: .destination, to: \.destination)
    }

    func chooseUncertainDestination() {
        guard let url = FolderPicker.chooseFolder(
            message: String(localized: "Wohin sollen unsichere Treffer kopiert werden?"),
            prompt: String(localized: "Verwenden"), canCreate: true) else { return }
        assign(url, purpose: .destination, to: \.uncertainDestination)
    }

    func assign(_ url: URL, purpose: FolderReference.Purpose, to key: WritableKeyPath<AppSettings, FolderReference?>) {
        let previous = settings[keyPath: key]
        do {
            settings[keyPath: key] = try FolderReference(url: url, purpose: purpose)
        } catch {
            message = UserMessage(title: String(localized: "Ordner lässt sich nicht verwenden"),
                                  detail: String(localized: "macOS hat den dauerhaften Zugriff auf „\(url.lastPathComponent)“ nicht erlaubt. Wähle den Ordner erneut."))
            return
        }
        if let conflict = folderConflict() {
            settings[keyPath: key] = previous
            message = UserMessage(title: String(localized: "Diese Ordner passen nicht zusammen"), detail: conflict.text)
        }
    }

    private func folderConflict() -> FolderConflict? {
        guard let source = FolderAccess(settings.source) else {
            return settings.source.map { .missing($0.name) }
        }
        let targets = [settings.destination, settings.uncertainDestination].compactMap(\.self)
        for target in targets {
            guard let access = FolderAccess(target) else { return .missing(target.name) }
            do { try FolderRelation.check(source: source.url, destination: access.url) } catch { return error }
        }
        return nil
    }

    // MARK: Aufträge

    func requirements(for kind: JobKind) -> [StartRequirement] {
        var missing: [StartRequirement] = []
        if !modelsReady { missing.append(.models) }
        if kind != .benchmark, usableReferenceCount == 0 { missing.append(.references) }
        if settings.source == nil { missing.append(.source) }
        if kind == .analysis, settings.destination == nil { missing.append(.destination) }
        return missing
    }

    func reloadJobs() async { jobs = (try? await services?.store.jobs()) ?? [] }

    /// Startet eine neue Analyse, einen Testlauf oder einen Benchmark.
    func start(_ kind: JobKind, sampleSize: Int? = nil, source: FolderReference? = nil) async {
        guard let services, !isRunning else { return }
        if let first = requirements(for: kind).first(where: { $0 != .source || source == nil }) {
            message = UserMessage(title: String(localized: "Noch nicht startbereit"), detail: first.text)
            return
        }
        if kind == .analysis, let conflict = folderConflict() {
            message = UserMessage(title: String(localized: "Analyse kann nicht starten"), detail: conflict.text)
            return
        }
        guard let source = source ?? settings.source else { return }
        let copies = kind == .analysis
        let configuration = JobConfiguration(
            kind: kind, sourcePath: source.path, sourceBookmark: source.bookmark,
            destinationPath: copies ? settings.destination?.path : nil, destinationBookmark: copies ? settings.destination?.bookmark : nil,
            uncertainPath: copies ? settings.uncertainDestination?.path : nil, uncertainBookmark: copies ? settings.uncertainDestination?.bookmark : nil,
            recursive: settings.recursive, dateRange: kind == .benchmark ? nil : settings.dateRange, formats: settings.formats,
            sensitivity: settings.sensitivity, thresholds: settings.thresholds, profile: settings.profile,
            workers: settings.workers, collisionPolicy: settings.collisionPolicy, sampleSize: sampleSize)
        do {
            let embeddings = kind == .benchmark ? [] : try await services.references.usableEmbeddings()
            let job = try await services.store.createJob(configuration, modelKey: services.models.modelKey, references: embeddings)
            await run(job)
        } catch {
            log.error("Auftrag nicht angelegt: \(error)")
            message = UserMessage(title: String(localized: "Analyse kann nicht starten"),
                                  detail: String(localized: "Der Auftrag konnte nicht gespeichert werden. Prüfe den freien Speicherplatz."))
        }
    }

    /// Setzt einen gestoppten oder abgebrochenen Auftrag fort.
    func resume(_ job: Job) async {
        guard let services, !isRunning, let current = try? await services.store.job(job.id) else { return }
        await run(current)
    }

    func retryFailures(of job: Job) async {
        guard let services, !isRunning, (try? await services.store.resetFailures(job.id)) ?? 0 > 0,
              let current = try? await services.store.job(job.id) else { return }
        await run(current)
    }

    private func run(_ job: Job, onlyCopies: Bool = false) async {
        guard let services, !isRunning else { return }
        guard let folders = JobFolders(job.configuration) else {
            message = UserMessage(title: String(localized: "Quellordner nicht erreichbar"), detail: JobFailure.sourceUnavailable.text)
            return
        }
        let runner = JobRunner(job: job, folders: folders.runnerFolders, store: services.store, copier: services.copier, onlyCopies: onlyCopies) {
            try await services.models.load()
        }
        self.runner = runner
        isRunning = true
        if job.configuration.kind == .analysis { selectedJobID = job.id }
        var initial = JobSnapshot(jobID: job.id, kind: job.configuration.kind, state: job.state)
        if onlyCopies { initial.counts = (try? await services.store.counts(job.id)) ?? initial.counts }
        snapshot = initial
        await reloadJobs()
        // Der Mac soll während einer langen Analyse nicht von selbst einschlafen.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Bildanalyse")
        let progress = Task { for await value in runner.snapshots { snapshot = value } }
        runTask = Task {
            let state = await runner.run()
            await progress.value
            ProcessInfo.processInfo.endActivity(activity)
            withExtendedLifetime(folders) {}
            self.runner = nil
            isRunning = false
            resultsRevision += 1
            await reloadJobs()
            if state == .failed, !onlyCopies, let failure = jobs.first(where: { $0.id == job.id })?.failure {
                message = UserMessage(title: String(localized: "\(String(localized: job.configuration.kind.title)) abgebrochen"), detail: failure.text)
            }
        }
    }

    func waitForRun() async { await runTask?.value }

    func pause() { runner?.control.pause(.user) }
    func continueRun() { runner?.control.resume() }
    func stop() { runner?.control.stop() }

    /// Zeigt einen früheren Auftrag in der Übersicht.
    func show(_ job: Job) async {
        guard let services, !isRunning, let counts = try? await services.store.counts(job.id) else { return }
        var value = JobSnapshot(jobID: job.id, kind: job.configuration.kind, state: job.state)
        value.counts = counts
        value.startedAt = job.startedAt
        value.activeSeconds = job.activeSeconds
        value.averageRate = job.activeSeconds > 0 ? Double(counts.processed) / job.activeSeconds : 0
        value.samples = job.samples
        snapshot = value
        if job.configuration.kind == .analysis { selectedJobID = job.id }
    }

    func deleteJob(_ job: Job) async {
        guard let services, !(isRunning && snapshot?.jobID == job.id) else { return }
        try? await services.store.deleteJob(job.id)
        if selectedJobID == job.id { selectedJobID = nil }
        if snapshot?.jobID == job.id { snapshot = nil }
        await reloadJobs()
        if snapshot == nil, let latest = jobs.first(where: { $0.configuration.kind == .analysis }) { await show(latest) }
    }

    // MARK: Prüfen

    /// Speichert die Entscheidung und kopiert bei Bedarf. Die Ansicht zeigt ein Problem dort, wo entschieden wurde.
    func decide(_ decision: ReviewDecision, on item: JobItem, folders: JobFolders?, withdrawCopy: Bool = false) async -> (item: JobItem?, problem: UserMessage?) {
        guard let services else { return (nil, nil) }
        var problem: UserMessage?
        do {
            let effect = try await services.review.decide(decision, itemID: item.id, folders: folders?.runnerFolders, withdrawCopy: withdrawCopy)
            switch effect {
            case .copyFailed(let error):
                problem = UserMessage(title: String(localized: "Entscheidung gespeichert, aber nicht kopiert"), detail: error.text)
            case .copySkipped:
                problem = UserMessage(title: String(localized: "Nicht kopiert"),
                                      detail: String(localized: "Im Zielordner liegt schon eine andere Datei mit diesem Namen."))
            case .withdrawalRefused:
                problem = UserMessage(title: String(localized: "Kopie bleibt im Zielordner"),
                                      detail: String(localized: "Die Datei wurde seit dem Kopieren verändert oder entfernt. MemoryScan rührt sie deshalb nicht an."))
            case .saved, .copied, .withdrawn: break
            }
            if !isRunning, snapshot?.jobID == item.jobID, let counts = try? await services.store.counts(item.jobID) { snapshot?.counts = counts }
            return (try await services.store.item(item.id), problem)
        } catch {
            log.error("Entscheidung nicht gespeichert: \(error)")
            return (nil, UserMessage(title: String(localized: "Entscheidung nicht gespeichert"),
                                     detail: String(localized: "Prüfe den freien Speicherplatz und versuche es erneut.")))
        }
    }

    func noteResultsChanged() { resultsRevision += 1 }

    // MARK: Neu einordnen

    /// Bestätigte Gesichter, die als weitere Referenzen taugen.
    func proposal(for job: Job, minimum: Int) async -> LearningProposal? {
        guard let services else { return nil }
        return try? await services.rematch.proposal(job.id, minimum: minimum)
    }

    /// Übernimmt bestätigte Gesichter als Referenzen, prüft damit alle offenen Bilder erneut und kopiert neue Treffer.
    func learn(_ faces: [LearnableFace], for job: Job) async -> (summary: RematchSummary?, problem: UserMessage?) {
        await rematch(job) { services, folders in
            guard services.models.modelKey == job.modelKey else { throw RematchError.modelChanged }
            _ = try await services.references.learn(faces, from: folders.source.url)
            let summary = try await services.rematch.apply(job.id, references: services.references.usableEmbeddings(), modelKey: services.models.modelKey)
            try await services.rematch.markLearned(job.id)
            return summary
        }
    }

    /// Wendet neue Grenzen auf eine vorhandene Analyse an und kopiert neue Treffer.
    func apply(_ thresholds: Thresholds, _ sensitivity: Sensitivity, to job: Job) async -> (summary: RematchSummary?, problem: UserMessage?) {
        await rematch(job) { services, _ in
            try await services.rematch.apply(job.id, sensitivity: sensitivity, thresholds: thresholds)
        }
    }

    private func rematch(_ job: Job, _ work: (Services, JobFolders) async throws -> RematchSummary) async -> (summary: RematchSummary?, problem: UserMessage?) {
        guard let services, !isRunning else { return (nil, nil) }
        let title = String(localized: "Bilder nicht neu eingeordnet")
        guard let folders = JobFolders(job.configuration) else { return (nil, UserMessage(title: title, detail: JobFailure.sourceUnavailable.text)) }
        guard folders.confirmed != nil || job.configuration.destinationPath == nil else {
            return (nil, UserMessage(title: title, detail: JobFailure.destinationUnavailable.text))
        }
        isRunning = true
        let summary: RematchSummary
        do {
            summary = try await work(services, folders)
        } catch {
            isRunning = false
            log.error("Neu einordnen fehlgeschlagen: \(error)")
            await reloadReferences()
            return (nil, UserMessage(title: title, detail: (error as? RematchError)?.text ?? JobFailure.database.text))
        }
        isRunning = false
        var problem: UserMessage?
        if summary.after.copyPending > 0, let current = try? await services.store.job(job.id) {
            await run(current, onlyCopies: true)
            await waitForRun()
            if let failure = jobs.first(where: { $0.id == job.id })?.failure {
                problem = UserMessage(title: String(localized: "Neue Treffer nicht kopiert"), detail: failure.text)
            } else if let counts = try? await services.store.counts(job.id), counts.copyPending > 0 {
                problem = UserMessage(title: String(localized: "Noch nicht alle Treffer kopiert"),
                                      detail: String(localized: "Klicke in der Übersicht auf „Fortsetzen“, sobald der Zielordner bereit ist."))
            }
        }
        await reloadReferences()
        await reloadJobs()
        resultsRevision += 1
        if let current = jobs.first(where: { $0.id == job.id }) { await show(current) }
        return (summary, problem)
    }

    // MARK: Bericht und Löschen

    func exportReport(for job: Job) async {
        guard let services else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MemoryScan \(job.createdAt.formatted(.iso8601.year().month().day())).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try await CSVReport.write(jobID: job.id, store: services.store, to: url, labels: .german)
        } catch {
            message = UserMessage(title: String(localized: "Bericht nicht gespeichert"), detail: error.localizedDescription)
        }
    }

    func erase(_ kinds: Set<Store.Erasable>) async {
        guard let services, !isRunning else { return }
        do {
            try await services.eraser.erase(kinds)
            if kinds.contains(.history) { (snapshot, selectedJobID) = (nil, nil) }
            thumbnails.removeAll()
            if kinds.contains(.embeddings), !kinds.contains(.references), modelsReady { await refreshReferenceEmbeddings() }
            await reloadReferences()
            await reloadJobs()
            resultsRevision += 1
        } catch {
            message = UserMessage(title: String(localized: "Daten nicht gelöscht"), detail: error.localizedDescription)
        }
    }
}

extension CSVReport.Labels {
    static var german: Self {
        .init(header: [
            String(localized: "Datei"), String(localized: "Ergebnis"), String(localized: "Automatisches Ergebnis"),
            String(localized: "Prüfung"), String(localized: "Ähnlichkeit"), String(localized: "Gesichter"),
            String(localized: "Aufgenommen"), String(localized: "Kopie"), String(localized: "Kopiert nach"),
            String(localized: "Hinweis"), String(localized: "Bearbeitungszeit (ms)"), String(localized: "SHA-256"),
        ], outcome: { String(localized: $0.title) }, review: { String(localized: $0.title) },
        copy: { String(localized: $0.title) }, issue: { $0.text })
    }
}
