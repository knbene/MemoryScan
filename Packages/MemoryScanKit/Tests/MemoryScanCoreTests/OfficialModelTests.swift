import Foundation
import Testing
@testable import MemoryScanCore

/// Prüfen die echten Modelle. Sie laufen nur, wenn die Modelle vorhanden sind (`memoryscan-cli install`),
/// damit die Testsuite selbst nie ins Netz geht.
private let modelsDirectory = URL(filePath: ProcessInfo.processInfo.environment["MEMORYSCAN_MODELS"]
    ?? URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../.build/models").standardizedFileURL.path)
private let portraits = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../TestData/nasa/single").standardizedFileURL
private let modelsAvailable = FileManager.default.fileExists(atPath: modelsDirectory.appending(path: "recognizer/manifest.json").path)
private let portraitsAvailable = modelsAvailable && FileManager.default.fileExists(atPath: portraits.path)

struct OfficialModelTests {
    private func analyzer() async throws -> FaceAnalyzer {
        try FaceAnalyzer(models: try await ModelStore(directory: modelsDirectory).load())
    }

    @Test(.enabled(if: modelsAvailable, "Modelle nicht installiert")) func plainImageHasNoFace() async throws {
        let analyzer = try await analyzer()
        for profile in AnalysisProfile.allCases {
            let image = try ImageDecoder(data: TestImage.data(.empty, width: 900, height: 700)).decode(maximumSize: profile.maximumDecodeSize)
            #expect(try analyzer.analyze(image, profile: profile).faces.isEmpty)
        }
    }

    @Test func brokenModelIsRejected() {
        #expect(throws: AnalyzerError.self) {
            try FaceAnalyzer(models: LoadedModels(detector: Data("x".utf8), recognizer: Data("y".utf8), key: "x"))
        }
    }

    private func portrait(_ path: String) throws -> Data { try Data(contentsOf: portraits.appending(path: path)) }

    @Test(.enabled(if: portraitsAvailable, "Testporträts nicht vorhanden")) func recognizesPersonAcrossYears() async throws {
        let analyzer = try await analyzer()
        func embedding(_ path: String) throws -> Embedding {
            let image = try ImageDecoder(data: portrait(path)).decode(maximumSize: 1600)
            return try #require(try analyzer.analyze(image, profile: .balanced).faces.first).embedding
        }
        let (old, new, other) = (try embedding("wilson/s97-10246.jpg"), try embedding("wilson/NHQ202009160005.jpg"), try embedding("kelly/S99-05705.jpg"))
        #expect(old.similarity(to: new) > Thresholds.openCVReference)
        #expect(old.similarity(to: other) < Thresholds.openCVReference)
        #expect(try embedding("wilson/s97-10246.jpg") == old, "Gleiches Bild muss exakt dasselbe Embedding liefern")
    }

    /// Ein seitlich liegender Scan ohne EXIF-Hinweis muss trotzdem erkannt werden, und der Rahmen muss an der richtigen Stelle sitzen.
    @Test(.enabled(if: portraitsAvailable, "Testporträts nicht vorhanden"), arguments: ["kelly/S99-05705.jpg", "wilson/s97-10246.jpg", "koch/iss059e087869.jpg"], 1...3)
    func findsFacesInRotatedScans(path: String, turns: Int) async throws {
        let analyzer = try await analyzer()
        let upright = try ImageDecoder(data: portrait(path)).decode(maximumSize: 1600)
        let rotated = try #require(FaceAnalyzer.rotate(upright, quarterTurns: turns))
        let original = try #require(try analyzer.analyze(upright, profile: .balanced).faces.first)
        let found = try #require(try analyzer.analyze(rotated, profile: .balanced).faces.first)
        #expect(original.embedding.similarity(to: found.embedding) > 0.9)
        // `unrotate` mit der Gegendrehung bildet den Rahmen des Originals auf das gedrehte Bild ab.
        let expected = FaceAnalyzer.unrotate(original.box, quarterTurns: 4 - turns)
        #expect(abs(expected.midX - found.box.midX) < 0.08 && abs(expected.midY - found.box.midY) < 0.08)
    }
}
