import CoreGraphics
import Foundation
import Testing
@testable import MemoryScanCore

struct ReferenceTests {
    let temporary: TemporaryFolder
    let store: Store
    let library: ReferenceLibrary
    let input: URL
    let fake = FakeModels()

    init() async throws {
        temporary = try TemporaryFolder()
        input = try temporary.folder("Eingabe")
        store = try Store(url: temporary.url.appending(path: "db.sqlite"))
        let models = ModelStore(directory: temporary.url.appending(path: "Modelle"), catalog: fake.catalog, transport: fake.transport)
        await models.installMissing()
        library = ReferenceLibrary(store: store, models: models, directory: temporary.url.appending(path: "Referenzen"),
                                   makeAnalyzer: AnalyzerProbe().factory)
    }

    private func add(_ scene: Scene, _ name: String, date: String? = "2012:07:15 14:30:00") async throws -> Result<ReferenceImage, ReferenceImportFailure> {
        try TestImage.write(scene, to: input, name, date: date)
        return try await library.importImage(input.appending(path: name)).result
    }

    @Test func importsWithYearFromMetadata() async throws {
        let reference = try await add(.person, "ich.jpg").get()
        #expect(reference.year == 2012)
        #expect(reference.status == .ready)
        #expect(try await library.usableEmbeddings().map(\.year) == [2012])
        let undated = try await add(.person, "ohne.jpg", date: nil).get()
        #expect(undated.year == nil)
        try await library.setYear(2009, for: reference.id)
        #expect(try await library.all().first { $0.id == reference.id }?.year == 2009)
    }

    @Test func rejectsInvalidImages() async throws {
        #expect(try await add(.empty, "leer.jpg") == .failure(.noFace))
        try Data("kein Bild".utf8).write(to: input.appending(path: "x.jpg"))
        #expect(try await library.importImage(input.appending(path: "x.jpg")).result == .failure(.image(.notAnImage)))
        #expect(try await library.importImage(input.appending(path: "fehlt.jpg")).result == .failure(.unreadable))
        _ = try await add(.person, "a.jpg").get()
        try FileManager.default.copyItem(at: input.appending(path: "a.jpg"), to: input.appending(path: "b.jpg"))
        #expect(try await library.importImage(input.appending(path: "b.jpg")).result == .failure(.duplicate))
        #expect(try await library.all().count == 1)
    }

    @Test func groupPhotoNeedsSelection() async throws {
        let reference = try await add(.group, "gruppe.jpg").get()
        #expect(reference.status == .needsSelection)
        #expect(try await library.usableEmbeddings().isEmpty, "Ohne Auswahl darf kein Gesicht verglichen werden")
        try await library.select(face: 1, for: reference.id)
        let embedding = try #require(try await library.usableEmbeddings().first)
        #expect(abs(embedding.embedding.similarity(to: .reference) - 0.7) < 0.001)
    }

    @Test func tooSmallFaceIsUnusable() async throws {
        let reference = try await add(.tinyPerson, "klein.jpg").get()
        #expect(reference.status == .unusable)
        #expect(reference.issues.contains(.faceTooSmall))
        #expect(try await library.usableEmbeddings().isEmpty)
    }

    @Test func removalDeletesOnlyTheOwnCopy() async throws {
        let reference = try await add(.person, "ich.jpg").get()
        let copy = library.fileURL(reference)
        #expect(FileManager.default.fileExists(atPath: copy.path))
        try await library.remove(reference.id)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(FileManager.default.fileExists(atPath: input.appending(path: "ich.jpg").path))
    }

    @Test func modelChangeRecalculatesEmbeddings() async throws {
        let group = try await add(.group, "gruppe.jpg").get()
        try await library.select(face: 1, for: group.id)
        let newer = FakeModels.catalog(Data("neu 1".utf8), Data("neu 2".utf8), version: "2")
        let models = ModelStore(directory: temporary.url.appending(path: "Modelle"), catalog: newer, transport:
            StubTransport([newer.detector.url: .success(Data("neu 1".utf8)), newer.recognizer.url: .success(Data("neu 2".utf8))]))
        await models.installMissing()
        let probe = AnalyzerProbe()
        let updated = ReferenceLibrary(store: store, models: models, directory: temporary.url.appending(path: "Referenzen"), makeAnalyzer: probe.factory)
        #expect(try await updated.all().first?.status == .needsAnalysis)
        #expect(try await updated.usableEmbeddings().isEmpty, "Alte Embeddings dürfen nicht mit neuen verglichen werden")
        #expect(try await updated.refreshEmbeddings() == 1)
        let reference = try #require(try await updated.all().first)
        #expect(reference.status == .ready && reference.selectedFace == 1)
        #expect(try await updated.refreshEmbeddings() == 0)
        #expect(probe.calls == 1)
    }

    @Test func qualityIssues() {
        #expect(ReferenceQuality.issues(.make(similarity: 1)).isEmpty)
        #expect(ReferenceQuality.issues(.make(similarity: 1, pixelSize: 60)) == [.faceSmall])
        #expect(ReferenceQuality.issues(.make(similarity: 1, sharpness: 5, brightness: 20, yaw: 0.8)) == [.blurry, .tooDark, .turnedAway])
        let blocking = ReferenceQuality.issues(.make(similarity: 1, confidence: 0.6)).filter(\.isBlocking)
        #expect(blocking == [.lowConfidence])
    }

    @Test func findsReferenceOfAnotherPerson() {
        var other = [Float](repeating: 0, count: 128)
        other[5] = 1
        let references = [0.95, 0.9, 0.92, 0.97].enumerated().map { ReferenceEmbedding(referenceID: Int64($0.offset), year: nil, embedding: .withSimilarity($0.element)) }
            + [ReferenceEmbedding(referenceID: 9, year: nil, embedding: Embedding(other)!)]
        #expect(ReferenceQuality.outliers(references) == [9])
        #expect(ReferenceQuality.outliers(Array(references.suffix(3))).isEmpty)
    }
}
