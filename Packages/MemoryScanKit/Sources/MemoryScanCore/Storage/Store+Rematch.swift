import Foundation

/// Neues Ergebnis für ein Bild, das der Mensch noch nicht beurteilt hat.
struct RematchChange: Sendable {
    enum Copy: Sendable, Equatable {
        case keep
        /// Ein noch nicht ausgeführter Kopierauftrag entfällt.
        case cancel
        case queue(CopyTarget)
    }

    let itemID: Int64
    let result: Classification
    let copy: Copy
}

extension Store {
    /// Bilder samt gespeicherten Gesichtern, die sich neu einordnen lassen: nicht beurteilt und noch nicht im Zielordner.
    func openItems(_ job: Job, after id: Int64, limit: Int) throws -> [(item: JobItem, faces: Data?)] {
        try db.rows("""
            SELECT \(Self.itemColumns),
                (SELECT faces FROM analysis WHERE analysis.sha256 = job_item.sha256 AND model_key = ? AND profile = ?)
            FROM job_item
            WHERE job_id = ? AND id > ? AND review = 'none' AND outcome IN ('match', 'uncertain', 'noMatch', 'noFace')
                AND NOT (copy_state IN ('copied', 'alreadyPresent') AND copy_target = 'confirmed')
            ORDER BY id LIMIT ?
            """, [job.modelKey, job.configuration.profile.cacheKey, job.id, id, limit]) { (Self.item($0), $0.optionalData(18)) }
    }

    /// Beurteilte Bilder, bei denen feststeht, um welches Gesicht es ging.
    func judgedItems(_ job: Job, _ decision: ReviewDecision) throws -> [(item: JobItem, faces: Data)] {
        try db.rows("""
            SELECT \(Self.itemColumns),
                (SELECT faces FROM analysis WHERE analysis.sha256 = job_item.sha256 AND model_key = ? AND profile = ?)
            FROM job_item WHERE job_id = ? AND review = ? AND best_face IS NOT NULL ORDER BY id
            """, [job.modelKey, job.configuration.profile.cacheKey, job.id, decision]) { (Self.item($0), $0.optionalData(18)) }
            .compactMap { row in row.1.map { (row.0, $0) } }
    }

    /// Die meisten Bestätigungen, die sich dieselbe vermutete Referenz teilen und noch nicht zum Lernen dienten.
    func confirmationsPerReference(_ jobID: Int64) throws -> Int {
        try db.rows("""
            SELECT COUNT(*) FROM job_item
            WHERE job_id = ? AND review = 'confirmed' AND learned = 0 AND best_reference IS NOT NULL
                AND sha256 NOT IN (SELECT sha256 FROM reference)
            GROUP BY best_reference ORDER BY 1 DESC LIMIT 1
            """, [jobID]) { $0.int(0) }.first ?? 0
    }

    func unlearnedConfirmations(_ jobID: Int64) throws -> Set<Int64> {
        Set(try db.rows("SELECT id FROM job_item WHERE job_id = ? AND review = 'confirmed' AND learned = 0", [jobID]) { $0.int64(0) })
    }

    func referenceHashes() throws -> Set<String> { Set(try db.rows("SELECT sha256 FROM reference") { $0.text(0) }) }

    func markLearned(_ jobID: Int64) throws {
        try db.run("UPDATE job_item SET learned = 1 WHERE job_id = ? AND review = 'confirmed'", [jobID])
    }

    /// Ähnlichkeit und Urteil aller Bilder, für die Verteilung in der Oberfläche.
    func similarities(_ jobID: Int64) throws -> [(similarity: Double, review: ReviewDecision)] {
        try db.rows("SELECT similarity, review FROM job_item WHERE job_id = ? AND similarity IS NOT NULL", [jobID]) {
            ($0.double(0), ReviewDecision(rawValue: $0.text(1)) ?? .none)
        }
    }

    /// Speichert Referenzen, Schwellen und alle geänderten Ergebnisse gemeinsam oder gar nicht.
    func saveRematch(_ job: Job, configuration: JobConfiguration, references: [ReferenceEmbedding], changes: [RematchChange]) throws {
        try db.transaction {
            try db.run("UPDATE job SET configuration = ? WHERE id = ?", [try JSONEncoder().encode(configuration), job.id])
            try db.run("DELETE FROM job_reference WHERE job_id = ?", [job.id])
            try insert(references, for: job.id)
            for change in changes {
                let result = change.result
                try db.run("""
                    UPDATE job_item SET outcome = ?, issue = ?, similarity = ?, best_face = ?, best_reference = ?
                    WHERE id = ? AND review = 'none'
                    """, [result.outcome, result.issue, result.best?.similarity, result.best?.faceIndex, result.best?.referenceID, change.itemID])
                switch change.copy {
                case .keep: break
                case .cancel: try db.run("UPDATE job_item SET copy_state = 'none', copy_target = NULL WHERE id = ?", [change.itemID])
                case .queue(let target):
                    try db.run("UPDATE job_item SET copy_state = 'pending', copy_target = ?, copy_path = NULL WHERE id = ?", [target, change.itemID])
                }
            }
        }
    }
}
