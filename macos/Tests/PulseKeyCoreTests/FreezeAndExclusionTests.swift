import Darwin
import Foundation
import XCTest
@testable import PulseKeyCore

private final class MockSignalSender: SignalSender, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var recordedSignals: [(pgid: Int32, signal: Int32)] = []

    func sendToProcessGroup(_ pgid: Int32, signal: Int32) -> Int32 {
        lock.lock()
        recordedSignals.append((pgid, signal))
        lock.unlock()
        return 0
    }
}

final class FreezeAndExclusionTests: XCTestCase {
    func testFirstLaunchDefaultPreferencesHasEmptyEnrolledAgents() {
        XCTAssertTrue(PulseKeyPreferences.default.enrolledAgents.isEmpty)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pulsekey-pref-test-\(UUID().uuidString)")
        let store = PreferencesStore(fileURL: tempDir.appendingPathComponent("preferences.json"))
        let loaded = store.load()
        XCTAssertTrue(loaded.enrolledAgents.isEmpty)
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testExclusionPolicyProtectsSystemCoreAndUserExclusionsWithoutHardcodedProprietaryTools() {
        XCTAssertFalse(
            ExclusionPolicy.systemProtectedProcessNames.contains(where: {
                $0.localizedCaseInsensitiveContains("rdc") || $0.localizedCaseInsensitiveContains("remote desktop")
            })
        )

        let policy = ExclusionPolicy(
            userExclusions: [UserExclusionEntry(processName: "CustomRemoteTool")],
            currentPID: 4242
        )

        XCTAssertTrue(policy.isProtected(processName: "launchd"))
        XCTAssertTrue(policy.isProtected(processName: "WindowServer"))
        XCTAssertTrue(policy.isProtected(processName: "loginwindow"))
        XCTAssertTrue(policy.isProtected(processName: "Finder"))
        XCTAssertTrue(policy.isProtected(processName: "sshd"))
        XCTAssertTrue(policy.isProtected(processName: "PulseKey"))
        XCTAssertTrue(policy.isProtected(processName: "CustomRemoteTool"))
        XCTAssertFalse(policy.isProtected(processName: "codex"))

        let selfSample = ProcessSample(pid: 4242, pgid: 4242, ppid: 1, name: "AnyName")
        XCTAssertTrue(policy.isProtected(selfSample))
    }

    func testSoftFreezeOnlyStopsEnrolledNonProtectedAndResumesOnVerifiedMAC() {
        let sender = MockSignalSender()
        let controller = FreezeController(signalSender: sender, selfPGID: 9000)

        let enrolledCodex = EnrolledAgent(displayName: "Codex", processName: "codex", isEnabled: true)
        let disabledAgent = EnrolledAgent(displayName: "Disabled", processName: "aider", isEnabled: false)
        // Even if somehow enrolled, Finder / user-excluded process must never receive SIGSTOP.
        let enrolledFinder = EnrolledAgent(displayName: "Finder", processName: "Finder", isEnabled: true)

        let samples = [
            ProcessSample(pid: 201, pgid: 200, ppid: 100, name: "codex", cpuPercent: 25),
            ProcessSample(pid: 202, pgid: 200, ppid: 201, name: "codex", cpuPercent: 5),
            ProcessSample(pid: 301, pgid: 300, ppid: 100, name: "aider", cpuPercent: 10),
            ProcessSample(pid: 401, pgid: 400, ppid: 1, name: "Finder", bundleIdentifier: "com.apple.finder"),
            ProcessSample(pid: 501, pgid: 500, ppid: 1, name: "MyExcludedAgent"),
            ProcessSample(pid: 601, pgid: 600, ppid: 1, name: "UnenrolledApp")
        ]

        let policy = ExclusionPolicy(
            userExclusions: [UserExclusionEntry(processName: "MyExcludedAgent")],
            currentPID: 9000
        )

        let freezeResult = controller.freezeOnUnplug(
            enrolledAgents: [enrolledCodex, disabledAgent, enrolledFinder],
            samples: samples,
            exclusionPolicy: policy,
            deviceMAC: "48:CA:43:A4:CB:D0"
        )

        XCTAssertEqual(freezeResult.affectedPGIDs, [200])
        XCTAssertEqual(freezeResult.skippedProtectedCount, 1)
        XCTAssertTrue(controller.isFrozen)
        XCTAssertEqual(sender.recordedSignals.count, 1)
        XCTAssertEqual(sender.recordedSignals.first?.pgid, 200)
        XCTAssertEqual(sender.recordedSignals.first?.signal, SIGSTOP)

        // Mismatched MAC must NOT auto-resume.
        XCTAssertNil(
            controller.resumeOnVerifiedReconnect(
                incomingMAC: "AA:BB:CC:DD:EE:FF",
                boundMAC: "48:CA:43:A4:CB:D0"
            )
        )
        XCTAssertTrue(controller.isFrozen)

        // Matching MAC auto-resumes seamlessly with SIGCONT.
        let resumeResult = controller.resumeOnVerifiedReconnect(
            incomingMAC: "48:ca:43:a4:cb:d0",
            boundMAC: "48:CA:43:A4:CB:D0"
        )
        XCTAssertEqual(resumeResult?.affectedPGIDs, [200])
        XCTAssertFalse(controller.isFrozen)
        XCTAssertEqual(sender.recordedSignals.last?.pgid, 200)
        XCTAssertEqual(sender.recordedSignals.last?.signal, SIGCONT)
    }
}
