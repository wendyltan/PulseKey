import Foundation
import SQLite3

struct T3RunKey: Hashable, Sendable {
    let threadID: String
    let ordinal: Int64
}

struct T3ActiveThread: Equatable, Sendable {
    let provider: String
    let model: String?
    let effort: String?
    let runKey: T3RunKey
}

struct T3ThreadDetail: Equatable, Sendable {
    let key: T3RunKey
    let title: String?
    let startedAt: Date?
    let operations: [LiveConsoleOperation]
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
        // Fetch only model metadata from threads whose latest run (highest ordinal) is still running.
        let query = """
            SELECT r.provider,
                CASE WHEN json_valid(r.payload_json) THEN json_extract(r.payload_json, '$.modelSelection.model') END,
                CASE WHEN json_valid(r.payload_json) THEN coalesce(
                    json_extract(r.payload_json, '$.modelSelection.options'), json_extract(r.payload_json, '$.options')) END,
                CASE WHEN json_valid(t.payload_json) THEN json_extract(t.payload_json, '$.modelSelection.model') END,
                CASE WHEN json_valid(t.payload_json) THEN coalesce(
                    json_extract(t.payload_json, '$.modelSelection.options'), json_extract(t.payload_json, '$.options')) END,
                r.thread_id, r.ordinal
            FROM orchestration_v2_projection_runs AS r
            JOIN orchestration_v2_projection_threads AS t ON t.thread_id = r.thread_id
            WHERE r.status = 'running' AND r.ordinal = (
                SELECT max(latest.ordinal) FROM orchestration_v2_projection_runs AS latest
                WHERE latest.thread_id = r.thread_id
            )
            ORDER BY r.thread_id
            """
        return withDatabase { database in
            Self.select(database, query) { statement in
                guard let provider = Self.text(statement, 0), let id = Self.text(statement, 5) else { return nil }
                return T3ActiveThread(
                    provider: provider, model: Self.text(statement, 1) ?? Self.text(statement, 3),
                    effort: Self.effort(in: Self.text(statement, 2)) ?? Self.effort(in: Self.text(statement, 4)),
                    runKey: T3RunKey(threadID: id, ordinal: sqlite3_column_int64(statement, 6))
                )
            }
        }
    }

    /// Called only by the visible console poll. Missing optional fields degrade independently of ECG metadata.
    func readLiveDetails(for threads: [T3ActiveThread]) -> [T3ThreadDetail]? {
        let keys = threads.map(\.runKey)
        guard !keys.isEmpty else { return [] }
        return withDatabase { database in
            guard let runColumns = Self.columns(database, "orchestration_v2_projection_runs"),
                  let threadColumns = Self.columns(database, "orchestration_v2_projection_threads"),
                  let itemColumns = Self.columns(database, "orchestration_v2_projection_turn_items") else { return nil }

            func column(_ alias: String, _ name: String, in columns: Set<String>) -> String {
                columns.contains(name) ? "\(alias).\(name)" : "NULL"
            }
            let runID = column("r", "run_id", in: runColumns)
            let requested = column("r", "requested_at", in: runColumns)
            let title = column("t", "title", in: threadColumns)
            let created = column("t", "created_at", in: threadColumns)
            let updated = column("t", "updated_at", in: threadColumns)
            let query = """
                SELECT \(runID),
                    substr(coalesce(nullif(\(title), ''),
                        CASE WHEN json_valid(t.payload_json) THEN json_extract(t.payload_json, '$.title') END), 1, 512),
                    CASE WHEN json_valid(r.payload_json) THEN json_extract(r.payload_json, '$.startedAt') END,
                    \(requested), \(created), \(updated)
                FROM orchestration_v2_projection_runs r
                JOIN orchestration_v2_projection_threads t ON t.thread_id = r.thread_id
                WHERE r.thread_id = ? AND r.ordinal = ? AND r.status = 'running'
                """
            var details: [T3ThreadDetail] = []
            for key in keys {
                guard let summaries = Self.select(database, query, bind: { statement in
                    Self.bind(key.threadID, to: statement, at: 1)
                    sqlite3_bind_int64(statement, 2, key.ordinal)
                }, row: { statement in
                    (runID: Self.text(statement, 0), title: Self.line(Self.text(statement, 1)),
                     startedAt: (2...5).lazy.compactMap { Self.date(Self.text(statement, Int32($0))) }.first)
                }) else { return nil }
                guard let summary = summaries.first else { continue }
                guard let operations = Self.readOperations(database, key: key, runID: summary.runID,
                                                           columns: itemColumns) else { return nil }
                details.append(T3ThreadDetail(key: key, title: summary.title, startedAt: summary.startedAt,
                                              operations: operations))
            }
            return details
        }
    }

    private static func readOperations(
        _ database: OpaquePointer?, key: T3RunKey, runID: String?, columns: Set<String>
    ) -> [LiveConsoleOperation]? {
        guard columns.isSuperset(of: ["thread_id", "type"]) else { return [] }
        let id = columns.contains("turn_item_id") ? "turn_item_id" : "NULL"
        let status = columns.contains("status") ? "status" : "NULL"
        let payload = columns.contains("payload_json") ? "payload_json" : "NULL"
        let filterRun = runID != nil && columns.contains("run_id")
        let runClause = filterRun ? "AND run_id = ?" : ""
        let updated = columns.contains("updated_at") ? "updated_at" : "NULL"
        let ordinal = columns.contains("ordinal") ? "ordinal" : "NULL"
        let query = """
            WITH latest AS (
                SELECT \(id) AS itemID, type, \(status) AS status, \(payload) AS payload,
                    \(updated) AS updated, \(ordinal) AS itemOrdinal
                FROM orchestration_v2_projection_turn_items
                WHERE thread_id = ? \(runClause)
                    AND type IN ('command_execution','tool_call','dynamic_tool','mcp_tool_call',
                                 'file_change','reasoning','web_search','file_search','subagent')
                ORDER BY updated DESC, itemOrdinal DESC, itemID DESC LIMIT 3
            )
            SELECT itemID, type, status,
                CASE WHEN json_valid(payload) THEN substr(
                    CASE type
                    WHEN 'command_execution' THEN coalesce(json_extract(payload, '$.command'),
                        json_extract(payload, '$.input.command'),
                        CASE WHEN json_type(payload, '$.input') = 'text' THEN json_extract(payload, '$.input') END)
                    WHEN 'file_change' THEN coalesce(json_extract(payload, '$.fileName'),
                        json_extract(payload, '$.path'), json_extract(payload, '$.changes[0].path'))
                    WHEN 'reasoning' THEN NULL
                    ELSE coalesce(json_extract(payload, '$.toolName'), json_extract(payload, '$.name'),
                        json_extract(payload, '$.tool.name'), json_extract(payload, '$.title'))
                    END, 1, 4096) END,
                CASE WHEN json_valid(payload) AND type IN ('tool_call','dynamic_tool','mcp_tool_call') THEN substr(
                    coalesce(json_extract(payload, '$.input.path'), json_extract(payload, '$.input.Path'),
                        json_extract(payload, '$.input.target')), 1, 512) END
            FROM latest
            ORDER BY updated DESC, itemOrdinal DESC, itemID DESC
            """
        let rows: [LiveConsoleOperation]? = select(database, query, bind: { statement in
            bind(key.threadID, to: statement, at: 1)
            if filterRun, let runID { bind(runID, to: statement, at: 2) }
        }, row: { statement in
            guard let type = text(statement, 1) else { return nil }
            let raw = text(statement, 3)
            let summary = type == "command_execution" ? commandSummary(raw) : line(raw)
            let label = summary ?? type.replacingOccurrences(of: "_", with: " ")
            let target = line(text(statement, 4))
            let operation = target.map { "\(label) · \($0)" } ?? label
            return LiveConsoleOperation(id: text(statement, 0) ?? "", type: type,
                                        status: LiveConsoleOperation.Status(sqliteValue: text(statement, 2)),
                                        summary: String(operation.prefix(120)))
        })
        return rows?.enumerated().map { index, operation in
            guard operation.id.isEmpty else { return operation }
            return LiveConsoleOperation(id: "row-\(index)", type: operation.type,
                                        status: operation.status, summary: operation.summary)
        }
    }

    private func withDatabase<Row>(_ read: (OpaquePointer?) -> [Row]?) -> [Row]? {
        var database: OpaquePointer?
        let result = sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close(database) }
        if result == SQLITE_BUSY || result == SQLITE_LOCKED { return nil }
        guard result == SQLITE_OK else { return [] }
        sqlite3_busy_timeout(database, 5)
        return read(database)
    }

    private static func select<Row>(
        _ database: OpaquePointer?, _ query: String, bind: (OpaquePointer?) -> Void = { _ in },
        row: (OpaquePointer?) -> Row?
    ) -> [Row]? {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(database, query, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        if result == SQLITE_BUSY || result == SQLITE_LOCKED { return nil }
        guard result == SQLITE_OK else { return [] }
        bind(statement)
        var rows: [Row] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                if let value = row(statement) { rows.append(value) }
            case SQLITE_DONE: return rows
            case SQLITE_BUSY, SQLITE_LOCKED: return nil
            default: return []
            }
        }
    }

    private static func columns(_ database: OpaquePointer?, _ table: String) -> Set<String>? {
        select(database, "PRAGMA table_info(\(table))") { text($0, 1) }.map { Set($0) }
    }

    private static func bind(_ value: String, to statement: OpaquePointer?, at index: Int32) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, index, value, -1, transient)
    }

    private static func text(_ statement: OpaquePointer?, _ column: Int32) -> String? {
        guard let value = sqlite3_column_text(statement, column) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: value, count: Int(sqlite3_column_bytes(statement, column))),
                      as: UTF8.self)
    }

    private static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }

    private static func commandSummary(_ raw: String?) -> String? {
        guard let firstLine = raw?.prefix(while: { !$0.isNewline }) else { return nil }
        let redacted = String(firstLine).replacingOccurrences(
            of: #"(?i)(?:bearer\s+|(?:[\w-]*(?:token|secret|password|passwd|api[_-]?key)[\w-]*)\s*(?:=|\s)\s*)\S.*"#,
            with: "•••", options: .regularExpression
        )
        return line(redacted)
    }

    private static func line(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let clean = raw.unicodeScalars.map { scalar in
            scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format
                ? " " : String(scalar)
        }.joined()
        let line = clean.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : String(line.prefix(120))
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
        if hasBundleIdentifier { return bundleIdentifier == "com.t3tools.t3code" }
        return ["t3 code", "t3 code (beta)"].contains(processName.lowercased())
    }
}

struct T3MetadataPoll {
    private var threads: [T3ActiveThread] = []
    private var nextRead = DispatchTime(uptimeNanoseconds: 0)

    mutating func prepareRead(isEligible: Bool, now: DispatchTime) -> (shouldRead: Bool, cached: [T3ActiveThread]) {
        guard isEligible else {
            threads = []
            nextRead = now
            return (false, [])
        }
        if now >= nextRead {
            nextRead = now + .seconds(1)
            return (true, threads)
        }
        return (false, threads)
    }

    mutating func commit(_ updated: [T3ActiveThread]?, isEligible: Bool) -> [T3ActiveThread] {
        guard isEligible else {
            threads = []
            return []
        }
        if let updated {
            threads = updated
        }
        return threads
    }

    mutating func update(
        isEligible: Bool,
        now: DispatchTime,
        read: () -> [T3ActiveThread]?
    ) -> [T3ActiveThread] {
        let plan = prepareRead(isEligible: isEligible, now: now)
        guard plan.shouldRead else { return plan.cached }
        return commit(read(), isEligible: isEligible)
    }
}
