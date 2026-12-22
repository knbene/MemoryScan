import Foundation
import Synchronization
import Testing
@testable import MemoryScanCore

/// Liefert vorgegebene Bytes statt eines Downloads.
final class StubTransport: ModelTransport {
    private let state: Mutex<(responses: [URL: Result<Data, ModelError>], requests: Int)>
    let blocks: Bool

    init(_ responses: [URL: Result<Data, ModelError>], blocks: Bool = false) {
        state = Mutex((responses, 0))
        self.blocks = blocks
    }

    var requests: Int { state.withLock(\.requests) }
    func respond(to url: URL, with result: Result<Data, ModelError>) { state.withLock { $0.responses[url] = result } }

    func download(_ url: URL, to destination: URL, maximumBytes: Int64, progress: @escaping @Sendable (Int64) -> Void) async throws(ModelError) {
        let response = state.withLock { state in
            state.requests += 1
            return state.responses[url] ?? .failure(.http(404))
        }
        if blocks {
            progress(1)
            try? await Task.sleep(for: .seconds(60))
            if Task.isCancelled { throw .cancelled }
        }
        let data = try response.get()
        progress(Int64(data.count))
        do { try data.write(to: destination) } catch { throw .io("") }
    }
}

struct FakeModels {
    let detector = Data("Detektor".utf8)
    let recognizer = Data("Erkenner".utf8)
    var catalog: ModelCatalog { Self.catalog(detector, recognizer, version: "1") }

    static func catalog(_ detector: Data, _ recognizer: Data, version: String) -> ModelCatalog {
        func descriptor(_ role: ModelRole, _ data: Data) -> ModelDescriptor {
            let url = URL(string: "https://media.githubusercontent.com/\(role.rawValue)-\(version)")!
            return ModelDescriptor(role: role, name: role.rawValue, version: version, fileName: "\(role.rawValue).onnx", url: url,
                                   byteCount: Int64(data.count), sha256: FileHash.sha256(data), license: "Test", licenseURL: url, sourceURL: url)
        }
        return ModelCatalog(detector: descriptor(.detector, detector), recognizer: descriptor(.recognizer, recognizer))
    }

    var transport: StubTransport {
        StubTransport([catalog.detector.url: .success(detector), catalog.recognizer.url: .success(recognizer)])
    }
}

struct ModelStoreTests {
    let temporary: TemporaryFolder
    let fake = FakeModels()
    var directory: URL { temporary.url.appending(path: "Modelle", directoryHint: .isDirectory) }

    init() throws { temporary = try TemporaryFolder() }

    private func installation(_ store: ModelStore, _ role: ModelRole) async -> ModelInstallation? {
        await store.statuses().first { $0.id == role }?.installation
    }

    @Test func installsAndLoadsVerifiedModels() async throws {
        let store = ModelStore(directory: directory, catalog: fake.catalog, transport: fake.transport)
        await store.verifyAll()
        #expect(await installation(store, .detector) == .missing)
        await #expect(throws: ModelError.notInstalled(.detector)) { try await store.load() }
        await store.installMissing()
        let loaded = try await store.load()
        #expect(loaded.detector == fake.detector && loaded.recognizer == fake.recognizer)
        #expect(loaded.key == store.modelKey)

        // Neustart ohne Netz: alles bleibt nutzbar.
        let offline = ModelStore(directory: directory, catalog: fake.catalog, transport: StubTransport([:]))
        #expect(await offline.verifyAll().allSatisfy(\.installation.isUsable))
        _ = try await offline.load()
    }

    @Test func rejectsManipulatedDownload() async throws {
        let transport = fake.transport
        transport.respond(to: fake.catalog.detector.url, with: .success(Data("Detektos".utf8)))
        let store = ModelStore(directory: directory, catalog: fake.catalog, transport: transport)
        await store.install(.detector)
        #expect(await installation(store, .detector) == .failed(.checksumMismatch))
        transport.respond(to: fake.catalog.detector.url, with: .success(Data("kurz".utf8)))
        await store.install(.detector)
        #expect(await installation(store, .detector) == .failed(.sizeMismatch(expected: 8, actual: 4)))
        #expect(fileNames(directory).isEmpty, "Von einem abgelehnten Download darf nichts übrig bleiben")
    }

    @Test func failedRepairKeepsWorkingModel() async throws {
        let transport = fake.transport
        let store = ModelStore(directory: directory, catalog: fake.catalog, transport: transport)
        await store.installMissing()
        transport.respond(to: fake.catalog.detector.url, with: .failure(.offline))
        await store.install(.detector)
        #expect(await installation(store, .detector) == .failed(.offline))
        #expect(try await store.load().detector == fake.detector)
    }

    @Test func detectsAndRepairsDamage() async throws {
        let store = ModelStore(directory: directory, catalog: fake.catalog, transport: fake.transport)
        await store.installMissing()
        try Data("defekt!!".utf8).write(to: directory.appending(path: "recognizer/recognizer.onnx"))
        await #expect(throws: ModelError.corrupt(.recognizer)) { try await store.load() }
        #expect(await installation(store, .recognizer) == .corrupt)
        await store.installMissing()
        #expect(try await store.load().recognizer == fake.recognizer)
    }

    @Test func cancelsAndRestartsDownload() async throws {
        let blocking = StubTransport([fake.catalog.detector.url: .success(fake.detector)], blocks: true)
        let store = ModelStore(directory: directory, catalog: fake.catalog, transport: blocking)
        async let install: Void = store.install(.detector)
        try await eventually("Download startet nicht") {
            if case .downloading(let bytes) = await installation(store, .detector) { bytes > 0 } else { false }
        }
        await store.cancel(.detector)
        await install
        #expect(await installation(store, .detector) == .missing)
        let retry = ModelStore(directory: directory, catalog: fake.catalog, transport: fake.transport)
        await retry.install(.detector)
        #expect(await installation(retry, .detector)?.isUsable == true)
    }

    @Test func recognizesOutdatedVersion() async throws {
        await ModelStore(directory: directory, catalog: fake.catalog, transport: fake.transport).installMissing()
        let newer = FakeModels.catalog(Data("Detektor 2".utf8), Data("Erkenner 2".utf8), version: "2")
        let transport = StubTransport([newer.detector.url: .success(Data("Detektor 2".utf8)), newer.recognizer.url: .success(Data("Erkenner 2".utf8))])
        let store = ModelStore(directory: directory, catalog: newer, transport: transport)
        await store.verifyAll()
        #expect(await installation(store, .detector) == .outdated(installedVersion: "1"))
        await store.installMissing()
        #expect(try await store.load().detector == Data("Detektor 2".utf8))
        #expect(ModelStore.modelKey(newer) != ModelStore.modelKey(fake.catalog))
    }

    @Test func removesModel() async throws {
        let store = ModelStore(directory: directory, catalog: fake.catalog, transport: fake.transport)
        await store.installMissing()
        await store.remove(.detector)
        #expect(await installation(store, .detector) == .missing)
        #expect(await installation(store, .recognizer)?.isUsable == true)
    }

    @Test func onlyTrustsPinnedSources() async throws {
        for text in ["http://media.githubusercontent.com/x", "https://example.com/x", "https://media.githubusercontent.com.example.com/x"] {
            #expect(!HTTPSModelTransport.isTrusted(try #require(URL(string: text))))
        }
        await #expect(throws: ModelError.untrustedHost("example.com")) {
            try await HTTPSModelTransport().download(URL(string: "https://example.com/x")!, to: directory, maximumBytes: 1) { _ in }
        }
        for descriptor in ModelCatalog.official.all {
            #expect(HTTPSModelTransport.isTrusted(descriptor.url))
            #expect(descriptor.url.path().contains(ModelCatalog.zooCommit), "Adresse muss auf einen festen Commit zeigen")
            #expect(descriptor.sha256.count == 64)
        }
    }
}
