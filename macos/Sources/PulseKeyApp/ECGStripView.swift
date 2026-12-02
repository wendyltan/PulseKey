import PulseKeyCore
import SwiftUI

struct ECGStripView: View {
    let pulse: PulseMessage
    let laneAgentIDs: [UUID]
    let activeGate: ActiveGateSession?
    let isVisible: Bool
    let isHardwareOnline: Bool
    let onFocusJump: (UUID?) -> Void
    let onGateLocalDecision: (GateDecision) -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        Group {
            if lanes.count > 1 {
                VStack(spacing: 0) {
                    scope
                    footer.padding(.vertical, 4)
                }
            } else {
                ZStack {
                    scope
                    VStack(spacing: 0) {
                        primaryBar
                        Spacer()
                        footer
                    }
                    .padding(.vertical, 5)
                }
            }
        }
        .background(Color.black)
        .clipShape(shape)
        .overlay(shape.strokeBorder(primaryColor.opacity(0.28), lineWidth: 1).allowsHitTesting(false))
        .frame(height: lanes.count == 3 ? 104 : (lanes.count == 2 ? 92 : 64))
        .animation(.easeInOut(duration: 0.22), value: lanes.count)
    }

    private var lanes: [PulseLane] {
        if activeGate != nil {
            return [PulseLane(tag: "GATE", color: "#EF4444", bpm: pulse.bpm, amp: pulse.amp, state: .error)]
        }
        return pulse.displayLanes
    }

    private var primaryColor: Color {
        Color(hex: activeGate == nil ? pulse.color : "#EF4444")
    }

    private var frameInterval: TimeInterval {
        let active = pulse.state != .idle && pulse.state != .frozen
        return active && (isHardwareOnline || lanes.count > 1) ? 1.0 / 15.0 : 1.0 / 10.0
    }

    private var scope: some View {
        TimelineView(.animation(minimumInterval: frameInterval, paused: !isVisible)) { _ in
            Canvas { context, size in
                let clock = PulseKeyProtocol.ecgClockMilliseconds
                let height = size.height / CGFloat(lanes.count)
                for (index, lane) in lanes.enumerated() {
                    let rect = CGRect(x: 0, y: CGFloat(index) * height, width: size.width, height: height)
                    var row = context
                    row.clip(to: Path(rect))
                    row.translateBy(x: rect.minX, y: rect.minY)
                    drawGrid(in: row, size: rect.size, showGrid: lanes.count < 3)
                    let phase = activeGate == nil && pulse.phase?.count == lanes.count ? pulse.phase?[index] : nil
                    let signal = ECGSignal(lane: lane, laneIndex: index, clockMilliseconds: clock, phaseOffset: phase)
                    drawTrace(signal, color: Color(hex: lane.color), in: row, size: rect.size)
                }
                drawSeparators(in: context, size: size, laneHeight: height)
            }
            .accessibilityHidden(true)
        }
        .overlay {
            VStack(spacing: 0) {
                ForEach(lanes.indices, id: \.self) { index in
                    laneControl(lanes[index], index: index)
                }
            }
        }
    }

    private func laneControl(_ lane: PulseLane, index: Int) -> some View {
        let color = Color(hex: lane.color)
        let label = ZStack(alignment: .topLeading) {
            Color.clear
            if lanes.count > 1 {
                Text(lane.tag)
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
                    .foregroundStyle(color)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(color.opacity(0.16))
                    .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 2) }
                    .padding(.leading, 5)
                    .padding(.top, 3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())

        return Group {
            if activeGate == nil, laneAgentIDs.indices.contains(index) {
                Button { onFocusJump(laneAgentIDs[index]) } label: { label }
                    .buttonStyle(.plain)
                    .accessibilityLabel("瞬移焦点 · \(lane.tag)")
            } else {
                label.allowsHitTesting(false)
            }
        }
    }

    private var primaryBar: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(primaryColor)
                .frame(width: 6, height: 6)
                .shadow(color: primaryColor, radius: 3)
            Text(pulse.agent)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
            Text((activeGate == nil ? lanes[0].state.rawValue : "gate").uppercased())
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(primaryColor)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(primaryColor.opacity(0.16), in: Capsule())
            Spacer()
            Text("\(lanes[0].bpm) BPM")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.65))
            Button { onFocusJump(laneAgentIDs.first) } label: {
                Label("瞬移焦点", systemImage: "scope").font(.system(size: 10, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .tint(primaryColor)
        }
        .padding(.horizontal, 8)
    }

    private var footer: some View {
        HStack {
            if let activeGate {
                Text("GATE \(activeGate.ruleID): \(activeGate.command)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color(hex: "#FF6B6B"))
                    .lineLimit(1)
                Spacer()
                Button("拒绝") { onGateLocalDecision(.deny) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(.red)
            } else {
                Text(pulse.msg)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                Spacer()
                HStack(spacing: 3) {
                    ForEach(0..<6, id: \.self) { index in
                        let code = index < pulse.dots.count ? pulse.dots[index] : 0
                        Circle().fill(dotColor(for: code)).frame(width: 4.5, height: 4.5)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
    }

    private func dotColor(for code: Int) -> Color {
        switch code {
        case 1: return Color(hex: "#38BDF8")
        case 2: return Color(hex: "#10B981")
        case 3: return Color(hex: "#F59E0B")
        case 4: return Color(hex: "#EF4444")
        default: return .white.opacity(0.14)
        }
    }

    private func drawGrid(in context: GraphicsContext, size: CGSize, showGrid: Bool) {
        var minor = Path()
        var major = Path()
        func addLine(from start: CGPoint, to end: CGPoint, isMajor: Bool) {
            if isMajor {
                major.move(to: start)
                major.addLine(to: end)
            } else {
                minor.move(to: start)
                minor.addLine(to: end)
            }
        }
        let baseline = size.height * 68 / 104
        addLine(from: CGPoint(x: 0, y: baseline), to: CGPoint(x: size.width, y: baseline), isMajor: true)
        if showGrid {
            for x in stride(from: 8, to: 320, by: 8) {
                let px = CGFloat(x) / 320 * size.width
                addLine(from: CGPoint(x: px, y: 0), to: CGPoint(x: px, y: size.height), isMajor: x.isMultiple(of: 32))
            }
            let logicalHeight = 104 / lanes.count
            for y in stride(from: 8, to: logicalHeight, by: 8) {
                let py = CGFloat(y) / CGFloat(logicalHeight) * size.height
                addLine(from: CGPoint(x: 0, y: py), to: CGPoint(x: size.width, y: py), isMajor: y.isMultiple(of: 32))
            }
        }
        context.stroke(minor, with: .color(Color(hex: "#060C10")), lineWidth: 0.5)
        context.stroke(major, with: .color(Color(hex: "#0C161C")), lineWidth: 0.5)
    }

    private func drawSeparators(in context: GraphicsContext, size: CGSize, laneHeight: CGFloat) {
        var path = Path()
        for row in 1..<lanes.count {
            let y = CGFloat(row) * laneHeight
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
        }
        context.stroke(path, with: .color(Color(hex: "#0C161C")),
                       style: StrokeStyle(lineWidth: 0.75, dash: [3, 4]))
    }

    private func drawTrace(_ signal: ECGSignal, color: Color, in context: GraphicsContext, size: CGSize) {
        let scaleX = size.width / ECGSignal.width
        func point(x: Double, distance: Double) -> CGPoint {
            let position = (68 - signal.deflection(pixelsBehindHead: distance) * 56) / 104
            return CGPoint(x: x * scaleX, y: min(max(position, 4.0 / 104), 99.0 / 104) * size.height)
        }

        let head = point(x: signal.headX, distance: 0)
        let bandCount = 8
        var paths = Array(repeating: Path(), count: bandCount)
        var previous: CGPoint?
        for step in 0...310 {
            let distance = Double(step)
            let position = signal.headX - distance
            let current = point(x: position < 0 ? position + ECGSignal.width : position, distance: distance)
            if let previous, previous.x > current.x {
                let band = min(step * bandCount / 311, bandCount - 1)
                paths[band].move(to: previous)
                paths[band].addLine(to: current)
            }
            previous = current
        }
        for (band, path) in paths.enumerated().reversed() {
            let fade = pow(0.72, Double(band))
            context.stroke(path, with: .color(color.opacity(fade * 0.25)),
                           style: StrokeStyle(lineWidth: 3.0, lineCap: .round))
            context.stroke(path, with: .color(color.opacity(fade)),
                           style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
            if band == 0 {
                context.stroke(path, with: .color(.white.opacity(0.82)),
                               style: StrokeStyle(lineWidth: 0.65, lineCap: .round))
            }
        }
        context.fill(Path(ellipseIn: CGRect(x: head.x - 2.6, y: head.y - 2.6, width: 5.2, height: 5.2)),
                     with: .color(color.opacity(0.42)))
        context.fill(Path(ellipseIn: CGRect(x: head.x - 1.25, y: head.y - 1.25, width: 2.5, height: 2.5)),
                     with: .color(.white))
    }
}

private extension Color {
    init(hex: String) {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0x10B981
        self.init(red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255,
                  blue: Double(value & 255) / 255)
    }
}
