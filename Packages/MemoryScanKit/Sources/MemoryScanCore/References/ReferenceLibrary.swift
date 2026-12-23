import CoreGraphics
import Foundation

/// Verwaltet die Referenzbilder. Die App behält eigene Kopien, damit Embeddings nach einem Modellwechsel
/// neu berechnet werden können, auch wenn das Original nicht mehr erreichbar ist.
public actor ReferenceLibrary {
    private let queue = DispatchSerialQueue(label: "MemoryScan.References", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private static let profile = AnalysisProfile.thorough
    private let store: Store
    private let models: ModelStore
    private let directory: URL
    private let makeAnalyzer: AnalyzerFactory
    private var analyzer: (key: String, value: any FaceAnalyzing)?

    public init(store: Store, models: ModelStore, directory: URL, makeAnalyzer: @escaping AnalyzerFactory = FaceAnalyzer.factory) {
        self.makeAnalyzer = makeAnalyzer
        self.store = store
        self.models = models
        self.directory = directory
    }

    public nonisolated func fileURL(_ reference: ReferenceImage) -> URL {
        directory.appending(path: reference.fileName, directoryHint: .notDirectory)
    }

    public func all() async throws -> [ReferenceImage] { try await store.references(modelKey: models.modelKey) }

    /// Embeddings aller verwendbaren Referenzen.
    public func usableEmbeddings() async throws -> [ReferenceEmbedding] {
        try await all().filter { $0.status == .ready }.compactMap { reference in
            reference.chosenFace.map { ReferenceEmbedding(referenceID: reference.id, year: reference.year, embedding: $0.embedding, isLearned: reference.isLearned) }
        }
    }

    // MARK: Import

    public func importImage(_ url: URL) async throws(ModelError) -> ReferenceImportResult {
        let analyzer = try await loadAnalyzer()
        let result: Result<ReferenceImage, ReferenceImportFailure>
        do {
            result = .success(try await add(url, analyzer: analyzer))
        } catch {
            result = .failure(error)
        }
        return ReferenceImportResult(originalName: url.lastPathComponent, result: result)
    }

    private func add(_ url: URL, analyzer: any FaceAnalyzing) async throws(ReferenceImportFailure) -> ReferenceImage {
        guard let data = try? Data(contentsOf: url) else { throw .unreadable }
        let sha256 = FileHash.sha256(data)
        do {
            if try await store.hasReference(sha256: sha256) { throw ReferenceImportFailure.duplicate }
        } catch let error as ReferenceImportFailure { throw error } catch { throw .storage }

        let (faces, metadata) = try analyze(data, analyzer)
        guard !faces.isEmpty else { throw .noFace }

        // Nur bei genau einem Gesicht ist die Wahl eindeutig. Sonst entscheidet der Mensch.
        return try await save(data, sha256: sha256, url: url, capturedAt: metadata.capturedAt, faces: faces,
                              selectedFace: faces.count == 1 ? 0 : nil, isLearned: false)
    }

    private func save(_ data: Data, sha256: String, url: URL, capturedAt: Date?, faces: [AnalyzedFace],
                      selectedFace: Int?, isLearned: Bool) async throws(ReferenceImportFailure) -> ReferenceImage {
        let fileName = "\(UUID().uuidString).\(url.pathExtension.lowercased())"
        let target = directory.appending(path: fileName, directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: target, options: .atomic)
            return try await store.insertReference(
                fileName: fileName, originalName: url.lastPathComponent, sha256: sha256, capturedAt: capturedAt,
                year: capturedAt.map { Calendar(identifier: .gregorian).component(.year, from: $0) },
                modelKey: models.modelKey, faces: faces, selectedFace: selectedFace, isLearned: isLearned)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw .storage
        }
    }

    // MARK: Aus bestätigten Bildern lernen

    /// Übernimmt bestätigte Gesichter als Referenzen. Die Gesichter sind schon berechnet, das Bild wird nur kopiert.
    /// - Returns: Anzahl der übernommenen Bilder. Inzwischen geänderte oder fehlende Dateien werden ausgelassen.
    public func learn(_ faces: [LearnableFace], from source: URL) async throws -> Int {
        var added = 0
        for face in faces {
            guard let sha256 = face.item.sha256, try await !store.hasReference(sha256: sha256) else { continue }
            let url = source.appending(path: face.item.relativePath, directoryHint: .notDirectory)
            guard let data = try? AnalysisWorker.read(url), FileHash.sha256(data) == sha256 else { continue }
            _ = try await save(data, sha256: sha256, url: url, capturedAt: face.item.capturedAt, faces: face.faces,
                               selectedFace: face.faceIndex, isLearned: true)
            added += 1
        }
        return added
    }

    private func analyze(_ data: Data, _ analyzer: any FaceAnalyzing) throws(ReferenceImportFailure) -> ([AnalyzedFace], ImageMetadata) {
        do {
            let decoder = try ImageDecoder(data: data)
            let image = try decoder.decode(maximumSize: Self.profile.maximumDecodeSize)
            return (try analyzer.analyze(image, profile: Self.profile).faces, decoder.metadata)
        } catch let error as ImageError { throw .image(error) } catch let error as AnalyzerError { throw .analysis(error) } catch {
            throw .unreadable
        }
    }

    // MARK: Bearbeiten

    public func select(face: Int, for id: Int64) async throws { try await store.updateReference(id, selectedFace: face) }

    public func setYear(_ year: Int?, for id: Int64) async throws { try await store.updateReference(id, year: year) }

    public func remove(_ id: Int64) async throws {
        guard let fileName = try await store.deleteReference(id) else { return }
        try? FileManager.default.removeItem(at: directory.appending(path: fileName, directoryHint: .notDirectory))
    }

    // MARK: Modellwechsel

    /// Berechnet Embeddings neu, die fehlen oder von einer anderen Modellversion stammen.
    /// - Returns: Anzahl der neu berechneten Referenzen.
    @discardableResult
    public func refreshEmbeddings() async throws -> Int {
        let outdated = try await all().filter { $0.status == .needsAnalysis }
        guard !outdated.isEmpty else { return 0 }
        let analyzer = try await loadAnalyzer()
        for reference in outdated {
            let old = try await store.previousSelection(reference.id)
            guard let data = try? Data(contentsOf: fileURL(reference)),
                  let (faces, _) = try? analyze(data, analyzer) else {
                try await store.saveReferenceFaces(reference.id, faces: [], selectedFace: nil, modelKey: models.modelKey)
                continue
            }
            try await store.saveReferenceFaces(reference.id, faces: faces, selectedFace: Self.reselect(old, in: faces), modelKey: models.modelKey)
        }
        return outdated.count
    }

    /// Findet das früher gewählte Gesicht über seine Position wieder. Ohne klare Übereinstimmung muss neu gewählt werden.
    static func reselect(_ box: CGRect?, in faces: [AnalyzedFace]) -> Int? {
        guard let box else { return faces.count == 1 ? 0 : nil }
        return faces.firstIndex { face in
            let shared = face.box.intersection(box)
            guard !shared.isNull else { return false }
            let area = shared.width * shared.height
            return area / (face.box.width * face.box.height + box.width * box.height - area) > 0.5
        }
    }

    private func loadAnalyzer() async throws(ModelError) -> any FaceAnalyzing {
        if let analyzer, analyzer.key == models.modelKey { return analyzer.value }
        let loaded = try await models.load()
        do {
            let value = try makeAnalyzer(loaded)
            analyzer = (loaded.key, value)
            return value
        } catch {
            throw .corrupt(.detector)
        }
    }

    /// Entfernt alle eigenen Kopien von Referenzbildern.
    func eraseFiles() throws {
        if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: directory)
        }
    }
}
