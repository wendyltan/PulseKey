import AppKit
import Foundation

/// OS-level process sampling interface (zero proxy/MITM/client modification).
public protocol ProcessSampler: Sendable {
    func sampleProcesses() -> [ProcessSample]
}

/// Combines `NSRunningApplication` metadata with lightweight `ps` CPU/PGID/state sampling.
public struct MacOSProcessSampler: ProcessSampler {
    public init() {}

    public func sampleProcesses() -> [ProcessSample] {
        var appByPID: [Int32: (name: String, bundleID: String?, path: String?)] = [:]
        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            guard pid > 0 else { continue }
            let name = app.localizedName ?? app.executableURL?.lastPathComponent ?? "PID \(pid)"
            appByPID[pid] = (name, app.bundleIdentifier, app.executableURL?.path)
        }

        let psOutput = runPS()
        var samples: [ProcessSample] = []
        var seenPIDs = Set<Int32>()

        for rawLine in psOutput.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            // Columns: pid pgid ppid %cpu stat comm...
            let parts = line.split(maxSplits: 5, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count >= 6,
                  let pid = Int32(parts[0]),
                  let pgid = Int32(parts[1]),
                  let ppid = Int32(parts[2]) else {
                continue
            }
            let cpu = Double(parts[3]) ?? 0.0
            let stat = String(parts[4])
            let rawComm = String(parts[5])
            let baseComm = URL(fileURLWithPath: rawComm).lastPathComponent
            let appInfo = appByPID[pid]

            let isStopped = stat.contains("T")
            let name = appInfo?.name ?? baseComm
            samples.append(
                ProcessSample(
                    pid: pid,
                    pgid: pgid,
                    ppid: ppid,
                    name: name,
                    bundleIdentifier: appInfo?.bundleID,
                    executablePath: appInfo?.path ?? rawComm,
                    cpuPercent: cpu,
                    isStopped: isStopped,
                    isGUIApp: appInfo != nil
                )
            )
            seenPIDs.insert(pid)
        }

        // Ensure GUI apps absent from ps snapshot (rare race) still appear.
        for (pid, appInfo) in appByPID where !seenPIDs.contains(pid) {
            samples.append(
                ProcessSample(
                    pid: pid,
                    pgid: pid,
                    ppid: 1,
                    name: appInfo.name,
                    bundleIdentifier: appInfo.bundleID,
                    executablePath: appInfo.path,
                    cpuPercent: 0,
                    isStopped: false,
                    isGUIApp: true
                )
            )
        }

        return samples
    }

    private func runPS() -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axo", "pid=,pgid=,ppid=,%cpu=,stat=,comm="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }
}

/// Evaluates enrolled agents against live OS process samples and builds `pulse` telemetry.
public final class ProcessRadar: @unchecked Sendable {
    private let lock = NSLock()
    private var previousCPUHighTimestamp: [UUID: Date] = [:]
    private let activeCPUThreshold: Double
    private let idleCooldownSeconds: TimeInterval

    public init(
        activeCPUThreshold: Double = 3.0,
        idleCooldownSeconds: TimeInterval = 4.0
    ) {
        self.activeCPUThreshold = activeCPUThreshold
        self.idleCooldownSeconds = idleCooldownSeconds
    }

    public func evaluate(
        enrolledAgents: [EnrolledAgent],
        samples: [ProcessSample],
        isSystemFrozen: Bool,
        exclusionPolicy: ExclusionPolicy,
        now: Date = Date()
    ) -> [AgentLiveStatus] {
        var statuses: [AgentLiveStatus] = []

        lock.lock()
        defer { lock.unlock() }

        for agent in enrolledAgents where agent.isEnabled {
            let matched = samples.filter { sample in
                agent.matches(sample) && !exclusionPolicy.isProtected(sample)
            }
            let pids = matched.map(\.pid)
            let pgids = Array(Set(matched.map(\.pgid))).sorted()
            let totalCPU = matched.reduce(0.0) { $0 + $1.cpuPercent }
            let anyStopped = !matched.isEmpty && matched.allSatisfy(\.isStopped)

            let state: AgentState
            let detail: String

            if isSystemFrozen || anyStopped {
                state = .frozen
                detail = matched.isEmpty ? "FROZEN" : "FROZEN (\(matched.count)p)"
            } else if matched.isEmpty {
                state = .idle
                detail = "NOT RUNNING"
            } else if totalCPU >= activeCPUThreshold {
                previousCPUHighTimestamp[agent.id] = now
                state = .running
                detail = String(format: "CPU %.1f%%", totalCPU)
            } else if let lastHigh = previousCPUHighTimestamp[agent.id],
                      now.timeIntervalSince(lastHigh) <= idleCooldownSeconds {
                state = .waiting
                detail = "AWAITING"
            } else {
                state = .idle
                detail = String(format: "IDLE %.1f%%", totalCPU)
            }

            let lastActivity = previousCPUHighTimestamp[agent.id] ?? now
            statuses.append(
                AgentLiveStatus(
                    agent: agent,
                    matchingPIDs: pids,
                    matchingPGIDs: pgids,
                    totalCPUPercent: totalCPU,
                    state: state,
                    statusDetail: detail,
                    lastActivityAt: lastActivity
                )
            )
        }

        return statuses
    }

    /// Computes a protocol-compliant `PulseMessage` representing dominant agent and parallel dots.
    public func buildPulseMessage(
        statuses: [AgentLiveStatus],
        isSystemFrozen: Bool,
        hasActiveGate: Bool,
        activeGateRule: String? = nil,
        testPeakUntil: Date? = nil,
        now: Date = Date()
    ) -> PulseMessage {
        if let testPeakUntil, now < testPeakUntil {
            return PulseMessage(
                agent: "SelfTest",
                state: .running,
                bpm: 165,
                amp: 1.0,
                color: "#10B981",
                dots: [2, 2, 2, 0, 0, 0],
                msg: "TEST PEAK TELEMETRY"
            )
        }

        if isSystemFrozen {
            let label = dominantAgent(in: statuses)?.agent.displayName ?? "PulseKey"
            return PulseMessage(
                agent: label,
                state: .frozen,
                bpm: 45,
                amp: 0.2,
                color: AgentState.frozen.defaultColorHex,
                dots: Array(repeating: 0, count: 6),
                msg: "USB UNPLUGGED - FROZEN"
            )
        }

        if hasActiveGate {
            let label = dominantAgent(in: statuses)?.agent.displayName ?? "Gate"
            return PulseMessage(
                agent: label,
                state: .error,
                bpm: 168,
                amp: 1.0,
                color: "#EF4444",
                dots: padDots(statuses.map(\.state.dotCode)),
                msg: "GATE: \(activeGateRule ?? "CONFIRM")"
            )
        }

        guard let dominant = dominantAgent(in: statuses) else {
            return PulseMessage(
                agent: "PulseKey",
                state: .idle,
                bpm: 55,
                amp: 0.35,
                color: AgentState.idle.defaultColorHex,
                dots: Array(repeating: 0, count: 6),
                msg: "OPT-IN: 0 ENROLLED"
            )
        }

        let cpuBoost = Int(min(max(dominant.totalCPUPercent * 0.65, 0), 55))
        let bpm = min(max(dominant.state.defaultBPM + cpuBoost, 45), 180)
        let amp: Double
        switch dominant.state {
        case .running:
            amp = min(max(0.60 + dominant.totalCPUPercent / 160.0, 0.55), 1.0)
        case .waiting:
            amp = 0.72
        case .error:
            amp = 0.95
        case .idle:
            amp = 0.38
        case .frozen:
            amp = 0.2
        }

        let msgPrefix: String
        switch dominant.state {
        case .running: msgPrefix = "RUN"
        case .waiting: msgPrefix = "WAIT"
        case .error: msgPrefix = "ERR"
        case .idle: msgPrefix = "IDLE"
        case .frozen: msgPrefix = "FRZ"
        }

        return PulseMessage(
            agent: dominant.agent.displayName,
            state: dominant.state,
            bpm: bpm,
            amp: amp,
            color: dominant.state.defaultColorHex,
            dots: padDots(statuses.map(\.state.dotCode)),
            msg: "\(msgPrefix): \(dominant.agent.processName)"
        )
    }

    public func dominantAgent(in statuses: [AgentLiveStatus]) -> AgentLiveStatus? {
        statuses.max { lhs, rhs in
            if lhs.state.focusPriority != rhs.state.focusPriority {
                return lhs.state.focusPriority < rhs.state.focusPriority
            }
            if lhs.totalCPUPercent != rhs.totalCPUPercent {
                return lhs.totalCPUPercent < rhs.totalCPUPercent
            }
            return lhs.lastActivityAt < rhs.lastActivityAt
        }
    }

    private func padDots(_ raw: [Int]) -> [Int] {
        var result = Array(raw.prefix(6))
        while result.count < 6 {
            result.append(0)
        }
        return result
    }
}
