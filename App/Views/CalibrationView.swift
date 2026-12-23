import MemoryScanCore
import SwiftUI

/// Testlauf: Stichprobe analysieren, beurteilen, Schwellen vorschlagen. Es wird nichts kopiert.
struct CalibrationView: View {
    private enum Phase { case intro, running, judging, report }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var phase = Phase.intro
    @State private var size = 40
    @State private var folder: FolderReference?
    @State private var job: Job?
    @State private var report: CalibrationReport?

    var body: some View {
        Group {
            switch phase {
            case .intro: intro
            case .running: running
            case .judging: if let job { ReviewView(job: job, mode: .calibration) { Task { await evaluate() } } }
            case .report: reportView
            }
        }
        .interactiveDismissDisabled(phase == .running)
        .modifier(MessageAlert(isActive: phase != .judging))
        .onChange(of: model.isRunning) { if !model.isRunning, phase == .running { Task { await finishRun() } } }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: Theme.Space.large) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Testlauf").font(.title2.weight(.semibold))
                Text("Du siehst einige Bilder und sagst, ob du darauf bist. Daraus berechnet MemoryScan, ab wann ein Bild als Treffer gilt.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Form {
                FolderRow(title: "Bilder aus", folder: folder ?? model.settings.source, placeholder: "Noch nicht gewählt", choose: chooseFolder)
                Picker("Anzahl", selection: $size) { ForEach([20, 40, 80, 150], id: \.self) { Text($0, format: .number).tag($0) } }
            }
            .formStyle(.grouped).scrollDisabled(true).padding(.horizontal, -Theme.Space.large)
            Text("Am genauesten wird es mit einem Ordner, in dem etwa die Hälfte der Bilder dich zeigt, möglichst aus verschiedenen Jahren.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Testlauf starten", action: start).keyboardShortcut(.defaultAction)
                    .disabled(folder == nil && model.settings.source == nil || !model.modelsReady || model.usableReferenceCount == 0 || model.isRunning)
            }
        }
        .padding(Theme.Space.page).frame(width: 560)
    }

    private var running: some View {
        VStack(spacing: Theme.Space.large) {
            Text("Testbilder werden untersucht").font(.title2.weight(.semibold))
            ProgressView(value: model.snapshot?.fractionCompleted ?? 0).frame(width: 300)
            Button("Abbrechen") {
                phase = .intro
                model.stop()
            }
        }
        .padding(Theme.Space.page).frame(width: 560, height: 260)
    }

    private var reportView: some View {
        VStack(alignment: .leading, spacing: Theme.Space.large) {
            Text("Ergebnis des Testlaufs").font(.title2.weight(.semibold))
            if let report {
                Text("Du hast \(report.positives + report.negatives) Bilder beurteilt: \(report.positives) mit dir, \(report.negatives) ohne dich.").foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: Theme.Space.page, verticalSpacing: Theme.Space.small) {
                    GridRow {
                        Text(verbatim: "")
                        Text("Bisher").font(.callout.weight(.medium))
                        if report.suggestion != nil { Text("Vorschlag").font(.callout.weight(.medium)) }
                    }
                    row("Kopieren ab / vorlegen ab", thresholds(model.settings.thresholds), report.suggestion.map { thresholds($0.thresholds) })
                    row("Richtig gefunden", "\(report.current.correctMatches)", report.suggestion.map { "\($0.expected.correctMatches)" })
                    row("Fälschlich gefunden", "\(report.current.falseMatches)", report.suggestion.map { "\($0.expected.falseMatches)" })
                    row("Zum Prüfen vorgelegt", "\(report.current.toReview)", report.suggestion.map { "\($0.expected.toReview)" })
                    row("Übersehen", "\(report.current.missed)", report.suggestion.map { "\($0.expected.missed)" })
                }
                .monospacedDigit()
                if report.positivesWithoutScore > 0 {
                    Notice(symbol: "eye.slash", color: Theme.uncertain,
                           text: String(localized: "Auf \(report.positivesWithoutScore) Bildern mit dir war kein Gesicht zu erkennen. Dagegen hilft keine Schwelle, eventuell aber die Gründlichkeit „Gründlich“."))
                }
                if report.suggestion == nil {
                    Notice(symbol: "info.circle", color: Theme.uncertain,
                           text: String(localized: "Für einen Vorschlag braucht es mindestens \(CalibrationAdvisor.minimumPerClass) Bilder mit dir und \(CalibrationAdvisor.minimumPerClass) ohne dich, jeweils mit erkanntem Gesicht."))
                } else {
                    Text("Der Vorschlag passt genau zu diesen Testbildern. Bei neuen Bildern können trotzdem Fehler vorkommen.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Button("Neuer Testlauf") { (phase, job, report) = (.intro, nil, nil) }
                Spacer()
                Button(report?.suggestion == nil ? "Schließen" : "Bisherige Werte behalten") { dismiss() }.keyboardShortcut(.cancelAction)
                if let suggestion = report?.suggestion {
                    Button("Vorschlag übernehmen") {
                        model.settings.customThresholds = suggestion.thresholds
                        model.settings.sensitivity = .custom
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(Theme.Space.page).frame(width: 600)
    }

    private func thresholds(_ value: Thresholds) -> String { "\(Format.similarity(value.match)) / \(Format.similarity(value.uncertain))" }

    private func row(_ title: LocalizedStringKey, _ current: String, _ suggestion: String?) -> some View {
        GridRow {
            Text(title)
            Text(current)
            if let suggestion { Text(suggestion).fontWeight(.semibold) }
        }
    }

    private func chooseFolder() {
        guard let url = FolderPicker.chooseFolder(message: String(localized: "Aus welchem Ordner sollen die Testbilder kommen?"),
                                                  prompt: String(localized: "Verwenden"), canCreate: false) else { return }
        folder = try? FolderReference(url: url, purpose: .source)
    }

    private func start() {
        phase = .running
        Task {
            await model.start(.calibration, sampleSize: size, source: folder)
            if !model.isRunning { phase = .intro }
        }
    }

    private func finishRun() async {
        await model.reloadJobs()
        guard let latest = model.jobs.first(where: { $0.configuration.kind == .calibration }), latest.state == .completed else { return phase = .intro }
        job = latest
        phase = .judging
    }

    private func evaluate() async {
        guard let job, let items = try? await model.services?.store.items(job.id, filter: .all, sort: .path, limit: 5000, offset: 0) else { return }
        let samples = items.filter { $0.review != .none }.map { CalibrationSample(similarity: $0.similarity, isPerson: $0.review == .confirmed) }
        report = CalibrationAdvisor.evaluate(samples, current: model.settings.thresholds)
        phase = .report
    }
}
