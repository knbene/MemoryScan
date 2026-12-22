import MemoryScanCore
import SwiftUI

/// Farben und Abstände der App. Die Markenfarbe steht überall für „du bist es“.
nonisolated enum Theme {
    static let brand = Color("Brand")
    static let uncertain = Color("Uncertain")
    static let negative = Color("Negative")
    static let quiet = Color("Quiet")
    static let failure = Color("Failure")

    enum Space {
        static let small = 6.0, medium = 12.0, large = 20.0, page = 28.0
    }

    static let cornerRadius = 12.0
    static let contentWidth = 980.0
}

nonisolated extension Outcome {
    var title: LocalizedStringResource {
        switch self {
        case .match: "Treffer"
        case .uncertain: "Unsicher"
        case .noMatch: "Kein Treffer"
        case .noFace: "Kein Gesicht"
        case .skipped: "Übersprungen"
        case .failed: "Fehler"
        }
    }

    var symbol: String {
        switch self {
        case .match: "checkmark.circle.fill"
        case .uncertain: "questionmark.circle.fill"
        case .noMatch: "minus.circle.fill"
        case .noFace: "person.crop.circle.badge.questionmark"
        case .skipped: "forward.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    var color: Color {
        switch self {
        case .match: Theme.brand
        case .uncertain: Theme.uncertain
        case .noMatch: Theme.negative
        case .noFace, .skipped: Theme.quiet
        case .failed: Theme.failure
        }
    }
}

nonisolated extension JobState {
    var title: LocalizedStringResource {
        switch self {
        case .scanning: "Ordner wird erfasst"
        case .running: "Läuft"
        case .paused: "Pausiert"
        case .stopped: "Gestoppt"
        case .completed: "Abgeschlossen"
        case .failed: "Abgebrochen"
        }
    }

    var symbol: String {
        switch self {
        case .scanning: "folder.badge.gearshape"
        case .running: "play.circle.fill"
        case .paused: "pause.circle.fill"
        case .stopped: "stop.circle.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }
}

nonisolated extension JobKind {
    var title: LocalizedStringResource {
        switch self {
        case .analysis: "Analyse"
        case .calibration: "Testlauf"
        case .benchmark: "Benchmark"
        }
    }
}

nonisolated extension CopyState {
    var title: LocalizedStringResource {
        switch self {
        case .none: "Nicht kopiert"
        case .pending: "Kopie steht aus"
        case .copied: "Kopiert"
        case .alreadyPresent: "Bereits vorhanden"
        case .skippedCollision: "Name schon vergeben"
        case .failed: "Kopieren fehlgeschlagen"
        case .withdrawn: "Kopie im Papierkorb"
        }
    }
}

nonisolated extension ReviewDecision {
    var title: LocalizedStringResource {
        switch self {
        case .none: "Nicht geprüft"
        case .confirmed: "Bestätigt"
        case .rejected: "Abgelehnt"
        }
    }
}

nonisolated extension AnalysisProfile {
    var title: LocalizedStringResource {
        switch self {
        case .fast: "Schnell"
        case .balanced: "Ausgewogen"
        case .thorough: "Gründlich"
        }
    }

    var explanation: LocalizedStringResource {
        switch self {
        case .fast: "Für Porträts und kleine Gruppen. Sehr kleine Gesichter können fehlen."
        case .balanced: "Findet große und kleine Gesichter, auch in seitlich liegenden Scans."
        case .thorough: "Für große Gruppenbilder mit kleinen Gesichtern. Dauert etwa doppelt so lange."
        }
    }
}

nonisolated extension Sensitivity {
    var title: LocalizedStringResource {
        switch self {
        case .strict: "Streng"
        case .balanced: "Ausgewogen"
        case .generous: "Großzügig"
        case .custom: "Eigene Werte"
        }
    }

    var explanation: LocalizedStringResource {
        switch self {
        case .strict: "Kaum falsche Treffer, dafür mehr Bilder zum Prüfen oder übersehene."
        case .balanced: "Guter Startwert, solange du noch keinen Testlauf gemacht hast."
        case .generous: "Übersieht wenig, legt dir aber mehr fremde Gesichter vor."
        case .custom: "Von dir oder durch einen Testlauf festgelegt."
        }
    }
}

nonisolated extension CollisionPolicy {
    var title: LocalizedStringResource {
        switch self {
        case .keepBoth: "Beide behalten"
        case .skip: "Nicht kopieren"
        }
    }
}

nonisolated extension ImageFormat {
    var title: String {
        switch self {
        case .jpeg: "JPEG"
        case .png: "PNG"
        case .heic: "HEIC / HEIF"
        case .tiff: "TIFF"
        case .bmp: "BMP"
        case .webp: "WebP"
        }
    }
}

nonisolated extension ItemSort {
    var title: LocalizedStringResource {
        switch self {
        case .similarity: "Ähnlichkeit"
        case .captureDate: "Aufnahmedatum"
        case .path: "Dateipfad"
        }
    }
}
