import AppKit
import Foundation

public protocol WindowActivator: Sendable {
    @discardableResult
    func activateApplication(for pid: Int32, samples: [ProcessSample]) -> Bool
}

public struct MacOSWindowActivator: WindowActivator {
    public init() {}

    @discardableResult
    public func activateApplication(for pid: Int32, samples: [ProcessSample]) -> Bool {
        let byPID = Dictionary(uniqueKeysWithValues: samples.map { ($0.pid, $0) })
        var cursorPID: Int32? = pid
        var visited = Set<Int32>()

        // Walk up parent chain to activate the hosting GUI app (e.g. Terminal / IDE) for CLI agents.
        while let current = cursorPID, current > 1, !visited.contains(current) {
            visited.insert(current)
            if let app = NSRunningApplication(processIdentifier: current),
               app.activationPolicy == .regular {
                return app.activate(options: [.activateAllWindows])
            }
            cursorPID = byPID[current]?.ppid
        }

        if let directApp = NSRunningApplication(processIdentifier: pid) {
            return directApp.activate(options: [.activateAllWindows])
        }
        return false
    }
}

public struct FocusJumpResult: Equatable, Sendable {
    public let agent: EnrolledAgent
    public let targetPID: Int32
    public let state: AgentState
    public let activated: Bool

    public init(agent: EnrolledAgent, targetPID: Int32, state: AgentState, activated: Bool) {
        self.agent = agent
        self.targetPID = targetPID
        self.state = state
        self.activated = activated
    }
}

/// Selects highest-priority agent (`waiting > error > running > idle`) and activates its window.
public struct FocusJumpEngine: Sendable {
    private let activator: WindowActivator

    public init(activator: WindowActivator = MacOSWindowActivator()) {
        self.activator = activator
    }

    public func prioritizedTargets(from statuses: [AgentLiveStatus]) -> [AgentLiveStatus] {
        statuses
            .filter { $0.primaryPID != nil && $0.state != .frozen }
            .sorted { lhs, rhs in
                if lhs.state.focusPriority != rhs.state.focusPriority {
                    return lhs.state.focusPriority > rhs.state.focusPriority
                }
                if lhs.totalCPUPercent != rhs.totalCPUPercent {
                    return lhs.totalCPUPercent > rhs.totalCPUPercent
                }
                return lhs.lastActivityAt > rhs.lastActivityAt
            }
    }

    @discardableResult
    public func jumpToTopPriority(
        statuses: [AgentLiveStatus],
        samples: [ProcessSample]
    ) -> FocusJumpResult? {
        guard let top = prioritizedTargets(from: statuses).first,
              let pid = top.primaryPID else {
            return nil
        }
        let ok = activator.activateApplication(for: pid, samples: samples)
        return FocusJumpResult(agent: top.agent, targetPID: pid, state: top.state, activated: ok)
    }
}
