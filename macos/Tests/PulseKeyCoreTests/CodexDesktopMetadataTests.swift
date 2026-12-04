import Foundation
import SQLite3
import XCTest
@testable import PulseKeyCore

final class CodexDesktopMetadataTests: XCTestCase {
    func testFiltersSourcesAndRequiresRecentOpenTurns() throws {
        try withFixture { fixture in
            try fixture.add("work", rollout: [start(), end("task_complete", turn: "older")])
            try fixture.add("desktop", originator: "Codex Desktop", title: "云端\n任务", rollout: [start()])
            try fixture.add("t3", originator: "T3 Code", rollout: [start()])
            try fixture.add("exec", originator: "codex_exec", rollout: [start()])
            try fixture.add("archived", archived: 1, rollout: [start()])
            try fixture.add("subagent", source: #"{"subagent":"review"}"#, rollout: [start()])
            try fixture.add("padded-subagent", source: #"  {"subagent":"review"}"#, rollout: [start()])
            try fixture.add("old-row", age: 1801, rollout: [start()])
            try fixture.add("orphan", rollout: [start()], modifiedAge: 601)
            try fixture.add("missing", rollout: nil)
            try fixture.add("completed", rollout: [start(), end("task_complete")])
            try fixture.add("aborted", rollout: [start(), end("turn_aborted")])
            try fixture.add("newer-complete", rollout: [start(), end("task_complete", turn: "newer", start: 100)])
            try fixture.add("no-start", rollout: [end("task_complete")])

            let before = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).sorted()
            let threads = try XCTUnwrap(fixture.reader.readActiveThreads(now: fixture.now, includeOperations: true))
            XCTAssertEqual(threads.map(\.id), ["desktop", "work"])
            XCTAssertEqual(threads.first?.model, "gpt-6.2-sol")
            XCTAssertEqual(threads.first?.effort, "high")
            XCTAssertEqual(threads.first?.title, "云端 任务")
            XCTAssertEqual(threads.first?.startedAt, Date(timeIntervalSince1970: 99))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).sorted(), before)
        }
    }

    func testLimitsCandidateScanAndRolloutReadWindow() throws {
        try withFixture { fixture in
            try fixture.add("outside-db-window", age: 20, rollout: [start()])
            let hugeOutput = response("function_call_output", ["call_id": "huge", "output": String(repeating: "a", count: 75_000)])
            try fixture.add("start-before-tail", rollout: [start(), hugeOutput])
            try fixture.add("start-in-tail", rollout: [hugeOutput, start(), "{\"partially_written\":"])
            for index in 0..<8 {
                try fixture.add("missing-\(index)", rollout: nil)
            }
            XCTAssertEqual(fixture.reader.readActiveThreads(now: fixture.now)?.map(\.id), ["start-in-tail"])

            try fixture.sql("ALTER TABLE threads DROP COLUMN reasoning_effort;")
            XCTAssertEqual(fixture.reader.readActiveThreads(now: fixture.now), [])
            let missing = CodexDesktopMetadataReader(databaseURL: fixture.directory.appendingPathComponent("absent.db"))
            XCTAssertEqual(missing.readActiveThreads(now: fixture.now), [])
        }
    }

    func testExclusiveWALLockRetainsCachedDesktopThreadsUntilNextSuccessfulRead() throws {
        try withFixture { fixture in
            try fixture.add("running", rollout: [start()])
            var poll = MetadataPoll<[CodexDesktopThread]>(fallback: [])
            let tick = DispatchTime(uptimeNanoseconds: 1)
            func refresh(_ now: DispatchTime) -> [CodexDesktopThread] {
                poll.update(isEligible: true, now: now) { fixture.reader.readActiveThreads(now: fixture.now) }
            }
            let initial = refresh(tick)
            XCTAssertEqual(initial.map(\.id), ["running"])

            try fixture.sql("PRAGMA locking_mode=EXCLUSIVE; BEGIN EXCLUSIVE;")
            XCTAssertNil(fixture.reader.readActiveThreads(now: fixture.now))
            XCTAssertEqual(refresh(tick + .seconds(1)), initial)

            // WAL releases the exclusive lock after the writer next accesses the database.
            try fixture.sql("DELETE FROM threads; COMMIT; PRAGMA locking_mode=NORMAL; SELECT count(*) FROM threads;")
            XCTAssertEqual(refresh(tick + .seconds(2)), [])
        }
    }

    func testToolScanStopsAtTheStartOfTheActiveTurn() throws {
        try withFixture { fixture in
            try fixture.add("turns", rollout: [
                start(turn: "completed"),
                response("function_call", ["call_id": "old-completed", "name": "read_file"]),
                end("task_complete", turn: "completed"),
                start(turn: "aborted"),
                response("function_call", ["call_id": "old-aborted", "name": "read_file"]),
                end("turn_aborted", turn: "aborted"),
                start(),
                response("function_call", ["call_id": "current", "name": "read_file"])
            ])

            let threads = try XCTUnwrap(fixture.reader.readActiveThreads(now: fixture.now, includeOperations: true))
            XCTAssertEqual(threads.first?.operations.map(\.id), ["current"])
        }
    }

    func testToolStatusesAndSafeSummariesComeFromTheSameVisibleTail() throws {
        try withFixture { fixture in
            let rollout = [
                start(),
                response("custom_tool_call", ["call_id": "mcp", "name": "mcp_browser", "input": #"{"Action":"inspect"}"#]),
                response("web_search_call", ["id": "search", "action": ["queries": ["sqlite", "Swift"]]]),
                response("local_shell_call", ["id": "shell", "status": "failed", "action": ["command": ["bash", "-lc", "echo hi"]]]),
                response("function_call_output", ["call_id": "in-flight", "output": "older reused ID"]),
                response("function_call", ["call_id": "in-flight", "name": "read_file",
                                           "arguments": #"{"Path":"/tmp/main.swift"}"#]),
                response("custom_tool_call", ["call_id": "cmd", "name": "exec_command",
                                              "input": #"{"cmd":"curl -H 'Authorization: Bearer fixture-secret'"}"#]),
                response("custom_tool_call_output", ["call_id": "cmd", "output": "fixture-secret"]),
                response("function_call_output", ["call_id": "shell", "output": "ok"])
            ]
            try fixture.add("tools", rollout: rollout)
            let hidden = try XCTUnwrap(fixture.reader.readActiveThreads(now: fixture.now)?.first)
            XCTAssertEqual(hidden.operations, [])
            let visible = try XCTUnwrap(fixture.reader.readActiveThreads(now: fixture.now, includeOperations: true)?.first)
            XCTAssertEqual(visible.operations, [
                LiveConsoleOperation(id: "cmd", type: "command_execution", status: .completed,
                                     summary: "curl -H 'Authorization: •••"),
                LiveConsoleOperation(id: "in-flight", type: "file_change", status: .running, summary: "read_file · main.swift"),
                LiveConsoleOperation(id: "shell", type: "command_execution", status: .completed, summary: "bash -lc echo hi")
            ])

            let longQuery = String(repeating: "a", count: 140)
            try fixture.add("other-tools", age: 1, rollout: [
                start(),
                response("web_search_call", ["id": "web", "status": "completed", "action": ["query": longQuery]]),
                response("mcp_tool_call", ["call_id": "mcp", "status": "failed", "name": "mcp_browser",
                                           "arguments": ["Action": "inspect"]]),
                response("local_shell_call", ["id": "local", "status": "completed", "action": ["command": ["pwd"]]])
            ])
            let other = try XCTUnwrap(fixture.reader.readActiveThreads(now: fixture.now, includeOperations: true)?.last)
            XCTAssertEqual(other.operations.map(\.type), ["command_execution", "mcp_tool_call", "web_search"])
            XCTAssertEqual(other.operations.map(\.status), [.completed, .failed, .completed])
            XCTAssertEqual(other.operations.map(\.summary), ["pwd", "mcp_browser · inspect", String(longQuery.prefix(120))])
        }
    }

    func testDesktopThreadsDriveZeroCPUHeartbeatsAndReturnToWarmProcessSampling() throws {
        try withFixture { fixture in
            try fixture.add("first", rollout: [start()])
            try fixture.add("second", age: 1, model: "gpt-6.1-terra", effort: "xhigh", rollout: [start()])
            let radar = ProcessRadar()
            func evaluate(_ second: Double, cpu: Double, threads: [CodexDesktopThread]) -> AgentLiveStatus {
                radar.evaluate(enrolledAgents: [Self.agent], samples: [Self.process(cpu: cpu)],
                               isSystemFrozen: false, exclusionPolicy: ExclusionPolicy(),
                               now: fixture.now.addingTimeInterval(second), codexDesktopThreads: threads) { _ in [] }.statuses[0]
            }
            let threads = try XCTUnwrap(fixture.reader.readActiveThreads(now: fixture.now))
            let first = evaluate(0, cpu: 0, threads: threads)
            let steady = evaluate(20, cpu: 0, threads: threads)
            for status in [first, steady] {
                let pulse = radar.buildPulseMessage(statuses: [status], isSystemFrozen: false, hasActiveGate: false)
                XCTAssertEqual(pulse.state, .running)
                XCTAssertEqual(pulse.bpm, 118)
                XCTAssertEqual(pulse.msg, "RUN: SOL-H gpt-6.2")
                XCTAssertEqual(pulse.displayLanes.map(\.tag), ["SOL-H", "CDX-XH"])
                XCTAssertTrue(pulse.displayLanes.allSatisfy { $0.bpm >= 118 && $0.state == .running })
                XCTAssertTrue(pulse.displayLanes.allSatisfy { $0.tag.utf8.count <= 8 })
            }

            try fixture.add("first", rollout: [start(), end("task_complete")])
            try fixture.add("second", rollout: [start(), end("turn_aborted")])
            let stopped = try XCTUnwrap(fixture.reader.readActiveThreads(now: fixture.now))
            XCTAssertEqual(stopped, [])
            XCTAssertEqual(evaluate(21, cpu: 0, threads: stopped).state, .idle)
            _ = evaluate(21, cpu: 18, threads: threads)
            _ = evaluate(22, cpu: 18, threads: threads)
            let fallback = evaluate(23, cpu: 18, threads: stopped)
            XCTAssertEqual(fallback.totalCPUPercent, 18)
            XCTAssertEqual(fallback.state, .running)
            XCTAssertEqual(radar.buildPulseMessage(statuses: [fallback], isSystemFrozen: false, hasActiveGate: false).msg,
                           "RUN: ChatGPT 18.0%")
        }
    }

    func testPulseMessageFallsBackToProviderWhenModelSanitizesToEmpty() throws {
        try withFixture { fixture in
            for model in ["", " \t ", "模型"] {
                try fixture.add("running", model: model, rollout: [start()])
                let threads = try XCTUnwrap(fixture.reader.readActiveThreads(now: fixture.now))
                let radar = ProcessRadar()
                let statuses = radar.evaluate(enrolledAgents: [Self.agent], samples: [Self.process()],
                                              isSystemFrozen: false, exclusionPolicy: ExclusionPolicy(),
                                              now: fixture.now, codexDesktopThreads: threads) { _ in [] }.statuses
                let pulse = radar.buildPulseMessage(statuses: statuses, isSystemFrozen: false, hasActiveGate: false)
                XCTAssertEqual(pulse.msg, "RUN: CDX-H codex")
            }
        }
    }

    func testThreeProvidersShareLaneLimitAndFocusPriority() throws {
        try withFixture { fixture in
            for index in 0..<4 { try fixture.add("desktop-\(index)", age: index, rollout: [start()]) }
            let desktopThreads = try XCTUnwrap(fixture.reader.readActiveThreads(now: fixture.now))
            XCTAssertEqual(desktopThreads.count, 3)
            let t3 = EnrolledAgent(displayName: "T3 Code", processName: "T3 Code")
            let agy = EnrolledAgent(displayName: "Antigravity", processName: "Antigravity")
            let samples = [Self.process(), ProcessSample(pid: 20, pgid: 20, ppid: 1, name: t3.processName),
                           ProcessSample(pid: 30, pgid: 30, ppid: 1, name: agy.processName)]
            let t3Threads = [T3ActiveThread(provider: "antigravity", model: "gemini-4-hydrogen", effort: "high",
                                            runKey: T3RunKey(threadID: "t3", ordinal: 1))]
            let radar = ProcessRadar()
            let eligibility = ProcessRadar.metadataEligibility(enrolledAgents: [t3, agy, Self.agent], samples: samples,
                                                               isSystemFrozen: false, exclusionPolicy: ExclusionPolicy())
            XCTAssertTrue(eligibility.t3 && eligibility.antigravity && eligibility.codexDesktop)
            let statuses = radar.evaluate(enrolledAgents: [t3, agy, Self.agent], samples: samples, isSystemFrozen: false,
                                          exclusionPolicy: ExclusionPolicy(), now: fixture.now,
                                          antigravityMetadata: .available([AntigravitySession(id: "agy", state: .waiting, title: "确认")]),
                                          codexDesktopThreads: desktopThreads) { _ in t3Threads }.statuses

            let telemetry = radar.buildTelemetry(statuses: statuses, isSystemFrozen: false,
                                                 hasActiveGate: false, t3Threads: t3Threads)
            XCTAssertEqual(telemetry.laneAgentIDs, [t3.id, agy.id, Self.agent.id])
            XCTAssertEqual(telemetry.pulse.displayLanes.map(\.tag), ["HYD-H", "AGY", "SOL-H"])
            XCTAssertEqual(telemetry.pulse.state, .waiting)
            XCTAssertEqual(FocusJumpEngine().prioritizedTargets(from: statuses).first?.id, agy.id)
            XCTAssertEqual(radar.liveConsoleCards(statuses: statuses, threads: t3Threads, details: []).map(\.id),
                           ["t3:t3:1", "agy:agy", "codex-desktop:desktop-0", "codex-desktop:desktop-1", "codex-desktop:desktop-2"])
            let frame = try ProtocolCodec.encodeLine(.pulse(telemetry.pulse), ecgClockMilliseconds: 959_999)
            XCTAssertLessThanOrEqual(frame.count, 512)
            XCTAssertTrue(telemetry.pulse.msg.utf8.allSatisfy { (0x20...0x7e).contains($0) })
            XCTAssertLessThanOrEqual(telemetry.pulse.msg.utf8.count, 28)
        }
    }

    func testCoordinatorUsesInjectedReaderOnlyForEligibleDesktopAndKeepsPulseWhenHidden() throws {
        try withFixture { fixture in
            try fixture.add("visible", title: "实时会话", rollout: [
                start(), response("function_call", ["call_id": "file", "name": "read_file", "arguments": ["path": "App.swift"]])
            ])
            let preferences = PreferencesStore(fileURL: fixture.directory.appendingPathComponent("prefs.json"))
            preferences.save(PulseKeyPreferences(enrolledAgents: [Self.agent]))
            let coordinator = PulseKeyCoordinator(preferencesStore: preferences, processSampler: Sampler(),
                                                   codexDesktopMetadataReader: fixture.reader)
            XCTAssertTrue(coordinator.setLiveConsoleVisible(true, on: .popover))
            coordinator.refreshProcessesAndTelemetry()

            let snapshot = coordinator.snapshot()
            let card = try XCTUnwrap(snapshot.liveConsoleCards.first)
            XCTAssertEqual(card.id, "codex-desktop:visible")
            XCTAssertEqual(card.title, "实时会话")
            XCTAssertEqual(card.startedAt, Date(timeIntervalSince1970: 99))
            XCTAssertEqual(card.operations.map(\.summary), ["read_file · App.swift"])
            XCTAssertEqual(snapshot.latestPulse.bpm, 118)

            XCTAssertFalse(coordinator.setLiveConsoleVisible(false, on: .popover))
            coordinator.refreshProcessesAndTelemetry()
            XCTAssertTrue(coordinator.snapshot().liveConsoleCards.isEmpty)
            XCTAssertEqual(coordinator.snapshot().latestPulse.state, .running)

            func eligible(_ agents: [EnrolledAgent], samples: [ProcessSample] = [Self.process()], frozen: Bool = false) -> Bool {
                ProcessRadar.metadataEligibility(enrolledAgents: agents, samples: samples, isSystemFrozen: frozen,
                                                  exclusionPolicy: ExclusionPolicy()).codexDesktop
            }
            XCTAssertTrue(eligible([Self.agent]))
            XCTAssertFalse(eligible([]))
            XCTAssertFalse(eligible([Self.agent], samples: []))
            XCTAssertFalse(eligible([Self.agent], samples: [Self.process(stopped: true)]))
            XCTAssertFalse(eligible([Self.agent], frozen: true))
            var disabled = Self.agent
            disabled.isEnabled = false
            XCTAssertFalse(eligible([disabled]))
            XCTAssertTrue(EnrolledAgent(displayName: "Desk", processName: "codex").isCodexDesktop)
            XCTAssertFalse(EnrolledAgent(displayName: "Desk", processName: "Codex",
                                         bundleIdentifier: "com.t3tools.t3code").isCodexDesktop)
        }
    }

    private static let agent = EnrolledAgent(displayName: "ChatGPT", processName: "ChatGPT", bundleIdentifier: "com.openai.codex")

    private static func process(cpu: Double = 0, stopped: Bool = false) -> ProcessSample {
        ProcessSample(pid: 10, pgid: 10, ppid: 1, name: agent.processName, bundleIdentifier: agent.bundleIdentifier,
                      cpuPercent: cpu, isStopped: stopped, isGUIApp: true)
    }

    private struct Sampler: ProcessSampler {
        func sampleProcesses() -> [ProcessSample] { [CodexDesktopMetadataTests.process()] }
    }

    private func start(turn: String = "current") -> String {
        event("event_msg", "task_started", ["turn_id": turn, "started_at": 99])
    }

    private func end(_ type: String, turn: String = "current", start: Int? = nil) -> String {
        var payload: [String: Any] = ["turn_id": turn]
        if let start { payload["started_at"] = start }
        return event("event_msg", type, payload)
    }

    private func response(_ type: String, _ fields: [String: Any]) -> String {
        event("response_item", type, fields)
    }

    private func event(_ category: String, _ type: String, _ fields: [String: Any]) -> String {
        var payload = fields
        payload["type"] = type
        return String(decoding: try! JSONSerialization.data(withJSONObject: ["type": category, "payload": payload]), as: UTF8.self)
    }

    private struct Fixture {
        let directory: URL
        let database: OpaquePointer?
        let now: Date
        let reader: CodexDesktopMetadataReader

        func add(
            _ id: String, originator: String = "codex_work_desktop", source: String = "desktop",
            archived: Int = 0, age: Int = 0, model: String = "gpt-6.2-sol", effort: String = "high",
            title: String = "Work", rollout: [String]?, modifiedAge: TimeInterval = 0
        ) throws {
            let path = directory.appendingPathComponent("\(id).jsonl")
            if let rollout {
                try (rollout.joined(separator: "\n") + "\n").write(to: path, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-modifiedAge)],
                                                      ofItemAtPath: path.path)
            }
            let quoted = [id, path.path, originator, source, model, effort, title].map {
                "'" + $0.replacingOccurrences(of: "'", with: "''") + "'"
            }
            try sql("""
                INSERT OR REPLACE INTO threads VALUES (\(quoted[0]), \(quoted[1]), \(Int(now.timeIntervalSince1970) - age),
                    \(quoted[2]), \(quoted[3]), \(archived), \(quoted[4]), \(quoted[5]), \(quoted[6]));
                """)
        }

        func sql(_ query: String) throws {
            let result = sqlite3_exec(database, query, nil, nil, nil)
            guard result == SQLITE_OK else {
                XCTFail(String(cString: sqlite3_errmsg(database)))
                throw NSError(domain: "SQLite Fixture", code: Int(result))
            }
        }
    }

    private func withFixture(_ test: (Fixture) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("state_5.sqlite")
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        let fixture = Fixture(directory: directory, database: db, now: Date(), reader: CodexDesktopMetadataReader(databaseURL: url))
        try fixture.sql("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE threads(id TEXT PRIMARY KEY, rollout_path TEXT, updated_at INTEGER, originator TEXT,
                source TEXT, archived INTEGER, model TEXT, reasoning_effort TEXT, title TEXT);
            """)
        try test(fixture)
    }
}
