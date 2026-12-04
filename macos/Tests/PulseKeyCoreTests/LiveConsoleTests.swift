import Foundation
import SQLite3
import XCTest
@testable import PulseKeyCore

final class LiveConsoleTests: XCTestCase {
    func testReadOnlyConsoleMatchesCurrentRunAndReturnsThreeSafeRows() throws {
        try withDatabase(Self.schema) { url, db in
            try sql(db, #"""
                INSERT INTO orchestration_v2_projection_threads VALUES
                  ('a', 'Ship console', '2026-12-01T09:00:00Z', '2026-12-02T08:00:00Z', '{}'),
                  ('b', '', NULL, '2026-12-02T08:00:00Z', '{"title":"Fallback title"}'),
                  ('c', 'Finished', NULL, NULL, '{}');
                INSERT INTO orchestration_v2_projection_runs VALUES
                  ('old', 'a', 1, 'codex', 'completed', NULL, '{}'),
                  ('current', 'a', 2, 'codex', 'running', '2026-12-02T07:00:00Z',
                    '{"startedAt":"2026-12-02T07:30:00.000Z","modelSelection":{"model":"gpt-6.2-sol","options":{"effort":"high"}}}'),
                  ('hyd', 'b', 1, 'antigravity', 'running', NULL, '{}'),
                  ('done', 'c', 1, 'codex', 'completed', NULL, '{}');
                INSERT INTO orchestration_v2_projection_turn_items VALUES
                  ('old-row', 'a', 'old', 9, 'command_execution', 'running', '2026-12-04', '{"input":"old command"}'),
                  ('chat', 'a', 'current', 9, 'user_message', 'completed', '2026-12-04', '{"text":"not a tool"}'),
                  ('one', 'a', 'current', 1, 'reasoning', 'completed', '2026-12-02', '{"text":"private"}'),
                  ('two', 'a', 'current', 2, 'file_change', 'failed', '2026-12-02', '{"fileName":"Sources/App.swift"}'),
                  ('three', 'a', 'current', 3, 'dynamic_tool', 'completed', '2026-12-03',
                    '{"toolName":"view_file","input":{"Path":"Tests/App.swift"},"output":"private"}'),
                  ('four', 'a', 'current', 4, 'command_execution', 'in_progress', '2026-12-03',
                    '{"input":"swift test --package-path macos\nprivate later line","output":"private"}'),
                  ('hyd-op', 'b', 'hyd', 1, 'command_execution', 'failed', '2026-12-03',
                    '{"input":"run API_KEY=secret-value"}'),
                  ('hyd-tool', 'b', 'hyd', 0, 'tool_call', 'completed', '2026-12-02',
                    '{"name":"read_file","input":{"path":"source\u001b\n"}}');
                """#)
            let original = try Data(contentsOf: url)
            let reader = T3MetadataReader(databaseURL: url)
            let threads = reader.runningThreads()
            let details = try XCTUnwrap(reader.readLiveDetails(for: threads))
            XCTAssertEqual(details.map(\.title), ["Ship console", "Fallback title"])
            let start = try XCTUnwrap(details[0].startedAt)
            let expected = try Date.ISO8601FormatStyle().parse("2026-12-02T07:30:00Z")
            XCTAssertEqual(start, expected)
            XCTAssertEqual(details[1].startedAt, try Date.ISO8601FormatStyle().parse("2026-12-02T08:00:00Z"))
            XCTAssertEqual(details[0].operations.map(\.id), ["four", "three", "two"])
            XCTAssertEqual(details[0].operations.map(\.status), [.running, .completed, .failed])
            XCTAssertEqual(details[0].operations.map(\.summary), [
                "swift test --package-path macos", "view_file · Tests/App.swift", "Sources/App.swift"
            ])
            XCTAssertEqual(details[1].operations.map(\.summary), ["run •••", "read_file · source"])
            XCTAssertEqual(try Data(contentsOf: url), original)
        }
    }

    func testBusyRetainsDetailsAndClosingStopsReadsUntilReopened() throws {
        try withDatabase(Self.schema) { url, db in
            try sql(db, """
                INSERT INTO orchestration_v2_projection_threads VALUES ('a', 'Still running', NULL, NULL, '{}');
                INSERT INTO orchestration_v2_projection_runs VALUES ('run', 'a', 1, 'codex', 'running', NULL, '{}');
                """)
            let reader = T3MetadataReader(databaseURL: url)
            let threads = reader.runningThreads()
            let firstDetails = try XCTUnwrap(reader.readLiveDetails(for: threads))
            XCTAssertEqual(firstDetails.count, 1)
            var poll = LiveConsolePoll()
            var reads = 0
            let start = DispatchTime(uptimeNanoseconds: 1)
            func update(threads: [T3ActiveThread], now: DispatchTime) -> [T3ThreadDetail] {
                let plan = poll.prepareRead(threads: threads, sessions: [], now: now)
                guard plan.shouldRead else { return plan.cached.t3 }
                reads += 1
                return poll.commit(t3: reader.readLiveDetails(for: threads), antigravity: [:],
                                   threads: threads, sessions: []).t3
            }
            XCTAssertEqual(update(threads: threads, now: start), [])
            XCTAssertEqual(reads, 0)
            poll.setVisible(true, on: .popover)
            XCTAssertEqual(update(threads: threads, now: start), firstDetails)
            poll.setVisible(true, on: .floatingWindow)
            poll.setVisible(false, on: .popover)
            XCTAssertTrue(poll.isVisible)
            try sql(db, "BEGIN EXCLUSIVE")
            XCTAssertNil(reader.readLiveDetails(for: threads))
            XCTAssertEqual(update(threads: threads, now: start + .seconds(1)), firstDetails)
            try sql(db, "COMMIT")
            poll.setVisible(false, on: .floatingWindow)
            XCTAssertFalse(poll.isVisible)
            XCTAssertEqual(update(threads: threads, now: start + .milliseconds(1_100)), [])
            XCTAssertEqual(reads, 2)
            poll.setVisible(true, on: .popover)
            XCTAssertEqual(update(threads: threads, now: start + .milliseconds(1_200)), [])
            XCTAssertEqual(reads, 2)
            XCTAssertEqual(update(threads: threads, now: start + .seconds(2)), firstDetails)
            XCTAssertEqual(reads, 3)
            let replacement = T3ActiveThread(provider: "codex", model: nil, effort: nil,
                                              runKey: T3RunKey(threadID: "a", ordinal: 2))
            XCTAssertEqual(update(threads: [replacement],
                                       now: start + .milliseconds(2_100)), [])
            XCTAssertEqual(reads, 3)
        }
    }

    func testReaderDegradesWhenTurnItemColumnsAreMissingOrPayloadIsInvalid() throws {
        try withDatabase(Self.schema) { url, db in
            try sql(db, """
                INSERT INTO orchestration_v2_projection_threads VALUES ('a', 'Older schema', NULL, NULL, '{}');
                INSERT INTO orchestration_v2_projection_runs VALUES ('run', 'a', 1, 'codex', 'running', NULL, '{}');
                DROP TABLE orchestration_v2_projection_turn_items;
                """)
            let reader = T3MetadataReader(databaseURL: url)
            let threads = reader.runningThreads()
            XCTAssertEqual(reader.readLiveDetails(for: threads)?.first?.title, "Older schema")
            XCTAssertEqual(reader.readLiveDetails(for: threads)?.first?.operations, [])
            try sql(db, """
                CREATE TABLE orchestration_v2_projection_turn_items(thread_id TEXT, type TEXT, payload_json TEXT);
                INSERT INTO orchestration_v2_projection_turn_items VALUES ('a', 'reasoning', 'invalid');
                INSERT INTO orchestration_v2_projection_turn_items VALUES ('a', 'command_execution',
                    json_object('input', 'swift test ' || hex(zeroblob(300))));
                """)
            let operations = try XCTUnwrap(reader.readLiveDetails(for: threads)?.first?.operations)
            let reasoning = try XCTUnwrap(operations.first { $0.type == "reasoning" })
            XCTAssertEqual(reasoning.status, .unknown)
            XCTAssertEqual(reasoning.summary, "reasoning")
            XCTAssertEqual(operations.first { $0.type == "command_execution" }?.summary.count, 120)
        }
    }

    func testCoordinatorKeepsECGRunningAfterBothConsoleWindowsClose() throws {
        try withDatabase(Self.schema) { url, db in
            try sql(db, #"""
                INSERT INTO orchestration_v2_projection_threads VALUES ('a', 'Console test', NULL, NULL, '{}');
                INSERT INTO orchestration_v2_projection_runs VALUES ('run', 'a', 1, 'antigravity', 'running', NULL,
                    '{"modelSelection":{"model":"gemini-4-hydrogen","options":{"effort":"high"}}}');
                INSERT INTO orchestration_v2_projection_turn_items VALUES
                    ('item', 'a', 'run', 1, 'command_execution', 'running', '2026-12-02T10:00:00Z', '{"input":"swift test"}');
                """#)
            let agent = EnrolledAgent(displayName: "T3 Code (Beta)", processName: "T3 Code (Beta)",
                                      bundleIdentifier: "com.t3tools.t3code")
            let preferences = PreferencesStore(fileURL: url.deletingLastPathComponent().appendingPathComponent("prefs.json"))
            preferences.save(PulseKeyPreferences(enrolledAgents: [agent]))
            let sampler = T3RootSampler(bundleIdentifier: agent.bundleIdentifier)
            let coordinator = PulseKeyCoordinator(preferencesStore: preferences, processSampler: sampler,
                                                  windowActivator: TestActivator(),
                                                  t3MetadataReader: T3MetadataReader(databaseURL: url))
            coordinator.refreshProcessesAndTelemetry()
            XCTAssertTrue(coordinator.snapshot().liveConsoleCards.isEmpty)
            XCTAssertEqual(coordinator.snapshot().latestPulse.state, .running)

            XCTAssertTrue(coordinator.setLiveConsoleVisible(true, on: .popover))
            coordinator.refreshProcessesAndTelemetry()
            let card = try XCTUnwrap(coordinator.snapshot().liveConsoleCards.first)
            XCTAssertEqual(card.tag, "HYD-H")
            XCTAssertEqual(card.title, "Console test")
            XCTAssertEqual(card.operations.map(\.summary), ["swift test"])
            XCTAssertEqual(coordinator.triggerFocusJump(agentID: card.agentID)?.targetPID, 42)

            XCTAssertTrue(coordinator.setLiveConsoleVisible(true, on: .floatingWindow))
            XCTAssertTrue(coordinator.setLiveConsoleVisible(false, on: .popover))
            XCTAssertEqual(coordinator.snapshot().liveConsoleCards, [card])
            XCTAssertFalse(coordinator.setLiveConsoleVisible(false, on: .floatingWindow))
            XCTAssertTrue(coordinator.snapshot().liveConsoleCards.isEmpty)
            coordinator.refreshProcessesAndTelemetry()
            XCTAssertTrue(coordinator.snapshot().liveConsoleCards.isEmpty)
            XCTAssertEqual(coordinator.snapshot().latestPulse.state, .running)
        }
    }

    private struct T3RootSampler: ProcessSampler {
        let bundleIdentifier: String?
        func sampleProcesses() -> [ProcessSample] {
            [ProcessSample(pid: 42, pgid: 42, ppid: 1, name: "T3 Code (Beta)",
                           bundleIdentifier: bundleIdentifier, isGUIApp: true)]
        }
    }

    private struct TestActivator: WindowActivator {
        func activateApplication(for pid: Int32, samples: [ProcessSample]) -> Bool { true }
    }

    private static let schema = """
        CREATE TABLE orchestration_v2_projection_threads(
            thread_id TEXT PRIMARY KEY, title TEXT, created_at TEXT, updated_at TEXT, payload_json TEXT);
        CREATE TABLE orchestration_v2_projection_runs(
            run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, provider TEXT, status TEXT,
            requested_at TEXT, payload_json TEXT);
        CREATE TABLE orchestration_v2_projection_turn_items(
            turn_item_id TEXT PRIMARY KEY, thread_id TEXT, run_id TEXT, ordinal INTEGER, type TEXT,
            status TEXT, updated_at TEXT, payload_json TEXT);
        """

    private func withDatabase(_ schema: String, _ test: (URL, OpaquePointer) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("statev2.sqlite")
        var database: OpaquePointer?
        let result = sqlite3_open(url.path, &database)
        defer { sqlite3_close(database) }
        XCTAssertEqual(result, SQLITE_OK)
        let db = try XCTUnwrap(database)
        try sql(db, schema)
        try test(url, db)
    }

    private func sql(_ db: OpaquePointer, _ query: String) throws {
        let result = sqlite3_exec(db, query, nil, nil, nil)
        guard result == SQLITE_OK else {
            XCTFail(String(cString: sqlite3_errmsg(db)))
            throw NSError(domain: "SQLite fixture", code: Int(result))
        }
    }
}
