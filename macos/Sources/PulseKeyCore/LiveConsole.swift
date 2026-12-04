import Foundation

func cleanLiveConsoleLine(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let clean = raw.unicodeScalars.map { scalar in
        scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format
            ? " " : String(scalar)
    }.joined()
    let line = clean.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return line.isEmpty ? nil : String(line.prefix(120))
}

func commandSummary(_ raw: String?) -> String? {
    guard let firstLine = raw?.prefix(while: { !$0.isNewline }) else { return nil }
    let redacted = String(firstLine).replacingOccurrences(
        of: #"(?i)(?:bearer\s+|(?:[\w-]*(?:token|secret|password|passwd|api[_-]?key)[\w-]*)\s*(?:=|\s)\s*)\S.*"#,
        with: "•••", options: .regularExpression
    )
    return cleanLiveConsoleLine(redacted)
}

func liveConsoleArguments(_ value: Any?) -> [String: Any]? {
    if let arguments = value as? [String: Any] { return arguments }
    guard let json = value as? String else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
}

func liveToolOperation(
    id: String, name: String, arguments: [String: Any], status: LiveConsoleOperation.Status,
    type sourceType: String = "tool_call"
) -> LiveConsoleOperation {
    func argument(_ keys: String...) -> String? {
        for key in keys {
            if let value = arguments[key] as? String, !value.isEmpty { return value }
            if let values = arguments[key] as? [String], !values.isEmpty { return values.joined(separator: " ") }
        }
        return nil
    }

    let type: String
    let summary: String?
    switch (name, sourceType) {
    case ("run_command", _), ("exec_command", _), ("shell_command", _), (_, "local_shell_call"):
        type = "command_execution"
        summary = commandSummary(argument("CommandLine", "cmd", "command")) ?? name
    case ("read_file", _), ("edit_file", _), ("write_file", _), ("apply_patch", _):
        type = "file_change"
        let path = argument("Path", "path", "file_path").map { ($0 as NSString).lastPathComponent }
        summary = path.map { "\(name) · \($0)" } ?? name
    case ("search_web", _), ("search_marketplace", _), (_, "web_search_call"):
        type = "web_search"
        summary = argument("query", "queries") ?? name
    default:
        type = sourceType == "mcp_tool_call" || name.hasPrefix("mcp_") ? "mcp_tool_call" : "tool_call"
        // Only display known fields. A raw argument object can contain credentials or private tool output.
        let raw = argument("focus", "intention", "cwd", "Path", "path", "Action", "Message", "Prompt")
        let detail = commandSummary(raw?.split(whereSeparator: \.isNewline).joined(separator: " "))
        summary = detail.map { "\(name) · \($0)" } ?? name
    }
    return LiveConsoleOperation(id: id, type: type, status: status, summary: cleanLiveConsoleLine(summary) ?? type)
}

public struct LiveConsoleOperation: Identifiable, Equatable, Sendable {
    public enum Status: Sendable, Equatable {
        case running, completed, failed, waiting, unknown

        init(sqliteValue: String?) {
            switch sqliteValue?.lowercased() {
            case "running", "in_progress": self = .running
            case "completed", "succeeded": self = .completed
            case "failed", "error": self = .failed
            case "pending", "queued", "waiting": self = .waiting
            default: self = .unknown
            }
        }
    }

    public let id: String
    public let type: String
    public let status: Status
    public let summary: String
}

public struct LiveConsoleCard: Identifiable, Equatable, Sendable {
    public let id: String
    public let agentID: UUID
    public let tag: String
    public let color: String
    public let title: String
    public let startedAt: Date?
    public let operations: [LiveConsoleOperation]
}

public enum LiveConsoleSurface: Hashable, Sendable {
    case popover, floatingWindow
}

struct LiveConsoleDetails {
    var t3: [T3ThreadDetail] = []
    var antigravity: [String: [LiveConsoleOperation]] = [:]
}

struct LiveConsolePoll {
    private var visibleSurfaces: Set<LiveConsoleSurface> = []
    private var nextRead = DispatchTime(uptimeNanoseconds: 0)
    private var details = LiveConsoleDetails()

    var isVisible: Bool { !visibleSurfaces.isEmpty }

    mutating func setVisible(_ visible: Bool, on surface: LiveConsoleSurface) {
        if visible {
            visibleSurfaces.insert(surface)
        } else {
            visibleSurfaces.remove(surface)
            if !isVisible { details = LiveConsoleDetails() }
        }
    }

    mutating func prepareRead(
        threads: [T3ActiveThread], sessions: [AntigravitySession], now: DispatchTime
    ) -> (shouldRead: Bool, cached: LiveConsoleDetails) {
        prune(threads: threads, sessions: sessions)
        guard isVisible, !threads.isEmpty || !sessions.isEmpty, now >= nextRead else { return (false, details) }
        nextRead = now + .seconds(1)
        return (true, details)
    }

    mutating func commit(
        t3: [T3ThreadDetail]?, antigravity: [String: [LiveConsoleOperation]?],
        threads: [T3ActiveThread], sessions: [AntigravitySession]
    ) -> LiveConsoleDetails {
        if let t3 { details.t3 = t3 }
        var operations: [String: [LiveConsoleOperation]] = [:]
        for (id, updated) in antigravity {
            operations[id] = updated ?? details.antigravity[id]
        }
        details.antigravity = operations
        prune(threads: threads, sessions: sessions)
        return details
    }

    private mutating func prune(threads: [T3ActiveThread], sessions: [AntigravitySession]) {
        guard isVisible else {
            details = LiveConsoleDetails()
            return
        }
        let keys = Set(threads.map(\.runKey))
        details.t3.removeAll { !keys.contains($0.key) }
        let ids = Set(sessions.map(\.id))
        details.antigravity = details.antigravity.filter { ids.contains($0.key) }
    }
}

extension ProcessRadar {
    func liveConsoleCards(
        statuses: [AgentLiveStatus], threads: [T3ActiveThread], details: [T3ThreadDetail],
        antigravityOperations: [String: [LiveConsoleOperation]] = [:]
    ) -> [LiveConsoleCard] {
        let detailsByRun = Dictionary(details.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return statuses.flatMap { status -> [LiveConsoleCard] in
            if status.agent.isT3Code {
                guard status.state == .running else { return [] }
                return threads.map { thread in
                    let key = thread.runKey
                    let detail = detailsByRun[key]
                    let lane = LaneCandidate(status: status, thread: thread)
                    return LiveConsoleCard(id: "t3:\(key.threadID):\(key.ordinal)", agentID: status.id,
                                           tag: lane.tag, color: lane.preferredColor,
                                           title: detail?.title ?? status.agent.telemetryName,
                                           startedAt: detail?.startedAt, operations: detail?.operations ?? [])
                }
            }
            if !status.antigravitySessions.isEmpty {
                return status.antigravitySessions.map { session in
                    let lane = LaneCandidate(status: status, session: session)
                    return LiveConsoleCard(id: "agy:\(session.id)", agentID: status.id,
                                           tag: lane.tag, color: lane.preferredColor,
                                           title: session.title ?? status.agent.telemetryName,
                                           startedAt: nil, operations: antigravityOperations[session.id] ?? [])
                }
            }
            if !status.codexThreads.isEmpty {
                let namespace = status.agent.isCodexCLI ? "codex-cli" : "codex-desktop"
                return status.codexThreads.map { thread in
                    let lane = LaneCandidate(status: status, codexThread: thread)
                    return LiveConsoleCard(id: "\(namespace):\(thread.id)", agentID: status.id,
                                           tag: lane.tag, color: lane.preferredColor,
                                           title: thread.title ?? status.agent.telemetryName,
                                           startedAt: thread.startedAt, operations: thread.operations)
                }
            }
            guard status.state == .running || status.state == .waiting else { return [] }
            let lane = LaneCandidate(status: status)
            let workers = status.activeWorkers.map { process in
                LiveConsoleOperation(id: String(process.pid), type: "process", status: .running,
                                     summary: "\(process.name) · " + String(format: "%.1f%% CPU", process.cpuPercent))
            }
            return [LiveConsoleCard(id: "agent:\(status.id)", agentID: status.id, tag: lane.tag,
                                    color: lane.preferredColor, title: status.agent.telemetryName,
                                    startedAt: status.runStartedAt, operations: workers)]
        }
    }
}
