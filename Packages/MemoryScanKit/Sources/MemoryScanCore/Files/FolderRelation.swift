import Darwin
import Foundation

public enum FolderConflict: Error, Sendable, Equatable {
    case same
    case destinationInsideSource
    case sourceInsideDestination
    case missing(String)
}

/// Prüft, ob zwei Ordner ineinander liegen. Vergleicht Volume und Inode statt Pfadtexte,
/// damit Symlinks, Groß-/Kleinschreibung und Unicode-Varianten nicht täuschen.
public enum FolderRelation {
    private struct Identity: Hashable { let device: dev_t; let inode: ino_t }

    private static func identity(_ path: String) -> Identity? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Identity(device: info.st_dev, inode: info.st_ino)
    }

    /// Kennungen des Ordners und aller übergeordneten Ordner.
    private static func chain(_ url: URL) -> [Identity]? {
        guard let resolved = realPath(url) else { return nil }
        var path = resolved
        var result: [Identity] = []
        while true {
            // In der Sandbox können übergeordnete Ordner unlesbar sein. stat funktioniert dort trotzdem.
            if let identity = identity(path) { result.append(identity) }
            if path == "/" || path.isEmpty { break }
            path = (path as NSString).deletingLastPathComponent
        }
        return result.isEmpty ? nil : result
    }

    static func realPath(_ url: URL) -> String? {
        guard let resolved = realpath(url.path(percentEncoded: false), nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    public static func check(source: URL, destination: URL) throws(FolderConflict) {
        guard let sourceChain = chain(source), let sourceID = sourceChain.first else { throw .missing(source.lastPathComponent) }
        guard let destinationChain = chain(destination), let destinationID = destinationChain.first else {
            throw .missing(destination.lastPathComponent)
        }
        if sourceID == destinationID { throw .same }
        if destinationChain.contains(sourceID) { throw .destinationInsideSource }
        if sourceChain.contains(destinationID) { throw .sourceInsideDestination }
        // Zusätzlich über den aufgelösten Pfad, falls ein übergeordneter Ordner nicht abfragbar war.
        if let a = realPath(source), let b = realPath(destination) {
            if (b + "/").hasPrefix(a + "/") { throw .destinationInsideSource }
            if (a + "/").hasPrefix(b + "/") { throw .sourceInsideDestination }
        }
    }
}
