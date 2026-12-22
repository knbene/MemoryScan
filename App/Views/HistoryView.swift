import MemoryScanCore
import SwiftUI

struct HistoryView: View {
    private struct Row: Identifiable {
        let job: Job
        let counts: JobCounts?
        var id: Int64 { job.id }
    }

    @Environment(AppModel.self) private var model
    @State private var selection: Job.ID?
    @State private var counts: [Int64: JobCounts] = [:]
    @State private var deleting: Job?

    var body: some View {
        Group {
            if model.jobs.isEmpty {
                ContentUnavailableView("Noch kein Verlauf", systemImage: "clock.arrow.circlepath",
                                       description: Text("Hier erscheinen alle Analysen, Testläufe und Benchmarks."))
            } else {
                Table(model.jobs.map { Row(job: $0, counts: counts[$0.id]) }, selection: $selection) {
                    TableColumn("Gestartet") { Text($0.job.createdAt, format: .dateTime.day().month().year().hour().minute()) }.width(min: 130, ideal: 150)
                    TableColumn("Art") { Text($0.job.configuration.kind.title) }.width(min: 70, ideal: 85)
                    TableColumn("Status") { row in Label { Text(row.job.state.title) } icon: { Image(systemName: row.job.state.symbol) } }.width(min: 110, ideal: 130)
                    TableColumn("Quelle") { row in
                        Text(Format.path(row.job.configuration.sourcePath)).lineLimit(1).truncationMode(.middle).help(row.job.configuration.sourcePath)
                    }
                    TableColumn("Bilder") { Text($0.counts.map { "\($0.processed.formatted()) / \($0.total.formatted())" } ?? "").monospacedDigit() }.width(min: 80, ideal: 100)
                    TableColumn("Treffer") { Text($0.counts?.match.formatted() ?? "").monospacedDigit() }.width(60)
                    TableColumn("Laufzeit") { Text(Format.duration($0.job.activeSeconds)).monospacedDigit() }.width(min: 70, ideal: 90)
                }
                .contextMenu(forSelectionType: Job.ID.self) { ids in
                    if let job = model.jobs.first(where: { ids.contains($0.id) }) { actions(job) }
                } primaryAction: { ids in
                    if let job = model.jobs.first(where: { ids.contains($0.id) }) { open(job) }
                }
            }
        }
        .navigationTitle("Verlauf")
        .toolbar {
            ToolbarItemGroup {
                if let job = model.jobs.first(where: { $0.id == selection }) { actions(job) }
            }
        }
        .task(id: "\(model.jobs.map(\.id))\(model.resultsRevision)") {
            for job in model.jobs { counts[job.id] = try? await model.services?.store.counts(job.id) }
        }
        .confirmationDialog("Diesen Auftrag löschen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { job in
            Button("Auftrag löschen", role: .destructive) { Task { await model.deleteJob(job) } }
        } message: { _ in
            Text("Ergebnisse und Entscheidungen dieses Auftrags gehen verloren. Originale und bereits kopierte Bilder bleiben erhalten.")
        }
    }

    @ViewBuilder private func actions(_ job: Job) -> some View {
        Button("Anzeigen", systemImage: "eye") { open(job) }.disabled(model.isRunning)
        if job.state.isResumable { Button("Fortsetzen", systemImage: "play") { resume(job) }.disabled(model.isRunning) }
        Button("Bericht exportieren", systemImage: "square.and.arrow.up") { Task { await model.exportReport(for: job) } }
        Button("Löschen", systemImage: "trash", role: .destructive) { deleting = job }.disabled(job.state.isActive)
    }

    private func open(_ job: Job) {
        Task {
            await model.show(job)
            model.section = .overview
        }
    }

    private func resume(_ job: Job) {
        Task {
            await model.resume(job)
            model.section = .overview
        }
    }
}
