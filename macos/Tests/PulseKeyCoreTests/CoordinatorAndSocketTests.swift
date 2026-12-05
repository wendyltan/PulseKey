import Darwin
import Foundation
import XCTest
@testable import PulseKeyCore

private final class FakePortDiscovery: SerialPortDiscovery, @unchecked Sendable {
    private let lock = NSLock()
    var ports: [SerialPortDescriptor] = []

    func availableUSBModemPorts() -> [SerialPortDescriptor] {
        lock.lock()
        defer { lock.unlock() }
        return ports
    }

    func setPorts(_ newPorts: [SerialPortDescriptor]) {
        lock.lock()
        ports = newPorts
        lock.unlock()
    }
}

private final class FakeSerialConnection: SerialConnection, @unchecked Sendable {
    let portPath: String
    var onLineReceived: (@Sendable (String) -> Void)?
    var onDisconnected: (@Sendable (Error?) -> Void)?

    private let lock = NSLock()
    private var _isOpen = false
    private var _sentLines: [String] = []
    var failNextSendError: Error?

    var sentLines: [String] { lock.withLock { _sentLines } }

    var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isOpen
    }

    init(portPath: String) {
        self.portPath = portPath
    }

    func open() throws {
        lock.lock()
        _isOpen = true
        lock.unlock()
    }

    func send(_ data: Data) throws {
        lock.lock()
        let openState = _isOpen
        let injectedError = failNextSendError
        failNextSendError = nil
        if openState && injectedError == nil, let line = String(data: data, encoding: .utf8) {
            _sentLines.append(line.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        lock.unlock()
        if let injectedError {
            close()
            onDisconnected?(injectedError)
            throw injectedError
        }
        if !openState {
            throw SerialTransportError.disconnected
        }
    }

    func close() {
        lock.lock()
        _isOpen = false
        lock.unlock()
    }

    func simulateIncomingLine(_ line: String) {
        onLineReceived?(line)
    }

    func simulateHardwareUnplug() {
        close()
        onDisconnected?(SerialTransportError.disconnected)
    }
}

private final class FakeSerialConnectionFactory: SerialConnectionFactory, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var lastConnection: FakeSerialConnection?

    func makeConnection(portPath: String) -> SerialConnection {
        let conn = FakeSerialConnection(portPath: portPath)
        lock.lock()
        lastConnection = conn
        lock.unlock()
        return conn
    }
}

private final class StubProcessSampler: ProcessSampler, @unchecked Sendable {
    private let lock = NSLock()
    var samples: [ProcessSample] = []
    private(set) var sampleCallCount: Int = 0

    func sampleProcesses() -> [ProcessSample] {
        lock.lock()
        sampleCallCount += 1
        let copy = samples
        lock.unlock()
        return copy
    }

    func setSamples(_ newSamples: [ProcessSample]) {
        lock.lock()
        samples = newSamples
        lock.unlock()
    }
}

private final class RecordingSignalSender: SignalSender, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var events: [(pgid: Int32, signal: Int32)] = []

    func sendToProcessGroup(_ pgid: Int32, signal: Int32) -> Int32 {
        lock.lock()
        events.append((pgid, signal))
        lock.unlock()
        return 0
    }
}

private final class StubWindowActivator: WindowActivator, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var activatedPIDs: [Int32] = []

    func activateApplication(for pid: Int32, samples: [ProcessSample]) -> Bool {
        lock.lock()
        activatedPIDs.append(pid)
        lock.unlock()
        return true
    }
}

final class CoordinatorAndSocketTests: XCTestCase {
    func testReconnectSkipsWrongMACAndSavesOnlyVerifiedPort() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let savedPath = "/dev/cu.usbmodem13201"
        let newPath = "/dev/cu.usbmodem14101"
        let boundMAC = "48:CA:43:A4:CB:D0"
        let prefsStore = PreferencesStore(fileURL: tempDir.appendingPathComponent("prefs.json"))
        prefsStore.save(PulseKeyPreferences(
            hardware: HardwareConfig(preferredPortPath: savedPath, boundDeviceMAC: boundMAC)
        ))
        let discovery = FakePortDiscovery()
        discovery.setPorts([SerialPortDescriptor(path: savedPath), SerialPortDescriptor(path: newPath)])
        let factory = FakeSerialConnectionFactory()
        let coordinator = PulseKeyCoordinator(
            preferencesStore: prefsStore, portDiscovery: discovery, connectionFactory: factory,
            processSampler: StubProcessSampler()
        )

        coordinator.refreshPortsAndAutoConnect()
        let wrongBoard = try XCTUnwrap(factory.lastConnection)
        XCTAssertEqual(wrongBoard.portPath, savedPath)
        wrongBoard.simulateIncomingLine(#"{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D1"}"#)
        XCTAssertEqual(coordinator.snapshot().connectionStatus, .offline)
        XCTAssertTrue(wrongBoard.sentLines.isEmpty)

        coordinator.refreshPortsAndAutoConnect()
        let boundBoard = try XCTUnwrap(factory.lastConnection)
        XCTAssertEqual(boundBoard.portPath, newPath)
        XCTAssertEqual(prefsStore.load().hardware.preferredPortPath, savedPath)
        let hello = #"{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D0"}"#
        wrongBoard.simulateIncomingLine(hello)
        XCTAssertEqual(coordinator.snapshot().connectionStatus, .offline)
        boundBoard.simulateIncomingLine(hello)
        XCTAssertEqual(coordinator.snapshot().connectionStatus, .connected)
        XCTAssertEqual(coordinator.snapshot().deviceMAC, boundMAC)
        XCTAssertEqual(prefsStore.load().hardware.preferredPortPath, newPath)
        XCTAssertEqual(prefsStore.load().hardware.boundDeviceMAC, boundMAC)
    }

    func testReconnectSkipsPortThatNeverAnswersHandshake() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let silentPort = SerialPortDescriptor(path: "/dev/cu.usbmodem101")
        let boundPort = SerialPortDescriptor(path: "/dev/cu.usbmodem201")
        let prefsStore = PreferencesStore(fileURL: tempDir.appendingPathComponent("prefs.json"))
        prefsStore.save(PulseKeyPreferences(hardware: HardwareConfig(
            preferredPortPath: silentPort.path, boundDeviceMAC: "48:CA:43:A4:CB:D0"
        )))
        let discovery = FakePortDiscovery()
        discovery.setPorts([silentPort, boundPort])
        let factory = FakeSerialConnectionFactory()
        let coordinator = PulseKeyCoordinator(
            preferencesStore: prefsStore, portDiscovery: discovery, connectionFactory: factory,
            processSampler: StubProcessSampler(), handshakePingDelay: 0.01
        )
        let timedOut = expectation(description: "Nonresponsive serial port is released")
        coordinator.onSnapshotChanged = {
            if $0.lastEventNote == "PulseKey handshake timed out" { timedOut.fulfill() }
        }

        coordinator.refreshPortsAndAutoConnect()
        let silentBoard = try XCTUnwrap(factory.lastConnection)
        XCTAssertEqual(silentBoard.portPath, silentPort.path)
        wait(for: [timedOut], timeout: 3)
        XCTAssertFalse(silentBoard.isOpen)
        XCTAssertEqual(silentBoard.sentLines.count, 1)
        XCTAssertTrue(silentBoard.sentLines.first?.contains(#""t":"ping""#) == true)

        coordinator.refreshPortsAndAutoConnect()
        let boundBoard = try XCTUnwrap(factory.lastConnection)
        XCTAssertEqual(boundBoard.portPath, boundPort.path)
        boundBoard.simulateIncomingLine(#"{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D0"}"#)
        XCTAssertEqual(coordinator.snapshot().connectionStatus, .connected)
    }

    func testSnapshotPublicationTracksDisplayChangesAndPickerVisibility() {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let prefsStore = PreferencesStore(fileURL: tempDir.appendingPathComponent("prefs.json"))
        prefsStore.save(PulseKeyPreferences(enrolledAgents: [EnrolledAgent(displayName: "Agent", processName: "agent")]))
        let sampler = StubProcessSampler()
        let agent = ProcessSample(pid: 200, pgid: 200, ppid: 1, name: "agent")
        sampler.setSamples([agent])
        let coordinator = PulseKeyCoordinator(
            preferencesStore: prefsStore, portDiscovery: FakePortDiscovery(), processSampler: sampler
        )
        let published = DispatchSemaphore(value: 0)
        coordinator.onSnapshotChanged = { _ in published.signal() }

        coordinator.refreshProcessesAndTelemetry()
        XCTAssertEqual(published.wait(timeout: .now() + 1), .success)

        let background = ProcessSample(pid: 201, pgid: 201, ppid: 1, name: "background", cpuPercent: 45)
        sampler.setSamples([agent, background])
        coordinator.refreshPortsAndAutoConnect()
        coordinator.refreshProcessesAndTelemetry()
        XCTAssertEqual(published.wait(timeout: .now() + 0.2), .timedOut)
        XCTAssertEqual(coordinator.snapshot().liveSamples, [agent, background])

        coordinator.setProcessPickerVisible(true)
        XCTAssertEqual(published.wait(timeout: .now() + 1), .success)
        coordinator.setProcessPickerVisible(false)
        coordinator.updateHardwarePreferences { $0.brightness = 55 }
        XCTAssertEqual(published.wait(timeout: .now() + 1), .success)
    }

    func testIdleSerialPulseContinuesWithoutRepublishingStableUI() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let discovery = FakePortDiscovery()
        discovery.setPorts([SerialPortDescriptor(path: "/dev/cu.usbmodem101")])
        let factory = FakeSerialConnectionFactory()
        let coordinator = PulseKeyCoordinator(
            preferencesStore: PreferencesStore(fileURL: tempDir.appendingPathComponent("prefs.json")),
            portDiscovery: discovery,
            connectionFactory: factory,
            processSampler: StubProcessSampler()
        )
        let connected = DispatchSemaphore(value: 0)
        coordinator.onSnapshotChanged = { snap in
            if snap.connectionStatus == .connected { connected.signal() }
        }
        coordinator.start(startSocketServer: false)
        defer { coordinator.stop() }
        let conn = try XCTUnwrap(factory.lastConnection)
        conn.simulateIncomingLine(#"{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D0"}"#)
        XCTAssertEqual(connected.wait(timeout: .now() + 1), .success)
        XCTAssertEqual(connected.wait(timeout: .now() + 1.2), .timedOut)
        let pulses = conn.sentLines.filter { $0.contains(#""t":"pulse""#) }
        XCTAssertGreaterThan(pulses.count, 1)
        XCTAssertTrue(pulses.allSatisfy { $0.contains(#""state":"idle""#) })

        coordinator.triggerPeakTelemetryTest()
        XCTAssertEqual(connected.wait(timeout: .now() + 1), .success)
        let deadline = Date().addingTimeInterval(1)
        while !conn.sentLines.contains(where: { $0.contains(#""agent":"SelfTest""#) }), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertTrue(conn.sentLines.contains { $0.contains(#""agent":"SelfTest""#) })
    }

    func testLaneFocusAndDualPreviewUseTheSamePulseAsSerial() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let preferences = PreferencesStore(fileURL: tempDir.appendingPathComponent("prefs.json"))
        let codex = EnrolledAgent(displayName: "Codex", processName: "codex")
        let antigravity = EnrolledAgent(displayName: "Antigravity", processName: "Antigravity")
        preferences.save(PulseKeyPreferences(enrolledAgents: [codex, antigravity]))
        let sampler = StubProcessSampler()
        sampler.setSamples([
            ProcessSample(pid: 100, pgid: 100, ppid: 1, name: "codex", cpuPercent: 40),
            ProcessSample(pid: 200, pgid: 200, ppid: 1, name: "Antigravity", cpuPercent: 15)
        ])
        let discovery = FakePortDiscovery()
        discovery.setPorts([SerialPortDescriptor(path: "/dev/cu.usbmodem101")])
        let factory = FakeSerialConnectionFactory()
        let coordinator = PulseKeyCoordinator(
            preferencesStore: preferences, portDiscovery: discovery, connectionFactory: factory,
            processSampler: sampler, windowActivator: StubWindowActivator(),
            antigravityMetadataReader: AntigravityMetadataReader(
                databaseURL: tempDir.appendingPathComponent("missing-conversations.db"))
        )
        let restored = expectation(description: "Live lanes restored")
        let activated = DispatchSemaphore(value: 0)
        let previewed = DispatchSemaphore(value: 0)
        coordinator.onSnapshotChanged = { snapshot in
            if snapshot.latestPulse.agent == "SelfTest" {
                previewed.signal()
            } else if snapshot.lastEventNote == "Dual-lane telemetry test ended" {
                restored.fulfill()
            } else if snapshot.latestPulse.displayLanes.count == 2 {
                activated.signal()
            }
        }
        coordinator.start(startSocketServer: false)
        defer { coordinator.stop() }
        let conn = try XCTUnwrap(factory.lastConnection)
        conn.simulateIncomingLine(#"{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D0"}"#)

        XCTAssertEqual(activated.wait(timeout: .now() + 2.5), .success)
        let live = coordinator.snapshot()
        XCTAssertEqual(live.laneAgentIDs, [codex.id, antigravity.id])
        XCTAssertEqual(coordinator.triggerFocusJump()?.targetPID, 100)
        let secondaryAgent = try XCTUnwrap(live.laneAgentIDs.dropFirst().first)
        XCTAssertEqual(coordinator.triggerFocusJump(agentID: secondaryAgent)?.targetPID, 200)
        coordinator.triggerDualLaneTest(durationSeconds: 0.35)
        XCTAssertEqual(previewed.wait(timeout: .now() + 1), .success)
        let demo = coordinator.snapshot()
        XCTAssertTrue(demo.laneAgentIDs.isEmpty)
        XCTAssertEqual(demo.latestPulse.displayLanes.map(\.tag), ["HYD-H", "SOL-H"])

        wait(for: [restored], timeout: 1)
        XCTAssertEqual(coordinator.snapshot().latestPulse, live.latestPulse)
        let demoLines = conn.sentLines.filter { $0.contains(#""agent":"SelfTest""#) }
        XCTAssertFalse(demoLines.isEmpty)
        for line in demoLines {
            XCTAssertLessThanOrEqual(line.utf8.count + 1, 512)
            XCTAssertTrue(line.contains(#""ecg_ms":"#))
            XCTAssertEqual(try JSONDecoder().decode(PulseMessage.self, from: Data(line.utf8)), demo.latestPulse)
        }
    }

    func testNonblockingTTYReadDistinguishesDrainedInputFromEOF() throws {
        var master: Int32 = -1
        var slave: Int32 = -1
        var name = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let result = openpty(&master, &slave, &name, nil, nil)
        try XCTSkipIf(result != 0, "Unable to allocate a test pseudo-terminal")
        defer {
            if master >= 0 { Darwin.close(master) }
            Darwin.close(slave)
        }
        let path = try XCTUnwrap(name.withUnsafeBufferPointer {
            $0.baseAddress.flatMap { String(validatingCString: $0) }
        })
        let conn = POSIXSerialConnection(portPath: path)
        defer { conn.close() }
        let received = DispatchSemaphore(value: 0)
        let disconnected = DispatchSemaphore(value: 0)
        conn.onLineReceived = { line in
            XCTAssertEqual(line, "hello")
            received.signal()
        }
        conn.onDisconnected = { _ in disconnected.signal() }
        try conn.open()

        let payload = Array("hello\n".utf8)
        XCTAssertEqual(payload.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) }, payload.count)
        XCTAssertEqual(received.wait(timeout: .now() + 1), .success)
        XCTAssertEqual(disconnected.wait(timeout: .now() + 0.2), .timedOut)

        Darwin.close(master)
        master = -1
        XCTAssertEqual(disconnected.wait(timeout: .now() + 1), .success)
    }

    func testGateSocketBridgePassthroughAndHardwareApprovalFlow() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pk-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let socketPath = tempDir.appendingPathComponent("g.sock").path
        let prefsStore = PreferencesStore(fileURL: tempDir.appendingPathComponent("prefs.json"))
        let discovery = FakePortDiscovery()
        discovery.setPorts([SerialPortDescriptor(path: "/dev/cu.usbmodem101")])
        let connFactory = FakeSerialConnectionFactory()
        let sampler = StubProcessSampler()
        let signalSender = RecordingSignalSender()
        let activator = StubWindowActivator()

        let coordinator = PulseKeyCoordinator(
            preferencesStore: prefsStore,
            portDiscovery: discovery,
            connectionFactory: connFactory,
            processSampler: sampler,
            signalSender: signalSender,
            windowActivator: activator,
            socketPath: socketPath
        )
        coordinator.start(startSocketServer: true)
        defer { coordinator.stop() }

        let fakeConn = try XCTUnwrap(connFactory.lastConnection)
        fakeConn.simulateIncomingLine(#"{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D0"}"#)

        let client = GateSocketClient(socketPath: socketPath)

        // 1. Safe command passes through immediately.
        let safeResp = try client.send(GateBridgeRequest(id: "req_safe", agent: "Codex", command: "swift test"))
        XCTAssertEqual(safeResp.outcome, .passthrough)
        XCTAssertTrue(safeResp.allowsExecution)

        // 2. High-risk command waits for hardware `gate_resp:approve`.
        let exp = expectation(description: "Gate approval received")
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private var _value: GateBridgeResponse?
            var value: GateBridgeResponse? {
                get { lock.lock(); defer { lock.unlock() }; return _value }
                set { lock.lock(); _value = newValue; lock.unlock() }
            }
        }
        let riskyBox = Box()
        DispatchQueue.global().async {
            riskyBox.value = try? client.send(
                GateBridgeRequest(
                    id: "req_force",
                    agent: "Codex",
                    command: "git push --force origin main",
                    timeoutMs: 5000
                )
            )
            exp.fulfill()
        }

        // Wait until coordinator sends `gate` over serial, then simulate physical hold approval.
        let deadline = Date().addingTimeInterval(2.0)
        while !fakeConn.sentLines.contains(where: { $0.contains("\"t\":\"gate\"") && $0.contains("req_force") }) {
            if Date() > deadline {
                XCTFail("Expected coordinator to emit gate packet over serial")
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        fakeConn.simulateIncomingLine(#"{"t":"gate_resp","v":1,"id":"req_force","decision":"approve","hold_ms":1020}"#)

        wait(for: [exp], timeout: 3.0)
        XCTAssertEqual(riskyBox.value?.outcome, .allow)
        XCTAssertEqual(riskyBox.value?.ruleID, "force_push")

        // 3. Hardware `btn:focus` activates highest-priority enrolled process.
        coordinator.updatePreferences { prefs in
            prefs.enrolledAgents = [EnrolledAgent(displayName: "Codex", processName: "codex")]
        }
        sampler.setSamples([
            ProcessSample(pid: 777, pgid: 770, ppid: 1, name: "codex", cpuPercent: 30.0)
        ])
        coordinator.refreshProcessesAndTelemetry()
        fakeConn.simulateIncomingLine(#"{"t":"btn","v":1,"action":"focus"}"#)
        XCTAssertEqual(activator.activatedPIDs, [777])

        // 4. Hardware unplug freezes enrolled PGID 770, and high-risk gate fails closed while offline.
        discovery.setPorts([])
        fakeConn.simulateHardwareUnplug()
        XCTAssertEqual(signalSender.events.last?.pgid, 770)
        XCTAssertEqual(signalSender.events.last?.signal, SIGSTOP)

        let offlineResp = try client.send(
            GateBridgeRequest(id: "req_offline", agent: "Codex", command: "rm -rf /tmp/bad")
        )
        XCTAssertEqual(offlineResp.outcome, .hardwareOffline)
        XCTAssertFalse(offlineResp.allowsExecution)

        // 5. Replug into another USB port; verified MAC resumes PGID 770 with SIGCONT.
        let repluggedPath = "/dev/cu.usbmodem201"
        discovery.setPorts([SerialPortDescriptor(path: repluggedPath)])
        coordinator.refreshPortsAndAutoConnect()
        let repluggedConn = try XCTUnwrap(connFactory.lastConnection)
        XCTAssertEqual(repluggedConn.portPath, repluggedPath)
        repluggedConn.simulateIncomingLine(#"{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D0"}"#)
        XCTAssertEqual(signalSender.events.last?.pgid, 770)
        XCTAssertEqual(signalSender.events.last?.signal, SIGCONT)
    }

    func testHandshakeGateBlocksOnlineStateTelemetryAndUnplugFreezeUntilHello() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pk-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let socketPath = tempDir.appendingPathComponent("g.sock").path
        let prefsStore = PreferencesStore(fileURL: tempDir.appendingPathComponent("prefs.json"))
        let discovery = FakePortDiscovery()
        discovery.setPorts([SerialPortDescriptor(path: "/dev/cu.usbmodem101")])
        let connFactory = FakeSerialConnectionFactory()
        let sampler = StubProcessSampler()
        sampler.setSamples([ProcessSample(pid: 777, pgid: 770, ppid: 1, name: "codex", cpuPercent: 25.0)])
        let signalSender = RecordingSignalSender()

        let coordinator = PulseKeyCoordinator(
            preferencesStore: prefsStore,
            portDiscovery: discovery,
            connectionFactory: connFactory,
            processSampler: sampler,
            signalSender: signalSender,
            windowActivator: StubWindowActivator(),
            socketPath: socketPath,
            handshakePingDelay: 0.05
        )
        coordinator.updatePreferences {
            $0.enrolledAgents = [EnrolledAgent(displayName: "Codex", processName: "codex")]
        }
        coordinator.start(startSocketServer: true)
        defer { coordinator.stop() }

        let fakeConn = try XCTUnwrap(connFactory.lastConnection)

        // Before `hello`, status must remain offline and no `cfg` or `pulse` may be emitted immediately.
        XCTAssertEqual(coordinator.snapshot().connectionStatus, .offline)
        XCTAssertFalse(fakeConn.sentLines.contains(where: { $0.contains("\"t\":\"cfg\"") }))
        XCTAssertFalse(fakeConn.sentLines.contains(where: { $0.contains("\"t\":\"pulse\"") }))
        XCTAssertTrue(coordinator.updateHardwarePreferences { $0.welcomeMessage = "Bench ready" })
        XCTAssertEqual(prefsStore.load().hardware.welcomeMessage, "Bench ready")
        XCTAssertFalse(fakeConn.sentLines.contains(where: { $0.contains("\"t\":\"cfg\"") }))

        // Gate request before `hello` must be treated as hardwareOffline.
        let client = GateSocketClient(socketPath: socketPath)
        let preHelloResp = try client.send(GateBridgeRequest(id: " ", agent: "Codex", command: "rm -rf /tmp/x"))
        XCTAssertEqual(preHelloResp.outcome, .hardwareOffline)
        XCTAssertFalse(preHelloResp.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        // Wait briefly past handshakePingDelay to verify one fallback `ping` is sent.
        let pingDeadline = Date().addingTimeInterval(1.0)
        while !fakeConn.sentLines.contains(where: { $0.contains("\"t\":\"ping\"") }) {
            if Date() > pingDeadline {
                XCTFail("Expected fallback handshake ping after handshakePingDelay")
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }

        // Disconnecting before `hello` must NOT trigger unplug soft-freeze.
        let port = try XCTUnwrap(discovery.availableUSBModemPorts().first)
        discovery.setPorts([])
        fakeConn.simulateHardwareUnplug()
        XCTAssertTrue(signalSender.events.isEmpty)
        coordinator.refreshPortsAndAutoConnect()

        // Reconnect and complete `hello` -> now `.connected` and `cfg` is transmitted.
        discovery.setPorts([port])
        coordinator.refreshPortsAndAutoConnect()
        let secondConn = try XCTUnwrap(connFactory.lastConnection)
        secondConn.simulateIncomingLine(#"{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D0"}"#)
        XCTAssertEqual(coordinator.snapshot().connectionStatus, .connected)
        let handshakeConfig = try XCTUnwrap(secondConn.sentLines.first { $0.contains("\"t\":\"cfg\"") })
        XCTAssertEqual(try JSONDecoder().decode(ConfigMessage.self, from: Data(handshakeConfig.utf8)).welcome,
                       "Bench ready")

        XCTAssertTrue(coordinator.updateHardwarePreferences { $0.welcomeMessage = "" })
        let savedConfig = try XCTUnwrap(secondConn.sentLines.last { $0.contains("\"t\":\"cfg\"") })
        XCTAssertEqual(try JSONDecoder().decode(ConfigMessage.self, from: Data(savedConfig.utf8)).welcome, "")
        XCTAssertEqual(prefsStore.load().hardware.welcomeMessage, "")

        // A failed local save must not send a welcome the Mac cannot restore.
        try FileManager.default.removeItem(at: prefsStore.fileURL)
        try FileManager.default.createDirectory(at: prefsStore.fileURL, withIntermediateDirectories: false)
        let configCount = secondConn.sentLines.filter { $0.contains("\"t\":\"cfg\"") }.count
        XCTAssertFalse(coordinator.updateHardwarePreferences { $0.welcomeMessage = "Not saved" })
        XCTAssertEqual(coordinator.currentPreferences().hardware.welcomeMessage, "")
        XCTAssertEqual(secondConn.sentLines.filter { $0.contains("\"t\":\"cfg\"") }.count, configCount)
    }

    func testManualDisconnectSuppressesAutoReconnectAndHardwareSlidersSkipProcessSampling() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pk-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let prefsStore = PreferencesStore(fileURL: tempDir.appendingPathComponent("prefs.json"))
        let discovery = FakePortDiscovery()
        discovery.setPorts([SerialPortDescriptor(path: "/dev/cu.usbmodem101")])
        let connFactory = FakeSerialConnectionFactory()
        let sampler = StubProcessSampler()
        sampler.setSamples([ProcessSample(pid: 777, pgid: 770, ppid: 1, name: "codex", cpuPercent: 25.0)])
        let signalSender = RecordingSignalSender()

        let coordinator = PulseKeyCoordinator(
            preferencesStore: prefsStore,
            portDiscovery: discovery,
            connectionFactory: connFactory,
            processSampler: sampler,
            signalSender: signalSender,
            windowActivator: StubWindowActivator(),
            socketPath: tempDir.appendingPathComponent("g.sock").path
        )
        coordinator.updatePreferences {
            $0.enrolledAgents = [EnrolledAgent(displayName: "Codex", processName: "codex")]
        }
        coordinator.start(startSocketServer: false)
        defer { coordinator.stop() }

        let conn1 = try XCTUnwrap(connFactory.lastConnection)
        conn1.simulateIncomingLine(#"{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D0"}"#)
        conn1.simulateIncomingLine(#"{"t":"pong","v":1,"ts":1,"fps":60}"#)
        XCTAssertEqual(coordinator.snapshot().deviceMAC, "48:CA:43:A4:CB:D0")
        XCTAssertEqual(coordinator.snapshot().boardFPS, 60)

        // Hardware slider updates must not invoke the process sampler.
        let callsBeforeSlider = sampler.sampleCallCount
        coordinator.updateHardwarePreferences { $0.brightness = 55 }
        XCTAssertEqual(sampler.sampleCallCount, callsBeforeSlider)
        XCTAssertTrue(conn1.sentLines.contains(where: { $0.contains("\"brightness\":55") }))

        // Manual disconnect clears device metadata and suppresses 1s auto-reconnect while cable stays plugged.
        coordinator.disconnectManually()
        let snapAfterManual = coordinator.snapshot()
        XCTAssertEqual(snapAfterManual.connectionStatus, .offline)
        XCTAssertNil(snapAfterManual.deviceMAC)
        XCTAssertNil(snapAfterManual.firmwareVersion)
        XCTAssertNil(snapAfterManual.boardFPS)

        coordinator.refreshPortsAndAutoConnect(clearManualSuppression: false)
        XCTAssertTrue(connFactory.lastConnection === conn1)

        // Physical unplug followed by replug clears suppression and auto-connects again.
        discovery.setPorts([])
        coordinator.refreshPortsAndAutoConnect(clearManualSuppression: false)
        discovery.setPorts([SerialPortDescriptor(path: "/dev/cu.usbmodem101")])
        coordinator.refreshPortsAndAutoConnect(clearManualSuppression: false)
        let conn2 = try XCTUnwrap(connFactory.lastConnection)
        XCTAssertFalse(conn2 === conn1)
        conn2.simulateIncomingLine(#"{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D0"}"#)

        // Write error during send must trigger unplug freeze ONCE and preserve unplug freeze note.
        conn2.failNextSendError = SerialTransportError.writeFailed(errnoCode: EIO)
        let gateExp = expectation(description: "Gate fails cleanly when write fails")
        coordinator.handleGateSocketRequest(
            GateBridgeRequest(id: "req_write_fail", agent: "Codex", command: "rm -rf /tmp/fail")
        ) { resp in
            XCTAssertEqual(resp.outcome, .hardwareOffline)
            gateExp.fulfill()
        }
        wait(for: [gateExp], timeout: 2.0)

        let snapAfterWriteFail = coordinator.snapshot()
        XCTAssertEqual(snapAfterWriteFail.connectionStatus, .frozen)
        XCTAssertNil(snapAfterWriteFail.activeGate)
        XCTAssertEqual(snapAfterWriteFail.lastEventNote, "Unplugged: froze 1 group(s)")
    }
}
