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
    public let liveConsoleCards: [LiveConsoleCard]
    public let latestPulse: PulseMessage
    public let laneAgentIDs: [UUID]
    /// Mac-only labels in display lane order.
    public let laneModelLabels: [String?]
    public let frozenTargets: [FrozenTarget]
    public let activeGate: ActiveGateSession?
    public let lastFocusResult: FocusJumpResult?
    public let lastEventNote: String?

    fileprivate func matchesDisplay(_ other: Self, showingProcessPicker: Bool) -> Bool {
        connectionStatus == other.connectionStatus &&
            connectedPortPath == other.connectedPortPath &&
            deviceMAC == other.deviceMAC &&
            firmwareVersion == other.firmwareVersion &&
            boardFPS == other.boardFPS &&
            availablePorts == other.availablePorts &&
            (!showingProcessPicker || liveSamples == other.liveSamples) &&
            agentStatuses.elementsEqual(other.agentStatuses) { current, previous in
                // Activity timestamps are for focus priority, not a displayed value.
                current.agent == previous.agent &&
                    current.matchingPIDs == previous.matchingPIDs &&
                    current.matchingPGIDs == previous.matchingPGIDs &&
                    current.totalCPUPercent == previous.totalCPUPercent &&
                    current.state == previous.state &&
                    current.statusDetail == previous.statusDetail
            } &&
            liveConsoleCards == other.liveConsoleCards &&
            latestPulse == other.latestPulse &&
            laneAgentIDs == other.laneAgentIDs &&
            laneModelLabels == other.laneModelLabels &&
            frozenTargets == other.frozenTargets &&
            activeGate == other.activeGate &&
            lastFocusResult == other.lastFocusResult &&
            lastEventNote == other.lastEventNote
    }
}

/// Thread-safe core coordinator managing serial I/O, hotplug, radar, soft-freeze, focus jump, and gate socket.
public final class PulseKeyCoordinator: @unchecked Sendable {
    private static let portRetryDelay = DispatchTimeInterval.seconds(5)

    private enum TelemetryTest {
        case peak, dual

        var name: String { self == .dual ? "Dual-lane telemetry test" : "Peak telemetry test" }
    }

    private let lock = NSLock()
    private let refreshLock = NSLock()
    private let queue = DispatchQueue(label: "com.pulsekey.coordinator", qos: .userInitiated)
    private let configSendLock = NSLock()

    private let preferencesStore: PreferencesStore
    private let portDiscovery: SerialPortDiscovery
    private let connectionFactory: SerialConnectionFactory
    private let processSampler: ProcessSampler
    private let signalSender: SignalSender
    private let windowActivator: WindowActivator

    private let radar: ProcessRadar
    private let freezeController: FreezeController
    private let focusEngine: FocusJumpEngine
    private let t3MetadataReader: T3MetadataReader
    private var t3MetadataPoll = T3MetadataPoll()
    private let antigravityMetadataReader: AntigravityMetadataReader
    private var antigravityMetadataPoll = MetadataPoll<AntigravityMetadata>(fallback: .unavailable)
    private let codexDesktopMetadataReader: CodexDesktopMetadataReader
    private var codexDesktopMetadataPoll = MetadataPoll<[CodexDesktopThread]>(fallback: [])
    private var codexCLIMetadataPoll = MetadataPoll<[CodexDesktopThread]>(fallback: [])
    private var liveConsolePoll = LiveConsolePoll()

    private var preferences: PulseKeyPreferences
    private var connection: SerialConnection?
    private var hasCompletedHandshake = false
    private var wasConnectedForUnplugFreeze = false
    private var isFreezingOnDisconnect = false
    private var suppressedAutoConnectPorts: Set<String> = []
    private var portRetryAfter: [String: DispatchTime] = [:]
    private var handshakePingTask: DispatchWorkItem?
    private var connectedPortPath: String?
    private var connectedMAC: String?
    private var connectedFirmware: String?
    private var boardFPS: Int?
    private var availablePorts: [SerialPortDescriptor] = []

    private var liveSamples: [ProcessSample] = []
    private var agentStatuses: [AgentLiveStatus] = []
    private var latestPulse: PulseMessage
    private var laneAgentIDs: [UUID] = []
    private var laneModelLabels: [String?] = []
    private var encodedPulse: Data?
    private var telemetryTest: (mode: TelemetryTest, until: DispatchTime)?
    private var pendingGate: PendingGateEntry?
    private var lastFocusResult: FocusJumpResult?
    private var lastEventNote: String?

    private var pulseTimer: DispatchSourceTimer?
    // Accessed only on the coordinator queue, including AVAudioEngine setup and teardown.
    private var heartbeatAudio: HeartbeatAudioEngine?
    private var pulseIntervalMs: Int?
    private var sampleTimer: DispatchSourceTimer?
    private var idleProcessPolls = 0
    private var isProcessPickerVisible = false
    private var liveConsoleCards: [LiveConsoleCard] = []
    private var gateServer: GateSocketServer?
    private let socketPath: String
    private let handshakePingDelay: TimeInterval
    private var lastPublished: (snapshot: CoordinatorSnapshot, preferences: PulseKeyPreferences)?

    public var onSnapshotChanged: (@Sendable (CoordinatorSnapshot) -> Void)?

    public init(
        preferencesStore: PreferencesStore = PreferencesStore(),
        portDiscovery: SerialPortDiscovery = IOKitSerialPortDiscovery(),
        connectionFactory: SerialConnectionFactory = POSIXSerialConnectionFactory(),
        processSampler: ProcessSampler = MacOSProcessSampler(),
        signalSender: SignalSender = POSIXSignalSender(),
        windowActivator: WindowActivator = MacOSWindowActivator(),
        socketPath: String = GateSocketDefaults.defaultSocketPath,
        handshakePingDelay: TimeInterval = 1.2,
        t3MetadataReader: T3MetadataReader = T3MetadataReader(),
        antigravityMetadataReader: AntigravityMetadataReader = AntigravityMetadataReader(),
        codexDesktopMetadataReader: CodexDesktopMetadataReader = CodexDesktopMetadataReader()
    ) {
        self.preferencesStore = preferencesStore
        self.portDiscovery = portDiscovery
        self.connectionFactory = connectionFactory
        self.processSampler = processSampler
        self.signalSender = signalSender
        self.windowActivator = windowActivator
        self.socketPath = socketPath
        self.handshakePingDelay = handshakePingDelay
        self.t3MetadataReader = t3MetadataReader
        self.antigravityMetadataReader = antigravityMetadataReader
        self.codexDesktopMetadataReader = codexDesktopMetadataReader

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
        lock.lock()
        let oldHW = preferences.hardware
        mutate(&preferences)
        let audioChanged = oldHW.audioBeepEnabled != preferences.hardware.audioBeepEnabled
        let sendConfig = hardwareConfigMessage(oldHW) != hardwareConfigMessage(preferences.hardware)
        preferencesStore.save(preferences)
        lock.unlock()

        if audioChanged {
            syncHeartbeatAudio()
        }
        if sendConfig {
            sendHardwareConfig()
        }
        notifySnapshot()
        queue.async { [weak self] in
            self?.refreshProcessesAndTelemetry()
        }
    }

    /// Updates hardware-only settings (sliders/toggles) without a process scan.
    @discardableResult
    public func updateHardwarePreferences(_ mutate: (inout HardwareConfig) -> Void) -> Bool {
        lock.lock()
        let oldHW = preferences.hardware
        mutate(&preferences.hardware)
        guard preferencesStore.save(preferences) else {
            preferences.hardware = oldHW
            lock.unlock()
            return false
        }
        let audioChanged = oldHW.audioBeepEnabled != preferences.hardware.audioBeepEnabled
        let sendConfig = hardwareConfigMessage(oldHW) != hardwareConfigMessage(preferences.hardware)
        lock.unlock()

        if audioChanged {
            syncHeartbeatAudio()
        }
        if sendConfig {
            sendHardwareConfig()
        }
        notifySnapshot()
        return true
    }

    /// Plays one monitor beep without requiring an active heartbeat.
    public func previewHeartbeatSound() {
        queue.async { [weak self] in
            guard let self else { return }
            self.reconcileHeartbeatAudio()
            self.makeHeartbeatAudioIfNeeded()?.preview { [queue = self.queue, weak self] id in
                queue.async { [weak self] in
                    self?.heartbeatAudio?.finishPreview(id)
                    self?.releaseQuietHeartbeatAudio()
                }
            }
            self.releaseQuietHeartbeatAudio()
        }
    }

    public func start(startSocketServer: Bool = true) {
        refreshPortsAndAutoConnect()
        queue.async { [weak self] in
            self?.refreshProcessesAndTelemetry()
        }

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

        let pTimer = DispatchSource.makeTimerSource(queue: queue)
        pTimer.schedule(deadline: .distantFuture)
        pTimer.setEventHandler { [weak self] in
            self?.tickTelemetry()
        }

        // Keep USB hotplug detection independent of process sampling demand.
        let sTimer = DispatchSource.makeTimerSource(queue: queue)
        sTimer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(100))
        sTimer.setEventHandler { [weak self] in
            self?.pollSystem()
        }

        lock.lock()
        pulseTimer = pTimer
        sampleTimer = sTimer
        idleProcessPolls = 0
        updatePulseTimerLocked()
        pTimer.resume()
        sTimer.resume()
        lock.unlock()

        syncHeartbeatAudio()
    }

    public func stop() {
        lock.lock()
        let pTimer = pulseTimer
        let sTimer = sampleTimer
        let server = gateServer
        let conn = connection
        let pingTask = handshakePingTask
        pulseTimer = nil
        pulseIntervalMs = nil
        sampleTimer = nil
        queue.async { [weak self] in self?.heartbeatAudio = nil }
        gateServer = nil
        connection = nil
        handshakePingTask = nil
        hasCompletedHandshake = false
        wasConnectedForUnplugFreeze = false
        lock.unlock()

        pingTask?.cancel()
        pTimer?.cancel()
        sTimer?.cancel()
        server?.stop()
        conn?.close()
    }

    public func snapshot() -> CoordinatorSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshotLocked()
    }

    private func snapshotLocked() -> CoordinatorSnapshot {
        let status: HardwareConnectionStatus
        if freezeController.isFrozen {
            status = .frozen
        } else if pendingGate != nil {
            status = .gatePending
        } else if connection?.isOpen == true && hasCompletedHandshake {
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
            liveConsoleCards: liveConsoleCards,
            latestPulse: latestPulse,
            laneAgentIDs: laneAgentIDs,
            laneModelLabels: laneModelLabels,
            frozenTargets: freezeController.frozenTargets,
            activeGate: pendingGate?.session,
            lastFocusResult: lastFocusResult,
            lastEventNote: lastEventNote
        )
    }

    public func refreshPortsAndAutoConnect(clearManualSuppression: Bool = false) {
        let ports = portDiscovery.availableUSBModemPorts()
        let presentPaths = Set(ports.map(\.path))
        let now = DispatchTime.now()

        lock.lock()
        availablePorts = ports
        if clearManualSuppression {
            suppressedAutoConnectPorts.removeAll()
            portRetryAfter.removeAll()
        } else {
            // Once a manually-disconnected cable is physically unplugged, allow replug to auto-connect again.
            suppressedAutoConnectPorts = suppressedAutoConnectPorts.intersection(presentPaths)
            portRetryAfter = portRetryAfter.filter { presentPaths.contains($0.key) && $0.value > now }
        }
        let current = connection
        let preferredPath = preferences.hardware.preferredPortPath
        let eligiblePorts = ports.filter {
            !suppressedAutoConnectPorts.contains($0.path) && portRetryAfter[$0.path] == nil
        }
        lock.unlock()

        if let current, !current.isOpen || !presentPaths.contains(current.portPath) {
            handleUnexpectedDisconnect(expectedConnection: current)
        } else if current == nil, let target = selectPort(from: eligiblePorts, preferredPath: preferredPath) {
            connect(to: target.path, automatically: true)
        } else {
            notifySnapshot()
        }
    }

    public func connect(to portPath: String) {
        connect(to: portPath, automatically: false)
    }

    private func connect(to portPath: String, automatically: Bool) {
        lock.lock()
        guard !isFreezingOnDisconnect else {
            lock.unlock()
            return
        }
        if automatically {
            guard connection == nil, availablePorts.contains(where: { $0.path == portPath }),
                  !suppressedAutoConnectPorts.contains(portPath), portRetryAfter[portPath] == nil else {
                lock.unlock()
                return
            }
        }
        let existing = connection
        let oldPingTask = handshakePingTask
        connection = nil
        connectedPortPath = nil
        hasCompletedHandshake = false
        updatePulseTimerLocked()
        wasConnectedForUnplugFreeze = false
        connectedMAC = nil
        connectedFirmware = nil
        boardFPS = nil
        handshakePingTask = nil
        suppressedAutoConnectPorts.remove(portPath)
        portRetryAfter.removeValue(forKey: portPath)

        oldPingTask?.cancel()
        existing?.close()

        let conn = connectionFactory.makeConnection(portPath: portPath)
        conn.onLineReceived = { [weak self, weak conn] line in
            guard let conn else { return }
            self?.handleSerialLine(line, from: conn)
        }
        conn.onDisconnected = { [weak self, weak conn] _ in
            guard let conn else { return }
            self?.handleUnexpectedDisconnect(expectedConnection: conn)
        }

        do {
            try conn.open()
            let pingDelayMs = max(10, Int((handshakePingDelay * 1000.0).rounded()))
            let pingWork = DispatchWorkItem { [weak self, weak conn] in
                guard let self, let conn else { return }
                self.sendHandshakePingIfNeeded(for: conn)
            }

            connection = conn
            connectedPortPath = portPath
            handshakePingTask = pingWork
            lastEventNote = "Awaiting handshake \(URL(fileURLWithPath: portPath).lastPathComponent)"
            lock.unlock()

            queue.asyncAfter(deadline: .now() + .milliseconds(pingDelayMs), execute: pingWork)
            notifySnapshot()
        } catch {
            portRetryAfter[portPath] = .now() + Self.portRetryDelay
            lastEventNote = "Serial open failed: \(portPath)"
            lock.unlock()
            notifySnapshot()
        }
    }

    public func disconnectManually() {
        lock.lock()
        let conn = connection
        let pingTask = handshakePingTask
        if let portPath = connectedPortPath {
            suppressedAutoConnectPorts.insert(portPath)
        }
        connection = nil
        connectedPortPath = nil
        hasCompletedHandshake = false
        updatePulseTimerLocked()
        wasConnectedForUnplugFreeze = false
        connectedMAC = nil
        connectedFirmware = nil
        boardFPS = nil
        handshakePingTask = nil
        lastEventNote = "Disconnected"
        lock.unlock()

        pingTask?.cancel()
        conn?.close()
        notifySnapshot()
    }

    public func refreshProcessesAndTelemetry() {
        refreshLock.lock()
        let samples = processSampler.sampleProcesses()
        let now = Date()
        let sampleTime = DispatchTime.now()

        let preSnapshot = lock.withLock {
            (prefs: preferences, isFrozen: freezeController.isFrozen)
        }
        let policy = ExclusionPolicy(userExclusions: preSnapshot.prefs.userExclusions)
        let eligibility = ProcessRadar.metadataEligibility(
            enrolledAgents: preSnapshot.prefs.enrolledAgents,
            samples: samples,
            isSystemFrozen: preSnapshot.isFrozen,
            exclusionPolicy: policy
        )

        let (threadPlan, antigravityPlan, codexDesktopPlan, codexCLIPlan, includeDetails) = lock.withLock {
            (t3MetadataPoll.prepareRead(isEligible: eligibility.t3, now: sampleTime),
             antigravityMetadataPoll.prepareRead(isEligible: eligibility.antigravity, now: sampleTime),
             codexDesktopMetadataPoll.prepareRead(isEligible: eligibility.codexDesktop, now: sampleTime),
             codexCLIMetadataPoll.prepareRead(isEligible: eligibility.codexCLI, now: sampleTime),
             liveConsolePoll.isVisible)
        }
        let updatedThreads = threadPlan.shouldRead ? t3MetadataReader.readRunningThreads() : nil
        let updatedAntigravity = antigravityPlan.shouldRead
            ? antigravityMetadataReader.readActiveSessions(includeTitles: includeDetails)
            : nil
        let updatedCodexDesktop: [CodexDesktopThread]? = codexDesktopPlan.shouldRead
            ? codexDesktopMetadataReader.readActiveThreads(now: now, includeOperations: includeDetails)
            : nil
        let updatedCodexCLI: [CodexDesktopThread]? = codexCLIPlan.shouldRead
            ? codexDesktopMetadataReader.readActiveThreads(scope: .cli, now: now, includeOperations: includeDetails)
            : nil
        let (threads, antigravityMetadata, codexDesktopThreads, codexCLIThreads) = lock.withLock {
            guard threadPlan.shouldRead || antigravityPlan.shouldRead || codexDesktopPlan.shouldRead || codexCLIPlan.shouldRead else {
                return (threadPlan.cached, antigravityPlan.cached, codexDesktopPlan.cached, codexCLIPlan.cached)
            }
            let currentEligibility = ProcessRadar.metadataEligibility(
                enrolledAgents: preferences.enrolledAgents,
                samples: samples,
                isSystemFrozen: freezeController.isFrozen,
                exclusionPolicy: ExclusionPolicy(userExclusions: preferences.userExclusions)
            )
            return (
                threadPlan.shouldRead
                    ? t3MetadataPoll.commit(updatedThreads, isEligible: currentEligibility.t3) : threadPlan.cached,
                antigravityPlan.shouldRead
                    ? antigravityMetadataPoll.commit(updatedAntigravity, isEligible: currentEligibility.antigravity)
                    : antigravityPlan.cached,
                codexDesktopPlan.shouldRead
                    ? codexDesktopMetadataPoll.commit(updatedCodexDesktop, isEligible: currentEligibility.codexDesktop)
                    : codexDesktopPlan.cached,
                codexCLIPlan.shouldRead
                    ? codexCLIMetadataPoll.commit(updatedCodexCLI, isEligible: currentEligibility.codexCLI)
                    : codexCLIPlan.cached
            )
        }

        let sessions: [AntigravitySession]
        if case .available(let active) = antigravityMetadata {
            sessions = Array(active.prefix(PulseKeyProtocol.maxLanes))
        } else {
            sessions = []
        }
        let detailPlan = lock.withLock {
            liveConsolePoll.prepareRead(threads: threads, sessions: sessions, now: sampleTime)
        }
        let details: LiveConsoleDetails
        if detailPlan.shouldRead {
            let t3 = t3MetadataReader.readLiveDetails(for: threads)
            let antigravity = antigravityMetadataReader.readLiveOperations(for: sessions) {
                lock.withLock { liveConsolePoll.isVisible }
            }
            details = lock.withLock {
                liveConsolePoll.commit(t3: t3, antigravity: antigravity, threads: threads, sessions: sessions)
            }
        } else {
            details = detailPlan.cached
        }

        lock.lock()
        let prefs = preferences
        let gate = pendingGate?.session
        if let test = telemetryTest, test.until <= sampleTime {
            telemetryTest = nil
            if lastEventNote == "\(test.mode.name) active" {
                lastEventNote = "\(test.mode.name) ended"
            }
        }
        liveSamples = samples
        let currentPolicy = ExclusionPolicy(userExclusions: prefs.userExclusions)
        let isFrozen = freezeController.isFrozen
        let (statuses, evaluatedThreads) = radar.evaluate(
            enrolledAgents: prefs.enrolledAgents,
            samples: samples,
            isSystemFrozen: isFrozen,
            exclusionPolicy: currentPolicy,
            now: now,
            includeConsole: liveConsolePoll.isVisible,
            antigravityMetadata: antigravityMetadata,
            codexDesktopThreads: codexDesktopThreads,
            codexCLIThreads: codexCLIThreads
        ) { eligible in
            eligible ? threads : []
        }
        agentStatuses = statuses
        if liveConsolePoll.isVisible {
            liveConsoleCards = radar.liveConsoleCards(statuses: statuses, threads: evaluatedThreads,
                                                      details: details.t3, antigravityOperations: details.antigravity)
        }

        let telemetry = radar.buildTelemetry(
            statuses: statuses,
            isSystemFrozen: isFrozen,
            hasActiveGate: gate != nil,
            activeGateRule: gate?.ruleID,
            testPeak: telemetryTest?.mode == .peak,
            testDual: telemetryTest?.mode == .dual,
            t3Threads: evaluatedThreads
        )
        let pulse = laneAgentIDs == telemetry.laneAgentIDs
            ? telemetry.pulse.preservingPhase(from: latestPulse, clockMilliseconds: PulseKeyProtocol.ecgClockMilliseconds)
            : telemetry.pulse
        laneAgentIDs = telemetry.laneAgentIDs
        laneModelLabels = telemetry.laneModelLabels
        var heartbeatChanged = false
        if latestPulse != pulse {
            if sampleTimer != nil && prefs.hardware.audioBeepEnabled {
                heartbeatChanged = HeartbeatRhythm(enabled: true, pulse: latestPulse) !=
                    HeartbeatRhythm(enabled: true, pulse: pulse)
            }
            latestPulse = pulse
            encodedPulse = nil
        }
        updatePulseTimerLocked()
        lock.unlock()
        refreshLock.unlock()

        if heartbeatChanged { syncHeartbeatAudio() }
        notifySnapshot()
    }

    public func setProcessPickerVisible(_ isVisible: Bool) {
        lock.lock()
        let didOpen = isVisible && !isProcessPickerVisible
        isProcessPickerVisible = isVisible
        lock.unlock()

        if didOpen {
            queue.async { [weak self] in
                self?.refreshProcessesAndTelemetry()
            }
        }
    }

    @discardableResult
    public func setLiveConsoleVisible(_ visible: Bool, on surface: LiveConsoleSurface) -> Bool {
        let (wasVisible, isVisible) = lock.withLock {
            let wasVisible = liveConsolePoll.isVisible
            liveConsolePoll.setVisible(visible, on: surface)
            if wasVisible && !liveConsolePoll.isVisible { liveConsoleCards.removeAll() }
            return (wasVisible, liveConsolePoll.isVisible)
        }
        if isVisible && !wasVisible {
            queue.async { [weak self] in self?.refreshProcessesAndTelemetry() }
        } else if wasVisible && !isVisible {
            notifySnapshot()
        }
        return isVisible
    }

    private func pollSystem() {
        refreshPortsAndAutoConnect()

        lock.lock()
        idleProcessPolls += 1
        let shouldSample = idleProcessPolls >= 3 || isProcessPickerVisible ||
            preferences.enrolledAgents.contains(where: \.isEnabled)
        if shouldSample {
            idleProcessPolls = 0
        }
        lock.unlock()

        if shouldSample {
            refreshProcessesAndTelemetry()
        }
    }

    @discardableResult
    public func triggerFocusJump(agentID: UUID? = nil) -> FocusJumpResult? {
        lock.lock()
        let statuses: [AgentLiveStatus]
        if let agentID {
            guard preferences.enrolledAgents.contains(where: { $0.id == agentID && $0.isEnabled }) else {
                lock.unlock()
                return nil
            }
            statuses = agentStatuses.filter { $0.id == agentID }
        } else {
            statuses = agentStatuses
        }
        let samples = liveSamples
        lock.unlock()

        let result = focusEngine.jumpToTopPriority(statuses: statuses, samples: samples)
        lock.lock()
        lastFocusResult = result
        if let result {
            lastEventNote = result.activated ? "Focus requested for \(result.agent.displayName)" :
                "Could not focus \(result.agent.displayName)"
        }
        lock.unlock()
        notifySnapshot()
        return result
    }

    @discardableResult
    public func emergencyUnfreeze() -> FreezeTransitionResult {
        let samples = processSampler.sampleProcesses()
        let result = freezeController.resumeAllFrozenTargets(samples: samples)
        lock.lock()
        lastEventNote = "Emergency unfreeze (\(result.affectedPGIDs.count) group(s))"
        lock.unlock()
        refreshProcessesAndTelemetry()
        return result
    }

    public func triggerPeakTelemetryTest(durationSeconds: TimeInterval = 4.0) {
        startTelemetryTest(.peak, durationSeconds: durationSeconds)
    }

    public func triggerDualLaneTest(durationSeconds: TimeInterval = 8.0) {
        startTelemetryTest(.dual, durationSeconds: durationSeconds)
    }

    private func startTelemetryTest(_ mode: TelemetryTest, durationSeconds: TimeInterval) {
        guard durationSeconds.isFinite, durationSeconds > 0 else { return }
        let until = DispatchTime.now() + durationSeconds
        lock.lock()
        telemetryTest = (mode, until)
        lastEventNote = "\(mode.name) active"
        lock.unlock()
        refreshProcessesAndTelemetry()
        queue.asyncAfter(deadline: until) { [weak self] in
            guard let self, self.lock.withLock({ self.telemetryTest?.until == until }) else { return }
            self.refreshProcessesAndTelemetry()
        }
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
        let trimmedID = request.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedID = trimmedID.isEmpty ? "req_\(UUID().uuidString.prefix(8))" : trimmedID

        lock.lock()
        let prefs = preferences
        let conn = connection
        let isHardwareOnline = (conn?.isOpen == true && hasCompletedHandshake)
        lock.unlock()

        guard prefs.gateGuardEnabled else {
            completion(
                GateBridgeResponse(
                    id: normalizedID,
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
                    id: normalizedID,
                    outcome: .passthrough,
                    reason: "No high-risk rule matched"
                )
            )
            return
        }

        guard isHardwareOnline, let conn else {
            setEventNote("Gate blocked (offline): \(match.ruleID)")
            notifySnapshot()
            completion(
                GateBridgeResponse(
                    id: normalizedID,
                    outcome: .hardwareOffline,
                    ruleID: match.ruleID,
                    ruleName: match.ruleName,
                    reason: "High-risk command matched '\(match.ruleID)' while PulseKey is offline"
                )
            )
            return
        }

        let session = ActiveGateSession(
            id: normalizedID,
            agent: request.agent,
            ruleID: match.ruleID,
            ruleName: match.ruleName,
            command: request.command,
            startedAt: Date(),
            timeoutMs: max(3000, request.timeoutMs)
        )

        let gateMsg = GateMessage(
            id: session.id,
            agent: session.agent,
            rule: session.ruleID,
            cmd: session.command,
            timeoutMs: session.timeoutMs
        )
        let gatePayload: Data
        do {
            gatePayload = try ProtocolCodec.encodeLine(.gate(gateMsg))
        } catch {
            setEventNote("Gate encode error: \(error)")
            notifySnapshot()
            completion(
                GateBridgeResponse(
                    id: session.id,
                    outcome: .deny,
                    ruleID: match.ruleID,
                    ruleName: match.ruleName,
                    reason: "Failed to encode gate packet: \(error)"
                )
            )
            return
        }

        let timeoutWork = DispatchWorkItem { [weak self] in
            self?.handleGateTimeout(id: session.id)
        }

        let entry = PendingGateEntry(
            session: session,
            timeoutTask: timeoutWork,
            completion: completion
        )

        // Cancel any superseded pending gate and register new entry before writing so fast responses match.
        lock.lock()
        let oldPending = pendingGate
        pendingGate = entry
        lastEventNote = "Awaiting physical hold: \(match.ruleID)"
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

        do {
            try conn.send(gatePayload)
        } catch {
            lock.lock()
            if pendingGate === entry {
                pendingGate = nil
            }
            lock.unlock()
            _ = entry.finishOnce(
                GateBridgeResponse(
                    id: session.id,
                    outcome: .hardwareOffline,
                    ruleID: match.ruleID,
                    ruleName: match.ruleName,
                    reason: "Failed to transmit gate request to PulseKey"
                )
            )
            handleUnexpectedDisconnect(expectedConnection: conn)
            return
        }

        queue.asyncAfter(deadline: .now() + .milliseconds(session.timeoutMs), execute: timeoutWork)
        refreshProcessesAndTelemetry()
    }

    // MARK: - Internal Serial Handlers

    public func handleSerialLine(_ line: String) {
        guard let source = lock.withLock({ connection }) else { return }
        handleSerialLine(line, from: source)
    }

    private func handleSerialLine(_ line: String, from source: SerialConnection) {
        guard let message = try? ProtocolCodec.decodeDeviceLine(line) else {
            return
        }

        switch message {
        case .hello(let hello):
            let resumeSamples = freezeController.isFrozen ? processSampler.sampleProcesses() : nil
            lock.lock()
            guard connection === source, source.isOpen else {
                lock.unlock()
                return
            }
            if let boundMAC = preferences.hardware.boundDeviceMAC, !boundMAC.isEmpty,
               boundMAC.caseInsensitiveCompare(hello.mac) != .orderedSame {
                lock.unlock()
                handleUnexpectedDisconnect(
                    expectedConnection: source,
                    handshakeFailure: "MAC mismatch: \(hello.mac)"
                )
                return
            }

            if preferences.hardware.boundDeviceMAC?.isEmpty != false {
                preferences.hardware.boundDeviceMAC = hello.mac
            }
            let resumed = resumeSamples.flatMap {
                freezeController.resumeOnVerifiedReconnect(
                    incomingMAC: hello.mac, boundMAC: preferences.hardware.boundDeviceMAC, samples: $0
                )
            }
            let pingTask = handshakePingTask
            handshakePingTask = nil
            hasCompletedHandshake = true
            wasConnectedForUnplugFreeze = true
            connectedMAC = hello.mac
            connectedFirmware = hello.fw
            preferences.hardware.preferredPortPath = source.portPath
            if let resumed {
                lastEventNote = "Verified \(hello.mac); resumed \(resumed.affectedPGIDs.count) group(s)"
            } else {
                lastEventNote = "Handshake ok (\(hello.fw))"
            }
            preferencesStore.save(preferences)
            updatePulseTimerLocked()
            lock.unlock()

            pingTask?.cancel()
            sendHardwareConfig()
            refreshProcessesAndTelemetry()

        case .button(let btn):
            if btn.action.lowercased() == "focus",
               lock.withLock({ connection === source && hasCompletedHandshake }) {
                _ = triggerFocusJump()
            }

        case .gateResponse(let resp):
            lock.lock()
            guard connection === source, hasCompletedHandshake else {
                lock.unlock()
                return
            }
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
            guard connection === source, hasCompletedHandshake else {
                lock.unlock()
                return
            }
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

    private func handleUnexpectedDisconnect(
        expectedConnection conn: SerialConnection,
        handshakeFailure: String? = nil
    ) {
        lock.lock()
        guard connection === conn, handshakeFailure == nil || !hasCompletedHandshake else {
            lock.unlock()
            return
        }
        if !hasCompletedHandshake {
            portRetryAfter[conn.portPath] = .now() + Self.portRetryDelay
        }
        let pingTask = handshakePingTask
        let shouldFreeze = wasConnectedForUnplugFreeze && preferences.unplugSoftFreezeEnabled
        isFreezingOnDisconnect = shouldFreeze
        let enrolled = preferences.enrolledAgents
        let exclusions = preferences.userExclusions
        let mac = connectedMAC ?? preferences.hardware.boundDeviceMAC
        let pending = pendingGate
        pendingGate = nil
        connection = nil
        connectedPortPath = nil
        hasCompletedHandshake = false
        updatePulseTimerLocked()
        wasConnectedForUnplugFreeze = false
        connectedMAC = nil
        connectedFirmware = nil
        boardFPS = nil
        handshakePingTask = nil
        if !shouldFreeze {
            lastEventNote = handshakeFailure ?? "PulseKey disconnected"
        }
        lock.unlock()

        pingTask?.cancel()
        conn.close()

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
            let policy = ExclusionPolicy(userExclusions: exclusions)
            let samples = enrolled.contains(where: \.isEnabled) ? processSampler.sampleProcesses() : []
            let result = freezeController.freezeOnUnplug(
                enrolledAgents: enrolled,
                samples: samples,
                exclusionPolicy: policy,
                deviceMAC: mac
            )
            lock.withLock {
                lastEventNote = "Unplugged: froze \(result.affectedPGIDs.count) group(s)"
                isFreezingOnDisconnect = false
            }
        }
        refreshProcessesAndTelemetry()
    }

    private func sendHandshakePingIfNeeded(for targetConn: SerialConnection) {
        lock.lock()
        let shouldPing = (connection === targetConn) && targetConn.isOpen && !hasCompletedHandshake
        lock.unlock()

        guard shouldPing else { return }
        guard let data = try? ProtocolCodec.encodeLine(.ping(PingMessage())) else { return }
        do {
            try targetConn.send(data)
            queue.asyncAfter(deadline: .now() + .seconds(1)) { [weak self, weak targetConn] in
                guard let self, let targetConn else { return }
                self.handleUnexpectedDisconnect(
                    expectedConnection: targetConn,
                    handshakeFailure: "PulseKey handshake timed out"
                )
            }
        } catch {
            handleUnexpectedDisconnect(expectedConnection: targetConn)
        }
    }

    private func updatePulseTimerLocked() {
        guard let pulseTimer else { return }
        let intervalMs: Int?
        if hasCompletedHandshake && connection != nil {
            intervalMs = latestPulse.state == .idle || latestPulse.state == .frozen ? 100 : 66
        } else {
            intervalMs = nil
        }
        guard intervalMs != pulseIntervalMs else { return }
        pulseIntervalMs = intervalMs
        if let intervalMs {
            let interval = DispatchTimeInterval.milliseconds(intervalMs)
            pulseTimer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(5))
        } else {
            pulseTimer.schedule(deadline: .distantFuture)
        }
    }

    private func tickTelemetry() {
        lock.lock()
        guard hasCompletedHandshake, let conn = connection, conn.isOpen else {
            lock.unlock()
            return
        }
        if encodedPulse == nil {
            encodedPulse = try? ProtocolCodec.encodeLine(.pulse(latestPulse))
        }
        let data = encodedPulse
        lock.unlock()

        if let data {
            let stamped = ProtocolCodec.stampPulseLine(data, milliseconds: PulseKeyProtocol.ecgClockMilliseconds)
            if stamped.count <= PulseKeyProtocol.maxLineBytes {
                send(stamped, over: conn)
            }
        }
    }

    private func syncHeartbeatAudio() {
        queue.async { [weak self] in
            self?.reconcileHeartbeatAudio()
        }
    }

    private func reconcileHeartbeatAudio() {
        let rhythm = lock.withLock {
            HeartbeatRhythm(enabled: sampleTimer != nil && preferences.hardware.audioBeepEnabled, pulse: latestPulse)
        }
        if rhythm != nil { _ = makeHeartbeatAudioIfNeeded() }
        heartbeatAudio?.update(rhythm)
        releaseQuietHeartbeatAudio()
    }

    private func makeHeartbeatAudioIfNeeded() -> HeartbeatAudioEngine? {
        if heartbeatAudio == nil {
            heartbeatAudio = HeartbeatAudioEngine(queue: queue) { [weak self] in
                guard let self else { return }
                self.reconcileHeartbeatAudio()
                self.heartbeatAudio?.tick()
                self.releaseQuietHeartbeatAudio()
            }
        }
        return heartbeatAudio
    }

    private func releaseQuietHeartbeatAudio() {
        if heartbeatAudio?.needsAudio == false { heartbeatAudio = nil }
    }

    private func hardwareConfigMessage(_ hardware: HardwareConfig) -> ConfigMessage {
        ConfigMessage(brightness: hardware.brightness, rgb: hardware.rgbEnabled, holdMs: hardware.holdDurationMs,
                      welcome: hardware.welcomeMessage)
    }

    private func sendHardwareConfig() {
        // Read the current preferences in send order so a delayed handshake cannot replay an older welcome.
        configSendLock.withLock {
            let (conn, config) = lock.withLock {
                (hasCompletedHandshake ? connection : nil, hardwareConfigMessage(preferences.hardware))
            }
            guard let conn, conn.isOpen, let data = try? ProtocolCodec.encodeLine(.config(config)) else { return }
            send(data, over: conn)
        }
    }

    private func sendMessage(_ message: HostToDeviceMessage) {
        lock.lock()
        let conn = connection
        lock.unlock()

        guard let conn, conn.isOpen else { return }
        guard let data = try? ProtocolCodec.encodeLine(message) else { return }
        send(data, over: conn)
    }

    private func send(_ data: Data, over conn: SerialConnection) {
        do {
            try conn.send(data)
        } catch {
            handleUnexpectedDisconnect(expectedConnection: conn)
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
        queue.async { [weak self] in
            self?.publishSnapshotIfChanged()
        }
    }

    private func publishSnapshotIfChanged() {
        guard let onSnapshotChanged else { return }
        lock.lock()
        let snap = snapshotLocked()
        let prefs = preferences
        let showingProcessPicker = isProcessPickerVisible
        lock.unlock()

        if let lastPublished,
           prefs == lastPublished.preferences,
           snap.matchesDisplay(lastPublished.snapshot, showingProcessPicker: showingProcessPicker) {
            return
        }
        lastPublished = (snap, prefs)
        onSnapshotChanged(snap)
    }
}
