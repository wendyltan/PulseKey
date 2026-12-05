import PulseKeyCore
import SwiftUI

private enum CRTPalette {
    static let graticule = Color(hex: "#28424A")
    static let phosphor = Color(hex: "#87F4CF")
    static let ink = Color(hex: "#E4EFEE")
    static let muted = Color(hex: "#9DB3B8")
    static let amber = Color(hex: "#F3BD75")
    static let alarm = Color(hex: "#FF827F")
}

struct ECGStripView: View {
    let pulse: PulseMessage
    let laneAgentIDs: [UUID]
    let laneModelLabels: [String?]
    let activeGate: ActiveGateSession?
    let isVisible: Bool
    let isHardwareOnline: Bool
    let onFocusJump: (UUID?) -> Void
    let onGateLocalDecision: (GateDecision) -> Void
    var minimumTraceHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        VStack(spacing: 0) {
            header
            ZStack {
                graticule
                if isVisible {
                    TimelineView(.animation(minimumInterval: frameInterval, paused: reduceMotion)) { _ in
                        Canvas { context, size in
                            let clock = PulseKeyProtocol.ecgClockMilliseconds
                            let height = size.height / CGFloat(lanes.count)
                            for (index, lane) in lanes.enumerated() {
                                let rect = CGRect(x: 0, y: CGFloat(index) * height, width: size.width, height: height)
                                var row = context
                                row.clip(to: Path(rect))
                                row.translateBy(x: rect.minX, y: rect.minY)
                                let phase = activeGate == nil && pulse.phase?.count == lanes.count ? pulse.phase?[index] : nil
                                let signal = ECGSignal(lane: lane, laneIndex: index,
                                                       clockMilliseconds: clock, phaseOffset: phase)
                                drawTrace(signal, color: Color(hex: lane.color), in: row, size: rect.size)
                            }
                        }
                        .accessibilityHidden(true)
                    }
                }
                VStack(spacing: 0) {
                    ForEach(lanes.indices, id: \.self) { index in
                        channel(lanes[index], index: index)
                    }
                }
            }
            .frame(height: max(traceHeight, minimumTraceHeight))
            footer
        }
        .padding(3)
        .background(.black, in: shape)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(activeGate == nil ? CRTPalette.graticule : CRTPalette.alarm.opacity(0.65),
                               lineWidth: 1 / displayScale)
        }
        .animation(isVisible && !reduceMotion ? .easeInOut(duration: 0.20) : nil, value: lanes.count)
    }

    private var lanes: [PulseLane] {
        if activeGate != nil {
            return [PulseLane(tag: "GATE", color: "#FF827F", bpm: pulse.bpm, amp: pulse.amp, state: .error)]
        }
        return pulse.displayLanes
    }

    private var traceHeight: CGFloat {
        switch lanes.count {
        case 1: 108
        case 2: 160
        default: 198
        }
    }

    private var frameInterval: TimeInterval {
        let active = pulse.state != .idle && pulse.state != .frozen
        return active && (isHardwareOnline || lanes.count > 1) ? 1.0 / 15.0 : 1.0 / 10.0
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: activeGate == nil ? "waveform.path.ecg" : "lock.fill")
                .foregroundStyle(activeGate == nil ? CRTPalette.phosphor : CRTPalette.alarm)
                .accessibilityHidden(true)
            Text(activeGate == nil ? "TRIG" : "LOCK")
                .foregroundStyle(activeGate == nil ? CRTPalette.phosphor : CRTPalette.alarm)
            Text(activeGate?.agent ?? pulse.agent)
                .foregroundStyle(CRTPalette.ink)
                .lineLimit(1)
            Spacer(minLength: 4)
            if activeGate == nil {
                Text(pulse.state.rawValue.uppercased())
                    .foregroundStyle(CRTPalette.muted)
                Button { onFocusJump(laneAgentIDs.first) } label: {
                    Image(systemName: "scope")
                        .padding(.leading, 4)
                        .frame(minWidth: 23, minHeight: 23)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(CRTPalette.phosphor)
                .help("切换到当前应用")
                .accessibilityLabel("切换到当前应用")
            } else {
                Text("按住 BOOT 签核")
                    .foregroundStyle(CRTPalette.alarm)
            }
        }
        .font(ScopePalette.silk)
        .padding(.horizontal, 8)
        .frame(height: 23)
        .background(Color(hex: "#091316"))
    }

    private func channel(_ lane: PulseLane, index: Int) -> some View {
        let color = Color(hex: lane.color)
        let modelLabel = activeGate == nil && laneModelLabels.indices.contains(index) ? laneModelLabels[index] : nil
        let label = VStack {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("CH\(index + 1)")
                    .font(ScopePalette.silk)
                    .foregroundStyle(color)
                    .fixedSize()
                if lanes.count > 1 {
                    Text(lane.tag)
                        .font(ScopePalette.silk)
                        .foregroundStyle(CRTPalette.ink)
                        .fixedSize()
                }
                if let modelLabel {
                    Text("· \(modelLabel)")
                        .font(ScopePalette.silk)
                        .foregroundStyle(CRTPalette.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                if activeGate == nil {
                    Text("\(lane.bpm)")
                        .font(.system(size: lanes.count == 1 ? 21 : 15, weight: .medium, design: .monospaced))
                        .foregroundStyle(color)
                        .fixedSize()
                    Text("BPM")
                        .font(ScopePalette.silk)
                        .foregroundStyle(CRTPalette.muted)
                        .fixedSize()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())

        return Group {
            if activeGate == nil, laneAgentIDs.indices.contains(index) {
                Button { onFocusJump(laneAgentIDs[index]) } label: { label }
                    .buttonStyle(.plain)
                    .accessibilityLabel("切换焦点，通道 \(index + 1)，\(lane.tag)\(modelLabel.map { "，\($0)" } ?? "")，\(lane.bpm) BPM")
            } else {
                label.allowsHitTesting(false)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let activeGate {
                Text(activeGate.command)
                    .lineLimit(2)
                    .foregroundStyle(CRTPalette.alarm)
                    .help("\(activeGate.ruleID) · \(activeGate.command)")
                Spacer(minLength: 2)
                Button("拒绝") { onGateLocalDecision(.deny) }
                    .buttonStyle(ScopeKeyStyle(active: true, tint: CRTPalette.alarm))
            } else {
                Text(pulse.msg)
                    .lineLimit(1)
                    .foregroundStyle(CRTPalette.muted)
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    ForEach(0..<6, id: \.self) { index in
                        let code = pulse.dots.indices.contains(index) ? pulse.dots[index] : 0
                        RoundedRectangle(cornerRadius: 1)
                            .fill(dotColor(for: code))
                            .frame(width: 6, height: 4)
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .font(ScopePalette.silk)
        .padding(.horizontal, 8)
        .frame(minHeight: 23)
        .background(Color(hex: "#091316"))
    }

    private func dotColor(for code: Int) -> Color {
        switch code {
        case 1: Color(hex: "#6BA9B0")
        case 2: CRTPalette.phosphor
        case 3: CRTPalette.amber
        case 4: CRTPalette.alarm
        default: CRTPalette.graticule
        }
    }

    private var graticule: some View {
        Canvas { context, size in
            let rowHeight = size.height / CGFloat(lanes.count)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            for row in 0..<lanes.count {
                let top = CGFloat(row) * rowHeight
                let baseline = top + rowHeight * 68 / 104
                var divisions = Path()
                var crosshair = Path()
                var scanlines = Path()
                let pitch = size.width / 10
                let axisX = size.width / 2

                for line in 0...10 {
                    let x = CGFloat(line) * pitch
                    divisions.move(to: CGPoint(x: x, y: top))
                    divisions.addLine(to: CGPoint(x: x, y: top + rowHeight))
                }
                for line in 0..<5 {
                    let y = top + CGFloat(line) * rowHeight / 5
                    divisions.move(to: CGPoint(x: 0, y: y))
                    divisions.addLine(to: CGPoint(x: size.width, y: y))
                }
                crosshair.move(to: CGPoint(x: axisX, y: top))
                crosshair.addLine(to: CGPoint(x: axisX, y: top + rowHeight))
                crosshair.move(to: CGPoint(x: 0, y: baseline))
                crosshair.addLine(to: CGPoint(x: size.width, y: baseline))
                for tick in 1..<50 {
                    let x = Double(tick) * pitch / 5
                    let length = tick.isMultiple(of: 5) ? 3.0 : 1.5
                    crosshair.move(to: CGPoint(x: x, y: baseline - length))
                    crosshair.addLine(to: CGPoint(x: x, y: baseline + length))
                }
                for tick in 1..<20 {
                    let y = top + Double(tick) * rowHeight / 20
                    let length = tick.isMultiple(of: 4) ? 3.0 : 1.5
                    crosshair.move(to: CGPoint(x: axisX - length, y: y))
                    crosshair.addLine(to: CGPoint(x: axisX + length, y: y))
                }
                for y in stride(from: top + 1, to: top + rowHeight, by: 3) {
                    scanlines.move(to: CGPoint(x: 0, y: y))
                    scanlines.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(divisions, with: .color(CRTPalette.graticule.opacity(0.64)), lineWidth: 0.65)
                context.stroke(crosshair, with: .color(Color(hex: "#518C83").opacity(0.63)), lineWidth: 0.65)
                context.stroke(scanlines, with: .color(Color(hex: "#091316").opacity(0.68)), lineWidth: 0.65)
            }
        }
        .accessibilityHidden(true)
    }

    private func drawTrace(_ signal: ECGSignal, color: Color, in context: GraphicsContext, size: CGSize) {
        let eraseWidth = 10 / displayScale
        guard size.width > eraseWidth else { return }
        let scaleX = size.width / ECGSignal.width
        let headX = signal.headX * scaleX
        let erase = CGRect(x: headX, y: 0, width: eraseWidth, height: size.height)
        context.fill(Path(erase), with: .color(.black))
        if erase.maxX > size.width {
            context.fill(Path(erase.offsetBy(dx: -size.width, dy: 0)), with: .color(.black))
        }

        func point(x: Double, distance: Double) -> CGPoint {
            let position = (68 - signal.deflection(pixelsBehindHead: distance) * 56) / 104
            return CGPoint(x: x * scaleX, y: min(max(position, 4.0 / 104), 99.0 / 104) * size.height)
        }

        let head = point(x: signal.headX, distance: 0)
        let bandCount = 8
        var paths = Array(repeating: Path(), count: bandCount)
        var previous = head
        let traceLength = ECGSignal.width - eraseWidth / scaleX
        for step in 1...Int(traceLength.rounded(.up)) {
            let distance = min(Double(step), traceLength)
            let x = signal.headX - distance
            let current = point(x: x < 0 ? x + ECGSignal.width : x, distance: distance)
            if previous.x > current.x {
                let band = min(Int(distance / traceLength * Double(bandCount)), bandCount - 1)
                paths[band].move(to: previous)
                paths[band].addLine(to: current)
            }
            previous = current
        }
        for (band, path) in paths.enumerated().reversed() {
            let fade = pow(0.80, Double(band))
            context.stroke(path, with: .color(color.opacity(fade * 0.23)),
                           style: StrokeStyle(lineWidth: 4.2, lineCap: .round))
            context.stroke(path, with: .color(color.opacity(fade)),
                           style: StrokeStyle(lineWidth: 1.45, lineCap: .round))
            if band == 0 {
                context.stroke(path, with: .color(.white.opacity(0.75)),
                               style: StrokeStyle(lineWidth: 0.65, lineCap: .round))
            }
        }
        context.fill(Path(ellipseIn: CGRect(x: head.x - 3, y: head.y - 3, width: 6, height: 6)),
                     with: .color(color.opacity(0.44)))
        context.fill(Path(ellipseIn: CGRect(x: head.x - 1.35, y: head.y - 1.35, width: 2.7, height: 2.7)),
                     with: .color(.white))
    }
}

extension Color {
    init(hex: String) {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0x10B981
        self.init(red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255,
                  blue: Double(value & 255) / 255)
    }
}
