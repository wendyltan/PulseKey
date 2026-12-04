import Foundation
import SQLite3

enum CodexThreadScope {
    case desktop, cli
}

struct CodexDesktopThread: Equatable, Sendable {
    let id: String
    let model: String?
    let effort: String?
    let title: String?
    let startedAt: Date?
    let operations: [LiveConsoleOperation]
}

public struct CodexDesktopMetadataReader: Sendable {
    private let databaseURL: URL

    public init(databaseURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".codex/state_5.sqlite")) {
        self.databaseURL = databaseURL
    }

    /// A transient SQLite lock leaves the prior active-thread snapshot in place.
    func readActiveThreads(
        scope: CodexThreadScope = .desktop, now: Date = Date(), includeOperations: Bool = false
    ) -> [CodexDesktopThread]? {
        let scopeFilter = switch scope {
        case .desktop:
            "originator IN ('codex_work_desktop', 'Codex Desktop')"
        case .cli:
            """
            (originator IN ('codex_exec', 'codex_cli_rs', 'codex_cli')
                OR (coalesce(originator, '') NOT IN ('T3 Code', 'codex_work_desktop', 'Codex Desktop')
                    AND source IN ('exec', 'cli')))
            """
        }
        let sql = """
            SELECT id, rollout_path, substr(model, 1, 128), substr(reasoning_effort, 1, 32), substr(title, 1, 512)
            FROM main.threads
            WHERE \(scopeFilter)
                AND archived = 0 AND ltrim(source) NOT LIKE '{%' AND updated_at >= ?
            ORDER BY updated_at DESC, id LIMIT 10
            """
        do {
            let candidates = try ReadOnlyMetadataDatabase.read(databaseURL, avoidSidecars: true) { db in
                try ReadOnlyMetadataDatabase.select(db, sql, bind: {
                    try ReadOnlyMetadataDatabase.check(sqlite3_bind_int64($0, 1, Int64(now.timeIntervalSince1970 - 1800)))
                }) { statement -> (id: String, path: String, model: String?, effort: String?, title: String?)? in
                    let text = ReadOnlyMetadataDatabase.text
                    guard let id = text(statement, 0), !id.isEmpty,
                          let path = text(statement, 1), path.hasPrefix("/"), !path.contains("\0") else { return nil }
                    return (id, path, text(statement, 2), text(statement, 3)?.lowercased(), cleanLiveConsoleLine(text(statement, 4)))
                }
            }

            var threads: [CodexDesktopThread] = []
            for row in candidates {
                let url = URL(fileURLWithPath: row.path)
                guard let tail = Self.readTail(url, now: now, includeOperations: includeOperations) else { continue }
                threads.append(CodexDesktopThread(id: row.id, model: row.model, effort: row.effort, title: row.title,
                                                  startedAt: tail.startedAt, operations: tail.operations))
                if threads.count == PulseKeyProtocol.maxLanes { break }
            }
            return threads
        } catch let error as ReadOnlyMetadataDatabase.Failure where error.isTransient {
            return nil
        } catch {
            return []
        }
    }

    private static func readTail(
        _ url: URL, now: Date, includeOperations: Bool
    ) -> (startedAt: Date?, operations: [LiveConsoleOperation])? {
        guard let properties = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
              properties.isRegularFile == true, let modified = properties.contentModificationDate,
              abs(now.timeIntervalSince(modified)) <= 600,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }

        guard let size = try? file.seekToEnd() else { return nil }
        let count = min(size, 64 * 1024)
        let offset = size - count
        guard (try? file.seek(toOffset: offset)) != nil, let data = try? file.read(upToCount: Int(count)) else {
            return nil
        }

        // The first line may start in the middle of a record when the file exceeds the read window.
        let lines = data.split(separator: 0x0a, omittingEmptySubsequences: false).dropFirst(offset > 0 ? 1 : 0)
        var closedTurns: Set<String> = []
        var newestClosedStart: Double?
        var closedWithoutID = false
        var foundStart = false
        var startedAt: Date?
        var outputs: Set<String> = []
        var operationIDs: Set<String> = []
        var operations: [LiveConsoleOperation] = []

        for line in lines.reversed() where !line.isEmpty {
            guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let payload = event["payload"] as? [String: Any], let type = payload["type"] as? String else { continue }

            if event["type"] as? String == "event_msg" {
                let turnID = payload["turn_id"] as? String
                let start = (payload["started_at"] as? Double).flatMap { $0.isFinite ? $0 : nil }
                switch type {
                case "task_complete", "turn_aborted":
                    if let turnID {
                        closedTurns.insert(turnID)
                    } else {
                        closedWithoutID = true
                    }
                    if let start { newestClosedStart = max(newestClosedStart ?? start, start) }
                case "task_started":
                    guard !closedWithoutID, !closedTurns.contains(turnID ?? ""),
                          turnID != nil || closedTurns.isEmpty else { return nil }
                    if let start, let newestClosedStart, newestClosedStart >= start { return nil }
                    foundStart = true
                    startedAt = start.map(Date.init(timeIntervalSince1970:))
                default: break
                }
            } else if includeOperations, operations.count < 3, event["type"] as? String == "response_item" {
                let callID = payload["call_id"] as? String
                switch type {
                case "custom_tool_call_output", "function_call_output":
                    if let callID { outputs.insert(callID) }
                case "custom_tool_call", "function_call", "local_shell_call", "web_search_call", "mcp_tool_call":
                    let id = callID ?? payload["id"] as? String ?? "row-\(offset + UInt64(line.startIndex))"
                    guard operationIDs.insert(id).inserted else { continue }
                    let name = payload["name"] as? String ?? payload["tool_name"] as? String ?? payload["tool"] as? String ?? type
                    let arguments = liveConsoleArguments(payload["arguments"])
                        ?? liveConsoleArguments(payload["input"]) ?? liveConsoleArguments(payload["action"]) ?? payload
                    let reported = LiveConsoleOperation.Status(sqliteValue: payload["status"] as? String)
                    let status = [.completed, .failed].contains(reported) ? reported : .running
                    operations.append(liveToolOperation(
                        id: id, name: name, arguments: arguments,
                        status: outputs.contains(id) ? .completed : status, type: type
                    ))
                default: break
                }
            }
            if foundStart { break }
        }
        return foundStart ? (startedAt, operations) : nil
    }
}
