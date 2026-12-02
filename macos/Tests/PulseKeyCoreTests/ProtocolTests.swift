import Foundation
import XCTest
@testable import PulseKeyCore

final class ProtocolTests: XCTestCase {
    func testEncodePulseClampsAndTruncatesWithin512Bytes() throws {
        let msg = PulseMessage(
            agent: "VeryLongAgentName123456",
            state: .running,
            bpm: 999,
            amp: 2.5,
            color: "#10b981",
            dots: [0, 1, 2, 3, 4, 9, 2],
            msg: "RUN: swift test with extra trailing text beyond 28 chars"
        )
        let data = try ProtocolCodec.encodeLine(.pulse(msg))
        XCTAssertLessThanOrEqual(data.count, PulseKeyProtocol.maxLineBytes)
        XCTAssertEqual(data.last, 0x0A)

        let jsonObj = try XCTSerialization(data)
        XCTAssertEqual(jsonObj["t"] as? String, "pulse")
        XCTAssertEqual(jsonObj["v"] as? Int, 1)
        XCTAssertEqual((jsonObj["agent"] as? String)?.count, 16)
        XCTAssertEqual(jsonObj["bpm"] as? Int, 180)
        XCTAssertEqual(jsonObj["amp"] as? Double, 1.0)
        XCTAssertEqual(jsonObj["color"] as? String, "#10B981")
        XCTAssertEqual(jsonObj["dots"] as? [Int], [0, 1, 2, 3, 4, 4])
        XCTAssertEqual((jsonObj["msg"] as? String)?.count, 28)
    }

    func testEncodeGateLongCommandStaysUnder512Bytes() throws {
        let longCmd = String(repeating: "rm -rf /tmp/something/", count: 40)
        let gate = GateMessage(
            id: "req_long_001",
            agent: "Codex",
            rule: "destructive_delete",
            cmd: longCmd,
            timeoutMs: 30_000
        )
        let data = try ProtocolCodec.encodeLine(.gate(gate))
        XCTAssertLessThanOrEqual(data.count, PulseKeyProtocol.maxLineBytes)
        XCTAssertEqual(data.last, 0x0A)
    }

    func testEncodeGateWithHeavyJSONEscapingStaysWithin512Bytes() throws {
        // Each ASCII control/quote/backslash expands 2x-6x in JSON.
        let escapedHeavy = String(repeating: "\"\\\u{001B}", count: 90)
        let gate = GateMessage(
            id: "req_escape_001",
            agent: "Codex",
            rule: "remote_script_exec",
            cmd: escapedHeavy,
            timeoutMs: 30_000
        )
        let data = try ProtocolCodec.encodeLine(.gate(gate))
        XCTAssertLessThanOrEqual(data.count, PulseKeyProtocol.maxLineBytes)
        XCTAssertEqual(data.last, 0x0A)
    }

    func testEncodeConfigClampsValues() throws {
        let cfg = ConfigMessage(brightness: 2, rgb: false, holdMs: 5000)
        XCTAssertEqual(cfg.brightness, 10)
        XCTAssertEqual(cfg.hold_ms, 2500)
        let str = try ProtocolCodec.encodeLineString(.config(cfg))
        XCTAssertTrue(str.contains("\"t\":\"cfg\""))
        XCTAssertTrue(str.hasSuffix("\n"))
    }

    func testHardwareWelcomeDefaultsForLegacyPreferencesAndPreservesAnEmptyMessage() throws {
        let expected = "Hello Wendy, Welcome back"
        XCTAssertEqual(HardwareConfig().welcomeMessage, expected)
        let legacy = #"{"brightness":76,"rgbEnabled":true,"holdDurationMs":1200}"#
        let decoded = try JSONDecoder().decode(HardwareConfig.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.brightness, 76)
        XCTAssertEqual(decoded.welcomeMessage, expected)

        var hardware = HardwareConfig(welcomeMessage: "Hello温蒂\n!")
        XCTAssertEqual(hardware.welcomeMessage, "Hello   !")
        hardware.welcomeMessage = String(repeating: "W", count: 60)
        XCTAssertEqual(hardware.welcomeMessage, String(repeating: "W", count: 48))
        hardware.welcomeMessage = ""
        let encoded = try JSONEncoder().encode(hardware)
        XCTAssertEqual(try JSONDecoder().decode(HardwareConfig.self, from: encoded).welcomeMessage, "")
    }

    func testConfigWelcomeRoundTripsAndStaysWithinWireLimit() throws {
        let welcome = String(repeating: "\"\\", count: 23) + "温\n"
        let config = ConfigMessage(brightness: 80, rgb: true, holdMs: 1_000, welcome: welcome + "dropped")
        let expected = String(repeating: "\"\\", count: 23) + "  "
        let line = try ProtocolCodec.encodeLine(.config(config))
        XCTAssertEqual(config.welcome, expected)
        XCTAssertLessThan(line.count, 170)
        XCTAssertEqual(try XCTSerialization(line)["welcome"] as? String, expected)
        XCTAssertEqual(try JSONDecoder().decode(ConfigMessage.self, from: line), config)

        let legacy = #"{"t":"cfg","v":1,"brightness":80,"rgb":true,"hold_ms":1000}"#
        let decoded = try JSONDecoder().decode(ConfigMessage.self, from: Data(legacy.utf8))
        XCTAssertNil(decoded.welcome)
        XCTAssertNil(try XCTSerialization(ProtocolCodec.encodeLine(.config(decoded)))["welcome"])
        let empty = ConfigMessage(brightness: 80, rgb: true, holdMs: 1_000, welcome: "")
        let emptyLine = try ProtocolCodec.encodeLine(.config(empty))
        XCTAssertEqual(try XCTSerialization(emptyLine)["welcome"] as? String, "")
    }

    func testDecodeDeviceMessagesIgnoresUnknownFields() throws {
        let helloLine = #"{"t":"hello","v":1,"fw":"0.1.0","board":"waveshare-s3-1.47","mac":"48:CA:43:A4:CB:D0","future_field":123}"#
        let hello = try ProtocolCodec.decodeDeviceLine(helloLine)
        XCTAssertEqual(
            hello,
            .hello(HelloMessage(fw: "0.1.0", board: "waveshare-s3-1.47", mac: "48:CA:43:A4:CB:D0"))
        )

        let btnLine = #"{"t":"btn","v":1,"action":"focus","extra":"ignored"}"#
        XCTAssertEqual(
            try ProtocolCodec.decodeDeviceLine(btnLine),
            .button(ButtonMessage(action: "focus"))
        )

        let gateRespLine = #"{"t":"gate_resp","v":1,"id":"req_001","decision":"approve","hold_ms":1020,"extra":true}"#
        XCTAssertEqual(
            try ProtocolCodec.decodeDeviceLine(gateRespLine),
            .gateResponse(GateResponseMessage(id: "req_001", decision: .approve, holdMs: 1020))
        )

        let pongLine = #"{"t":"pong","v":1,"ts":1733100000,"fps":60}"#
        XCTAssertEqual(
            try ProtocolCodec.decodeDeviceLine(pongLine),
            .pong(PongMessage(ts: 1733100000, fps: 60))
        )

        let unknownLine = #"{"t":"future_event","v":2,"payload":{"x":1}}"#
        XCTAssertEqual(try ProtocolCodec.decodeDeviceLine(unknownLine), .unknown(type: "future_event"))
    }

    func testThreeLanesFit512ByteFrameIncludingClockAndLegacyFields() throws {
        let lane = PulseLane(tag: "HYD-H", color: "#00e5ff", bpm: 118, amp: 0.881, state: .running)
        let pulse = PulseMessage(agent: String(repeating: "\u{001b}", count: 16), state: .running,
                                 bpm: 118, amp: 0.881, color: "#00E5FF", dots: [2, 2, 2, 0, 0, 0],
                                 msg: String(repeating: "\\", count: 28),
                                 lanes: Array(repeating: lane, count: 4))
        let data = try ProtocolCodec.encodeLine(.pulse(pulse), ecgClockMilliseconds: 959_999)
        XCTAssertLessThanOrEqual(data.count, 512)
        XCTAssertEqual(data.last, 10)
        let payload = try XCTSerialization(data)
        XCTAssertEqual(payload["ecg_ms"] as? Int, 959_999)
        XCTAssertEqual(payload["state"] as? String, "running")
        XCTAssertEqual(payload["bpm"] as? Int, 118)
        let lanes = try XCTUnwrap(payload["lanes"] as? [[String: Any]])
        XCTAssertEqual(lanes.count, 3)
        XCTAssertEqual(lanes.first?["tag"] as? String, "HYD-H")
        XCTAssertEqual(lanes.first?["color"] as? String, "#00E5FF")
    }

    func testClockAndPhaseFitWithMaximumEscapingAndThreeLanes() throws {
        let lane = PulseLane(tag: String(repeating: "\"\\", count: 4), color: "#AABBCC",
                             bpm: 180, amp: 0.123, state: .waiting)
        let pulse = PulseMessage(agent: String(repeating: "\"\\", count: 8), state: .waiting,
                                 bpm: 180, amp: 0.123, color: "#AABBCC", dots: [2, 2, 2, 2, 2, 2],
                                 msg: String(repeating: "\"\\", count: 14),
                                 lanes: [lane, lane, lane], phase: [59_999, 59_999, 59_999])
        let data = try ProtocolCodec.encodeLine(.pulse(pulse), ecgClockMilliseconds: 959_999)
        XCTAssertLessThanOrEqual(data.count, 512)
        XCTAssertEqual(data.last, 10)
        let decoded = try JSONDecoder().decode(PulseMessage.self, from: data)
        XCTAssertEqual(decoded.lanes, pulse.lanes)
        XCTAssertEqual(decoded.phase, pulse.phase)
        XCTAssertEqual(decoded.msg, pulse.msg)
    }

    func testLegacyPulseAndOneLaneUseSingleTrace() throws {
        let json = ##"{"t":"pulse","v":1,"agent":"Codex","state":"running","bpm":112,"amp":0.85,"color":"#10B981","dots":[2],"msg":"RUN"}"##
        let legacy = try JSONDecoder().decode(PulseMessage.self, from: Data(json.utf8))
        XCTAssertNil(legacy.lanes)
        XCTAssertEqual(legacy.displayLanes.map(\.bpm), [112])
        XCTAssertNil(try XCTSerialization(ProtocolCodec.encodeLine(.pulse(legacy)))["lanes"])
        let one = PulseMessage(agent: "Codex", state: .idle, bpm: 55, amp: 0.3, color: "#10B981",
                               dots: [], msg: "", lanes: [PulseLane(tag: "CDX", color: "#10B981",
                                                                   bpm: 112, amp: 0.85, state: .running)])
        XCTAssertEqual(one.displayLanes.map(\.bpm), [112])
    }

    private func XCTSerialization(_ data: Data) throws -> [String: Any] {
        let trimmed = data.dropLast()
        let obj = try JSONSerialization.jsonObject(with: Data(trimmed))
        return try XCTUnwrap(obj as? [String: Any])
    }
}
