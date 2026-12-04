import Darwin
import XCTest
@testable import PulseKeyCore

final class ProcessRadarAndPickerTests: XCTestCase {
    func testCodexEnrollmentDistinguishesCLIFromDesktop() {
        XCTAssertTrue(PulseKeyPreferences.default.enrolledAgents.isEmpty)
        for name in ["codex", "Codex-CLI (Preview)"] {
            let agent = EnrolledAgent(displayName: name, processName: name)
            XCTAssertTrue(agent.isCodexCLI)
            XCTAssertFalse(agent.isCodexDesktop)
        }
        for name in ["ChatGPT", "Codex Desktop"] {
            let agent = EnrolledAgent(displayName: name, processName: name)
            XCTAssertTrue(agent.isCodexDesktop)
            XCTAssertFalse(agent.isCodexCLI)
        }
        let desktop = EnrolledAgent(displayName: "Desktop", processName: "codex", bundleIdentifier: "com.openai.codex")
        XCTAssertTrue(desktop.isCodexDesktop)
        XCTAssertFalse(desktop.isCodexCLI)
        let t3 = EnrolledAgent(displayName: "T3 Code", processName: "codex", bundleIdentifier: "com.t3tools.t3code")
        XCTAssertFalse(t3.isCodexDesktop)
        XCTAssertFalse(t3.isCodexCLI)
        let unrelated = EnrolledAgent(displayName: "ChatGPT", processName: "ChatGPT", bundleIdentifier: "other.chat")
        XCTAssertFalse(unrelated.isCodexDesktop)
        XCTAssertFalse(unrelated.isCodexCLI)
    }

    func testEnrolledHostsClaimDescendantsBeforeStandaloneCLI() {
        let codex = EnrolledAgent(displayName: "Codex CLI", processName: "codex")
        let t3 = EnrolledAgent(displayName: "T3 Code", processName: "T3 Code", bundleIdentifier: "com.t3tools.t3code")
        let chat = EnrolledAgent(displayName: "ChatGPT", processName: "ChatGPT", bundleIdentifier: "com.openai.codex")
        let antigravity = EnrolledAgent(displayName: "Antigravity", processName: "Antigravity",
                                        bundleIdentifier: "com.google.antigravity")
        let acp = ProcessSample(pid: 12, pgid: 12, ppid: 11, name: "antigravity", cpuPercent: 82)
        XCTAssertFalse(antigravity.matches(acp))
        XCTAssertFalse(antigravity.matches(ProcessSample(pid: 13, pgid: 13, ppid: 1, name: "antigravity",
                                                        bundleIdentifier: "com.google.antigravity.helper", isGUIApp: true)))
        let samples = [
            ProcessSample(pid: 10, pgid: 10, ppid: 1, name: "T3 Code (Beta)",
                          bundleIdentifier: "com.t3tools.t3code", isGUIApp: true),
            ProcessSample(pid: 11, pgid: 11, ppid: 10, name: "T3 Helper (Renderer)"),
            acp,
            ProcessSample(pid: 14, pgid: 14, ppid: 11, name: "codex", cpuPercent: 35),
            ProcessSample(pid: 20, pgid: 20, ppid: 1, name: "ChatGPT", bundleIdentifier: "com.openai.codex", isGUIApp: true),
            ProcessSample(pid: 21, pgid: 21, ppid: 20, name: "codex", cpuPercent: 37),
            ProcessSample(pid: 30, pgid: 30, ppid: 1, name: "codex", cpuPercent: 4)
        ]
        let enrolled = [codex, t3, chat, antigravity]
        let radar = ProcessRadar()
        let statuses = radar.evaluate(enrolledAgents: enrolled, samples: samples,
                                      isSystemFrozen: false, exclusionPolicy: ExclusionPolicy())
        XCTAssertEqual(statuses.map(\.matchingPIDs), [[30], [10], [20], []])
        XCTAssertEqual(statuses.map(\.totalCPUPercent), [4, 0, 37, 0])

        func cliEligible(_ agents: [EnrolledAgent], _ samples: [ProcessSample], frozen: Bool = false) -> Bool {
            ProcessRadar.metadataEligibility(enrolledAgents: agents, samples: samples, isSystemFrozen: frozen,
                                              exclusionPolicy: ExclusionPolicy()).codexCLI
        }
        let hostsOnly = samples.filter { $0.pid != 30 }
        XCTAssertTrue(cliEligible(enrolled, samples))
        XCTAssertFalse(cliEligible(enrolled, hostsOnly))
        XCTAssertFalse(cliEligible([t3, chat, antigravity], samples))
        XCTAssertFalse(cliEligible(enrolled, samples, frozen: true))
        let stoppedCLI = ProcessSample(pid: 30, pgid: 30, ppid: 1, name: "codex", isStopped: true)
        XCTAssertFalse(cliEligible(enrolled, hostsOnly + [stoppedCLI]))
        var disabledCLI = codex
        disabledCLI.isEnabled = false
        XCTAssertFalse(cliEligible([disabledCLI, t3, chat, antigravity], samples))

        let staleCLIThreads = [CodexDesktopThread(id: "stale", model: nil, effort: nil, title: nil,
                                                  startedAt: nil, operations: [])]
        let withoutStandalone = radar.evaluate(enrolledAgents: enrolled, samples: hostsOnly, isSystemFrozen: false,
                                                exclusionPolicy: ExclusionPolicy(), now: Date(),
                                                codexCLIThreads: staleCLIThreads) { _ in [] }.statuses[0]
        XCTAssertEqual(withoutStandalone.matchingPIDs, [])
        XCTAssertEqual(withoutStandalone.state, .idle)
        XCTAssertEqual(withoutStandalone.codexThreads, [])
    }

    func testIdleTickerKeepsTheEnrolledAppNameAcrossProcessJitter() {
        let radar = ProcessRadar()
        let app = EnrolledAgent(displayName: "Antigravity (Beta)", processName: "antigravity",
                                bundleIdentifier: "com.google.antigravity")
        let chat = EnrolledAgent(displayName: "ChatGPT", processName: "ChatGPT", bundleIdentifier: "com.openai.codex")
        for (rootCPU, workerCPU, chatCPU) in [(0.0, 0.1, 0.0), (0.1, 0.0, 0.2), (2.0, 2.5, 0.0)] {
            let samples = [
                ProcessSample(pid: 10, pgid: 10, ppid: 1, name: "antigravity", bundleIdentifier: app.bundleIdentifier,
                              cpuPercent: rootCPU, isGUIApp: true),
                ProcessSample(pid: 11, pgid: 10, ppid: 10, name: "language_server", cpuPercent: workerCPU),
                ProcessSample(pid: 20, pgid: 20, ppid: 1, name: "ChatGPT", bundleIdentifier: chat.bundleIdentifier,
                              cpuPercent: chatCPU, isGUIApp: true)
            ]
            let statuses = radar.evaluate(enrolledAgents: [app, chat], samples: samples, isSystemFrozen: false,
                                          exclusionPolicy: ExclusionPolicy())
            let pulse = radar.buildPulseMessage(statuses: statuses, isSystemFrozen: false, hasActiveGate: false)
            XCTAssertEqual(pulse.msg, "IDLE: Antigravity")
            XCTAssertEqual(pulse.bpm, 58)
        }
        XCTAssertEqual(radar.buildPulseMessage(statuses: [], isSystemFrozen: false, hasActiveGate: false).bpm, 58)
    }

    func testConsoleShowsTheTopThreeOwnedWorkersOnlyWhileVisible() {
        let radar = ProcessRadar()
        let agent = EnrolledAgent(displayName: "ChatGPT", processName: "ChatGPT", bundleIdentifier: "com.openai.codex")
        let start = Date(timeIntervalSince1970: 100)
        let samples = [
            ProcessSample(pid: 10, pgid: 10, ppid: 1, name: "ChatGPT", bundleIdentifier: agent.bundleIdentifier,
                          cpuPercent: 60, isGUIApp: true),
            ProcessSample(pid: 11, pgid: 10, ppid: 10, name: "codex", cpuPercent: 30),
            ProcessSample(pid: 12, pgid: 10, ppid: 11, name: "swift", cpuPercent: 15),
            ProcessSample(pid: 13, pgid: 10, ppid: 11, name: "git", cpuPercent: 2),
            ProcessSample(pid: 14, pgid: 10, ppid: 11, name: "make", cpuPercent: 1),
            ProcessSample(pid: 15, pgid: 10, ppid: 10, name: "WebKit.WebContent", cpuPercent: 100)
        ]
        func evaluate(_ offset: TimeInterval, visible: Bool) -> [AgentLiveStatus] {
            radar.evaluate(enrolledAgents: [agent], samples: samples, isSystemFrozen: false,
                           exclusionPolicy: ExclusionPolicy(), now: start.addingTimeInterval(offset),
                           includeConsole: visible, readT3Threads: { _ in [] }).statuses
        }
        _ = evaluate(0, visible: false)
        let hidden = evaluate(1, visible: false)
        XCTAssertEqual(hidden.first?.state, .running)
        XCTAssertEqual(hidden.first?.activeWorkers, [])
        let shown = evaluate(2, visible: true)
        let cards = radar.liveConsoleCards(statuses: shown, threads: [], details: [])
        XCTAssertEqual(cards.map(\.agentID), [agent.id])
        XCTAssertEqual(cards.first?.startedAt, start)
        XCTAssertEqual(cards.first?.operations.map(\.summary), ["codex · 30.0% CPU", "swift · 15.0% CPU", "git · 2.0% CPU"])
    }

    func testPickerKeepsIndependentlyRunningSameNameCLISelectable() {
        let gui = EnrolledAgent(displayName: "Antigravity", processName: "Antigravity",
                                bundleIdentifier: "com.google.antigravity")
        let samples = [
            ProcessSample(pid: 10, pgid: 10, ppid: 1, name: "Antigravity",
                          bundleIdentifier: gui.bundleIdentifier, isGUIApp: true),
            ProcessSample(pid: 11, pgid: 11, ppid: 10, name: "antigravity", cpuPercent: 120),
            ProcessSample(pid: 12, pgid: 12, ppid: 1, name: "antigravity")
        ]
        let options = ProcessPickerFilter.filterSelectable(samples: samples, enrolledAgents: [gui], userExclusions: [])
        XCTAssertEqual(options.map(\.pid), [12])
    }

    func testNativeCPUReadingConvertsTicksAndResetsInvalidBaselines() {
        func reading(_ ticks: UInt64, at uptime: UInt64, generation: UInt64 = 10) -> ProcessCPUReading {
            ProcessCPUReading(
                startSeconds: 42,
                startMicroseconds: generation,
                totalTicks: ticks,
                uptimeNanoseconds: uptime
            )
        }

        let timebase = 125.0 / 3.0
        let baseline = reading(8_000_000, at: 1_000_000_000)
        let next = reading(20_000_000, at: 2_000_000_000)
        XCTAssertEqual(baseline.percent(since: nil, nanosecondsPerTick: timebase), 0)
        XCTAssertEqual(next.percent(since: baseline, nanosecondsPerTick: timebase), 50, accuracy: 0.001)
        XCTAssertEqual(
            reading(44_000_000, at: 2_000_000_000).percent(since: baseline, nanosecondsPerTick: timebase),
            150, accuracy: 0.001
        )
        XCTAssertEqual(reading(20_000_000, at: 2_000_000_000, generation: 11)
            .percent(since: baseline, nanosecondsPerTick: timebase), 0)
        XCTAssertEqual(reading(7_000_000, at: 2_000_000_000)
            .percent(since: baseline, nanosecondsPerTick: timebase), 0)
        XCTAssertEqual(reading(20_000_000, at: 1_000_000_000)
            .percent(since: baseline, nanosecondsPerTick: timebase), 0)
    }

    func testNativeSamplerReportsCurrentPIDAndFirstSampleBaseline() throws {
        let sampler = MacOSProcessSampler()
        let samples = sampler.sampleProcesses()
        let current = try XCTUnwrap(samples.first { $0.pid == getpid() })
        XCTAssertEqual(current.ppid, getppid())
        XCTAssertEqual(current.pgid, getpgrp())
        XCTAssertFalse(current.name.isEmpty)
        XCTAssertNotNil(current.executablePath)
        XCTAssertFalse(current.isStopped)
        XCTAssertEqual(current.cpuPercent, 0)

        let launchd = try XCTUnwrap(samples.first { $0.pid == 1 })
        XCTAssertEqual(launchd.name, "launchd")
        XCTAssertEqual(launchd.ppid, 0)
        XCTAssertEqual(launchd.pgid, 1)
    }

    func testProcessRadarAggregatesDescendantTreeCPUWhileAnchoringPrimaryPID() {
        let radar = ProcessRadar()
        let agent = EnrolledAgent(
            displayName: "Antigravity",
            processName: "Antigravity",
            bundleIdentifier: "com.google.antigravity",
            isEnabled: true
        )

        let samples: [ProcessSample] = [
            ProcessSample(
                pid: 100,
                pgid: 100,
                ppid: 1,
                name: "Antigravity",
                bundleIdentifier: "com.google.antigravity",
                executablePath: "/Applications/Antigravity.app/Contents/MacOS/Antigravity",
                cpuPercent: 0.5,
                isGUIApp: true
            ),
            ProcessSample(
                pid: 101,
                pgid: 100,
                ppid: 100,
                name: "Antigravity Helper (Renderer)",
                executablePath: "/Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper (Renderer).app/Contents/MacOS/Antigravity Helper (Renderer)",
                cpuPercent: 12.0,
                isGUIApp: false
            ),
            ProcessSample(
                pid: 102,
                pgid: 100,
                ppid: 101,
                name: "language_server",
                executablePath: "/Applications/Antigravity.app/Contents/Resources/bin/language_server",
                cpuPercent: 8.5,
                isGUIApp: false
            ),
            // Unrelated process should not be counted
            ProcessSample(
                pid: 200,
                pgid: 200,
                ppid: 1,
                name: "Safari",
                bundleIdentifier: "com.apple.Safari",
                cpuPercent: 40.0,
                isGUIApp: true
            )
        ]

        let now = Date()
        func evaluate(_ seconds: TimeInterval, in processes: [ProcessSample] = samples) -> [AgentLiveStatus] {
            radar.evaluate(enrolledAgents: [agent], samples: processes, isSystemFrozen: false,
                           exclusionPolicy: ExclusionPolicy(), now: now.addingTimeInterval(seconds))
        }
        let shellOnly = Array(samples.prefix(2)) + [
            ProcessSample(pid: 103, pgid: 100, ppid: 100, name: "Helper (GPU)", cpuPercent: 21),
            ProcessSample(pid: 104, pgid: 100, ppid: 100, name: "Utility",
                          executablePath: "/Antigravity/NetworkService", cpuPercent: 19),
            ProcessSample(pid: 105, pgid: 100, ppid: 100, name: "bare-modifier-monitor", cpuPercent: 17),
            ProcessSample(pid: 106, pgid: 100, ppid: 100, name: "browser_crashpad_handler", cpuPercent: 12),
            ProcessSample(pid: 107, pgid: 100, ppid: 100, name: "StorageService", cpuPercent: 11)
        ]
        XCTAssertEqual(evaluate(0, in: shellOnly)[0].state, .idle)
        XCTAssertEqual(evaluate(1, in: shellOnly)[0].totalCPUPercent, 0.5)
        XCTAssertEqual(evaluate(2)[0].state, .idle)
        XCTAssertEqual(evaluate(2.1)[0].state, .idle)
        XCTAssertEqual(evaluate(3, in: shellOnly)[0].state, .idle)
        XCTAssertEqual(evaluate(4)[0].state, .idle)
        let statuses = evaluate(5)
        XCTAssertEqual(statuses.count, 1)
        let status = statuses[0]
        XCTAssertEqual(status.state, .running)
        XCTAssertEqual(status.primaryPID, 100)
        XCTAssertEqual(status.matchingPIDs, [100])
        XCTAssertEqual(status.totalCPUPercent, 9.0, accuracy: 0.01)
        XCTAssertEqual(radar.buildPulseMessage(statuses: statuses, isSystemFrozen: false, hasActiveGate: false).msg,
                       "RUN: Antigravity 9.0%")
        XCTAssertEqual(status.activeProcessName, "Antigravity")
        XCTAssertEqual(evaluate(6, in: shellOnly)[0].state, .waiting)
        XCTAssertEqual(evaluate(9, in: shellOnly)[0].state, .waiting)
        XCTAssertEqual(evaluate(10, in: shellOnly)[0].state, .idle)
        XCTAssertEqual(evaluate(11)[0].state, .idle)
        XCTAssertEqual(evaluate(12, in: shellOnly)[0].state, .idle)
    }

    func testProcessTreeSkipsProtectedDescendantsAndHandlesCycles() {
        let policy = ExclusionPolicy(userExclusions: [
            UserExclusionEntry(processName: "excluded-worker")
        ])

        let root = ProcessSample(pid: 500, pgid: 500, ppid: 502, name: "T3 Code (Beta)", cpuPercent: 1.0, isGUIApp: true)
        let worker = ProcessSample(pid: 501, pgid: 500, ppid: 500, name: "node", cpuPercent: 9.0, isGUIApp: false)
        let cycleNode = ProcessSample(pid: 502, pgid: 500, ppid: 501, name: "sub-runner", cpuPercent: 4.0, isGUIApp: false)
        let excludedChild = ProcessSample(pid: 503, pgid: 503, ppid: 500, name: "excluded-worker", cpuPercent: 50.0, isGUIApp: false)
        let protectedChild = ProcessSample(pid: 504, pgid: 504, ppid: 500, name: "sshd", cpuPercent: 30.0, isGUIApp: false)

        let all = [root, worker, cycleNode, excludedChild, protectedChild]
        let cpu = ProcessRadar.aggregatedCPUPercent(for: root, in: all, exclusionPolicy: policy)
        XCTAssertEqual(cpu, 14.0, accuracy: 0.01)
    }

    func testProcessPickerFiltersHelperNoiseAndPreservesMainAppsAndCLIs() {
        let samples: [ProcessSample] = [
            ProcessSample(
                pid: 10, pgid: 10, ppid: 1,
                name: "Antigravity",
                bundleIdentifier: "com.google.antigravity",
                executablePath: "/Applications/Antigravity.app/Contents/MacOS/Antigravity",
                cpuPercent: 0.4,
                isGUIApp: true
            ),
            ProcessSample(
                pid: 11, pgid: 10, ppid: 10,
                name: "Antigravity Helper (Renderer)",
                executablePath: "/Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper (Renderer).app/Contents/MacOS/Antigravity Helper (Renderer)",
                cpuPercent: 15.0,
                isGUIApp: false
            ),
            ProcessSample(
                pid: 12, pgid: 12, ppid: 10,
                name: "ShipIt",
                executablePath: "/Applications/Antigravity.app/Contents/Frameworks/Squirrel.framework/Resources/ShipIt",
                cpuPercent: 0.1,
                isGUIApp: false
            ),
            ProcessSample(
                pid: 20, pgid: 20, ppid: 1,
                name: "T3 Code (Beta)",
                bundleIdentifier: "dev.t3.code",
                executablePath: "/Applications/T3 Code (Beta).app/Contents/MacOS/T3 Code (Beta)",
                cpuPercent: 1.0,
                isGUIApp: true
            ),
            ProcessSample(
                pid: 21, pgid: 20, ppid: 20,
                name: "T3 Code (Beta) Helper",
                executablePath: "/Applications/T3 Code (Beta).app/Contents/Frameworks/T3 Code (Beta) Helper.app/Contents/MacOS/T3 Code (Beta) Helper",
                cpuPercent: 3.0,
                isGUIApp: false
            ),
            ProcessSample(
                pid: 22, pgid: 20, ppid: 20,
                name: "t3-resource-monitor",
                executablePath: "/Applications/T3 Code (Beta).app/Contents/Resources/resource-monitor/t3-resource-monitor",
                cpuPercent: 0.2,
                isGUIApp: false
            ),
            ProcessSample(
                pid: 30, pgid: 30, ppid: 1,
                name: "codex",
                executablePath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                cpuPercent: 2.5,
                isGUIApp: false
            ),
            ProcessSample(
                pid: 31, pgid: 31, ppid: 1,
                name: "CodexBarWidget",
                bundleIdentifier: "com.steipete.codexbar.widget",
                executablePath: "/Applications/CodexBar.app/Contents/PlugIns/CodexBarWidget.appex/Contents/MacOS/CodexBarWidget",
                cpuPercent: 0.1,
                isGUIApp: false
            ),
            ProcessSample(
                pid: 32, pgid: 32, ppid: 1,
                name: "Codex (Aperitif)",
                executablePath: "/Applications/ChatGPT.app/Contents/Frameworks/Codex Framework.framework/Helpers/Codex (Aperitif).app/Contents/MacOS/Codex (Aperitif)",
                cpuPercent: 0.5,
                isGUIApp: false
            ),
            ProcessSample(
                pid: 40, pgid: 40, ppid: 1,
                name: "Terminal",
                bundleIdentifier: "com.apple.Terminal",
                executablePath: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
                cpuPercent: 0.3,
                isGUIApp: true
            )
        ]

        let filtered = ProcessPickerFilter.filterSelectable(
            samples: samples,
            enrolledAgents: [],
            userExclusions: [],
            includeHelpers: false
        )
        let names = filtered.map(\.name)
        XCTAssertEqual(Set(names), Set(["Antigravity", "T3 Code (Beta)", "Terminal", "codex"]))
        // Antigravity tree CPU (0.4 + 15.0 + 0.1 = 15.5) > T3 Code tree CPU (1.0 + 3.0 + 0.2 = 4.2) > Terminal (0.3)
        XCTAssertEqual(names.first, "Antigravity")

        let withHelpers = ProcessPickerFilter.filterSelectable(
            samples: samples,
            enrolledAgents: [],
            userExclusions: [],
            includeHelpers: true
        )
        XCTAssertTrue(withHelpers.map(\.name).contains("Antigravity Helper (Renderer)"))
        XCTAssertTrue(withHelpers.map(\.name).contains("CodexBarWidget"))
    }
}
