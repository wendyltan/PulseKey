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
    private let conversationsDirectoryURL: URL

    public init(
        databaseURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db"),
        conversationsDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversations", isDirectory: true)
    ) {
        self.databaseURL = databaseURL
        self.conversationsDirectoryURL = conversationsDirectoryURL
    }

    /// An empty snapshot means idle. A transient lock leaves the prior snapshot in place.
    func readActiveSessions(includeTitles: Bool = false) -> AntigravityMetadata? {
        do {
            let sessions = try ReadOnlyMetadataDatabase.read(databaseURL) { db in
                let table = "conversation_summaries"
                func columnStatus(_ name: String) -> Int32 {
                    sqlite3_table_column_metadata(db, "main", table, name, nil, nil, nil, nil, nil)
                }
                for column in ["conversation_id", "status", "not_fully_idle", "killed", "last_modified_time", "nesting_depth"] {
                    try ReadOnlyMetadataDatabase.check(columnStatus(column))
                }
                let title = includeTitles && columnStatus("title") == SQLITE_OK ? "substr(title, 1, 512)" : "NULL"
                let sql = """
                    SELECT conversation_id, status, \(title)
                    FROM main.conversation_summaries
                    WHERE killed = 0 AND nesting_depth = 0
                        AND (status != 'CASCADE_RUN_STATUS_IDLE' OR not_fully_idle != 0)
                    ORDER BY last_modified_time DESC, conversation_id
                    """
                return try ReadOnlyMetadataDatabase.select(db, sql) { statement -> AntigravitySession? in
                    guard let id = ReadOnlyMetadataDatabase.text(statement, 0), !id.isEmpty else { return nil }
                    let status = ReadOnlyMetadataDatabase.text(statement, 1)?.uppercased() ?? ""
                    let state: AgentState
                    if ["WAIT", "PENDING", "CONFIRM", "INPUT"].contains(where: { status.contains($0) }) {
                        state = .waiting
                    } else if status.contains("ERROR") || status.contains("FAIL") {
                        state = .error
                    } else {
                        state = .running
                    }
                    return AntigravitySession(id: id, state: state,
                                              title: cleanLiveConsoleLine(ReadOnlyMetadataDatabase.text(statement, 2)))
                }
            }
            return .available(sessions)
        } catch let error as ReadOnlyMetadataDatabase.Failure where error.isTransient {
            return nil
        } catch {
            return .unavailable
        }
    }

    /// A nil value marks a transient failure for that session.
    func readLiveOperations(
        for sessions: [AntigravitySession], isVisible: () -> Bool
    ) -> [String: [LiveConsoleOperation]?] {
        Dictionary(sessions.prefix(PulseKeyProtocol.maxLanes).compactMap { session -> (String, [LiveConsoleOperation]?)? in
            guard isVisible(), !session.id.isEmpty, session.id.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }) else { return nil }
            let url = conversationsDirectoryURL.appendingPathComponent(session.id + ".db")
            let sql = """
                SELECT status, CASE WHEN length(step_payload) <= 262144 THEN step_payload END
                FROM main.steps WHERE step_type = 132 ORDER BY idx DESC LIMIT 3
                """
            do {
                let operations = try ReadOnlyMetadataDatabase.read(url, avoidSidecars: true) { db in
                    try ReadOnlyMetadataDatabase.select(db, sql) { statement -> LiveConsoleOperation? in
                        guard let blob = sqlite3_column_blob(statement, 1) else { return nil }
                        let bytes = UnsafeRawBufferPointer(start: blob, count: Int(sqlite3_column_bytes(statement, 1)))
                        return Self.operation(from: bytes[...], status: sqlite3_column_int(statement, 0))
                    }
                }
                return (session.id, operations)
            } catch let error as ReadOnlyMetadataDatabase.Failure where error.isTransient {
                return (session.id, nil)
            } catch {
                return (session.id, [])
            }
        }, uniquingKeysWith: { first, _ in first })
    }

    private static func operation(from bytes: Slice<UnsafeRawBufferPointer>, status: Int32) -> LiveConsoleOperation? {
        let fields = protobufStrings(bytes, depth: 0, budget: 512) ?? []
        for index in fields.indices.dropLast(2) where fields[index].hasPrefix("call_") {
            let name = fields[index + 1]
            guard !name.isEmpty, name.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45
            }), let arguments = liveConsoleArguments(fields[index + 2]) else { continue }
            let state: LiveConsoleOperation.Status
            switch status {
            case 2: state = .running
            case 3: state = .completed
            case 6, 7: state = .failed
            case 1, 4, 5: state = .waiting
            default: state = .unknown
            }
            return liveToolOperation(id: fields[index], name: name, arguments: arguments, status: state)
        }
        return nil
    }

    private static func protobufStrings(
        _ bytes: Slice<UnsafeRawBufferPointer>, depth: Int, budget: Int
    ) -> [String]? {
        var cursor = bytes.startIndex
        func varint() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard cursor < bytes.endIndex else { return nil }
                let byte = bytes[cursor]
                cursor += 1
                guard shift < 63 || byte <= 1 else { return nil }
                value |= UInt64(byte & 0x7f) << shift
                if byte < 0x80 { return value }
            }
            return nil
        }

        var strings: [String] = []
        while cursor < bytes.endIndex {
            guard let tag = varint(), (1...0x1fff_ffff).contains(tag >> 3) else { return nil }
            switch tag & 7 {
            case 0:
                guard varint() != nil else { return nil }
            case 1, 5:
                let width = tag & 7 == 1 ? 8 : 4
                guard width <= bytes.endIndex - cursor else { return nil }
                cursor += width
            case 2:
                guard let length = varint(), length <= UInt64(bytes.endIndex - cursor) else { return nil }
                let field = bytes[cursor..<(cursor + Int(length))]
                cursor += Int(length)
                if depth < 8, let nested = protobufStrings(field, depth: depth + 1, budget: budget - strings.count),
                   !nested.isEmpty {
                    strings.append(contentsOf: nested)
                } else if let text = String(bytes: field, encoding: .utf8), !text.isEmpty,
                          text.unicodeScalars.allSatisfy({
                              $0.properties.generalCategory != .control || [9, 10, 13].contains($0.value)
                          }) {
                    strings.append(text)
                }
                guard strings.count < budget else { return nil }
            default: return nil
            }
        }
        return strings
    }
}
