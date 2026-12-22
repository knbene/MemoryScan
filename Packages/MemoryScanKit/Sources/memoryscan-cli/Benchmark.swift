import Darwin
import Foundation
import MemoryScanCore

/// Misst mit derselben Pipeline wie die App. Es wird nichts kopiert, die Datenbank liegt in einem temporären Ordner.
func runBenchmark(folder: URL, images: Int, workers: Int, profile: AnalysisProfile) async throws {
    let temporary = FileManager.default.temporaryDirectory.appending(path: "memoryscan-benchmark-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }

    let models = ModelStore(directory: modelsDirectory)
    await models.verifyAll()
    let loaded = try await models.load()
    let store = try Store(url: temporary.appending(path: "db.sqlite"))
    let configuration = JobConfiguration(kind: .benchmark, sourcePath: folder.path, profile: profile, workers: workers, sampleSize: images)
    let job = try await store.createJob(configuration, modelKey: loaded.key, references: [])
    let runner = JobRunner(job: job, folders: .init(source: folder, confirmed: nil, uncertain: nil), store: store, copier: SafeCopier()) { loaded }
    let state = await runner.run()
    guard state == .completed, let finished = try await store.job(job.id),
          let result = BenchmarkResult(job: finished, counts: try await store.counts(job.id)) else { fail("Benchmark endete mit \(state)") }
    let stages = result.meanStages
    print(String(format: "%-9@ %2d Worker  %4d Bilder  %6.2f s  %6.2f Bilder/s  Lesen %.1f  Dekodieren %.1f  Finden %.1f  Vergleichswerte %.1f ms  Speicherspitze %.0f MB",
                 profile.rawValue as NSString, workers, result.images, result.activeSeconds, result.imagesPerSecond,
                 stages.read * 1000, stages.decode * 1000, stages.detection * 1000, stages.embedding * 1000, peakMemory() / 1_000_000))
}

/// Höchster Speicherverbrauch des Prozesses, wie ihn auch die Aktivitätsanzeige zählt.
private func peakMemory() -> Double {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return result == 0 ? Double(info.ri_lifetime_max_phys_footprint) : 0
}
