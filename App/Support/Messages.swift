import Foundation
import MemoryScanCore

/// Eine Meldung mit dem, was passiert ist, und dem, was man tun kann.
nonisolated struct UserMessage: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var detail: String
}

nonisolated extension ItemIssue {
    var text: String {
        switch self {
        case .outsideDateRange: String(localized: "Außerhalb des gewählten Zeitraums")
        case .empty: String(localized: "Die Datei ist leer")
        case .notAnImage: String(localized: "Die Datei ist kein lesbares Bild")
        case .truncated: String(localized: "Die Datei ist unvollständig")
        case .tooLarge: String(localized: "Das Bild ist zu groß")
        case .decodingFailed: String(localized: "Das Bild lässt sich nicht dekodieren")
        case .permissionDenied: String(localized: "Keine Leseberechtigung")
        case .fileMissing: String(localized: "Die Datei wurde verschoben oder gelöscht")
        case .unreadable: String(localized: "Die Datei lässt sich nicht lesen")
        case .changedDuringRead: String(localized: "Die Datei wurde während des Lesens geändert")
        case .inferenceFailed: String(localized: "Die Gesichtserkennung ist bei diesem Bild gescheitert")
        case .knownOther: String(localized: "Zeigt eine Person, die du auf einem anderen Bild abgelehnt hast")
        }
    }
}

nonisolated extension ReferenceIssue {
    var text: String {
        switch self {
        case .faceTooSmall: String(localized: "Gesicht zu klein für einen Vergleich")
        case .lowConfidence: String(localized: "Gesicht nicht sicher erkannt")
        case .faceSmall: String(localized: "Gesicht ist klein")
        case .blurry: String(localized: "Unscharf")
        case .tooDark: String(localized: "Sehr dunkel")
        case .tooBright: String(localized: "Überbelichtet")
        case .turnedAway: String(localized: "Kopf stark zur Seite gedreht")
        case .outlier: String(localized: "Passt kaum zu deinen anderen Referenzen. Ist das richtige Gesicht ausgewählt?")
        }
    }
}

nonisolated extension ReferenceImportFailure {
    var text: String {
        switch self {
        case .image(.truncated): String(localized: "Die Datei ist unvollständig.")
        case .image: String(localized: "Das ist kein lesbares Bild.")
        case .noFace: String(localized: "Darauf ist kein Gesicht zu erkennen.")
        case .duplicate: String(localized: "Dieses Bild ist schon eine Referenz.")
        case .unreadable: String(localized: "Die Datei lässt sich nicht lesen.")
        case .analysis: String(localized: "Die Gesichtserkennung ist gescheitert.")
        case .storage: String(localized: "Das Bild konnte nicht gespeichert werden. Ist genug Speicherplatz frei?")
        }
    }
}

nonisolated extension ModelError {
    var text: String {
        switch self {
        case .offline: String(localized: "Keine Verbindung zu GitHub. Prüfe dein Netzwerk und versuche es erneut.")
        case .http(let code): String(localized: "GitHub hat den Download abgelehnt (Code \(code)). Versuche es später erneut.")
        case .untrustedHost(let host): String(localized: "Der Download wurde gestoppt, weil er zu einer unbekannten Adresse führte (\(host)).")
        case .sizeMismatch: String(localized: "Die geladene Datei hat die falsche Größe und wurde verworfen.")
        case .checksumMismatch: String(localized: "Die Prüfsumme stimmt nicht. Die Datei wurde verworfen.")
        case .notInstalled: String(localized: "Das Modell ist nicht installiert.")
        case .corrupt: String(localized: "Das Modell ist beschädigt. Mit „Reparieren“ wird es neu geladen.")
        case .cancelled: String(localized: "Der Download wurde abgebrochen.")
        case .insufficientSpace: String(localized: "Für das Modell ist nicht genug Speicherplatz frei.")
        case .io(let detail): String(localized: "Das Modell konnte nicht gespeichert werden: \(detail)")
        }
    }
}

nonisolated extension JobFailure {
    var text: String {
        switch self {
        case .modelsUnavailable: String(localized: "Die KI-Modelle fehlen oder sind beschädigt. Öffne „KI-Modelle“ und repariere sie.")
        case .modelChanged: String(localized: "Seit dem Start wurde ein Modell gewechselt. Die Ergebnisse wären nicht vergleichbar, starte deshalb eine neue Analyse.")
        case .noReferences: String(localized: "Es gibt keine verwendbaren Referenzbilder.")
        case .referencesDeleted: String(localized: "Die Referenzdaten dieses Auftrags wurden gelöscht. Starte eine neue Analyse.")
        case .sourceUnavailable: String(localized: "Der Quellordner ist nicht erreichbar. Ist das Laufwerk angeschlossen?")
        case .destinationUnavailable: String(localized: "Der Zielordner ist nicht erreichbar. Ist das Laufwerk angeschlossen?")
        case .folderConflict: String(localized: "Quell- und Zielordner liegen ineinander. Wähle einen Zielordner außerhalb der Quelle.")
        case .database: String(localized: "Die Ergebnisse konnten nicht gespeichert werden. Prüfe den freien Speicherplatz.")
        case .noImages: String(localized: "Im Quellordner liegen keine Bilder in den gewählten Formaten.")
        }
    }
}

nonisolated extension RematchError {
    var text: String {
        switch self {
        case .modelChanged: JobFailure.modelChanged.text
        case .noReferences: JobFailure.noReferences.text
        case .noFaceData: String(localized: "Die Gesichtsdaten dieser Analyse wurden gelöscht. Starte eine neue Analyse.")
        }
    }
}

nonisolated extension PauseReason {
    var text: String {
        switch self {
        case .user: String(localized: "Von dir pausiert.")
        case .diskFull: String(localized: "Auf dem Zieldatenträger ist zu wenig Platz. Schaffe Platz und setze dann fort.")
        case .sourceUnavailable: String(localized: "Der Quellordner ist nicht mehr erreichbar. Schließe das Laufwerk wieder an und setze dann fort.")
        case .destinationUnavailable: String(localized: "Der Zielordner ist nicht mehr erreichbar. Schließe das Laufwerk wieder an und setze dann fort.")
        }
    }
}

nonisolated extension FolderConflict {
    var text: String {
        switch self {
        case .same: String(localized: "Quelle und Ziel sind derselbe Ordner. Wähle einen anderen Zielordner.")
        case .destinationInsideSource: String(localized: "Der Zielordner liegt im Quellordner. Seine Bilder würden sonst erneut untersucht. Wähle einen Ordner außerhalb der Quelle.")
        case .sourceInsideDestination: String(localized: "Der Quellordner liegt im Zielordner. Wähle einen Zielordner, der die Quelle nicht enthält.")
        case .missing(let name): String(localized: "Der Ordner „\(name)“ ist nicht erreichbar.")
        }
    }
}

nonisolated extension CopyError {
    var text: String {
        switch self {
        case .insufficientSpace: String(localized: "Auf dem Zieldatenträger ist zu wenig Platz.")
        case .destinationUnavailable: String(localized: "Der Zielordner ist nicht erreichbar.")
        case .sourceUnavailable: String(localized: "Das Original ist nicht erreichbar.")
        case .contentChanged: String(localized: "Das Original wurde seit der Analyse verändert.")
        case .unsafePath: String(localized: "Der Zielpfad führt aus dem Zielordner hinaus.")
        case .permissionDenied: String(localized: "Im Zielordner fehlt die Schreibberechtigung.")
        case .io(let code): String(localized: "Das Kopieren ist gescheitert (Fehler \(code)).")
        }
    }
}

nonisolated enum Format {
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "–" }
        if seconds > 0, seconds < 1 { return String(localized: "unter 1 Sek.") }
        let style: Duration.UnitsFormatStyle = seconds < 60
            ? .units(allowed: [.seconds], width: .abbreviated)
            : .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)
        return Duration.seconds(max(0, seconds.rounded())).formatted(style)
    }

    /// Uhrzeit, bei anderen Tagen mit Datum.
    static func moment(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday().day().month().hour().minute())
    }

    static func rate(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(value < 10 ? 1 : 0)))
    }

    static func similarity(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2))) }

    static func milliseconds(_ seconds: Double) -> String {
        let value = (seconds * 1000).formatted(.number.precision(.fractionLength(0)))
        return String(localized: "\(value) ms")
    }

    /// Pfad mit `~`. In der Sandbox zeigt die übliche Abkürzung auf den App-Container, deshalb der echte Benutzerordner.
    static func path(_ path: String) -> String {
        let path = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { return path }
        let home = String(cString: directory)
        return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// Jahre als Bereiche, zum Beispiel „2008–2010 und 2014“.
    static func years(_ years: [Int]) -> String {
        var ranges: [ClosedRange<Int>] = []
        for year in years.sorted() {
            if let last = ranges.last, year == last.upperBound + 1 { ranges[ranges.count - 1] = last.lowerBound...year } else { ranges.append(year...year) }
        }
        return ranges.map { $0.count == 1 ? String($0.lowerBound) : "\($0.lowerBound)–\($0.upperBound)" }.formatted(.list(type: .and))
    }

    static func bytes(_ count: Int64) -> String { count.formatted(.byteCount(style: .file)) }
}
