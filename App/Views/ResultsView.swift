import MemoryScanCore
import SwiftUI

/// Lädt Ergebnisse seitenweise, damit auch zehntausende Bilder flüssig bleiben.
@Observable
final class ResultsLoader {
    private(set) var items: [JobItem] = []
    private(set) var counts = JobCounts()
    private(set) var job: Job?
    private(set) var folders: JobFolders?
    private(set) var isLoaded = false
    @ObservationIgnored private var query: Query?
    @ObservationIgnored private var hasMore = false
    @ObservationIgnored private var isLoading = false
    private static let page = 300

    struct Query: Equatable {
        var jobID: Int64?
        var filter: ItemFilter
        var sort: ItemSort
        var search: String
        var revision: Int
    }

    func load(_ query: Query, store: Store?) async {
        guard let store, let jobID = query.jobID else {
            (items, job, folders, counts, isLoaded) = ([], nil, nil, JobCounts(), true)
            return
        }
        let isSame = job?.id == jobID
        // Die Grenzen einer Analyse können sich ändern, deshalb jedes Mal neu lesen.
        job = try? await store.job(jobID)
        if !isSame { folders = job.flatMap { JobFolders($0.configuration) } }
        self.query = query
        let fresh = (try? await store.items(jobID, filter: query.filter, sort: query.sort, search: query.search, limit: Self.page, offset: 0)) ?? []
        let counts = (try? await store.counts(jobID)) ?? JobCounts()
        guard !Task.isCancelled, self.query == query else { return }
        (items, self.counts, hasMore, isLoaded) = (fresh, counts, fresh.count == Self.page, true)
    }

    func loadMore(after item: JobItem, store: Store?) async {
        guard let store, let query, let jobID = query.jobID, hasMore, !isLoading, item.id == items.last?.id else { return }
        isLoading = true
        defer { isLoading = false }
        let next = (try? await store.items(jobID, filter: query.filter, sort: query.sort, search: query.search, limit: Self.page, offset: items.count)) ?? []
        guard self.query == query else { return }
        let known = Set(items.map(\.id))
        items += next.filter { !known.contains($0.id) }
        hasMore = next.count == Self.page
    }

    func replace(_ item: JobItem) {
        if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item }
    }

    func refreshCounts(store: Store?) async {
        if let store, let job { counts = (try? await store.counts(job.id)) ?? counts }
    }

    func url(_ item: JobItem) -> URL? { folders?.source.url.appending(path: item.relativePath, directoryHint: .notDirectory) }
}

struct ResultsView: View {
    @Environment(AppModel.self) private var model
    @State private var loader = ResultsLoader()
    @State private var filter = ItemFilter.outcome(.match)
    @State private var sort = ItemSort.similarity
    @State private var search = ""
    @State private var showsList = false
    @State private var selection: JobItem.ID?
    @State private var showsInspector = true
    @State private var isReviewing = false

    private var query: ResultsLoader.Query {
        // Während eines Laufs nur etwa alle 25 Bilder neu laden.
        let progress = model.isRunning ? (model.snapshot?.counts.processed ?? 0) / 25 : 0
        return .init(jobID: model.selectedJobID, filter: filter, sort: sort, search: search, revision: model.resultsRevision &* 1_000_000 &+ progress)
    }

    private var selected: JobItem? { loader.items.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            if model.selectedJobID == nil {
                ContentUnavailableView {
                    Label("Noch keine Ergebnisse", systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text("Nach der ersten Analyse findest du hier alle Bilder, sortiert nach Ergebnis.")
                } actions: {
                    Button("Zur Übersicht") { model.section = .overview }
                }
            } else {
                filterBar
                Divider()
                content
            }
        }
        .navigationTitle("Ergebnisse")
        .searchable(text: $search, prompt: "Dateipfad")
        .toolbar {
            ToolbarItemGroup {
                Picker("Darstellung", selection: $showsList) {
                    Label("Raster", systemImage: "square.grid.2x2").tag(false)
                    Label("Liste", systemImage: "list.bullet").tag(true)
                }
                .pickerStyle(.segmented)
                Menu("Sortieren", systemImage: "arrow.up.arrow.down") {
                    Picker("Sortieren", selection: $sort) { ForEach(ItemSort.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.inline)
                }
                if let job = loader.job {
                    Button("Bericht exportieren", systemImage: "square.and.arrow.up") { Task { await model.exportReport(for: job) } }
                        .help("Speichert alle Ergebnisse als CSV-Datei")
                }
                Button("Details", systemImage: "sidebar.trailing") { showsInspector.toggle() }
            }
        }
        .inspector(isPresented: $showsInspector) {
            ItemInspector(item: selected, loader: loader, decide: decide)
                .inspectorColumnWidth(min: 250, ideal: 290, max: 380)
        }
        .task(id: query) { await loader.load(query, store: model.services?.store) }
        .sheet(isPresented: $isReviewing, onDismiss: model.noteResultsChanged) {
            if let job = loader.job { ReviewView(job: job, mode: .uncertain) }
        }
    }

    private var filterBar: some View {
        FlowLayout(spacing: Theme.Space.small) {
            chip(.all, title: "Alle", count: loader.counts.processed, color: .primary, symbol: nil)
            ForEach(DistributionBar.order, id: \.self) { outcome in
                chip(.outcome(outcome), title: outcome.title, count: loader.counts[outcome], color: outcome.color, symbol: outcome.symbol)
            }
            if loader.counts.copyFailed > 0 {
                chip(.copyProblem, title: "Nicht kopiert", count: loader.counts.copyFailed, color: Theme.failure, symbol: "doc.badge.ellipsis")
            }
            if loader.counts.uncertain > 0, !model.isRunning {
                Button("Unsichere prüfen") { isReviewing = true }.buttonStyle(.borderedProminent)
            }
            if let job = loader.job, loader.counts.processed > 0, !model.isRunning {
                Button("Grenzen einstellen …") { model.adjustedJob = job }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Space.large).padding(.vertical, 10)
    }

    private func chip(_ value: ItemFilter, title: LocalizedStringResource, count: Int, color: Color, symbol: String?) -> some View {
        Button { filter = value } label: {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).foregroundStyle(color) }
                Text(title)
                Text(count, format: .number).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(filter == value ? AnyShapeStyle(color.opacity(0.18)) : AnyShapeStyle(.quaternary.opacity(0.5)), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(filter == value ? .isSelected : [])
    }

    @ViewBuilder private var content: some View {
        if loader.isLoaded, loader.items.isEmpty {
            ContentUnavailableView(search.isEmpty ? "Keine Bilder in dieser Kategorie" : "Nichts gefunden",
                                   systemImage: search.isEmpty ? "photo" : "magnifyingglass",
                                   description: Text(search.isEmpty ? "Wähle oben eine andere Kategorie." : "Kein Dateipfad enthält „\(search)“."))
        } else if showsList {
            ItemTable(loader: loader, selection: $selection)
        } else {
            ItemGrid(loader: loader, selection: $selection)
        }
    }

    private func decide(_ decision: ReviewDecision, _ item: JobItem, withdraw: Bool) {
        Task {
            let result = await model.decide(decision, on: item, folders: loader.folders, withdrawCopy: withdraw)
            if let updated = result.item { loader.replace(updated) }
            if let problem = result.problem { model.message = problem }
            await loader.refreshCounts(store: model.services?.store)
        }
    }
}

private struct ItemGrid: View {
    let loader: ResultsLoader
    @Binding var selection: JobItem.ID?
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 230), spacing: 10)], spacing: 10) {
                ForEach(loader.items) { item in
                    Button { selection = item.id } label: { cell(item) }
                        .buttonStyle(.plain)
                        .task { await loader.loadMore(after: item, store: model.services?.store) }
                }
            }
            .padding(Theme.Space.large)
        }
        .onChange(of: loader.items.first?.id, initial: true) { if selection == nil { selection = loader.items.first?.id } }
    }

    private func cell(_ item: JobItem) -> some View {
        let outcome = item.effectiveOutcome ?? .skipped
        return PhotoThumbnail(url: loader.url(item), item: item)
            .aspectRatio(4 / 3, contentMode: .fit)
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    Image(systemName: outcome.symbol).foregroundStyle(outcome.color)
                    if let similarity = item.similarity { Text(Format.similarity(similarity)).monospacedDigit() }
                    if item.copyState.isInDestination { Image(systemName: "doc.on.doc.fill").foregroundStyle(.secondary) }
                }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(.regularMaterial, in: .capsule)
                .padding(6)
            }
            .clipShape(.rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(selection == item.id ? Theme.brand : .clear, lineWidth: 3) }
            .contentShape(.rect)
            .accessibilityElement()
            .accessibilityLabel("\((item.relativePath as NSString).lastPathComponent), \(String(localized: outcome.title))")
            .accessibilityAddTraits(selection == item.id ? [.isButton, .isSelected] : .isButton)
    }
}

struct ItemTable: View {
    let loader: ResultsLoader
    @Binding var selection: JobItem.ID?
    @Environment(AppModel.self) private var model

    var body: some View {
        Table(loader.items, selection: $selection) {
            TableColumn("Datei") { item in
                HStack {
                    PhotoThumbnail(url: loader.url(item), size: 96, item: item).frame(width: 40, height: 30).clipShape(.rect(cornerRadius: 4))
                    Text(item.relativePath).lineLimit(1).truncationMode(.middle).help(item.relativePath)
                }
                .task { await loader.loadMore(after: item, store: model.services?.store) }
            }
            .width(min: 180, ideal: 320)
            TableColumn("Ergebnis") { item in
                if let outcome = item.effectiveOutcome { OutcomeBadge(outcome: outcome, decision: item.review) }
            }
            .width(min: 105, ideal: 125)
            TableColumn("Ähnlichkeit") { Text($0.similarity.map(Format.similarity) ?? "–").monospacedDigit() }.width(80)
            TableColumn("Aufgenommen") { item in
                if let date = item.capturedAt { Text(date, format: .dateTime.day().month().year()) } else { Text(verbatim: "–") }
            }
            .width(min: 90, ideal: 110)
            TableColumn("Kopie") { Text($0.copyState.title) }.width(min: 90, ideal: 130)
            TableColumn("Dauer") { Text($0.processingSeconds.map(Format.milliseconds) ?? "–").monospacedDigit() }.width(70)
        }
    }
}

struct ItemInspector: View {
    let item: JobItem?
    let loader: ResultsLoader
    let decide: (ReviewDecision, JobItem, Bool) -> Void
    @Environment(AppModel.self) private var model
    @State private var withdrawing: JobItem?

    var body: some View {
        if let item, let job = loader.job {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.large) {
                    MarkedPhoto(item: item, job: job, url: loader.url(item), size: 900, showsMarkers: model.settings.showsFaceMarkers)
                        .frame(maxHeight: 300)
                    Toggle("Gesichter markieren", isOn: Bindable(model).settings.showsFaceMarkers).toggleStyle(.switch).controlSize(.small)
                    if let outcome = item.effectiveOutcome { OutcomeBadge(outcome: outcome, decision: item.review).font(.headline) }
                    if let similarity = item.similarity {
                        VStack(alignment: .leading) {
                            Text("Ähnlichkeit \(Format.similarity(similarity))").font(.callout.weight(.medium)).monospacedDigit()
                            SimilarityScale(similarity: similarity, thresholds: job.configuration.thresholds)
                        }
                    }
                    if item.outcome != .failed, item.outcome != .skipped { decisions(item) }
                    details(item)
                }
                .padding(Theme.Space.large)
            }
            .confirmationDialog("Kopie aus dem Zielordner entfernen?", isPresented: Binding(get: { withdrawing != nil }, set: { if !$0 { withdrawing = nil } }),
                                presenting: withdrawing) { item in
                Button("Kopie in den Papierkorb legen") { decide(.rejected, item, true) }
                Button("Kopie behalten") { decide(.rejected, item, false) }
                Button("Abbrechen", role: .cancel) {}
            } message: { _ in
                Text("Das Bild wurde schon kopiert. Dein Original im Quellordner bleibt in jedem Fall erhalten.")
            }
        } else {
            ContentUnavailableView("Kein Bild ausgewählt", systemImage: "photo", description: Text("Klicke auf ein Bild, um Details zu sehen."))
        }
    }

    private func decisions(_ item: JobItem) -> some View {
        HStack {
            Button { decide(.confirmed, item, false) } label: { Label("Das bin ich", systemImage: "checkmark") }
                .disabled(item.review == .confirmed)
            Button {
                if item.copyState == .copied { withdrawing = item } else { decide(.rejected, item, false) }
            } label: { Label("Nicht ich", systemImage: "xmark") }
                .disabled(item.review == .rejected)
        }
    }

    private func details(_ item: JobItem) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            row("Datei", item.relativePath)
            row("Aufgenommen", item.capturedAt?.formatted(date: .long, time: .shortened) ?? String(localized: "Kein Datum in der Datei"))
            row("Größe", Format.bytes(item.byteCount))
            row("Gesichter", item.faceCount.formatted() + (item.hasUnassessableFaces ? " " + String(localized: "(nicht alle auswertbar)") : ""))
            row("Kopie", String(localized: item.copyState.title) + (item.copyPath.map { "\n\($0)" } ?? ""))
            if let issue = item.issue { row("Hinweis", issue.text) }
            if let seconds = item.processingSeconds { row("Bearbeitungszeit", Format.milliseconds(seconds)) }
            if let url = loader.url(item) {
                Button("Im Finder zeigen") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.link)
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Foto mit eingekreistem Gesicht.
struct MarkedPhoto: View {
    let item: JobItem
    let job: Job
    let url: URL?
    let size: Int
    let showsMarkers: Bool
    @Environment(AppModel.self) private var model
    @State private var image: NSImage?
    @State private var markers: [FaceMarkers.Marker] = []
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .overlay { if showsMarkers { FaceMarkers(markers: markers).id(item.id) } }
                    .clipShape(.rect(cornerRadius: 10))
                    .accessibilityLabel(item.relativePath)
            } else if failed {
                ContentUnavailableView("Bild nicht erreichbar", systemImage: "photo.badge.exclamationmark",
                                       description: Text("Ist das Laufwerk mit dem Quellordner angeschlossen?"))
            } else {
                Color.clear.aspectRatio(4 / 3, contentMode: .fit)
            }
        }
        .task(id: item) {
            guard let url else { return failed = true }
            async let photo = model.thumbnails.image(at: url, size: size)
            let faces = (try? await model.services?.store.faces(of: item)) ?? []
            let loaded = await photo
            guard !Task.isCancelled else { return }
            markers = faces.enumerated().map { index, face in
                .init(id: index, box: face.box, outcome: item.effectiveOutcome == .match ? .match : .uncertain,
                      isPrimary: index == item.bestFaceIndex && (item.effectiveOutcome == .match || item.effectiveOutcome == .uncertain))
            }
            (image, failed) = (loaded, loaded == nil)
        }
    }
}
