import Foundation
import XCTest
@testable import PulseKeyCore

final class HeartbeatAudioTests: XCTestCase {
    func testLegacyPreferencesKeepEnrollmentAndDefaultToMuted() throws {
        let agent = EnrolledAgent(displayName: "Codex", processName: "codex")
        let preferences = PulseKeyPreferences(enrolledAgents: [agent],
                                              hardware: HardwareConfig(brightness: 57, audioBeepEnabled: true))
        let encoded = try JSONEncoder().encode(preferences)
        XCTAssertEqual(try JSONDecoder().decode(PulseKeyPreferences.self, from: encoded), preferences)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var hardware = try XCTUnwrap(legacy["hardware"] as? [String: Any])
        hardware.removeValue(forKey: "audioBeepEnabled")
        legacy["hardware"] = hardware
        let oldData = try JSONSerialization.data(withJSONObject: legacy)
        let decoded = try JSONDecoder().decode(PulseKeyPreferences.self, from: oldData)
        XCTAssertEqual(decoded.enrolledAgents, [agent])
        XCTAssertEqual(decoded.hardware.brightness, 57)
        XCTAssertFalse(decoded.hardware.audioBeepEnabled)
        XCTAssertFalse(PulseKeyPreferences.default.hardware.audioBeepEnabled)
    }

    func testMonitorToneIsShortAndReturnsSmoothlyToSilence() {
        XCTAssertEqual(HeartbeatTone.frequency, 1_560)
        XCTAssertEqual(HeartbeatTone.attackMs, 1.5)
        let samples = (0..<HeartbeatTone.frameCount).map(HeartbeatTone.sample(at:))
        XCTAssertEqual(Double(samples.count) / HeartbeatTone.sampleRate, 0.020, accuracy: 0.000_001)
        XCTAssertEqual(samples.first, 0)
        XCTAssertEqual(samples.last, 0)
        XCTAssertLessThan(abs(samples[1]), 0.000_1)
        XCTAssertLessThan(abs(samples[samples.count - 2]), 0.000_1)
        let peak = samples.map { abs($0) }.max() ?? 0
        XCTAssertGreaterThan(peak, 0.08)
        XCTAssertLessThan(peak, 0.11)
        let largestStep = zip(samples, samples.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        XCTAssertLessThan(largestStep, 0.025)
        let crossings = zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        XCTAssertTrue((30...32).contains(crossings))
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
}
