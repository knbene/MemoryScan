import MemoryScanCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var erasing: Set<Store.Erasable>?
    @State private var benchmarkSize = 100

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Ordner") {
                FolderRow(title: "Quelle", folder: model.settings.source, placeholder: "Wird nur gelesen", choose: model.chooseSource)
                Toggle("Unterordner einbeziehen", isOn: $model.settings.recursive)
                FolderRow(title: "Ziel für Treffer", folder: model.settings.destination, placeholder: "Noch nicht gewählt", choose: model.chooseDestination)
                FolderRow(title: "Ziel für unsichere Treffer", folder: model.settings.uncertainDestination, placeholder: "Werden nicht kopiert",
                          choose: model.chooseUncertainDestination, clear: { model.settings.uncertainDestination = nil })
                Picker("Wenn der Dateiname schon vergeben ist", selection: $model.settings.collisionPolicy) {
                    ForEach(CollisionPolicy.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            Section("Welche Bilder") {
                Toggle("Nur einen Zeitraum untersuchen", isOn: $model.settings.limitsDates)
                if model.settings.limitsDates {
                    YearPicker(title: "Von", year: $model.settings.startYear)
                    YearPicker(title: "Bis", year: $model.settings.endYear)
                    Toggle("Bilder ohne Aufnahmedatum mitnehmen", isOn: $model.settings.includesUndated)
                }
                LabeledContent("Formate") {
                    HStack {
                        ForEach(ImageFormat.allCases.filter(\.isSupportedBySystem), id: \.self) { format in
                            Toggle(format.title, isOn: binding(format)).toggleStyle(.button)
                        }
                    }
                }
            }
            RecognitionSettings()
            Section("Leistung") {
                Stepper(value: $model.settings.workers, in: 1...WorkerLimits.maximum) {
                    Text("Bilder gleichzeitig: \(model.settings.workers)")
                    Text("Empfohlen für diesen Mac: \(WorkerLimits.recommended)")
                }
                LabeledContent {
                    HStack {
                        Picker("Anzahl Bilder", selection: $benchmarkSize) { ForEach([100, 500, 1000], id: \.self) { Text($0, format: .number).tag($0) } }
                            .labelsHidden().fixedSize()
                        Button("Messen") {
                            Task {
                                await model.start(.benchmark, sampleSize: benchmarkSize)
                                model.section = .overview
                            }
                        }
                        .disabled(model.isRunning || !model.requirements(for: .benchmark).isEmpty)
                    }
                } label: {
                    Text("Benchmark")
                    Text("Misst eine Stichprobe und schätzt die Dauer für den ganzen Quellordner. Es wird nichts kopiert.")
                }
            }
            Section("Du") {
                Picker(selection: $model.settings.birthYear) {
                    Text("Nicht angegeben").tag(Int?.none)
                    ForEach((1940...Calendar.current.component(.year, from: .now)).reversed(), id: \.self) { Text(verbatim: String($0)).tag(Int?.some($0)) }
                } label: {
                    Text("Geburtsjahr")
                    Text("Zeigt bei Referenzbildern dein ungefähres Alter.")
                }
            }
            Section {
                eraseRow("Analyseverlauf", "Alle Ergebnisse und Entscheidungen", [.history])
                eraseRow("Gesichtsdaten", "Berechnete Vergleichswerte aller Bilder. Gestoppte Analysen lassen sich danach nicht fortsetzen.", [.embeddings])
                eraseRow("Alles", "Referenzbilder, Gesichtsdaten und Verlauf", Set(Store.Erasable.allCases))
            } header: {
                Text("Gespeicherte Daten löschen")
            } footer: {
                Text("Deine Fotos im Quell- und Zielordner werden dabei nie angerührt.").foregroundStyle(.secondary)
            }
            Section {
                Button("Einrichtungsassistent erneut öffnen") { (model.settings.setupStep, model.settings.setupCompleted) = (.welcome, false) }.disabled(model.isRunning)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Einstellungen")
        .confirmationDialog("Gespeicherte Daten löschen?", isPresented: Binding(get: { erasing != nil }, set: { if !$0 { erasing = nil } }), presenting: erasing) { kinds in
            Button("Endgültig löschen", role: .destructive) { Task { await model.erase(kinds) } }
        } message: { _ in
            Text("Das lässt sich nicht rückgängig machen. Deine Fotos bleiben erhalten.")
        }
    }

    private func eraseRow(_ title: LocalizedStringKey, _ detail: LocalizedStringKey, _ kinds: Set<Store.Erasable>) -> some View {
        LabeledContent {
            Button("Löschen …", role: .destructive) { erasing = kinds }.disabled(model.isRunning)
        } label: {
            Text(title)
            Text(detail)
        }
    }

    private func binding(_ format: ImageFormat) -> Binding<Bool> {
        Binding { model.settings.formats.contains(format) } set: { isOn in
            if isOn { model.settings.formats.insert(format) } else if model.settings.formats.count > 1 { model.settings.formats.remove(format) }
        }
    }
}

private struct YearPicker: View {
    let title: LocalizedStringKey
    @Binding var year: Int

    var body: some View {
        Picker(title, selection: $year) {
            ForEach((1950...Calendar.current.component(.year, from: .now)).reversed(), id: \.self) { Text(verbatim: String($0)).tag($0) }
        }
    }
}

struct RecognitionSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section {
            Picker(selection: $model.settings.sensitivity) {
                ForEach(Sensitivity.allCases, id: \.self) { Text($0.title).tag($0) }
            } label: {
                Text("Empfindlichkeit")
                Text(model.settings.sensitivity.explanation)
            }
            if model.settings.sensitivity == .custom {
                threshold("Treffer ab", model.settings.customThresholds.match) { value in
                    model.settings.customThresholds = Thresholds(match: value, uncertain: model.settings.customThresholds.uncertain)
                }
                threshold("Prüfen ab", model.settings.customThresholds.uncertain) { value in
                    model.settings.customThresholds = Thresholds(match: model.settings.customThresholds.match, uncertain: value)
                }
            }
            Picker(selection: $model.settings.profile) {
                ForEach(AnalysisProfile.allCases, id: \.self) { Text($0.title).tag($0) }
            } label: {
                Text("Gründlichkeit")
                Text(model.settings.profile.explanation)
            }
            LabeledContent {
                Button("Testlauf …") { model.isCalibrating = true }.disabled(model.isRunning || !model.modelsReady || model.usableReferenceCount == 0)
            } label: {
                Text("An deine Bilder anpassen")
                Text("Du beurteilst einige Bilder, MemoryScan berechnet daraus passende Schwellen.")
            }
        } header: {
            Text("Erkennung")
        } footer: {
            Text("Ähnlichkeit ist ein Vergleichswert zwischen −1 und 1 und keine Wahrscheinlichkeit. Änderungen gelten für neue Analysen.").foregroundStyle(.secondary)
        }
    }

    private func threshold(_ title: LocalizedStringKey, _ value: Double, set: @escaping @MainActor @Sendable (Double) -> Void) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: Binding(get: { value }, set: set), in: Thresholds.allowedRange, step: 0.01).labelsHidden().frame(width: 220)
                Text(Format.similarity(value)).monospacedDigit().frame(width: 38, alignment: .trailing)
            }
        }
    }
}
