import MemoryScanCore
import SwiftUI

/// Einrichtungsassistent. Der Schritt wird gespeichert, deshalb geht es nach einem Neustart an derselben Stelle weiter.
struct SetupView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<Int64> = []
    @State private var editing: ReferenceImage?

    private var step: SetupStep { model.settings.setupStep }

    var body: some View {
        HStack(spacing: 0) {
            steps.frame(width: 230)
            Divider()
            VStack(spacing: 0) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                navigation.padding(Theme.Space.large)
            }
        }
        .sheet(item: $editing) { FaceSelectionView(referenceID: $0.id) }
        .sheet(isPresented: Bindable(model).isCalibrating) { CalibrationView().environment(model) }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            Text("Einrichtung").font(.headline).padding(.bottom, Theme.Space.small)
            ForEach(SetupStep.allCases) { item in
                HStack(spacing: 10) {
                    Image(systemName: item.rawValue < step.rawValue && isDone(item) ? "checkmark.circle.fill" : item == step ? "circle.inset.filled" : "circle")
                        .foregroundStyle(item.rawValue <= step.rawValue ? Theme.brand : .secondary)
                    Text(title(item)).fontWeight(item == step ? .semibold : .regular).foregroundStyle(item.rawValue <= step.rawValue ? .primary : .secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(item == step ? .isSelected : [])
            }
            Spacer()
            Label("Alles bleibt auf diesem Mac", systemImage: "lock.fill").font(.callout).foregroundStyle(.secondary)
        }
        .padding(Theme.Space.large)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary)
    }

    private func title(_ step: SetupStep) -> LocalizedStringKey {
        switch step {
        case .welcome: "Willkommen"
        case .models: "KI-Modelle"
        case .references: "Referenzbilder"
        case .source: "Quellordner"
        case .destination: "Zielordner"
        case .trial: "Testlauf"
        case .start: "Start"
        }
    }

    private func isDone(_ step: SetupStep) -> Bool {
        switch step {
        case .welcome, .start: true
        case .models: model.modelsReady
        case .references: model.usableReferenceCount > 0
        case .source: model.settings.source != nil
        case .destination: model.settings.destination != nil
        case .trial: model.jobs.contains { $0.configuration.kind == .calibration && $0.state == .completed }
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .welcome: page { welcome }
        case .models: page { models }
        case .references:
            if model.references.isEmpty { ReferenceDropArea() } else {
                ScrollView { ReferenceGallery(selection: $selection, editing: $editing).padding(Theme.Space.page) }.modifier(ReferenceDrop())
                    .overlay(alignment: .bottomTrailing) {
                        Button("Weitere hinzufügen …") { Task { await model.importReferences(FolderPicker.chooseImages()) } }
                            .controlSize(.large).padding(Theme.Space.large).disabled(model.isImporting)
                    }
            }
        case .source:
            page {
                PageHeader(title: "Wo liegen deine Fotos?", subtitle: "MemoryScan durchsucht diesen Ordner mit allen Unterordnern. Es bekommt dafür nur Leserechte und kann nichts darin ändern.")
                Form { FolderRow(title: "Quellordner", folder: model.settings.source, placeholder: "Noch nicht gewählt", choose: model.chooseSource) }.formStyle(.grouped)
            }
        case .destination:
            page {
                PageHeader(title: "Wohin mit deinen Bildern?", subtitle: "Bilder mit dir werden unverändert hierher kopiert, samt Aufnahmedatum und Ort. Diesen Ordner kannst du danach in Apple Fotos importieren.")
                Form { FolderRow(title: "Zielordner", folder: model.settings.destination, placeholder: "Noch nicht gewählt", choose: model.chooseDestination) }.formStyle(.grouped)
            }
        case .trial:
            page {
                PageHeader(title: "Möchtest du vorher testen?", subtitle: "Ein Testlauf passt die Erkennung an deine Fotos an. Gerade bei Kinderbildern lohnt sich das, denn die Modelle wurden vor allem mit Erwachsenen trainiert.")
                Button("Testlauf …") { model.isCalibrating = true }.controlSize(.large)
                Text("Du kannst ihn auch überspringen und später in den Einstellungen nachholen.").foregroundStyle(.secondary)
            }
        case .start:
            page {
                PageHeader(title: "Alles bereit", subtitle: "Du kannst die Analyse jederzeit pausieren oder stoppen und später weitermachen.")
                Form {
                    LabeledContent("Quelle") { Text(model.settings.source?.displayPath ?? "–").lineLimit(1).truncationMode(.middle) }
                    LabeledContent("Ziel") { Text(model.settings.destination?.displayPath ?? "–").lineLimit(1).truncationMode(.middle) }
                    LabeledContent("Referenzbilder") { Text(model.usableReferenceCount, format: .number) }
                    LabeledContent("Empfindlichkeit") { Text(model.settings.sensitivity.title) }
                }
                .formStyle(.grouped)
                ForEach(model.requirements(for: .analysis)) { Label($0.text, systemImage: "exclamationmark.circle.fill").foregroundStyle(Theme.uncertain) }
            }
        }
    }

    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.large) { content() }
                .padding(Theme.Space.page).frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private var welcome: some View {
        ContactSheet().padding(.vertical, Theme.Space.medium)
        PageHeader(title: "Finde dich in deinen alten Fotos", subtitle: "Du zeigst MemoryScan ein paar Bilder von dir. Es durchsucht dann deinen Fotobestand und kopiert jedes Bild, auf dem du zu sehen bist, in einen eigenen Ordner.")
        VStack(alignment: .leading, spacing: Theme.Space.medium) {
            Label("Deine Originale werden nie verändert, verschoben oder gelöscht.", systemImage: "checkmark.shield")
            Label("Kein Foto verlässt deinen Mac. Ins Internet geht MemoryScan nur, um die KI-Modelle zu laden.", systemImage: "wifi.slash")
            Label("Bei unsicheren Bildern entscheidest du.", systemImage: "hand.raised")
        }
    }

    @ViewBuilder private var models: some View {
        PageHeader(title: "KI-Modelle installieren", subtitle: "MemoryScan braucht zwei kleine Modelle, zusammen etwa 39 MB. Sie kommen vom OpenCV-Projekt auf GitHub und werden nach dem Laden geprüft.")
        ForEach(model.modelStatuses) { ModelRow(status: $0, removing: .constant(nil)) }
    }

    private var navigation: some View {
        HStack {
            if step != .welcome { Button("Zurück") { move(-1) } }
            Spacer()
            if step == .start {
                Button("Später starten") { finish(start: false) }
                Button("Analyse starten") { finish(start: true) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!model.requirements(for: .analysis).isEmpty)
            } else if step == .models, !model.modelsReady {
                let isBusy = model.modelStatuses.contains { $0.installation.isBusy }
                Button(isBusy ? "Wird installiert …" : "Modelle installieren") { Task { await model.installModels() } }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(isBusy)
            } else {
                if !isDone(step) { Button("Überspringen") { move(1) } }
                Button("Weiter") { move(1) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!isDone(step))
            }
        }
        .controlSize(.large)
    }

    private func move(_ offset: Int) {
        if let next = SetupStep(rawValue: step.rawValue + offset) { model.settings.setupStep = next }
    }

    private func finish(start: Bool) {
        model.settings.setupCompleted = true
        model.section = .overview
        if start { Task { await model.start(.analysis) } }
    }
}

/// Kontaktbogen aus gezeichneten Abzügen, auf dem einige Gesichter eingekreist sind.
private struct ContactSheet: View {
    @State private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let marked: Set<Int> = [1, 6, 9]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
            ForEach(0..<12, id: \.self) { index in
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(hue: 0.09 + Double(index % 4) * 0.02, saturation: 0.18, brightness: 0.62 + Double((index * 5) % 7) * 0.035))
                    .aspectRatio(3 / 2, contentMode: .fit)
                    .overlay(alignment: .bottom) {
                        Image(systemName: index % 3 == 2 ? "person.2.fill" : "person.fill").resizable().scaledToFit()
                            .foregroundStyle(.black.opacity(0.32)).padding(.horizontal, 14).padding(.top, 9)
                    }
                    .clipped()
                    .overlay {
                        if marked.contains(index) {
                            MarkerLoop(progress: drawn ? 1 : 0)
                                .stroke(Theme.brand, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                                .padding(.horizontal, 18).padding(.vertical, 2)
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.5).delay(0.25 + Double(index) * 0.06), value: drawn)
                        }
                    }
            }
        }
        .padding(12)
        .background(Color(white: 0.12), in: .rect(cornerRadius: 8))
        .accessibilityHidden(true)
        .onAppear { drawn = true }
    }
}
