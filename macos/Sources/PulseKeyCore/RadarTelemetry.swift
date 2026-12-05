import Foundation

extension EnrolledAgent {
    var telemetryName: String { Self.cleanTelemetryName(displayName) }

    func telemetryProcessName(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.hasPrefix("language_server") || lower.hasPrefix("languageserver") {
            return isAntigravity ? "Antigravity" : telemetryName
        }
        return Self.cleanTelemetryName(name)
    }

    static func cleanTelemetryName(_ name: String) -> String {
        for suffix in [" (Beta)", " (Preview)", " (Canary)", " (Nightly)"] {
            if let range = name.range(of: suffix, options: [.anchored, .backwards, .caseInsensitive]) {
                return String(name[..<range.lowerBound])
            }
        }
        return name
    }
}

struct RadarTelemetry {
    let pulse: PulseMessage
    let laneAgentIDs: [UUID]
    let laneModelLabels: [String?]

    init(_ pulse: PulseMessage, laneAgentIDs: [UUID] = [], laneModelLabels: [String?] = []) {
        self.pulse = pulse
        self.laneAgentIDs = laneAgentIDs
        self.laneModelLabels = laneModelLabels
    }
}

struct LaneCandidate {
    let status: AgentLiveStatus
    let thread: T3ActiveThread?
    let session: AntigravitySession?
    let codexThread: CodexDesktopThread?
    let bpmOffset: Int

    init(
        status: AgentLiveStatus, thread: T3ActiveThread? = nil, session: AntigravitySession? = nil,
        codexThread: CodexDesktopThread? = nil, bpmOffset: Int = 0
    ) {
        self.status = status
        self.thread = thread
        self.session = session
        self.codexThread = codexThread
        self.bpmOffset = bpmOffset
    }

    var state: AgentState { session?.state ?? (thread == nil ? status.state : .running) }
    var cpu: Double { status.totalCPUPercent }

    private var model: String? { thread?.model ?? codexThread?.model }
    private var provider: String? { thread?.provider ?? (codexThread == nil ? nil : "codex") }

    private var family: (tag: String, color: String) {
        if thread == nil && status.agent.isAntigravity { return ("AGY", "#A855F7") }
        let process = EnrolledAgent.cleanTelemetryName(status.agent.processName)
        let identity = [model, provider, provider == nil ? process : nil]
            .compactMap { $0?.lowercased() }.joined(separator: " ")
        if identity.contains("hydrogen") { return ("HYD", "#00E5FF") }
        if identity.contains("claude") || identity.contains("anthropic") { return ("CLD", "#FB923C") }
        if identity == "sol" || identity.contains("-sol") { return ("SOL", "#10B981") }
        if codexThread != nil || identity.contains("codex") { return ("CDX", "#10B981") }
        if identity.contains("antigravity") { return ("AGY", "#A855F7") }
        if status.agent.isT3Code, thread == nil { return ("T3", "#A855F7") }
        let ascii = ProtocolSanitizer.truncateASCII(provider?.uppercased() ?? process.uppercased(), maxChars: 8)
            .trimmingCharacters(in: .whitespaces)
        return (ascii.isEmpty ? "AGENT" : ascii, "#A855F7")
    }

    var preferredColor: String {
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

    var tag: String {
        let effort = (thread?.effort ?? codexThread?.effort).flatMap { value -> String? in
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
        return String(family.tag.prefix(max(1, 8 - suffix.count))) + suffix
    }

    func lane(color: String) -> PulseLane {
        let cpuBoost = state == .idle ? 0 : Int(min(max(cpu * 0.65, 0), 55))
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

    var modelLabel: String? {
        guard var label = model?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        for suffix in ["-hydrogen", "-sol"] where label.lowercased().hasSuffix(suffix) {
            label.removeLast(suffix.count)
        }
        let cleaned = ProtocolSanitizer.truncateASCII(label, maxChars: label.unicodeScalars.count)
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? nil : cleaned
    }

    var message: String {
        let label: String
        switch state {
        case .running: label = "RUN"
        case .waiting: label = "WAIT"
        case .error: label = "ERR"
        case .idle: label = "IDLE"
        case .frozen: label = "FRZ"
        }
        let prefix = "\(label): "
        if let provider {
            return "\(prefix)\(tag) \(modelLabel ?? provider)"
        }
        if session != nil {
            return "\(prefix)AGY \(status.antigravitySessions.count)"
        }
        let cpuSuffix = state == .running || state == .waiting
            ? String(format: " %.1f%%", locale: Locale(identifier: "en_US_POSIX"), cpu) : ""
        let name = state == .running || state == .waiting
            ? status.agent.telemetryProcessName(status.activeProcessName ?? status.agent.processName)
            : status.agent.telemetryName
        let budget = PulseKeyProtocol.maxPulseMessageBytes - prefix.count - cpuSuffix.count
        let process = ProtocolSanitizer.truncateASCII(name, maxChars: budget)
            .trimmingCharacters(in: .whitespaces)
        return "\(prefix)\(process.isEmpty ? family.tag : process)\(cpuSuffix)"
    }
}
