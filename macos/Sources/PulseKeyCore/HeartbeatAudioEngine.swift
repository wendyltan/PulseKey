import AVFoundation
import Foundation

struct HeartbeatRhythm: Equatable {
    private struct Beat: Equatable {
        let bpm: Int
        let offset: Int
    }

    private let beats: [Beat]

    init?(enabled: Bool, pulse: PulseMessage) {
        guard enabled, pulse.state != .idle, pulse.state != .frozen else { return nil }
        beats = pulse.displayLanes.enumerated().compactMap { index, lane in
            guard lane.state != .idle, lane.state != .frozen else { return nil }
            return Beat(bpm: lane.bpm, offset: pulse.phase?[index] ?? index * 20_000)
        }
        guard !beats.isEmpty else { return nil }
    }

    func millisecondsToNextPeak(at clock: Int) -> Int {
        beats.map { beat in
            let phase = ECGSignal.phaseUnits(clockMilliseconds: clock, bpm: beat.bpm, offset: beat.offset)
            let cycle = ECGSignal.beatPhaseUnits
            let distance = (ECGSignal.rPeakPhaseUnits - phase + cycle) % cycle
            // Move to the next cycle if already at the peak. Round up to the first host-clock tick past it.
            return ((distance == 0 ? cycle : distance) + beat.bpm - 1) / beat.bpm
        }.min()!
    }
}

enum HeartbeatTone {
    static let frequency = 1_560.0
    static let durationMs = 20.0
    static let attackMs = 1.5
    static let sampleRate = 48_000.0
    static let frameCount = Int(sampleRate * durationMs / 1_000)

    static func sample(at frame: Int) -> Float {
        let attackFrames = sampleRate * attackMs / 1_000
        let position = Double(frame)
        let attack = min(position / attackFrames, 1)
        let decay = max(position - attackFrames, 0) / (Double(frameCount - 1) - attackFrames)
        let envelope = (0.5 - 0.5 * cos(.pi * attack)) * pow(0.5 + 0.5 * cos(.pi * decay), 2)
        let phase = 2 * .pi * frequency * position / sampleRate
        return Float(0.10 * envelope * (sin(phase) + 0.06 * sin(2 * phase)))
    }
}

/// The coordinator owns this object under its lock, and releases it whenever the scope is quiet.
final class HeartbeatAudioEngine {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let tone: AVAudioPCMBuffer
    private let timer: DispatchSourceTimer
    private var rhythm: HeartbeatRhythm?
    private var deadline: DispatchTime = .distantFuture
    private var lastBeep: DispatchTime?

    init?(queue: DispatchQueue, onPeak: @escaping @Sendable () -> Void) {
        let frames = AVAudioFrameCount(HeartbeatTone.frameCount)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: HeartbeatTone.sampleRate, channels: 1),
              let tone = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let samples = tone.floatChannelData?[0] else { return nil }
        tone.frameLength = frames
        for frame in 0..<Int(frames) {
            samples[frame] = HeartbeatTone.sample(at: frame)
        }
        self.tone = tone
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try? engine.start()

        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler(handler: onPeak)
        timer.resume()
    }

    deinit {
        timer.cancel()
        player.stop()
        engine.stop()
    }

    func update(_ newRhythm: HeartbeatRhythm) {
        guard newRhythm != rhythm else { return }
        rhythm = newRhythm
        scheduleNext(after: .now())
    }

    func tick() {
        let now = DispatchTime.now()
        guard now >= deadline else { return }
        let lateBy = now.uptimeNanoseconds - deadline.uptimeNanoseconds
        let toneLength = UInt64(HeartbeatTone.durationMs * 1_000_000)
        // Avoid replaying missed peaks after sleep and coalesce peaks that would overlap the same tone.
        if lateBy < toneLength, lastBeep.map({ now.uptimeNanoseconds - $0.uptimeNanoseconds >= toneLength }) ?? true {
            if !engine.isRunning { try? engine.start() }
            if engine.isRunning {
                player.scheduleBuffer(tone, completionHandler: nil)
                if !player.isPlaying { player.play() }
                lastBeep = now
            }
        }
        scheduleNext(after: now)
    }

    private func scheduleNext(after time: DispatchTime) {
        guard let rhythm else { return }
        let uptimeMs = time.uptimeNanoseconds / 1_000_000
        let clock = Int(uptimeMs % UInt64(PulseKeyProtocol.ecgClockPeriodMilliseconds))
        let peakMs = uptimeMs + UInt64(rhythm.millisecondsToNextPeak(at: clock))
        deadline = DispatchTime(uptimeNanoseconds: peakMs * 1_000_000)
        timer.schedule(deadline: deadline, leeway: .milliseconds(1))
    }
}
