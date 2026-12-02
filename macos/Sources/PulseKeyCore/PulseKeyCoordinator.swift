import Foundation

public struct ActiveGateSession: Equatable, Sendable {
    public let id: String
    public let agent: String
    public let ruleID: String
    public let ruleName: String
    public let command: String
    public let startedAt: Date
    public let timeoutMs: Int
}

public protocol GateWaiterHandle: AnyObject, Sendable {
    func complete(with response: GateBridgeResponse)
}

private final class PendingGateEntry: @unchecked Sendable {
    let session: ActiveGateSession
    let timeoutTask: DispatchWorkItem
    let completion: @Sendable (GateBridgeResponse) -> Void
    private var completed = false
    private let lock = NSLock()

    init(
        session: ActiveGateSession,
        timeoutTask: DispatchWorkItem,
        completion: @escaping @Sendable (GateBridgeResponse) -> Void
    ) {
        self.session = session
        self.timeoutTask = timeoutTask
        self.completion = completion
    }

    func finishOnce(_ response: GateBridgeResponse) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !completed else { return false }
        completed = true
        timeoutTask.cancel()
        completion(response)
        return true
    }
}

public struct CoordinatorSnapshot: Sendable {
    public let connectionStatus: HardwareConnectionStatus
    public let connectedPortPath: String?
    public let deviceMAC: String?
    public let firmwareVersion: String?
    public let boardFPS: Int?
    public let availablePorts: [SerialPortDescriptor]
    public let liveSamples: [ProcessSample]
    public let agentStatuses: [AgentLiveStatus]
    public let latestPulse: PulseMessage
    public let frozenTargets: [FrozenTarget]
    public let activeGate: ActiveGateSession?
    public let lastFocusResult: FocusJumpResult?
    public let lastEventNote: String?
}

/// Thread-safe core coordinator managing serial I/O, hotplug, radar, soft-freeze, focus jump, and gate socket.
public final class PulseKeyCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.pulsekey.coordinator", qos: .userInitiated)

    private let preferencesStore: PreferencesStore
    private let portDiscovery: SerialPortDiscovery
    private let connectionFactory: SerialConnectionFactory
    private let processSampler: ProcessSampler
    private let signalSender: SignalSender
    private let windowActivator: WindowActivator

    private let radar: ProcessRadar
    private let freezeController: FreezeController
    private let focusEngine: FocusJumpEngine

    private var preferences: PulseKeyPreferences
    private var connection: SerialConnection?
    private var hasCompletedHandshake = false
    private var wasConnectedForUnplugFreeze = false
    private var connectedPortPath: String?
    private var connectedMAC: String?
    private var connectedFirmware: String?
    private var boardFPS: Int?
    private var availablePorts: [SerialPortDescriptor] = []

    private var liveSamples: [ProcessSample] = []
    private var agentStatuses: [AgentLiveStatus] = []
    private var latestPulse: PulseMessage
    private var testPeakUntil: Date?
    private var pendingGate: PendingGateEntry?
    private var lastFocusResult: FocusJumpResult?
    private var lastEventNote: String?

    private var pulseTimer: DispatchSourceTimer?
    private var sampleTimer: DispatchSourceTimer?
    private var gateServer: GateSocketServer?
    private let socketPath: String

    public var onSnapshotChanged: (@Sendable (CoordinatorSnapshot) -> Void)?

    public init(
        preferencesStore: PreferencesStore = PreferencesStore(),
        portDiscovery: SerialPortDiscovery = FileSystemSerialPortDiscovery(),
        connectionFactory: SerialConnectionFactory = POSIXSerialConnectionFactory(),
        processSampler: ProcessSampler = MacOSProcessSampler(),
        signalSender: SignalSender = POSIXSignalSender(),
        windowActivator: WindowActivator = MacOSWindowActivator(),
        socketPath: String = GateSocketDefaults.defaultSocketPath
    ) {
        self.preferencesStore = preferencesStore
        self.portDiscovery = portDiscovery
        self.connectionFactory = connectionFactory
        self.processSampler = processSampler
        self.signalSender = signalSender
        self.windowActivator = windowActivator
        self.socketPath = socketPath

        self.radar = ProcessRadar()
        self.freezeController = FreezeController(signalSender: signalSender)
        self.focusEngine = FocusJumpEngine(activator: windowActivator)
        self.preferences = preferencesStore.load()
        self.latestPulse = self.radar.buildPulseMessage(
            statuses: [],
            isSystemFrozen: false,
            hasActiveGate: false
        )
    }

    deinit {
        stop()
    }

    public func currentPreferences() -> PulseKeyPreferences {
        lock.lock()
        defer { lock.unlock() }
        return preferences
    }

    public func updatePreferences(_ mutate: (inout PulseKeyPreferences) -> Void) {
        var sendConfig = false
        var newHardware = HardwareConfig()

        lock.lock()
        let oldHW = preferences.hardware
        mutate(&preferences)
        let snapshotPrefs = preferences
        if oldHW.brightness != snapshotPrefs.hardware.brightness ||
            oldHW.rgbEnabled != snapshotPrefs.hardware.rgbEnabled ||
            oldHW.holdDurationMs != snapshotPrefs.hardware.holdDurationMs {
            sendConfig = true
            newHardware = snapshotPrefs.hardware
        }
        lock.unlock()

        preferencesStore.save(snapshotPrefs)
        if sendConfig {
            sendHardwareConfig(newHardware)
        }
        refreshProcessesAndTelemetry()
    }

    public func start(startSocketServer: Bool = true) {
        refreshPortsAndAutoConnect()
        refreshProcessesAndTelemetry()

        if startSocketServer {
            let server = GateSocketServer(socketPath: socketPath) { [weak self] request, respond in
                guard let self else {
                    respond(GateBridgeResponse(id: request.id, outcome: .deny, reason: "Coordinator unavailable"))
                    return
                }
                self.handleGateSocketRequest(request, completion: respond)
            }
            do {
                try server.start()
                lock.lock()
                gateServer = server
                lock.unlock()
            } catch {
                setEventNote("Gate socket error: \(error)")
            }
        }

        // 15 Hz ECG telemetry + hotplug monitoring.
        let pTimer = DispatchSource.makeTimerSource(queue: queue)
        pTimer.schedule(deadline: .now() + .milliseconds(66), repeating: .milliseconds(66))
        pTimer.setEventHandler { [weak self] in
            self?.tickTelemetry()
        }
        pTimer.resume()

        // 1 Hz OS process sampling & port discovery.
        let sTimer = DispatchSource.makeTimerSource(queue: queue)
        sTimer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1))
        sTimer.setEventHandler { [weak self] in
            self?.refreshPortsAndAutoConnect()
            self?.refreshProcessesAndTelemetry()
        }
        sTimer.resume()

        lock.lock()
        pulseTimer = pTimer
        sampleTimer = sTimer
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        let pTimer = pulseTimer
        let sTimer = sampleTimer
        let server = gateServer
        let conn = connection
        pulseTimer = nil
        sampleTimer = nil
        gateServer = nil
        connection = nil
        lock.unlock()

        pTimer?.cancel()
        sTimer?.cancel()
        server?.stop()
        conn?.close()
    }

    public func snapshot() -> CoordinatorSnapshot {
        lock.lock()
        defer { lock.unlock() }

        let status: HardwareConnectionStatus
        if freezeController.isFrozen {
            status = .frozen
        } else if pendingGate != nil {
            status = .gatePending
        } else if connection?.isOpen == true {
            status = .connected
        } else {
            status = .offline
        }

        return CoordinatorSnapshot(
            connectionStatus: status,
            connectedPortPath: connectedPortPath,
            deviceMAC: connectedMAC,
            firmwareVersion: connectedFirmware,
            boardFPS: boardFPS,
            availablePorts: availablePorts,
            liveSamples: liveSamples,
            agentStatuses: agentStatuses,
            latestPulse: latestPulse,
            frozenTargets: freezeController.frozenTargets,
            activeGate: pendingGate?.session,
            lastFocusResult: lastFocusResult,
            lastEventNote: lastEventNote
        )
    }

    public func refreshPortsAndAutoConnect() {
        let ports = portDiscovery.availableUSBModemPorts()

        lock.lock()
        availablePorts = ports
        let currentlyOpen = connection?.isOpen == true
        let currentPath = connectedPortPath
        let preferredPath = preferences.hardware.preferredPortPath
        lock.unlock()

        if currentlyOpen, let currentPath, !ports.contains(where: { $0.path == currentPath }) {
            handleUnexpectedDisconnect()
            return
        }

        if !currentlyOpen, let target = selectPort(from: ports, preferredPath: preferredPath) {
            connect(to: target.path)
        } else {
            notifySnapshot()
        }
    }

    public func connect(to portPath: String) {
        lock.lock()
        let existing = connection
        connection = nil
        connectedPortPath = nil
        hasCompletedHandshake = false
        lock.unlock()
        existing?.close()

        let conn = connectionFactory.makeConnection(portPath: portPath)
        conn.onLineReceived = { [weak self] line in
            self?.handleSerialLine(line)
        }
        conn.onDisconnected = { [weak self] _ in
            self?.handleUnexpectedDisconnect()
        }

        do {
            try conn.open()
            lock.lock()
            connection = conn
            connectedPortPath = portPath
            preferences.hardware.preferredPortPath = portPath
            wasConnectedForUnplugFreeze = true
            lastEventNote = "Connected \(URL(fileURLWithPath: portPath).lastPathComponent)"
            let hwConfig = preferences.hardware
            lock.unlock()

            preferencesStore.save(currentPreferences())
            sendHardwareConfig(hwConfig)
            sendMessage(.ping(PingMessage()))
            notifySnapshot()
        } catch {
            lock.lock()
            lastEventNote = "Serial open failed: \(portPath)"
            lock.unlock()
            notifySnapshot()
        }
    }

    public func disconnectManually() {
        lock.lock()
        let conn = connection
        connection = nil
        connectedPortPath = nil
        hasCompletedHandshake = false
        wasConnectedForUnplugFreeze = false
        lastEventNote = "Disconnected"
        lock.unlock()

        conn?.close()
        notifySnapshot()
    }

    public func refreshProcessesAndTelemetry() {
        let samples = processSampler.sampleProcesses()
        let now = Date()

        lock.lock()
        let prefs = preferences
        let gate = pendingGate?.session
        let peakUntil = testPeakUntil
        liveSamples = samples
        let policy = ExclusionPolicy(userExclusions: prefs.userExclusions)
        let statuses = radar.evaluate(
            enrolledAgents: prefs.enrolledAgents,
            samples: samples,
            isSystemFrozen: freezeController.isFrozen,
            exclusionPolicy: policy,
            now: now
        )
        agentStatuses = statuses
        latestPulse = radar.buildPulseMessage(
            statuses: statuses,
            isSystemFrozen: freezeController.isFrozen,
            hasActiveGate: gate != nil,
            activeGateRule: gate?.ruleID,
            testPeakUntil: peakUntil,
            now: now
        )
        lock.unlock()

        notifySnapshot()
    }

    @discardableResult
    public func triggerFocusJump() -> FocusJumpResult? {
        lock.lock()
        let statuses = agentStatuses
        let samples = liveSamples
        lock.unlock()

        let result = focusEngine.jumpToTopPriority(statuses: statuses, samples: samples)
        lock.lock()
        lastFocusResult = result
        if let result {
            lastEventNote = "Focused \(result.agent.displayName)"
        }
        lock.unlock()
        notifySnapshot()
        return result
    }

    @discardableResult
    public func emergencyUnfreeze() -> FreezeTransitionResult {
        let result = freezeController.resumeAllFrozenTargets()
        lock.lock()
        lastEventNote = "Emergency unfreeze (\(result.affectedPGIDs.count) group(s))"
        lock.unlock()
        refreshProcessesAndTelemetry()
        return result
    }

    public func triggerPeakTelemetryTest(durationSeconds: TimeInterval = 4.0) {
        lock.lock()
        testPeakUntil = Date().addingTimeInterval(durationSeconds)
        lastEventNote = "Peak telemetry test active"
        lock.unlock()
        refreshProcessesAndTelemetry()
    }

    public func triggerHighRiskGateSelfTest() {
        let req = GateBridgeRequest(
            id: "selftest_\(Int.random(in: 100...999))",
            agent: "SelfTest",
            command: "git push --force origin main",
            timeoutMs: 12_000
        )
        handleGateSocketRequest(req) { [weak self] response in
            self?.setEventNote("Gate self-test: \(response.outcome.rawValue)")
            self?.notifySnapshot()
        }
    }

    public func resolveActiveGateLocally(decision: GateDecision) {
        lock.lock()
        let entry = pendingGate
        if entry != nil {
            pendingGate = nil
        }
        lock.unlock()

        guard let entry else { return }
        let outcome: GateBridgeOutcome
        switch decision {
        case .approve: outcome = .allow
        case .deny: outcome = .deny
        case .timeout: outcome = .timeout
        }
        let response = GateBridgeResponse(
            id: entry.session.id,
            outcome: outcome,
            ruleID: entry.session.ruleID,
            ruleName: entry.session.ruleName,
            reason: "Resolved locally (\(decision.rawValue))"
        )
        if entry.finishOnce(response) {
            sendMessage(.gateCancel(GateCancelMessage(id: entry.session.id, reason: decision.rawValue)))
        }
        refreshProcessesAndTelemetry()
    }

    // MARK: - Gate Bridge Evaluation

    public func handleGateSocketRequest(
        _ request: GateBridgeRequest,
        completion: @escaping @Sendable (GateBridgeResponse) -> Void
    ) {
        lock.lock()
        let prefs = preferences
        let isHardwareOnline = (connection?.isOpen == true)
        lock.unlock()

        guard prefs.gateGuardEnabled else {
            completion(
                GateBridgeResponse(
                    id: request.id,
                    outcome: .passthrough,
                    reason: "Gate guard disabled"
                )
            )
            return
        }

        let ruleEngine = HighRiskRuleEngine(
            enabledPresets: prefs.enabledPresetRuleIDs,
            customRules: prefs.customRules
        )

        guard let match = ruleEngine.evaluate(command: request.command) else {
            completion(
                GateBridgeResponse(
                    id: request.id,
                    outcome: .passthrough,
                    reason: "No high-risk rule matched"
                )
            )
            return
        }

        guard isHardwareOnline else {
            setEventNote("Gate blocked (offline): \(match.ruleID)")
            notifySnapshot()
            completion(
                GateBridgeResponse(
                    id: request.id,
                    outcome: .hardwareOffline,
                    ruleID: match.ruleID,
                    ruleName: match.ruleName,
                    reason: "High-risk command matched '\(match.ruleID)' while PulseKey is offline"
                )
            )
            return
        }

        // Cancel any superseded pending gate.
        lock.lock()
        let oldPending = pendingGate
        pendingGate = nil
        lock.unlock()
        if let oldPending {
            let superseded = GateBridgeResponse(
                id: oldPending.session.id,
                outcome: .deny,
                ruleID: oldPending.session.ruleID,
                ruleName: oldPending.session.ruleName,
                reason: "Superseded by newer gate request"
            )
            _ = oldPending.finishOnce(superseded)
        }

        let session = ActiveGateSession(
            id: request.id,
            agent: request.agent,
            ruleID: match.ruleID,
            ruleName: match.ruleName,
            command: request.command,
            startedAt: Date(),
            timeoutMs: max(3000, request.timeoutMs)
        )

        let timeoutWork = DispatchWorkItem { [weak self] in
            self?.handleGateTimeout(id: session.id)
        }

        let entry = PendingGateEntry(
            session: session,
            timeoutTask: timeoutWork,
            completion: completion
        )

        lock.lock()
        pendingGate = entry
        lastEventNote = "Awaiting physical hold: \(match.ruleID)"
        lock.unlock()

        let gateMsg = GateMessage(
            id: session.id,
            agent: session.agent,
            rule: session.ruleID,
            cmd: session.command,
            timeoutMs: session.timeoutMs
        )
        sendMessage(.gate(gateMsg))
        queue.asyncAfter(deadline: .now() + .milliseconds(session.timeoutMs), execute: timeoutWork)
        refreshProcessesAndTelemetry()
    }

    // MARK: - Internal Serial Handlers

    public func handleSerialLine(_ line: String) {
        guard let message = try? ProtocolCodec.decodeDeviceLine(line) else {
            return
        }

        switch message {
        case .hello(let hello):
            lock.lock()
            hasCompletedHandshake = true
            connectedMAC = hello.mac
            connectedFirmware = hello.fw
            if preferences.hardware.boundDeviceMAC == nil || preferences.hardware.boundDeviceMAC?.isEmpty == true {
                preferences.hardware.boundDeviceMAC = hello.mac
            }
            let boundMAC = preferences.hardware.boundDeviceMAC
            let prefsSnapshot = preferences
            lock.unlock()

            preferencesStore.save(prefsSnapshot)
            sendHardwareConfig(prefsSnapshot.hardware)
            if let resumed = freezeController.resumeOnVerifiedReconnect(incomingMAC: hello.mac, boundMAC: boundMAC) {
                setEventNote("Verified \(hello.mac); resumed \(resumed.affectedPGIDs.count) group(s)")
            } else {
                setEventNote("Handshake ok (\(hello.fw))")
            }
            refreshProcessesAndTelemetry()

        case .button(let btn):
            if btn.action.lowercased() == "focus" {
                _ = triggerFocusJump()
            }

        case .gateResponse(let resp):
            lock.lock()
            let entry = pendingGate
            if entry?.session.id == resp.id {
                pendingGate = nil
            }
            lock.unlock()

            guard let entry, entry.session.id == resp.id else { return }
            let outcome: GateBridgeOutcome
            switch resp.decision {
            case .approve: outcome = .allow
            case .deny: outcome = .deny
            case .timeout: outcome = .timeout
            }
            let bridgeResponse = GateBridgeResponse(
                id: resp.id,
                outcome: outcome,
                ruleID: entry.session.ruleID,
                ruleName: entry.session.ruleName,
                reason: "Hardware decision: \(resp.decision.rawValue) (\(resp.hold_ms)ms)"
            )
            _ = entry.finishOnce(bridgeResponse)
            setEventNote("Gate \(resp.decision.rawValue): \(entry.session.ruleID)")
            refreshProcessesAndTelemetry()

        case .pong(let pong):
            lock.lock()
            boardFPS = pong.fps
            lock.unlock()
            notifySnapshot()

        case .unknown:
            break
        }
    }

    private func handleGateTimeout(id: String) {
        lock.lock()
        let entry = pendingGate
        if entry?.session.id == id {
            pendingGate = nil
        }
        lock.unlock()

        guard let entry, entry.session.id == id else { return }
        let response = GateBridgeResponse(
            id: id,
            outcome: .timeout,
            ruleID: entry.session.ruleID,
            ruleName: entry.session.ruleName,
            reason: "Physical gate confirmation timed out"
        )
        if entry.finishOnce(response) {
            sendMessage(.gateCancel(GateCancelMessage(id: id, reason: "timeout")))
            setEventNote("Gate timed out: \(entry.session.ruleID)")
            refreshProcessesAndTelemetry()
        }
    }

    private func handleUnexpectedDisconnect() {
        lock.lock()
        let conn = connection
        let shouldFreeze = wasConnectedForUnplugFreeze && preferences.unplugSoftFreezeEnabled
        let enrolled = preferences.enrolledAgents
        let exclusions = preferences.userExclusions
        let mac = connectedMAC ?? preferences.hardware.boundDeviceMAC
        let pending = pendingGate
        pendingGate = nil
        connection = nil
        connectedPortPath = nil
        hasCompletedHandshake = false
        wasConnectedForUnplugFreeze = false
        lock.unlock()

        conn?.close()

        if let pending {
            _ = pending.finishOnce(
                GateBridgeResponse(
                    id: pending.session.id,
                    outcome: .hardwareOffline,
                    ruleID: pending.session.ruleID,
                    ruleName: pending.session.ruleName,
                    reason: "PulseKey unplugged during gate confirmation"
                )
            )
        }

        if shouldFreeze {
            let latest = processSampler.sampleProcesses()
            let policy = ExclusionPolicy(userExclusions: exclusions)
            let result = freezeController.freezeOnUnplug(
                enrolledAgents: enrolled,
                samples: latest,
                exclusionPolicy: policy,
                deviceMAC: mac
            )
            setEventNote("Unplugged: froze \(result.affectedPGIDs.count) group(s)")
        } else {
            setEventNote("PulseKey disconnected")
        }
        refreshProcessesAndTelemetry()
    }

    private func tickTelemetry() {
        lock.lock()
        let isOpen = connection?.isOpen == true
        let pulse = latestPulse
        lock.unlock()

        guard isOpen else { return }
        sendMessage(.pulse(pulse))
    }

    private func sendHardwareConfig(_ hw: HardwareConfig) {
        sendMessage(.config(ConfigMessage(brightness: hw.brightness, rgb: hw.rgbEnabled, holdMs: hw.holdDurationMs)))
    }

    private func sendMessage(_ message: HostToDeviceMessage) {
        lock.lock()
        let conn = connection
        lock.unlock()

        guard let conn, conn.isOpen else { return }
        guard let data = try? ProtocolCodec.encodeLine(message) else { return }
        do {
            try conn.send(data)
        } catch {
            handleUnexpectedDisconnect()
        }
    }

    private func selectPort(
        from ports: [SerialPortDescriptor],
        preferredPath: String?
    ) -> SerialPortDescriptor? {
        if let preferredPath,
           let match = ports.first(where: { $0.path == preferredPath }) {
            return match
        }
        return ports.first
    }

    private func setEventNote(_ note: String) {
        lock.lock()
        lastEventNote = note
        lock.unlock()
    }

    private func notifySnapshot() {
        let snap = snapshot()
        onSnapshotChanged?(snap)
    }
}
