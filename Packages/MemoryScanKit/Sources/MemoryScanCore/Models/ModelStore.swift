import Foundation

public enum ModelInstallation: Sendable, Equatable {
    case missing
    case downloading(receivedBytes: Int64)
    case verifying
    case installed(version: String, installedAt: Date)
    /// Eine andere Version als im Katalog ist installiert.
    case outdated(installedVersion: String)
    case corrupt
    case failed(ModelError)

    public var isUsable: Bool {
        if case .installed = self { true } else { false }
    }

    public var isBusy: Bool {
        switch self {
        case .downloading, .verifying: true
        default: false
        }
    }
}

public struct ModelStatus: Sendable, Equatable, Identifiable {
    public let descriptor: ModelDescriptor
    public let installation: ModelInstallation
    public var id: ModelRole { descriptor.role }
}

/// Installiert, prüft und lädt die KI-Modelle. Ein Modell gilt nur dann als installiert,
/// wenn seine Datei genau die im Katalog hinterlegte Prüfsumme hat.
public actor ModelStore {
    struct Manifest: Codable {
        var version: String
        var sha256: String
        var fileName: String
        var installedAt: Date
    }

    public nonisolated let catalog: ModelCatalog
    private let directory: URL
    private let transport: any ModelTransport
    private var states: [ModelRole: ModelInstallation] = [:]
    private var tasks: [ModelRole: Task<Void, Never>] = [:]
    private var observers: [UUID: AsyncStream<[ModelStatus]>.Continuation] = [:]

    public init(directory: URL, catalog: ModelCatalog = .official, transport: any ModelTransport = HTTPSModelTransport()) {
        self.directory = directory
        self.catalog = catalog
        self.transport = transport
    }

    // MARK: Status

    public func statuses() -> [ModelStatus] {
        catalog.all.map { ModelStatus(descriptor: $0, installation: states[$0.role] ?? .missing) }
    }

    public func updates() -> AsyncStream<[ModelStatus]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = UUID()
            observers[id] = continuation
            continuation.yield(statuses())
            continuation.onTermination = { _ in Task { await self.removeObserver(id) } }
        }
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }

    private func set(_ state: ModelInstallation, for role: ModelRole) {
        guard states[role] != state else { return }
        states[role] = state
        let current = statuses()
        observers.values.forEach { $0.yield(current) }
    }

    /// Prüft alle installierten Dateien vollständig nach.
    @discardableResult
    public func verifyAll() -> [ModelStatus] {
        for descriptor in catalog.all where tasks[descriptor.role] == nil {
            set(inspect(descriptor), for: descriptor.role)
        }
        return statuses()
    }

    private func inspect(_ descriptor: ModelDescriptor) -> ModelInstallation {
        let folder = folder(for: descriptor.role)
        guard FileManager.default.fileExists(atPath: folder.path) else { return .missing }
        guard let data = try? Data(contentsOf: folder.appending(path: "manifest.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data)
        else { return .corrupt }
        guard manifest.version == descriptor.version else { return .outdated(installedVersion: manifest.version) }
        let file = folder.appending(path: descriptor.fileName)
        guard (try? FileHash.sha256(of: file)) == descriptor.sha256 else { return .corrupt }
        return .installed(version: manifest.version, installedAt: manifest.installedAt)
    }

    // MARK: Installation

    /// Lädt ein Modell und ersetzt eine vorhandene Installation erst nach bestandener Prüfung.
    public func install(_ role: ModelRole) async {
        if let running = tasks[role] { return await running.value }
        let descriptor = catalog[role]
        let task = Task { await self.performInstall(descriptor) }
        tasks[role] = task
        await task.value
        tasks[role] = nil
    }

    public func installMissing() async {
        for descriptor in catalog.all where !(states[descriptor.role]?.isUsable ?? false) {
            await install(descriptor.role)
            // Nach einem Abbruch nicht mit dem nächsten Modell weitermachen.
            if states[descriptor.role]?.isUsable != true { return }
        }
    }

    public func cancel(_ role: ModelRole) { tasks[role]?.cancel() }

    public func remove(_ role: ModelRole) async {
        if let running = tasks[role] {
            running.cancel()
            await running.value
        }
        try? FileManager.default.removeItem(at: folder(for: role))
        set(inspect(catalog[role]), for: role)
    }

    private func performInstall(_ descriptor: ModelDescriptor) async {
        let staging = directory.appending(path: ".staging-\(descriptor.role.rawValue)-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        set(.downloading(receivedBytes: 0), for: descriptor.role)
        do {
            try prepare(staging, for: descriptor)
            let file = staging.appending(path: descriptor.fileName)
            let (events, continuation) = AsyncStream.makeStream(of: Int64.self, bufferingPolicy: .bufferingNewest(1))
            let observer = Task {
                for await bytes in events { self.reportProgress(bytes, for: descriptor.role) }
            }
            defer { observer.cancel() }
            do {
                defer { continuation.finish() }
                try await transport.download(descriptor.url, to: file, maximumBytes: descriptor.byteCount) { continuation.yield($0) }
            }
            await observer.value
            if Task.isCancelled { throw ModelError.cancelled }
            set(.verifying, for: descriptor.role)
            try activate(staging, file: file, descriptor: descriptor)
            set(inspect(descriptor), for: descriptor.role)
        } catch let error as ModelError where error == .cancelled {
            set(inspect(descriptor), for: descriptor.role)
        } catch {
            set(.failed(error as? ModelError ?? .io(error.localizedDescription)), for: descriptor.role)
        }
    }

    private func reportProgress(_ bytes: Int64, for role: ModelRole) {
        guard case .downloading = states[role] else { return }
        set(.downloading(receivedBytes: bytes), for: role)
    }

    private func prepare(_ staging: URL, for descriptor: ModelDescriptor) throws {
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = values?.volumeAvailableCapacityForImportantUsage, free > 0, free < descriptor.byteCount * 2 {
            throw ModelError.insufficientSpace
        }
    }

    private func activate(_ staging: URL, file: URL, descriptor: ModelDescriptor) throws {
        let size = try Int64(FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int ?? 0)
        guard size == descriptor.byteCount else {
            throw ModelError.sizeMismatch(expected: descriptor.byteCount, actual: size)
        }
        guard try FileHash.sha256(of: file) == descriptor.sha256 else { throw ModelError.checksumMismatch }
        let manifest = Manifest(version: descriptor.version, sha256: descriptor.sha256,
                                fileName: descriptor.fileName, installedAt: .now)
        try JSONEncoder().encode(manifest).write(to: staging.appending(path: "manifest.json"), options: .atomic)
        let target = folder(for: descriptor.role)
        if FileManager.default.fileExists(atPath: target.path) {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(at: staging, to: target)
        }
    }

    // MARK: Laden

    /// Kennung aller Embeddings, die mit dem aktuellen Katalog entstehen.
    public nonisolated var modelKey: String { Self.modelKey(catalog) }

    static func modelKey(_ catalog: ModelCatalog) -> String {
        "yunet-\(catalog.detector.sha256.prefix(12))+sface-\(catalog.recognizer.sha256.prefix(12))"
    }

    /// Liest die Modelle und prüft genau die Bytes, die danach an OpenCV gehen.
    public func load() throws(ModelError) -> LoadedModels {
        LoadedModels(detector: try verifiedData(.detector), recognizer: try verifiedData(.recognizer), key: modelKey)
    }

    private func verifiedData(_ role: ModelRole) throws(ModelError) -> Data {
        let descriptor = catalog[role]
        let file = folder(for: role).appending(path: descriptor.fileName)
        guard let data = try? Data(contentsOf: file) else {
            set(inspect(descriptor), for: role)
            throw .notInstalled(role)
        }
        guard FileHash.sha256(data) == descriptor.sha256 else {
            set(.corrupt, for: role)
            throw .corrupt(role)
        }
        return data
    }

    private func folder(for role: ModelRole) -> URL {
        directory.appending(path: role.rawValue, directoryHint: .isDirectory)
    }
}
