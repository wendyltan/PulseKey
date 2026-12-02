import Darwin
import Foundation

/// Abstraction over POSIX signals so unit tests never send real SIGSTOP/SIGCONT to host processes.
public protocol SignalSender: Sendable {
    func sendToProcessGroup(_ pgid: Int32, signal: Int32) -> Int32
}

public struct POSIXSignalSender: SignalSender {
    public init() {}

    public func sendToProcessGroup(_ pgid: Int32, signal: Int32) -> Int32 {
        // Safety rail: PulseKey soft-freeze never permits SIGKILL (9).
        guard signal == SIGSTOP || signal == SIGCONT else {
            return -1
        }
        guard pgid > 1 else {
            return -1
        }
        return Darwin.kill(-pgid, signal)
    }
}

public struct FrozenTarget: Identifiable, Equatable, Sendable {
    public var id: Int32 { pgid }
    public let pgid: Int32
    public let pids: [Int32]
    public let agentID: UUID
    public let agentName: String
    public let frozenAt: Date

    public init(pgid: Int32, pids: [Int32], agentID: UUID, agentName: String, frozenAt: Date = Date()) {
        self.pgid = pgid
        self.pids = pids
        self.agentID = agentID
        self.agentName = agentName
        self.frozenAt = frozenAt
    }
}

public struct FreezeTransitionResult: Equatable, Sendable {
    public let affectedPGIDs: [Int32]
    public let skippedProtectedCount: Int
    public let failedPGIDs: [Int32]
}

/// Manages soft-freeze (`SIGSTOP`) on hardware unplug and seamless resume (`SIGCONT`) on verified replug.
public final class FreezeController: @unchecked Sendable {
    private let lock = NSLock()
    private let signalSender: SignalSender
    private let selfPGID: Int32

    private var _isFrozen: Bool = false
    private var _frozenTargets: [FrozenTarget] = []
    private var _frozenByMAC: String?

    public var isFrozen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isFrozen
    }

    public var frozenTargets: [FrozenTarget] {
        lock.lock()
        defer { lock.unlock() }
        return _frozenTargets
    }

    public init(
        signalSender: SignalSender = POSIXSignalSender(),
        selfPGID: Int32 = Darwin.getpgrp()
    ) {
        self.signalSender = signalSender
        self.selfPGID = selfPGID
    }

    /// Freezes strictly enrolled, enabled, non-protected process groups via SIGSTOP.
    @discardableResult
    public func freezeOnUnplug(
        enrolledAgents: [EnrolledAgent],
        samples: [ProcessSample],
        exclusionPolicy: ExclusionPolicy,
        deviceMAC: String?
    ) -> FreezeTransitionResult {
        lock.lock()
        defer { lock.unlock() }

        let enabledAgents = enrolledAgents.filter(\.isEnabled)
        guard !enabledAgents.isEmpty else {
            return FreezeTransitionResult(affectedPGIDs: [], skippedProtectedCount: 0, failedPGIDs: [])
        }

        var pgidMap: [Int32: (pids: [Int32], agent: EnrolledAgent)] = [:]
        var skippedProtected = 0

        for agent in enabledAgents {
            for sample in samples where agent.matches(sample) {
                if exclusionPolicy.isProtected(sample) || sample.pgid <= 1 || sample.pgid == selfPGID {
                    skippedProtected += 1
                    continue
                }
                if var existing = pgidMap[sample.pgid] {
                    if !existing.pids.contains(sample.pid) {
                        existing.pids.append(sample.pid)
                    }
                    pgidMap[sample.pgid] = existing
                } else {
                    pgidMap[sample.pgid] = (pids: [sample.pid], agent: agent)
                }
            }
        }

        var frozenNow: [Int32] = []
        var failedNow: [Int32] = []
        var newTargets: [FrozenTarget] = _frozenTargets

        for pgid in pgidMap.keys.sorted() {
            guard let info = pgidMap[pgid] else { continue }
            if newTargets.contains(where: { $0.pgid == pgid }) {
                continue
            }
            let rc = signalSender.sendToProcessGroup(pgid, signal: SIGSTOP)
            if rc == 0 {
                frozenNow.append(pgid)
                newTargets.append(
                    FrozenTarget(
                        pgid: pgid,
                        pids: info.pids.sorted(),
                        agentID: info.agent.id,
                        agentName: info.agent.displayName
                    )
                )
            } else {
                failedNow.append(pgid)
            }
        }

        _frozenTargets = newTargets
        if !newTargets.isEmpty {
            _isFrozen = true
            _frozenByMAC = deviceMAC
        }

        return FreezeTransitionResult(
            affectedPGIDs: frozenNow,
            skippedProtectedCount: skippedProtected,
            failedPGIDs: failedNow
        )
    }

    /// Resumes frozen targets when hardware reconnects and passes MAC fingerprint verification.
    @discardableResult
    public func resumeOnVerifiedReconnect(
        incomingMAC: String,
        boundMAC: String?
    ) -> FreezeTransitionResult? {
        lock.lock()
        guard _isFrozen else {
            lock.unlock()
            return nil
        }
        let expectedMAC = (boundMAC?.isEmpty == false ? boundMAC : _frozenByMAC)
        if let expectedMAC, !expectedMAC.isEmpty,
           expectedMAC.caseInsensitiveCompare(incomingMAC) != .orderedSame {
            lock.unlock()
            return nil
        }
        lock.unlock()
        return resumeAllFrozenTargets()
    }

    /// Sends SIGCONT to all frozen process groups (e.g., on verified replug or Touch ID emergency unfreeze).
    @discardableResult
    public func resumeAllFrozenTargets() -> FreezeTransitionResult {
        lock.lock()
        let targets = _frozenTargets
        lock.unlock()

        var resumed: [Int32] = []
        var failed: [Int32] = []

        for target in targets {
            let rc = signalSender.sendToProcessGroup(target.pgid, signal: SIGCONT)
            if rc == 0 {
                resumed.append(target.pgid)
            } else {
                failed.append(target.pgid)
            }
        }

        lock.lock()
        _frozenTargets.removeAll()
        _isFrozen = false
        _frozenByMAC = nil
        lock.unlock()

        return FreezeTransitionResult(
            affectedPGIDs: resumed,
            skippedProtectedCount: 0,
            failedPGIDs: failed
        )
    }
}
