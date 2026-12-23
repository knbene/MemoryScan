import MemoryScanCore
import SwiftUI

/// Zeigt ein Bild nach dem anderen neben der ähnlichsten Referenz. Entscheidung per Klick oder Tastatur.
struct ReviewView: View {
    enum Mode: Equatable {
        /// Nur unsichere Treffer einer Analyse.
        case uncertain
        /// Alle Bilder eines Testlaufs.
        case calibration
    }

    let job: Job
    let mode: Mode
    var finished: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var items: [JobItem] = []
    @State private var index = 0
    @State private var folders: JobFolders?
    @State private var isLoaded = false
    @State private var isSaving = false
    @State private var problem: UserMessage?
    @State private var proposal: LearningProposal?
    @State private var omitted: Set<Int64> = []
    /// Nach „Später“ erst bei deutlich mehr Bestätigungen wieder fragen.
    @State private var minimumConfirmations = RematchService.minimumConfirmations
    @State private var isRematching = false
    @State private var summary: RematchSummary?
    @FocusState private var isFocused: Bool

    private var current: JobItem? { items.indices.contains(index) ? items[index] : nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let problem {
                Notice(symbol: "exclamationmark.triangle.fill", color: Theme.failure, text: "\(problem.title). \(problem.detail)") {
                    Button("Ausblenden") { self.problem = nil }
                }
                .padding([.horizontal, .bottom], Theme.Space.large)
            }
            if let proposal, !isRematching, !model.isRunning {
                LearningOffer(proposal: proposal, remaining: items.count { $0.effectiveOutcome == .uncertain }, source: folders?.source.url,
                              omitted: $omitted, later: postpone, accept: rematch)
                    .padding([.horizontal, .bottom], Theme.Space.large)
            } else if let summary, !isRematching {
                Notice(symbol: "checkmark.circle.fill", color: Theme.brand,
                       text: String(localized: "Erneut geprüft. Neue Treffer: \(summary.newMatches), aussortierte andere Personen: \(summary.knownOthers), noch zu prüfen: \(summary.after.uncertain)")) {
                    Button("Ausblenden") { self.summary = nil }
                }
                .padding([.horizontal, .bottom], Theme.Space.large)
            }
            Divider()
            if isRematching {
                RematchProgress()
            } else if let current {
                HStack(alignment: .top, spacing: Theme.Space.large) {
                    MarkedPhoto(item: current, job: job, url: folders?.source.url.appending(path: current.relativePath), size: 1800, showsMarkers: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    comparison(current).frame(width: 220)
                }
                .padding(Theme.Space.large)
                Divider()
                controls(current)
            } else if isLoaded {
                ContentUnavailableView {
                    Label(items.isEmpty ? "Nichts zu prüfen" : "Alles geprüft", systemImage: "checkmark.circle")
                } description: {
                    Text(mode == .uncertain ? "Bestätigte Bilder liegen jetzt im Zielordner." : "Jetzt lassen sich passende Schwellen berechnen.")
                } actions: {
                    Button(mode == .uncertain ? "Fertig" : "Auswertung zeigen", action: close).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 780, idealWidth: 1000, minHeight: 560, idealHeight: 700)
        .focusable().focusEffectDisabled().focused($isFocused)
        .onKeyPress(keys: [.rightArrow, .leftArrow, .downArrow, .upArrow, "j", "n", "r"], phases: .down) { press in
            guard !isRematching else { return .ignored }
            switch press.key {
            case .rightArrow, "j": decide(.confirmed)
            case .leftArrow, "n": decide(.rejected)
            case .downArrow: skip()
            case "r": rematch()
            default: back()
            }
            return .handled
        }
        .interactiveDismissDisabled(isRematching)
        .task {
            folders = JobFolders(job.configuration)
            await load()
            isLoaded = true
            isFocused = true
            await refreshProposal()
        }
    }

    private func load() async {
        let filter: ItemFilter = mode == .uncertain ? .outcome(.uncertain) : .all
        let all = (try? await model.services?.store.items(job.id, filter: filter, sort: .similarity, limit: 100_000, offset: 0)) ?? []
        items = all.filter { $0.outcome != .failed && $0.outcome != .skipped && (mode == .uncertain || $0.review == .none) }
        index = 0
    }

    private func refreshProposal() async {
        guard mode == .uncertain else { return }
        let minimum = minimumConfirmations
        let found = await model.proposal(for: job, minimum: minimum)
        // Inzwischen kann „Später“ oder „Erneut prüfen“ gewählt worden sein.
        if minimum == minimumConfirmations, !isRematching { proposal = found }
    }

    private func postpone() {
        minimumConfirmations = (proposal?.confirmations ?? minimumConfirmations) + 10
        proposal = nil
        isFocused = true
    }

    private func rematch() {
        guard let proposal, !isRematching, !isSaving, !model.isRunning else { return }
        let faces = proposal.faces.filter { !omitted.contains($0.id) }
        guard !faces.isEmpty else { return }
        (isRematching, summary, problem) = (true, nil, nil)
        Task {
            let result = await model.learn(faces, for: job)
            (summary, problem) = (result.summary, result.problem)
            if result.summary != nil {
                self.proposal = nil
                minimumConfirmations = RematchService.minimumConfirmations
                await load()
            }
            isRematching = false
            isFocused = true
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Bist du das?").font(.title2.weight(.semibold))
                Text(mode == .uncertain ? "Bestätigte Bilder werden in den Zielordner kopiert." : "Antworte, ob du irgendwo auf dem Bild bist, auch ohne Markierung.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !items.isEmpty { Text("\(min(index + 1, items.count)) von \(items.count)").monospacedDigit().foregroundStyle(.secondary) }
            Button("Schließen", action: close).disabled(isRematching)
        }
        .padding(Theme.Space.large)
    }

    private func comparison(_ item: JobItem) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            if let reference = model.references.first(where: { $0.id == item.bestReferenceID }) {
                Text("Ähnlichste Referenz").font(.callout.weight(.medium))
                PhotoThumbnail(url: model.services?.references.fileURL(reference), size: 420, face: reference.chosenFace?.box)
                    .aspectRatio(1, contentMode: .fit).clipShape(.rect(cornerRadius: 10))
                if let year = reference.year { Text("Aus dem Jahr \(String(year))").font(.callout).foregroundStyle(.secondary) }
            }
            if let similarity = item.similarity {
                Text("Ähnlichkeit \(Format.similarity(similarity))").font(.callout.weight(.medium)).monospacedDigit()
                SimilarityScale(similarity: similarity, thresholds: job.configuration.thresholds)
            } else {
                Text("Auf diesem Bild wurde kein Gesicht erkannt.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text(item.relativePath).font(.caption).foregroundStyle(.secondary).lineLimit(3).truncationMode(.middle)
            if let date = item.capturedAt { Text(date, format: .dateTime.day().month(.wide).year()).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func controls(_ item: JobItem) -> some View {
        HStack(spacing: Theme.Space.medium) {
            Button("Zurück", systemImage: "arrow.up", action: back).disabled(index == 0)
            Button("Überspringen", systemImage: "arrow.down", action: skip)
            Spacer()
            Button { decide(.rejected) } label: { Label("Nicht ich", systemImage: "arrow.left").frame(minWidth: 110) }.controlSize(.large)
            Button { decide(.confirmed) } label: { Label("Das bin ich", systemImage: "arrow.right").frame(minWidth: 110) }
                .controlSize(.large).buttonStyle(.borderedProminent)
        }
        .disabled(isSaving)
        .padding(Theme.Space.large)
    }

    private func decide(_ decision: ReviewDecision) {
        guard let item = current, !isSaving else { return }
        isSaving = true
        Task {
            let result = await model.decide(decision, on: item, folders: folders)
            problem = result.problem
            if let updated = result.item {
                items[index] = updated
                index += 1
            }
            isSaving = false
            isFocused = true
            if result.item != nil { await refreshProposal() }
        }
    }

    private func skip() { if current != nil { index += 1 } }
    private func back() { if index > 0 { index -= 1 } }

    private func close() {
        if let finished { finished() } else { dismiss() }
    }
}

/// Bietet an, bestätigte Gesichter als Referenzen zu übernehmen. Der Mensch sieht vorher, welche das sind.
private struct LearningOffer: View {
    let proposal: LearningProposal
    let remaining: Int
    let source: URL?
    @Binding var omitted: Set<Int64>
    let later: () -> Void
    let accept: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            HStack(alignment: .top, spacing: Theme.Space.medium) {
                Image(systemName: "person.crop.rectangle.badge.plus").foregroundStyle(Theme.brand).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(proposal.confirmations) Bilder mit derselben Referenz bestätigt").font(.headline)
                    Text(remaining > 0 ? "MemoryScan kann diese Gesichter als Referenzen übernehmen und die übrigen \(remaining) unsicheren Bilder damit erneut prüfen."
                         : "MemoryScan kann diese Gesichter als Referenzen übernehmen und damit nach übersehenen Bildern suchen.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Theme.Space.medium)
                Button("Später", action: later)
                Button("Erneut prüfen", action: accept).help("Taste R").disabled(proposal.faces.allSatisfy { omitted.contains($0.id) })
            }
            HStack(spacing: 6) {
                ForEach(proposal.faces) { face in thumbnail(face) }
                Text("Klicke ein Gesicht an, um es wegzulassen. Fast gleiche und undeutliche Gesichter fehlen hier.").font(.caption).foregroundStyle(.secondary).padding(.leading, 6).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Theme.Space.medium)
        .background(Theme.brand.opacity(0.1), in: .rect(cornerRadius: Theme.cornerRadius))
        .accessibilityElement(children: .contain)
    }

    private func thumbnail(_ face: LearnableFace) -> some View {
        let isOmitted = omitted.contains(face.id)
        return Button { omitted.formSymmetricDifference([face.id]) } label: {
            PhotoThumbnail(url: source?.appending(path: face.item.relativePath, directoryHint: .notDirectory), size: 160, face: face.face.box)
                .frame(width: 46, height: 46)
                .opacity(isOmitted ? 0.3 : 1)
                .overlay { if isOmitted { Image(systemName: "xmark").font(.headline) } }
                .clipShape(.rect(cornerRadius: 8))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(face.item.relativePath)
        .accessibilityLabel("Gesicht aus \(face.item.relativePath)")
        .accessibilityAddTraits(isOmitted ? [] : .isSelected)
    }
}
