import Darwin
import Foundation
import SQLite3

enum ReadOnlyMetadataDatabase {
    static func read<Value>(
        _ url: URL, avoidSidecars: Bool = false, query: (OpaquePointer?) throws -> Value
    ) throws -> Value {
        func open(_ filename: String, uri: Bool) throws -> Value {
            var database: OpaquePointer?
            let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | (uri ? SQLITE_OPEN_URI : 0)
            defer { sqlite3_close(database) }
            try check(sqlite3_open_v2(filename, &database, flags, nil))
            sqlite3_busy_timeout(database, 5)
            return try query(database)
        }
        func checkpoint(_ before: CheckpointStamp) throws -> Value {
            // An immutable open only sees the checkpoint. Discard it if a writer changed the file or sidecars.
            let value = try open(url.absoluteString + "?immutable=1", uri: true)
            guard before == checkpointStamp(url) else { throw Failure(code: SQLITE_BUSY) }
            return value
        }

        if avoidSidecars {
            if let stamp = checkpointStamp(url) { return try checkpoint(stamp) }
            // A WAL without shared memory cannot be opened safely without creating a sidecar.
            for suffix in ["-wal", "-shm"] {
                var info = stat()
                guard lstat(url.path + suffix, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG
                else { throw Failure(code: SQLITE_CANTOPEN) }
            }
            // Open existing WAL shared memory read-only so a disappearing sidecar is never recreated.
            return try open(url.absoluteString + "?mode=ro&readonly_shm=1", uri: true)
        }
        do {
            return try open(url.path, uri: false)
        } catch let error as Failure where error.code == SQLITE_CANTOPEN {
            guard let stamp = checkpointStamp(url) else { throw error }
            return try checkpoint(stamp)
        }
    }

    struct Failure: Error {
        let code: Int32
        var isTransient: Bool { (code & 0xff) == SQLITE_BUSY || (code & 0xff) == SQLITE_LOCKED }
    }

    static func check(_ code: Int32) throws {
        guard code == SQLITE_OK else { throw Failure(code: code) }
    }

    static func select<Row>(
        _ database: OpaquePointer?, _ sql: String, bind: (OpaquePointer?) throws -> Void = { _ in },
        row: (OpaquePointer?) -> Row?
    ) throws -> [Row] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try check(sqlite3_prepare_v2(database, sql, -1, &statement, nil))
        try bind(statement)
        var rows: [Row] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                if let value = row(statement) { rows.append(value) }
            case SQLITE_DONE: return rows
            case let code: throw Failure(code: code)
            }
        }
    }

    static func text(_ statement: OpaquePointer?, _ column: Int32) -> String? {
        guard let value = sqlite3_column_text(statement, column) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: value, count: Int(sqlite3_column_bytes(statement, column))),
                      as: UTF8.self)
    }

    private struct CheckpointStamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified: Int
        let modifiedNanos: Int
        let changed: Int
        let changedNanos: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changed = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }
    }

    private static func checkpointStamp(_ databaseURL: URL) -> CheckpointStamp? {
        let path = databaseURL.path
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        let stamp = CheckpointStamp(info)
        for suffix in ["-wal", "-shm", "-journal"] {
            guard lstat(path + suffix, &info) == -1, errno == ENOENT else { return nil }
        }
        return stamp
    }
}
