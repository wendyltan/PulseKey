import Foundation
import XCTest
@testable import PulseKeyCore

private final class MockWindowActivator: WindowActivator, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var activatedPIDs: [Int32] = []

    func activateApplication(for pid: Int32, samples: [ProcessSample]) -> Bool {
        lock.lock()
        activatedPIDs.append(pid)
        lock.unlock()
        return true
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
}
