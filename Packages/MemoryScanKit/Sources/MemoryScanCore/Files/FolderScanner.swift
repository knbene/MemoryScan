import Foundation
import Synchronization

public struct ScannedFile: Sendable, Equatable {
    public let relativePath: String
    public let byteCount: Int64
}

public struct ScanResult: Sendable, Equatable {
    public var files: [ScannedFile] = []
    public var ignoredFiles = 0
    public var unreadableFolders: [String] = []
}

public enum FolderScanner {
    /// Erfasst passende Bilder. Versteckte Dateien, Pakete (z. B. Fotos-Mediatheken) und Symlinks bleiben außen vor.
    /// `isCancelled` wird regelmäßig abgefragt; bei Abbruch ist das Ergebnis `nil`.
    public static func scan(_ root: URL, recursive: Bool, formats: Set<ImageFormat>,
                            isCancelled: () -> Bool = { false }) -> ScanResult? {
        let extensions = formats.reduce(into: Set<String>()) { $0.formUnion($1.fileExtensions) }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants, .producesRelativePathURLs]
        if !recursive { options.insert(.skipsSubdirectoryDescendants) }

        var result = ScanResult()
        let unreadable = Mutex<[String]>([])
        let rootPath = root.path(percentEncoded: false)
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), options: options,
            errorHandler: { url, _ in
                let path = url.path(percentEncoded: false)
                unreadable.withLock { $0.append(path.hasPrefix(rootPath) ? String(path.dropFirst(rootPath.count)) : url.lastPathComponent) }
                return true
            })
        else { return ScanResult(unreadableFolders: ["/"]) }

        var visited = 0
        while let url = enumerator.nextObject() as? URL {
            visited += 1
            if visited.isMultiple(of: 256), isCancelled() { return nil }
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                  values.isSymbolicLink != true else { continue }
            guard extensions.contains(url.pathExtension.lowercased()) else {
                result.ignoredFiles += 1
                continue
            }
            result.files.append(ScannedFile(relativePath: url.relativePath, byteCount: Int64(values.fileSize ?? 0)))
        }
        // Feste Reihenfolge, unabhängig vom Dateisystem.
        result.files.sort { $0.relativePath < $1.relativePath }
        result.unreadableFolders = unreadable.withLock { $0 }.sorted()
        return isCancelled() ? nil : result
    }

    /// Zieht eine reproduzierbare Zufallsstichprobe.
    static func sample(_ files: [ScannedFile], count: Int, seed: UInt64) -> [ScannedFile] {
        guard files.count > count else { return files }
        var generator = SplitMix64(state: seed)
        var pool = files
        for index in 0..<count {
            pool.swapAt(index, Int.random(in: index..<pool.count, using: &generator))
        }
        return pool.prefix(count).sorted { $0.relativePath < $1.relativePath }
    }
}

struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
