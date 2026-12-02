import Foundation
import SQLite3

struct T3ActiveThread: Equatable, Sendable {
    let provider: String
    let model: String?
    let effort: String?
}

public struct T3MetadataReader: Sendable {
    private let databaseURL: URL

    public init(databaseURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".t3/userdata/statev2.sqlite")) {
        self.databaseURL = databaseURL
    }

    func runningThreads() -> [T3ActiveThread] {
        readRunningThreads() ?? []
    }

    /// Reads currently active T3 threads. Returns `nil` on transient SQLite lock (`SQLITE_BUSY`/`SQLITE_LOCKED`)
    /// so callers can retain the last known threads without flickering back to single-lane.
    func readRunningThreads() -> [T3ActiveThread]? {
        var database: OpaquePointer?
        let result = sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close(database) }
        if result == SQLITE_BUSY || result == SQLITE_LOCKED { return nil }
        guard result == SQLITE_OK else { return [] }
        sqlite3_busy_timeout(database, 5)

        // Fetch only model metadata from threads whose latest run (highest ordinal) is still running.
        let query = """
            SELECT r.provider,
                CASE WHEN json_valid(r.payload_json) THEN json_extract(r.payload_json, '$.modelSelection.model') END,
                CASE WHEN json_valid(r.payload_json) THEN coalesce(
                    json_extract(r.payload_json, '$.modelSelection.options'), json_extract(r.payload_json, '$.options')) END,
                CASE WHEN json_valid(t.payload_json) THEN json_extract(t.payload_json, '$.modelSelection.model') END,
                CASE WHEN json_valid(t.payload_json) THEN coalesce(
                    json_extract(t.payload_json, '$.modelSelection.options'), json_extract(t.payload_json, '$.options')) END
            FROM orchestration_v2_projection_runs AS r
            JOIN orchestration_v2_projection_threads AS t ON t.thread_id = r.thread_id
            WHERE r.status = 'running' AND r.ordinal = (
                SELECT max(latest.ordinal) FROM orchestration_v2_projection_runs AS latest
                WHERE latest.thread_id = r.thread_id
            )
            ORDER BY r.thread_id
            """
        var statement: OpaquePointer?
        let prepareResult = sqlite3_prepare_v2(database, query, -1, &statement, nil)
        if prepareResult == SQLITE_BUSY || prepareResult == SQLITE_LOCKED { return nil }
        guard prepareResult == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }

        func text(_ column: Int32) -> String? {
            guard let value = sqlite3_column_text(statement, column) else { return nil }
            return String(cString: value)
        }

        var threads: [T3ActiveThread] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let provider = text(0) else { continue }
                threads.append(T3ActiveThread(provider: provider, model: text(1) ?? text(3),
                                              effort: Self.effort(in: text(2)) ?? Self.effort(in: text(4))))
            case SQLITE_DONE: return threads
            case SQLITE_BUSY, SQLITE_LOCKED: return nil
            default: return []
            }
        }
    }

    private static func effort(in json: String?) -> String? {
        guard let json, let options = try? JSONSerialization.jsonObject(with: Data(json.utf8)) else { return nil }
        let keys = ["reasoningEffort", "thought_level", "effort"]
        let fields = options as? [String: Any] ?? [:]
        let rows = options as? [[String: Any]] ?? []
        for key in keys {
            let value = fields[key] ?? rows.first(where: { $0["id"] as? String == key })?["value"]
            if let effort = value as? String, !effort.isEmpty { return effort.lowercased() }
        }
        return nil
    }
}

extension EnrolledAgent {
    var isT3Code: Bool {
        bundleIdentifier?.lowercased() == "com.t3tools.t3code" ||
            ["t3 code", "t3 code (beta)"].contains(processName.lowercased())
    }
}

struct T3MetadataPoll {
    private var threads: [T3ActiveThread] = []
    private var nextRead = DispatchTime(uptimeNanoseconds: 0)

    mutating func update(
        statuses: [AgentLiveStatus],
        now: DispatchTime,
        read: () -> [T3ActiveThread]?
    ) -> [T3ActiveThread] {
        guard statuses.contains(where: {
            $0.agent.isEnabled && $0.agent.isT3Code && $0.primaryPID != nil && $0.state != .frozen
        }) else {
            threads = []
            nextRead = now
            return []
        }
        if now >= nextRead {
            nextRead = now + .seconds(1)
            if let updated = read() {
                threads = updated
            }
        }
        return threads
    }
}
