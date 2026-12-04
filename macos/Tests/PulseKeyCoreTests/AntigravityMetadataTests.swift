import Foundation
import SQLite3
import XCTest
@testable import PulseKeyCore

final class AntigravityMetadataTests: XCTestCase {
    func testReadsCommittedWALStatesAndFiltersIdleKilledAndNestedSessions() throws {
        try withDatabase("PRAGMA journal_mode=WAL; " + Self.schema) { url, db in
            try sql(db, """
                INSERT INTO conversation_summaries VALUES
                    ('run', '云端 推理', 'CASCADE_RUN_STATUS_RUNNING', 0, 0, '2026-12-04 09:20:00', 0),
                    ('wait', 'Review', 'CASCADE_RUN_STATUS_WAITING', 0, 0, '2026-12-04 09:19:00', 0),
                    ('pending', '', 'pending', 0, 0, '2026-12-04 09:18:00', 0),
                    ('confirm', '', 'CONFIRM', 0, 0, '2026-12-04 09:17:00', 0),
                    ('input', '', 'INPUT_REQUIRED', 0, 0, '2026-12-04 09:16:00', 0),
                    ('error', '', 'CASCADE_RUN_STATUS_ERROR', 0, 0, '2026-12-04 09:15:00', 0),
                    ('fail', '', 'FAILED', 0, 0, '2026-12-04 09:14:00', 0),
                    ('draining', '', 'CASCADE_RUN_STATUS_IDLE', 1, 0, '2026-12-04 09:13:00', 0),
                    ('idle', '', 'CASCADE_RUN_STATUS_IDLE', 0, 0, '2026-12-04 09:30:00', 0),
                    ('killed', '', 'CASCADE_RUN_STATUS_RUNNING', 1, 1, '2026-12-04 09:30:00', 0),
                    ('browser', '', 'CASCADE_RUN_STATUS_WAITING', 1, 0, '2026-12-04 09:30:00', 1);
                """)
            let database = try Data(contentsOf: url)
            let walURL = URL(fileURLWithPath: url.path + "-wal")
            let wal = try Data(contentsOf: walURL)
            let reader = AntigravityMetadataReader(databaseURL: url)
            guard case .available(let sessions) = reader.readActiveSessions(includeTitles: true) else {
                return XCTFail("Expected committed rows from the WAL")
            }
            XCTAssertEqual(sessions.map(\.id), ["run", "wait", "pending", "confirm", "input", "error", "fail", "draining"])
            XCTAssertEqual(sessions.map(\.state), [.running, .waiting, .waiting, .waiting, .waiting, .error, .error, .running])
            XCTAssertEqual(sessions.first?.title, "云端 推理")
            XCTAssertEqual(reader.readActiveSessions(), .available(sessions.map {
                AntigravitySession(id: $0.id, state: $0.state, title: nil)
            }))
            XCTAssertEqual(try Data(contentsOf: url), database)
            XCTAssertEqual(try Data(contentsOf: walURL), wal)

            try sql(db, "UPDATE conversation_summaries SET status = 'CASCADE_RUN_STATUS_IDLE', not_fully_idle = 0")
            XCTAssertEqual(reader.readActiveSessions(), .available([]))
        }
    }

    func testReadsCheckpointedWALWithoutCreatingSidecars() throws {
        let fixture = """
            PRAGMA journal_mode=WAL;
            \(Self.schema)
            INSERT INTO conversation_summaries VALUES ('active', 'On disk', 'RUNNING', 0, 0, '2026-12-04', 0);
            """
        try withDatabase(fixture, keepWriterOpen: false) { url, _ in
            let files = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
            XCTAssertEqual(files, [url.lastPathComponent])
            let contents = try Data(contentsOf: url)
            XCTAssertEqual(AntigravityMetadataReader(databaseURL: url).readActiveSessions(includeTitles: true),
                           .available([AntigravitySession(id: "active", state: .running, title: "On disk")]))
            XCTAssertEqual(try Data(contentsOf: url), contents)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path), files)
        }
    }

    func testMissingDatabaseAndIncompatibleSchemaFallbackButTitleIsOptional() throws {
        try withDatabase("CREATE TABLE conversation_summaries(status TEXT);") { url, db in
            let missingURL = url.deletingLastPathComponent().appendingPathComponent("missing.db")
            XCTAssertEqual(AntigravityMetadataReader(databaseURL: missingURL).readActiveSessions(), .unavailable)
            XCTAssertFalse(FileManager.default.fileExists(atPath: missingURL.path))

            let reader = AntigravityMetadataReader(databaseURL: url)
            XCTAssertEqual(reader.readActiveSessions(), .unavailable)
            try sql(db, "DROP TABLE conversation_summaries; " + Self.schema)
            try sql(db, """
                ALTER TABLE conversation_summaries DROP COLUMN title;
                INSERT INTO conversation_summaries VALUES ('run', 'RUNNING', 0, 0, '2026-12-04', 0);
                """)
            XCTAssertEqual(reader.readActiveSessions(includeTitles: true), .available([
                AntigravitySession(id: "run", state: .running, title: nil)
            ]))
        }
    }

    func testPollRetainsLastSnapshotOnExclusiveLockAndStopsWhenIneligible() throws {
        try withDatabase(Self.schema) { url, db in
            try sql(db, """
                INSERT INTO conversation_summaries VALUES ('run', 'Running', 'RUNNING', 0, 0, '2026-12-04', 0);
                """)
            let reader = AntigravityMetadataReader(databaseURL: url)
            var poll = MetadataPoll<AntigravityMetadata>(fallback: .unavailable)
            var reads = 0
            let now = DispatchTime(uptimeNanoseconds: 1)
            let running = AntigravityMetadata.available([AntigravitySession(id: "run", state: .running, title: nil)])
            func read() -> AntigravityMetadata? {
                reads += 1
                return reader.readActiveSessions()
            }
            XCTAssertEqual(poll.update(isEligible: true, now: now, read: read), running)
            XCTAssertEqual(poll.update(isEligible: true, now: now + .milliseconds(999), read: read), running)
            XCTAssertEqual(reads, 1)

            try sql(db, "BEGIN EXCLUSIVE")
            XCTAssertNil(reader.readActiveSessions())
            XCTAssertEqual(poll.update(isEligible: true, now: now + .seconds(1), read: read), running)
            XCTAssertEqual(poll.update(isEligible: false, now: now + .seconds(1), read: read), .unavailable)
            XCTAssertEqual(reads, 2)

            try sql(db, "DELETE FROM conversation_summaries; COMMIT")
            XCTAssertEqual(poll.update(isEligible: true, now: now + .seconds(1), read: read), .available([]))
            XCTAssertEqual(reads, 3)
        }
    }

    func testMetadataGatesOnEnabledEnrolledNonStoppedAppAndExclusion() {
        let sample = Self.samples().first!
        func eligible(_ agents: [EnrolledAgent], samples: [ProcessSample] = Self.samples(),
                      frozen: Bool = false, policy: ExclusionPolicy = ExclusionPolicy()) -> Bool {
            ProcessRadar.metadataEligibility(enrolledAgents: agents, samples: samples,
                                             isSystemFrozen: frozen, exclusionPolicy: policy).antigravity
        }

        XCTAssertTrue(eligible([Self.agent]))
        XCTAssertTrue(eligible([EnrolledAgent(displayName: "My agent", processName: "Antigravity")]))
        XCTAssertFalse(eligible([]))
        XCTAssertFalse(eligible([Self.agent], samples: []))
        XCTAssertFalse(eligible([Self.agent], frozen: true))
        XCTAssertFalse(eligible([Self.agent], samples: Self.samples(stopped: true)))
        let policy = ExclusionPolicy(userExclusions: [
            UserExclusionEntry(processName: sample.name, bundleIdentifier: sample.bundleIdentifier)
        ])
        XCTAssertFalse(eligible([Self.agent], policy: policy))
        var disabled = Self.agent
        disabled.isEnabled = false
        XCTAssertFalse(eligible([disabled]))
    }

    func testAuthoritativeMetadataKeepsRunningAtZeroCPUAndIgnoresIndexingWhenIdle() {
        let radar = ProcessRadar()
        let start = Date(timeIntervalSince1970: 10)
        let running = AntigravityMetadata.available([AntigravitySession(id: "run", state: .running, title: nil)])
        func evaluate(_ seconds: TimeInterval, cpu: Double, metadata: AntigravityMetadata) -> PulseMessage {
            let statuses = radar.evaluate(enrolledAgents: [Self.agent], samples: Self.samples(workerCPU: cpu),
                                          isSystemFrozen: false, exclusionPolicy: ExclusionPolicy(),
                                          now: start.addingTimeInterval(seconds), antigravityMetadata: metadata) { _ in [] }.statuses
            return radar.buildPulseMessage(statuses: statuses, isSystemFrozen: false, hasActiveGate: false)
        }
        let firstPulse = evaluate(0, cpu: 20, metadata: running)
        XCTAssertEqual(firstPulse.state, .running)
        XCTAssertEqual(firstPulse.displayLanes.first?.tag, "AGY")
        XCTAssertEqual(firstPulse.bpm, 118)
        XCTAssertEqual(firstPulse.msg, "RUN: AGY 1")
        XCTAssertEqual(evaluate(1, cpu: 0, metadata: running), firstPulse)
        XCTAssertEqual(evaluate(8, cpu: 0, metadata: running), firstPulse)

        for second in [9.0, 10.0] {
            let idle = evaluate(second, cpu: 80, metadata: .available([]))
            XCTAssertEqual(idle.state, .idle)
            XCTAssertEqual(idle.msg, "IDLE: Antigravity")
        }
    }

    func testUnavailableDatabaseUsesProcessCPUAndCleansLanguageServerVariants() {
        let start = Date(timeIntervalSince1970: 10)
        let other = EnrolledAgent(displayName: "Editor (Beta)", processName: "Editor")
        for agent in [Self.agent, other] {
            let expectedName = agent.isAntigravity ? "Antigravity" : "Editor"
            for helper in ["language_server", "language_server_macos_arm", "LanguageServer"] {
                let radar = ProcessRadar()
                let samples = Self.samples(agent: agent, workerCPU: 15, worker: helper)
                func evaluate(_ now: Date) -> AgentLiveStatus {
                    radar.evaluate(enrolledAgents: [agent], samples: samples, isSystemFrozen: false,
                                   exclusionPolicy: ExclusionPolicy(), now: now).first!
                }
                XCTAssertEqual(evaluate(start).state, .idle)
                let status = evaluate(start.addingTimeInterval(1))
                XCTAssertEqual(status.state, .running)
                XCTAssertEqual(status.totalCPUPercent, 15)
                XCTAssertEqual(status.activeProcessName, expectedName)
                let pulse = radar.buildPulseMessage(statuses: [status], isSystemFrozen: false, hasActiveGate: false)
                XCTAssertEqual(pulse.msg, "RUN: \(expectedName) 15.0%")
            }
        }
    }

    func testAntigravityAndT3SharePriorityAndThreeLaneLimit() {
        let t3 = EnrolledAgent(displayName: "T3 Code", processName: "T3 Code")
        let threads = [
            T3ActiveThread(provider: "antigravity", model: "gemini-4-hydrogen", effort: "high",
                           runKey: T3RunKey(threadID: "a", ordinal: 1)),
            T3ActiveThread(provider: "codex", model: "gpt-6.2-sol", effort: "high",
                           runKey: T3RunKey(threadID: "b", ordinal: 1))
        ]
        let sessions = [
            AntigravitySession(id: "running", state: .running, title: "推理中"),
            AntigravitySession(id: "another", state: .running, title: "Another task"),
            AntigravitySession(id: "failed", state: .error, title: "Failed task"),
            AntigravitySession(id: "waiting", state: .waiting, title: "需要确认")
        ]
        let radar = ProcessRadar()
        let samples = Self.samples() + [ProcessSample(pid: 30, pgid: 30, ppid: 1, name: "T3 Code")]
        let statuses = radar.evaluate(enrolledAgents: [t3, Self.agent], samples: samples,
                                      isSystemFrozen: false, exclusionPolicy: ExclusionPolicy(), now: Date(),
                                      antigravityMetadata: .available(sessions)) { eligible in
            XCTAssertTrue(eligible)
            return threads
        }.statuses
        XCTAssertEqual(statuses.map(\.state), [.running, .waiting])
        let telemetry = radar.buildTelemetry(statuses: statuses, isSystemFrozen: false, hasActiveGate: false,
                                             t3Threads: threads)
        let pulse = telemetry.pulse
        XCTAssertEqual(telemetry.laneAgentIDs, [t3.id, Self.agent.id, Self.agent.id])
        XCTAssertEqual(pulse.displayLanes.map(\.tag), ["HYD-H", "AGY", "AGY"])
        XCTAssertEqual(pulse.displayLanes.map(\.state), [.running, .error, .waiting])
        XCTAssertEqual(pulse.msg, "WAIT: AGY 4")
        XCTAssertEqual(pulse.state, .waiting)
        XCTAssertLessThanOrEqual(pulse.msg.utf8.count, 28)
        XCTAssertTrue(pulse.msg.utf8.allSatisfy { (0x20...0x7e).contains($0) })

        let cards = radar.liveConsoleCards(statuses: statuses, threads: threads, details: [])
        XCTAssertEqual(cards.map(\.tag), ["HYD-H", "SOL-H", "AGY", "AGY", "AGY", "AGY"])
        XCTAssertEqual(cards.filter { $0.tag == "AGY" }.map(\.title), sessions.compactMap(\.title))
        XCTAssertEqual(Set(cards.map(\.id)).count, cards.count)
    }

    func testCoordinatorKeepsAntigravityECGWhenLiveConsoleCloses() throws {
        try withDatabase(Self.schema) { url, db in
            try sql(db, """
                INSERT INTO conversation_summaries VALUES ('run', '云端任务', 'RUNNING', 0, 0, '2026-12-04', 0);
                """)
            let preferences = PreferencesStore(fileURL: url.deletingLastPathComponent().appendingPathComponent("prefs.json"))
            preferences.save(PulseKeyPreferences(enrolledAgents: [Self.agent]))
            let reader = AntigravityMetadataReader(databaseURL: url)
            let coordinator = PulseKeyCoordinator(preferencesStore: preferences, processSampler: Sampler(),
                                                  antigravityMetadataReader: reader)
            XCTAssertTrue(coordinator.setLiveConsoleVisible(true, on: .floatingWindow))
            coordinator.refreshProcessesAndTelemetry()
            let card = try XCTUnwrap(coordinator.snapshot().liveConsoleCards.first)
            XCTAssertEqual(card.tag, "AGY")
            XCTAssertEqual(card.title, "云端任务")
            XCTAssertEqual(coordinator.snapshot().latestPulse.msg, "RUN: AGY 1")

            XCTAssertFalse(coordinator.setLiveConsoleVisible(false, on: .floatingWindow))
            coordinator.refreshProcessesAndTelemetry()
            XCTAssertTrue(coordinator.snapshot().liveConsoleCards.isEmpty)
            XCTAssertEqual(coordinator.snapshot().latestPulse.state, .running)
            XCTAssertEqual(coordinator.snapshot().latestPulse.bpm, 118)
        }
    }

    private static let agent = EnrolledAgent(displayName: "Antigravity (Beta)", processName: "Antigravity",
                                             bundleIdentifier: "com.google.antigravity")

    private static func samples(agent: EnrolledAgent = agent, workerCPU: Double = 0, worker: String = "language_server",
                                stopped: Bool = false) -> [ProcessSample] {
        [
            ProcessSample(pid: 10, pgid: 10, ppid: 1, name: agent.processName,
                          bundleIdentifier: agent.bundleIdentifier, isStopped: stopped, isGUIApp: true),
            ProcessSample(pid: 11, pgid: 10, ppid: 10, name: worker, cpuPercent: workerCPU)
        ]
    }

    private struct Sampler: ProcessSampler {
        func sampleProcesses() -> [ProcessSample] { AntigravityMetadataTests.samples() }
    }

    private static let schema = """
        CREATE TABLE conversation_summaries(conversation_id TEXT PRIMARY KEY, title TEXT, status TEXT,
            not_fully_idle NUMERIC, killed NUMERIC, last_modified_time DATETIME, nesting_depth INTEGER);
        """

    private func withDatabase(
        _ schema: String, keepWriterOpen: Bool = true, _ test: (URL, OpaquePointer?) throws -> Void
    ) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("conversations.db")
        var db: OpaquePointer?
        let result = sqlite3_open(url.path, &db)
        defer { sqlite3_close(db) }
        XCTAssertEqual(result, SQLITE_OK)
        try sql(db, schema)
        if !keepWriterOpen {
            var persistWAL: Int32 = 0
            XCTAssertEqual(sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &persistWAL), SQLITE_OK)
            XCTAssertEqual(sqlite3_close(db), SQLITE_OK)
            db = nil
        }
        try test(url, db)
    }

    private func sql(_ db: OpaquePointer?, _ query: String) throws {
        let result = sqlite3_exec(db, query, nil, nil, nil)
        guard result == SQLITE_OK else {
            XCTFail(String(cString: sqlite3_errmsg(db)))
            throw NSError(domain: "SQLite fixture", code: Int(result))
        }
    }
}
