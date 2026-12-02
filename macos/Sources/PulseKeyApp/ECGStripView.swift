import PulseKeyCore
import SwiftUI

/// 64pt phosphor oscilloscope ECG strip synchronized with `PulseMessage` telemetry.
struct ECGStripView: View {
    let pulse: PulseMessage
    let activeGate: ActiveGateSession?
    let isVisible: Bool
    let isHardwareOnline: Bool
    let onFocusJump: () -> Void
    let onGateLocalDecision: (GateDecision) -> Void

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(red: 0.035, green: 0.055, blue: 0.07))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(traceColor.opacity(0.28), lineWidth: 1)
                )

            TimelineView(.animation(minimumInterval: frameInterval, paused: !isVisible)) { timeline in
                Canvas { context, size in
                    drawGrid(in: &context, size: size)
                    drawPhosphorECG(
                        in: &context,
                        size: size,
                        time: timeline.date.timeIntervalSinceReferenceDate
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 6) {
                    Circle()
                        .fill(traceColor)
                        .frame(width: 6, height: 6)
                        .shadow(color: traceColor.opacity(0.9), radius: 3)

                    Text(pulse.agent)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)

                    Text(pulse.state.rawValue.uppercased())
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(traceColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(traceColor.opacity(0.16), in: Capsule())

                    Spacer()

                    Text("\(pulse.bpm) BPM")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))

                    Button(action: onFocusJump) {
                        Label("瞬移焦点", systemImage: "scope")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(traceColor)
                }
                .padding(.horizontal, 8)
                .padding(.top, 6)

                Spacer()

                HStack {
                    if let activeGate {
                        Text("GATE \(activeGate.ruleID): \(activeGate.command)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.42))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer()
                        Button("拒绝") { onGateLocalDecision(.deny) }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .tint(.red)
                    } else {
                        Text(pulse.msg)
                            .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                        Spacer()
                        HStack(spacing: 3) {
                            ForEach(0..<6, id: \.self) { idx in
                                let code = idx < pulse.dots.count ? pulse.dots[idx] : 0
                                Circle()
                                    .fill(dotColor(for: code))
                                    .frame(width: 4.5, height: 4.5)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 5)
            }
        }
        .frame(height: 64)
    }

    private var frameInterval: TimeInterval {
        isHardwareOnline && pulse.state != .idle && pulse.state != .frozen ? 1.0 / 15.0 : 1.0 / 10.0
    }

    private var traceColor: Color {
        if activeGate != nil {
            return Color(red: 0.94, green: 0.27, blue: 0.27)
        }
        return Color(hex: pulse.color) ?? .green
    }

    private func dotColor(for code: Int) -> Color {
        switch code {
        case 1: return Color(red: 0.22, green: 0.74, blue: 0.97)
        case 2: return Color(red: 0.06, green: 0.73, blue: 0.51)
        case 3: return Color(red: 0.96, green: 0.62, blue: 0.04)
        case 4: return Color(red: 0.94, green: 0.27, blue: 0.27)
        default: return Color.white.opacity(0.14)
        }
    }

    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        var gridPath = Path()
        let step: CGFloat = 16
        var x: CGFloat = step
        while x < size.width {
            gridPath.move(to: CGPoint(x: x, y: 0))
            gridPath.addLine(to: CGPoint(x: x, y: size.height))
            x += step
        }
        var y: CGFloat = step
        while y < size.height {
            gridPath.move(to: CGPoint(x: 0, y: y))
            gridPath.addLine(to: CGPoint(x: size.width, y: y))
            y += step
        }
        context.stroke(gridPath, with: .color(.white.opacity(0.05)), lineWidth: 0.5)
    }

    private func drawPhosphorECG(in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        guard size.width > 0 else { return }
        let color = traceColor
        let midY = size.height * 0.54
        let amplitude = CGFloat(pulse.amp) * (size.height * 0.34)
        let beatsPerSecond = Double(pulse.bpm) / 60.0
        let sweepWidth = size.width
        let headX = CGFloat((time * 78.0).truncatingRemainder(dividingBy: Double(sweepWidth)))

        let segments = 120
        let dx = sweepWidth / CGFloat(segments)
        var y0 = midY

        for i in 1...segments {
            let x0 = CGFloat(i - 1) * dx
            let x1 = CGFloat(i) * dx

            let dist = (headX - x1 >= 0) ? (headX - x1) : (sweepWidth + headX - x1)
            let fade = max(0.08, 1.0 - Double(dist / (sweepWidth * 0.88)))

            let phase1 = (Double(x1) / 88.0 * beatsPerSecond).truncatingRemainder(dividingBy: 1.0)
            let y1 = midY - CGFloat(ecgSample(phase: phase1, state: pulse.state)) * amplitude

            var seg = Path()
            seg.move(to: CGPoint(x: x0, y: y0))
            seg.addLine(to: CGPoint(x: x1, y: y1))

            context.stroke(
                seg,
                with: .color(color.opacity(fade * 0.28)),
                style: StrokeStyle(lineWidth: 3.6, lineCap: .round)
            )
            context.stroke(
                seg,
                with: .color(color.opacity(fade)),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
            )
            y0 = y1
        }

        // Bright phosphor sweep head dot.
        let headPhase = (Double(headX) / 88.0 * beatsPerSecond).truncatingRemainder(dividingBy: 1.0)
        let headY = midY - CGFloat(ecgSample(phase: headPhase, state: pulse.state)) * amplitude
        let dotRect = CGRect(x: headX - 2.2, y: headY - 2.2, width: 4.4, height: 4.4)
        context.fill(Path(ellipseIn: dotRect), with: .color(.white.opacity(0.95)))
    }

    private func ecgSample(phase rawPhase: Double, state: AgentState) -> Double {
        if state == .frozen {
            return 0.0
        }
        let p = rawPhase < 0 ? rawPhase + 1.0 : rawPhase
        // P-wave
        if p >= 0.12 && p < 0.22 {
            let t = (p - 0.12) / 0.10
            return 0.16 * sin(t * .pi)
        }
        // Q dip
        if p >= 0.27 && p < 0.30 {
            let t = (p - 0.27) / 0.03
            return -0.20 * sin(t * .pi)
        }
        // R spike
        if p >= 0.30 && p < 0.35 {
            let t = (p - 0.30) / 0.05
            return 1.0 * sin(t * .pi)
        }
        // S dip
        if p >= 0.35 && p < 0.39 {
            let t = (p - 0.35) / 0.04
            return -0.32 * sin(t * .pi)
        }
        // T-wave
        if p >= 0.48 && p < 0.64 {
            let t = (p - 0.48) / 0.16
            return 0.26 * sin(t * .pi)
        }
        return 0.0
    }
}

private extension Color {
    init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else {
            return nil
        }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
