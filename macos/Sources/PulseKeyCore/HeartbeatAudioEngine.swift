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

struct HeartbeatTone {
    static let sampleRate = 48_000.0
    let preset: HeartbeatSoundPreset

    var durationMs: Int { preset == .retroClick ? 14 : 36 }
    var frameCount: Int { Int(Self.sampleRate) * durationMs / 1_000 }

    func sample(at frame: Int) -> Float {
        let time = Double(frame) / Self.sampleRate
        let remaining = Double(frameCount - 1 - frame) / Self.sampleRate
        let fadeIn = fade(time / (preset == .retroClick ? 0.001 : 0.005))
        let fadeOut = fade(remaining / (preset == .retroClick ? 0.003 : 0.009))
        switch preset {
        case .retroClick:
            let phase = 2 * Double.pi * 420 * time
            let damping = exp(-time / 0.0031)
            return Float(0.24 * fadeIn * fadeOut * damping * (sin(phase) + 0.15 * sin(2 * phase)))
        case .icuBeep:
            let phase = 2 * Double.pi * 780 * time
            return Float(0.10 * fadeIn * fadeOut * sin(phase))
        }
    }

    private func fade(_ progress: Double) -> Double {
        (1 - cos(.pi * min(progress, 1))) / 2
    }
}

protocol HeartbeatAudioPlayback: AnyObject {
    func prepare(_ preset: HeartbeatSoundPreset)
    func play(_ preset: HeartbeatSoundPreset, onPlayedBack: (@Sendable () -> Void)?) -> Bool
    func cancel()
}

private final class HeartbeatAudioOutput: HeartbeatAudioPlayback {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private var buffers: [HeartbeatSoundPreset: AVAudioPCMBuffer] = [:]

    init?() {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: HeartbeatTone.sampleRate, channels: 1) else {
            return nil
        }
        self.format = format
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
    }

    deinit { cancel() }

    func prepare(_ preset: HeartbeatSoundPreset) {
        guard buffer(for: preset) != nil else { return }
        startIfNeeded()
    }

    func play(_ preset: HeartbeatSoundPreset, onPlayedBack: (@Sendable () -> Void)?) -> Bool {
        guard let buffer = buffer(for: preset) else { return false }
        startIfNeeded()
        guard engine.isRunning else { return false }
        if let onPlayedBack {
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in onPlayedBack() }
        } else {
            player.scheduleBuffer(buffer)
        }
        if !player.isPlaying { player.play() }
        return true
    }

    func cancel() {
        player.stop()
        engine.stop()
    }

    private func startIfNeeded() {
        guard !engine.isRunning else { return }
        engine.prepare()
        try? engine.start()
    }

    private func buffer(for preset: HeartbeatSoundPreset) -> AVAudioPCMBuffer? {
        if let cached = buffers[preset] { return cached }
        let tone = HeartbeatTone(preset: preset)
        let frames = AVAudioFrameCount(tone.frameCount)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = frames
        for frame in 0..<tone.frameCount {
            samples[frame] = tone.sample(at: frame)
        }
        buffers[preset] = buffer
        return buffer
    }
}

/// Queue-confined. The coordinator holds it only while a rhythm or preview needs audio.
final class HeartbeatAudioEngine {
    private let playback: HeartbeatAudioPlayback
    private let timer: DispatchSourceTimer
    private var rhythm: HeartbeatRhythm?
    private var preset: HeartbeatSoundPreset = .retroClick
    private var peakDeadline: DispatchTime = .distantFuture
    private var audibleUntil: DispatchTime = .now()
    private var preview: (id: UUID, deadline: DispatchTime)?

    var needsAudio: Bool { rhythm != nil || preview != nil }

    convenience init?(queue: DispatchQueue, onEvent: @escaping @Sendable () -> Void) {
        guard let playback = HeartbeatAudioOutput() else { return nil }
        self.init(queue: queue, playback: playback, onEvent: onEvent)
    }

    init(queue: DispatchQueue, playback: HeartbeatAudioPlayback, onEvent: @escaping @Sendable () -> Void) {
        self.playback = playback
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler(handler: onEvent)
        timer.schedule(deadline: .distantFuture)
        timer.resume()
    }

    deinit {
        timer.cancel()
    }

    func update(_ newRhythm: HeartbeatRhythm?, preset newPreset: HeartbeatSoundPreset, at time: DispatchTime? = nil) {
        if newRhythm != nil && (rhythm == nil || preset != newPreset) {
            playback.prepare(newPreset)
        }
        preset = newPreset
        guard newRhythm != rhythm else { return }
        rhythm = newRhythm
        peakDeadline = nextPeak(after: time ?? .now())
        scheduleTimer()
    }

    func preview(_ preset: HeartbeatSoundPreset, at time: DispatchTime? = nil,
                 onPlayedBack: @escaping @Sendable (UUID) -> Void) {
        let id = UUID()
        guard playback.play(preset, onPlayedBack: { onPlayedBack(id) }) else { return }
        // A lost output route can prevent the render callback from arriving.
        preview = (id, (time ?? .now()) + .seconds(2))
        scheduleTimer()
    }

    func finishPreview(_ id: UUID) {
        guard preview?.id == id else { return }
        preview = nil
        scheduleTimer()
    }

    func tick(at now: DispatchTime = .now()) {
        if let preview, now >= preview.deadline {
            self.preview = nil
            playback.cancel()
        }
        if now >= peakDeadline {
            let lateBy = now.uptimeNanoseconds - peakDeadline.uptimeNanoseconds
            let duration = HeartbeatTone(preset: preset).durationMs
            // Skip missed peaks and coalesce peaks that would overlap a playing tone.
            if preview == nil, now >= audibleUntil, lateBy < UInt64(duration) * 1_000_000,
               playback.play(preset, onPlayedBack: nil) {
                audibleUntil = now + .milliseconds(duration)
            }
            peakDeadline = nextPeak(after: now)
        }
        scheduleTimer()
    }

    private func nextPeak(after time: DispatchTime) -> DispatchTime {
        guard let rhythm else { return .distantFuture }
        let uptimeMs = time.uptimeNanoseconds / 1_000_000
        let clock = Int(uptimeMs % UInt64(PulseKeyProtocol.ecgClockPeriodMilliseconds))
        let peakMs = uptimeMs + UInt64(rhythm.millisecondsToNextPeak(at: clock))
        return DispatchTime(uptimeNanoseconds: peakMs * 1_000_000)
    }

    private func scheduleTimer() {
        timer.schedule(deadline: min(peakDeadline, preview?.deadline ?? .distantFuture), leeway: .milliseconds(1))
    }
}
