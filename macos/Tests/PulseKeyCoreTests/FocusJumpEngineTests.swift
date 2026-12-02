import Foundation
import XCTest
@testable import PulseKeyCore

private final class MockWindowActivator: WindowActivator, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var activatedPIDs: [Int32] = []
    let acceptsActivation: Bool

    init(acceptsActivation: Bool = true) {
        self.acceptsActivation = acceptsActivation
    }

    func activateApplication(for pid: Int32, samples: [ProcessSample]) -> Bool {
        lock.lock()
        activatedPIDs.append(pid)
        lock.unlock()
        return acceptsActivation
    }
}

final class FocusJumpEngineTests: XCTestCase {
    func testFocusPriorityWaitingOverErrorOverRunningOverIdle() {
        let activator = MockWindowActivator()
        let engine = FocusJumpEngine(activator: activator)

        let runningAgent = EnrolledAgent(displayName: "Runner", processName: "runner")
        let errorAgent = EnrolledAgent(displayName: "Errored", processName: "errored")
        let waitingAgent = EnrolledAgent(displayName: "Waiter", processName: "waiter")
        let idleAgent = EnrolledAgent(displayName: "Idle", processName: "idle")
        let frozenAgent = EnrolledAgent(displayName: "Frozen", processName: "frozen")

        let statuses = [
            AgentLiveStatus(agent: idleAgent, matchingPIDs: [10], matchingPGIDs: [10], totalCPUPercent: 0.1, state: .idle, statusDetail: "IDLE"),
            AgentLiveStatus(agent: runningAgent, matchingPIDs: [20], matchingPGIDs: [20], totalCPUPercent: 85.0, state: .running, statusDetail: "RUN"),
            AgentLiveStatus(agent: frozenAgent, matchingPIDs: [50], matchingPGIDs: [50], totalCPUPercent: 0.0, state: .frozen, statusDetail: "FROZEN"),
            AgentLiveStatus(agent: errorAgent, matchingPIDs: [30], matchingPGIDs: [30], totalCPUPercent: 1.0, state: .error, statusDetail: "ERR"),
            AgentLiveStatus(agent: waitingAgent, matchingPIDs: [40], matchingPGIDs: [40], totalCPUPercent: 0.5, state: .waiting, statusDetail: "WAIT")
        ]

        let ordered = engine.prioritizedTargets(from: statuses)
        XCTAssertEqual(ordered.map(\.agent.displayName), ["Waiter", "Errored", "Runner", "Idle"])

        let result = engine.jumpToTopPriority(statuses: statuses, samples: [])
        XCTAssertEqual(result?.agent.displayName, "Waiter")
        XCTAssertEqual(result?.targetPID, 40)
        XCTAssertEqual(activator.activatedPIDs, [40])
    }

    func testSameStateUsesCPUThenRecencyAndSkipsMissingPID() {
        let activator = MockWindowActivator(acceptsActivation: false)
        let engine = FocusJumpEngine(activator: activator)
        let now = Date()
        func status(pid: Int32?, cpu: Double, age: TimeInterval) -> AgentLiveStatus {
            let agent = EnrolledAgent(displayName: "Agent", processName: "agent")
            return AgentLiveStatus(agent: agent, matchingPIDs: pid.map { [$0] } ?? [], matchingPGIDs: [],
                                   totalCPUPercent: cpu, state: .running, statusDetail: "RUN",
                                   lastActivityAt: now.addingTimeInterval(-age))
        }
        let statuses = [status(pid: nil, cpu: 90, age: 0), status(pid: 10, cpu: 15, age: 0),
                        status(pid: 20, cpu: 20, age: 10), status(pid: 30, cpu: 20, age: 5)]

        XCTAssertEqual(engine.prioritizedTargets(from: statuses).compactMap(\.primaryPID), [30, 20, 10])
        let result = engine.jumpToTopPriority(statuses: statuses, samples: [])
        XCTAssertEqual(result?.targetPID, 30)
        XCTAssertEqual(result?.activated, false)
        XCTAssertEqual(activator.activatedPIDs, [30])
    }
}
