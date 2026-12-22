import Foundation
import SQLite3

public struct DatabaseError: Error, Sendable, Equatable {
    public let code: Int32
    public let message: String
    /// Kein Platz mehr auf dem Datenträger.
    public var isDiskFull: Bool { code & 0xFF == SQLITE_FULL }
}

enum SQLValue: Sendable, Equatable {
    case null, integer(Int64), real(Double), text(String), blob(Data)
}

protocol SQLConvertible { var sql: SQLValue { get } }
extension Int: SQLConvertible { var sql: SQLValue { .integer(Int64(self)) } }
extension Int64: SQLConvertible { var sql: SQLValue { .integer(self) } }
extension Double: SQLConvertible { var sql: SQLValue { .real(self) } }
extension Bool: SQLConvertible { var sql: SQLValue { .integer(self ? 1 : 0) } }
extension String: SQLConvertible { var sql: SQLValue { .text(self) } }
extension Data: SQLConvertible { var sql: SQLValue { .blob(self) } }
extension Date: SQLConvertible { var sql: SQLValue { .real(timeIntervalSince1970) } }
extension Optional: SQLConvertible where Wrapped: SQLConvertible { var sql: SQLValue { self?.sql ?? .null } }
extension SQLConvertible where Self: RawRepresentable, RawValue == String { var sql: SQLValue { .text(rawValue) } }
extension Outcome: SQLConvertible {}
extension ReviewDecision: SQLConvertible {}

/// Dünne Hülle um das SQLite des Systems. Nicht threadsicher: gehört genau einem Actor.
final class SQLiteConnection {
    private var handle: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String) throws(DatabaseError) {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_NOFOLLOW
        let status = sqlite3_open_v2(path, &handle, flags, nil)
        guard status == SQLITE_OK else {
            let error = DatabaseError(code: status, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open")
            sqlite3_close_v2(handle)
            handle = nil
            throw error
        }
        sqlite3_extended_result_codes(handle, 1)
        sqlite3_busy_timeout(handle, 5000)
    }

    deinit {
        statements.values.forEach { sqlite3_finalize($0) }
        sqlite3_close_v2(handle)
    }

    private func currentError(_ code: Int32) -> DatabaseError {
        DatabaseError(code: code, message: String(cString: sqlite3_errmsg(handle)))
    }

    func execute(script: String) throws(DatabaseError) {
        let status = sqlite3_exec(handle, script, nil, nil, nil)
        guard status == SQLITE_OK else { throw currentError(status) }
    }

    @discardableResult
    func run(_ sql: String, _ arguments: [any SQLConvertible] = []) throws(DatabaseError) -> Int {
        _ = try rows(sql, arguments) { _ in }
        return Int(sqlite3_changes(handle))
    }

    var lastInsertedID: Int64 { sqlite3_last_insert_rowid(handle) }

    func rows<T>(_ sql: String, _ arguments: [any SQLConvertible] = [], _ transform: (Row) -> T) throws(DatabaseError) -> [T] {
        let statement = try prepare(sql)
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (index, argument) in arguments.enumerated() {
            let position = Int32(index + 1)
            let status = switch argument.sql {
            case .null: sqlite3_bind_null(statement, position)
            case .integer(let value): sqlite3_bind_int64(statement, position, value)
            case .real(let value): sqlite3_bind_double(statement, position, value)
            case .text(let value): sqlite3_bind_text(statement, position, value, -1, Self.transient)
            case .blob(let value): value.withUnsafeBytes {
                // Ein leerer Puffer hat keine Adresse und würde als NULL gespeichert.
                $0.isEmpty ? sqlite3_bind_zeroblob(statement, position, 0)
                    : sqlite3_bind_blob(statement, position, $0.baseAddress, Int32($0.count), Self.transient)
            }
            }
            guard status == SQLITE_OK else { throw currentError(status) }
        }
        var result: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: result.append(transform(Row(statement: statement)))
            case SQLITE_DONE: return result
            case let code: throw currentError(code)
            }
        }
    }

    /// Führt alles oder nichts aus.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute(script: "BEGIN IMMEDIATE")
        do {
            let value = try body()
            try execute(script: "COMMIT")
            return value
        } catch {
            try? execute(script: "ROLLBACK")
            throw error
        }
    }

    private func prepare(_ sql: String) throws(DatabaseError) -> OpaquePointer {
        if let cached = statements[sql] { return cached }
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &statement, nil)
        guard status == SQLITE_OK, let statement else { throw currentError(status) }
        statements[sql] = statement
        return statement
    }

    /// Nur innerhalb des `transform`-Aufrufs gültig.
    struct Row {
        let statement: OpaquePointer

        private func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
        func int64(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
        func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
        func bool(_ column: Int32) -> Bool { sqlite3_column_int64(statement, column) != 0 }
        func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func text(_ column: Int32) -> String { sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "" }
        func data(_ column: Int32) -> Data {
            guard let bytes = sqlite3_column_blob(statement, column) else { return Data() }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
        }
        func optionalInt64(_ column: Int32) -> Int64? { isNull(column) ? nil : int64(column) }
        func optionalInt(_ column: Int32) -> Int? { isNull(column) ? nil : int(column) }
        func optionalDouble(_ column: Int32) -> Double? { isNull(column) ? nil : double(column) }
        func optionalText(_ column: Int32) -> String? { isNull(column) ? nil : text(column) }
        func optionalData(_ column: Int32) -> Data? { isNull(column) ? nil : data(column) }
        func date(_ column: Int32) -> Date { Date(timeIntervalSince1970: double(column)) }
        func optionalDate(_ column: Int32) -> Date? { isNull(column) ? nil : date(column) }
    }
}
