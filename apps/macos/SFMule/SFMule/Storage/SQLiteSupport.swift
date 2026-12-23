import Foundation
import SQLite3

nonisolated let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

nonisolated enum StoreError: LocalizedError, Sendable {
    case sqlite(String)
    case notFound(String)
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .sqlite(let msg), .notFound(let msg), .invalid(let msg): return msg
        }
    }
}

nonisolated final class SQLiteHandle: @unchecked Sendable {
    let db: OpaquePointer

    init(path: String) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let opened = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开 SQLite"
            if let handle { sqlite3_close(handle) }
            throw StoreError.sqlite(msg)
        }
        self.db = opened
    }

    deinit { sqlite3_close(db) }

    func exec(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errMsg)
            throw StoreError.sqlite(msg)
        }
    }

    func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let prepared = stmt else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        return prepared
    }

    func lastInsertRowID() -> Int64 { sqlite3_last_insert_rowid(db) }
    func lastError() -> String { String(cString: sqlite3_errmsg(db)) }
}

nonisolated enum SQLValue {
    static func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value { sqlite3_bind_text(stmt, index, value, -1, sqliteTransient) }
        else { sqlite3_bind_null(stmt, index) }
    }

    static func bindInt64(_ stmt: OpaquePointer, _ index: Int32, _ value: Int64?) {
        if let value { sqlite3_bind_int64(stmt, index, value) }
        else { sqlite3_bind_null(stmt, index) }
    }

    static func text(_ stmt: OpaquePointer, _ col: Int32) -> String {
        sqlite3_column_text(stmt, col).map { String(cString: $0) } ?? ""
    }

    static func optText(_ stmt: OpaquePointer, _ col: Int32) -> String? {
        sqlite3_column_type(stmt, col) == SQLITE_NULL ? nil : text(stmt, col)
    }

    static func int64(_ stmt: OpaquePointer, _ col: Int32) -> Int64 { sqlite3_column_int64(stmt, col) }

    static func optInt64(_ stmt: OpaquePointer, _ col: Int32) -> Int64? {
        sqlite3_column_type(stmt, col) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, col)
    }

    static func iso(_ date: Date) -> String {
        date.ISO8601Format(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeSeparator(.colon))
    }

    static func parseDate(_ raw: String) -> Date {
        if let d = try? Date(raw, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeSeparator(.colon)) {
            return d
        }
        return (try? Date(raw, strategy: .iso8601)) ?? Date()
    }

    static func encodeJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return (try? String(data: encoder.encode(value), encoding: .utf8)) ?? "[]"
    }

    static func decodeJSON<T: Decodable>(_ raw: String, as type: T.Type, fallback: T) -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = raw.data(using: .utf8), let val = try? decoder.decode(type, from: data) else { return fallback }
        return val
    }
}
