import Foundation

/// Löscht gespeicherte Daten der App. Bekommt bewusst keine Ordner des Benutzers übergeben.
public struct DataEraser: Sendable {
    private let store: Store
    private let references: ReferenceLibrary

    public init(store: Store, references: ReferenceLibrary) {
        self.store = store
        self.references = references
    }

    public func erase(_ kinds: Set<Store.Erasable>) async throws {
        try await store.erase(kinds)
        if kinds.contains(.references) { try await references.eraseFiles() }
    }
}
