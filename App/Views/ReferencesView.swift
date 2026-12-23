import MemoryScanCore
import SwiftUI
import UniformTypeIdentifiers

struct ReferencesView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<Int64> = []
    @State private var editing: ReferenceImage?

    var body: some View {
        Group {
            if model.references.isEmpty {
                ReferenceDropArea()
            } else {
                ScrollView {
                    ReferenceGallery(selection: $selection, editing: $editing)
                        .padding(Theme.Space.page)
                }
                .modifier(ReferenceDrop())
            }
        }
        .navigationTitle("Referenzbilder")
        .toolbar {
            ToolbarItemGroup {
                if !selection.isEmpty {
                    Button("Entfernen", systemImage: "trash") { removeSelection() }
                        .help("Entfernt die Referenz aus MemoryScan. Dein Originalfoto bleibt erhalten.")
                }
                Button("Hinzufügen", systemImage: "plus") { Task { await model.importReferences(FolderPicker.chooseImages()) } }
                    .disabled(model.isImporting)
            }
        }
        .sheet(item: $editing) { FaceSelectionView(referenceID: $0.id) }
        .onDeleteCommand(perform: removeSelection)
    }

    private func removeSelection() {
        let ids = selection
        selection = []
        Task { await model.removeReferences(ids) }
    }
}

/// Nimmt Bilder per Drag & Drop entgegen.
struct ReferenceDrop: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: Theme.cornerRadius).strokeBorder(Theme.brand, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                        .padding(8)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                Task { await model.importReferences(urls) }
                return !urls.isEmpty
            } isTargeted: { isTargeted = $0 }
    }
}

struct ReferenceDropArea: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: Theme.Space.large) {
            Image(systemName: "person.crop.rectangle.stack").font(.system(size: 46)).foregroundStyle(Theme.brand)
                .overlay { MarkerLoop().stroke(Theme.brand.opacity(0.5), style: StrokeStyle(lineWidth: 3, lineCap: .round)).padding(-22) }
                .padding(.bottom, Theme.Space.medium)
                .accessibilityHidden(true)
            Text("Zeig MemoryScan, wie du aussiehst").font(.title2.weight(.semibold))
            Text("Kinder verändern sich schnell. Lege für jedes Jahr zwei bis drei Bilder ab, auf denen dein Gesicht gut zu sehen ist.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
            if model.isImporting {
                ProgressView("Bilder werden geprüft …")
            } else {
                Button("Bilder auswählen …") { Task { await model.importReferences(FolderPicker.chooseImages()) } }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(!model.modelsReady)
                Text(model.modelsReady ? "oder hierher ziehen" : "Installiere zuerst die KI-Modelle").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(Theme.Space.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(ReferenceDrop())
    }
}

struct ReferenceGallery: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: Set<Int64>
    @Binding var editing: ReferenceImage?

    private var groups: [(year: Int?, images: [ReferenceImage])] {
        Dictionary(grouping: model.references, by: \.year)
            .sorted { ($0.key ?? .max) < ($1.key ?? .max) }
            .map { ($0.key, $0.value) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.page) {
            let open = model.references.count { $0.status == .needsSelection }
            PageHeader(title: "Referenzbilder", subtitle: "\(model.usableReferenceCount) von \(model.references.count) Bildern werden zum Vergleichen verwendet.") {
                if model.isImporting { ProgressView().controlSize(.small) }
            }
            if open > 0 {
                Notice(symbol: "person.2.fill", color: Theme.uncertain,
                       text: String(localized: "Auf \(open) Bildern sind mehrere Personen. Wähle dort dein Gesicht aus, sonst werden sie nicht verwendet.")) {
                    Button("Auswählen") { editing = model.references.first { $0.status == .needsSelection } }
                }
            }
            YearCoverage()
            ForEach(groups, id: \.year) { group in
                VStack(alignment: .leading, spacing: Theme.Space.medium) {
                    HStack(alignment: .firstTextBaseline) {
                        if let year = group.year { Text(verbatim: String(year)).font(.title3.weight(.semibold)) } else {
                            Text("Ohne Jahr").font(.title3.weight(.semibold))
                        }
                        if let year = group.year, let birth = model.settings.birthYear, year >= birth {
                            Text("etwa \(year - birth) Jahre alt").foregroundStyle(.secondary)
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 190), spacing: Theme.Space.medium, alignment: .top)], alignment: .leading, spacing: Theme.Space.large) {
                        ForEach(group.images) { image in
                            ReferenceCard(reference: image, isSelected: selection.contains(image.id)) {
                                if NSEvent.modifierFlags.contains(.command) { selection.formSymmetricDifference([image.id]) } else { selection = [image.id] }
                            } edit: { editing = image }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: Theme.contentWidth)
        .frame(maxWidth: .infinity)
    }
}

/// Zeigt je Jahr, ob Referenzen da sind. Lücken sind die häufigste Ursache für übersehene Kinderbilder.
private struct YearCoverage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let ready = model.references.filter { $0.status == .ready }.compactMap(\.year)
        let first = min(ready.min() ?? model.settings.startYear, model.settings.startYear)
        let last = max(ready.max() ?? model.settings.endYear, model.settings.endYear)
        let years = Array(first...last)
        if years.count <= 40 {
            let gaps = years.filter { !ready.contains($0) }
            VStack(alignment: .leading, spacing: Theme.Space.small) {
                HStack(spacing: 3) {
                    ForEach(years, id: \.self) { year in
                        let count = ready.count { $0 == year }
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(count == 0 ? AnyShapeStyle(.quaternary) : AnyShapeStyle(Theme.brand.opacity(min(1, 0.4 + 0.2 * Double(count)))))
                                .frame(height: 22)
                                .overlay { if count > 0 { Text(count, format: .number).font(.caption.weight(.semibold)).foregroundStyle(.white) } }
                            Text(verbatim: "’" + String(format: "%02d", year % 100)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .help(count == 0 ? "\(String(year)): keine Referenz" : "Referenzen aus \(String(year)): \(count)")
                    }
                }
                if !gaps.isEmpty {
                    Text(ready.isEmpty ? "Ordne deinen Referenzen ein Jahr zu. Dann siehst du hier, für welche Lebensjahre noch Bilder fehlen."
                         : "Für \(Format.years(gaps)) fehlen Referenzen. Bilder aus dieser Zeit werden leichter übersehen.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Abdeckung nach Jahren")
            .accessibilityValue(gaps.isEmpty ? Text("Alle Jahre haben Referenzen") : Text("Ohne Referenz: \(Format.years(gaps))"))
        }
    }
}

private struct ReferenceCard: View {
    let reference: ReferenceImage
    let isSelected: Bool
    let select: () -> Void
    let edit: () -> Void
    @Environment(AppModel.self) private var model

    private var hint: (text: String, color: Color)? {
        switch reference.status {
        case .needsSelection: (String(localized: "Gesicht auswählen"), Theme.uncertain)
        case .needsAnalysis: (String(localized: "Wird neu berechnet"), Theme.quiet)
        case .unusable: (reference.issues.first(where: \.isBlocking)?.text ?? String(localized: "Kein Gesicht gefunden"), Theme.failure)
        case .ready where model.outliers.contains(reference.id): (ReferenceIssue.outlier.text, Theme.uncertain)
        case .ready: reference.issues.first.map { ($0.text, Theme.uncertain) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.small) {
            PhotoThumbnail(url: model.services?.references.fileURL(reference), size: 340, face: reference.chosenFace?.box)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? Theme.brand : .clear, lineWidth: 3) }
                .contentShape(.rect)
                .onTapGesture(count: 2, perform: edit)
                .simultaneousGesture(TapGesture().onEnded(select))
            HStack {
                YearField(reference: reference)
                Spacer()
                if (reference.faces?.count ?? 0) > 1 {
                    Button("Gesicht", systemImage: "person.2", action: edit).labelStyle(.iconOnly).buttonStyle(.borderless)
                        .help("Anderes Gesicht auswählen")
                }
            }
            if reference.isLearned {
                Label("Beim Prüfen gelernt", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
            }
            if let hint {
                Label(hint.text, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(hint.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .contextMenu {
            Button("Gesicht auswählen …", action: edit)
            Button("Entfernen", role: .destructive) { Task { await model.removeReferences([reference.id]) } }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(reference.originalName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "Auswählen", select)
        .accessibilityAction(named: "Gesicht auswählen", edit)
    }
}

private struct YearField: View {
    let reference: ReferenceImage
    @Environment(AppModel.self) private var model

    var body: some View {
        let current = Calendar.current.component(.year, from: .now)
        Menu {
            Button("Ohne Jahr") { set(nil) }
            Divider()
            ForEach((max(1950, model.settings.birthYear ?? 1950)...current).reversed(), id: \.self) { year in
                Button { set(year) } label: {
                    if let birth = model.settings.birthYear { Text("\(String(year)) (\(year - birth) Jahre)") } else { Text(verbatim: String(year)) }
                }
            }
        } label: {
            if let year = reference.year { Text(verbatim: String(year)) } else { Text("Jahr zuordnen") }
        }
        .menuStyle(.button).buttonStyle(.borderless).fixedSize()
        .accessibilityLabel("Aufnahmejahr")
    }

    private func set(_ year: Int?) { Task { await model.setYear(year, for: reference) } }
}

/// Zeigt alle Gesichter eines Bildes. Ein Klick wählt die gesuchte Person.
struct FaceSelectionView: View {
    let referenceID: Int64
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var image: NSImage?
    @State private var hovered: Int?

    private var reference: ReferenceImage? { model.references.first { $0.id == referenceID } }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.large) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Welches Gesicht ist deins?").font(.title2.weight(.semibold))
                Text(reference?.originalName ?? "").foregroundStyle(.secondary)
            }
            if let image, let reference {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .overlay { faces(reference) }
                    .clipShape(.rect(cornerRadius: 10))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Text("Klicke auf dein Gesicht.").foregroundStyle(.secondary)
                Spacer()
                Button("Fertig") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(Theme.Space.large)
        .frame(minWidth: 640, idealWidth: 820, minHeight: 520, idealHeight: 660)
        .task {
            guard let reference, let url = model.services?.references.fileURL(reference) else { return }
            image = await model.thumbnails.image(at: url, size: 1400)
        }
    }

    private func faces(_ reference: ReferenceImage) -> some View {
        GeometryReader { proxy in
            ForEach(Array((reference.faces ?? []).enumerated()), id: \.offset) { index, face in
                let isChosen = reference.selectedFace == index
                let frame = CGRect(x: face.box.minX * proxy.size.width, y: face.box.minY * proxy.size.height,
                                   width: max(26, face.box.width * proxy.size.width), height: max(26, face.box.height * proxy.size.height))
                Button { Task { await model.selectFace(index, for: reference) } } label: {
                    ZStack {
                        if isChosen {
                            MarkerLoop().stroke(Theme.brand, style: StrokeStyle(lineWidth: max(3, frame.width * 0.05), lineCap: .round))
                                .padding(-frame.width * 0.16)
                        } else {
                            Ellipse().stroke(.white, lineWidth: hovered == index ? 3 : 1.5)
                        }
                    }
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? index : nil }
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .accessibilityLabel("Gesicht \(index + 1)")
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }
}
