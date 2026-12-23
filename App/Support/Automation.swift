#if DEBUG
import AppKit
import MemoryScanCore
import SwiftUI

/// Spielt die echte App ohne Bedienung durch und speichert Bildschirmfotos des eigenen Fensters.
/// Nur in Debug-Builds enthalten. Aufruf: MEMORYSCAN_AUTOMATION=<Ordner im Sandbox-Container>
/// mit den Unterordnern „Referenzen“ und „Quelle“.
enum Automation {
    static func runIfRequested(_ model: AppModel) async {
        guard let path = ProcessInfo.processInfo.environment["MEMORYSCAN_AUTOMATION"] else { return }
        let root = URL(filePath: path, directoryHint: .isDirectory)
        let output = root.appending(path: "Bilder", directoryHint: .isDirectory)
        let destination = root.appending(path: "Ziel", directoryHint: .isDirectory)
        for folder in [output, destination] { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        while model.phase == .launching { try? await Task.sleep(for: .milliseconds(50)) }
        func log(_ text: String) { print("AUTOMATION \(text)") }

        func window() -> NSWindow? {
            NSApp.windows.first { $0.isVisible && $0.sheetParent != nil } ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
        }

        func capture(_ name: String, dark: Bool = false, after delay: Int = 900) async {
            window()?.contentView?.layoutSubtreeIfNeeded()
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            NSApp.activate(ignoringOtherApps: true)
            window()?.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .milliseconds(delay))
            guard let window = window(), let bitmap = image(of: window) else { return log("kein Fenster für \(name)") }
            try? bitmap.representation(using: .png, properties: [:])?.write(to: output.appending(path: "\(name).png"))
            log("Bild \(name)")
        }

        /// Schickt einen echten Tastendruck an das vorderste Fenster.
        func press(_ characters: String, code: UInt16, in target: NSWindow? = nil) async {
            guard let window = target ?? window() else { return }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: code > 100 ? [.numericPad, .function] : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
                if type == .keyDown, code == 36, window.performKeyEquivalent(with: event) { break }
                window.sendEvent(event)
            }
            try? await Task.sleep(for: .milliseconds(180))
        }
        func pressReturn() async { await press("\r", code: 36) }
        func pressArrow(_ key: Int, _ code: UInt16) async { await press(String(UnicodeScalar(key)!), code: code) }

        func part(_ name: String, _ size: CGSize, dark: Bool = false, _ view: some View) async {
            let bitmap = await Self.capture(view, size: size, model: model, dark: dark)
            try? bitmap?.representation(using: .png, properties: [:])?.write(to: output.appending(path: "\(name).png"))
        }
        /// Prüft unsichere Bilder per Tastatur, bis der Vorschlag erscheint, nimmt ihn an und stellt danach die Grenzen ein.
        func checkLearning(_ job: Job, _ store: Store) async {
            func save(_ name: String, _ window: NSWindow) {
                try? image(of: window)?.representation(using: .png, properties: [:])?.write(to: output.appending(path: "\(name).png"))
            }
            let person = ProcessInfo.processInfo.environment["PERSON"] ?? ""
            let size = CGSize(width: 1000, height: 700)
            let review = host(ReviewView(job: job, mode: .uncertain), size: size, model: model)
            try? await Task.sleep(for: .milliseconds(1500))
            save("40-pruefen", review)
            let queue = (try? await store.items(job.id, filter: .outcome(.uncertain), sort: .similarity, limit: 5000, offset: 0)) ?? []
            var judged = 0
            for item in queue {
                if await model.proposal(for: job, minimum: RematchService.minimumConfirmations) != nil { break }
                // Auf Gruppenbildern steht nicht im Dateinamen, wer eingekreist ist.
                if item.relativePath.contains("groups_") { await press(String(UnicodeScalar(NSDownArrowFunctionKey)!), code: 125, in: review); continue }
                let isPerson = item.relativePath.contains(person)
                await press(String(UnicodeScalar(isPerson ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey)!), code: isPerson ? 124 : 123, in: review)
                judged += 1
            }
            try? await Task.sleep(for: .milliseconds(1200))
            save("41-vorschlag", review)
            review.appearance = NSAppearance(named: .darkAqua)
            try? await Task.sleep(for: .milliseconds(500))
            save("42-vorschlag-dunkel", review)
            review.appearance = NSAppearance(named: .aqua)
            let before = try? await store.counts(job.id)
            await press("r", code: 15, in: review)
            for _ in 0..<200 where await model.proposal(for: job, minimum: 1) != nil || model.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(1200))
            save("43-erneut-geprueft", review)
            log("Dazugelernt nach \(judged) Urteilen: \(before.map { "\($0)" } ?? "-") → \((try? await store.counts(job.id)).map { "\($0)" } ?? "-"), gelernte Referenzen \(model.references.count { $0.isLearned })")
            review.close()

            guard let current = try? await store.job(job.id) else { return }
            let limits = host(LimitsView(job: current), size: CGSize(width: 720, height: 800), model: model)
            try? await Task.sleep(for: .milliseconds(1800))
            save("44-grenzen", limits)
            limits.appearance = NSAppearance(named: .darkAqua)
            try? await Task.sleep(for: .milliseconds(500))
            save("45-grenzen-dunkel", limits)
            limits.close()
            // Mit einigen Ablehnungen zeigt das Fenster auch, wie viele Bilder dadurch wegfallen.
            for item in ((try? await store.items(job.id, filter: .outcome(.uncertain), sort: .similarity, limit: 20, offset: 0)) ?? [])
                .filter({ !$0.relativePath.contains(person) && !$0.relativePath.contains("groups_") }).prefix(3) {
                _ = await model.decide(.rejected, on: item, folders: nil)
            }
            var wider = current
            wider.configuration.thresholds = Thresholds(match: 0.35, uncertain: 0.25)
            await part("46-grenzen-weiter", CGSize(width: 720, height: 800), LimitsView(job: wider))
            let expected = (try? await model.services?.rematch.scores(job.id))?.counts(Thresholds(match: 0.40, uncertain: 0.25))
            let applied = await model.apply(Thresholds(match: 0.40, uncertain: 0.25), .custom, to: current)
            log("Grenzen 0,40/0,25: erwartet \(expected?.match ?? -1)/\(expected?.uncertain ?? -1), jetzt \(applied.summary?.after.match ?? -1)/\(applied.summary?.after.uncertain ?? -1), kopiert \((try? await store.counts(job.id))?.copied ?? -1), Problem \(applied.problem?.detail ?? "-")")
            let files = FileManager.default.enumerator(at: destination, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { !$0.hasDirectoryPath } ?? []
            log("Dateien im Ziel: \(files.count)")
        }

        let isQuick = ProcessInfo.processInfo.environment["REUSE"] != nil && model.jobs.contains { $0.configuration.kind == .analysis }
        if !isQuick {
        await capture("01-willkommen")
        model.settings.setupStep = .models
        await capture("02-modelle-fehlen")
        await model.installModels()
        log("Modelle: \(model.modelStatuses.map { "\($0.descriptor.name) \($0.installation.isUsable)" })")
        await capture("03-modelle-bereit")
        model.settings.setupStep = .references
        await capture("04-referenzen-leer")
        let references = (try? FileManager.default.contentsOfDirectory(at: root.appending(path: "Referenzen"), includingPropertiesForKeys: nil)) ?? []
        await model.importReferences(references.sorted { $0.path < $1.path })
        log("Referenzen: \(model.references.count), verwendbar \(model.usableReferenceCount), Meldung \(model.message?.detail ?? "-")")
        model.message = nil
        for (reference, year) in zip(model.references, [2009, 2010, 2010, 2014]) { await model.setYear(year, for: reference) }
        model.settings.birthYear = 2000
        await capture("05-referenzen")
        model.assign(root.appending(path: "Quelle", directoryHint: .isDirectory), purpose: .source, to: \.source)
        model.settings.setupStep = .source
        await capture("06-quelle")
        model.assign(root.appending(path: "Quelle", directoryHint: .isDirectory), purpose: .destination, to: \.destination)
        log("Ziel = Quelle abgelehnt: \(model.settings.destination == nil), \(model.message?.detail ?? "-")")
        model.message = nil
        model.assign(destination, purpose: .destination, to: \.destination)
        model.settings.setupStep = .trial
        await capture("07-testlauf")
        model.settings.setupStep = .start
        await capture("08-start")
        model.settings.setupCompleted = true
        model.section = .references
        await capture("09-referenzen-haupt")

        model.section = .overview
        await model.start(.analysis)
        try? await Task.sleep(for: .seconds(4))
        await capture("10-laeuft")
        model.pause()
        try? await Task.sleep(for: .seconds(2))
        log("Pausiert: \(model.snapshot?.state.rawValue ?? "-") bei \(model.snapshot?.counts.processed ?? -1)")
        await capture("11-pausiert")
        model.continueRun()
        try? await Task.sleep(for: .seconds(1))
        model.stop()
        await model.waitForRun()
        log("Gestoppt: \(model.snapshot?.state.rawValue ?? "-") bei \(model.snapshot?.counts.processed ?? -1)")
        await capture("12-gestoppt")
        if let job = model.jobs.first { await model.resume(job) }
        await model.waitForRun()
        if let snapshot = model.snapshot { log("Fertig: \(snapshot.state.rawValue) \(snapshot.counts) in \(snapshot.activeSeconds) s") }
        }
        model.settings.setupCompleted = true
        model.section = .overview
        await capture("13-fertig")
        await capture("14-fertig-dunkel", dark: true)
        model.section = .results
        await capture("15-ergebnisse", after: 2000)
        await capture("16-ergebnisse-dunkel", dark: true)
        let loader = ResultsLoader()
        await loader.load(.init(jobID: model.selectedJobID, filter: .outcome(.match), sort: .similarity, search: "", revision: 0), store: model.services?.store)
        await part("30-details", CGSize(width: 300, height: 860), ItemInspector(item: loader.items.first { $0.relativePath.contains("STS") }, loader: loader) { _, _, _ in })
        await part("31-details-dunkel", CGSize(width: 300, height: 860), dark: true, ItemInspector(item: loader.items.last, loader: loader) { _, _, _ in })
        await part("32-seitenleiste", CGSize(width: 215, height: 400), Sidebar())
        await part("33-liste", CGSize(width: 900, height: 420), ItemTable(loader: loader, selection: .constant(loader.items.first?.id)))
        if let group = model.references.first(where: { $0.status == .needsSelection && ($0.faces?.count ?? 0) > 2 }) {
            await part("34-gesicht-waehlen", CGSize(width: 820, height: 660), FaceSelectionView(referenceID: group.id))
        }
        if let main = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
            let frame = main.frame
            main.setFrame(CGRect(x: frame.minX, y: frame.minY, width: 860, height: 610), display: true)
            await capture("35-klein-ergebnisse")
            model.section = .overview
            await capture("36-klein-uebersicht")
            main.setFrame(frame, display: true)
        }
        model.section = .references
        await capture("17-referenzen-dunkel", dark: true)
        model.section = .models
        await capture("18-modelle")
        model.section = .settings
        await capture("19-einstellungen")

        if let id = model.selectedJobID, let job = model.jobs.first(where: { $0.id == id }), let store = model.services?.store {
            await checkLearning(job, store)
        }

        // Testlauf nur mit der Tastatur: starten, jedes Bild beurteilen, Auswertung öffnen, Vorschlag übernehmen.
        let source = model.settings.source
        model.assign(root.appending(path: "Testlauf", directoryHint: .isDirectory), purpose: .source, to: \.source)
        model.section = .overview
        model.isCalibrating = true
        await capture("22-testlauf")
        await pressReturn()
        try? await Task.sleep(for: .milliseconds(500))
        await model.waitForRun()
        await capture("23-testlauf-pruefen", after: 1800)
        if let store = model.services?.store, let job = model.jobs.first(where: { $0.configuration.kind == .calibration }) {
            let all = (try? await store.items(job.id, filter: .all, sort: .similarity, limit: 5000, offset: 0)) ?? []
            let judged = all.filter { $0.outcome != .failed && $0.outcome != .skipped }
            let person = ProcessInfo.processInfo.environment["PERSON"] ?? ""
            for item in judged {
                if item.relativePath.contains(person) { await pressArrow(NSRightArrowFunctionKey, 124) } else { await pressArrow(NSLeftArrowFunctionKey, 123) }
            }
            let decided = (try? await store.items(job.id, filter: .all, sort: .similarity, limit: 5000, offset: 0))?.filter { $0.review != .none }
            log("Testlauf: \(judged.count) Bilder, beurteilt \(decided?.count ?? -1), bestätigt \(decided?.count { $0.review == .confirmed } ?? -1)")
        }
        await capture("24-testlauf-fertig")
        await pressReturn()
        await capture("25-testlauf-auswertung")
        await pressReturn()
        try? await Task.sleep(for: .milliseconds(600))
        log("Schwellen: \(model.settings.sensitivity.rawValue) \(model.settings.thresholds)")
        model.isCalibrating = false
        model.settings.source = source
        model.section = .history
        await capture("21-verlauf")
        try? await Task.sleep(for: .milliseconds(300))
        if ProcessInfo.processInfo.environment["ERASE"] != nil, let services = model.services, let id = model.selectedJobID,
           let job = try? await services.store.job(id), let folders = JobFolders(job.configuration),
           let item = (try? await services.store.items(id, filter: .outcome(.uncertain), sort: .path, limit: 1, offset: 0))?.first {
            let confirmed = await model.decide(.confirmed, on: item, folders: folders)
            let copy = destination.appending(path: confirmed.item?.copyPath ?? "fehlt")
            log("Bestätigt: \(confirmed.item?.copyState.rawValue ?? "-"), Datei vorhanden \(FileManager.default.fileExists(atPath: copy.path)), Problem \(confirmed.problem?.detail ?? "-")")
            if let current = confirmed.item {
                let rejected = await model.decide(.rejected, on: current, folders: folders, withdrawCopy: true)
                log("Zurückgezogen: \(rejected.item?.copyState.rawValue ?? "-"), Datei vorhanden \(FileManager.default.fileExists(atPath: copy.path)), Problem \(rejected.problem?.detail ?? "-")")
            }
            await model.erase(Set(Store.Erasable.allCases))
            let rest = try? FileManager.default.contentsOfDirectory(atPath: services.directory.appending(path: "References").path)
            log("Gelöscht: Aufträge \(model.jobs.count), Referenzen \(model.references.count), Referenzdateien \(rest?.count ?? 0), Meldung \(model.message?.detail ?? "-")")
            await capture("40-nach-loeschen")
        }
        log("ENDE")
        NSApp.terminate(nil)
    }

    /// Zeichnet das eigene Fenster. Das klappt auch bei gesperrtem Bildschirm, lässt aber Glasflächen leer.
    private static func image(of window: NSWindow) -> NSBitmapImageRep? {
        guard let root = window.contentView?.superview, let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return nil }
        root.cacheDisplay(in: root.bounds, to: bitmap)
        return bitmap
    }

    /// Seitenleiste und Detailspalte liegen in der App auf Glas. Hier werden sie einzeln in ein schlichtes Fenster gesetzt.
    private static func capture(_ view: some View, size: CGSize, model: AppModel, dark: Bool = false) async -> NSBitmapImageRep? {
        let window = host(view, size: size, model: model, dark: dark)
        try? await Task.sleep(for: .milliseconds(1600))
        defer { window.close() }
        return image(of: window)
    }

    private static func host(_ view: some View, size: CGSize, model: AppModel, dark: Bool = false) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: view.environment(model).tint(Color.accentColor).frame(width: size.width, height: size.height))
        window.makeKeyAndOrderFront(nil)
        return window
    }
}
#endif
