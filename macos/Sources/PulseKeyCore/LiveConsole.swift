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

struct LiveConsolePoll {
    private var visibleSurfaces: Set<LiveConsoleSurface> = []
    private var nextRead = DispatchTime(uptimeNanoseconds: 0)
    private var details: [T3ThreadDetail] = []

    var isVisible: Bool { !visibleSurfaces.isEmpty }

    mutating func setVisible(_ visible: Bool, on surface: LiveConsoleSurface) {
        if visible {
            visibleSurfaces.insert(surface)
        } else {
            visibleSurfaces.remove(surface)
            if !isVisible { details.removeAll() }
        }
    }

    mutating func prepareRead(
        threads: [T3ActiveThread], now: DispatchTime
    ) -> (shouldRead: Bool, cached: [T3ThreadDetail]) {
        guard isVisible, !threads.isEmpty else {
            details.removeAll()
            return (false, [])
        }
        if now >= nextRead {
            nextRead = now + .seconds(1)
            return (true, details)
        }
        let active = Set(threads.map(\.runKey))
        details.removeAll { !active.contains($0.key) }
        return (false, details)
    }

    mutating func commit(_ updated: [T3ThreadDetail]?, threads: [T3ActiveThread]) -> [T3ThreadDetail] {
        guard isVisible, !threads.isEmpty else {
            details.removeAll()
            return []
        }
        if let updated { details = updated }
        let active = Set(threads.map(\.runKey))
        details.removeAll { !active.contains($0.key) }
        return details
    }

    mutating func update(
        threads: [T3ActiveThread], now: DispatchTime,
        read: ([T3ActiveThread]) -> [T3ThreadDetail]?
    ) -> [T3ThreadDetail] {
        let plan = prepareRead(threads: threads, now: now)
        guard plan.shouldRead else { return plan.cached }
        return commit(read(threads), threads: threads)
    }
}

extension ProcessRadar {
    func liveConsoleCards(
        statuses: [AgentLiveStatus], threads: [T3ActiveThread], details: [T3ThreadDetail]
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
                                           startedAt: nil, operations: [])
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
