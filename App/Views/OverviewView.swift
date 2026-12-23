import Charts
import MemoryScanCore
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.page) {
                if let snapshot = model.snapshot, let job = model.jobs.first(where: { $0.id == snapshot.jobID }) {
                    Dashboard(snapshot: snapshot, job: job)
                } else {
                    ReadyView()
                }
            }
            .padding(Theme.Space.page)
            .frame(maxWidth: Theme.contentWidth)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Übersicht")
    }
}

/// Vor der ersten Analyse: was eingestellt ist, was fehlt, und der Startknopf.
private struct ReadyView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let missing = model.requirements(for: .analysis)
        PageHeader(title: "Bereit zum Suchen", subtitle: "MemoryScan kopiert Bilder, auf denen du zu sehen bist. Deine Originale bleiben, wie sie sind.")
        Form {
            Section("Ordner") {
                FolderRow(title: "Quelle", folder: model.settings.source, placeholder: "Noch nicht gewählt", choose: model.chooseSource)
                FolderRow(title: "Ziel", folder: model.settings.destination, placeholder: "Noch nicht gewählt", choose: model.chooseDestination)
            }
            Section("Erkennung") {
                LabeledContent("Referenzbilder") { Text("\(model.usableReferenceCount) verwendbar") }
                LabeledContent("Empfindlichkeit") { Text(model.settings.sensitivity.title) }
                LabeledContent("Gründlichkeit") { Text(model.settings.profile.title) }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .padding(.horizontal, -Theme.Space.large)

        if !missing.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.small) {
                Text("Das fehlt noch").font(.headline)
                ForEach(missing) { requirement in
                    HStack {
                        Label(requirement.text, systemImage: "circle")
                        if let section = requirement.section { Button("Öffnen") { model.section = section }.buttonStyle(.link) }
                    }
                }
            }
        }
        HStack {
            Button("Analyse starten") { Task { await model.start(.analysis) } }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(!missing.isEmpty)
            Button("Testlauf …") { model.isCalibrating = true }
                .controlSize(.large).disabled(!model.requirements(for: .calibration).isEmpty)
        }
    }
}

private struct Dashboard: View {
    let snapshot: JobSnapshot
    let job: Job
    @Environment(AppModel.self) private var model
    @State private var isReviewing = false

    private var title: LocalizedStringKey {
        switch (snapshot.kind, snapshot.state) {
        case (.benchmark, .completed): "Benchmark abgeschlossen"
        case (.benchmark, _): "Benchmark"
        case (.calibration, _): "Testlauf"
        case (_, .scanning): "Ordner wird erfasst"
        case (_, .running) where snapshot.isWindingDown: "Begonnene Bilder werden fertig"
        case (_, .running): snapshot.counts.pending == 0 && snapshot.counts.copyPending > 0 ? "Treffer werden kopiert" : "Analyse läuft"
        case (_, .paused): "Analyse pausiert"
        case (_, .stopped): "Analyse gestoppt"
        case (_, .completed): "Analyse abgeschlossen"
        case (_, .failed): "Analyse abgebrochen"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.large) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.large) { heading; actions }
                VStack(alignment: .leading, spacing: Theme.Space.medium) { heading; HStack { actions } }
            }
            .sheet(isPresented: $isReviewing) { Task { await model.show(job) } } content: { ReviewView(job: job, mode: .uncertain) }
            notices
            progress
        }
        if snapshot.counts.total > 0 {
            if snapshot.state == .completed, let result = BenchmarkResult(job: job, counts: snapshot.counts) {
                BenchmarkResultView(result: result)
            }
            HStack(alignment: .top, spacing: Theme.Space.page) {
                TimeColumn(snapshot: snapshot).frame(maxWidth: .infinity, alignment: .leading)
                SpeedColumn(snapshot: snapshot).frame(maxWidth: .infinity, alignment: .leading)
            }
            if snapshot.samples.count > 1 { SpeedChart(snapshot: snapshot) }
            if snapshot.kind == .analysis { RecentMatches(jobID: snapshot.jobID, matches: snapshot.counts.match) }
            if !snapshot.inFlight.isEmpty { InFlightList(files: snapshot.inFlight) }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.largeTitle.weight(.semibold)).accessibilityAddTraits(.isHeader)
            // Ein langer Pfad soll die Knöpfe nicht in die nächste Zeile drängen.
            Text(FolderReference(path: job.configuration.sourcePath, bookmark: Data())?.displayPath ?? "")
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var actions: some View {
        if !model.isRunning {
            if job.state.isResumable {
                Button("Neue Analyse") { Task { await model.start(.analysis) } }.disabled(!model.requirements(for: .analysis).isEmpty)
                Button("Fortsetzen") { Task { await model.resume(job) } }.buttonStyle(.borderedProminent)
            } else if snapshot.kind == .analysis, snapshot.counts.uncertain > 0 {
                Button("Unsichere prüfen (\(snapshot.counts.uncertain))") { isReviewing = true }.buttonStyle(.borderedProminent)
            }
            if snapshot.kind == .analysis, snapshot.state == .completed, snapshot.counts.copied > 0 {
                Button("Zielordner zeigen", action: revealDestination)
            }
            if snapshot.kind == .analysis, snapshot.counts.processed > 0 {
                Button("Grenzen einstellen …") { model.adjustedJob = job }
            }
        }
    }

    @ViewBuilder private var notices: some View {
        if let reason = snapshot.pauseReason, reason != .user {
            Notice(symbol: "externaldrive.badge.exclamationmark", color: Theme.uncertain, text: reason.text) {
                Button("Fortsetzen") { model.continueRun() }
            }
        }
        if !model.isRunning, let failure = job.failure {
            Notice(symbol: "exclamationmark.triangle.fill", color: Theme.failure, text: failure.text)
        }
        if !model.isRunning, snapshot.counts.failed + snapshot.counts.copyFailed > 0 {
            Notice(symbol: "exclamationmark.triangle.fill", color: Theme.failure,
                   text: failureText) {
                Button("Erneut versuchen") { Task { await model.retryFailures(of: job) } }
            }
        }
        if !job.unreadableFolders.isEmpty {
            Notice(symbol: "folder.badge.questionmark", color: Theme.uncertain,
                   text: String(localized: "Diese Ordner ließen sich nicht lesen und fehlen in der Analyse: \(job.unreadableFolders.prefix(5).joined(separator: ", "))"))
        }
    }

    private var failureText: String {
        [snapshot.counts.failed > 0 ? String(localized: "\(snapshot.counts.failed) Bilder ließen sich nicht verarbeiten.") : nil,
         snapshot.counts.copyFailed > 0 ? String(localized: "\(snapshot.counts.copyFailed) Treffer ließen sich nicht kopieren.") : nil]
            .compactMap(\.self).joined(separator: " ")
    }

    @ViewBuilder private var progress: some View {
        if snapshot.state == .scanning {
            ProgressView("Bilder werden gezählt …").progressViewStyle(.linear)
        } else {
            VStack(alignment: .leading, spacing: Theme.Space.medium) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.medium) {
                    Text(snapshot.fractionCompleted, format: .percent.precision(.fractionLength(0)))
                        .font(.system(size: 52, weight: .semibold, design: .rounded)).monospacedDigit()
                        .contentTransition(.numericText())
                    VStack(alignment: .leading) {
                        Text("\(snapshot.counts.processed) von \(snapshot.counts.total) Bildern")
                        Text("\(snapshot.counts.pending) ausstehend").foregroundStyle(.secondary)
                    }
                    .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                DistributionBar(counts: snapshot.counts)
                Legend(counts: snapshot.counts, kind: snapshot.kind)
            }
        }
    }

    private func revealDestination() {
        guard let access = FolderAccess(FolderReference(path: job.configuration.destinationPath, bookmark: job.configuration.destinationBookmark)) else {
            model.message = UserMessage(title: String(localized: "Zielordner nicht erreichbar"), detail: JobFailure.destinationUnavailable.text)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([access.url])
    }
}

private struct Legend: View {
    let counts: JobCounts
    let kind: JobKind

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), alignment: .leading)], alignment: .leading, spacing: Theme.Space.medium) {
            ForEach(DistributionBar.order, id: \.self) { outcome in
                entry(outcome.title, counts[outcome], outcome.symbol, outcome.color)
            }
            if kind == .analysis { entry("Kopiert", counts.copied, "doc.on.doc.fill", .primary) }
        }
    }

    private func entry(_ title: LocalizedStringResource, _ count: Int, _ symbol: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(count, format: .number).font(.title2.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(color).frame(width: 16, height: 16)
                Text(title).foregroundStyle(.secondary)
            }
            .font(.callout)
        }
        .opacity(count == 0 ? 0.55 : 1)
        .accessibilityElement(children: .combine)
    }
}

/// Zwei Spalten aus Bezeichnung und Wert.
private struct Facts<Rows: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            Text(title).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.large, verticalSpacing: Theme.Space.small) { rows }
        }
        .monospacedDigit()
    }
}

private struct Fact: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).fontWeight(.medium).contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
    }
}

private struct TimeColumn: View {
    let snapshot: JobSnapshot

    var body: some View {
        Facts(title: "Zeit") {
            if snapshot.state == .running || snapshot.state == .paused {
                Fact(title: "Verbleibend", value: snapshot.remainingSeconds.map(Format.duration) ?? String(localized: "wird gemessen …"))
                Fact(title: "Voraussichtlich fertig", value: snapshot.estimatedCompletion.map(Format.moment) ?? "–")
            }
            Fact(title: "Laufzeit ohne Pausen", value: Format.duration(snapshot.activeSeconds))
            Fact(title: "Gestartet", value: snapshot.startedAt.map(Format.moment) ?? "–")
        }
    }
}

private struct SpeedColumn: View {
    let snapshot: JobSnapshot

    var body: some View {
        Facts(title: "Geschwindigkeit") {
            if snapshot.state == .running {
                Fact(title: "Aktuell", value: String(localized: "\(Format.rate(snapshot.currentRate)) Bilder/s"))
                Fact(title: "Aktuell pro Minute", value: String(localized: "\(Format.rate(snapshot.currentRate * 60)) Bilder/min"))
            }
            Fact(title: "Durchschnitt", value: String(localized: "\(Format.rate(snapshot.averageRate)) Bilder/s"))
            if let seconds = snapshot.meanItemSeconds {
                Fact(title: "Bearbeitung je Bild", value: Format.milliseconds(seconds))
                    .help("So lange braucht ein einzelnes Bild. Weil mehrere gleichzeitig laufen, ist der Durchsatz höher.")
            }
        }
    }
}

private struct SpeedChart: View {
    let snapshot: JobSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            Text("Bilder pro Sekunde im Verlauf").font(.headline)
            Chart(snapshot.samples, id: \.activeSeconds) { sample in
                AreaMark(x: .value("Laufzeit", sample.activeSeconds), y: .value("Bilder/s", sample.imagesPerSecond))
                    .foregroundStyle(.linearGradient(colors: [Theme.brand.opacity(0.28), Theme.brand.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Laufzeit", sample.activeSeconds), y: .value("Bilder/s", sample.imagesPerSecond))
                    .foregroundStyle(Theme.brand).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                if snapshot.averageRate > 0 {
                    RuleMark(y: .value("Durchschnitt", snapshot.averageRate))
                        .foregroundStyle(.secondary.opacity(0.35)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                }
            }
            .chartYScale(domain: .automatic(includesZero: true))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { value in
                    AxisGridLine()
                    AxisValueLabel { if let seconds = value.as(Double.self) { Text(Format.duration(seconds)) } }
                }
            }
            .frame(height: 170)
            .accessibilityLabel("Bilder pro Sekunde im Verlauf")
        }
    }
}

/// Die neuesten Funde. Zeigt während des Laufs, dass die Erkennung das Richtige findet.
private struct RecentMatches: View {
    let jobID: Int64
    let matches: Int
    @Environment(AppModel.self) private var model
    @State private var items: [JobItem] = []
    @State private var folders: JobFolders?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            if !items.isEmpty {
                Text("Zuletzt gefunden").font(.headline)
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(items) { item in
                            PhotoThumbnail(url: folders?.source.url.appending(path: item.relativePath), item: item)
                                .frame(width: 132, height: 100)
                                .clipShape(.rect(cornerRadius: 8))
                                .help(item.relativePath)
                                .accessibilityLabel(item.relativePath)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
        // Höchstens alle zwei Sekunden neu laden, auch wenn Treffer schneller eintreffen.
        .task(id: Refresh(jobID: jobID, matches: matches)) {
            if !items.isEmpty { try? await Task.sleep(for: .seconds(2)) }
            guard !Task.isCancelled, let services = model.services else { return }
            if folders == nil, let job = try? await services.store.job(jobID) { folders = JobFolders(job.configuration) }
            items = (try? await services.store.latestMatches(jobID, limit: 12)) ?? []
        }
        .onChange(of: jobID) { (items, folders) = ([], nil) }
    }

    private struct Refresh: Equatable {
        let jobID: Int64
        let matches: Int
    }
}

private struct InFlightList: View {
    let files: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            Text("Gerade in Arbeit").font(.headline)
            ForEach(files, id: \.self) { file in
                Text(file).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct BenchmarkResultView: View {
    let result: BenchmarkResult

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            Text("Hochrechnung: \(Format.duration(result.projectedSeconds)) für \(result.sourceImageCount) Bilder")
                .font(.title3.weight(.semibold))
            Text("Gemessen mit \(result.images) zufällig gewählten Bildern und \(result.workers) parallelen Vorgängen. Das Kopieren der Treffer ist nicht enthalten.")
                .foregroundStyle(.secondary)
            HStack(spacing: Theme.Space.page) {
                stage("Lesen", result.meanStages.read)
                stage("Dekodieren", result.meanStages.decode)
                stage("Gesichter finden", result.meanStages.detection)
                stage("Vergleichswerte", result.meanStages.embedding)
            }
        }
        .padding(Theme.Space.large)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.brand.opacity(0.08), in: .rect(cornerRadius: Theme.cornerRadius))
    }

    private func stage(_ title: LocalizedStringKey, _ seconds: Double) -> some View {
        VStack(alignment: .leading) {
            Text(Format.milliseconds(seconds)).font(.headline).monospacedDigit()
            Text(title).font(.callout).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
