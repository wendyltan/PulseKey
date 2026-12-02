import Foundation
import SQLite3
import XCTest
@testable import PulseKeyCore

final class MultiLaneTests: XCTestCase {
    func testHarnessTreesDriveDistinctLanesAndSemanticColors() {
        let agents = ["Codex", "Antigravity", "codex-cli", "DSH"].map {
            EnrolledAgent(displayName: $0, processName: $0)
        }
        let radar = ProcessRadar()
        let now = Date()
        let samples = [
            ProcessSample(pid: 10, pgid: 10, ppid: 1, name: "Codex"),
            ProcessSample(pid: 11, pgid: 10, ppid: 10, name: "worker", cpuPercent: 80),
            ProcessSample(pid: 20, pgid: 20, ppid: 1, name: "Antigravity", cpuPercent: 10),
            ProcessSample(pid: 30, pgid: 30, ppid: 1, name: "codex-cli", cpuPercent: 8),
            ProcessSample(pid: 40, pgid: 40, ppid: 1, name: "DSH", cpuPercent: 4)
        ]
        let statuses = radar.evaluate(enrolledAgents: agents, samples: samples,
                                      isSystemFrozen: false, exclusionPolicy: ExclusionPolicy(), now: now)
        let telemetry = radar.buildTelemetry(statuses: statuses, isSystemFrozen: false, hasActiveGate: false)
        let lanes = telemetry.pulse.lanes ?? []
        XCTAssertEqual(lanes.map(\.tag), ["CDX", "AGY", "CDX"])
        XCTAssertEqual(lanes[0].color, "#10B981")
        XCTAssertEqual(lanes[1].color, "#A855F7")
        XCTAssertEqual(Set(lanes.map(\.color)).count, 3)
        XCTAssertGreaterThan(lanes[0].bpm, lanes[1].bpm)
        XCTAssertGreaterThan(lanes[0].amp, lanes[1].amp)
        XCTAssertEqual(telemetry.laneAgentIDs, agents.prefix(3).map(\.id))

        let quiet = samples.map {
            ProcessSample(pid: $0.pid, pgid: $0.pgid, ppid: $0.ppid, name: $0.name)
        }
        let waiting = radar.evaluate(enrolledAgents: agents, samples: quiet,
                                     isSystemFrozen: false, exclusionPolicy: ExclusionPolicy(),
                                     now: now.addingTimeInterval(1))
        let waitingLanes = radar.buildTelemetry(statuses: waiting, isSystemFrozen: false,
                                                hasActiveGate: false).pulse.lanes ?? []
        XCTAssertEqual(waitingLanes.first?.color, "#F59E0B")
        XCTAssertEqual(Set(waitingLanes.map(\.color)).count, 3)
    }

    func testSynchronizedSweepAndPhaseMatchFirmwareVectors() {
        let hydrogen = PulseLane(tag: "HYD-H", color: "#00E5FF", bpm: 118, amp: 0.88, state: .running)
        let sol = PulseLane(tag: "SOL-H", color: "#10B981", bpm: 106, amp: 0.76, state: .running)
        let firstPeak = ECGSignal(lane: hydrogen, laneIndex: 0, clockMilliseconds: 150)
        XCTAssertEqual(firstPeak.headX, 14.4, accuracy: 0.01)
        XCTAssertGreaterThan(firstPeak.deflection(pixelsBehindHead: 0), 0.85)
        let secondPeak = ECGSignal(lane: sol, laneIndex: 1, clockMilliseconds: 545)
        XCTAssertEqual(secondPeak.headX, 52.32, accuracy: 0.01)
        XCTAssertGreaterThan(secondPeak.deflection(pixelsBehindHead: 0), 0.70)
        let wrapping = ECGSignal(lane: sol, laneIndex: 1, clockMilliseconds: 960_545)
        XCTAssertEqual(secondPeak, wrapping)
    }

    func testChangingBPMKeepsTheCurrentWavePhase() {
        func pulse(bpm: Int) -> PulseMessage {
            PulseMessage(agent: "Codex", state: .running, bpm: bpm, amp: 0.88,
                         color: "#10B981", dots: [2], msg: "RUN: codex")
        }
        let clock = 150
        let previous = pulse(bpm: 118)
        let faster = pulse(bpm: 137).preservingPhase(from: previous, clockMilliseconds: clock)
        let initial = ECGSignal(lane: previous.displayLanes[0], laneIndex: 0, clockMilliseconds: clock)
        let updated = ECGSignal(lane: faster.displayLanes[0], laneIndex: 0, clockMilliseconds: clock,
                                phaseOffset: faster.phase?.first)
        XCTAssertEqual(faster.phase, [57_150])
        XCTAssertEqual(initial.deflection(pixelsBehindHead: 0), updated.deflection(pixelsBehindHead: 0), accuracy: 1e-6)
    }

    func testT3MetadataPollRequiresLiveEnabledEnrollmentAndThrottles() {
        let enrolled = EnrolledAgent(displayName: "T3", processName: "T3 Code")
        var disabled = enrolled
        disabled.isEnabled = false
        let other = EnrolledAgent(displayName: "T3 Code", processName: "UnrelatedProcess")
        func status(_ agent: EnrolledAgent, pid: Int32?) -> AgentLiveStatus {
            AgentLiveStatus(agent: agent, matchingPIDs: pid.map { [$0] } ?? [],
                            matchingPGIDs: [], totalCPUPercent: 0, state: .idle, statusDetail: "")
        }
        var poll = T3MetadataPoll()
        let start = DispatchTime(uptimeNanoseconds: 1)
        let metadata = [T3ActiveThread(provider: "codex", model: "gpt-6.2-sol", effort: "high")]
        var reads = 0
        var nextResult: [T3ActiveThread]? = metadata
        func read() -> [T3ActiveThread]? { reads += 1; return nextResult }
        XCTAssertTrue(poll.update(statuses: [status(disabled, pid: 10), status(enrolled, pid: nil),
                                             status(other, pid: 11)], now: start, read: read).isEmpty)
        XCTAssertEqual(reads, 0)
        let live = [status(enrolled, pid: 10)]
        XCTAssertEqual(poll.update(statuses: live, now: start, read: read), metadata)
        XCTAssertEqual(poll.update(statuses: live, now: start + .milliseconds(500), read: read), metadata)
        XCTAssertEqual(reads, 1)
        // Transient SQLITE_BUSY (nil) retains cached threads without flickering to empty
        nextResult = nil
        XCTAssertEqual(poll.update(statuses: live, now: start + .seconds(1), read: read), metadata)
        XCTAssertEqual(reads, 2)
        nextResult = metadata
        XCTAssertTrue(poll.update(statuses: [], now: start + .seconds(2), read: read).isEmpty)
        XCTAssertEqual(reads, 2)
    }

    func testT3ReadOnlyFixtureSplitsRunningThreadsAndPreservesHarnessFocus() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dbURL = directory.appendingPathComponent("statev2.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        let schema = #"""
            CREATE TABLE orchestration_v2_projection_threads(thread_id TEXT PRIMARY KEY, payload_json TEXT);
            CREATE TABLE orchestration_v2_projection_runs(thread_id TEXT, ordinal INTEGER, provider TEXT, status TEXT, payload_json TEXT);
            INSERT INTO orchestration_v2_projection_threads VALUES
                ('a', '{}'), ('b', '{"modelSelection":{"model":"gpt-6.2-sol","options":{"thought_level":"high"}}}'),
                ('c', '{}'), ('d', '{"modelSelection":{"model":"stale-model"}}');
            INSERT INTO orchestration_v2_projection_runs VALUES
                ('a', 1, 'antigravity', 'running', '{}'),
                ('a', 2, 'antigravity', 'running', '{"modelSelection":{"model":"gemini-4-hydrogen","options":[{"id":"effort","value":"high"}]}}'),
                ('b', 1, 'codex', 'running', '{"modelSelection":{"options":[{"id":"unrelated","value":true}]}}'),
                ('c', 1, 'claude', 'completed', '{}'),
                ('d', 1, 'codex', 'running', '{}'),
                ('d', 2, 'codex', 'completed', '{}'),
                ('orphan', 1, 'codex', 'running', '{}');
            """#
        let fixtureResult = sqlite3_exec(db, schema, nil, nil, nil)
        sqlite3_close(db)
        XCTAssertEqual(fixtureResult, SQLITE_OK)
        let original = try Data(contentsOf: dbURL)
        let threads = T3MetadataReader(databaseURL: dbURL).runningThreads()
        XCTAssertEqual(threads.map(\.model), ["gemini-4-hydrogen", "gpt-6.2-sol"])
        XCTAssertEqual(threads.map(\.provider), ["antigravity", "codex"])
        XCTAssertEqual(threads.map(\.effort), ["high", "high"])
        XCTAssertEqual(try Data(contentsOf: dbURL), original)
        XCTAssertTrue(T3MetadataReader(databaseURL: directory.appendingPathComponent("missing")).runningThreads().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("missing").path))

        let t3 = EnrolledAgent(displayName: "My harness", processName: "T3 Code (Beta)",
                               bundleIdentifier: "com.t3tools.t3code")
        let status = AgentLiveStatus(agent: t3, matchingPIDs: [42], matchingPGIDs: [42],
                                     totalCPUPercent: 24, state: .idle, statusDetail: "IDLE")
        let telemetry = ProcessRadar().buildTelemetry(statuses: [status], isSystemFrozen: false,
                                                       hasActiveGate: false, t3Threads: threads)
        let lanes = telemetry.pulse.lanes ?? []
        XCTAssertEqual(lanes.map(\.tag), ["HYD-H", "SOL-H"])
        XCTAssertEqual(lanes.map(\.color), ["#00E5FF", "#10B981"])
        XCTAssertEqual(lanes.map(\.state), [.running, .running])
        XCTAssertNotEqual(lanes[0].bpm, lanes[1].bpm)
        XCTAssertEqual(telemetry.laneAgentIDs, [t3.id, t3.id])
        XCTAssertEqual(telemetry.pulse.msg, "RUN: gemini-4-hydrogen high")
    }
}
