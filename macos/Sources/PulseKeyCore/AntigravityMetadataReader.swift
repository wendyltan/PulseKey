import Darwin
import Foundation
import SQLite3

struct AntigravitySession: Equatable, Sendable {
    let id: String
    let state: AgentState
    let title: String?
}

enum AntigravityMetadata: Equatable, Sendable {
    case unavailable
    case available([AntigravitySession])
}

public struct AntigravityMetadataReader: Sendable {
    private let databaseURL: URL

    public init(databaseURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".gemini/antigravity/conversation_summaries.db")) {
        self.databaseURL = databaseURL
    }

    /// An empty snapshot means idle. A transient lock leaves the prior snapshot in place.
    func readActiveSessions(includeTitles: Bool = false) -> AntigravityMetadata? {
        var result = query(databaseURL.path, uri: false, includeTitles: includeTitles)
        if case .sqliteError(SQLITE_CANTOPEN) = result, let before = checkpointStamp() {
            // macOS SQLite may require WAL sidecars for an ordinary read-only open.
            // Read a checkpoint only if the file and absence of sidecars survive the whole read.
            result = query(databaseURL.absoluteString + "?immutable=1", uri: true, includeTitles: includeTitles)
            guard before == checkpointStamp() else { return nil }
        }
        switch result {
        case .sessions(let sessions): return .available(sessions)
        case .sqliteError(let code):
            let primaryCode = code & 0xff
            return primaryCode == SQLITE_BUSY || primaryCode == SQLITE_LOCKED ? nil : .unavailable
        }
    }

    private enum QueryResult {
        case sessions([AntigravitySession])
        case sqliteError(Int32)
    }

    private func query(_ filename: String, uri: Bool, includeTitles: Bool) -> QueryResult {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | (uri ? SQLITE_OPEN_URI : 0)
        let opened = sqlite3_open_v2(filename, &db, flags, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else { return .sqliteError(opened) }
        sqlite3_busy_timeout(db, 5)

        let table = "conversation_summaries"
        func columnStatus(_ name: String) -> Int32 {
            sqlite3_table_column_metadata(db, "main", table, name, nil, nil, nil, nil, nil)
        }
        for column in ["conversation_id", "status", "not_fully_idle", "killed", "last_modified_time", "nesting_depth"] {
            let code = columnStatus(column)
            guard code == SQLITE_OK else { return .sqliteError(code) }
        }
        let title = includeTitles && columnStatus("title") == SQLITE_OK ? "substr(title, 1, 512)" : "NULL"
        let sql = """
            SELECT conversation_id, status, \(title)
            FROM main.conversation_summaries
            WHERE killed = 0 AND nesting_depth = 0
                AND (status != 'CASCADE_RUN_STATUS_IDLE' OR not_fully_idle != 0)
            ORDER BY last_modified_time DESC, conversation_id
            """
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard prepared == SQLITE_OK else { return .sqliteError(prepared) }

        func text(_ column: Int32) -> String? {
            sqlite3_column_text(statement, column).map { String(cString: $0) }
        }
        var sessions: [AntigravitySession] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let id = text(0), !id.isEmpty else { continue }
                let status = text(1)?.uppercased() ?? ""
                let state: AgentState
                if ["WAIT", "PENDING", "CONFIRM", "INPUT"].contains(where: { status.contains($0) }) {
                    state = .waiting
                } else if status.contains("ERROR") || status.contains("FAIL") {
                    state = .error
                } else {
                    state = .running
                }
                sessions.append(AntigravitySession(id: id, state: state, title: cleanLiveConsoleLine(text(2))))
            case SQLITE_DONE:
                return .sessions(sessions)
            case let code:
                return .sqliteError(code)
            }
        }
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

    private func checkpointStamp() -> CheckpointStamp? {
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
