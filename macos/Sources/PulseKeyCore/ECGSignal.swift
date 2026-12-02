import Foundation

/// Host-clock P-QRS-T and scope coordinates, mirrored by firmware/main/ecg_synth.c.
public struct ECGSignal: Equatable, Sendable {
    public static let width = 320.0
    static let beatPhaseUnits = 60_000
    static let rPeakPhaseUnits = 17_700

    static func phaseUnits(clockMilliseconds: Int, bpm: Int, offset: Int) -> Int {
        (clockMilliseconds % beatPhaseUnits * bpm + offset) % beatPhaseUnits
    }

    public let headX: Double
    private let phase: Double
    private let sweepSpeed: Double
    private let lane: PulseLane

    public init(lane: PulseLane, laneIndex: Int, clockMilliseconds: Int, phaseOffset: Int? = nil) {
        self.lane = lane
        let clock = clockMilliseconds % PulseKeyProtocol.ecgClockPeriodMilliseconds
        let speed = lane.state == .frozen ? 45 : 96
        sweepSpeed = Double(speed)
        headX = Double((clock * speed) % 320_000) / 1_000
        let offset = phaseOffset ?? laneIndex * 20_000
        phase = Double(Self.phaseUnits(clockMilliseconds: clock, bpm: lane.bpm, offset: offset))
            / Double(Self.beatPhaseUnits)
    }

    public func deflection(pixelsBehindHead distance: Double) -> Double {
        let rawPhase = phase - distance / sweepSpeed * Double(lane.bpm) / 60
        let position = rawPhase - floor(rawPhase)
        func gaussian(_ center: Double, _ width: Double) -> Double {
            let offset = (position - center) / width
            return exp(-0.5 * offset * offset)
        }
        let wave = 0.13 * gaussian(0.150, 0.030)
                 - 0.15 * gaussian(0.262, 0.010)
                 + 1.00 * gaussian(Double(Self.rPeakPhaseUnits) / Double(Self.beatPhaseUnits), 0.011)
                 - 0.29 * gaussian(0.326, 0.012)
                 + 0.27 * gaussian(0.535, 0.048)
        let amp = lane.amp * (lane.state == .frozen ? 0.14 : 1)
        let ripple = lane.state == .error ? 0.045 * sin(position * 62.8318) : 0
        return amp * wave + ripple
    }
}

extension PulseMessage {
    func preservingPhase(from previous: Self, clockMilliseconds: Int) -> Self {
        let currentLanes = displayLanes
        let previousLanes = previous.displayLanes
        guard currentLanes.map(\.tag) == previousLanes.map(\.tag),
              lanes != nil || agent == previous.agent else { return self }

        let defaults = currentLanes.indices.map { $0 * 20_000 }
        let oldOffsets = previous.phase ?? defaults
        let clock = clockMilliseconds % 60_000
        let updated = currentLanes.indices.map { index in
            let adjustment = (previousLanes[index].bpm - currentLanes[index].bpm) * clock
            let offset = (oldOffsets[index] + adjustment) % 60_000
            return offset >= 0 ? offset : offset + 60_000
        }
        guard updated != defaults else { return self }
        return PulseMessage(agent: agent, state: state, bpm: bpm, amp: amp, color: color, dots: dots,
                            msg: msg, lanes: lanes, phase: updated, v: v)
    }
}
