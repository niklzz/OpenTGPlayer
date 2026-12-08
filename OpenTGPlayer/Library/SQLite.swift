import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct SQLRow {
    fileprivate let statement: OpaquePointer

    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    func int64(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func bool(_ column: Int32) -> Bool { sqlite3_column_int64(statement, column) != 0 }
    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }

    func string(_ column: Int32) -> String? {
        guard let text = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: text)
    }
}

/// A thin SQLite wrapper. Safe from any thread: one statement (or one transaction) at a time per connection.
final class SQLiteDB: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    init(path: String) {
        if sqlite3_open(path, &db) != SQLITE_OK {
            sqlite3_close(db)
            db = nil
            _ = sqlite3_open(":memory:", &db)
        }
        sqlite3_busy_timeout(db, 5000)   // the other connection may be mid-write
        exec("PRAGMA journal_mode=WAL")
        exec("PRAGMA foreign_keys=ON")
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    func exec(_ sql: String) -> Bool {
        locked { sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK }
    }

    private func prepare(_ sql: String, _ args: [Any?]) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        for (offset, arg) in args.enumerated() {
            let index = Int32(offset + 1)
            guard let arg else {
                sqlite3_bind_null(statement, index)
                continue
            }
            switch arg {
            case let value as Bool: sqlite3_bind_int64(statement, index, value ? 1 : 0)
            case let value as Int: sqlite3_bind_int64(statement, index, Int64(value))
            case let value as Int64: sqlite3_bind_int64(statement, index, value)
            case let value as Int32: sqlite3_bind_int64(statement, index, Int64(value))
            case let value as Double: sqlite3_bind_double(statement, index, value)
            case let value as String: sqlite3_bind_text(statement, index, value, -1, SQLITE_TRANSIENT)
            default: sqlite3_bind_null(statement, index)
            }
        }
        return statement
    }

    @discardableResult
    func run(_ sql: String, _ args: [Any?] = []) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let statement = prepare(sql, args) else { return false }
        defer { sqlite3_finalize(statement) }
        let result = sqlite3_step(statement)
        return result == SQLITE_DONE || result == SQLITE_ROW
    }

    func query(_ sql: String, _ args: [Any?] = [], _ each: (SQLRow) -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard let statement = prepare(sql, args) else { return }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            each(SQLRow(statement: statement))
        }
    }

    /// Read it inside `locked` together with its INSERT, or another thread's insert may come between.
    var lastInsertId: Int64 { sqlite3_last_insert_rowid(db) }

    /// Several statements no other thread can interleave with (a manual BEGIN … COMMIT, an insert and its id).
    func locked<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    func transaction(_ body: () -> Void) {
        locked {
            exec("BEGIN")
            body()
            exec("COMMIT")
        }
    }
}
