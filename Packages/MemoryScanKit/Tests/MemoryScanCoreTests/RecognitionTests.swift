import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import MemoryScanCore

private let reference = ReferenceEmbedding(referenceID: 1, year: 2010, embedding: .reference)
private let thresholds = Thresholds(match: 0.46, uncertain: 0.32)

struct ClassifierTests {
    @Test(arguments: [
        (Scene.person, Outcome.match), (.similar, .uncertain), (.stranger, .noMatch),
        (.empty, .noFace), (.tinyPerson, .uncertain), (.group, .match),
    ])
    func classifiesScenes(scene: Scene, expected: Outcome) {
        let result = Classifier.classify(faces: scene.faces, references: [reference], thresholds: thresholds)
        #expect(result.outcome == expected)
    }

    @Test func thresholdsAreInclusive() {
        func outcome(_ similarity: Double) -> Outcome {
            let exact = Classifier.matches(faces: [.make(similarity: similarity)], references: [reference])[0].similarity
            return Classifier.classify(faces: [.make(similarity: similarity)], references: [reference],
                                       thresholds: Thresholds(match: exact, uncertain: exact)).outcome
        }
        #expect(outcome(0.46) == .match)
    }

    @Test func unassessableFacesNeverProduceCertainResults() {
        let tiny = AnalyzedFace.make(similarity: 0.95, pixelSize: 10)
        let vague = AnalyzedFace.make(similarity: 0.95, confidence: 0.62)
        for face in [tiny, vague] {
            #expect(Classifier.classify(faces: [face], references: [reference], thresholds: thresholds).outcome == .uncertain)
        }
        // Unähnlich und nicht auswertbar: kein sicheres „Kein Treffer“.
        let unknown = Classifier.classify(faces: [.make(similarity: 0.0, pixelSize: 10)], references: [reference], thresholds: thresholds)
        #expect(unknown.outcome == .noFace)
        #expect(unknown.hasUnassessableFaces)
    }

    @Test func groupReportsTheMatchingFace() {
        let result = Classifier.classify(faces: Scene.group.faces, references: [reference], thresholds: thresholds)
        #expect(result.best?.faceIndex == 1)
    }

    @Test func bestReferenceWinsRegardlessOfOrder() {
        let other = ReferenceEmbedding(referenceID: 2, year: 2016, embedding: .withSimilarity(0.5))
        let face = AnalyzedFace.make(similarity: 0.5)
        for references in [[reference, other], [other, reference]] {
            #expect(Classifier.classify(faces: [face], references: references, thresholds: thresholds).best?.referenceID == 2)
        }
    }

    @Test func thresholdsStayOrderedAndInRange() {
        let swapped = Thresholds(match: 0.3, uncertain: 0.6)
        #expect(swapped.uncertain <= swapped.match)
        #expect(Thresholds(match: .nan, uncertain: .nan).match == Thresholds.allowedRange.upperBound)
        #expect(Thresholds(match: 5, uncertain: -5) == Thresholds(match: 0.9, uncertain: 0.1))
    }

    @Test func embeddingRejectsInvalidData() {
        #expect(Embedding(data: Data(count: 12)) == nil)
        #expect(Embedding([Float](repeating: 0, count: 128)) == nil)
        #expect(Embedding([Float](repeating: .nan, count: 128)) == nil)
        #expect(Embedding(data: Embedding.reference.data) == .reference)
    }
}

struct CalibrationTests {
    @Test func suggestsThresholdAboveTheMostSimilarStranger() throws {
        let samples = [0.7, 0.66, 0.6, 0.55, 0.41].map { CalibrationSample(similarity: $0, isPerson: true) }
            + [0.1, 0.05, 0.2, 0.3, 0.35].map { CalibrationSample(similarity: $0, isPerson: false) }
        let report = CalibrationAdvisor.evaluate(samples, current: thresholds)
        let suggestion = try #require(report.suggestion)
        #expect(suggestion.thresholds.match > 0.35)
        #expect(suggestion.expected.falseMatches == 0)
        #expect(suggestion.expected.missed == 0)
        #expect(report.current.correctMatches == 4)
        #expect(report.current.toReview == 2)
    }

    /// Trennen sich die Testbilder perfekt, bleibt der Vorschlag trotzdem vorsichtig.
    @Test func keepsReviewZoneEvenWhenSamplesSeparatePerfectly() throws {
        let samples = [0.9, 0.85, 0.8, 0.75, 0.7].map { CalibrationSample(similarity: $0, isPerson: true) }
            + [0.0, 0.01, 0.02, 0.03, 0.05].map { CalibrationSample(similarity: $0, isPerson: false) }
        let thresholds = try #require(CalibrationAdvisor.evaluate(samples, current: thresholds).suggestion).thresholds
        #expect(thresholds.match >= 0.40)
        #expect(thresholds.match - thresholds.uncertain >= 0.0999)
    }

    @Test func refusesToSuggestFromTooFewSamples() {
        let samples = [CalibrationSample(similarity: 0.8, isPerson: true), CalibrationSample(similarity: 0.1, isPerson: false)]
        #expect(CalibrationAdvisor.evaluate(samples, current: thresholds).suggestion == nil)
    }

    @Test func countsPeopleWithoutDetectableFace() {
        let samples = [CalibrationSample(similarity: nil, isPerson: true)]
        let report = CalibrationAdvisor.evaluate(samples, current: thresholds)
        #expect(report.positivesWithoutScore == 1)
        #expect(report.current.missed == 1)
    }
}

struct ThumbnailTests {
    @Test func scalesAndAppliesOrientation() throws {
        let folder = try TemporaryFolder()
        let file = folder.url.appending(path: "a.jpg")
        try TestImage.data(.person, width: 400, height: 200, orientation: 6).write(to: file)
        let image = try #require(Thumbnail.image(at: file, maximumSize: 100))
        #expect(image.width == 50 && image.height == 100)
    }

    @Test func returnsNothingForBrokenFiles() throws {
        let folder = try TemporaryFolder()
        let file = folder.url.appending(path: "a.jpg")
        try Data("kein Bild".utf8).write(to: file)
        #expect(Thumbnail.image(at: file, maximumSize: 100) == nil)
        #expect(Thumbnail.image(at: folder.url.appending(path: "fehlt.jpg"), maximumSize: 100) == nil)
    }

    /// Auch am Bildrand bleibt der Ausschnitt im Bild.
    @Test(arguments: [CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), CGRect(x: 0, y: 0, width: 0.3, height: 0.3), CGRect(x: 0.9, y: 0.9, width: 0.3, height: 0.3)])
    func cropsFaceInsideImage(box: CGRect) throws {
        let folder = try TemporaryFolder()
        let file = folder.url.appending(path: "a.png")
        try TestImage.data(.person, type: .png, width: 200, height: 200).write(to: file)
        let image = try #require(Thumbnail.image(at: file, maximumSize: 200))
        let face = try #require(Thumbnail.face(in: image, box: box))
        #expect(face.width > 0 && face.width <= 200 && face.height <= 200)
    }
}

struct ImageDecoderTests {
    @Test(arguments: [UTType.jpeg, .png, .heic, .tiff, .bmp])
    func decodesFormats(type: UTType) throws {
        let image = try ImageDecoder(data: TestImage.data(.person, type: type)).decode(maximumSize: 1600)
        #expect(image.width == 64 && image.height == 48)
        #expect(Scene.recognize(image) == .person)
    }

    /// ImageIO kann WebP lesen, aber nicht schreiben. Deshalb ein fertiges Bild mit einem Pixel.
    @Test func decodesWebP() throws {
        let data = try #require(Data(base64Encoded: "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA"))
        let image = try ImageDecoder(data: data).decode(maximumSize: 1600)
        #expect(image.width == 1 && image.height == 1)
    }

    /// Oben links rot, Rest blau: Nach dem Anwenden der Ausrichtung muss die Ecke an der richtigen Stelle liegen.
    @Test(arguments: [(1, 0, 0), (3, 1, 1), (6, 1, 0), (8, 0, 1)])
    func appliesOrientation(orientation: Int, cornerX: Int, cornerY: Int) throws {
        let context = CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 20, width: 40, height: 20))
        let decoder = try ImageDecoder(data: TestImage.encode(context.makeImage()!, type: .png, orientation: orientation))
        let image = try decoder.decode(maximumSize: 1600)
        let swaps = orientation >= 5
        #expect(image.width == (swaps ? 40 : 80) && image.height == (swaps ? 80 : 40))
        #expect(decoder.metadata.width == image.width && decoder.metadata.height == image.height)
        let x = cornerX == 0 ? image.width / 4 : image.width * 3 / 4
        let y = cornerY == 0 ? image.height / 4 : image.height * 3 / 4
        #expect(image.pixels[y * image.bytesPerRow + x * 4 + 2] > 200, "Rot liegt an der falschen Stelle")
    }

    @Test func rejectsDamagedFiles() {
        let jpeg = TestImage.data(.person, width: 800, height: 600)
        #expect(throws: ImageError.empty) { try ImageDecoder(data: Data()) }
        #expect(throws: ImageError.notAnImage) { try ImageDecoder(data: Data("kein Bild".utf8)) }
        #expect(throws: ImageError.truncated) { try ImageDecoder(data: jpeg.prefix(jpeg.count * 2 / 3)) }
        #expect(throws: ImageError.self) { try ImageDecoder(data: jpeg.prefix(20)).decode(maximumSize: 100) }
    }

    @Test func acceptsTrailingDataAfterJPEG() throws {
        #expect(try ImageDecoder(data: TestImage.data(.person) + Data(repeating: 7, count: 5000)).metadata.width == 64)
    }

    @Test func readsCaptureDate() throws {
        let date = try #require(try ImageDecoder(data: TestImage.data(.person, date: "2009:12:24 18:05:09")).metadata.capturedAt)
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        #expect([parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second] == [2009, 12, 24, 18, 5, 9])
        #expect(ImageDecoder.parseEXIFDate("0000:00:00 00:00:00") == nil)
        #expect(ImageDecoder.parseEXIFDate("    :  :     :  :  ") == nil)
    }

    @Test func limitsDecodedSize() throws {
        let image = try ImageDecoder(data: TestImage.data(.stranger, width: 2000, height: 1000)).decode(maximumSize: 500)
        #expect(max(image.width, image.height) == 500)
    }
}

struct GeometryTests {
    @Test(arguments: 0...3) func boxesSurviveRotation(turns: Int) throws {
        // Rotes Rechteck in blauem Bild drehen, dort suchen, zurückrechnen.
        let original = CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.4)
        let image = PixelImage(width: 200, height: 100)
        for y in 20..<60 { for x in 20..<60 { image.storage.storeBytes(of: 255, toByteOffset: y * image.bytesPerRow + x * 4 + 2, as: UInt8.self) } }
        let rotated = turns == 0 ? image : try #require(FaceAnalyzer.rotate(image, quarterTurns: turns))
        var (minX, minY, maxX, maxY) = (Int.max, Int.max, 0, 0)
        for y in 0..<rotated.height {
            for x in 0..<rotated.width where rotated.pixels[y * rotated.bytesPerRow + x * 4 + 2] > 100 {
                (minX, minY, maxX, maxY) = (min(minX, x), min(minY, y), max(maxX, x + 1), max(maxY, y + 1))
            }
        }
        let (w, h) = (Double(rotated.width), Double(rotated.height))
        let found = CGRect(x: Double(minX) / w, y: Double(minY) / h, width: Double(maxX - minX) / w, height: Double(maxY - minY) / h)
        let restored = FaceAnalyzer.unrotate(found, quarterTurns: turns)
        for (a, b) in [(restored.minX, original.minX), (restored.minY, original.minY), (restored.width, original.width), (restored.height, original.height)] {
            #expect(abs(a - b) < 0.02)
        }
    }
}
