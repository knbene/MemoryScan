import Foundation
import Synchronization
import Testing
@testable import MemoryScanCore

/// Baut Quelle, Ziel, Datenbank und Auftrag für einen Test auf.
final class JobHarness: Sendable {
    let temporary: TemporaryFolder
    let source: URL
    let destination: URL
    let uncertain: URL
    let store: Store
    let copier: SafeCopier
    let models = LoadedModels(detector: Data(), recognizer: Data(), key: "test-1")

    init(copier: SafeCopier = SafeCopier()) throws {
        temporary = try TemporaryFolder()
        source = try temporary.folder("Quelle")
        destination = try temporary.folder("Ziel")
        uncertain = try temporary.folder("Unsicher")
        store = try Store(url: temporary.url.appending(path: "db.sqlite"))
        self.copier = copier
    }

    var databaseURL: URL { temporary.url.appending(path: "db.sqlite") }

    func fill(_ scenes: [Scene]) throws {
        for (index, scene) in scenes.enumerated() {
            try TestImage.write(scene, to: source, String(format: "Ordner %d/%03d-\(scene).jpg", index % 3, index))
        }
    }

    func createJob(kind: JobKind = .analysis, workers: Int = 4, uncertainFolder: Bool = false, dateRange: DateRange? = nil,
                   policy: CollisionPolicy = .keepBoth, sample: Int? = nil, references: [ReferenceEmbedding]? = nil) async throws -> Job {
        let configuration = JobConfiguration(
            kind: kind, sourcePath: source.path, destinationPath: kind == .analysis ? destination.path : nil,
            uncertainPath: uncertainFolder ? uncertain.path : nil, dateRange: dateRange, workers: workers,
            collisionPolicy: policy, sampleSize: sample)
        return try await store.createJob(configuration, modelKey: models.key, references: references
            ?? [ReferenceEmbedding(referenceID: 1, year: 2012, embedding: .reference)])
    }

    func runner(_ job: Job, probe: AnalyzerProbe = AnalyzerProbe(), store: Store? = nil, copier: SafeCopier? = nil, modelKey: String? = nil) async throws -> JobRunner {
        let current = try #require(try await (store ?? self.store).job(job.id))
        let models = modelKey.map { LoadedModels(detector: Data(), recognizer: Data(), key: $0) } ?? models
        return JobRunner(job: current, folders: folders(job), store: store ?? self.store, copier: copier ?? self.copier,
                         makeAnalyzer: probe.factory) { models }
    }

    func folders(_ job: Job) -> JobRunner.Folders {
        .init(source: source, confirmed: job.configuration.destinationPath == nil ? nil : destination,
              uncertain: job.configuration.uncertainPath == nil ? nil : uncertain)
    }
}

private let mixed: [Scene] = [.person, .similar, .stranger, .empty, .tinyPerson, .group, .person, .stranger, .stranger]

struct JobRunnerTests {
    @Test func analyzesClassifiesAndCopies() async throws {
        let harness = try JobHarness()
        try harness.fill(mixed)
        try Data("kaputt".utf8).write(to: harness.source.appending(path: "defekt.jpg"))
        let before = try fingerprint(harness.source)
        let job = try await harness.createJob()
        #expect(try await harness.runner(job).run() == .completed)

        let counts = try await harness.store.counts(job.id)
        #expect(counts.total == 10 && counts.pending == 0)
        #expect(counts.match == 3 && counts.uncertain == 2 && counts.noMatch == 3 && counts.noFace == 1 && counts.failed == 1)
        #expect(counts.copied == 3)
        #expect(fileNames(harness.destination) == ["Ordner 0/000-person.jpg", "Ordner 2/005-group.jpg", "Ordner 0/006-person.jpg"])
        #expect(fileNames(harness.uncertain).isEmpty, "Unsichere Treffer werden ohne eigenen Ordner nicht kopiert")
        for name in fileNames(harness.destination) {
            #expect(try Data(contentsOf: harness.destination.appending(path: name)) == Data(contentsOf: harness.source.appending(path: name)))
        }
        #expect(try fingerprint(harness.source) == before, "Die Quelle muss unverändert bleiben")
        let failed = try await harness.store.items(job.id, filter: .outcome(.failed), sort: .path, limit: 10, offset: 0)
        #expect(failed.first?.issue == .notAnImage)
    }

    @Test func uncertainMatchesGoToTheirOwnFolder() async throws {
        let harness = try JobHarness()
        try harness.fill([.person, .similar])
        let job = try await harness.createJob(uncertainFolder: true)
        #expect(try await harness.runner(job).run() == .completed)
        #expect(fileNames(harness.destination) == ["Ordner 0/000-person.jpg"])
        #expect(fileNames(harness.uncertain) == ["Ordner 1/001-similar.jpg"])
    }

    @Test func stopAndResumeNeverRepeatsWork() async throws {
        let harness = try JobHarness()
        try harness.fill((0..<40).map { $0.isMultiple(of: 2) ? .person : .stranger })
        let job = try await harness.createJob(workers: 3)
        let first = AnalyzerProbe(delay: 0.01)
        let runner = try await harness.runner(job, probe: first)
        async let state = runner.run()
        try await eventually("Kein Fortschritt") { try await harness.store.counts(job.id).processed >= 6 }
        runner.control.stop()
        #expect(await state == .stopped)
        let partial = try await harness.store.counts(job.id)
        #expect(partial.processed == first.calls && partial.pending > 0)

        // „Neustart“: neue Datenbankverbindung, neuer Runner.
        let reopened = try Store(url: harness.databaseURL)
        let second = AnalyzerProbe()
        #expect(try await harness.runner(job, probe: second, store: reopened).run() == .completed)
        #expect(first.calls + second.calls == 40)
        #expect(fileNames(harness.destination).count == 20)
    }

    @Test func crashLeavesResumableJob() async throws {
        let harness = try JobHarness()
        try harness.fill([.person, .person, .person])
        let job = try await harness.createJob()
        // Absturz simulieren: Erfassung fertig, ein Ergebnis gespeichert, Kopie angefangen, Zustand noch „läuft“.
        try await harness.store.transition(job.id, to: .running)
        let files = try #require(FolderScanner.scan(harness.source, recursive: true, formats: [.jpeg])).files
        try await harness.store.saveScan(job.id, files: files, sourceImageCount: files.count, ignored: 0, unreadable: [])
        let item = try #require(try await harness.store.claimNext(job.id))
        var result = ItemResult(outcome: .match)
        result.sha256 = try FileHash.sha256(of: harness.source.appending(path: item.relativePath))
        result.copyTarget = .confirmed
        try await harness.store.complete(item.id, with: result)
        let half = harness.destination.appending(path: item.relativePath).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: half, withIntermediateDirectories: true)
        try Data("halb".utf8).write(to: half.appending(path: ".memoryscan-\(job.id)-\(item.id).partial"))

        let reopened = try Store(url: harness.databaseURL)
        #expect(try await reopened.recoverInterruptedJobs() == 1)
        #expect(try await reopened.job(job.id)?.state == .stopped)
        let probe = AnalyzerProbe()
        #expect(try await harness.runner(job, probe: probe, store: reopened).run() == .completed)
        #expect(probe.calls == 2, "Das fertige Bild darf nicht erneut analysiert werden")
        #expect(fileNames(harness.destination).count == 3)
        #expect(!fileNames(harness.destination).contains { $0.contains("partial") })
    }

    @Test func pauseStopsClockAndWork() async throws {
        let harness = try JobHarness()
        try harness.fill(Array(repeating: .stranger, count: 60))
        let job = try await harness.createJob(workers: 2)
        let probe = AnalyzerProbe(delay: 0.01)
        let runner = try await harness.runner(job, probe: probe)
        async let state = runner.run()
        try await eventually("Kein Fortschritt") { probe.calls >= 5 }
        runner.control.pause(.user)
        try await eventually("Pause greift nicht") { try await harness.store.job(job.id)?.state == .paused }
        let (calls, active) = (probe.calls, try await harness.store.job(job.id)?.activeSeconds)
        try await Task.sleep(for: .milliseconds(300))
        #expect(probe.calls == calls)
        #expect(try await harness.store.job(job.id)?.activeSeconds == active)
        runner.control.resume()
        #expect(await state == .completed)
        let total = try #require(try await harness.store.job(job.id)?.activeSeconds)
        #expect(total >= 0.29 && probe.calls == 60)
    }

    @Test func fullDiskPausesAndContinues() async throws {
        let free = Mutex<Int64>(0)
        let harness = try JobHarness(copier: SafeCopier(reserve: 1000, freeSpace: { _ in free.withLock { $0 } }))
        try harness.fill([.person, .person, .stranger])
        let job = try await harness.createJob(workers: 2)
        let runner = try await harness.runner(job)
        async let state = runner.run()
        try await eventually("Auftrag pausiert nicht") { try await harness.store.job(job.id)?.state == .paused }
        #expect(runner.control.pauseReason == .diskFull)
        #expect(fileNames(harness.destination).isEmpty)
        free.withLock { $0 = 1 << 40 }
        runner.control.resume()
        #expect(await state == .completed)
        #expect(fileNames(harness.destination).count == 2)
    }

    @Test func missingSourcePausesInsteadOfFailingImages() async throws {
        let harness = try JobHarness()
        try harness.fill(Array(repeating: .stranger, count: 30))
        let job = try await harness.createJob(workers: 2)
        let probe = AnalyzerProbe(delay: 0.01)
        let runner = try await harness.runner(job, probe: probe)
        async let state = runner.run()
        try await eventually("Kein Fortschritt") { probe.calls >= 3 }
        let away = harness.temporary.url.appending(path: "Abgezogen")
        try FileManager.default.moveItem(at: harness.source, to: away)
        try await eventually("Auftrag pausiert nicht") { try await harness.store.job(job.id)?.state == .paused }
        #expect(runner.control.pauseReason == .sourceUnavailable)
        try FileManager.default.moveItem(at: away, to: harness.source)
        runner.control.resume()
        #expect(await state == .completed)
        let counts = try await harness.store.counts(job.id)
        #expect(counts.failed == 0 && counts.noMatch == 30)
    }

    @Test func retriesOnlyFailedImages() async throws {
        let harness = try JobHarness()
        try harness.fill([.person, .stranger])
        let locked = harness.source.appending(path: "gesperrt.jpg")
        try TestImage.write(.person, to: harness.source, "gesperrt.jpg")
        chmod(locked.path, 0)
        let job = try await harness.createJob()
        #expect(try await harness.runner(job).run() == .completed)
        let failed = try await harness.store.items(job.id, filter: .outcome(.failed), sort: .path, limit: 5, offset: 0)
        #expect(failed.map(\.issue) == [.permissionDenied])

        chmod(locked.path, 0o644)
        #expect(try await harness.store.resetFailures(job.id) == 1)
        let probe = AnalyzerProbe()
        #expect(try await harness.runner(job, probe: probe).run() == .completed)
        #expect(probe.calls == 1)
        #expect(try await harness.store.counts(job.id).failed == 0)
        #expect(fileNames(harness.destination).contains("gesperrt.jpg"))
    }

    @Test func secondJobReusesEmbeddingsAndCopies() async throws {
        let harness = try JobHarness()
        try harness.fill(mixed)
        #expect(try await harness.runner(harness.createJob()).run() == .completed)
        let files = fileNames(harness.destination)
        let probe = AnalyzerProbe()
        let second = try await harness.createJob()
        #expect(try await harness.runner(second, probe: probe).run() == .completed)
        #expect(probe.calls == 0)
        #expect(fileNames(harness.destination) == files, "Bereits kopierte Dateien werden erkannt")
        let copied = try await harness.store.items(second.id, filter: .outcome(.match), sort: .path, limit: 10, offset: 0)
        #expect(copied.allSatisfy { $0.copyState == .alreadyPresent })
    }

    @Test func dateRangeSkipsButKeepsUndated() async throws {
        let harness = try JobHarness()
        try TestImage.write(.person, to: harness.source, "alt.jpg", date: "2005:01:01 10:00:00")
        try TestImage.write(.person, to: harness.source, "passend.jpg", date: "2012:06:01 10:00:00")
        try TestImage.write(.person, to: harness.source, "ohne.jpg", date: nil)
        let calendar = Calendar(identifier: .gregorian)
        let range = DateRange(start: try #require(calendar.date(from: DateComponents(year: 2008))),
                              end: try #require(calendar.date(from: DateComponents(year: 2019))))
        let job = try await harness.createJob(dateRange: range)
        #expect(try await harness.runner(job).run() == .completed)
        #expect(fileNames(harness.destination) == ["passend.jpg", "ohne.jpg"])
        #expect(try await harness.store.counts(job.id).skipped == 1)
    }

    @Test func refusesUnsafeStarts() async throws {
        let harness = try JobHarness()
        try harness.fill([.person])
        let noReferences = try await harness.createJob(references: [])
        #expect(try await harness.runner(noReferences).run() == .failed)
        #expect(try await harness.store.job(noReferences.id)?.failure == .noReferences)

        let otherModel = try await harness.createJob()
        #expect(try await harness.runner(otherModel, modelKey: "test-2").run() == .failed)
        #expect(try await harness.store.job(otherModel.id)?.failure == .modelChanged)
        // Mit passendem Modell läuft derselbe Auftrag weiter.
        #expect(try await harness.runner(otherModel).run() == .completed)

        let nested = try await harness.createJob()
        let inside = try harness.temporary.folder("Quelle/Treffer")
        let runner = JobRunner(job: nested, folders: .init(source: harness.source, confirmed: inside), store: harness.store,
                               copier: harness.copier, makeAnalyzer: AnalyzerProbe().factory) { harness.models }
        #expect(await runner.run() == .failed)
        #expect(try await harness.store.job(nested.id)?.failure == .folderConflict)
        #expect(fileNames(inside).isEmpty)
    }

    @Test func emptySourceIsReported() async throws {
        let harness = try JobHarness()
        let job = try await harness.createJob()
        #expect(try await harness.runner(job).run() == .failed)
        #expect(try await harness.store.job(job.id)?.failure == .noImages)
    }

    @Test func benchmarkIgnoresCacheAndProjects() async throws {
        let harness = try JobHarness()
        try harness.fill(Array(repeating: .person, count: 30))
        #expect(try await harness.runner(harness.createJob()).run() == .completed)
        let probe = AnalyzerProbe(delay: 0.02)
        let job = try await harness.createJob(kind: .benchmark, workers: 1, sample: 10, references: [])
        #expect(try await harness.runner(job, probe: probe).run() == .completed)
        #expect(probe.calls == 10)
        let finished = try #require(try await harness.store.job(job.id))
        let result = try #require(BenchmarkResult(job: finished, counts: try await harness.store.counts(job.id)))
        #expect(result.images == 10 && result.sourceImageCount == 30)
        #expect(abs(result.projectedSeconds - result.activeSeconds * 3) < 0.01)
    }

    @Test func eachWorkerOwnsOneAnalyzer() async throws {
        let harness = try JobHarness()
        try harness.fill(Array(repeating: .stranger, count: 20))
        let probe = AnalyzerProbe(delay: 0.002)
        let runner = try await harness.runner(harness.createJob(workers: 4), probe: probe)
        #expect(await runner.run() == .completed)
        #expect(probe.instances == 4, "Modelle werden einmal je Worker geladen, nicht je Bild")
    }

    @Test func snapshotsAreConsistent() async throws {
        let harness = try JobHarness()
        try harness.fill(Array(repeating: .person, count: 80))
        let runner = try await harness.runner(harness.createJob(workers: 2), probe: AnalyzerProbe(delay: 0.02))
        async let state = runner.run()
        var last: JobSnapshot?
        for await snapshot in runner.snapshots {
            #expect(snapshot.counts.processed <= snapshot.counts.total)
            #expect(snapshot.counts.processed >= last?.counts.processed ?? 0)
            #expect(snapshot.inFlight.count <= 2)
            last = snapshot
        }
        #expect(await state == .completed)
        #expect(last?.state == .completed && last?.fractionCompleted == 1 && last?.counts.copied == 80)
        #expect((last?.averageRate ?? 0) > 0)
    }
}

struct ReviewTests {
    @Test func confirmingCopiesAndNeverAddsReferences() async throws {
        let harness = try JobHarness()
        try harness.fill([.similar, .stranger])
        let job = try await harness.createJob()
        #expect(try await harness.runner(job).run() == .completed)
        let item = try #require(try await harness.store.items(job.id, filter: .outcome(.uncertain), sort: .path, limit: 1, offset: 0).first)
        let service = ReviewService(store: harness.store, copier: harness.copier)
        #expect(try await service.decide(.confirmed, itemID: item.id, folders: harness.folders(job)) == .copied)
        #expect(fileNames(harness.destination) == [item.relativePath])
        let updated = try #require(try await harness.store.item(item.id))
        #expect(updated.effectiveOutcome == .match && updated.outcome == .uncertain)
        #expect(try await harness.store.references(modelKey: "test-1").isEmpty)
        // Nochmals bestätigen ändert nichts.
        #expect(try await service.decide(.confirmed, itemID: item.id, folders: harness.folders(job)) == .saved)
        #expect(fileNames(harness.destination).count == 1)
    }

    @Test func rejectingWithdrawsOnlyOwnUnchangedCopies() async throws {
        let harness = try JobHarness()
        try harness.fill([.person, .person])
        let job = try await harness.createJob()
        #expect(try await harness.runner(job).run() == .completed)
        let items = try await harness.store.items(job.id, filter: .all, sort: .path, limit: 5, offset: 0)
        let service = ReviewService(store: harness.store, copier: harness.copier)
        let edited = harness.destination.appending(path: try #require(items[1].copyPath))
        try Data("bearbeitet".utf8).write(to: edited)
        #expect(try await service.decide(.rejected, itemID: items[1].id, folders: harness.folders(job), withdrawCopy: true) == .withdrawalRefused)
        #expect(FileManager.default.fileExists(atPath: edited.path))
        #expect(try await service.decide(.rejected, itemID: items[0].id, folders: harness.folders(job)) == .saved)
        #expect(fileNames(harness.destination).count == 2, "Ohne Auftrag bleibt die Kopie liegen")
        #expect(try await harness.store.counts(job.id).noMatch == 2)
        #expect(fileNames(harness.source).count == 2)
    }

    @Test func calibrationNeverCopies() async throws {
        let harness = try JobHarness()
        try harness.fill([.person, .similar])
        let job = try await harness.createJob(kind: .calibration, sample: 2)
        #expect(try await harness.runner(job).run() == .completed)
        let items = try await harness.store.items(job.id, filter: .all, sort: .path, limit: 5, offset: 0)
        for item in items {
            _ = try await ReviewService(store: harness.store, copier: harness.copier).decide(.confirmed, itemID: item.id, folders: harness.folders(job))
        }
        #expect(fileNames(harness.destination).isEmpty)
    }
}

struct StoreTests {
    @Test func persistsSettingsAndJobs() async throws {
        let harness = try JobHarness()
        try await harness.store.setSetting("profil", to: AnalysisProfile.thorough)
        let job = try await harness.createJob()
        let reopened = try Store(url: harness.databaseURL)
        #expect(try await reopened.setting("profil", as: AnalysisProfile.self) == .thorough)
        #expect(try await reopened.setting("fehlt", as: String.self) == nil)
        #expect(try await reopened.job(job.id) == job)
        #expect(try await reopened.jobReferences(job.id).count == 1)
    }

    /// Ein Benutzerordner kann über einen symbolischen Link auf ein anderes Laufwerk zeigen.
    @Test func opensThroughLinkedFolder() async throws {
        let temporary = try TemporaryFolder()
        let link = temporary.url.appending(path: "Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: temporary.folder("Echt"))
        let store = try Store(url: link.appending(path: "db.sqlite"))
        try await store.setSetting("a", to: 1)
        #expect(FileManager.default.fileExists(atPath: temporary.url.appending(path: "Echt/db.sqlite").path))
    }

    @Test func rejectsForbiddenTransition() async throws {
        let harness = try JobHarness()
        let job = try await harness.createJob()
        try await harness.store.transition(job.id, to: .stopped)
        await #expect(throws: DatabaseError.self) { try await harness.store.transition(job.id, to: .completed) }
    }

    @Test func rejectsDatabaseFromTheFuture() async throws {
        let harness = try JobHarness()
        let url = harness.temporary.url.appending(path: "neu.sqlite")
        let connection = try SQLiteConnection(path: url.path)
        try connection.execute(script: "PRAGMA user_version = 99")
        #expect(throws: DatabaseError.self) { try Store(url: url) }
    }

    @Test func latestMatchesReturnsOnlyCurrentMatches() async throws {
        let harness = try JobHarness()
        try harness.fill([.person, .stranger, .person, .group, .similar])
        let job = try await harness.createJob()
        try await harness.runner(job).run()
        let latest = try await harness.store.latestMatches(job.id, limit: 2)
        #expect(latest.count == 2)
        #expect(latest.allSatisfy { $0.effectiveOutcome == .match })
        #expect(latest[0].id > latest[1].id)

        // Was der Benutzer ablehnt, verschwindet aus der Liste.
        _ = try await ReviewService(store: harness.store, copier: harness.copier)
            .decide(.rejected, itemID: latest[0].id, folders: harness.folders(job), withdrawCopy: false)
        #expect(try await !harness.store.latestMatches(job.id, limit: 10).map(\.id).contains(latest[0].id))
    }

    @Test func filtersSortsAndSearches() async throws {
        let harness = try JobHarness()
        try harness.fill(mixed)
        let job = try await harness.createJob()
        #expect(try await harness.runner(job).run() == .completed)
        let best = try await harness.store.items(job.id, filter: .all, sort: .similarity, limit: 3, offset: 0)
        #expect(best.compactMap(\.similarity) == best.compactMap(\.similarity).sorted(by: >))
        #expect(try await harness.store.items(job.id, filter: .all, sort: .path, search: "GROUP", limit: 10, offset: 0).count == 1)
        #expect(try await harness.store.items(job.id, filter: .all, sort: .path, search: "%", limit: 10, offset: 0).isEmpty)
        #expect(try await harness.store.faces(of: best[0])?.isEmpty == false)
    }

    @Test func erasingRemovesPrivateDataButNoPictures() async throws {
        let harness = try JobHarness()
        try harness.fill([.person, .similar])
        #expect(try await harness.runner(harness.createJob()).run() == .completed)
        let source = try fingerprint(harness.source), destination = try fingerprint(harness.destination)
        let models = ModelStore(directory: harness.temporary.url.appending(path: "Modelle"), catalog: FakeModels().catalog, transport: FakeModels().transport)
        await models.installMissing()
        let library = ReferenceLibrary(store: harness.store, models: models, directory: harness.temporary.url.appending(path: "Referenzen"),
                                       makeAnalyzer: AnalyzerProbe().factory)
        _ = try await library.importImage(harness.source.appending(path: "Ordner 0/000-person.jpg")).result.get()

        try await DataEraser(store: harness.store, references: library).erase(Set(Store.Erasable.allCases))
        #expect(try await harness.store.jobs().isEmpty)
        #expect(try await library.all().isEmpty)
        #expect(fileNames(harness.temporary.url.appending(path: "Referenzen")).isEmpty)
        #expect(try fingerprint(harness.source) == source)
        #expect(try fingerprint(harness.destination) == destination)
        // Gelöschte Pfade dürfen auch nicht als Reste in der Datenbankdatei stehen.
        for suffix in ["", "-wal"] {
            let bytes = (try? Data(contentsOf: URL(filePath: harness.databaseURL.path + suffix))) ?? Data()
            #expect(bytes.range(of: Data("000-person".utf8)) == nil)
        }
    }

    @Test func exportsCSV() async throws {
        let harness = try JobHarness()
        try harness.fill([.person, .similar])
        let job = try await harness.createJob()
        #expect(try await harness.runner(job).run() == .completed)
        let url = harness.temporary.url.appending(path: "bericht.csv")
        let labels = CSVReport.Labels(header: (1...12).map { "S\($0)" }, outcome: { $0.rawValue }, review: { $0.rawValue },
                                      copy: { $0.rawValue }, issue: { $0.rawValue })
        try await CSVReport.write(jobID: job.id, store: harness.store, to: url, labels: labels)
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\r\n")
        #expect(lines.count == 3)
        #expect(lines[1].contains("match") && lines[1].contains("0,8000") && lines[1].contains("copied"))
    }
}
