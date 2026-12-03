import AppKit
import SwiftUI

enum ScopePalette {
    static let chassis = Color(hex: "#2C2018")
    static let bakelite = Color(hex: "#3B2B20")
    static let shadow = Color(hex: "#16100C")
    static let panel = Color(hex: "#C9BEA8")
    static let puttyLight = Color(hex: "#D5CCB9")
    static let recess = Color(hex: "#14110E")
    static let ink = Color(hex: "#2A211A")
    static let muted = Color(hex: "#5B4E40")
    static let readout = Color(hex: "#F4B860")
    static let orange = Color(hex: "#E85D1A")
    static let glow = Color(hex: "#FF8C3A")
    static let connected = Color(hex: "#C9D173")
    static let alarm = Color(hex: "#B3212A")

    static let wordmark = native("Futura-Medium", size: 17, fallback: .system(size: 17, weight: .bold))
    static let stencil = native("DINAlternate-Bold", size: 12, fallback: .system(size: 12, weight: .bold))
    static let keyLegend = native("DINAlternate-Bold", size: 11, fallback: .system(size: 11, weight: .bold))
    static let readoutFont = native("PTMono-Regular", size: 11,
                                    fallback: .system(size: 11, design: .monospaced)).monospacedDigit()
    static let body = Font.system(size: 12)

    // The CRT retains its original type and key styling.
    static let silk = Font.system(size: 10, weight: .semibold, design: .monospaced)

    private static func native(_ name: String, size: CGFloat, fallback: Font) -> Font {
        NSFont(name: name, size: size) == nil ? fallback : .custom(name, fixedSize: size)
    }
}

struct ScopeChassis: ViewModifier {
    func body(content: Content) -> some View {
        let shell = RoundedRectangle(cornerRadius: 15)
        let plate = RoundedRectangle(cornerRadius: 8)
        content
            .foregroundStyle(ScopePalette.ink)
            .tint(ScopePalette.muted)
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 18)
            .background {
                plate.fill(.linearGradient(colors: [ScopePalette.puttyLight, ScopePalette.panel,
                                                     Color(hex: "#BFB195")],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay {
                        // A static grain layer reads as matte metal at Retina scale.
                        Canvas { context, size in
                            var grain = Path()
                            var seed: UInt32 = 53
                            for y in stride(from: 1, to: Int(size.height), by: 4) {
                                for x in stride(from: 1, to: Int(size.width), by: 5) {
                                    seed = seed &* 1_664_525 &+ 1_013_904_223
                                    let dx = Double((seed >> 24) & 15) * 0.28
                                    let dy = Double((seed >> 16) & 15) * 0.24
                                    let width = 0.5 + Double((seed >> 8) & 7) * 0.10
                                    grain.addRect(CGRect(x: Double(x) + dx, y: Double(y) + dy,
                                                        width: width, height: 0.65))
                                }
                            }
                            context.fill(grain, with: .color(ScopePalette.ink.opacity(0.12)))
                        }
                        .clipShape(plate)
                    }
                    .overlay {
                        plate.strokeBorder(.linearGradient(colors: [Color(hex: "#ECE0C8"), ScopePalette.muted],
                                                          startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
                    }
                    .padding(9)
            }
            .background {
                shell.fill(.linearGradient(colors: [ScopePalette.bakelite, ScopePalette.chassis, ScopePalette.shadow],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .background(ScopePalette.shadow)
            .overlay {
                shell.strokeBorder(.linearGradient(colors: [Color(hex: "#81634B"), ScopePalette.shadow],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2)
                    .allowsHitTesting(false)
            }
            .overlay {
                VStack {
                    HStack { ScopeFastener(); Spacer(); ScopeFastener() }
                    Spacer()
                    HStack { ScopeFastener(); Spacer(); ScopeFastener() }
                }
                .padding(12)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

struct ScopeFastener: View {
    var diameter: CGFloat = 10
    var slotted = true

    var body: some View {
        Circle()
            .fill(.linearGradient(colors: [Color(hex: "#F9E9C7"), Color(hex: "#96846A"), Color(hex: "#675640")],
                                  startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay { Circle().strokeBorder(ScopePalette.shadow.opacity(0.65), lineWidth: 0.75) }
            .overlay {
                if slotted {
                    Rectangle()
                        .fill(ScopePalette.shadow)
                        .frame(width: diameter * 0.68, height: 1.5)
                        .shadow(color: ScopePalette.puttyLight.opacity(0.9), radius: 0, y: 0.75)
                        .rotationEffect(.degrees(-25))
                }
            }
            .shadow(color: ScopePalette.shadow.opacity(0.65), radius: 0.6, y: 1)
            .frame(width: diameter, height: diameter)
            .accessibilityHidden(true)
    }
}

struct ScopeNameplate: View {
    var body: some View {
        HStack(spacing: 6) {
            ScopeFastener(diameter: 4, slotted: false)
            Text("PULSEKEY")
                .font(ScopePalette.wordmark)
                .tracking(1.5)
                .accessibilityAddTraits(.isHeader)
            ScopeFastener(diameter: 4, slotted: false)
        }
        .padding(.horizontal, 6)
        .frame(height: 31)
        .background {
            let plate = RoundedRectangle(cornerRadius: 2)
            plate.fill(.linearGradient(stops: [
                .init(color: Color(hex: "#F3E3C0"), location: 0),
                .init(color: Color(hex: "#D5BE95"), location: 0.12),
                .init(color: Color(hex: "#B39A72"), location: 0.86),
                .init(color: Color(hex: "#887251"), location: 1)
            ], startPoint: .top, endPoint: .bottom))
            .overlay { plate.strokeBorder(ScopePalette.muted, lineWidth: 0.75) }
            .shadow(color: ScopePalette.shadow.opacity(0.55), radius: 1, y: 1.5)
        }
        .fixedSize()
    }
}

struct ScopeVent: View {
    var body: some View {
        VStack(spacing: 3) {
            ForEach(0..<4) { _ in
                Capsule()
                    .fill(.linearGradient(colors: [ScopePalette.shadow, ScopePalette.muted],
                                          startPoint: .top, endPoint: .bottom))
                    .frame(height: 2)
                    .shadow(color: ScopePalette.puttyLight, radius: 0, y: 1)
            }
        }
        .accessibilityHidden(true)
    }
}

struct ScopePilotLamp: View {
    let color: Color
    let lit: Bool

    var body: some View {
        Circle()
            .fill(.linearGradient(colors: [ScopePalette.muted, ScopePalette.puttyLight, ScopePalette.shadow],
                                  startPoint: .top, endPoint: .bottom))
            .overlay {
                Circle()
                    .fill(.radialGradient(colors: lit ? [.white, color, color.opacity(0.6)] : [color, ScopePalette.shadow],
                                          center: UnitPoint(x: 0.38, y: 0.34), startRadius: 0, endRadius: 5))
                    .padding(2.5)
                    .shadow(color: color.opacity(lit ? 0.8 : 0), radius: 4)
            }
            .overlay { Circle().strokeBorder(ScopePalette.shadow.opacity(0.75), lineWidth: 0.75) }
            .frame(width: 13, height: 13)
            .accessibilityHidden(true)
    }
}

struct ScopeBezel: ViewModifier {
    func body(content: Content) -> some View {
        let bezel = RoundedRectangle(cornerRadius: 11)
        let throat = RoundedRectangle(cornerRadius: 8)
        content
            .background {
                throat.fill(ScopePalette.shadow)
                    .padding(-2)
            }
            .padding(10)
            .background {
                bezel.fill(.linearGradient(stops: [
                    .init(color: ScopePalette.shadow, location: 0),
                    .init(color: ScopePalette.chassis, location: 0.25),
                    .init(color: ScopePalette.bakelite, location: 0.82),
                    .init(color: Color(hex: "#795B42"), location: 1)
                ], startPoint: .top, endPoint: .bottom))
                .overlay {
                    bezel.strokeBorder(.linearGradient(colors: [Color(hex: "#85694D"), ScopePalette.shadow],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 2)
                }
                .overlay {
                    throat.strokeBorder(.linearGradient(colors: [ScopePalette.shadow, Color(hex: "#664B37")],
                                                        startPoint: .top, endPoint: .bottom), lineWidth: 2)
                        .padding(5)
                }
                .shadow(color: ScopePalette.shadow.opacity(0.65), radius: 2, y: 2)
            }
    }
}

struct ScopePushButtonStyle: ButtonStyle {
    var active = false
    var tall = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let key = RoundedRectangle(cornerRadius: 3)
        let travel: CGFloat = configuration.isPressed ? 4 : (active ? 3 : 0)
        return configuration.label
            .font(tall ? ScopePalette.stencil : ScopePalette.keyLegend)
            .tracking(0.8)
            .foregroundStyle(active ? ScopePalette.shadow : Color(hex: "#FFF1D6"))
            .padding(.horizontal, 8)
            .frame(height: tall ? 31 : 20)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                key.fill(.linearGradient(colors: active
                    ? [Color(hex: "#FFBD76"), ScopePalette.glow, ScopePalette.orange]
                    : [Color(hex: "#80654D"), Color(hex: "#534032"), Color(hex: "#38291F")],
                    startPoint: .top, endPoint: .bottom))
                .overlay {
                    if active {
                        key.fill(.radialGradient(colors: [Color(hex: "#FFF0B6").opacity(0.82), .clear],
                                                 center: .center, startRadius: 0, endRadius: tall ? 45 : 32))
                    }
                }
                .overlay {
                    key.strokeBorder(.linearGradient(colors: [Color(hex: "#FFF0CD").opacity(0.78),
                                                              ScopePalette.shadow.opacity(0.8)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
                }
                .shadow(color: active ? ScopePalette.orange.opacity(0.6) : .clear, radius: 3)
            }
            .brightness(configuration.isPressed ? -0.08 : 0)
            .offset(y: travel)
            .padding(.bottom, 4)
            .background {
                key.fill(active ? Color(hex: "#8C3516") : ScopePalette.shadow)
                    .shadow(color: ScopePalette.shadow.opacity(0.52), radius: 1, y: 1)
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.48)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: configuration.isPressed)
    }
}

struct ScopeKeyBank<Option: Hashable, KeyLabel: View>: View {
    let options: [Option]
    let selection: Option
    let onSelect: (Option) -> Void
    @ViewBuilder let label: (Option) -> KeyLabel

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                Button { onSelect(option) } label: {
                    label(option).frame(width: 52)
                }
                .buttonStyle(ScopePushButtonStyle(active: option == selection, tall: true))
                .accessibilityAddTraits(option == selection ? .isSelected : [])
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 4)
        .scopeWell(cornerRadius: 5)
    }
}

struct ScopeRockerSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 6) {
                configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                rocker(isOn: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }

    private func rocker(isOn: Bool) -> some View {
        let frame = RoundedRectangle(cornerRadius: 3)
        return VStack(spacing: 0) {
            rockerHalf("I", pressed: isOn, lit: isOn)
            rockerHalf("O", pressed: !isOn, lit: false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 1.5))
        .padding(2.5)
        .background {
            frame.fill(ScopePalette.recess)
                .overlay {
                    frame.strokeBorder(.linearGradient(colors: [ScopePalette.muted, ScopePalette.puttyLight],
                                                               startPoint: .top, endPoint: .bottom))
                }
                .shadow(color: ScopePalette.shadow.opacity(0.45), radius: 1, y: 1)
        }
        .accessibilityHidden(true)
    }

    private func rockerHalf(_ legend: String, pressed: Bool, lit: Bool) -> some View {
        Text(legend)
            .font(ScopePalette.keyLegend)
            .foregroundStyle(lit ? ScopePalette.readout : Color(hex: "#F1E2C7"))
            .shadow(color: lit ? ScopePalette.glow : .clear, radius: 3)
            .frame(width: 21, height: pressed ? 10 : 12)
            .background {
                LinearGradient(colors: pressed
                    ? [ScopePalette.recess, Color(hex: "#4F3A2B")]
                    : [Color(hex: "#806852"), ScopePalette.chassis],
                    startPoint: .top, endPoint: .bottom)
            }
    }
}

struct ScopeKeyStyle: ButtonStyle {
    let active: Bool
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        let travel: CGFloat = configuration.isPressed ? 2 : (active ? 1 : 0)
        let face = active ? [Color(hex: "#493B2C"), Color(hex: "#30271E")] :
            [Color(hex: "#413A33"), Color(hex: "#2B2723")]
        configuration.label
            .font(ScopePalette.silk)
            .foregroundStyle(active ? tint : Color(hex: "#E8E2D5"))
            .padding(.horizontal, 9)
            .frame(minHeight: 25)
            .background {
                shape.fill(LinearGradient(colors: face, startPoint: .top, endPoint: .bottom))
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [Color(hex: "#C9AC87").opacity(0.28), .clear],
                                                  startPoint: .top, endPoint: .bottom))
            }
            .overlay(alignment: .top) {
                if active {
                    Capsule()
                        .fill(tint)
                        .frame(width: 12, height: 1.5)
                        .padding(.top, 3)
                }
            }
            .brightness(configuration.isPressed ? -0.035 : 0)
            .offset(y: travel)
            .padding(.bottom, 3)
            .background(alignment: .top) {
                shape.fill(Color(hex: "#12100E")).padding(.top, 2)
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.50)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: configuration.isPressed)
    }
}

struct ScopeScroll<Content: View>: View {
    let limit: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content().fixedSize(horizontal: false, vertical: true)
            ScrollView { content() }
        }
        .frame(maxHeight: limit, alignment: .top)
    }
}

extension View {
    func scopeLegend() -> some View {
        font(ScopePalette.stencil).tracking(0.8)
    }

    func scopeSection() -> some View {
        padding(4)
            .background(ScopePalette.puttyLight.opacity(0.35))
            .overlay {
                Rectangle().strokeBorder(ScopePalette.muted.opacity(0.65), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
    }

    func scopeField() -> some View {
        font(ScopePalette.readoutFont)
            .foregroundStyle(ScopePalette.readout)
            .tint(ScopePalette.readout)
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .scopeWell(cornerRadius: 3)
    }

    func scopeWell(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        return background(ScopePalette.recess, in: shape)
            .overlay {
                shape.strokeBorder(.linearGradient(colors: [ScopePalette.shadow, Color(hex: "#8E775B")],
                                                   startPoint: .top, endPoint: .bottom))
                    .allowsHitTesting(false)
            }
    }
}

struct ScopeRotaryKnob: View {
    let title: String
    let unit: String
    let value: Int
    let range: ClosedRange<Int>
    let step: Int
    let onChange: (Int) -> Void

    private static let dialSize: CGFloat = 57
    private static let sweep = 270.0

    private struct Drag {
        let radial: Bool
        let initialFraction: Double
        var fraction: Double
        var lastAngle: Double
    }

    @State private var drag: Drag?
    @GestureState private var isDragging = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let reading = drag.map { snapped($0.fraction) } ?? value
        let readout = "\(reading)\(unit)"
        let angle = Self.sweep * (fraction(for: reading) - 0.5)

        VStack(spacing: 2) {
            Text(title).scopeLegend()
            dial(angle: angle)
                .frame(width: 65, height: 65)
                .scaleEffect(Self.dialSize / 65)
                .frame(width: Self.dialSize, height: Self.dialSize)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .updating($isDragging) { _, active, _ in active = true }
                        .onChanged { updateDrag($0) }
                        .onEnded {
                            updateDrag($0)
                            let next = drag.map { snapped($0.fraction) } ?? value
                            drag = nil
                            isFocused = true
                            if next != value { onChange(next) }
                        }
                )
            Text(readout).frame(minWidth: 63).scopeField()
        }
        .frame(maxWidth: .infinity)
        .focusable()
        .focused($isFocused)
        .onChange(of: isDragging) { _, active in
            if !active { drag = nil }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            adjust(press.key == .rightArrow || press.key == .upArrow ? 1 : -1)
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(readout)
        .accessibilityAdjustableAction {
            switch $0 {
            case .increment: adjust(1)
            case .decrement: adjust(-1)
            @unknown default: break
            }
        }
    }

    private func dial(angle: Double) -> some View {
        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                func point(radius: Double, angle: Double) -> CGPoint {
                    let radians = angle * .pi / 180
                    return CGPoint(x: center.x + sin(radians) * radius, y: center.y - cos(radians) * radius)
                }
                var graduations = Path()
                for tick in -6...6 {
                    let degrees = Double(tick) * Self.sweep / 12
                    graduations.move(to: point(radius: tick.isMultiple(of: 3) ? 26.5 : 28.5, angle: degrees))
                    graduations.addLine(to: point(radius: 32, angle: degrees))
                }
                context.stroke(graduations, with: .color(ScopePalette.ink), lineWidth: 0.9)
            }
            Circle()
                .fill(.linearGradient(colors: [ScopePalette.shadow, ScopePalette.bakelite, ScopePalette.shadow],
                                      startPoint: .top, endPoint: .bottom))
                .shadow(color: ScopePalette.shadow.opacity(0.65), radius: 1.5, y: 2)
                .frame(width: 49, height: 49)
            ZStack {
                ForEach(0..<30) { flute in
                    RoundedRectangle(cornerRadius: 0.5)
                        .fill(Color(hex: "#937253").opacity(0.65))
                        .frame(width: 1.2, height: 4.5)
                        .offset(y: -22)
                        .rotationEffect(.degrees(Double(flute) * 12))
                }
            }
            .rotationEffect(.degrees(angle))
            Circle()
                .fill(.linearGradient(colors: [Color(hex: "#735540"), ScopePalette.bakelite, ScopePalette.chassis],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay { Circle().strokeBorder(ScopePalette.shadow, lineWidth: 1.25) }
                .overlay(alignment: .top) {
                    RoundedRectangle(cornerRadius: 0.75)
                        .fill(ScopePalette.glow)
                        .frame(width: 2.5, height: 10)
                        .padding(.top, 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .rotationEffect(.degrees(angle))
                }
                .frame(width: 40, height: 40)
        }
        .accessibilityHidden(true)
    }

    private func updateDrag(_ gesture: DragGesture.Value) {
        let center = Self.dialSize / 2
        let start = gesture.startLocation
        let point = gesture.location
        func angle(at point: CGPoint) -> Double {
            atan2(point.x - center, center - point.y) * 180 / .pi
        }

        let startFraction = fraction(for: value)
        var state = drag ?? Drag(radial: hypot(start.x - center, start.y - center) >= 18,
                                 initialFraction: startFraction, fraction: startFraction, lastAngle: angle(at: start))
        if state.radial {
            // Keep the previous angle while crossing the center and unwrap across ±180°.
            guard hypot(point.x - center, point.y - center) > 8 else { return }
            let current = angle(at: point)
            let delta = (current - state.lastAngle + 540).truncatingRemainder(dividingBy: 360) - 180
            state.fraction = min(max(state.fraction + delta / Self.sweep, 0), 1)
            state.lastAngle = current
        } else {
            state.fraction = min(max(state.initialFraction - gesture.translation.height / 130, 0), 1)
        }
        drag = state
    }

    private func fraction(for value: Int) -> Double {
        Double(value - range.lowerBound) / Double(range.upperBound - range.lowerBound)
    }

    private func snapped(_ fraction: Double) -> Int {
        let span = Double(range.upperBound - range.lowerBound)
        let offset = Int((fraction * span / Double(step)).rounded()) * step
        return min(range.lowerBound + offset, range.upperBound)
    }

    private func adjust(_ direction: Int) {
        let next = min(max(value + step * direction, range.lowerBound), range.upperBound)
        if next != value { onChange(next) }
    }
}
