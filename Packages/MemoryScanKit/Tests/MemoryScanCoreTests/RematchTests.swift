import Foundation
import Testing
@testable import MemoryScanCore

private extension Embedding {
    /// Vektor aus festen Anteilen je Achse. Der Rest liegt auf einer eigenen Achse, damit Gesichter sonst nichts gemeinsam haben.
    static func mix(_ parts: [Int: Double], own: Int) -> Embedding {
        var values = [Float](repeating: 0, count: length)
        for (axis, value) in parts { values[axis] = Float(value) }
        values[20 + own] = Float((1 - parts.values.map { $0 * $0 }.reduce(0, +)).squareRoot())
        return Embedding(values)!
    }
}

private extension AnalyzedFace {
    static func with(_ embedding: Embedding, pixelSize: Double = 150, x: Double = 0.3) -> AnalyzedFace {
        var face = make(similarity: 1, pixelSize: pixelSize, x: x)
        face.embedding = embedding
        return face
    }
}

/// Auftrag mit frei gewählten Gesichtern. Achse 0 ist die eigene Referenz, Achse 2 das eigene Gesicht in einem
/// Alter ohne Referenz, Achse 1 eine andere Person.
private struct Album {
    let harness: JobHarness
    let job: Job
    let service: RematchService
    let review: ReviewService

    static let ownReference = ReferenceEmbedding(referenceID: 1, year: 2012, embedding: .withSimilarity(1))

    static func own(_ index: Int, _ similarity: Double) -> AnalyzedFace { .with(.mix([0: similarity, 2: 0.75], own: index)) }
    static func other(_ index: Int, _ similarity: Double) -> AnalyzedFace { .with(.mix([0: similarity, 1: 0.80], own: index)) }

    static let standard: [(String, [AnalyzedFace])] = [
        ("ich1.jpg", [own(1, 0.40)]), ("ich2.jpg", [own(2, 0.39)]), ("ich3.jpg", [own(3, 0.38)]), ("ich4.jpg", [own(4, 0.34)]),
        ("fern.jpg", [own(5, 0.20)]),
        ("er1.jpg", [other(6, 0.37)]), ("er2.jpg", [other(7, 0.36)]), ("er3.jpg", [other(8, 0.35)]),
        ("fremd.jpg", [.with(.mix([0: 0.05], own: 9))]),
        ("sicher.jpg", [.with(.mix([0: 0.80], own: 10))]),
        ("leer.jpg", []),
    ]

    init(_ pictures: [(name: String, faces: [AnalyzedFace])] = standard, uncertainFolder: Bool = false) async throws {
        harness = try JobHarness()
        for picture in pictures {
            let data = try TestImage.write(.empty, to: harness.source, picture.name)
            try await harness.store.cacheFaces(picture.faces, sha256: FileHash.sha256(data), modelKey: harness.models.key, profile: .balanced)
        }
        job = try await harness.createJob(uncertainFolder: uncertainFolder, references: [Self.ownReference])
        #expect(try await harness.runner(job).run() == .completed)
        service = RematchService(store: harness.store)
        review = ReviewService(store: harness.store, copier: harness.copier)
    }

    func item(_ name: String) async throws -> JobItem {
        try #require(try await harness.store.items(job.id, filter: .all, sort: .path, search: name, limit: 1, offset: 0).first)
    }

    func judge(_ decision: ReviewDecision, _ names: String...) async throws {
        for name in names { _ = try await review.decide(decision, itemID: try await item(name).id, folders: harness.folders(job)) }
    }

    func names(_ outcome: Outcome) async throws -> Set<String> {
        Set(try await harness.store.items(job.id, filter: .outcome(outcome), sort: .path, limit: 100, offset: 0).map(\.relativePath))
    }

    func learned(_ proposal: LearningProposal) -> [ReferenceEmbedding] {
        [Self.ownReference] + proposal.faces.enumerated().map {
            ReferenceEmbedding(referenceID: Int64(100 + $0.offset), year: nil, embedding: $0.element.face.embedding, isLearned: true)
        }
    }

    func copyPending() async throws -> JobState {
        let current = try #require(try await harness.store.job(job.id))
        // Ohne Modelle: Beim Nachholen von Kopien darf nichts untersucht werden.
        return await JobRunner(job: current, folders: harness.folders(job), store: harness.store, copier: harness.copier, onlyCopies: true) { throw CancellationError() }.run()
    }
}

struct RematchTests {
    @Test func confirmedFacesFindMoreAndRejectedPeopleDisappear() async throws {
        let album = try await Album()
        let before = try fingerprint(album.harness.source)
        #expect(try await album.names(.uncertain) == ["ich1.jpg", "ich2.jpg", "ich3.jpg", "ich4.jpg", "er1.jpg", "er2.jpg", "er3.jpg"])
        try await album.judge(.confirmed, "ich1", "ich2", "ich3")
        try await album.judge(.rejected, "er1", "er2")

        let proposal = try #require(try await album.service.proposal(album.job.id))
        #expect(proposal.confirmations == 3)
        #expect(Set(proposal.faces.map(\.item.relativePath)) == ["ich1.jpg", "ich2.jpg", "ich3.jpg"])
        let scores = try await album.service.scores(album.job.id)
        #expect(scores.current.uncertain == 2 && scores.knownOthers(album.job.configuration.thresholds) == 1, "Die Vorschau zeigt, was Ablehnungen bringen")
        let summary = try await album.service.apply(album.job.id, references: album.learned(proposal), modelKey: "test-1")

        #expect(try await album.names(.uncertain).isEmpty)
        #expect(try await album.names(.match) == ["sicher.jpg", "ich1.jpg", "ich2.jpg", "ich3.jpg", "ich4.jpg", "fern.jpg"], "Auch ein bisher übersehenes Bild wird gefunden")
        #expect(summary.before.uncertain == 2 && summary.after.uncertain == 0)
        #expect(summary.newMatches == 2 && summary.knownOthers == 1 && summary.queuedCopies == 2)
        #expect(try await album.item("er3").issue == .knownOther)
        #expect(try await album.item("er3").similarity == nil)
        #expect(try await album.item("ich4").bestReferenceID ?? 0 >= 100)
        #expect(try await album.item("fremd").outcome == .noMatch)
        #expect(try await album.item("leer").outcome == .noFace)

        #expect(try await album.copyPending() == .completed)
        #expect(fileNames(album.harness.destination) == ["sicher.jpg", "ich1.jpg", "ich2.jpg", "ich3.jpg", "ich4.jpg", "fern.jpg"])
        #expect(try fingerprint(album.harness.source) == before, "Die Quelle muss unverändert bleiben")
    }

    @Test func proposalNeedsConfirmationsForTheSameReference() async throws {
        let album = try await Album()
        try await album.judge(.confirmed, "ich1", "ich2")
        #expect(try await album.service.proposal(album.job.id) == nil)
        try await album.judge(.rejected, "er1", "er2", "er3")
        #expect(try await album.service.proposal(album.job.id) == nil, "Ablehnungen zählen nicht")
        try await album.judge(.confirmed, "ich3")
        #expect(try await album.service.proposal(album.job.id, minimum: 4) == nil)
        #expect(try await album.service.proposal(album.job.id) != nil)
        try await album.service.markLearned(album.job.id)
        #expect(try await album.service.proposal(album.job.id) == nil, "Dieselben Bilder werden nicht noch einmal vorgeschlagen")
    }

    @Test func proposesOnlyUnmistakableFaces() async throws {
        func group(_ first: AnalyzedFace, _ second: AnalyzedFace) -> [AnalyzedFace] {
            var second = second
            second.box.origin.x = 0.7
            return [first, second]
        }
        let stranger = AnalyzedFace.with(.mix([0: 0.05], own: 30))
        let album = try await Album([
            ("klar.jpg", group(Album.own(1, 0.42), stranger)),
            ("unklar.jpg", group(Album.own(2, 0.40), .with(.mix([0: 0.36], own: 31)))),
            ("klein.jpg", [.with(Album.own(3, 0.40).embedding, pixelSize: 36)]),
            ("doppelt.jpg", [.with(Album.own(1, 0.42).embedding, pixelSize: 120)]),
            ("verklickt.jpg", [Album.other(4, 0.38)]),
            ("er1.jpg", [Album.other(5, 0.37)]), ("er2.jpg", [Album.other(6, 0.37)]),
        ])
        try await album.judge(.confirmed, "klar", "unklar", "klein", "doppelt", "verklickt")
        try await album.judge(.rejected, "er1", "er2")
        let proposal = try #require(try await album.service.proposal(album.job.id))
        #expect(proposal.confirmations == 5)
        #expect(proposal.faces.map(\.item.relativePath) == ["klar.jpg"])
    }

    @Test func thresholdsApplyExactlyAsPreviewed() async throws {
        let album = try await Album()
        let scores = try await album.service.scores(album.job.id)
        let current = try await album.harness.store.counts(album.job.id)
        #expect(scores.counts(album.job.configuration.thresholds) == current && scores.current == current)
        #expect(scores.similarities.count == 10)
        #expect(scores.justAbove(0.36, count: 2).map(\.item.relativePath) == ["er2.jpg", "er1.jpg"])

        for thresholds in [Thresholds(match: 0.39, uncertain: 0.36), Thresholds(match: 0.60, uncertain: 0.15), Thresholds(match: 0.46, uncertain: 0.32)] {
            let expected = scores.counts(thresholds)
            let summary = try await album.service.apply(album.job.id, sensitivity: .custom, thresholds: thresholds)
            #expect(summary.after.match == expected.match && summary.after.uncertain == expected.uncertain)
            #expect(summary.after.noMatch == expected.noMatch && summary.after.noFace == expected.noFace)
            let job = try #require(try await album.harness.store.job(album.job.id))
            #expect(job.configuration.thresholds == thresholds && job.configuration.sensitivity == .custom)
        }
        #expect(try await album.names(.uncertain).count == 7, "Zurück auf den alten Werten ist alles wie vorher")
        #expect(try await album.harness.store.counts(album.job.id).copyPending == 0, "Zurückgenommene Treffer werden nicht mehr kopiert")
    }

    @Test func decisionsAndCopiesSurviveStricterThresholds() async throws {
        let album = try await Album()
        try await album.judge(.confirmed, "ich4")
        try await album.judge(.rejected, "ich1")
        let summary = try await album.service.apply(album.job.id, thresholds: Thresholds(match: 0.90, uncertain: 0.85))
        #expect(try await album.names(.match) == ["sicher.jpg", "ich4.jpg"])
        #expect(summary.after.uncertain == 0 && summary.after.copied == 2)
        #expect(try await album.item("ich1").review == .rejected)
        #expect(fileNames(album.harness.destination) == ["sicher.jpg", "ich4.jpg"])
    }

    @Test func usesTheFolderForUncertainImages() async throws {
        let album = try await Album(uncertainFolder: true)
        #expect(fileNames(album.harness.uncertain).count == 7)
        let summary = try await album.service.apply(album.job.id, thresholds: Thresholds(match: 0.395, uncertain: 0.15))
        #expect(summary.queuedCopies == 2)
        #expect(try await album.copyPending() == .completed)
        #expect(fileNames(album.harness.destination) == ["sicher.jpg", "ich1.jpg"])
        #expect(fileNames(album.harness.uncertain).contains("fern.jpg"))
    }

    @Test func copyingDoesNotContinueAStoppedAnalysis() async throws {
        let harness = try JobHarness()
        try harness.fill((0..<30).map { _ in .similar })
        let job = try await harness.createJob(workers: 1)
        let runner = try await harness.runner(job, probe: AnalyzerProbe(delay: 0.01))
        async let state = runner.run()
        try await eventually("Kein Fortschritt") { try await harness.store.counts(job.id).processed >= 3 }
        runner.control.stop()
        #expect(await state == .stopped)
        let open = try await harness.store.counts(job.id).pending
        #expect(open > 0)

        let summary = try await RematchService(store: harness.store).apply(job.id, thresholds: Thresholds(match: 0.35, uncertain: 0.30))
        #expect(summary.queuedCopies == 30 - open)
        let current = try #require(try await harness.store.job(job.id))
        let copying = JobRunner(job: current, folders: harness.folders(job), store: harness.store, copier: harness.copier, onlyCopies: true) { throw CancellationError() }
        #expect(await copying.run() == .stopped)
        #expect(try await harness.store.counts(job.id).pending == open)
        #expect(fileNames(harness.destination).count == 30 - open)
    }

    @Test func refusesWithoutComparableData() async throws {
        let album = try await Album()
        await #expect(throws: RematchError.modelChanged) { try await album.service.apply(album.job.id, references: [Album.ownReference], modelKey: "test-2") }
        await #expect(throws: RematchError.noReferences) { try await album.service.apply(album.job.id, references: [], modelKey: "test-1") }
        let before = try await album.harness.store.counts(album.job.id)
        try SQLiteConnection(path: album.harness.databaseURL.path).execute(script: "DELETE FROM analysis")
        await #expect(throws: RematchError.noFaceData) { try await album.service.apply(album.job.id, thresholds: Thresholds(match: 0.3, uncertain: 0.2)) }
        #expect(try await album.harness.store.counts(album.job.id) == before)
    }

    @Test func learnedFacesCountOnlyWhenClearlySimilar() {
        let learned = ReferenceEmbedding(referenceID: 2, year: nil, embedding: .withSimilarity(1), isLearned: true)
        let chosen = ReferenceEmbedding(referenceID: 1, year: nil, embedding: .mix([5: 1], own: 0))
        let thresholds = Thresholds(match: 0.46, uncertain: 0.32)
        #expect(Classifier.classify(faces: [.make(similarity: 0.39)], references: [chosen, learned], thresholds: thresholds).outcome == .noMatch)
        #expect(Classifier.classify(faces: [.make(similarity: 0.42)], references: [chosen, learned], thresholds: thresholds).outcome == .uncertain)
        #expect(Classifier.classify(faces: [.make(similarity: 0.50)], references: [learned], thresholds: thresholds).outcome == .match)
        #expect(Classifier.classify(faces: [.make(similarity: 0.39)], references: [learned], thresholds: thresholds).outcome == .noMatch)
    }

    @Test func similarButNotCloserPeopleStayInReview() {
        // Ähnelt der abgelehnten Person stark, der eigenen Referenz aber fast genauso: Das entscheidet der Mensch.
        let face = AnalyzedFace.with(.mix([0: 0.50, 1: 0.58], own: 1))
        let rejected = [Embedding.mix([1: 0.995], own: 2), .mix([1: 0.995], own: 3)]
        let close = Classifier.score(faces: [face], references: [Album.ownReference], rejected: rejected)
        #expect(close.knownOther == nil && close.strongest != nil)
        let clear = Classifier.score(faces: [.with(.mix([0: 0.40, 1: 0.58], own: 1))], references: [Album.ownReference], rejected: rejected)
        #expect(clear.knownOther != nil && clear.strongest == nil)
        #expect(clear.classify(Thresholds(match: 0.46, uncertain: 0.32)).outcome == .noMatch)
    }

    @Test func mistakenRejectionsDoNotHideOwnPictures() async throws {
        let album = try await Album()
        try await album.judge(.rejected, "er1", "ich1")
        var summary = try await album.service.apply(album.job.id)
        #expect(summary.knownOthers == 0 && summary.after.uncertain == 5, "Eine einzelne Ablehnung sortiert nichts aus")

        // Zwei eigene Bilder versehentlich abgelehnt, danach aber ein eigenes Gesicht gelernt: Die Referenz wiegt schwerer.
        try await album.judge(.rejected, "ich2")
        let learned = ReferenceEmbedding(referenceID: 100, year: nil, embedding: Album.own(3, 0.38).embedding, isLearned: true)
        summary = try await album.service.apply(album.job.id, references: [Album.ownReference, learned], modelKey: "test-1")
        #expect(try await album.names(.match) == ["sicher.jpg", "ich3.jpg", "ich4.jpg", "fern.jpg"])
        #expect(summary.knownOthers == 0)
    }

    @Test func learnedReferencesAreCopiedAndMarked() async throws {
        let album = try await Album()
        try await album.judge(.confirmed, "ich1", "ich2", "ich3")
        let proposal = try #require(try await album.service.proposal(album.job.id))
        // Ein Bild ändert sich nach der Analyse: Es darf nicht als Referenz dienen.
        let changed = try #require(proposal.faces.first { $0.item.relativePath == "ich3.jpg" })
        try TestImage.write(.stranger, to: album.harness.source, "ich3.jpg")
        let fake = FakeModels()
        let models = ModelStore(directory: album.harness.temporary.url.appending(path: "Modelle"), catalog: fake.catalog, transport: fake.transport)
        let directory = album.harness.temporary.url.appending(path: "Referenzen")
        let library = ReferenceLibrary(store: album.harness.store, models: models, directory: directory, makeAnalyzer: AnalyzerProbe().factory)
        #expect(try await library.learn(proposal.faces, from: album.harness.source) == 2)
        #expect(try await library.learn(proposal.faces, from: album.harness.source) == 0, "Kein Bild wird doppelt übernommen")
        let references = try await library.all()
        #expect(references.count == 2 && references.allSatisfy { $0.isLearned && $0.status == .ready && $0.year == 2012 })
        #expect(!references.contains { $0.originalName == changed.item.relativePath })
        #expect(try await library.usableEmbeddings().allSatisfy(\.isLearned))
        #expect(fileNames(directory).count == 2)
        #expect(try await album.harness.store.jobReferences(album.job.id) == [Album.ownReference], "Lernen allein ändert den Auftrag nicht")
    }

    @Test func upgradesDatabaseOfVersionOne() async throws {
        let temporary = try TemporaryFolder()
        let url = temporary.url.appending(path: "alt.sqlite")
        do {
            let old = try SQLiteConnection(path: url.path)
            try Store.migrate(old, to: 1)
            let configuration = try JSONEncoder().encode(JobConfiguration(sourcePath: "/Fotos"))
            try old.run("INSERT INTO job (kind, state, configuration, model_key, created_at) VALUES ('analysis', 'completed', ?, 'test-1', 0)", [configuration])
            try old.run("INSERT INTO job_reference (job_id, reference_id, year, embedding) VALUES (1, 7, 2012, ?)", [Embedding.reference.data])
            try old.run("INSERT INTO job_item (job_id, relative_path, byte_count, outcome, similarity) VALUES (1, 'a.jpg', 5, 'uncertain', 0.4)")
            try old.run("INSERT INTO reference (file_name, original_name, sha256, created_at) VALUES ('x.jpg', 'ich.jpg', 'abc', 0)")
        }
        let store = try Store(url: url)
        #expect(try await store.jobReferences(1) == [ReferenceEmbedding(referenceID: 7, year: 2012, embedding: .reference)])
        #expect(try await store.counts(1).uncertain == 1)
        #expect(try await store.references(modelKey: "test-1").first?.isLearned == false)
    }
}
