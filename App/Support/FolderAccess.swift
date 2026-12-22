import AppKit
import MemoryScanCore

/// Ein vom Benutzer freigegebener Ordner, der einen Neustart übersteht.
nonisolated struct FolderReference: Codable, Equatable, Sendable {
    var path: String
    var bookmark: Data

    var name: String { URL(filePath: path).lastPathComponent }
    var displayPath: String { Format.path(path) }

    enum Purpose { case source, destination }

    /// Für die Quelle wird nur Lesezugriff gespeichert. Danach verhindert macOS selbst jedes Schreiben.
    init(url: URL, purpose: Purpose) throws {
        path = url.path(percentEncoded: false)
        let options: URL.BookmarkCreationOptions = purpose == .source
            ? [.withSecurityScope, .securityScopeAllowOnlyReadAccess] : [.withSecurityScope]
        bookmark = try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    init?(path: String?, bookmark: Data?) {
        guard let path, let bookmark else { return nil }
        self.path = path
        self.bookmark = bookmark
    }
}

/// Hält den Zugriff auf einen Ordner offen, solange dieses Objekt lebt.
nonisolated final class FolderAccess: Sendable {
    let url: URL
    private let isScoped: Bool

    init?(_ reference: FolderReference?) {
        guard let reference else { return nil }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: reference.bookmark, options: [.withSecurityScope], relativeTo: nil,
                                 bookmarkDataIsStale: &isStale) else { return nil }
        self.url = url
        isScoped = url.startAccessingSecurityScopedResource()
    }

    deinit { if isScoped { url.stopAccessingSecurityScopedResource() } }
}

/// Zugriff auf alle Ordner eines Auftrags.
nonisolated final class JobFolders: Sendable {
    let source: FolderAccess
    let confirmed: FolderAccess?
    let uncertain: FolderAccess?

    init?(_ configuration: JobConfiguration) {
        guard let source = FolderAccess(FolderReference(path: configuration.sourcePath, bookmark: configuration.sourceBookmark)) else { return nil }
        self.source = source
        confirmed = FolderAccess(FolderReference(path: configuration.destinationPath, bookmark: configuration.destinationBookmark))
        uncertain = FolderAccess(FolderReference(path: configuration.uncertainPath, bookmark: configuration.uncertainBookmark))
    }

    var runnerFolders: JobRunner.Folders { .init(source: source.url, confirmed: confirmed?.url, uncertain: uncertain?.url) }
}

enum FolderPicker {
    static func chooseFolder(message: String, prompt: String, canCreate: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = canCreate
        panel.message = message
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func chooseImages() -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.message = String(localized: "Wähle Bilder, auf denen du gut zu erkennen bist. Am besten mehrere aus jedem Lebensjahr.")
        panel.prompt = String(localized: "Hinzufügen")
        return panel.runModal() == .OK ? panel.urls : []
    }
}
