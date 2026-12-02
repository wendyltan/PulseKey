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
    public private(set) var latestPulse: PulseMessage
    public private(set) var frozenTargets: [FrozenTarget] = []
    public private(set) var activeGate: ActiveGateSession?
    public private(set) var lastEventNote: String?
    public private(set) var authError: String?

    private let coordinator: PulseKeyCoordinator
    private let exclusionPolicy = ExclusionPolicy()

    public init(coordinator: PulseKeyCoordinator = PulseKeyCoordinator()) {
        self.coordinator = coordinator
        self.preferences = coordinator.currentPreferences()
        self.latestPulse = coordinator.snapshot().latestPulse

        coordinator.onSnapshotChanged = { [weak self] snap in
            Task { @MainActor [weak self] in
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
        self.latestPulse = snap.latestPulse
        self.frozenTargets = snap.frozenTargets
        self.activeGate = snap.activeGate
        self.lastEventNote = snap.lastEventNote
    }

    // MARK: - Agents (Opt-In Only)

    public func enrollProcess(_ sample: ProcessSample) {
        coordinator.updatePreferences { prefs in
            guard !prefs.enrolledAgents.contains(where: {
                $0.processName.caseInsensitiveCompare(sample.name) == .orderedSame &&
                $0.bundleIdentifier == sample.bundleIdentifier
            }) else { return }

            prefs.enrolledAgents.append(
                EnrolledAgent(
                    displayName: sample.name,
                    processName: sample.name,
                    bundleIdentifier: sample.bundleIdentifier,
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

    public func updateHoldDurationMs(_ ms: Int) {
        coordinator.updateHardwarePreferences { $0.holdDurationMs = ms }
    }

    public func triggerFocusJump() {
        _ = coordinator.triggerFocusJump()
    }

    public func triggerPeakTest() {
        coordinator.triggerPeakTelemetryTest()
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

    public func selectableProcessSamples(searchText: String) -> [ProcessSample] {
        let enrolledNames = Set(preferences.enrolledAgents.map { $0.processName.lowercased() })
        let userExcludedNames = Set(preferences.userExclusions.map { $0.processName.lowercased() })
        let policy = ExclusionPolicy(userExclusions: preferences.userExclusions)

        // Deduplicate by process name + bundleID, prioritizing GUI apps and higher CPU.
        var bestByKey: [String: ProcessSample] = [:]
        for sample in liveSamples {
            if policy.isSystemProtected(sample) { continue }
            if userExcludedNames.contains(sample.name.lowercased()) { continue }
            if enrolledNames.contains(sample.name.lowercased()) { continue }

            let key = "\(sample.name.lowercased())|\(sample.bundleIdentifier ?? "")"
            if let existing = bestByKey[key] {
                if (sample.isGUIApp && !existing.isGUIApp) || sample.cpuPercent > existing.cpuPercent {
                    bestByKey[key] = sample
                }
            } else {
                bestByKey[key] = sample
            }
        }

        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return bestByKey.values
            .filter { needle.isEmpty || $0.name.lowercased().contains(needle) || ($0.bundleIdentifier?.lowercased().contains(needle) ?? false) }
            .sorted { lhs, rhs in
                if lhs.isGUIApp != rhs.isGUIApp { return lhs.isGUIApp && !rhs.isGUIApp }
                if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    public var systemProtectedNames: [String] {
        ExclusionPolicy.systemProtectedProcessNames
    }

    public func isSystemProtected(_ sample: ProcessSample) -> Bool {
        exclusionPolicy.isSystemProtected(sample)
    }
}
