import Foundation

/// Protocol version supported by PulseKey v1 USB-CDC NDJSON framing.
public enum PulseKeyProtocol {
    public static let version: Int = 1
    public static let maxLineBytes: Int = 512
}

/// Visual & behavioral state of an enrolled agent or overall system.
public enum AgentState: String, Codable, Sendable, CaseIterable {
    case idle
    case running
    case waiting
    case error
    case frozen

    /// Priority used by the Focus Jump engine (`waiting > error > running > idle > frozen`).
    public var focusPriority: Int {
        switch self {
        case .waiting: return 4
        case .error: return 3
        case .running: return 2
        case .idle: return 1
        case .frozen: return 0
        }
    }

    public var defaultColorHex: String {
        switch self {
        case .idle: return "#38BDF8"
        case .running: return "#10B981"
        case .waiting: return "#F59E0B"
        case .error: return "#EF4444"
        case .frozen: return "#64748B"
        }
    }

    public var defaultBPM: Int {
        switch self {
        case .idle: return 58
        case .running: return 118
        case .waiting: return 84
        case .error: return 152
        case .frozen: return 45
        }
    }

    public var dotCode: Int {
        switch self {
        case .idle: return 1
        case .running: return 2
        case .waiting: return 3
        case .error: return 4
        case .frozen: return 0
        }
    }
}

public enum GateDecision: String, Codable, Sendable, Equatable {
    case approve
    case deny
    case timeout
}

// MARK: - Host -> Device Messages

public struct PulseMessage: Codable, Sendable, Equatable {
    public let t: String
    public let v: Int
    public let agent: String
    public let state: AgentState
    public let bpm: Int
    public let amp: Double
    public let color: String
    public let dots: [Int]
    public let msg: String

    public init(
        agent: String,
        state: AgentState,
        bpm: Int,
        amp: Double,
        color: String,
        dots: [Int],
        msg: String,
        v: Int = PulseKeyProtocol.version
    ) {
        self.t = "pulse"
        self.v = v
        self.agent = ProtocolSanitizer.truncate(agent, maxChars: 16)
        self.state = state
        self.bpm = min(max(bpm, 45), 180)
        self.amp = min(max(amp, 0.1), 1.0)
        self.color = ProtocolSanitizer.sanitizeHexColor(color)
        self.dots = Array(dots.prefix(6)).map { min(max($0, 0), 4) }
        self.msg = ProtocolSanitizer.truncateASCII(msg, maxChars: 28)
    }
}

public struct GateMessage: Codable, Sendable, Equatable {
    public let t: String
    public let v: Int
    public let id: String
    public let agent: String
    public let rule: String
    public let cmd: String
    public let timeout_ms: Int

    public init(
        id: String,
        agent: String,
        rule: String,
        cmd: String,
        timeoutMs: Int,
        v: Int = PulseKeyProtocol.version
    ) {
        self.t = "gate"
        self.v = v
        self.id = ProtocolSanitizer.truncateASCII(id, maxChars: 32)
        self.agent = ProtocolSanitizer.truncate(agent, maxChars: 16)
        self.rule = ProtocolSanitizer.truncateASCII(rule, maxChars: 32)
        // Reserve room for JSON envelope so line stays <= 512 bytes.
        self.cmd = ProtocolSanitizer.truncateUTF8Bytes(cmd, maxBytes: 240)
        self.timeout_ms = max(1000, timeoutMs)
    }
}

public struct GateCancelMessage: Codable, Sendable, Equatable {
    public let t: String
    public let v: Int
    public let id: String
    public let reason: String

    public init(id: String, reason: String, v: Int = PulseKeyProtocol.version) {
        self.t = "gate_cancel"
        self.v = v
        self.id = ProtocolSanitizer.truncateASCII(id, maxChars: 32)
        self.reason = ProtocolSanitizer.truncateASCII(reason, maxChars: 32)
    }
}

public struct ConfigMessage: Codable, Sendable, Equatable {
    public let t: String
    public let v: Int
    public let brightness: Int
    public let rgb: Bool
    public let hold_ms: Int

    public init(brightness: Int, rgb: Bool, holdMs: Int, v: Int = PulseKeyProtocol.version) {
        self.t = "cfg"
        self.v = v
        self.brightness = min(max(brightness, 10), 100)
        self.rgb = rgb
        self.hold_ms = min(max(holdMs, 500), 2500)
    }
}

public struct PingMessage: Codable, Sendable, Equatable {
    public let t: String
    public let v: Int
    public let ts: Int64

    public init(ts: Int64 = Int64(Date().timeIntervalSince1970), v: Int = PulseKeyProtocol.version) {
        self.t = "ping"
        self.v = v
        self.ts = ts
    }
}

public enum HostToDeviceMessage: Sendable, Equatable {
    case pulse(PulseMessage)
    case gate(GateMessage)
    case gateCancel(GateCancelMessage)
    case config(ConfigMessage)
    case ping(PingMessage)
}

// MARK: - Device -> Host Messages

public struct HelloMessage: Codable, Sendable, Equatable {
    public let t: String
    public let v: Int
    public let fw: String
    public let board: String
    public let mac: String

    public init(fw: String, board: String, mac: String, v: Int = PulseKeyProtocol.version) {
        self.t = "hello"
        self.v = v
        self.fw = fw
        self.board = board
        self.mac = mac
    }
}

public struct ButtonMessage: Codable, Sendable, Equatable {
    public let t: String
    public let v: Int
    public let action: String

    public init(action: String, v: Int = PulseKeyProtocol.version) {
        self.t = "btn"
        self.v = v
        self.action = action
    }
}

public struct GateResponseMessage: Codable, Sendable, Equatable {
    public let t: String
    public let v: Int
    public let id: String
    public let decision: GateDecision
    public let hold_ms: Int

    public init(id: String, decision: GateDecision, holdMs: Int, v: Int = PulseKeyProtocol.version) {
        self.t = "gate_resp"
        self.v = v
        self.id = id
        self.decision = decision
        self.hold_ms = holdMs
    }
}

public struct PongMessage: Codable, Sendable, Equatable {
    public let t: String
    public let v: Int
    public let ts: Int64
    public let fps: Int

    public init(ts: Int64, fps: Int, v: Int = PulseKeyProtocol.version) {
        self.t = "pong"
        self.v = v
        self.ts = ts
        self.fps = fps
    }
}

public enum DeviceToHostMessage: Sendable, Equatable {
    case hello(HelloMessage)
    case button(ButtonMessage)
    case gateResponse(GateResponseMessage)
    case pong(PongMessage)
    case unknown(type: String)
}

// MARK: - Codec & Sanitization

public enum ProtocolCodecError: Error, Sendable, Equatable {
    case lineTooLong(bytes: Int)
    case invalidUTF8
    case missingTypeField
}

private struct EnvelopeHeader: Decodable {
    let t: String
    let v: Int?
}

public enum ProtocolCodec {
    private static let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes]
        return enc
    }()

    private static let decoder = JSONDecoder()

    /// Encodes a host-to-device message into a `\n`-terminated UTF-8 NDJSON line (<= 512 bytes).
    public static func encodeLine(_ message: HostToDeviceMessage) throws -> Data {
        let jsonData: Data
        switch message {
        case .pulse(let msg):
            jsonData = try encoder.encode(msg)
        case .gate(var msg):
            var candidate = try encoder.encode(msg)
            var maxCmdBytes = msg.cmd.utf8.count
            while candidate.count + 1 > PulseKeyProtocol.maxLineBytes && !msg.cmd.isEmpty {
                let excess = candidate.count + 1 - PulseKeyProtocol.maxLineBytes
                if maxCmdBytes <= excess {
                    maxCmdBytes = maxCmdBytes / 2
                } else {
                    maxCmdBytes = maxCmdBytes - max(1, (excess + 1) / 2)
                }
                msg = GateMessage(
                    id: msg.id,
                    agent: msg.agent,
                    rule: msg.rule,
                    cmd: ProtocolSanitizer.truncateUTF8Bytes(msg.cmd, maxBytes: maxCmdBytes),
                    timeoutMs: msg.timeout_ms,
                    v: msg.v
                )
                candidate = try encoder.encode(msg)
            }
            jsonData = candidate
        case .gateCancel(let msg):
            jsonData = try encoder.encode(msg)
        case .config(let msg):
            jsonData = try encoder.encode(msg)
        case .ping(let msg):
            jsonData = try encoder.encode(msg)
        }

        var lineData = jsonData
        lineData.append(0x0A) // '\n'
        if lineData.count > PulseKeyProtocol.maxLineBytes {
            throw ProtocolCodecError.lineTooLong(bytes: lineData.count)
        }
        return lineData
    }

    public static func encodeLineString(_ message: HostToDeviceMessage) throws -> String {
        let data = try encodeLine(message)
        guard let str = String(data: data, encoding: .utf8) else {
            throw ProtocolCodecError.invalidUTF8
        }
        return str
    }

    /// Decodes one NDJSON line (ignoring unknown fields and unknown message types for forward compatibility).
    public static func decodeDeviceLine(_ line: String) throws -> DeviceToHostMessage {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8) else {
            throw ProtocolCodecError.invalidUTF8
        }
        return try decodeDeviceLine(data)
    }

    public static func decodeDeviceLine(_ data: Data) throws -> DeviceToHostMessage {
        if data.count > PulseKeyProtocol.maxLineBytes {
            throw ProtocolCodecError.lineTooLong(bytes: data.count)
        }
        let header: EnvelopeHeader
        do {
            header = try decoder.decode(EnvelopeHeader.self, from: data)
        } catch {
            throw ProtocolCodecError.missingTypeField
        }

        switch header.t {
        case "hello":
            return .hello(try decoder.decode(HelloMessage.self, from: data))
        case "btn":
            return .button(try decoder.decode(ButtonMessage.self, from: data))
        case "gate_resp":
            return .gateResponse(try decoder.decode(GateResponseMessage.self, from: data))
        case "pong":
            return .pong(try decoder.decode(PongMessage.self, from: data))
        default:
            return .unknown(type: header.t)
        }
    }
}

public enum ProtocolSanitizer {
    public static func truncate(_ value: String, maxChars: Int) -> String {
        guard maxChars > 0 else { return "" }
        if value.count <= maxChars { return value }
        return String(value.prefix(maxChars))
    }

    public static func truncateASCII(_ value: String, maxChars: Int) -> String {
        guard maxChars > 0 else { return "" }
        let asciiOnly = String(value.unicodeScalars.map { scalar -> Character in
            if scalar.isASCII && scalar.value >= 0x20 && scalar.value != 0x7F {
                return Character(scalar)
            }
            return " "
        })
        if asciiOnly.count <= maxChars { return asciiOnly }
        return String(asciiOnly.prefix(maxChars))
    }

    public static func truncateUTF8Bytes(_ value: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        var bytesCount = 0
        var result = ""
        for ch in value {
            let chBytes = String(ch).utf8.count
            if bytesCount + chBytes > maxBytes {
                break
            }
            result.append(ch)
            bytesCount += chBytes
        }
        return result
    }

    public static func sanitizeHexColor(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let hexSet = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        if trimmed.hasPrefix("#"), trimmed.count == 7 {
            let body = trimmed.dropFirst()
            if body.unicodeScalars.allSatisfy({ hexSet.contains($0) }) {
                return "#" + body.uppercased()
            }
        }
        return "#10B981"
    }
}
