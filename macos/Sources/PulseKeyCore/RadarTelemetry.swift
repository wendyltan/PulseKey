import Foundation

struct RadarTelemetry {
    let pulse: PulseMessage
    let laneAgentIDs: [UUID]

    init(_ pulse: PulseMessage, laneAgentIDs: [UUID] = []) {
        self.pulse = pulse
        self.laneAgentIDs = laneAgentIDs
    }
}

struct LaneCandidate {
    let status: AgentLiveStatus
    let thread: T3ActiveThread?
    let cpu: Double
    let bpmOffset: Int

    init(status: AgentLiveStatus, thread: T3ActiveThread? = nil, cpu: Double? = nil, bpmOffset: Int = 0) {
        self.status = status
        self.thread = thread
        self.cpu = cpu ?? status.totalCPUPercent
        self.bpmOffset = bpmOffset
    }

    var state: AgentState { thread == nil ? status.state : .running }

    private var family: (tag: String, color: String) {
        let process = status.agent.processName
        let identity = [thread?.model, thread?.provider, thread == nil ? process : nil]
            .compactMap { $0?.lowercased() }.joined(separator: " ")
        if identity.contains("hydrogen") { return ("HYD", "#00E5FF") }
        if identity.contains("claude") || identity.contains("anthropic") { return ("CLD", "#FB923C") }
        if identity == "sol" || identity.contains("-sol") { return ("SOL", "#10B981") }
        if identity.contains("codex") { return ("CDX", "#10B981") }
        if identity.contains("antigravity") { return ("AGY", "#A855F7") }
        if status.agent.isT3Code, thread == nil { return ("T3", "#A855F7") }
        let ascii = ProtocolSanitizer.truncateASCII(thread?.provider.uppercased() ?? process.uppercased(), maxChars: 8)
            .trimmingCharacters(in: .whitespaces)
        return (ascii.isEmpty ? "AGENT" : ascii, "#A855F7")
    }

    private var preferredColor: String {
        switch state {
        case .waiting, .error, .frozen: return state.defaultColorHex
        case .running, .idle: return family.color
        }
    }

    static func colors(for lanes: [Self]) -> [String] {
        let preferred = lanes.map(\.preferredColor)
        let reserved = Set(preferred)
        var used: Set<String> = []
        return zip(lanes, preferred).map { lane, primary in
            if used.insert(primary).inserted { return primary }
            let alternatives: [String]
            switch lane.state {
            case .waiting: alternatives = ["#FBBF24", "#D97706"]
            case .error: alternatives = ["#F87171", "#DC2626"]
            default: alternatives = ["#A855F7", "#EC4899", "#3B82F6", "#00E5FF", "#10B981", "#FB923C"]
            }
            return alternatives.first { !reserved.contains($0) && used.insert($0).inserted } ?? primary
        }
    }

    func lane(color: String) -> PulseLane {
        let effort = thread?.effort.flatMap { value -> String? in
            switch value {
            case "low", "minimal": return "L"
            case "medium": return "M"
            case "high": return "H"
            case "xhigh", "extra-high": return "XH"
            case "max": return "MAX"
            case "ultra": return "U"
            default: return value.first.map { String($0).uppercased() }
            }
        }
        let suffix = effort.map { "-\($0)" } ?? ""
        let tag = String(family.tag.prefix(max(1, 8 - suffix.count))) + suffix
        let cpuBoost = Int(min(max(cpu * 0.65, 0), 55))
        let amp: Double
        switch state {
        case .running: amp = 0.60 + cpu / 160.0
        case .waiting: amp = 0.72
        case .error: amp = 0.95
        case .idle: amp = 0.38
        case .frozen: amp = 0.2
        }
        return PulseLane(tag: tag, color: color, bpm: state.defaultBPM + cpuBoost + bpmOffset, amp: amp, state: state)
    }

    var message: String {
        let prefix: String
        switch state {
        case .running: prefix = "RUN"
        case .waiting: prefix = "WAIT"
        case .error: prefix = "ERR"
        case .idle: prefix = "IDLE"
        case .frozen: prefix = "FRZ"
        }
        if let thread {
            let model = thread.model ?? thread.provider
            let effort = thread.effort.map { " \($0)" } ?? ""
            let suffix = ProtocolSanitizer.truncateASCII(effort, maxChars: 8)
            return "\(prefix): " + ProtocolSanitizer.truncateASCII(model, maxChars: 28 - prefix.count - 2 - suffix.count) + suffix
        }
        let process = ProtocolSanitizer.truncateASCII(status.agent.processName, maxChars: 28)
            .trimmingCharacters(in: .whitespaces)
        return "\(prefix): \(process.isEmpty ? family.tag : process)"
    }
}
