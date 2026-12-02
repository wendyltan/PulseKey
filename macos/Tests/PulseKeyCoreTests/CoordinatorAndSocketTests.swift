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
    private(set) var sentLines: [String] = []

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
        if openState, let line = String(data: data, encoding: .utf8) {
            sentLines.append(line.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        lock.unlock()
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

    func sampleProcesses() -> [ProcessSample] {
        lock.lock()
        defer { lock.unlock() }
        return samples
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

        // 5. Replug with verified MAC resumes PGID 770 with SIGCONT.
        discovery.setPorts([SerialPortDescriptor(path: "/dev/cu.usbmodem101")])
        coordinator.refreshPortsAndAutoConnect()
        let repluggedConn = try XCTUnwrap(connFactory.lastConnection)
        repluggedConn.simulateIncomingLine(#"{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D0"}"#)
        XCTAssertEqual(signalSender.events.last?.pgid, 770)
        XCTAssertEqual(signalSender.events.last?.signal, SIGCONT)
    }
}
