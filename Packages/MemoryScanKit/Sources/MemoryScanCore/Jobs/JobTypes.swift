import Foundation

public enum JobKind: String, Codable, Sendable {
    /// Vollständige Analyse mit Kopieren.
    case analysis
    /// Kleine Stichprobe zum Beurteilen, ohne Kopieren.
    case calibration
    /// Geschwindigkeitsmessung ohne Cache und ohne Kopieren.
    case benchmark
}

public enum JobState: String, Codable, Sendable, CaseIterable {
    case scanning, running, paused, stopped, completed, failed

    /// Ein Auftrag, der beim Programmende noch lief, gilt nach dem Neustart als gestoppt.
    public var isActive: Bool { self == .scanning || self == .running || self == .paused }

    public var isResumable: Bool { self == .stopped || self == .failed }

    public func canTransition(to next: JobState) -> Bool {
        switch (self, next) {
        case (.scanning, .running), (.scanning, .paused), (.scanning, .stopped), (.scanning, .failed), (.scanning, .completed),
             (.running, .paused), (.running, .stopped), (.running, .completed), (.running, .failed),
             (.paused, .running), (.paused, .scanning), (.paused, .stopped), (.paused, .failed), (.paused, .completed),
             (.stopped, .scanning), (.stopped, .running),
             (.failed, .scanning), (.failed, .running),
             // Erneutes Verarbeiten fehlgeschlagener Bilder.
             (.completed, .running): true
        default: false
        }
    }
}

public enum CollisionPolicy: String, Codable, Sendable, CaseIterable {
    /// Zusatz im Namen, zum Beispiel „IMG_1 (2).jpg“.
    case keepBoth
    /// Vorhandene Datei behalten, neue nicht kopieren.
    case skip
}

public struct DateRange: Codable, Sendable, Equatable {
    public var start: Date
    public var end: Date
    /// Bilder ohne Aufnahmedatum mitnehmen, statt sie stillschweigend zu übergehen.
    public var includesUndated: Bool

    public init(start: Date, end: Date, includesUndated: Bool = true) {
        self.start = min(start, end)
        self.end = max(start, end)
        self.includesUndated = includesUndated
    }

    public func contains(_ date: Date?) -> Bool {
        guard let date else { return includesUndated }
        return date >= start && date <= end
    }
}

/// Einstellungen eines Auftrags. Nach dem Start ändern sich nur noch die Schwellen, und nur auf Wunsch des Benutzers.
public struct JobConfiguration: Codable, Sendable, Equatable {
    public var kind: JobKind
    public var sourcePath: String
    public var sourceBookmark: Data?
    public var destinationPath: String?
    public var destinationBookmark: Data?
    public var uncertainPath: String?
    public var uncertainBookmark: Data?
    public var recursive: Bool
    public var dateRange: DateRange?
    public var formats: Set<ImageFormat>
    public var sensitivity: Sensitivity
    public var thresholds: Thresholds
    public var profile: AnalysisProfile
    public var workers: Int
    public var collisionPolicy: CollisionPolicy
    /// Größe der Stichprobe bei Testlauf und Benchmark.
    public var sampleSize: Int?

    public init(kind: JobKind = .analysis, sourcePath: String, sourceBookmark: Data? = nil,
                destinationPath: String? = nil, destinationBookmark: Data? = nil,
                uncertainPath: String? = nil, uncertainBookmark: Data? = nil,
                recursive: Bool = true, dateRange: DateRange? = nil, formats: Set<ImageFormat> = Set(ImageFormat.allCases),
                sensitivity: Sensitivity = .balanced, thresholds: Thresholds = Sensitivity.balanced.preset!,
                profile: AnalysisProfile = .balanced, workers: Int = WorkerLimits.recommended,
                collisionPolicy: CollisionPolicy = .keepBoth, sampleSize: Int? = nil) {
        self.kind = kind
        self.sourcePath = sourcePath
        self.sourceBookmark = sourceBookmark
        self.destinationPath = destinationPath
        self.destinationBookmark = destinationBookmark
        self.uncertainPath = uncertainPath
        self.uncertainBookmark = uncertainBookmark
        self.recursive = recursive
        self.dateRange = dateRange
        self.formats = formats
        self.sensitivity = sensitivity
        self.thresholds = thresholds
        self.profile = profile
        self.workers = workers
        self.collisionPolicy = collisionPolicy
        self.sampleSize = sampleSize
    }
}

public enum WorkerLimits {
    /// Rechnet pro Worker mit rund 700 MB und lässt dem System 3 GB sowie einen Kern.
    public static func recommended(cores: Int, memory: UInt64) -> Int {
        let byMemory = Int(max(0, Double(memory) - 3_000_000_000) / 700_000_000)
        return max(1, min(cores - 1, byMemory, maximum(cores: cores)))
    }

    public static func maximum(cores: Int) -> Int { max(1, min(cores, 16)) }

    public static var recommended: Int {
        recommended(cores: ProcessInfo.processInfo.activeProcessorCount, memory: ProcessInfo.processInfo.physicalMemory)
    }

    public static var maximum: Int { maximum(cores: ProcessInfo.processInfo.activeProcessorCount) }
}

/// Warum ein Bild übersprungen wurde oder fehlschlug. Die App übersetzt das in Text.
public enum ItemIssue: String, Codable, Sendable, CaseIterable {
    case outsideDateRange
    case empty, notAnImage, truncated, tooLarge, decodingFailed
    case permissionDenied, fileMissing, unreadable, changedDuringRead
    case inferenceFailed
    /// Das Gesicht gehört zu einer Person, die der Mensch auf einem anderen Bild abgelehnt hat.
    case knownOther
}

public enum CopyState: String, Codable, Sendable, CaseIterable {
    case none, pending, copied, alreadyPresent, skippedCollision, failed
    /// Vom Menschen abgelehnt, die Kopie liegt im Papierkorb.
    case withdrawn

    public var isInDestination: Bool { self == .copied || self == .alreadyPresent }
}

public enum CopyTarget: String, Codable, Sendable {
    case confirmed, uncertain

    /// Wohin ein Bild mit diesem Ergebnis gehört, sofern es dafür einen Ordner gibt.
    init?(_ outcome: Outcome) {
        switch outcome {
        case .match: self = .confirmed
        case .uncertain: self = .uncertain
        default: return nil
        }
    }
}

extension CopyState: SQLConvertible {}
extension CopyTarget: SQLConvertible {}
extension JobState: SQLConvertible {}
extension JobKind: SQLConvertible {}
extension ItemIssue: SQLConvertible {}
extension AnalysisProfile: SQLConvertible {}

public enum PauseReason: String, Codable, Sendable {
    case user, diskFull, sourceUnavailable, destinationUnavailable
}

public enum JobFailure: String, Codable, Sendable {
    case modelsUnavailable, modelChanged, noReferences, referencesDeleted
    case sourceUnavailable, destinationUnavailable, folderConflict, database, noImages
}

public struct RateSample: Codable, Sendable, Equatable {
    /// Aktive Zeit seit Auftragsbeginn, ohne Pausen.
    public var activeSeconds: Double
    public var imagesPerSecond: Double

    public init(activeSeconds: Double, imagesPerSecond: Double) {
        self.activeSeconds = activeSeconds
        self.imagesPerSecond = imagesPerSecond
    }
}

public struct Job: Sendable, Equatable, Identifiable {
    public let id: Int64
    public var configuration: JobConfiguration
    public var state: JobState
    public var failure: JobFailure?
    public var modelKey: String
    public var createdAt: Date
    public var startedAt: Date?
    public var finishedAt: Date?
    public var activeSeconds: Double
    public var scanCompleted: Bool
    /// Ordner, die nicht gelesen werden konnten.
    public var unreadableFolders: [String]
    /// Dateien mit anderer Endung, die nicht untersucht wurden.
    public var ignoredFiles: Int
    /// Anzahl aller passenden Bilder der Quelle. Bei Stichproben größer als die Zahl der Bilder im Auftrag.
    public var sourceImageCount: Int
    public var samples: [RateSample]
    public var stageSeconds: StageSeconds?
}

/// Summierte Rechenzeit je Verarbeitungsschritt über alle Worker.
public struct StageSeconds: Codable, Sendable, Equatable {
    public var read = 0.0, decode = 0.0, detection = 0.0, embedding = 0.0

    public init(read: Double = 0, decode: Double = 0, detection: Double = 0, embedding: Double = 0) {
        self.read = read
        self.decode = decode
        self.detection = detection
        self.embedding = embedding
    }

    static func += (left: inout StageSeconds, right: StageSeconds) {
        left.read += right.read
        left.decode += right.decode
        left.detection += right.detection
        left.embedding += right.embedding
    }
}

public struct JobItem: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let jobID: Int64
    public var relativePath: String
    public var byteCount: Int64
    /// `nil`, solange das Bild noch nicht verarbeitet wurde.
    public var outcome: Outcome?
    public var issue: ItemIssue?
    public var review: ReviewDecision
    public var similarity: Double?
    public var bestFaceIndex: Int?
    public var bestReferenceID: Int64?
    public var faceCount: Int
    public var hasUnassessableFaces: Bool
    public var capturedAt: Date?
    public var processingSeconds: Double?
    public var sha256: String?
    public var copyState: CopyState
    public var copyTarget: CopyTarget?
    public var copyPath: String?

    /// Ergebnis unter Berücksichtigung der manuellen Entscheidung.
    public var effectiveOutcome: Outcome? {
        switch review {
        case .none: outcome
        case .confirmed: .match
        case .rejected: .noMatch
        }
    }
}

public struct JobCounts: Sendable, Equatable {
    public var total = 0
    public var match = 0, uncertain = 0, noMatch = 0, noFace = 0, skipped = 0, failed = 0
    public var copied = 0, copyPending = 0, copyFailed = 0

    public init() {}

    public var processed: Int { match + uncertain + noMatch + noFace + skipped + failed }
    public var pending: Int { max(0, total - processed) }

    public subscript(outcome: Outcome) -> Int {
        get {
            switch outcome {
            case .match: match
            case .uncertain: uncertain
            case .noMatch: noMatch
            case .noFace: noFace
            case .skipped: skipped
            case .failed: failed
            }
        }
        set {
            switch outcome {
            case .match: match = newValue
            case .uncertain: uncertain = newValue
            case .noMatch: noMatch = newValue
            case .noFace: noFace = newValue
            case .skipped: skipped = newValue
            case .failed: failed = newValue
            }
        }
    }
}
