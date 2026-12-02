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
        var database: OpaquePointer?
        let result = sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close(database) }
        guard result == SQLITE_OK else { return [] }

        // Fetch only model metadata from the latest running run for each thread.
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
                WHERE latest.thread_id = r.thread_id AND latest.status = 'running'
            )
            ORDER BY r.thread_id
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK else { return [] }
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
        read: () -> [T3ActiveThread]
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
            threads = read()
        }
        return threads
    }
}
