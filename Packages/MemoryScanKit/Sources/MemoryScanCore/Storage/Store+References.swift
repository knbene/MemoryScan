import CoreGraphics
import Foundation

extension Store {
    private static let columns = "id, file_name, original_name, captured_at, year, faces, selected_face, model_key, learned"

    private static func reference(_ row: SQLiteConnection.Row, modelKey: String) -> ReferenceImage {
        let isCurrent = row.optionalText(7) == modelKey
        return ReferenceImage(
            id: row.int64(0), fileName: row.text(1), originalName: row.text(2), capturedAt: row.optionalDate(3),
            year: row.optionalInt(4),
            faces: isCurrent ? row.optionalData(5).flatMap { try? PropertyListDecoder().decode([AnalyzedFace].self, from: $0) } : nil,
            selectedFace: row.optionalInt(6), isLearned: row.bool(8))
    }

    func references(modelKey: String) throws -> [ReferenceImage] {
        try db.rows("SELECT \(Self.columns) FROM reference ORDER BY year IS NULL, year, captured_at, id") {
            Self.reference($0, modelKey: modelKey)
        }
    }

    func hasReference(sha256: String) throws -> Bool {
        try !db.rows("SELECT 1 FROM reference WHERE sha256 = ?", [sha256]) { _ in true }.isEmpty
    }

    func insertReference(fileName: String, originalName: String, sha256: String, capturedAt: Date?, year: Int?,
                         modelKey: String, faces: [AnalyzedFace], selectedFace: Int?, isLearned: Bool) throws -> ReferenceImage {
        try db.run("""
            INSERT INTO reference (file_name, original_name, sha256, captured_at, year, created_at, model_key, faces, selected_face, learned)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [fileName, originalName, sha256, capturedAt, year, Date.now, modelKey, try Self.encode(faces), selectedFace, isLearned])
        return ReferenceImage(id: db.lastInsertedID, fileName: fileName, originalName: originalName, capturedAt: capturedAt,
                              year: year, faces: faces, selectedFace: selectedFace, isLearned: isLearned)
    }

    func updateReference(_ id: Int64, selectedFace: Int) throws {
        try db.run("UPDATE reference SET selected_face = ? WHERE id = ?", [selectedFace, id])
    }

    func updateReference(_ id: Int64, year: Int?) throws {
        try db.run("UPDATE reference SET year = ? WHERE id = ?", [year, id])
    }

    func deleteReference(_ id: Int64) throws -> String? {
        try db.transaction {
            let name = try db.rows("SELECT file_name FROM reference WHERE id = ?", [id]) { $0.text(0) }.first
            try db.run("DELETE FROM reference WHERE id = ?", [id])
            return name
        }
    }

    /// Lage des zuletzt gewählten Gesichts, auch aus einer älteren Modellversion.
    func previousSelection(_ id: Int64) throws -> CGRect? {
        let row = try db.rows("SELECT faces, selected_face FROM reference WHERE id = ?", [id]) { ($0.optionalData(0), $0.optionalInt(1)) }.first
        guard let data = row?.0, let index = row?.1,
              let faces = try? PropertyListDecoder().decode([AnalyzedFace].self, from: data), faces.indices.contains(index) else { return nil }
        return faces[index].box
    }

    func saveReferenceFaces(_ id: Int64, faces: [AnalyzedFace], selectedFace: Int?, modelKey: String) throws {
        try db.run("UPDATE reference SET faces = ?, selected_face = ?, model_key = ? WHERE id = ?",
                   [try Self.encode(faces), selectedFace, modelKey, id])
    }
}
