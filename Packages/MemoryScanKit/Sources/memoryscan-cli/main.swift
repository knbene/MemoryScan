import Foundation
import MemoryScanCore

// Entwicklerwerkzeug: prüft Modelle und Erkennung ohne Oberfläche.
// Es gibt nur Zahlen und Dateinamen aus und überträgt keine Bilder.

let arguments = Array(CommandLine.arguments.dropFirst())
let modelsDirectory = URL(filePath: ProcessInfo.processInfo.environment["MEMORYSCAN_MODELS"] ?? ".build/models")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("Fehler: \(message)\n".utf8))
    exit(1)
}

switch arguments.first {
case "install":
    let store = ModelStore(directory: modelsDirectory)
    await store.verifyAll()
    await store.installMissing()
    for status in await store.statuses() {
        print(status.descriptor.name, status.descriptor.version, status.installation)
    }
case "validate" where arguments.count >= 2:
    let profiles = arguments.dropFirst(2).compactMap(AnalysisProfile.init(rawValue:))
    try await runValidation(folder: URL(filePath: arguments[1]), profiles: profiles.isEmpty ? AnalysisProfile.allCases : profiles)
case "learning" where arguments.count >= 2:
    try await runLearningSimulation(folder: URL(filePath: arguments[1]))
case "benchmark" where arguments.count >= 2:
    try await runBenchmark(folder: URL(filePath: arguments[1], directoryHint: .isDirectory),
                           images: arguments.count > 2 ? Int(arguments[2]) ?? 100 : 100,
                           workers: arguments.count > 3 ? Int(arguments[3]) ?? WorkerLimits.recommended : WorkerLimits.recommended,
                           profile: arguments.count > 4 ? AnalysisProfile(rawValue: arguments[4]) ?? .balanced : .balanced)
default:
    print("""
    OpenCV \(FaceAnalyzer.openCVVersion)
    memoryscan-cli install              Modelle laden und prüfen
    memoryscan-cli validate <Ordner> [Profil …]   Erkennung prüfen: ein Unterordner pro Person
    memoryscan-cli learning <Ordner>    Dazulernen simulieren: ein Unterordner pro Person
    memoryscan-cli benchmark <Ordner> [Bilder] [Worker] [Profil]   Durchsatz und Speicher messen
    """)
}
