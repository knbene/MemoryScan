import MemoryScanCore
import SwiftUI

/// Stellt ein, ab wann ein Bild kopiert oder zum Prüfen vorgelegt wird. Zeigt die Folgen sofort an den Bildern
/// einer vorhandenen Analyse, ohne sie erneut zu untersuchen.
struct LimitsView: View {
    let job: Job

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var scores: JobScores?
    @State private var folders: JobFolders?
    @State private var thresholds: Thresholds
    @State private var sensitivity: Sensitivity
    @State private var isDefault = true
    @State private var isApplying = false
    @State private var problem: UserMessage?

    init(job: Job) {
        self.job = job
        _thresholds = State(initialValue: job.configuration.thresholds)
        _sensitivity = State(initialValue: job.configuration.sensitivity)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.large) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Wie sicher muss MemoryScan sein?").font(.title2.weight(.semibold))
                Text("Rechts von der grünen Grenze wird automatisch kopiert. Zwischen den Grenzen entscheidest du.").foregroundStyle(.secondary)
            }
            if let problem {
                Notice(symbol: "exclamationmark.triangle.fill", color: Theme.failure, text: "\(problem.title). \(problem.detail)")
            }
            if isApplying {
                RematchProgress().frame(maxWidth: .infinity, minHeight: 420)
            } else if let scores {
                controls(scores)
            } else if problem == nil {
                ProgressView("Bilder werden geladen …").frame(maxWidth: .infinity, minHeight: 420)
            }
            footer
        }
        .padding(Theme.Space.page)
        .frame(width: 720)
        .interactiveDismissDisabled(isApplying)
        .task {
            folders = JobFolders(job.configuration)
            do {
                scores = try await model.services?.rematch.scores(job.id)
            } catch {
                problem = UserMessage(title: String(localized: "Grenzen lassen sich nicht einstellen"),
                                      detail: (error as? RematchError)?.text ?? JobFailure.database.text)
            }
        }
    }

    @ViewBuilder private func controls(_ scores: JobScores) -> some View {
        let counts = scores.counts(thresholds), before = scores.current
        Picker("Empfindlichkeit", selection: $sensitivity) {
            ForEach(Sensitivity.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
        .onChange(of: sensitivity) { if let preset = sensitivity.preset { thresholds = preset } }

        VStack(spacing: Theme.Space.medium) {
            SimilarityHistogram(similarities: scores.similarities, thresholds: thresholds)
            LimitSliders(isBelowHistogram: true, thresholds: Binding(get: { thresholds }, set: { (thresholds, sensitivity) = ($0, .custom) }))
        }

        HStack(alignment: .top) {
            count(.match, counts.match, before.match)
            count(.uncertain, counts.uncertain, before.uncertain)
            count(.noMatch, counts.noMatch, before.noMatch)
        }
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            BorderFaces(title: "Neu kopiert würden", empty: "Keine neuen Treffer bei dieser Grenze", scores: scores, limit: thresholds.match, folders: folders)
            BorderFaces(title: "Gerade noch vorgelegt", empty: "Keine Bilder an dieser Grenze", scores: scores, limit: thresholds.uncertain, folders: folders)
        }
        let others = scores.knownOthers(thresholds)
        if others > 0 {
            Notice(symbol: "person.crop.circle.badge.xmark", color: Theme.brand,
                   text: String(localized: "Aussortierte Bilder mit Personen, die du abgelehnt hast: \(others)"))
        }
        let lost = scores.confirmed.count { $0 < thresholds.uncertain }
        if lost > 0 {
            Notice(symbol: "eye.slash", color: Theme.uncertain,
                   text: String(localized: "Von dir bestätigte Bilder unter der Prüfgrenze: \(lost). Ähnliche Bilder bekämst du nicht mehr zu sehen."))
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            Toggle("Auch für neue Analysen verwenden", isOn: $isDefault).disabled(isApplying || scores == nil)
            HStack {
                Text("Neue Treffer werden kopiert. Deine Entscheidungen und vorhandene Kopien bleiben.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Abbrechen", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Anwenden", action: apply).keyboardShortcut(.defaultAction).disabled(scores == nil)
            }
            .disabled(isApplying)
        }
    }

    private func count(_ outcome: Outcome, _ value: Int, _ before: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value, format: .number).font(.title.weight(.semibold)).contentTransition(.numericText())
                if value != before {
                    Text(value - before, format: .number.sign(strategy: .always())).font(.callout).foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            Label { Text(outcome == .uncertain ? "Zum Prüfen" : outcome.title) } icon: { Image(systemName: outcome.symbol).foregroundStyle(outcome.color) }
                .font(.callout)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func apply() {
        if isDefault {
            if sensitivity == .custom { model.settings.customThresholds = thresholds }
            model.settings.sensitivity = sensitivity
        }
        // Auch ohne neue Grenzen können Ablehnungen seit dem letzten Abgleich etwas ändern.
        guard thresholds != job.configuration.thresholds || scores?.counts(thresholds) != scores?.current else { return dismiss() }
        isApplying = true
        Task {
            let result = await model.apply(thresholds, sensitivity, to: job)
            isApplying = false
            problem = result.problem
            if result.problem == nil { dismiss() }
        }
    }
}

/// Zwei Regler in Alltagssprache. Die Prüfgrenze liegt nie über der Kopiergrenze: Ein Regler schiebt den anderen mit.
struct LimitSliders: View {
    /// Unter dem Diagramm stehen die Regler auf gleicher Höhe wie dessen Grenzlinien.
    var isBelowHistogram = false
    @Binding var thresholds: Thresholds

    var body: some View {
        VStack(spacing: Theme.Space.medium) {
            slider("Automatisch kopieren ab", thresholds.match, Theme.brand) {
                thresholds = Thresholds(match: $0, uncertain: thresholds.uncertain)
            }
            slider("Zum Prüfen vorlegen ab", thresholds.uncertain, Theme.uncertain) {
                thresholds = Thresholds(match: max($0, thresholds.match), uncertain: $0)
            }
        }
    }

    private func slider(_ title: LocalizedStringKey, _ value: Double, _ color: Color, set: @escaping @MainActor @Sendable (Double) -> Void) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(Format.similarity(value)).monospacedDigit().foregroundStyle(.secondary)
            }
            HStack {
                if !isBelowHistogram { Text("mehr Bilder").font(.caption).foregroundStyle(.secondary) }
                Slider(value: Binding(get: { value }, set: { set(($0 * 100).rounded() / 100) }), in: SimilarityHistogram.range) { Text(title) }
                    .labelsHidden().tint(color)
                if !isBelowHistogram { Text("nur sehr ähnliche").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

/// Verteilung aller Bilder nach Ähnlichkeit, eingefärbt nach dem Ergebnis bei den gewählten Grenzen.
struct SimilarityHistogram: View {
    let similarities: [Double]
    let thresholds: Thresholds
    static let range = 0.10...0.80
    private static let bins = 70

    private static func position(_ value: Double) -> Double {
        (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    var body: some View {
        let counts = similarities.reduce(into: [Int](repeating: 0, count: Self.bins)) { counts, value in
            // Knapp daneben wegen der Gleitkommarechnung soll nicht in den Nachbarbalken rutschen.
            if value >= Self.range.lowerBound { counts[min(Self.bins - 1, Int(Self.position(value) * Double(Self.bins) + 1e-6))] += 1 }
        }
        let highest = Double(max(1, counts.max() ?? 1))
        VStack(spacing: 4) {
            GeometryReader { proxy in
                HStack(alignment: .bottom, spacing: 1) {
                    ForEach(counts.indices, id: \.self) { index in
                        let share = Double(counts[index]) / highest
                        Rectangle().fill(color(index)).frame(height: counts[index] == 0 ? 0 : max(2, share * proxy.size.height))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                }
                limit(thresholds.uncertain, Theme.uncertain, proxy.size)
                limit(thresholds.match, Theme.brand, proxy.size)
            }
            .frame(height: 110)
            Divider()
            HStack {
                Text("anders")
                Spacer()
                Text("ähnlich")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement()
        .accessibilityLabel("Verteilung der Bilder nach Ähnlichkeit")
    }

    private func color(_ bin: Int) -> Color {
        let middle = Self.range.lowerBound + (Double(bin) + 0.5) / Double(Self.bins) * (Self.range.upperBound - Self.range.lowerBound)
        return middle >= thresholds.match ? Theme.brand : middle >= thresholds.uncertain ? Theme.uncertain : Theme.negative.opacity(0.45)
    }

    private func limit(_ value: Double, _ color: Color, _ size: CGSize) -> some View {
        Capsule().fill(color).frame(width: 2.5, height: size.height)
            .position(x: Self.position(value) * size.width, y: size.height / 2)
    }
}

/// Gesichter direkt an einer Grenze. Sie zeigen besser als jede Zahl, ob die Grenze passt.
private struct BorderFaces: View {
    let title: LocalizedStringKey
    let empty: LocalizedStringKey
    let scores: JobScores
    let limit: Double
    let folders: JobFolders?
    @State private var entries: [JobScores.Entry] = []

    var body: some View {
        HStack(spacing: Theme.Space.medium) {
            Text(title).frame(width: 170, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                ForEach(entries) { entry in
                    PhotoThumbnail(url: folders?.source.url.appending(path: entry.item.relativePath, directoryHint: .notDirectory), size: 160,
                                   face: entry.score.strongest.map { entry.faces[$0.faceIndex].box })
                        .frame(width: 54, height: 54).clipShape(.rect(cornerRadius: 8))
                        .help(entry.item.relativePath)
                        .accessibilityLabel(entry.item.relativePath)
                }
                if entries.isEmpty { Text(empty).foregroundStyle(.secondary) }
            }
            .frame(height: 54)
        }
        // Beim Ziehen erst laden, wenn der Regler kurz ruht.
        .task(id: limit) {
            if !entries.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled else { return }
            entries = scores.justAbove(limit, count: 8)
        }
    }
}

/// Fortschritt, während Bilder neu eingeordnet und neue Treffer kopiert werden.
struct RematchProgress: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: Theme.Space.large) {
            if let snapshot = model.snapshot, let reason = snapshot.pauseReason {
                Notice(symbol: "externaldrive.badge.exclamationmark", color: Theme.uncertain, text: reason.text) {
                    Button("Später kopieren") { model.stop() }
                    Button("Fortsetzen") { model.continueRun() }
                }
            } else {
                ProgressView()
                if let snapshot = model.snapshot, snapshot.state == .running, snapshot.counts.copyPending > 0 {
                    Text("Neue Treffer werden kopiert, noch \(snapshot.counts.copyPending)").monospacedDigit()
                } else {
                    Text("Bilder werden neu eingeordnet …")
                }
            }
        }
        .padding(Theme.Space.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
