import Foundation
import XCTest
@testable import PulseKeyCore

final class HeartbeatAudioTests: XCTestCase {
    func testLegacyPreferencesKeepEnrollmentAndDefaultToMutedRetroClick() throws {
        let agent = EnrolledAgent(displayName: "Codex", processName: "codex")
        let preferences = PulseKeyPreferences(enrolledAgents: [agent],
                                              hardware: HardwareConfig(brightness: 57, audioBeepEnabled: true,
                                                                       audioPreset: .icuBeep))
        let encoded = try JSONEncoder().encode(preferences)
        XCTAssertEqual(try JSONDecoder().decode(PulseKeyPreferences.self, from: encoded), preferences)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var hardware = try XCTUnwrap(legacy["hardware"] as? [String: Any])
        hardware.removeValue(forKey: "audioPreset")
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
        XCTAssertEqual(decoded.hardware.audioPreset, .retroClick)

        hardware.removeValue(forKey: "audioBeepEnabled")
        legacy["hardware"] = hardware
        try JSONSerialization.data(withJSONObject: legacy).write(to: store.fileURL)
        XCTAssertFalse(store.load().hardware.audioBeepEnabled)
        XCTAssertFalse(PulseKeyPreferences.default.hardware.audioBeepEnabled)
    }

    func testRetroClickIsShortAndDamped() {
        let tone = HeartbeatTone(preset: .retroClick)
        let samples = assertCleanTone(tone, duration: 0.014, frequency: 420)
        let earlyPeak = samples[0..<samples.count / 3].map(abs).max() ?? 0
        let latePeak = samples.suffix(samples.count / 3).map(abs).max() ?? 0
        XCTAssertLessThan(latePeak, earlyPeak * 0.25)
    }

    func testICUBeepHasASustainedCenterAndSmoothFades() {
        let tone = HeartbeatTone(preset: .icuBeep)
        let samples = assertCleanTone(tone, duration: 0.036, frequency: 780)
        let firstMillisecond = samples.prefix(48).map(abs).max() ?? 0
        let center = samples[samples.count / 3..<samples.count * 2 / 3].map(abs).max() ?? 0
        let lastMillisecond = samples.suffix(48).map(abs).max() ?? 0
        XCTAssertLessThan(firstMillisecond, center * 0.3)
        XCTAssertLessThan(lastMillisecond, center * 0.3)
    }

    private func assertCleanTone(_ tone: HeartbeatTone, duration: Double, frequency: Double) -> [Float] {
        let samples = (0..<tone.frameCount).map(tone.sample(at:))
        XCTAssertEqual(Double(samples.count) / HeartbeatTone.sampleRate, duration, accuracy: 0.000_001)
        XCTAssertEqual(samples.first, 0)
        XCTAssertEqual(samples.last, 0)
        XCTAssertLessThan(abs(samples[1]), 0.000_1)
        XCTAssertLessThan(abs(samples[samples.count - 2]), 0.000_1)
        XCTAssertTrue(samples.allSatisfy { $0.isFinite && abs($0) < 1 })
        XCTAssertGreaterThan(samples.map(abs).max() ?? 0, 0.05)
        let largestStep = zip(samples, samples.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        XCTAssertLessThan(largestStep, 0.025)
        let crossings = samples.indices.dropFirst().filter { samples[$0 - 1] < 0 && samples[$0] > 0 }
        if let first = crossings.first, let last = crossings.last, first < last {
            let measured = Double(crossings.count - 1) * HeartbeatTone.sampleRate / Double(last - first)
            XCTAssertEqual(measured, frequency, accuracy: 5)
        } else {
            XCTFail("Expected multiple cycles of the carrier")
        }
        return samples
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
        engine.update(HeartbeatRhythm(enabled: false, pulse: idle), preset: .retroClick, at: start)
        XCTAssertFalse(engine.needsAudio)
        XCTAssertEqual(output.prepared, [])

        let completed = LockedPreviewID()
        engine.preview(.icuBeep, at: start) { completed.set($0) }
        XCTAssertTrue(engine.needsAudio)
        XCTAssertEqual(output.played, [.icuBeep])
        engine.tick(at: start + .milliseconds(40))
        XCTAssertEqual(output.played, [.icuBeep])
        try XCTUnwrap(output.completion)()
        engine.finishPreview(try XCTUnwrap(completed.get()))
        XCTAssertFalse(engine.needsAudio)
        engine.tick(at: start + .seconds(1))
        XCTAssertEqual(output.played, [.icuBeep])
    }

    func testActiveRhythmPrewarmsNewPresetAndSkipsPeaksDuringPreview() throws {
        let output = RecordingHeartbeatOutput()
        let engine = makeEngine(output)
        let start = futureClockTick()
        let clock = Int(start.uptimeNanoseconds / 1_000_000) % PulseKeyProtocol.ecgClockPeriodMilliseconds
        let pulse = PulseMessage(agent: "Test", state: .running, bpm: 120, amp: 0.7,
                                 color: "#00E5FF", dots: [], msg: "")
        let rhythm = try XCTUnwrap(HeartbeatRhythm(enabled: true, pulse: pulse))
        let peak = start + .milliseconds(rhythm.millisecondsToNextPeak(at: clock))
        engine.update(rhythm, preset: .retroClick, at: start)
        engine.update(rhythm, preset: .icuBeep, at: start)
        engine.tick(at: peak - .milliseconds(1))
        XCTAssertEqual(output.prepared, [.retroClick, .icuBeep])
        XCTAssertEqual(output.played, [])
        engine.tick(at: peak)
        XCTAssertEqual(output.played, [.icuBeep])
        let nextPeak = peak + .milliseconds(500)
        let completed = LockedPreviewID()
        engine.preview(.retroClick, at: nextPeak - .milliseconds(1)) { completed.set($0) }
        engine.tick(at: nextPeak)
        XCTAssertEqual(output.played, [.icuBeep, .retroClick])
        try XCTUnwrap(output.completion)()
        engine.finishPreview(try XCTUnwrap(completed.get()))
        engine.tick(at: nextPeak + .milliseconds(500))
        XCTAssertEqual(output.played, [.icuBeep, .retroClick, .icuBeep])

        let lastPeak = nextPeak + .milliseconds(1_000)
        engine.preview(.retroClick, at: lastPeak - .milliseconds(1)) { completed.set($0) }
        engine.update(HeartbeatRhythm(enabled: false, pulse: pulse), preset: .icuBeep, at: lastPeak)
        engine.tick(at: lastPeak)
        XCTAssertTrue(engine.needsAudio)
        XCTAssertEqual(output.played, [.icuBeep, .retroClick, .icuBeep, .retroClick])
        try XCTUnwrap(output.completion)()
        engine.finishPreview(try XCTUnwrap(completed.get()))
        XCTAssertFalse(engine.needsAudio)
    }

    func testPreviewTimeoutAndFailedStartDoNotKeepAudioAlive() {
        let output = RecordingHeartbeatOutput()
        let engine = makeEngine(output)
        let start = futureClockTick()
        output.canPlay = false
        engine.preview(.icuBeep, at: start) { _ in }
        XCTAssertFalse(engine.needsAudio)
        output.canPlay = true
        engine.preview(.retroClick, at: start) { _ in }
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
    var prepared: [HeartbeatSoundPreset] = []
    var played: [HeartbeatSoundPreset] = []
    var completion: (@Sendable () -> Void)?
    var canPlay = true
    var cancelCount = 0

    func prepare(_ preset: HeartbeatSoundPreset) {
        prepared.append(preset)
    }

    func play(_ preset: HeartbeatSoundPreset, onPlayedBack: (@Sendable () -> Void)?) -> Bool {
        guard canPlay else { return false }
        played.append(preset)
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
