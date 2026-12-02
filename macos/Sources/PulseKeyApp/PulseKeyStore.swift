import AppKit
import Foundation
import LocalAuthentication
import Observation
import PulseKeyCore

@MainActor
@Observable
public final class PulseKeyStore {
    public private(set) var preferences: PulseKeyPreferences
    public private(set) var connectionStatus: HardwareConnectionStatus = .offline
    public private(set) var connectedPortPath: String?
    public private(set) var deviceMAC: String?
    public private(set) var firmwareVersion: String?
    public private(set) var boardFPS: Int?
    public private(set) var availablePorts: [SerialPortDescriptor] = []
    public private(set) var liveSamples: [ProcessSample] = []
    public private(set) var agentStatuses: [AgentLiveStatus] = []
    public private(set) var liveConsoleCards: [LiveConsoleCard] = []
    public private(set) var latestPulse: PulseMessage
    public private(set) var laneAgentIDs: [UUID] = []
    public private(set) var frozenTargets: [FrozenTarget] = []
    public private(set) var activeGate: ActiveGateSession?
    public private(set) var lastEventNote: String?
    public private(set) var authError: String?

    @ObservationIgnored private var isConsoleVisible = false
    @ObservationIgnored private var heartbeatPreview: NSSound?
    private let coordinator: PulseKeyCoordinator
    private let exclusionPolicy = ExclusionPolicy()

    public init(coordinator: PulseKeyCoordinator = PulseKeyCoordinator()) {
        self.coordinator = coordinator
        self.preferences = coordinator.currentPreferences()
        self.latestPulse = coordinator.snapshot().latestPulse

        coordinator.onSnapshotChanged = { [weak self] snap in
            DispatchQueue.main.async { [weak self] in
                self?.apply(snap)
            }
        }
        coordinator.start(startSocketServer: true)
    }

    private func apply(_ snap: CoordinatorSnapshot) {
        self.preferences = coordinator.currentPreferences()
        self.connectionStatus = snap.connectionStatus
        self.connectedPortPath = snap.connectedPortPath
        self.deviceMAC = snap.deviceMAC
        self.firmwareVersion = snap.firmwareVersion
        self.boardFPS = snap.boardFPS
        self.availablePorts = snap.availablePorts
        self.liveSamples = snap.liveSamples
        self.agentStatuses = snap.agentStatuses
        if isConsoleVisible && liveConsoleCards != snap.liveConsoleCards {
            liveConsoleCards = snap.liveConsoleCards
        }
        self.latestPulse = snap.latestPulse
        self.laneAgentIDs = snap.laneAgentIDs
        self.frozenTargets = snap.frozenTargets
        self.activeGate = snap.activeGate
        self.lastEventNote = snap.lastEventNote
    }

    // MARK: - Agents (Opt-In Only)

    public func enrollProcess(_ sample: ProcessSample) {
        coordinator.updatePreferences { prefs in
            let bundleID = sample.bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 }
            guard !prefs.enrolledAgents.contains(where: { agent in
                if let bundleID { return agent.bundleIdentifier == bundleID }
                return agent.bundleIdentifier?.isEmpty != false && agent.matches(sample)
            }) else { return }

            prefs.enrolledAgents.append(
                EnrolledAgent(
                    displayName: sample.name,
                    processName: sample.name,
                    bundleIdentifier: bundleID,
                    isEnabled: true
                )
            )
        }
    }

    public func toggleAgent(_ id: UUID, enabled: Bool) {
        coordinator.updatePreferences { prefs in
            if let idx = prefs.enrolledAgents.firstIndex(where: { $0.id == id }) {
                prefs.enrolledAgents[idx].isEnabled = enabled
            }
        }
    }

    public func removeAgent(_ id: UUID) {
        coordinator.updatePreferences { prefs in
            prefs.enrolledAgents.removeAll { $0.id == id }
        }
    }

    public func moveAgentToExclusions(_ agent: EnrolledAgent) {
        coordinator.updatePreferences { prefs in
            prefs.enrolledAgents.removeAll { $0.id == agent.id }
            let exists = prefs.userExclusions.contains {
                $0.processName.caseInsensitiveCompare(agent.processName) == .orderedSame &&
                $0.bundleIdentifier == agent.bundleIdentifier
            }
            if !exists {
                prefs.userExclusions.append(
                    UserExclusionEntry(
                        processName: agent.processName,
                        bundleIdentifier: agent.bundleIdentifier
                    )
                )
            }
        }
    }

    // MARK: - Guard & Exclusions

    public func setUnplugSoftFreeze(_ enabled: Bool) {
        coordinator.updatePreferences { $0.unplugSoftFreezeEnabled = enabled }
    }

    public func setGateGuardEnabled(_ enabled: Bool) {
        coordinator.updatePreferences { $0.gateGuardEnabled = enabled }
    }

    public func togglePresetRule(_ id: PresetRuleID, enabled: Bool) {
        coordinator.updatePreferences { prefs in
            if enabled {
                prefs.enabledPresetRuleIDs.insert(id)
            } else {
                prefs.enabledPresetRuleIDs.remove(id)
            }
        }
    }

    public func addCustomRule(name: String, pattern: String) -> String? {
        if let err = HighRiskRuleEngine.validateRegex(pattern) {
            return err.localizedDescription
        }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let rule = CustomRegexRule(
            name: cleanName.isEmpty ? "Custom Rule" : cleanName,
            pattern: pattern.trimmingCharacters(in: .whitespacesAndNewlines),
            isEnabled: true
        )
        coordinator.updatePreferences { $0.customRules.append(rule) }
        return nil
    }

    public func toggleCustomRule(_ id: UUID, enabled: Bool) {
        coordinator.updatePreferences { prefs in
            if let idx = prefs.customRules.firstIndex(where: { $0.id == id }) {
                prefs.customRules[idx].isEnabled = enabled
            }
        }
    }

    public func removeCustomRule(_ id: UUID) {
        coordinator.updatePreferences { prefs in
            prefs.customRules.removeAll { $0.id == id }
        }
    }

    public func addUserExclusion(processName: String) {
        let trimmed = processName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        coordinator.updatePreferences { prefs in
            guard !prefs.userExclusions.contains(where: {
                $0.processName.caseInsensitiveCompare(trimmed) == .orderedSame
            }) else { return }
            prefs.userExclusions.append(UserExclusionEntry(processName: trimmed))
        }
    }

    public func removeUserExclusion(_ id: UUID) {
        coordinator.updatePreferences { prefs in
            prefs.userExclusions.removeAll { $0.id == id }
        }
    }

    // MARK: - Hardware & Actions

    public func refreshPorts() {
        coordinator.refreshPortsAndAutoConnect(clearManualSuppression: true)
    }

    public func connectPort(_ path: String) {
        coordinator.connect(to: path)
    }

    public func disconnectPort() {
        coordinator.disconnectManually()
    }

    public func updateBrightness(_ value: Int) {
        coordinator.updateHardwarePreferences { $0.brightness = value }
    }

    public func updateRGBEnabled(_ enabled: Bool) {
        coordinator.updateHardwarePreferences { $0.rgbEnabled = enabled }
    }

    public func updateAudioBeepEnabled(_ enabled: Bool) {
        coordinator.updateHardwarePreferences { $0.audioBeepEnabled = enabled }
    }

    func updateHeartbeatSoundPreset(_ preset: HeartbeatSoundPreset) {
        coordinator.updateHardwarePreferences { $0.audioPreset = preset }
    }

    func previewHeartbeatSound() {
        heartbeatPreview?.stop()
        let preset = coordinator.currentPreferences().hardware.audioPreset
        heartbeatPreview = NSSound(data: Self.heartbeatPreviewWAV(for: preset))
        heartbeatPreview?.play()
    }

    // A one-shot PCM preview works independently of the heartbeat timer and USB.
    static func heartbeatPreviewWAV(for preset: HeartbeatSoundPreset) -> Data {
        let retro = preset == .retroClick
        let sampleRate: UInt32 = 48_000
        let duration = retro ? 0.014 : 0.020
        let frameCount = Int(Double(sampleRate) * duration)
        let pcmSize = UInt32(frameCount * MemoryLayout<Int16>.size)
        var wav = Data("RIFF".utf8)

        func appendLE<Integer: FixedWidthInteger>(_ value: Integer) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { wav.append(contentsOf: $0) }
        }

        appendLE(36 + pcmSize)
        wav.append(contentsOf: "WAVEfmt ".utf8)
        appendLE(UInt32(16))         // PCM format chunk size
        appendLE(UInt16(1))          // PCM
        appendLE(UInt16(1))          // Mono
        appendLE(sampleRate)
        appendLE(sampleRate * 2)     // Bytes per second
        appendLE(UInt16(2))          // Bytes per frame
        appendLE(UInt16(16))         // Bits per sample
        wav.append(contentsOf: "data".utf8)
        appendLE(pcmSize)

        let attack = retro ? 0.0005 : 0.0015
        for frame in 0..<frameCount {
            let time = Double(frame) / Double(sampleRate)
            let rise = min(time / attack, 1)
            let decay = max(time - attack, 0) / (Double(frameCount - 1) / Double(sampleRate) - attack)
            let envelope = (0.5 - 0.5 * cos(.pi * rise)) * pow(0.5 + 0.5 * cos(.pi * decay), 2)
            let phase = 2 * Double.pi * time
            let tone = retro
                ? exp(-time * 240) * (0.65 * sin(phase * 920) + 0.35 * sin(phase * 2_360))
                : sin(phase * 1_560) + 0.06 * sin(phase * 3_120)
            appendLE(Int16((0.10 * envelope * tone * Double(Int16.max)).rounded()))
        }
        return wav
    }

    public func updateHoldDurationMs(_ ms: Int) {
        coordinator.updateHardwarePreferences { $0.holdDurationMs = ms }
    }

    public func triggerFocusJump(agentID: UUID? = nil) {
        _ = coordinator.triggerFocusJump(agentID: agentID)
    }

    public func triggerPeakTest() {
        coordinator.triggerPeakTelemetryTest()
    }

    public func triggerDualLaneTest() {
        coordinator.triggerDualLaneTest()
    }

    public func triggerGateSelfTest() {
        coordinator.triggerHighRiskGateSelfTest()
    }

    public func resolveActiveGateLocally(_ decision: GateDecision) {
        coordinator.resolveActiveGateLocally(decision: decision)
    }

    /// Touch ID / system password emergency unfreeze fallback.
    public func requestEmergencyUnfreezeWithAuth() {
        authError = nil
        let context = LAContext()
        var policyError: NSError?

        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) {
            context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "解除 PulseKey 冻结进程"
            ) { [weak self] success, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if success {
                        _ = self.coordinator.emergencyUnfreeze()
                    } else if let error {
                        self.authError = error.localizedDescription
                    }
                }
            }
        } else {
            // Fallback for headless / CI environments without local auth session.
            _ = coordinator.emergencyUnfreeze()
        }
    }

    public func appIcon(for agent: EnrolledAgent) -> NSImage? {
        if let bundleID = agent.bundleIdentifier,
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           let icon = app.icon {
            return icon
        }
        if let status = agentStatuses.first(where: { $0.id == agent.id }),
           let pid = status.primaryPID,
           let app = NSRunningApplication(processIdentifier: pid),
           let icon = app.icon {
            return icon
        }
        return nil
    }

    public func selectableProcessSamples(
        searchText: String,
        includeHelpers: Bool = false
    ) -> [ProcessSample] {
        ProcessPickerFilter.filterSelectable(
            samples: liveSamples,
            enrolledAgents: preferences.enrolledAgents,
            userExclusions: preferences.userExclusions,
            searchText: searchText,
            includeHelpers: includeHelpers
        )
    }

    func setConsoleVisible(_ isVisible: Bool, on surface: LiveConsoleSurface) {
        isConsoleVisible = coordinator.setLiveConsoleVisible(isVisible, on: surface)
        if !isConsoleVisible && !liveConsoleCards.isEmpty { liveConsoleCards.removeAll() }
    }

    func setProcessPickerVisible(_ isVisible: Bool) {
        coordinator.setProcessPickerVisible(isVisible)
    }

    public func treeCPUPercent(for sample: ProcessSample) -> Double {
        let policy = ExclusionPolicy(userExclusions: preferences.userExclusions)
        return ProcessRadar.aggregatedCPUPercent(
            for: sample,
            in: liveSamples,
            exclusionPolicy: policy
        )
    }

    public var systemProtectedNames: [String] {
        ExclusionPolicy.systemProtectedProcessNames
    }

    public func isSystemProtected(_ sample: ProcessSample) -> Bool {
        exclusionPolicy.isSystemProtected(sample)
    }
}
