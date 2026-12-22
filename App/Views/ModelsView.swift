import MemoryScanCore
import SwiftUI

struct ModelsView: View {
    @Environment(AppModel.self) private var model
    @State private var removing: ModelStatus?
    @State private var isVerifying = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.page) {
                PageHeader(title: "KI-Modelle", subtitle: "Beide Modelle laufen nur auf diesem Mac. Eine Internetverbindung braucht MemoryScan allein für ihren Download.") {
                    Button("Alle prüfen") {
                        isVerifying = true
                        Task {
                            await model.verifyModels()
                            isVerifying = false
                        }
                    }
                    .disabled(isVerifying || model.modelStatuses.contains { $0.installation.isBusy })
                    .help("Vergleicht die Dateien mit den hinterlegten Prüfsummen")
                }
                if !model.modelsReady, !model.modelStatuses.contains(where: { $0.installation.isBusy }) {
                    Button("Modelle installieren") { Task { await model.installModels() } }.buttonStyle(.borderedProminent).controlSize(.large)
                }
                ForEach(model.modelStatuses) { ModelRow(status: $0, removing: $removing) }
            }
            .padding(Theme.Space.page)
            .frame(maxWidth: Theme.contentWidth).frame(maxWidth: .infinity)
        }
        .navigationTitle("KI-Modelle")
        .confirmationDialog("\(removing?.descriptor.name ?? "") entfernen?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { status in
            Button("Modell entfernen", role: .destructive) { Task { await model.removeModel(status.id) } }
        } message: { _ in
            Text("Ohne dieses Modell kann MemoryScan keine Bilder analysieren. Deine Referenzen und Ergebnisse bleiben erhalten.")
        }
    }
}

struct ModelRow: View {
    let status: ModelStatus
    @Binding var removing: ModelStatus?
    @Environment(AppModel.self) private var model
    @State private var isUpdating = false

    var body: some View {
        let descriptor = status.descriptor
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(descriptor.name).font(.title3.weight(.semibold))
                    Text(descriptor.role == .detector ? "Findet Gesichter in einem Bild" : "Vergleicht Gesichter mit deinen Referenzen").foregroundStyle(.secondary)
                }
                Spacer()
                actions
            }
            state
            HStack(spacing: Theme.Space.large) {
                Text("Version \(descriptor.version)")
                Text(Format.bytes(descriptor.byteCount))
                Link("Lizenz \(descriptor.license)", destination: descriptor.licenseURL)
                Link("Quelle", destination: descriptor.sourceURL)
            }
            .font(.callout).foregroundStyle(.secondary)
            Text(verbatim: "SHA-256 \(descriptor.sha256)").font(.caption.monospaced()).foregroundStyle(.tertiary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
        .padding(Theme.Space.large)
        .background(.background.secondary, in: .rect(cornerRadius: Theme.cornerRadius))
        .alert("\(descriptor.name) aktualisieren?", isPresented: $isUpdating) {
            Button("Aktualisieren") { Task { await model.reinstallModel(status.id) } }
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Danach berechnet MemoryScan alle Referenzen neu. Begonnene Analysen lassen sich nicht fortsetzen, und bereits analysierte Bilder müssen neu untersucht werden.")
        }
    }

    @ViewBuilder private var actions: some View {
        switch status.installation {
        case .downloading, .verifying: Button("Abbrechen") { Task { await model.cancelModel(status.id) } }
        case .missing: Button("Installieren") { install() }
        case .failed: Button("Erneut versuchen") { install() }
        case .corrupt: Button("Reparieren") { install() }
        case .outdated: Button("Aktualisieren …") { isUpdating = true }.disabled(model.isRunning)
        case .installed:
            Menu("Verwalten") {
                Button("Neu laden") { install() }
                Button("Entfernen …", role: .destructive) { removing = status }
            }
            .fixedSize().disabled(model.isRunning)
        }
    }

    @ViewBuilder private var state: some View {
        switch status.installation {
        case .missing: Label("Nicht installiert", systemImage: "arrow.down.circle").foregroundStyle(.secondary)
        case .downloading(let bytes):
            ProgressView(value: Double(min(bytes, status.descriptor.byteCount)), total: Double(status.descriptor.byteCount)) {
                Text("Wird geladen")
            } currentValueLabel: {
                Text("\(Format.bytes(bytes)) von \(Format.bytes(status.descriptor.byteCount))").monospacedDigit()
            }
        case .verifying: HStack { ProgressView().controlSize(.small); Text("Prüfsumme wird verglichen") }
        case .installed(_, let date):
            Label { Text("Installiert und geprüft, seit \(date.formatted(date: .abbreviated, time: .omitted))") } icon: {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.brand)
            }
        case .outdated(let version): Label("Version \(version) ist installiert. Eine neue Version liegt bereit.", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(Theme.uncertain)
        case .corrupt: Label("Beschädigt. Die Datei passt nicht zur Prüfsumme.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.failure)
        case .failed(let error): Label(error.text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.failure)
        }
    }

    private func install() { Task { await model.reinstallModel(status.id) } }
}
