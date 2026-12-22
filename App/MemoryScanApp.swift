import SwiftUI

@main
struct MemoryScanApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("MemoryScan", id: "main") {
            RootView()
                .environment(model)
                .tint(Color.accentColor)
                .frame(minWidth: 860, minHeight: 580)
                .onAppear { delegate.model = model }
                #if DEBUG
                .task { await Automation.runIfRequested(model) }
                #endif
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Neue Analyse") { Task { await model.start(.analysis) } }
                    .keyboardShortcut("n")
                    .disabled(model.phase != .ready || model.isRunning || !model.requirements(for: .analysis).isEmpty)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Einstellungen …") { model.section = .settings }
                    .keyboardShortcut(",")
                    .disabled(model.phase != .ready || !model.settings.setupCompleted)
            }
            CommandMenu("Analyse") {
                if model.snapshot?.pauseReason != nil {
                    Button("Fortsetzen") { model.continueRun() }.keyboardShortcut("p").disabled(!model.isRunning)
                } else {
                    Button("Pausieren") { model.pause() }.keyboardShortcut("p").disabled(!model.isRunning)
                }
                Button("Stoppen") { model.stop() }.keyboardShortcut(".").disabled(!model.isRunning)
                Divider()
                Button("Testlauf …") { model.isCalibrating = true }
                    .disabled(model.phase != .ready || !model.settings.setupCompleted || model.isRunning)
            }
            CommandGroup(replacing: .help) { LicensesButton() }
            CommandGroup(after: .sidebar) {
                ForEach(Array(SidebarSection.allCases.enumerated()), id: \.element) { index, section in
                    Button { model.section = section } label: { Text(section.title) }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                        .disabled(model.phase != .ready || !model.settings.setupCompleted)
                }
                Divider()
            }
        }

        Window("Lizenzen", id: "licenses") { LicensesView().tint(Color.accentColor).frame(minWidth: 620, minHeight: 400) }
            .defaultSize(width: 820, height: 600)
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
    }
}

private struct LicensesButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View { Button("Lizenzen") { openWindow(id: "licenses") } }
}

/// Beendet eine laufende Analyse sauber, bevor die App schließt.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !(model?.isRunning ?? false) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.isRunning else { return .terminateNow }
        model.stop()
        Task {
            await model.waitForRun()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
