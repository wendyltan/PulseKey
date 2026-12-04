import Foundation

/// High-level hardware connection status presented in the UI.
public enum HardwareConnectionStatus: String, Sendable, Equatable {
    case offline
    case connected
    case frozen
    case gatePending

    public var badgeLabel: String {
        switch self {
        case .offline: return "Offline"
        case .connected: return "Connected"
        case .frozen: return "Frozen"
        case .gatePending: return "Gate"
        }
    }
}

/// Snapshot of a running macOS process or application returned by OS-level inspection.
public struct ProcessSample: Identifiable, Hashable, Sendable {
    public let pid: Int32
    public let pgid: Int32
    public let ppid: Int32
    public let name: String
    public let bundleIdentifier: String?
    public let executablePath: String?
    public let cpuPercent: Double
    public let isStopped: Bool
    public let isGUIApp: Bool

    public var id: Int32 { pid }

    public init(
        pid: Int32,
        pgid: Int32,
        ppid: Int32,
        name: String,
        bundleIdentifier: String? = nil,
        executablePath: String? = nil,
        cpuPercent: Double = 0,
        isStopped: Bool = false,
        isGUIApp: Bool = false
    ) {
        self.pid = pid
        self.pgid = pgid
        self.ppid = ppid
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.executablePath = executablePath
        self.cpuPercent = cpuPercent
        self.isStopped = isStopped
        self.isGUIApp = isGUIApp
    }
}

/// User-enrolled agent/process rule. First-launch default list is strictly empty `[]`.
public struct EnrolledAgent: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var displayName: String
    public var processName: String
    public var bundleIdentifier: String?
    public var isEnabled: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        displayName: String,
        processName: String,
        bundleIdentifier: String? = nil,
        isEnabled: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.processName = processName
        self.bundleIdentifier = bundleIdentifier
        self.isEnabled = isEnabled
        self.createdAt = createdAt
    }

    var hasBundleIdentifier: Bool { bundleIdentifier?.isEmpty == false }

    var isAntigravity: Bool {
        bundleIdentifier?.lowercased().contains("antigravity") == true ||
            Self.cleanTelemetryName(processName).caseInsensitiveCompare("Antigravity") == .orderedSame
    }

    var isCodexDesktop: Bool {
        guard !isT3Code else { return false }
        if hasBundleIdentifier { return bundleIdentifier?.lowercased() == "com.openai.codex" }
        return ["chatgpt", "codex desktop"].contains(Self.cleanTelemetryName(processName).lowercased())
    }

    var isCodexCLI: Bool {
        guard !isT3Code && !hasBundleIdentifier else { return false }
        return ["codex", "codex-cli"].contains(Self.cleanTelemetryName(processName).lowercased())
    }

    public func matches(_ sample: ProcessSample) -> Bool {
        if hasBundleIdentifier {
            return sample.isGUIApp && sample.bundleIdentifier == bundleIdentifier
        }
        return processName.caseInsensitiveCompare(sample.name) == .orderedSame
    }
}

/// Live evaluated telemetry for one enrolled agent.
public struct AgentLiveStatus: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let agent: EnrolledAgent
    public let matchingPIDs: [Int32]
    public let matchingPGIDs: [Int32]
    public let totalCPUPercent: Double
    public let state: AgentState
    public let statusDetail: String
    public let lastActivityAt: Date
    let activeProcessName: String?
    var activeWorkers: [ProcessSample] = []
    var runStartedAt: Date?
    var antigravitySessions: [AntigravitySession] = []
    var codexThreads: [CodexDesktopThread] = []

    public var primaryPID: Int32? { matchingPIDs.first }

    public init(
        agent: EnrolledAgent,
        matchingPIDs: [Int32],
        matchingPGIDs: [Int32],
        totalCPUPercent: Double,
        state: AgentState,
        statusDetail: String,
        lastActivityAt: Date = Date(),
        activeProcessName: String? = nil
    ) {
        self.id = agent.id
        self.agent = agent
        self.matchingPIDs = matchingPIDs
        self.matchingPGIDs = matchingPGIDs
        self.totalCPUPercent = totalCPUPercent
        self.state = state
        self.statusDetail = statusDetail
        self.lastActivityAt = lastActivityAt
        self.activeProcessName = activeProcessName
    }
}

/// Persisted exclusion entry defined by the user.
public struct UserExclusionEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var processName: String
    public var bundleIdentifier: String?

    public init(id: UUID = UUID(), processName: String, bundleIdentifier: String? = nil) {
        self.id = id
        self.processName = processName
        self.bundleIdentifier = bundleIdentifier
    }
}

/// Heartbeat sound preset for optional Mac audio feedback.
public enum HeartbeatSoundPreset: String, CaseIterable, Codable, Equatable, Sendable {
    case icuBeep
}

/// Hardware configuration and host-local heartbeat audio preferences.
public struct HardwareConfig: Codable, Equatable, Sendable {
    public static let defaultWelcomeMessage = "Hello Wendy, Welcome back"

    public var brightness: Int
    public var rgbEnabled: Bool
    public var holdDurationMs: Int
    public var preferredPortPath: String?
    public var boundDeviceMAC: String?
    public var audioBeepEnabled: Bool
    // Legacy preferences may contain "retroClick". Always use and persist the single supported tone.
    public let audioPreset: HeartbeatSoundPreset = .icuBeep
    public var welcomeMessage: String {
        didSet {
            welcomeMessage = ProtocolSanitizer.truncateASCII(welcomeMessage, maxChars: 48)
        }
    }

    public init(
        brightness: Int = 80,
        rgbEnabled: Bool = true,
        holdDurationMs: Int = 1000,
        preferredPortPath: String? = nil,
        boundDeviceMAC: String? = nil,
        audioBeepEnabled: Bool = false,
        welcomeMessage: String = Self.defaultWelcomeMessage
    ) {
        self.brightness = min(max(brightness, 10), 100)
        self.rgbEnabled = rgbEnabled
        self.holdDurationMs = min(max(holdDurationMs, 500), 2500)
        self.preferredPortPath = preferredPortPath
        self.boundDeviceMAC = boundDeviceMAC
        self.audioBeepEnabled = audioBeepEnabled
        self.welcomeMessage = ProtocolSanitizer.truncateASCII(welcomeMessage, maxChars: 48)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        brightness = try values.decode(Int.self, forKey: .brightness)
        rgbEnabled = try values.decode(Bool.self, forKey: .rgbEnabled)
        holdDurationMs = try values.decode(Int.self, forKey: .holdDurationMs)
        preferredPortPath = try values.decodeIfPresent(String.self, forKey: .preferredPortPath)
        boundDeviceMAC = try values.decodeIfPresent(String.self, forKey: .boundDeviceMAC)
        audioBeepEnabled = try values.decodeIfPresent(Bool.self, forKey: .audioBeepEnabled) ?? false
        let welcome = try values.decodeIfPresent(String.self, forKey: .welcomeMessage) ?? Self.defaultWelcomeMessage
        welcomeMessage = ProtocolSanitizer.truncateASCII(welcome, maxChars: 48)
    }
}

/// Complete user configuration persisted locally. Defaults satisfy Opt-In by default.
public struct PulseKeyPreferences: Codable, Equatable, Sendable {
    public var enrolledAgents: [EnrolledAgent]
    public var userExclusions: [UserExclusionEntry]
    public var unplugSoftFreezeEnabled: Bool
    public var gateGuardEnabled: Bool
    public var enabledPresetRuleIDs: Set<PresetRuleID>
    public var customRules: [CustomRegexRule]
    public var hardware: HardwareConfig

    public static let `default` = PulseKeyPreferences(
        enrolledAgents: [], // MUST be empty on first launch (Opt-In by default)
        userExclusions: [],
        unplugSoftFreezeEnabled: true,
        gateGuardEnabled: true,
        enabledPresetRuleIDs: Set(PresetRuleID.allCases),
        customRules: [],
        hardware: HardwareConfig()
    )

    public init(
        enrolledAgents: [EnrolledAgent] = [],
        userExclusions: [UserExclusionEntry] = [],
        unplugSoftFreezeEnabled: Bool = true,
        gateGuardEnabled: Bool = true,
        enabledPresetRuleIDs: Set<PresetRuleID> = Set(PresetRuleID.allCases),
        customRules: [CustomRegexRule] = [],
        hardware: HardwareConfig = HardwareConfig()
    ) {
        self.enrolledAgents = enrolledAgents
        self.userExclusions = userExclusions
        self.unplugSoftFreezeEnabled = unplugSoftFreezeEnabled
        self.gateGuardEnabled = gateGuardEnabled
        self.enabledPresetRuleIDs = enabledPresetRuleIDs
        self.customRules = customRules
        self.hardware = hardware
    }
}
