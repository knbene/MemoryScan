import Foundation
import MemoryScanCore

/// Simuliert das Dazulernen: eine Referenz, der Mensch beurteilt die ähnlichsten unsicheren Bilder richtig,
/// danach wird der Rest neu eingeordnet.
func runLearningSimulation(folder: URL) async throws {
    let analyzer = try FaceAnalyzer(models: try await ModelStore(directory: modelsDirectory).load())
    var faces: [(person: String, face: AnalyzedFace)] = []
    for person in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter(\.hasDirectoryPath).sorted(by: { $0.path < $1.path }) {
        for file in try FileManager.default.contentsOfDirectory(at: person, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) {
            guard ImageFormat.format(forExtension: file.pathExtension) != nil else { continue }
            let image = try ImageDecoder(data: Data(contentsOf: file)).decode(maximumSize: 1600)
            let found = try analyzer.analyze(image, profile: .balanced).faces
            if found.count == 1 { faces.append((person.lastPathComponent, found[0])) }
        }
    }
    print("\(faces.count) Porträts, \(Set(faces.map(\.person)).count) Personen")

    struct Tally { var own = [Outcome: Int](), others = [Outcome: Int]() }
    func show(_ title: String, _ tally: Tally) {
        func line(_ counts: [Outcome: Int]) -> String {
            "Treffer \(counts[.match] ?? 0), unsicher \(counts[.uncertain] ?? 0), kein Treffer \(counts[.noMatch] ?? 0)"
        }
        print("  \(title): eigene Bilder: \(line(tally.own)) | andere Personen: \(line(tally.others))")
    }
    for sensitivity in [Sensitivity.strict, .balanced, .generous] {
        let thresholds = sensitivity.preset!
        var before = Tally(), after = Tally(), rounds = 0
        for (index, start) in faces.enumerated() {
            let own = ReferenceEmbedding(referenceID: 0, year: nil, embedding: start.face.embedding)
            let rest = faces.enumerated().filter { $0.offset != index }.map(\.element)
            let scored = rest.map { ($0, Classifier.score(faces: [$0.face], references: [own])) }
            let uncertain = scored.filter { $0.1.classify(thresholds).outcome == .uncertain }
                .sorted { ($0.1.strongest?.similarity ?? -1) > ($1.1.strongest?.similarity ?? -1) }
            // Geprüft wird, bis ein Bild bestätigt ist. Mehr geben 40 Porträts nicht her.
            let firstHit = uncertain.firstIndex { $0.0.person == start.person }
            guard let firstHit else { continue }
            rounds += 1
            let judged = uncertain.prefix(firstHit + 1)
            let learned = judged.filter { $0.0.person == start.person }.enumerated().map {
                ReferenceEmbedding(referenceID: Int64($0.offset + 1), year: nil, embedding: $0.element.0.face.embedding, isLearned: true)
            }
            let rejected = judged.filter { $0.0.person != start.person }.map(\.0.face.embedding)
            for (entry, score) in scored where !judged.contains(where: { $0.0.face == entry.face }) {
                let old = score.classify(thresholds).outcome
                let new = Classifier.score(faces: [entry.face], references: [own] + learned, rejected: rejected).classify(thresholds).outcome
                if entry.person == start.person { before.own[old, default: 0] += 1; after.own[new, default: 0] += 1 }
                else { before.others[old, default: 0] += 1; after.others[new, default: 0] += 1 }
            }
        }
        print("\(sensitivity.rawValue): \(rounds) Durchgänge mit mindestens einer Bestätigung")
        show("vorher ", before)
        show("nachher", after)
    }
}
