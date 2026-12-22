import MemoryScanCore
import SwiftUI

struct OutcomeBadge: View {
    let outcome: Outcome
    var decision = ReviewDecision.none

    var body: some View {
        Label {
            Text(decision == .none ? outcome.title : decision.title)
        } icon: {
            Image(systemName: outcome.symbol)
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(outcome.color)
    }
}

/// Anteil jeder Kategorie an allen Bildern. Der graue Rest ist noch offen.
struct DistributionBar: View {
    let counts: JobCounts
    static let order: [Outcome] = [.match, .uncertain, .noMatch, .noFace, .skipped, .failed]

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 1.5) {
                ForEach(Self.order, id: \.self) { outcome in
                    let share = counts.total > 0 ? Double(counts[outcome]) / Double(counts.total) : 0
                    if share > 0 {
                        Rectangle().fill(outcome.color).frame(width: max(2, share * proxy.size.width - 1.5))
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 14)
        .background(.quaternary)
        .clipShape(.capsule)
        .animation(.linear(duration: 0.25), value: counts)
        .accessibilityElement()
        .accessibilityLabel("Verteilung der Ergebnisse")
        .accessibilityValue(Self.order.filter { counts[$0] > 0 }.map { "\(String(localized: $0.title)): \(counts[$0])" }.joined(separator: ", "))
    }
}

/// Zeigt, wo ein Ähnlichkeitswert zwischen den beiden Schwellen liegt. Bewusst keine Prozentangabe.
struct SimilarityScale: View {
    let similarity: Double
    let thresholds: Thresholds
    private let range = 0.0...0.8

    private func position(_ value: Double) -> Double {
        (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    HStack(spacing: 2) {
                        Rectangle().fill(Theme.negative.opacity(0.35)).frame(width: position(thresholds.uncertain) * width)
                        Rectangle().fill(Theme.uncertain.opacity(0.55))
                            .frame(width: max(0, (position(thresholds.match) - position(thresholds.uncertain)) * width))
                        Rectangle().fill(Theme.brand.opacity(0.6))
                    }
                    .frame(height: 6)
                    .clipShape(.capsule)
                    Circle().fill(.background).stroke(.primary, lineWidth: 2.5).frame(width: 13, height: 13)
                        .offset(x: position(similarity) * (width - 13))
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 14)
            HStack {
                Text("anders")
                Spacer()
                Text("ähnlich")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement()
        .accessibilityLabel("Ähnlichkeit")
        .accessibilityValue("\(Format.similarity(similarity)), Treffer ab \(Format.similarity(thresholds.match)), prüfen ab \(Format.similarity(thresholds.uncertain))")
    }
}

/// Vorschaubild mit festem Platzbedarf, damit beim Laden nichts springt.
struct PhotoThumbnail: View {
    let url: URL?
    var size = 320
    var face: CGRect?
    /// Richtet den Ausschnitt am erkannten Gesicht aus, damit Ganzkörperfotos den Kopf nicht verlieren.
    var item: JobItem?
    @Environment(AppModel.self) private var model
    @State private var image: NSImage?
    @State private var focus = UnitPoint.center
    @State private var failed = false

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let image {
                    FocusedImage(image: image, focus: focus).transition(.opacity)
                } else if failed {
                    Image(systemName: "photo.badge.exclamationmark").font(.title2).foregroundStyle(.secondary)
                        .accessibilityLabel("Vorschau nicht verfügbar")
                }
            }
            .clipped()
            .task(id: Key(url: url, face: face)) {
                guard let url else { return failed = true }
                let loaded = await model.thumbnails.image(at: url, size: size, face: face)
                if let item, let index = item.bestFaceIndex, let faces = try? await model.services?.store.faces(of: item), faces.indices.contains(index) {
                    focus = UnitPoint(x: faces[index].box.midX, y: faces[index].box.midY)
                }
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.15)) { (image, failed) = (loaded, loaded == nil) }
            }
    }

    private struct Key: Equatable {
        let url: URL?
        let face: CGRect?
    }
}

/// Füllt die Fläche mit dem Bild und hält den Fokuspunkt möglichst mittig.
private struct FocusedImage: View {
    let image: NSImage
    let focus: UnitPoint

    var body: some View {
        GeometryReader { proxy in
            let scale = max(proxy.size.width / max(1, image.size.width), proxy.size.height / max(1, image.size.height))
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            Image(nsImage: image).resizable().interpolation(.medium)
                .frame(width: size.width, height: size.height)
                .offset(x: min(0, max(proxy.size.width - size.width, proxy.size.width / 2 - focus.x * size.width)),
                        y: min(0, max(proxy.size.height - size.height, proxy.size.height / 2 - focus.y * size.height)))
        }
    }
}

/// Ordnet Elemente zeilenweise an und bricht um, wenn der Platz nicht reicht.
struct FlowLayout: Layout {
    var spacing = 8.0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(for: subviews, width: proposal.width ?? .infinity)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(for: subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .unspecified)
        }
    }

    private func frames(for subviews: Subviews, width: CGFloat) -> [CGRect] {
        var origin = CGPoint.zero, rowHeight = 0.0
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if origin.x > 0, origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
                rowHeight = 0
            }
            defer {
                origin.x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            return CGRect(origin: origin, size: size)
        }
    }
}

/// Überschrift mit Erklärung am Anfang einer Seite.
struct PageHeader<Actions: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.large) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.largeTitle.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack { actions }
        }
    }
}

extension PageHeader where Actions == EmptyView {
    init(title: LocalizedStringKey, subtitle: LocalizedStringKey) { self.init(title: title, subtitle: subtitle) { EmptyView() } }
}

/// Hinweis innerhalb einer Seite.
struct Notice<Actions: View>: View {
    let symbol: String
    let color: Color
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.medium) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            actions
        }
        .padding(Theme.Space.medium)
        .background(color.opacity(0.1), in: .rect(cornerRadius: Theme.cornerRadius))
        .accessibilityElement(children: .contain)
    }
}

extension Notice where Actions == EmptyView {
    init(symbol: String, color: Color, text: String) { self.init(symbol: symbol, color: color, text: text) { EmptyView() } }
}

struct FolderRow: View {
    let title: LocalizedStringKey
    let folder: FolderReference?
    let placeholder: LocalizedStringKey
    let choose: () -> Void
    var clear: (() -> Void)?

    var body: some View {
        LabeledContent {
            HStack {
                if let clear, folder != nil { Button("Entfernen", action: clear) }
                Button(folder == nil ? "Wählen …" : "Ändern …", action: choose)
            }
        } label: {
            Text(title)
            if let folder {
                Text(folder.displayPath).lineLimit(1).truncationMode(.middle).help(folder.path)
            } else {
                Text(placeholder)
            }
        }
    }
}
