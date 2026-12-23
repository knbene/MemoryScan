import Foundation
import SQLite3

public struct ItemResult: Sendable, Equatable {
    public var outcome: Outcome
    public var issue: ItemIssue?
    public var best: FaceMatch?
    public var faceCount = 0
    public var hasUnassessableFaces = false
    public var capturedAt: Date?
    public var sha256: String?
    public var processingSeconds = 0.0
    public var copyTarget: CopyTarget?

    public init(outcome: Outcome, issue: ItemIssue? = nil) {
        self.outcome = outcome
        self.issue = issue
    }
}

public enum ItemSort: String, Sendable, CaseIterable {
    case similarity, captureDate, path

    var sql: String {
        switch self {
        case .similarity: "similarity IS NULL, similarity DESC, id"
        case .captureDate: "captured_at IS NULL, captured_at, id"
        case .path: "relative_path COLLATE NOCASE, id"
        }
    }
}

public enum ItemFilter: Hashable, Sendable {
    case all
    case outcome(Outcome)
    case copyProblem

    var condition: (sql: String, arguments: [any SQLConvertible]) {
        switch self {
        case .all: ("effective_outcome IS NOT NULL", [])
        case .outcome(let outcome): ("effective_outcome = ?", [outcome])
        case .copyProblem: ("copy_state IN ('failed', 'skippedCollision')", [])
        }
    }
}

/// Alle dauerhaften Daten der Anwendung. SQLite-Aufrufe blockieren kurz, deshalb läuft der Actor auf eigener Queue.
public actor Store {
    static let schemaVersion = 2
    private let queue = DispatchSerialQueue(label: "MemoryScan.Store", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    let db: SQLiteConnection
    private var claimCursor: [Int64: Int64] = [:]

    public init(url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // SQLite folgt hier absichtlich keinen Links. Ein verlinkter Benutzerordner ist trotzdem erlaubt, deshalb vorher auflösen.
        guard let folder = FolderRelation.realPath(directory) else { throw DatabaseError(code: SQLITE_CANTOPEN, message: "Ordner fehlt") }
        db = try SQLiteConnection(path: folder + "/" + url.lastPathComponent)
        try db.execute(script: """
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA foreign_keys = ON;
        PRAGMA secure_delete = ON;
        """)
        try Self.migrate(db)
    }

    static func migrate(_ db: SQLiteConnection, to target: Int = schemaVersion) throws {
        let version = try db.rows("PRAGMA user_version") { $0.int(0) }.first ?? 0
        guard version <= schemaVersion else {
            throw DatabaseError(code: -1, message: "Datenbank stammt aus einer neueren Version")
        }
        if version < 1 { try db.transaction { try createTables(db) } }
        if version < 2, target >= 2 {
            try db.transaction {
                try db.execute(script: """
                ALTER TABLE reference ADD COLUMN learned INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE job_reference ADD COLUMN learned INTEGER NOT NULL DEFAULT 0;
                -- 1, sobald ein bestätigtes Bild beim Dazulernen berücksichtigt wurde.
                ALTER TABLE job_item ADD COLUMN learned INTEGER NOT NULL DEFAULT 0;
                PRAGMA user_version = 2;
                """)
            }
        }
    }

    private static func createTables(_ db: SQLiteConnection) throws {
        try db.execute(script: """
        CREATE TABLE setting (key TEXT PRIMARY KEY, value BLOB NOT NULL) WITHOUT ROWID;

        CREATE TABLE reference (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            file_name TEXT NOT NULL UNIQUE,
            original_name TEXT NOT NULL,
            sha256 TEXT NOT NULL UNIQUE,
            captured_at REAL,
            year INTEGER,
            created_at REAL NOT NULL,
            model_key TEXT,
            faces BLOB,
            selected_face INTEGER
        );

        CREATE TABLE analysis (
            sha256 TEXT NOT NULL, model_key TEXT NOT NULL, profile TEXT NOT NULL,
            faces BLOB NOT NULL,
            PRIMARY KEY (sha256, model_key, profile)
        ) WITHOUT ROWID;

        CREATE TABLE job (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            kind TEXT NOT NULL, state TEXT NOT NULL, failure TEXT,
            configuration BLOB NOT NULL, model_key TEXT NOT NULL,
            created_at REAL NOT NULL, started_at REAL, finished_at REAL,
            active_seconds REAL NOT NULL DEFAULT 0,
            scan_completed INTEGER NOT NULL DEFAULT 0,
            unreadable_folders BLOB, ignored_files INTEGER NOT NULL DEFAULT 0,
            source_image_count INTEGER NOT NULL DEFAULT 0,
            samples BLOB, stage_seconds BLOB
        );

        CREATE TABLE job_reference (
            job_id INTEGER NOT NULL REFERENCES job(id) ON DELETE CASCADE,
            reference_id INTEGER NOT NULL, year INTEGER, embedding BLOB NOT NULL,
            PRIMARY KEY (job_id, reference_id)
        ) WITHOUT ROWID;

        CREATE TABLE job_item (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            job_id INTEGER NOT NULL REFERENCES job(id) ON DELETE CASCADE,
            relative_path TEXT NOT NULL, byte_count INTEGER NOT NULL,
            outcome TEXT, issue TEXT,
            review TEXT NOT NULL DEFAULT 'none',
            similarity REAL, best_face INTEGER, best_reference INTEGER,
            face_count INTEGER NOT NULL DEFAULT 0, unassessable INTEGER NOT NULL DEFAULT 0,
            captured_at REAL, processing_seconds REAL, sha256 TEXT,
            copy_state TEXT NOT NULL DEFAULT 'none', copy_target TEXT, copy_path TEXT,
            effective_outcome TEXT GENERATED ALWAYS AS (
                CASE review WHEN 'confirmed' THEN 'match' WHEN 'rejected' THEN 'noMatch' ELSE outcome END) VIRTUAL,
            UNIQUE (job_id, relative_path)
        );
        CREATE INDEX job_item_pending ON job_item (job_id, id) WHERE outcome IS NULL;
        CREATE INDEX job_item_outcome ON job_item (job_id, effective_outcome);
        CREATE INDEX job_item_copy ON job_item (job_id, copy_state) WHERE copy_state != 'none';

        PRAGMA user_version = 1;
        """)
    }

    // MARK: Einstellungen

    public func setting<T: Decodable>(_ key: String, as type: T.Type = T.self) throws -> T? {
        try db.rows("SELECT value FROM setting WHERE key = ?", [key]) { $0.data(0) }.first
            .flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    public func setSetting(_ key: String, to value: (some Encodable & Sendable)?) throws {
        if let value {
            try db.run("INSERT INTO setting (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
                       [key, try JSONEncoder().encode(value)])
        } else {
            try db.run("DELETE FROM setting WHERE key = ?", [key])
        }
    }

    // MARK: Aufträge

    public func createJob(_ configuration: JobConfiguration, modelKey: String, references: [ReferenceEmbedding]) throws -> Job {
        let id = try db.transaction {
            try db.run("INSERT INTO job (kind, state, configuration, model_key, created_at) VALUES (?, ?, ?, ?, ?)",
                       [configuration.kind, JobState.scanning, try JSONEncoder().encode(configuration), modelKey, Date.now])
            let id = db.lastInsertedID
            try insert(references, for: id)
            return id
        }
        guard let job = try job(id) else { throw DatabaseError(code: -1, message: "Auftrag fehlt") }
        return job
    }

    func insert(_ references: [ReferenceEmbedding], for jobID: Int64) throws {
        for reference in references {
            try db.run("INSERT INTO job_reference (job_id, reference_id, year, embedding, learned) VALUES (?, ?, ?, ?, ?)",
                       [jobID, reference.referenceID, reference.year, reference.embedding.data, reference.isLearned])
        }
    }

    private static let jobColumns = """
    id, configuration, state, failure, model_key, created_at, started_at, finished_at, active_seconds,
    scan_completed, unreadable_folders, ignored_files, source_image_count, samples, stage_seconds
    """

    private static func job(_ row: SQLiteConnection.Row) -> Job? {
        let decoder = JSONDecoder()
        guard let configuration = try? decoder.decode(JobConfiguration.self, from: row.data(1)),
              let state = JobState(rawValue: row.text(2)) else { return nil }
        return Job(
            id: row.int64(0), configuration: configuration, state: state,
            failure: row.optionalText(3).flatMap(JobFailure.init(rawValue:)), modelKey: row.text(4),
            createdAt: row.date(5), startedAt: row.optionalDate(6), finishedAt: row.optionalDate(7),
            activeSeconds: row.double(8), scanCompleted: row.bool(9),
            unreadableFolders: row.optionalData(10).flatMap { try? decoder.decode([String].self, from: $0) } ?? [],
            ignoredFiles: row.int(11), sourceImageCount: row.int(12),
            samples: row.optionalData(13).flatMap { try? decoder.decode([RateSample].self, from: $0) } ?? [],
            stageSeconds: row.optionalData(14).flatMap { try? decoder.decode(StageSeconds.self, from: $0) })
    }

    public func job(_ id: Int64) throws -> Job? {
        try db.rows("SELECT \(Self.jobColumns) FROM job WHERE id = ?", [id], Self.job).first ?? nil
    }

    public func jobs() throws -> [Job] {
        try db.rows("SELECT \(Self.jobColumns) FROM job ORDER BY id DESC", [], Self.job).compactMap(\.self)
    }

    /// Wechselt den Zustand, sofern der Übergang erlaubt ist.
    public func transition(_ id: Int64, to state: JobState, failure: JobFailure? = nil) throws {
        guard let current = try job(id) else { throw DatabaseError(code: -1, message: "Auftrag \(id) fehlt") }
        guard current.state != state else { return }
        guard current.state.canTransition(to: state) else {
            throw DatabaseError(code: -1, message: "Übergang \(current.state) → \(state) nicht erlaubt")
        }
        let finished: Date? = state.isActive ? nil : .now
        try db.run("UPDATE job SET state = ?, failure = ?, started_at = COALESCE(started_at, ?), finished_at = ? WHERE id = ?",
                   [state, failure?.rawValue, Date.now, finished, id])
    }

    /// Nach einem Absturz stehen Aufträge noch auf „läuft“. Sie werden fortsetzbar gemacht.
    @discardableResult
    public func recoverInterruptedJobs() throws -> Int {
        try db.run("UPDATE job SET state = 'stopped', finished_at = COALESCE(finished_at, ?) WHERE state IN ('scanning', 'running', 'paused')",
                   [Date.now])
    }

    func saveProgress(_ id: Int64, activeSeconds: Double, samples: [RateSample], stages: StageSeconds) throws {
        try db.run("UPDATE job SET active_seconds = ?, samples = ?, stage_seconds = ? WHERE id = ?",
                   [activeSeconds, try JSONEncoder().encode(samples), try JSONEncoder().encode(stages), id])
    }

    public func deleteJob(_ id: Int64) throws {
        try db.run("DELETE FROM job WHERE id = ?", [id])
    }

    public func jobReferences(_ id: Int64) throws -> [ReferenceEmbedding] {
        try db.rows("SELECT reference_id, year, embedding, learned FROM job_reference WHERE job_id = ? ORDER BY reference_id", [id]) { row in
            Embedding(data: row.data(2)).map {
                ReferenceEmbedding(referenceID: row.int64(0), year: row.optionalInt(1), embedding: $0, isLearned: row.bool(3))
            }
        }.compactMap(\.self)
    }

    // MARK: Bilder eines Auftrags

    /// Speichert das Ergebnis der Ordnererfassung vollständig oder gar nicht.
    func saveScan(_ id: Int64, files: [ScannedFile], sourceImageCount: Int, ignored: Int, unreadable: [String]) throws {
        try db.transaction {
            for file in files {
                try db.run("INSERT OR IGNORE INTO job_item (job_id, relative_path, byte_count) VALUES (?, ?, ?)",
                           [id, file.relativePath, file.byteCount])
            }
            try db.run("UPDATE job SET scan_completed = 1, ignored_files = ?, unreadable_folders = ?, source_image_count = ? WHERE id = ?",
                       [ignored, try JSONEncoder().encode(unreadable), sourceImageCount, id])
        }
    }

    static let itemColumns = """
    id, job_id, relative_path, byte_count, outcome, issue, review, similarity, best_face, best_reference,
    face_count, unassessable, captured_at, processing_seconds, sha256, copy_state, copy_target, copy_path
    """

    static func item(_ row: SQLiteConnection.Row) -> JobItem {
        JobItem(
            id: row.int64(0), jobID: row.int64(1), relativePath: row.text(2), byteCount: row.int64(3),
            outcome: row.optionalText(4).flatMap(Outcome.init(rawValue:)), issue: row.optionalText(5).flatMap(ItemIssue.init(rawValue:)),
            review: ReviewDecision(rawValue: row.text(6)) ?? .none, similarity: row.optionalDouble(7),
            bestFaceIndex: row.optionalInt(8), bestReferenceID: row.optionalInt64(9), faceCount: row.int(10),
            hasUnassessableFaces: row.bool(11), capturedAt: row.optionalDate(12), processingSeconds: row.optionalDouble(13),
            sha256: row.optionalText(14), copyState: CopyState(rawValue: row.text(15)) ?? .none,
            copyTarget: row.optionalText(16).flatMap(CopyTarget.init(rawValue:)), copyPath: row.optionalText(17))
    }

    func resetClaims(_ jobID: Int64) { claimCursor[jobID] = 0 }

    /// Vergibt jedes offene Bild genau einmal pro Lauf. Synchron im Actor, also ohne Wettlauf zwischen Workern.
    func claimNext(_ jobID: Int64) throws -> JobItem? {
        let item = try db.rows("""
            SELECT \(Self.itemColumns) FROM job_item
            WHERE job_id = ? AND outcome IS NULL AND id > ? ORDER BY id LIMIT 1
            """, [jobID, claimCursor[jobID] ?? 0], Self.item).first
        if let item { claimCursor[jobID] = item.id }
        return item
    }

    /// Speichert Ergebnis und Kopierauftrag gemeinsam.
    func complete(_ itemID: Int64, with result: ItemResult) throws {
        try db.run("""
            UPDATE job_item SET outcome = ?, issue = ?, similarity = ?, best_face = ?, best_reference = ?, face_count = ?,
                unassessable = ?, captured_at = ?, processing_seconds = ?, sha256 = ?, copy_state = ?, copy_target = ?
            WHERE id = ? AND outcome IS NULL
            """, [result.outcome, result.issue, result.best?.similarity, result.best?.faceIndex, result.best?.referenceID,
                  result.faceCount, result.hasUnassessableFaces, result.capturedAt, result.processingSeconds, result.sha256,
                  result.copyTarget == nil ? CopyState.none : .pending, result.copyTarget, itemID])
    }

    func setCopy(_ itemID: Int64, state: CopyState, path: String?) throws {
        try db.run("UPDATE job_item SET copy_state = ?, copy_path = ? WHERE id = ?", [state, path, itemID])
    }

    func pendingCopies(_ jobID: Int64) throws -> [JobItem] {
        try db.rows("SELECT \(Self.itemColumns) FROM job_item WHERE job_id = ? AND copy_state = 'pending' ORDER BY id",
                    [jobID], Self.item)
    }

    public func item(_ id: Int64) throws -> JobItem? {
        try db.rows("SELECT \(Self.itemColumns) FROM job_item WHERE id = ?", [id], Self.item).first
    }

    public func items(_ jobID: Int64, filter: ItemFilter, sort: ItemSort, search: String = "", limit: Int, offset: Int) throws -> [JobItem] {
        let condition = filter.condition
        var arguments: [any SQLConvertible] = [jobID] + condition.arguments
        var sql = "SELECT \(Self.itemColumns) FROM job_item WHERE job_id = ? AND \(condition.sql)"
        if !search.isEmpty {
            sql += " AND instr(lower(relative_path), lower(?)) > 0"
            arguments.append(search)
        }
        sql += " ORDER BY \(sort.sql) LIMIT ? OFFSET ?"
        arguments += [limit, offset] as [any SQLConvertible]
        return try db.rows(sql, arguments, Self.item)
    }

    public func latestMatches(_ jobID: Int64, limit: Int) throws -> [JobItem] {
        try db.rows("SELECT \(Self.itemColumns) FROM job_item WHERE job_id = ? AND effective_outcome = 'match' ORDER BY id DESC LIMIT ?",
                    [jobID, limit], Self.item)
    }

    public func counts(_ jobID: Int64) throws -> JobCounts {
        var counts = JobCounts()
        let groups = try db.rows("""
            SELECT effective_outcome, copy_state, COUNT(*) FROM job_item WHERE job_id = ? GROUP BY 1, 2
            """, [jobID]) { (Outcome(rawValue: $0.text(0)), CopyState(rawValue: $0.text(1)) ?? .none, $0.int(2)) }
        for (outcome, copy, count) in groups {
            counts.total += count
            if let outcome { counts[outcome] += count }
            switch copy {
            case .copied, .alreadyPresent: counts.copied += count
            case .pending: counts.copyPending += count
            case .failed, .skippedCollision: counts.copyFailed += count
            case .none, .withdrawn: break
            }
        }
        return counts
    }

    /// Setzt fehlgeschlagene Bilder und Kopien zurück, damit sie erneut verarbeitet werden.
    public func resetFailures(_ jobID: Int64) throws -> Int {
        try db.transaction {
            let items = try db.run("UPDATE job_item SET outcome = NULL, issue = NULL WHERE job_id = ? AND outcome = 'failed' AND review = 'none'", [jobID])
            let copies = try db.run("UPDATE job_item SET copy_state = 'pending' WHERE job_id = ? AND copy_state = 'failed'", [jobID])
            return items + copies
        }
    }

    /// Merkt sich die Entscheidung. Eine Bestätigung stellt zugleich den Kopierauftrag für den Zielordner ein.
    func setReview(_ itemID: Int64, _ decision: ReviewDecision, queueCopy: Bool) throws {
        try db.transaction {
            try db.run("UPDATE job_item SET review = ? WHERE id = ?", [decision, itemID])
            if queueCopy {
                try db.run("UPDATE job_item SET copy_state = 'pending', copy_target = 'confirmed', copy_path = NULL WHERE id = ?", [itemID])
            }
        }
    }

    // MARK: Embedding-Cache

    func cachedFaces(sha256: String, modelKey: String, profile: AnalysisProfile) throws -> [AnalyzedFace]? {
        try db.rows("SELECT faces FROM analysis WHERE sha256 = ? AND model_key = ? AND profile = ?",
                    [sha256, modelKey, profile.cacheKey]) { $0.data(0) }.first
            .flatMap { try? PropertyListDecoder().decode([AnalyzedFace].self, from: $0) }
    }

    func cacheFaces(_ faces: [AnalyzedFace], sha256: String, modelKey: String, profile: AnalysisProfile) throws {
        try db.run("INSERT OR REPLACE INTO analysis (sha256, model_key, profile, faces) VALUES (?, ?, ?, ?)",
                   [sha256, modelKey, profile.cacheKey, try Self.encode(faces)])
    }

    static func encode(_ faces: [AnalyzedFace]) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(faces)
    }

    /// Gesichter eines Bildes für die Anzeige, `nil` wenn sie gelöscht wurden.
    public func faces(of item: JobItem) throws -> [AnalyzedFace]? {
        guard let sha256 = item.sha256, let job = try job(item.jobID) else { return nil }
        return try cachedFaces(sha256: sha256, modelKey: job.modelKey, profile: job.configuration.profile)
    }

    // MARK: Löschen

    public enum Erasable: Sendable, CaseIterable { case references, embeddings, history }

    /// Löscht Daten der Anwendung und gibt den Speicher frei. Bilddateien außerhalb der App bleiben unberührt.
    func erase(_ kinds: Set<Erasable>) throws {
        try db.transaction {
            if kinds.contains(.references) {
                try db.run("DELETE FROM reference")
                try db.run("DELETE FROM job_reference")
            }
            if kinds.contains(.embeddings) {
                try db.run("DELETE FROM analysis")
                try db.run("UPDATE reference SET faces = NULL, model_key = NULL")
                try db.run("DELETE FROM job_reference")
            }
            if kinds.contains(.history) { try db.run("DELETE FROM job") }
        }
        try db.execute(script: "VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")
    }
}
