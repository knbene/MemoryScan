import Foundation
import MemoryScanCore

/// Vergleicht alle Bildpaare eines Ordners, in dem jede Person einen eigenen Unterordner hat.
func runValidation(folder: URL, profiles: [AnalysisProfile]) async throws {
    let models = try await ModelStore(directory: modelsDirectory).load()
    let analyzer = try FaceAnalyzer(models: models)
    let clock = ContinuousClock()

    struct Entry { let person: String; let file: String; let embedding: Embedding }
    var entries: [Entry] = []
    let people = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        .filter(\.hasDirectoryPath).sorted { $0.path < $1.path }

    for profile in profiles {
        var images = 0, noFace = 0, multiple = 0
        var decode = Duration.zero, detect = Duration.zero, embed = Duration.zero, faces = 0
        entries = []
        for person in people {
            let files = try FileManager.default.contentsOfDirectory(at: person, includingPropertiesForKeys: nil)
                .filter { ImageFormat.format(forExtension: $0.pathExtension) != nil }.sorted { $0.path < $1.path }
            for file in files {
                images += 1
                let data = try Data(contentsOf: file)
                let start = clock.now
                let image = try ImageDecoder(data: data).decode(maximumSize: profile.maximumDecodeSize)
                decode += clock.now - start
                let result = try analyzer.analyze(image, profile: profile)
                detect += result.timing.detection
                embed += result.timing.embedding
                faces += result.faces.count
                if result.faces.isEmpty { noFace += 1; continue }
                if result.faces.count > 1 { multiple += 1; continue }
                let face = result.faces[0]
                entries.append(Entry(person: person.lastPathComponent, file: file.lastPathComponent, embedding: face.embedding))
                if profile == .balanced {
                    print(String(format: "  %-14@ %-34@ Konf %.2f  Größe %4.0f  Schärfe %6.0f  Hell %3.0f  Yaw %.2f",
                                 person.lastPathComponent as NSString, file.lastPathComponent as NSString,
                                 face.confidence, face.pixelSize, face.sharpness, face.brightness, face.yawRatio))
                }
            }
        }
        var same: [Double] = [], different: [Double] = []
        for (i, a) in entries.enumerated() {
            for b in entries[(i + 1)...] {
                let similarity = a.embedding.similarity(to: b.embedding)
                if a.person == b.person { same.append(similarity) } else { different.append(similarity) }
            }
        }
        if profile == .balanced {
            print("\nMittlere Ähnlichkeit zu den übrigen Bildern derselben Person (niedrigste zuerst):")
            let means = entries.enumerated().compactMap { i, a -> (String, Double)? in
                let others = entries.enumerated().filter { $0.offset != i && $0.element.person == a.person }
                guard !others.isEmpty else { return nil }
                return ("\(a.person)/\(a.file)", others.map { a.embedding.similarity(to: $0.element.embedding) }.reduce(0, +) / Double(others.count))
            }
            for (name, mean) in means.sorted(by: { $0.1 < $1.1 }).prefix(6) { print(String(format: "  %.3f  %@", mean, name as NSString)) }
        }
        same.sort(); different.sort()
        func quantile(_ values: [Double], _ q: Double) -> Double {
            values.isEmpty ? .nan : values[min(values.count - 1, Int(q * Double(values.count)))]
        }
        func milliseconds(_ d: Duration, per n: Int) -> Double { d / .milliseconds(1) / Double(max(n, 1)) }
        print("\n[\(profile.rawValue)] \(images) Bilder, \(noFace) ohne Gesicht, \(multiple) mit mehreren Gesichtern")
        print(String(format: "  Dekodieren %.1f ms, Detektion %.1f ms pro Bild, Embedding %.1f ms pro Gesicht",
                     milliseconds(decode, per: images), milliseconds(detect, per: images), milliseconds(embed, per: faces)))
        print(String(format: "  gleiche Person   n=%d  min %.3f  5%% %.3f  Median %.3f  max %.3f",
                     same.count, same.first ?? .nan, quantile(same, 0.05), quantile(same, 0.5), same.last ?? .nan))
        print(String(format: "  andere Person    n=%d  min %.3f  Median %.3f  99%% %.3f  max %.3f",
                     different.count, different.first ?? .nan, quantile(different, 0.5), quantile(different, 0.99), different.last ?? .nan))
        for threshold in [0.27, 0.32, 0.363, 0.40, 0.46, 0.52] {
            print(String(format: "  Schwelle %.3f: erkannt %3d/%d, falsch %3d/%d", threshold,
                         same.count { $0 >= threshold }, same.count, different.count { $0 >= threshold }, different.count))
        }
    }
}
