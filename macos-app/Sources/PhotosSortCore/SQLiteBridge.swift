import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Thin, safety-focused SQLite3 wrapper.
/// Supports strict read-only opening (SQLITE_OPEN_READONLY) so `store.cloudphotodb`
/// can never be opened writable by mistake.
public final class SQLiteConnection {
    private var db: OpaquePointer?

    public init(path: URL, readOnly: Bool) throws {
        guard FileManager.default.fileExists(atPath: path.path) else {
            throw PhotosSortError.databaseNotFound(path.lastPathComponent)
        }
        var handle: OpaquePointer?
        let flags: Int32 = readOnly
            ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_URI)
            : (SQLITE_OPEN_READWRITE)
        let target: String = readOnly ? "\(path.absoluteString)?mode=ro" : path.path
        let rc = sqlite3_open_v2(target, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw PhotosSortError.sqliteOpenFailed(msg)
        }
        sqlite3_busy_timeout(opened, 30_000)
        self.db = opened
    }

    deinit {
        close()
    }

    public func close() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    public func execute(_ sql: String) throws {
        guard let db else { throw PhotosSortError.sqliteQueryFailed("connection closed") }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errMsg)
            throw PhotosSortError.sqliteQueryFailed(msg)
        }
    }

    public func query<T>(_ sql: String, bind: (OpaquePointer) -> Void = { _ in }, map: (OpaquePointer) throws -> T) throws -> [T] {
        guard let db else { throw PhotosSortError.sqliteQueryFailed("connection closed") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PhotosSortError.sqliteQueryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)

        var results: [T] = []
        while true {
            let step = sqlite3_step(stmt)
            if step == SQLITE_ROW {
                results.append(try map(stmt))
            } else if step == SQLITE_DONE {
                break
            } else {
                throw PhotosSortError.sqliteQueryFailed(String(cString: sqlite3_errmsg(db)))
            }
        }
        return results
    }

    public func executeStatement(_ sql: String, bind: (OpaquePointer) -> Void = { _ in }) throws -> Int {
        guard let db else { throw PhotosSortError.sqliteQueryFailed("connection closed") }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PhotosSortError.sqliteQueryFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)

        let step = sqlite3_step(stmt)
        guard step == SQLITE_DONE else {
            throw PhotosSortError.sqliteQueryFailed(String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_changes(db))
    }

    public func quickCheck() throws -> String {
        let rows = try query("PRAGMA quick_check") { stmt in
            SQLiteConnection.columnText(stmt, 0) ?? "unknown"
        }
        return rows.first ?? "unknown"
    }

    public func tableColumns(_ table: String) throws -> Set<String> {
        let rows = try query("PRAGMA table_info(\(table))") { stmt in
            (SQLiteConnection.columnText(stmt, 1) ?? "").uppercased()
        }
        return Set(rows)
    }

    // MARK: - Column & Binding Helpers

    public static func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
    }

    public static func bindDouble(_ stmt: OpaquePointer, index: Int32, value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    public static func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: ptr)
    }

    public static func columnInt(_ stmt: OpaquePointer, _ index: Int32) -> Int {
        Int(sqlite3_column_int64(stmt, index))
    }

    public static func columnDouble(_ stmt: OpaquePointer, _ index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, index)
    }

    public static func columnBlob(_ stmt: OpaquePointer, _ index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let bytes = sqlite3_column_blob(stmt, index) else {
            return nil
        }
        let count = Int(sqlite3_column_bytes(stmt, index))
        return Data(bytes: bytes, count: count)
    }
}
