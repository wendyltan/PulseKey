import AppKit
import Darwin
import Foundation

/// OS-level process sampling interface (zero proxy/MITM/client modification).
public protocol ProcessSampler: Sendable {
    func sampleProcesses() -> [ProcessSample]
}

struct ProcessCPUReading {
    let startSeconds: UInt64
    let startMicroseconds: UInt64
    let totalTicks: UInt64
    let uptimeNanoseconds: UInt64

    func percent(since previous: Self?, nanosecondsPerTick: Double) -> Double {
        guard let previous,
              startSeconds == previous.startSeconds,
              startMicroseconds == previous.startMicroseconds,
              totalTicks >= previous.totalTicks,
              uptimeNanoseconds > previous.uptimeNanoseconds else { return 0 }

        let cpuNanoseconds = Double(totalTicks - previous.totalTicks) * nanosecondsPerTick
        let elapsedNanoseconds = Double(uptimeNanoseconds - previous.uptimeNanoseconds)
        return 100 * cpuNanoseconds / elapsedNanoseconds
    }
}

/// Combines NSWorkspace app metadata with native BSD process and task counters.
public final class MacOSProcessSampler: ProcessSampler, @unchecked Sendable {
    private let lock = NSLock()
    private let nanosecondsPerTick: Double
    private var previousReadings: [Int32: ProcessCPUReading] = [:]

    public init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        nanosecondsPerTick = Double(timebase.numer) / Double(timebase.denom)
    }

    public func sampleProcesses() -> [ProcessSample] {
        lock.lock()
        defer { lock.unlock() }

        var appByPID: [Int32: (name: String, bundleID: String?, path: String?)] = [:]
        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            guard pid > 0 else { continue }
            let name = app.localizedName ?? app.executableURL?.lastPathComponent ?? "PID \(pid)"
            appByPID[pid] = (name, app.bundleIdentifier, app.executableURL?.path)
        }

        let pids = Self.runningPIDs()
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        let shortBSDSize = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
        var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN)) // PROC_PIDPATHINFO_MAXSIZE
        var samples: [ProcessSample] = []
        samples.reserveCapacity(pids.count)
        var readings: [Int32: ProcessCPUReading] = [:]
        readings.reserveCapacity(pids.count)

        for pid in pids {
            var bsd = proc_bsdinfo()
            let hasFullBSDInfo = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize
            if !hasFullBSDInfo {
                // A short record preserves tree and group membership across UIDs without privileged task access.
                var short = proc_bsdshortinfo()
                guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &short, shortBSDSize) == shortBSDSize else {
                    continue
                }
                bsd.pbi_pgid = short.pbsi_pgid
                bsd.pbi_ppid = short.pbsi_ppid
                bsd.pbi_status = short.pbsi_status
                bsd.pbi_comm = short.pbsi_comm
            }
            let app = appByPID.removeValue(forKey: pid)

            var task = proc_taskinfo()
            var cpu = 0.0
            if hasFullBSDInfo, proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, taskSize) == taskSize {
                let reading = ProcessCPUReading(
                    startSeconds: bsd.pbi_start_tvsec,
                    startMicroseconds: bsd.pbi_start_tvusec,
                    totalTicks: task.pti_total_user + task.pti_total_system,
                    uptimeNanoseconds: DispatchTime.now().uptimeNanoseconds
                )
                cpu = reading.percent(since: previousReadings[pid], nanosecondsPerTick: nanosecondsPerTick)
                readings[pid] = reading
            }

            let path = app?.path ?? pathBuffer.withUnsafeMutableBufferPointer { buffer -> String? in
                guard proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count)) > 0,
                      let base = buffer.baseAddress else { return nil }
                return String(validatingCString: base)
            }
            let name = app?.name ?? path.map { ($0 as NSString).lastPathComponent } ?? Self.processName(bsd)
            samples.append(ProcessSample(
                pid: pid,
                pgid: Int32(bitPattern: bsd.pbi_pgid),
                ppid: Int32(bitPattern: bsd.pbi_ppid),
                name: name,
                bundleIdentifier: app?.bundleID,
                executablePath: path,
                cpuPercent: cpu,
                isStopped: bsd.pbi_status == UInt32(SSTOP),
                isGUIApp: app != nil
            ))
        }
        previousReadings = readings

        // Keep a GUI app visible if it raced the PID scan, with no verified group to signal.
        for (pid, app) in appByPID.sorted(by: { $0.key < $1.key }) {
            samples.append(ProcessSample(
                pid: pid, pgid: 0, ppid: 1, name: app.name,
                bundleIdentifier: app.bundleID, executablePath: app.path, isGUIApp: true
            ))
        }
        return samples
    }

    private static func runningPIDs() -> [Int32] {
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(estimatedCount) + 32)
        while true {
            let count = pids.withUnsafeMutableBytes { buffer in
                proc_listallpids(buffer.baseAddress, Int32(buffer.count))
            }
            guard count > 0 else { return [] }
            if count < pids.count {
                return pids.prefix(Int(count)).filter { $0 > 0 }.sorted()
            }
            pids = [Int32](repeating: 0, count: pids.count * 2)
        }
    }

    private static func processName(_ bsd: proc_bsdinfo) -> String {
        func decode<T>(_ field: T) -> String {
            withUnsafeBytes(of: field) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
        }
        let name = decode(bsd.pbi_name)
        return name.isEmpty ? decode(bsd.pbi_comm) : name
    }
}

/// Evaluates enrolled agents against live OS process samples and builds `pulse` telemetry.
public final class ProcessRadar: @unchecked Sendable {
    private struct CPUActivity {
        let pids: [Int32]
        var highSince: Date?
        var runStartedAt: Date?
        var lastActive: Date?
    }

    private static let shellNoiseMarkers = [
        "renderer", "gpu", "crashpad", "bare-modifier-monitor", "networkservice", "storageservice",
        "webkit.webcontent", "webkit.networking", " helper.app/", " (aperitif)"
    ]

    private let lock = NSLock()
    private var cpuActivity: [UUID: CPUActivity] = [:]
    private let activeCPUThreshold: Double
    private let idleCooldownSeconds: TimeInterval

    public init(
        activeCPUThreshold: Double = 6.0,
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
        evaluate(enrolledAgents: enrolledAgents, samples: samples, isSystemFrozen: isSystemFrozen,
                 exclusionPolicy: exclusionPolicy, now: now, readT3Threads: { _ in [] }).statuses
    }

    static func metadataEligibility(
        enrolledAgents: [EnrolledAgent],
        samples: [ProcessSample],
        isSystemFrozen: Bool,
        exclusionPolicy: ExclusionPolicy
    ) -> (t3: Bool, antigravity: Bool, codexDesktop: Bool, codexCLI: Bool) {
        guard !isSystemFrozen else { return (false, false, false, false) }
        let enabled = enrolledAgents.filter(\.isEnabled)
        let metadataAgents = enabled.filter { $0.isT3Code || $0.isAntigravity || $0.isCodexDesktop || $0.isCodexCLI }
        guard !metadataAgents.isEmpty else { return (false, false, false, false) }
        let childrenByPPID = Dictionary(grouping: samples, by: \.ppid)
        let hostPIDs = enrolledHostPIDs(enabled, samples: samples, childrenByPPID: childrenByPPID)
        let eligible = metadataAgents.filter { agent in
            samples.contains {
                (agent.hasBundleIdentifier || !hostPIDs.contains($0.pid)) &&
                    agent.matches($0) && !exclusionPolicy.isProtected($0) && !$0.isStopped
            }
        }
        return (eligible.contains(where: \.isT3Code), eligible.contains(where: \.isAntigravity),
                eligible.contains(where: \.isCodexDesktop), eligible.contains(where: \.isCodexCLI))
    }

    func evaluate(
        enrolledAgents: [EnrolledAgent],
        samples: [ProcessSample],
        isSystemFrozen: Bool,
        exclusionPolicy: ExclusionPolicy,
        now: Date,
        includeConsole: Bool = false,
        antigravityMetadata: AntigravityMetadata = .unavailable,
        codexDesktopThreads: [CodexDesktopThread] = [],
        codexCLIThreads: [CodexDesktopThread] = [],
        readT3Threads: (Bool) -> [T3ActiveThread]
    ) -> (statuses: [AgentLiveStatus], threads: [T3ActiveThread]) {
        lock.lock()
        defer { lock.unlock() }

        let enabled = enrolledAgents.filter(\.isEnabled)
        cpuActivity = cpuActivity.filter { entry in enabled.contains { $0.id == entry.key } }
        guard !enabled.isEmpty else { return ([], readT3Threads(false)) }

        let childrenByPPID = Dictionary(grouping: samples, by: \.ppid)
        let hostPIDs = Self.enrolledHostPIDs(enabled, samples: samples, childrenByPPID: childrenByPPID)
        let matches = enabled.map { agent in
            let roots = samples.filter {
                (agent.hasBundleIdentifier || !hostPIDs.contains($0.pid)) &&
                    agent.matches($0) && !exclusionPolicy.isProtected($0)
            }
            return (agent: agent, roots: roots)
        }
        let t3Owner = matches.first {
            !isSystemFrozen && $0.agent.isT3Code && $0.roots.contains { !$0.isStopped }
        }?.agent.id
        let threads = readT3Threads(t3Owner != nil)
        let antigravityOwner = matches.first {
            !isSystemFrozen && $0.agent.isAntigravity && $0.roots.contains { !$0.isStopped }
        }?.agent.id

        let codexDesktopOwner = matches.first {
            !isSystemFrozen && $0.agent.isCodexDesktop && $0.roots.contains { !$0.isStopped }
        }?.agent.id
        let codexCLIOwner = matches.first {
            !isSystemFrozen && $0.agent.isCodexCLI && $0.roots.contains { !$0.isStopped }
        }?.agent.id

        let statuses = matches.map { agent, roots in
            let pids = roots.map(\.pid)
            let pgids = Array(Set(roots.map(\.pgid))).sorted()
            let allStopped = !roots.isEmpty && roots.allSatisfy(\.isStopped)
            let codexThreads: [CodexDesktopThread] = if agent.id == codexDesktopOwner {
                codexDesktopThreads
            } else if agent.id == codexCLIOwner {
                codexCLIThreads
            } else {
                []
            }
            var totalCPU = 0.0
            var activeProcess: String?
            var workers: [ProcessSample] = []
            var runStartedAt: Date?
            var sessions: [AntigravitySession] = []
            var lastActivity = now

            var state: AgentState
            var detail: String

            if isSystemFrozen || allStopped {
                cpuActivity[agent.id] = nil
                state = .frozen
                detail = roots.isEmpty ? "FROZEN" : "FROZEN (\(roots.count)p)"
            } else if roots.isEmpty {
                cpuActivity[agent.id] = nil
                state = .idle
                detail = "NOT RUNNING"
            } else if agent.isT3Code {
                state = agent.id == t3Owner && !threads.isEmpty ? .running : .idle
                detail = state == .running ? "RUNNING THREADS: \(threads.count)" : "IDLE"
            } else if agent.isAntigravity, case .available(let active) = antigravityMetadata {
                // Keep indexing CPU out of the state, lane ranking and waveform while metadata is authoritative.
                cpuActivity[agent.id] = nil
                sessions = agent.id == antigravityOwner ? active : []
                state = sessions.map(\.state).max { $0.focusPriority < $1.focusPriority } ?? .idle
                detail = sessions.isEmpty ? "IDLE" : "ACTIVE SESSIONS: \(sessions.count)"
            } else {
                let activityProcesses = Self.collectProcessTree(
                    roots: roots, childrenByPPID: childrenByPPID, exclusionPolicy: exclusionPolicy
                ).filter {
                    (agent.hasBundleIdentifier || !hostPIDs.contains($0.pid)) &&
                        (pids.contains($0.pid) || !Self.isShellNoise($0))
                }
                totalCPU = activityProcesses.reduce(0) { $0 + $1.cpuPercent }
                var activity = cpuActivity[agent.id] ?? CPUActivity(pids: pids)
                if activity.pids != pids { activity = CPUActivity(pids: pids) }
                // UI-triggered refreshes can arrive twice within one regular CPU sampling interval.
                let high = totalCPU >= activeCPUThreshold
                let sustained = high && (activity.highSince.map { now.timeIntervalSince($0) >= 0.75 } ?? false)
                if sustained {
                    activity.lastActive = now
                    activity.runStartedAt = activity.runStartedAt ?? activity.highSince
                }
                activity.highSince = high ? (activity.highSince ?? now) : nil
                lastActivity = activity.lastActive ?? now

                if sustained {
                    state = .running
                    detail = String(format: "CPU %.1f%%", totalCPU)
                } else if now.timeIntervalSince(lastActivity) <= idleCooldownSeconds, activity.lastActive != nil {
                    state = .waiting
                    detail = "AWAITING"
                } else {
                    state = .idle
                    activity.runStartedAt = nil
                    detail = String(format: "IDLE %.1f%%", totalCPU)
                }

                cpuActivity[agent.id] = activity
                runStartedAt = activity.runStartedAt
                if state == .running || state == .waiting {
                    let busiest = activityProcesses.max(by: { $0.cpuPercent < $1.cpuPercent })
                    activeProcess = busiest.map { agent.telemetryProcessName($0.name) }
                    if includeConsole && codexThreads.isEmpty {
                        let active = activityProcesses.filter { $0.cpuPercent > 0 }
                        let children = active.filter { !pids.contains($0.pid) }
                        workers = Array((children.isEmpty ? active : children).sorted {
                            $0.cpuPercent == $1.cpuPercent ? $0.pid < $1.pid : $0.cpuPercent > $1.cpuPercent
                        }.prefix(3))
                    }
                }
            }

            // Keep the CPU debounce warm so ending a Codex thread returns directly to the sampled state.
            if !codexThreads.isEmpty {
                state = .running
                detail = "RUNNING THREADS: \(codexThreads.count)"
                totalCPU = 0
                activeProcess = nil
                runStartedAt = codexThreads.first?.startedAt
                lastActivity = now
            }

            var status = AgentLiveStatus(
                agent: agent, matchingPIDs: pids, matchingPGIDs: pgids, totalCPUPercent: totalCPU,
                state: state, statusDetail: detail, lastActivityAt: lastActivity, activeProcessName: activeProcess
            )
            status.activeWorkers = workers
            status.runStartedAt = runStartedAt
            status.antigravitySessions = sessions
            status.codexThreads = codexThreads
            return status
        }
        return (statuses, threads)
    }

    static func enrolledHostPIDs(
        _ enabled: [EnrolledAgent],
        samples: [ProcessSample],
        childrenByPPID: [Int32: [ProcessSample]]
    ) -> Set<Int32> {
        let hosts = enabled.filter(\.hasBundleIdentifier)
        guard !hosts.isEmpty else { return [] }
        let roots = samples.filter { sample in hosts.contains { $0.matches(sample) } }
        // A protected or noisy intermediary still belongs to its host and cannot expose its children to CLI rules.
        return Set(collectProcessTree(roots: roots, childrenByPPID: childrenByPPID, exclusionPolicy: nil).map(\.pid))
    }

    private static func isShellNoise(_ sample: ProcessSample) -> Bool {
        let name = sample.name.lowercased()
        let path = sample.executablePath?.lowercased() ?? ""
        return shellNoiseMarkers.contains { name.contains($0) || path.contains($0) }
    }

    public func buildPulseMessage(
        statuses: [AgentLiveStatus],
        isSystemFrozen: Bool,
        hasActiveGate: Bool,
        activeGateRule: String? = nil,
        testPeakUntil: Date? = nil,
        now: Date = Date()
    ) -> PulseMessage {
        buildTelemetry(statuses: statuses, isSystemFrozen: isSystemFrozen, hasActiveGate: hasActiveGate,
                       activeGateRule: activeGateRule, testPeak: testPeakUntil.map { now < $0 } ?? false).pulse
    }

    func buildTelemetry(
        statuses: [AgentLiveStatus],
        isSystemFrozen: Bool,
        hasActiveGate: Bool,
        activeGateRule: String? = nil,
        testPeak: Bool = false,
        testDual: Bool = false,
        t3Threads: [T3ActiveThread] = []
    ) -> RadarTelemetry {
        let dots = padDots(statuses.map(\.state.dotCode))
        let dominant = dominantAgent(in: statuses)
        if isSystemFrozen {
            return RadarTelemetry(PulseMessage(
                agent: dominant?.agent.telemetryName ?? "PulseKey", state: .frozen, bpm: 45, amp: 0.2,
                color: AgentState.frozen.defaultColorHex, dots: padDots([]), msg: "USB UNPLUGGED - FROZEN"
            ))
        }
        if hasActiveGate {
            return RadarTelemetry(PulseMessage(
                agent: dominant?.agent.telemetryName ?? "Gate", state: .error, bpm: 168, amp: 1, color: "#EF4444",
                dots: dots, msg: "GATE: \(activeGateRule ?? "CONFIRM")"
            ))
        }
        if testDual {
            let lanes = [
                PulseLane(tag: "HYD-H", color: "#00E5FF", bpm: 118, amp: 0.88, state: .running),
                PulseLane(tag: "SOL-H", color: "#10B981", bpm: 106, amp: 0.76, state: .running)
            ]
            return RadarTelemetry(PulseMessage(
                agent: "SelfTest", state: .running, bpm: lanes[0].bpm, amp: lanes[0].amp, color: lanes[0].color,
                dots: padDots([2, 2]), msg: "TEST: HYD-H + SOL-H", lanes: lanes
            ), laneModelLabels: ["gemini-4", "gpt-6.2"])
        }
        if testPeak {
            return RadarTelemetry(PulseMessage(
                agent: "SelfTest", state: .running, bpm: 165, amp: 1, color: "#10B981",
                dots: padDots([2, 2, 2]), msg: "TEST PEAK TELEMETRY"
            ))
        }
        guard let dominant else {
            return RadarTelemetry(PulseMessage(
                agent: "PulseKey", state: .idle, bpm: AgentState.idle.defaultBPM, amp: 0.35,
                color: AgentState.idle.defaultColorHex, dots: dots, msg: "OPT-IN: 0 ENROLLED"
            ))
        }

        let t3Owner = statuses.first {
            $0.agent.isEnabled && $0.agent.isT3Code && $0.primaryPID != nil && $0.state == .running
        }
        var candidates: [LaneCandidate] = []
        for status in statuses {
            if status.id == t3Owner?.id, !t3Threads.isEmpty {
                for (index, thread) in t3Threads.prefix(PulseKeyProtocol.maxLanes).enumerated() {
                    candidates.append(LaneCandidate(status: status, thread: thread,
                                                    bpmOffset: index * -7))
                }
            } else if !status.antigravitySessions.isEmpty {
                candidates += status.antigravitySessions.map { LaneCandidate(status: status, session: $0) }
            } else if !status.codexThreads.isEmpty {
                for (index, thread) in status.codexThreads.prefix(PulseKeyProtocol.maxLanes).enumerated() {
                    candidates.append(LaneCandidate(status: status, codexThread: thread, bpmOffset: index * 7))
                }
            } else if status.primaryPID != nil && (status.state == .running || status.state == .waiting) {
                candidates.append(LaneCandidate(status: status))
            }
        }
        if candidates.isEmpty { candidates.append(LaneCandidate(status: dominant)) }

        // Limit by focus priority, then restore enrollment/thread order so the traces stay in place.
        let ranked = candidates.indices.sorted {
            let lhs = candidates[$0], rhs = candidates[$1]
            if lhs.state != rhs.state { return lhs.state.focusPriority > rhs.state.focusPriority }
            if lhs.cpu != rhs.cpu { return lhs.cpu > rhs.cpu }
            if lhs.status.lastActivityAt != rhs.status.lastActivityAt {
                return lhs.status.lastActivityAt > rhs.status.lastActivityAt
            }
            return $0 < $1
        }
        let selected = ranked.prefix(PulseKeyProtocol.maxLanes).sorted()
        let visible = selected.map { candidates[$0] }
        let dominantIndex = selected.firstIndex(of: ranked[0]) ?? 0
        let colors = LaneCandidate.colors(for: visible)
        let lanes = zip(visible, colors).map { $0.lane(color: $1) }
        let lead = lanes[dominantIndex]
        let owner = visible[dominantIndex]
        let modelLabels = visible.map(\.modelLabel)
        let message = lead.state == .running && lanes.count > 1
            ? concurrentRunningMessage(lanes: lanes, modelLabels: modelLabels) : owner.message
        return RadarTelemetry(PulseMessage(
            agent: owner.status.agent.telemetryName, state: lead.state, bpm: lead.bpm, amp: lead.amp,
            color: lead.color, dots: dots, msg: message, lanes: lanes
        ), laneAgentIDs: visible.map { $0.status.id }, laneModelLabels: modelLabels)
    }

    private func concurrentRunningMessage(lanes: [PulseLane], modelLabels: [String?]) -> String {
        let prefix = "RUN: "
        let tags = lanes.prefix(2).map(\.tag)
        if lanes.count == 2 {
            let summaries = zip(tags, modelLabels).map { tag, model in
                model.map { "\(tag) \($0)" } ?? tag
            }
            let detailed = prefix + summaries.joined(separator: " + ")
            if detailed.utf8.count <= PulseKeyProtocol.maxPulseMessageBytes { return detailed }
        }
        let omitted = lanes.count - tags.count
        let suffix = omitted > 0 ? " (+\(omitted))" : ""
        let compact = prefix + tags.joined(separator: " + ") + suffix
        if compact.utf8.count <= PulseKeyProtocol.maxPulseMessageBytes { return compact }
        return prefix + tags.joined(separator: "+") + suffix
    }

    public func dominantAgent(in statuses: [AgentLiveStatus]) -> AgentLiveStatus? {
        if statuses.allSatisfy({ $0.state == .idle }) {
            return statuses.first { $0.primaryPID != nil } ?? statuses.first
        }
        return statuses.max { lhs, rhs in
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

    /// Collects all non-protected descendant processes reachable from `roots` via `ppid -> pid`.
    /// Roots remain first in order so `primaryPID` stays anchored on the main app/process.
    public static func collectProcessTree(
        roots: [ProcessSample],
        allSamples: [ProcessSample],
        exclusionPolicy: ExclusionPolicy = ExclusionPolicy()
    ) -> [ProcessSample] {
        let childrenByPPID = Dictionary(grouping: allSamples, by: \.ppid)
        return collectProcessTree(
            roots: roots,
            childrenByPPID: childrenByPPID,
            exclusionPolicy: exclusionPolicy
        )
    }

    static func collectProcessTree(
        roots: [ProcessSample],
        childrenByPPID: [Int32: [ProcessSample]],
        exclusionPolicy: ExclusionPolicy?
    ) -> [ProcessSample] {
        var result: [ProcessSample] = []
        var visited = Set<Int32>()
        var queue: [Int32] = []

        for root in roots {
            guard visited.insert(root.pid).inserted else { continue }
            result.append(root)
            queue.append(root.pid)
        }

        var cursor = 0
        while cursor < queue.count {
            let parentPID = queue[cursor]
            cursor += 1
            guard let children = childrenByPPID[parentPID] else { continue }
            for child in children {
                guard exclusionPolicy?.isProtected(child) != true else { continue }
                guard visited.insert(child.pid).inserted else { continue }
                result.append(child)
                queue.append(child.pid)
            }
        }

        return result
    }

    /// Computes total CPU% across `root` and all its non-protected descendants.
    public static func aggregatedCPUPercent(
        for root: ProcessSample,
        in allSamples: [ProcessSample],
        exclusionPolicy: ExclusionPolicy = ExclusionPolicy()
    ) -> Double {
        let tree = collectProcessTree(
            roots: [root],
            allSamples: allSamples,
            exclusionPolicy: exclusionPolicy
        )
        return tree.reduce(0.0) { $0 + $1.cpuPercent }
    }
}

/// Filters and ranks running processes for the opt-in process picker, hiding background helper noise by default.
public enum ProcessPickerFilter {
    private static let noiseNameSubstrings: [String] = [
        "helper",
        "renderer",
        "crashpad",
        "shipit",
        "widget",
        "aperitif",
        "resource-monitor",
        "font-daemon",
        "xpcservice",
        "quicklook",
        "thumbnail",
        "mdworker",
        "gpu-process",
        "plug-in",
        "plugin",
        "extension"
    ]

    private static let noisePathSubstrings: [String] = [
        "/contents/frameworks/",
        "/plugins/",
        ".appex/",
        "/xpcservices/",
        "/helpers/"
    ]

    private static let noiseBundleSuffixes: [String] = [
        ".helper",
        ".renderer",
        ".widget",
        ".extension",
        ".xpc",
        ".shipit"
    ]

    public static func isNoiseHelperProcess(_ sample: ProcessSample) -> Bool {
        let lowerName = sample.name.lowercased()
        if noiseNameSubstrings.contains(where: { lowerName.contains($0) }) {
            return true
        }
        if let path = sample.executablePath?.lowercased(),
           noisePathSubstrings.contains(where: { path.contains($0) }) {
            return true
        }
        if let bundle = sample.bundleIdentifier?.lowercased(),
           noiseBundleSuffixes.contains(where: { bundle.hasSuffix($0) }) {
            return true
        }
        return false
    }

    public static func filterSelectable(
        samples: [ProcessSample],
        enrolledAgents: [EnrolledAgent],
        userExclusions: [UserExclusionEntry],
        searchText: String = "",
        includeHelpers: Bool = false
    ) -> [ProcessSample] {
        let enrolledNames = Set(enrolledAgents.filter { !$0.hasBundleIdentifier }.map { $0.processName.lowercased() })
        let enrolledBundleIDs = Set(enrolledAgents.filter(\.hasBundleIdentifier).compactMap(\.bundleIdentifier))
        let userExcludedNames = Set(userExclusions.map { $0.processName.lowercased() })
        let policy = ExclusionPolicy(userExclusions: userExclusions)
        let childrenByPPID = Dictionary(grouping: samples, by: \.ppid)
        let hostPIDs = ProcessRadar.enrolledHostPIDs(enrolledAgents.filter(\.isEnabled), samples: samples,
                                                     childrenByPPID: childrenByPPID)

        // Precompute tree CPU per PID for stable ranking and deduplication.
        var treeCPUByPID: [Int32: Double] = [:]
        var bestByKey: [String: ProcessSample] = [:]

        for sample in samples {
            if policy.isSystemProtected(sample) { continue }
            if userExcludedNames.contains(sample.name.lowercased()) { continue }
            if let bundleID = sample.bundleIdentifier, !bundleID.isEmpty {
                if enrolledBundleIDs.contains(bundleID) { continue }
            } else if hostPIDs.contains(sample.pid) || enrolledNames.contains(sample.name.lowercased()) {
                continue
            }
            if !includeHelpers && isNoiseHelperProcess(sample) { continue }

            let treeCPU = ProcessRadar.collectProcessTree(
                roots: [sample],
                childrenByPPID: childrenByPPID,
                exclusionPolicy: policy
            ).reduce(0.0) { $0 + $1.cpuPercent }
            treeCPUByPID[sample.pid] = treeCPU

            let key = "\(sample.name.lowercased())|\(sample.bundleIdentifier ?? "")"
            if let existing = bestByKey[key] {
                let existingCPU = treeCPUByPID[existing.pid] ?? existing.cpuPercent
                if (sample.isGUIApp && !existing.isGUIApp) || treeCPU > existingCPU {
                    bestByKey[key] = sample
                }
            } else {
                bestByKey[key] = sample
            }
        }

        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return bestByKey.values
            .filter {
                needle.isEmpty ||
                $0.name.lowercased().contains(needle) ||
                ($0.bundleIdentifier?.lowercased().contains(needle) ?? false)
            }
            .sorted { lhs, rhs in
                if lhs.isGUIApp != rhs.isGUIApp { return lhs.isGUIApp && !rhs.isGUIApp }
                let lhsCPU = treeCPUByPID[lhs.pid] ?? lhs.cpuPercent
                let rhsCPU = treeCPUByPID[rhs.pid] ?? rhs.cpuPercent
                if lhsCPU != rhsCPU { return lhsCPU > rhsCPU }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }
}
