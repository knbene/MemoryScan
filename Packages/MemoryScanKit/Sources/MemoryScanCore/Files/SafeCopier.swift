import Darwin
import Foundation

public enum CopyError: Error, Sendable, Equatable {
    case insufficientSpace
    case destinationUnavailable
    case sourceUnavailable
    /// Die Quelldatei hat sich seit der Analyse geändert oder wurde fehlerhaft gelesen.
    case contentChanged
    case unsafePath
    case permissionDenied
    case io(Int32)
}

public enum CopyOutcome: Sendable, Equatable {
    case copied(path: String)
    case alreadyPresent(path: String)
    case skipped(path: String)
}

/// Kopiert Bilder unverändert und atomar. Überschreibt nie eine vorhandene Datei.
///
/// Ablauf: versteckte temporäre Datei schreiben, SHA-256 prüfen, dann mit `RENAME_EXCL` umbenennen.
/// Unter dem endgültigen Namen steht dadurch immer entweder nichts oder eine geprüfte, vollständige Datei.
public actor SafeCopier {
    static let temporaryPrefix = ".memoryscan-"
    static let maximumVariants = 10_000

    private let queue = DispatchSerialQueue(label: "MemoryScan.Copier", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Bleibt auf dem Zieldatenträger frei, damit das System arbeitsfähig bleibt.
    private let reserve: Int64
    private let freeSpace: @Sendable (URL) -> Int64?

    public init(reserve: Int64 = 500_000_000, freeSpace: @escaping @Sendable (URL) -> Int64? = SafeCopier.volumeFreeSpace) {
        self.reserve = reserve
        self.freeSpace = freeSpace
    }

    public static func volumeFreeSpace(_ url: URL) -> Int64? {
        var info = statfs()
        guard statfs(url.path(percentEncoded: false), &info) == 0 else { return nil }
        return Int64(info.f_bavail) * Int64(info.f_bsize)
    }

    /// - Parameter token: Eindeutig je Bild. Eine nach einem Absturz liegen gebliebene temporäre Datei wird damit wiedergefunden.
    public func copy(_ source: URL, sha256: String, relativePath: String, to root: URL,
                     policy: CollisionPolicy, token: String) throws(CopyError) -> CopyOutcome {
        guard isDirectory(root) else { throw .destinationUnavailable }
        guard let size = fileSize(source) else { throw .sourceUnavailable }
        let components = relativePath.split(separator: "/").map(String.init)
        guard let name = components.last, !relativePath.hasPrefix("/"),
              !components.contains(".."), !components.contains(".") else { throw .unsafePath }

        let subfolder = components.dropLast().joined(separator: "/")
        let folder = subfolder.isEmpty ? root : root.appending(path: subfolder, directoryHint: .isDirectory)
        try createFolder(folder, inside: root)

        func path(_ name: String) -> String { subfolder.isEmpty ? name : "\(subfolder)/\(name)" }

        var temporary: URL?
        defer { if let temporary { unlink(temporary.path(percentEncoded: false)) } }

        for variant in 1...Self.maximumVariants {
            let candidateName = Self.variantName(name, variant)
            let candidate = folder.appending(path: candidateName, directoryHint: .notDirectory)
            if exists(candidate) {
                if fileSize(candidate) == size, (try? FileHash.sha256(of: candidate)) == sha256 {
                    return .alreadyPresent(path: path(candidateName))
                }
                if policy == .skip { return .skipped(path: path(candidateName)) }
                continue
            }
            if temporary == nil {
                if let free = freeSpace(root), free < size + reserve { throw .insufficientSpace }
                let file = folder.appending(path: "\(Self.temporaryPrefix)\(token).partial", directoryHint: .notDirectory)
                unlink(file.path(percentEncoded: false))
                temporary = file
                try writeVerified(source, to: file, sha256: sha256)
            }
            guard let file = temporary else { throw .io(EIO) }
            switch renameExclusively(file, to: candidate) {
            case 0:
                temporary = nil
                return .copied(path: path(candidateName))
            case EEXIST:
                // Zwischen Prüfung und Umbenennen ist eine Datei entstanden: diesen Namen erneut prüfen.
                if fileSize(candidate) == size, (try? FileHash.sha256(of: candidate)) == sha256 {
                    return .alreadyPresent(path: path(candidateName))
                }
                if policy == .skip { return .skipped(path: path(candidateName)) }
            case let code: throw Self.map(code)
            }
        }
        throw .io(EEXIST)
    }

    /// Legt eine von der App erstellte Kopie in den Papierkorb, aber nur, wenn sie noch unverändert ist.
    public func withdraw(relativePath: String, sha256: String, from root: URL) -> Bool {
        guard !relativePath.split(separator: "/").contains("..") else { return false }
        let file = root.appending(path: relativePath, directoryHint: .notDirectory)
        guard (try? FileHash.sha256(of: file)) == sha256 else { return false }
        return (try? FileManager.default.trashItem(at: file, resultingItemURL: nil)) != nil
    }

    /// „IMG.jpg“, „IMG (2).jpg“, „IMG (3).jpg“ …
    static func variantName(_ name: String, _ variant: Int) -> String {
        guard variant > 1 else { return name }
        let text = name as NSString
        let suffix = text.pathExtension.isEmpty ? "" : ".\(text.pathExtension)"
        return "\(text.deletingPathExtension) (\(variant))\(suffix)"
    }

    // MARK: Einzelschritte

    private func writeVerified(_ source: URL, to file: URL, sha256: String) throws(CopyError) {
        let target = file.path(percentEncoded: false)
        // COPYFILE_CLONE erzeugt auf APFS einen platzsparenden Klon und kopiert sonst normal.
        let flags = copyfile_flags_t(COPYFILE_DATA | COPYFILE_XATTR | COPYFILE_STAT | COPYFILE_CLONE)
        guard copyfile(source.path(percentEncoded: false), target, nil, flags) == 0 else { throw Self.map(errno) }
        // Schreibschutz der Quelle nicht übernehmen, sonst ließe sich die Kopie nicht umbenennen.
        chflags(target, 0)
        var info = stat()
        if stat(target, &info) == 0 { chmod(target, info.st_mode | S_IRUSR | S_IWUSR) }

        let descriptor = open(target, O_RDONLY)
        guard descriptor >= 0 else { throw Self.map(errno) }
        let synced = fsync(descriptor)
        let code = errno
        close(descriptor)
        guard synced == 0 else { throw Self.map(code) }

        guard let actual = try? FileHash.sha256(of: file) else { throw .io(EIO) }
        guard actual == sha256 else { throw .contentChanged }
    }

    private func renameExclusively(_ source: URL, to destination: URL) -> Int32 {
        let (from, to) = (source.path(percentEncoded: false), destination.path(percentEncoded: false))
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return 0 }
        guard errno == ENOTSUP || errno == EINVAL else { return errno }
        // Dateisysteme ohne RENAME_EXCL (z. B. exFAT): link schlägt bei vorhandenem Ziel ebenfalls fehl.
        if link(from, to) == 0 {
            unlink(from)
            return 0
        }
        guard errno == ENOTSUP || errno == EPERM else { return errno }
        // Letzte Möglichkeit: Zielnamen exklusiv reservieren und die eigene leere Datei ersetzen.
        let reserved = open(to, O_CREAT | O_EXCL | O_WRONLY, 0o644)
        guard reserved >= 0 else { return errno }
        close(reserved)
        if rename(from, to) == 0 { return 0 }
        let code = errno
        unlink(to)
        return code
    }

    private func createFolder(_ folder: URL, inside root: URL) throws(CopyError) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
            throw Self.map(underlying.map { Int32($0.code) } ?? EIO)
        }
        // Ein Symlink im Zielordner darf nicht aus ihm hinausführen, etwa zurück in die Quelle.
        guard let real = FolderRelation.realPath(folder), let realRoot = FolderRelation.realPath(root),
              (real + "/").hasPrefix(realRoot + "/") else { throw .unsafePath }
    }

    private func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path(percentEncoded: false), &info) == 0
    }

    private func fileSize(_ url: URL) -> Int64? {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Int64(info.st_size)
    }

    private func isDirectory(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path(percentEncoded: false), &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private static func map(_ code: Int32) -> CopyError {
        switch code {
        case ENOSPC, EDQUOT: .insufficientSpace
        case EACCES, EPERM, EROFS: .permissionDenied
        case ENOENT, ENXIO, ENODEV: .sourceUnavailable
        default: .io(code)
        }
    }
}
