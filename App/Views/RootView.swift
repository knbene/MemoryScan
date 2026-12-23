import MemoryScanCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            switch model.phase {
            case .launching:
                ProgressView("MemoryScan wird geöffnet …").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let text):
                ContentUnavailableView("MemoryScan kann nicht starten", systemImage: "externaldrive.badge.exclamationmark", description: Text(text))
            case .ready where !model.settings.setupCompleted:
                SetupView()
            case .ready:
                MainView()
            }
        }
        .task { await model.launch() }
        // Solange der Testlauf offen ist, erscheint die Meldung dort.
        .modifier(MessageAlert(isActive: !model.isCalibrating && model.adjustedJob == nil))
    }
}

struct MessageAlert: ViewModifier {
    var isActive = true
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.alert(model.message?.title ?? "", isPresented: Binding(get: { isActive && model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: {
            Text(model.message?.detail ?? "")
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 280)
        } detail: {
            switch model.section ?? .overview {
            case .overview: OverviewView()
            case .references: ReferencesView()
            case .results: ResultsView()
            case .models: ModelsView()
            case .history: HistoryView()
            case .settings: SettingsView()
            }
        }
        .toolbar { RunControls() }
        .sheet(isPresented: $model.isCalibrating) { CalibrationView().environment(model) }
        .sheet(item: $model.adjustedJob) { LimitsView(job: $0).environment(model) }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.section) {
            ForEach(SidebarSection.allCases) { section in
                Label { Text(section.title) } icon: { Image(systemName: section.symbol) }
                    .badge(badge(section))
                    .tag(section)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if model.isRunning, let snapshot = model.snapshot {
                SidebarProgress(snapshot: snapshot) { model.section = .overview }
            }
        }
    }

    private func badge(_ section: SidebarSection) -> Text? {
        switch section {
        case .models where !model.modelsReady: Text(Image(systemName: "exclamationmark.triangle.fill")).foregroundStyle(Theme.uncertain)
        case .references where model.references.contains(where: { $0.status == .needsSelection }):
            Text(model.references.count { $0.status == .needsSelection }, format: .number)
        case .results where (model.snapshot?.counts.uncertain ?? 0) > 0 && model.snapshot?.kind == .analysis:
            Text(model.snapshot?.counts.uncertain ?? 0, format: .number)
        default: nil
        }
    }
}

private struct SidebarProgress: View {
    let snapshot: JobSnapshot
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(snapshot.state.title)
                    Spacer()
                    Text(snapshot.fractionCompleted, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                }
                .font(.caption.weight(.medium))
                ProgressView(value: snapshot.fractionCompleted).tint(Theme.brand)
            }
            .padding(Theme.Space.medium)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Öffnet die Übersicht")
    }
}

/// Start, Pause und Stopp sind von jeder Seite aus erreichbar.
struct RunControls: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if model.isRunning, let snapshot = model.snapshot {
                if snapshot.pauseReason != nil {
                    Button("Fortsetzen", systemImage: "play.fill") { model.continueRun() }.disabled(snapshot.isWindingDown)
                } else {
                    Button("Pausieren", systemImage: "pause.fill") { model.pause() }.disabled(snapshot.state != .running)
                }
                Button("Stoppen", systemImage: "stop.fill") { model.stop() }
                    .help("Beendet begonnene Bilder und stoppt. Du kannst später fortsetzen.")
            } else if let job = model.jobs.first(where: { $0.id == model.snapshot?.jobID }), job.state.isResumable {
                Button("Fortsetzen", systemImage: "play.fill") { Task { await model.resume(job) } }
                    .help("Setzt die gestoppte Analyse fort")
            } else {
                Button("Neue Analyse", systemImage: "play.fill") { Task { await model.start(.analysis) } }
                    .disabled(!model.requirements(for: .analysis).isEmpty)
                    .help("Startet eine neue Analyse des Quellordners")
            }
        }
    }
}
