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

    private func XCTSerialization(_ data: Data) throws -> [String: Any] {
        let trimmed = data.dropLast()
        let obj = try JSONSerialization.jsonObject(with: Data(trimmed))
        return try XCTUnwrap(obj as? [String: Any])
    }
}
