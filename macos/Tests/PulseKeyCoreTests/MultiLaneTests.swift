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
        _ = radar.evaluate(enrolledAgents: agents, samples: samples,
                           isSystemFrozen: false, exclusionPolicy: ExclusionPolicy(), now: now.addingTimeInterval(-1))
        let statuses = radar.evaluate(enrolledAgents: agents, samples: samples,
                                      isSystemFrozen: false, exclusionPolicy: ExclusionPolicy(), now: now)
        XCTAssertEqual(statuses.map(\.state), [.running, .running, .running, .idle])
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

    func testOnlyConcurrentActivitySplitsLanes() {
        let radar = ProcessRadar()
        func status(_ name: String, pid: Int32, state: AgentState) -> AgentLiveStatus {
            let agent = EnrolledAgent(displayName: name, processName: name)
            return AgentLiveStatus(agent: agent, matchingPIDs: [pid], matchingPGIDs: [pid],
                                   totalCPUPercent: 6, state: state, statusDetail: "")
        }
        let first = status("Codex", pid: 1, state: .running)
        let second = status("Antigravity (Beta)", pid: 2, state: .waiting)
        let idle = status("ChatGPT", pid: 3, state: .idle)
        let error = status("Test error", pid: 4, state: .error)
        let frozen = status("Frozen", pid: 5, state: .frozen)
        func telemetry(_ statuses: [AgentLiveStatus]) -> RadarTelemetry {
            radar.buildTelemetry(statuses: statuses, isSystemFrozen: false, hasActiveGate: false)
        }
        XCTAssertEqual(telemetry([]).pulse.displayLanes.count, 1)
        XCTAssertEqual(telemetry([idle, frozen]).pulse.displayLanes.count, 1)
        XCTAssertEqual(telemetry([first, idle, error, frozen]).laneAgentIDs, [first.id])
        XCTAssertEqual(telemetry([idle, second]).pulse.agent, "Antigravity")
        XCTAssertEqual(telemetry([first, second, idle]).laneAgentIDs, [first.id, second.id])
        XCTAssertEqual(telemetry([error, idle]).pulse.state, .error)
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

    func testT3MetadataPollThrottlesAndRetainsThreadsOnTransientLock() {
        var poll = T3MetadataPoll()
        let start = DispatchTime(uptimeNanoseconds: 1)
        let metadata = [T3ActiveThread(provider: "codex", model: "gpt-6.2-sol", effort: "high",
                                       runKey: T3RunKey(threadID: "test", ordinal: 1))]
        var reads = 0
        var nextResult: [T3ActiveThread]? = metadata
        func read() -> [T3ActiveThread]? { reads += 1; return nextResult }
        XCTAssertTrue(poll.update(isEligible: false, now: start, read: read).isEmpty)
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(poll.update(isEligible: true, now: start, read: read), metadata)
        XCTAssertEqual(poll.update(isEligible: true, now: start + .milliseconds(500), read: read), metadata)
        XCTAssertEqual(reads, 1)
        // Transient SQLITE_BUSY (nil) retains cached threads without flickering to empty
        nextResult = nil
        XCTAssertEqual(poll.update(isEligible: true, now: start + .seconds(1), read: read), metadata)
        XCTAssertEqual(reads, 2)
        nextResult = metadata
        XCTAssertTrue(poll.update(isEligible: false, now: start + .seconds(2), read: read).isEmpty)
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

        let t3 = EnrolledAgent(displayName: "T3 Code (Beta)", processName: "T3 Code (Beta)",
                               bundleIdentifier: "com.t3tools.t3code")
        let samples = [
            ProcessSample(pid: 42, pgid: 42, ppid: 1, name: "T3 Code (Beta)",
                          bundleIdentifier: "com.t3tools.t3code", cpuPercent: 60, isGUIApp: true),
            ProcessSample(pid: 43, pgid: 42, ppid: 42, name: "T3 Helper (Renderer)", cpuPercent: 95)
        ]
        let radar = ProcessRadar()
        let now = Date()
        func evaluate(_ seconds: TimeInterval, threads: [T3ActiveThread]) -> RadarTelemetry {
            let result = radar.evaluate(enrolledAgents: [t3], samples: samples, isSystemFrozen: false,
                                        exclusionPolicy: ExclusionPolicy(), now: now.addingTimeInterval(seconds)) {
                XCTAssertTrue($0)
                return threads
            }
            XCTAssertEqual(result.statuses.map(\.state), [threads.isEmpty ? .idle : .running])
            return radar.buildTelemetry(statuses: result.statuses, isSystemFrozen: false,
                                        hasActiveGate: false, t3Threads: result.threads)
        }
        let telemetry = evaluate(0, threads: threads)
        let lanes = telemetry.pulse.lanes ?? []
        XCTAssertEqual(lanes.map(\.tag), ["HYD-H", "SOL-H"])
        XCTAssertEqual(lanes.map(\.color), ["#00E5FF", "#10B981"])
        XCTAssertEqual(lanes.map(\.state), [.running, .running])
        XCTAssertNotEqual(lanes[0].bpm, lanes[1].bpm)
        XCTAssertEqual(telemetry.laneAgentIDs, [t3.id, t3.id])
        XCTAssertEqual(telemetry.laneModelLabels, ["gemini-4", "gpt-6.2"])
        XCTAssertEqual(telemetry.pulse.agent, "T3 Code")
        XCTAssertEqual(telemetry.pulse.msg, "RUN: HYD-H + SOL-H")
        XCTAssertEqual(telemetry.pulse.dots.first, 2)
        let single = evaluate(1, threads: Array(threads.suffix(1)))
        XCTAssertEqual(single.pulse.displayLanes.count, 1)
        XCTAssertEqual(single.pulse.msg, "RUN: SOL-H gpt-6.2")
        XCTAssertEqual(single.laneModelLabels, ["gpt-6.2"])
        for seconds in [2.0, 3.0] {
            let idle = evaluate(seconds, threads: [])
            XCTAssertEqual(idle.pulse.state, .idle)
            XCTAssertEqual(idle.pulse.displayLanes.count, 1)
            XCTAssertEqual(idle.pulse.msg, "IDLE: T3 Code")
            XCTAssertEqual(idle.laneModelLabels, [nil])
            XCTAssertEqual(idle.pulse.dots.first, 1)
        }

        var disabled = t3
        disabled.isEnabled = false
        let unrelated = EnrolledAgent(displayName: "T3 Code", processName: "T3 Helper (Renderer)")
        let excluded = ExclusionPolicy(userExclusions: [UserExclusionEntry(processName: t3.processName)])
        for (enrollments, processes, frozen, policy) in [
            ([disabled, unrelated], samples, false, ExclusionPolicy()),
            ([t3], [], false, ExclusionPolicy()),
            ([t3], samples, true, ExclusionPolicy()),
            ([t3], samples, false, excluded)
        ] {
            let result = radar.evaluate(enrolledAgents: enrollments, samples: processes, isSystemFrozen: frozen,
                                        exclusionPolicy: policy, now: now) {
                XCTAssertFalse($0)
                return []
            }
            XCTAssertTrue(result.threads.isEmpty)
        }
    }

    func testDualModelTickerUsesTheFullBudgetBeforeFallingBack() throws {
        let exact = t3Telemetry([
            ("antigravity", "g-4🐟-hydrogen", "high"),
            ("codex", "gpt-6-sol", "high")
        ])
        XCTAssertEqual(exact.pulse.msg, "RUN: HYD-H g-4 + SOL-H gpt-6")
        XCTAssertEqual(exact.pulse.msg.utf8.count, 28)

        let overflow = t3Telemetry([
            ("antigravity", "g-4-hydrogen", "high"),
            ("codex", "gpt-6x-sol", "high")
        ])
        XCTAssertEqual(overflow.pulse.msg, "RUN: HYD-H + SOL-H")

        for telemetry in [exact, overflow] {
            let line = try ProtocolCodec.encodeLine(.pulse(telemetry.pulse), ecgClockMilliseconds: 959_999)
            XCTAssertLessThanOrEqual(line.count, 512)
            XCTAssertEqual(line.last, 0x0A)
            XCTAssertEqual(try JSONDecoder().decode(PulseMessage.self, from: line), telemetry.pulse)
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: line) as? [String: Any])
            let lanes = try XCTUnwrap(fields["lanes"] as? [[String: Any]])
            let wireLaneKeys: Set<String> = ["tag", "color", "bpm", "amp", "state"]
            XCTAssertEqual(lanes.map { Set($0.keys) }, [wireLaneKeys, wireLaneKeys])
        }
    }

    func testThreeOrMoreThreadsShowTwoTagsAndTheRemainingVisibleCount() {
        let models: [(String, String?, String?)] = [
            ("antigravity", "gemini-4-hydrogen", "high"), ("codex", "gpt-6.2-sol", "high"),
            ("claude", "claude-opus", "medium"), ("codex", "gpt-6.1-sol", "low")
        ]
        for count in [3, 4] {
            let telemetry = t3Telemetry(Array(models.prefix(count)))
            XCTAssertEqual(telemetry.pulse.displayLanes.map(\.tag), ["HYD-H", "SOL-H", "CLD-M"])
            XCTAssertEqual(telemetry.laneModelLabels, ["gemini-4", "gpt-6.2", "claude-opus"])
            XCTAssertEqual(telemetry.pulse.msg, "RUN: HYD-H + SOL-H (+1)")
        }

        let wideTags = t3Telemetry([
            ("abcdefgh", nil, nil), ("ijklmnop", nil, nil), ("qrstuvwx", nil, nil)
        ])
        XCTAssertEqual(wideTags.pulse.msg, "RUN: ABCDEFGH+IJKLMNOP (+1)")
        XCTAssertLessThanOrEqual(wideTags.pulse.msg.utf8.count, 28)
    }

    private func t3Telemetry(_ models: [(provider: String, model: String?, effort: String?)]) -> RadarTelemetry {
        let t3 = EnrolledAgent(displayName: "T3 Code", processName: "T3 Code", bundleIdentifier: "com.t3tools.t3code")
        let status = AgentLiveStatus(agent: t3, matchingPIDs: [42], matchingPGIDs: [42],
                                     totalCPUPercent: 20, state: .running, statusDetail: "")
        let threads = models.enumerated().map { index, selection in
            T3ActiveThread(provider: selection.provider, model: selection.model, effort: selection.effort,
                           runKey: T3RunKey(threadID: "thread-\(index)", ordinal: 1))
        }
        return ProcessRadar().buildTelemetry(statuses: [status], isSystemFrozen: false, hasActiveGate: false,
                                             t3Threads: threads)
    }
}
