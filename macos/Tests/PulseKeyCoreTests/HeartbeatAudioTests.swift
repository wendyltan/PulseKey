import Foundation
import XCTest
@testable import PulseKeyCore

final class HeartbeatAudioTests: XCTestCase {
    func testLegacyPreferencesKeepEnrollmentAndUseMonitorBeep() throws {
        let agent = EnrolledAgent(displayName: "Codex", processName: "codex")
        let preferences = PulseKeyPreferences(enrolledAgents: [agent],
                                              hardware: HardwareConfig(brightness: 57, audioBeepEnabled: true))
        let encoded = try JSONEncoder().encode(preferences)
        XCTAssertEqual(try JSONDecoder().decode(PulseKeyPreferences.self, from: encoded), preferences)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var hardware = try XCTUnwrap(legacy["hardware"] as? [String: Any])
        hardware["audioPreset"] = "retroClick"
        hardware.removeValue(forKey: "welcomeMessage")
        legacy["hardware"] = hardware
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = PreferencesStore(fileURL: directory.appendingPathComponent("preferences.json"))
        try JSONSerialization.data(withJSONObject: legacy).write(to: store.fileURL)
        let decoded = store.load()
        XCTAssertEqual(decoded.enrolledAgents, [agent])
        XCTAssertEqual(decoded.hardware.brightness, 57)
        XCTAssertTrue(decoded.hardware.audioBeepEnabled)
        XCTAssertEqual(decoded.hardware.audioPreset, .icuBeep)

        hardware.removeValue(forKey: "audioBeepEnabled")
        hardware.removeValue(forKey: "audioPreset")
        legacy["hardware"] = hardware
        try JSONSerialization.data(withJSONObject: legacy).write(to: store.fileURL)
        XCTAssertFalse(store.load().hardware.audioBeepEnabled)
        XCTAssertEqual(store.load().hardware.audioPreset, .icuBeep)
        XCTAssertFalse(PulseKeyPreferences.default.hardware.audioBeepEnabled)
    }

    func testICUBeepHasASustainedCenterAndSmoothFades() {
        let tone = HeartbeatTone()
        let sampleRate = HeartbeatTone.sampleRate
        let samples = (0..<tone.frameCount).map(tone.sample(at:))
        let expectedFrameCount = Int(0.180 * sampleRate)
        XCTAssertEqual(samples.count, expectedFrameCount)
        guard samples.count == expectedFrameCount else { return }
        XCTAssertEqual(samples.first, 0)
        XCTAssertEqual(samples.last, 0)
        XCTAssertLessThan(abs(samples[1]), 0.000_1)
        XCTAssertLessThan(abs(samples[samples.count - 2]), 0.000_1)
        XCTAssertTrue(samples.allSatisfy { $0.isFinite && abs($0) <= 0.129 })
        let largestStep = zip(samples, samples.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        XCTAssertLessThan(largestStep, 0.025)
        let crossings = samples.indices.dropFirst().filter { samples[$0 - 1] < 0 && samples[$0] >= 0 }
        if let first = crossings.first, let last = crossings.last, first < last {
            let measured = Double(crossings.count - 1) * sampleRate / Double(last - first)
            XCTAssertEqual(measured, 880, accuracy: 5)
        } else {
            XCTFail("Expected multiple cycles of the carrier")
        }

        func peak(from startMs: Double, to endMs: Double) -> Float {
            let start = Int(startMs * sampleRate / 1_000)
            let length = Int((endMs - startMs) * sampleRate / 1_000)
            return samples.dropFirst(start).prefix(length).map(abs).max() ?? 0
        }

        let center = peak(from: 60, to: 110)
        XCTAssertEqual(center, 0.12, accuracy: 0.002)
        XCTAssertEqual(peak(from: 8, to: 9.5), center, accuracy: 0.002)
        XCTAssertEqual(peak(from: 155, to: 156.5), center, accuracy: 0.002)
        XCTAssertEqual(peak(from: 3.5, to: 4.5), center * 0.5, accuracy: 0.01)
        XCTAssertEqual(peak(from: 168.5, to: 169.5), center * 0.5, accuracy: 0.01)
        XCTAssertLessThan(peak(from: 0, to: 1), center * 0.05)
        XCTAssertLessThan(peak(from: 179, to: 180), center * 0.01)

        // The 50 ms steady window contains whole cycles of each harmonic.
        let steady = samples.dropFirst(Int(0.060 * sampleRate)).prefix(Int(0.050 * sampleRate))
        func amplitude(at frequency: Double) -> Double {
            var sine = 0.0
            var cosine = 0.0
            for (frame, sample) in steady.enumerated() {
                let phase = 2 * Double.pi * frequency * Double(frame) / sampleRate
                sine += Double(sample) * sin(phase)
                cosine += Double(sample) * cos(phase)
            }
            return 2 * hypot(sine, cosine) / Double(steady.count)
        }

        let fundamental = amplitude(at: 880)
        XCTAssertEqual(amplitude(at: 2_640) / fundamental, 0.111, accuracy: 0.001)
        XCTAssertEqual(amplitude(at: 4_400) / fundamental, 0.040, accuracy: 0.001)
        XCTAssertLessThan(amplitude(at: 1_760) / fundamental, 0.001)
        XCTAssertLessThan(amplitude(at: 3_520) / fundamental, 0.001)
    }

    func testRhythmOnlySchedulesAudibleStatesWhenEnabled() {
        for state in AgentState.allCases {
            let pulse = PulseMessage(agent: "Test", state: state, bpm: 118, amp: 0.88,
                                     color: "#00E5FF", dots: [], msg: "")
            XCTAssertNil(HeartbeatRhythm(enabled: false, pulse: pulse))
            let rhythm = HeartbeatRhythm(enabled: true, pulse: pulse)
            XCTAssertEqual(rhythm != nil, [.running, .waiting, .error].contains(state))
        }
        let radar = ProcessRadar()
        let gate = radar.buildPulseMessage(statuses: [], isSystemFrozen: false, hasActiveGate: true)
        XCTAssertNotNil(HeartbeatRhythm(enabled: true, pulse: gate))
        let selfTest = radar.buildTelemetry(statuses: [], isSystemFrozen: false, hasActiveGate: false, testDual: true)
        XCTAssertNotNil(HeartbeatRhythm(enabled: true, pulse: selfTest.pulse))
    }

    func testRhythmUsesRPeaksFromSharedClockAndLanePhase() throws {
        let first = PulseLane(tag: "HYD-H", color: "#00E5FF", bpm: 118, amp: 0.88, state: .running)
        let second = PulseLane(tag: "SOL-H", color: "#10B981", bpm: 106, amp: 0.76, state: .waiting)
        func rhythm(lanes: [PulseLane], phase: [Int]? = nil) throws -> HeartbeatRhythm {
            let pulse = PulseMessage(agent: "Test", state: first.state, bpm: first.bpm, amp: first.amp,
                                     color: first.color, dots: [], msg: "", lanes: lanes, phase: phase)
            return try XCTUnwrap(HeartbeatRhythm(enabled: true, pulse: pulse))
        }
        let single = try rhythm(lanes: [first])
        XCTAssertEqual(single.millisecondsToNextPeak(at: 149), 1)
        XCTAssertEqual(single.millisecondsToNextPeak(at: 150), 509)
        let dual = try rhythm(lanes: [first, second])
        XCTAssertEqual(dual.millisecondsToNextPeak(at: 150), 395)
        XCTAssertEqual(dual.millisecondsToNextPeak(at: 544), 1)

        let retimed = PulseLane(tag: first.tag, color: first.color, bpm: 100, amp: first.amp, state: first.state)
        let offset = try rhythm(lanes: [retimed], phase: [7_700])
        XCTAssertEqual(offset.millisecondsToNextPeak(at: 99), 1)
        XCTAssertEqual(offset.millisecondsToNextPeak(at: 959_999), 101)
        XCTAssertEqual(offset.millisecondsToNextPeak(at: 960_099), 1)
    }

    func testPreviewPlaysOnceWhileMutedAndReleasesAudioAfterPlayback() throws {
        let output = RecordingHeartbeatOutput()
        let engine = makeEngine(output)
        let start = futureClockTick()
        let idle = PulseMessage(agent: "-", state: .idle, bpm: 60, amp: 0.1, color: "#00E5FF", dots: [], msg: "")
        engine.update(HeartbeatRhythm(enabled: false, pulse: idle), at: start)
        XCTAssertFalse(engine.needsAudio)
        XCTAssertEqual(output.prepareCount, 0)

        let completed = LockedPreviewID()
        engine.preview(at: start) { completed.set($0) }
        XCTAssertTrue(engine.needsAudio)
        XCTAssertEqual(output.playCount, 1)
        engine.tick(at: start + .milliseconds(HeartbeatTone.durationMs - 1))
        XCTAssertTrue(engine.needsAudio)
        XCTAssertEqual(output.playCount, 1)
        engine.tick(at: start + .milliseconds(HeartbeatTone.durationMs))
        XCTAssertTrue(engine.needsAudio)
        try XCTUnwrap(output.completion)()
        engine.finishPreview(try XCTUnwrap(completed.get()))
        XCTAssertFalse(engine.needsAudio)
        engine.tick(at: start + .seconds(1))
        XCTAssertEqual(output.playCount, 1)
    }

    func testActiveRhythmPreparesOnceAndSkipsPeaksDuringPreview() throws {
        let output = RecordingHeartbeatOutput()
        let engine = makeEngine(output)
        let start = futureClockTick()
        let clock = Int(start.uptimeNanoseconds / 1_000_000) % PulseKeyProtocol.ecgClockPeriodMilliseconds
        let pulse = PulseMessage(agent: "Test", state: .running, bpm: 120, amp: 0.7,
                                 color: "#00E5FF", dots: [], msg: "")
        let rhythm = try XCTUnwrap(HeartbeatRhythm(enabled: true, pulse: pulse))
        let peak = start + .milliseconds(rhythm.millisecondsToNextPeak(at: clock))
        engine.update(rhythm, at: start)
        engine.update(rhythm, at: start)
        engine.tick(at: peak - .milliseconds(1))
        XCTAssertEqual(output.prepareCount, 1)
        XCTAssertEqual(output.playCount, 0)
        engine.tick(at: peak)
        XCTAssertEqual(output.playCount, 1)
        let nextPeak = peak + .milliseconds(500)
        let completed = LockedPreviewID()
        engine.preview(at: nextPeak - .milliseconds(1)) { completed.set($0) }
        engine.tick(at: nextPeak)
        XCTAssertEqual(output.playCount, 2)
        try XCTUnwrap(output.completion)()
        engine.finishPreview(try XCTUnwrap(completed.get()))
        engine.tick(at: nextPeak + .milliseconds(500))
        XCTAssertEqual(output.playCount, 3)

        let lastPeak = nextPeak + .milliseconds(1_000)
        engine.preview(at: lastPeak - .milliseconds(1)) { completed.set($0) }
        engine.update(HeartbeatRhythm(enabled: false, pulse: pulse), at: lastPeak)
        engine.tick(at: lastPeak)
        XCTAssertTrue(engine.needsAudio)
        XCTAssertEqual(output.playCount, 4)
        try XCTUnwrap(output.completion)()
        engine.finishPreview(try XCTUnwrap(completed.get()))
        XCTAssertFalse(engine.needsAudio)
    }

    func testPreviewTimeoutAndFailedStartDoNotKeepAudioAlive() {
        let output = RecordingHeartbeatOutput()
        let engine = makeEngine(output)
        let start = futureClockTick()
        output.canPlay = false
        engine.preview(at: start) { _ in }
        XCTAssertFalse(engine.needsAudio)
        output.canPlay = true
        engine.preview(at: start) { _ in }
        engine.tick(at: start + .seconds(2))
        XCTAssertFalse(engine.needsAudio)
        XCTAssertEqual(output.cancelCount, 1)
    }

    private func makeEngine(_ output: RecordingHeartbeatOutput) -> HeartbeatAudioEngine {
        HeartbeatAudioEngine(queue: DispatchQueue(label: "heartbeat-audio-test"), playback: output, onEvent: {})
    }

    private func futureClockTick() -> DispatchTime {
        DispatchTime(uptimeNanoseconds: (DispatchTime.now().uptimeNanoseconds / 1_000_000 + 60_000) * 1_000_000)
    }
}

private final class RecordingHeartbeatOutput: HeartbeatAudioPlayback {
    var prepareCount = 0
    var playCount = 0
    var completion: (@Sendable () -> Void)?
    var canPlay = true
    var cancelCount = 0

    func prepare() {
        prepareCount += 1
    }

    func play(onPlayedBack: (@Sendable () -> Void)?) -> Bool {
        guard canPlay else { return false }
        playCount += 1
        completion = onPlayedBack
        return true
    }

    func cancel() {
        cancelCount += 1
    }
}

private final class LockedPreviewID: @unchecked Sendable {
    private let lock = NSLock()
    private var id: UUID?

    func set(_ id: UUID) { lock.withLock { self.id = id } }
    func get() -> UUID? { lock.withLock { id } }
}
