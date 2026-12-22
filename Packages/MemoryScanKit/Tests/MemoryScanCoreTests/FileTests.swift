import Foundation
import ImageIO
import Testing
@testable import MemoryScanCore

struct SafeCopierTests {
    let temporary: TemporaryFolder
    let source: URL
    let destination: URL
    let copier = SafeCopier()

    init() throws {
        temporary = try TemporaryFolder()
        source = try temporary.folder("Quelle")
        destination = try temporary.folder("Ziel")
    }

    private func copy(_ path: String, _ data: Data, policy: CollisionPolicy = .keepBoth, copier: SafeCopier? = nil) async throws -> CopyOutcome {
        try await (copier ?? self.copier).copy(source.appending(path: path), sha256: FileHash.sha256(data), relativePath: path,
                                               to: destination, policy: policy, token: "1-1")
    }

    @Test func copiesByteForByteWithMetadata() async throws {
        let data = try TestImage.write(.person, to: source, "2012/Urlaub/Bild ä.jpg")
        let before = try fingerprint(source)
        #expect(try await copy("2012/Urlaub/Bild ä.jpg", data) == .copied(path: "2012/Urlaub/Bild ä.jpg"))

        let target = destination.appending(path: "2012/Urlaub/Bild ä.jpg")
        #expect(try Data(contentsOf: target) == data)
        let image = try #require(CGImageSourceCreateWithURL(target as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
        let gps = try #require(properties[kCGImagePropertyGPSDictionary] as? [CFString: Any])
        #expect(abs((gps[kCGImagePropertyGPSLatitude] as? Double ?? 0) - 52.52) < 0.001)
        let modified = { (url: URL) in try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date }
        #expect(try modified(target) == modified(source.appending(path: "2012/Urlaub/Bild ä.jpg")))
        #expect(try fingerprint(source) == before)
    }

    @Test func neverOverwritesAndKeepsBoth() async throws {
        let data = try TestImage.write(.person, to: source, "a.jpg")
        let foreign = Data("fremde Datei".utf8)
        try foreign.write(to: destination.appending(path: "a.jpg"))
        #expect(try await copy("a.jpg", data) == .copied(path: "a (2).jpg"))
        #expect(try Data(contentsOf: destination.appending(path: "a.jpg")) == foreign)
        #expect(try Data(contentsOf: destination.appending(path: "a (2).jpg")) == data)
        // Wiederholung erkennt die eigene Kopie, statt „a (3).jpg“ anzulegen.
        #expect(try await copy("a.jpg", data) == .alreadyPresent(path: "a (2).jpg"))
        #expect(fileNames(destination) == ["a.jpg", "a (2).jpg"])
    }

    @Test func detectsDifferentContentOfSameSize() async throws {
        let data = try TestImage.write(.person, to: source, "a.jpg")
        try Data(repeating: 1, count: data.count).write(to: destination.appending(path: "a.jpg"))
        #expect(try await copy("a.jpg", data) == .copied(path: "a (2).jpg"))
    }

    @Test func skipPolicyLeavesExistingFile() async throws {
        let data = try TestImage.write(.person, to: source, "a.jpg")
        try Data("x".utf8).write(to: destination.appending(path: "a.jpg"))
        #expect(try await copy("a.jpg", data, policy: .skip) == .skipped(path: "a.jpg"))
        #expect(fileNames(destination) == ["a.jpg"])
    }

    @Test func refusesChangedSource() async throws {
        let data = try TestImage.write(.person, to: source, "a.jpg")
        try TestImage.write(.stranger, to: source, "a.jpg")
        await #expect(throws: CopyError.contentChanged) { try await copy("a.jpg", data) }
        #expect(fileNames(destination).isEmpty, "Eine ungeprüfte Datei darf nicht liegen bleiben")
    }

    @Test func recoversFromAbandonedTemporaryFile() async throws {
        let data = try TestImage.write(.person, to: source, "a.jpg")
        try data.prefix(100).write(to: destination.appending(path: "\(SafeCopier.temporaryPrefix)1-1.partial"))
        #expect(try await copy("a.jpg", data) == .copied(path: "a.jpg"))
        #expect(fileNames(destination) == ["a.jpg"])
    }

    @Test func reportsFullDisk() async throws {
        let data = try TestImage.write(.person, to: source, "a.jpg")
        let full = SafeCopier(reserve: 1000, freeSpace: { _ in 900 })
        await #expect(throws: CopyError.insufficientSpace) { try await copy("a.jpg", data, copier: full) }
        #expect(fileNames(destination).isEmpty)
    }

    @Test func copiesLockedFiles() async throws {
        let data = try TestImage.write(.person, to: source, "a.jpg")
        let path = source.appending(path: "a.jpg").path
        #expect(chflags(path, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(path, 0) }
        #expect(try await copy("a.jpg", data) == .copied(path: "a.jpg"))
    }

    @Test func reportsMissingPermission() async throws {
        let data = try TestImage.write(.person, to: source, "a.jpg")
        chmod(destination.path, 0o555)
        await #expect(throws: CopyError.permissionDenied) { try await copy("a.jpg", data) }
        chmod(destination.path, 0o755)
    }

    @Test func rejectsPathsLeavingTheDestination() async throws {
        let data = try TestImage.write(.person, to: source, "a.jpg")
        await #expect(throws: CopyError.unsafePath) {
            try await copier.copy(source.appending(path: "a.jpg"), sha256: FileHash.sha256(data), relativePath: "../a.jpg",
                                  to: destination, policy: .keepBoth, token: "x")
        }
        // Symlink im Ziel, der zurück in die Quelle zeigt.
        try TestImage.write(.person, to: source, "sub/b.jpg")
        try FileManager.default.createSymbolicLink(at: destination.appending(path: "sub"), withDestinationURL: source)
        await #expect(throws: CopyError.unsafePath) { try await copy("sub/b.jpg", data) }
    }

    @Test func reportsMissingDestination() async throws {
        let data = try TestImage.write(.person, to: source, "a.jpg")
        try FileManager.default.removeItem(at: destination)
        await #expect(throws: CopyError.destinationUnavailable) { try await copy("a.jpg", data) }
        #expect(!FileManager.default.fileExists(atPath: destination.path), "Ein fehlendes Laufwerk darf nicht als Ordner entstehen")
    }
}

struct FolderTests {
    let temporary: TemporaryFolder
    init() throws { temporary = try TemporaryFolder() }

    @Test func detectsNestedFolders() throws {
        let source = try temporary.folder("Fotos")
        let inside = try temporary.folder("Fotos/Treffer")
        let other = try temporary.folder("Fotos-Treffer")
        #expect(throws: FolderConflict.same) { try FolderRelation.check(source: source, destination: source) }
        #expect(throws: FolderConflict.destinationInsideSource) { try FolderRelation.check(source: source, destination: inside) }
        #expect(throws: FolderConflict.sourceInsideDestination) { try FolderRelation.check(source: inside, destination: source) }
        #expect(throws: Never.self) { try FolderRelation.check(source: source, destination: other) }
        #expect(throws: FolderConflict.missing("fehlt")) {
            try FolderRelation.check(source: source, destination: temporary.url.appending(path: "fehlt"))
        }
    }

    @Test func detectsNestingThroughSymlinksAndCase() throws {
        let source = try temporary.folder("Fotos")
        let inside = try temporary.folder("Fotos/Treffer")
        let link = temporary.url.appending(path: "Verweis")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: inside)
        #expect(throws: FolderConflict.destinationInsideSource) { try FolderRelation.check(source: source, destination: link) }
        let otherCase = temporary.url.appending(path: "FOTOS")
        if FileManager.default.fileExists(atPath: otherCase.path) {
            #expect(throws: FolderConflict.same) { try FolderRelation.check(source: source, destination: otherCase) }
        }
    }

    @Test func scansOnlyMatchingFiles() throws {
        let root = try temporary.folder("Quelle")
        for path in ["b.JPG", "a.jpeg", "sub/c.png", ".versteckt.jpg", ".ordner/d.jpg", "Mediathek.photoslibrary/e.jpg", "notiz.txt", "film.mov"] {
            try TestImage.write(.person, to: root, path)
        }
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link.jpg"), withDestinationURL: root.appending(path: "a.jpeg"))
        let all = try #require(FolderScanner.scan(root, recursive: true, formats: Set(ImageFormat.allCases)))
        #expect(all.files.map(\.relativePath) == ["a.jpeg", "b.JPG", "sub/c.png"])
        #expect(all.ignoredFiles == 2)
        let flat = try #require(FolderScanner.scan(root, recursive: false, formats: [.jpeg]))
        #expect(flat.files.map(\.relativePath) == ["a.jpeg", "b.JPG"])
        #expect(FolderScanner.scan(root, recursive: true, formats: [.jpeg], isCancelled: { true }) == nil)
    }

    @Test func reportsUnreadableFolders() throws {
        let root = try temporary.folder("Quelle")
        try TestImage.write(.person, to: root, "offen/a.jpg")
        let locked = try temporary.folder("Quelle/gesperrt")
        chmod(locked.path, 0)
        defer { chmod(locked.path, 0o755) }
        let result = try #require(FolderScanner.scan(root, recursive: true, formats: [.jpeg]))
        #expect(result.files.count == 1)
        #expect(result.unreadableFolders.count == 1)
        #expect(result.unreadableFolders.first?.contains("gesperrt") == true)
    }

    @Test func samplesAreReproducible() {
        let files = (0..<500).map { ScannedFile(relativePath: String(format: "%04d.jpg", $0), byteCount: 1) }
        let first = FolderScanner.sample(files, count: 100, seed: 7)
        #expect(first == FolderScanner.sample(files, count: 100, seed: 7))
        #expect(first != FolderScanner.sample(files, count: 100, seed: 8))
        #expect(Set(first.map(\.relativePath)).count == 100)
        #expect(FolderScanner.sample(files, count: 900, seed: 7).count == 500)
    }
}

struct CSVTests {
    @Test func escapesSpecialCharacters() {
        #expect(CSVReport.escape("einfach.jpg") == "einfach.jpg")
        #expect(CSVReport.escape("a;b\"c") == "\"a;b\"\"c\"")
        #expect(CSVReport.escape("zwei\r\nZeilen") == "\"zwei\r\nZeilen\"")
    }
}
