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
    static let glow = Color(hex: "#FF8C3A")
    static let signalGreen = Color(hex: "#22D968")
    static let signalAmber = Color(hex: "#FFBE0B")
    static let signalRed = Color(hex: "#FF2E3B")
    static let alarm = Color(hex: "#B3212A")

    static let ivory = Color(hex: "#F3E7CE")
    static let tungsten = Color(hex: "#FFE29A")
    static let ember = Color(hex: "#D94E14")

    static let wordmark = native("Futura-Medium", size: 17, fallback: .system(size: 17, weight: .bold))
    static let stencil = native("DINAlternate-Bold", size: 12, fallback: .system(size: 12, weight: .bold))
    static let keyLegend = native("DINAlternate-Bold", size: 11, fallback: .system(size: 11, weight: .bold))
    static let microLegend = native("DINAlternate-Bold", size: 9, fallback: .system(size: 9, weight: .bold))
    static let nanoLegend = native("DINAlternate-Bold", size: 7, fallback: .system(size: 7, weight: .bold))
    static let readoutFont = native("PTMono-Regular", size: 11,
                                    fallback: .system(size: 11, design: .monospaced)).monospacedDigit()

    // The CRT retains its original type and key styling.
    static let silk = Font.system(size: 10, weight: .semibold, design: .monospaced)

    private static func native(_ name: String, size: CGFloat, fallback: Font) -> Font {
        NSFont(name: name, size: size) == nil ? fallback : .custom(name, fixedSize: size)
    }
}

struct ScopeChassis: ViewModifier {
    var matchesContainer = true

    func body(content: Content) -> some View {
        if matchesContainer {
            chassis(content, shell: ContainerRelativeShape())
        } else {
            chassis(content, shell: RoundedRectangle(cornerRadius: 15))
        }
    }

    private func chassis(_ content: Content, shell: some InsettableShape) -> some View {
        let plate = RoundedRectangle(cornerRadius: 8)
        let etching = RoundedRectangle(cornerRadius: 5)
        return content
            .font(ScopePalette.stencil)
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
                        ScopeMetalGrain()
                            .equatable()
                            .drawingGroup()
                            .clipShape(plate)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .overlay {
                        plate.strokeBorder(.linearGradient(colors: [Color(hex: "#ECE0C8"), ScopePalette.muted],
                                                          startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
                    }
                    .overlay {
                        etching.strokeBorder(ScopePalette.ivory.opacity(0.88), lineWidth: 0.5)
                            .padding(4.5)
                        etching.strokeBorder(ScopePalette.muted.opacity(0.72), lineWidth: 0.5)
                            .padding(4)
                    }
                    .padding(9)
            }
            .background {
                shell.fill(.linearGradient(colors: [ScopePalette.bakelite, ScopePalette.chassis, ScopePalette.shadow],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
            }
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

private struct ScopeMetalGrain: View, Equatable {
    var body: some View {
        Canvas { context, size in
            var grain = Path()
            var seed: UInt32 = 53
            for y in stride(from: 1, to: Int(size.height), by: 4) {
                for x in stride(from: 1, to: Int(size.width), by: 5) {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    let dx = Double((seed >> 24) & 15) * 0.28
                    let dy = Double((seed >> 16) & 15) * 0.24
                    let width = 0.5 + Double((seed >> 8) & 7) * 0.10
                    grain.addRect(CGRect(x: Double(x) + dx, y: Double(y) + dy, width: width, height: 0.65))
                }
            }
            context.fill(grain, with: .color(ScopePalette.ink.opacity(0.15)))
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
    var banks = 1

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<banks, id: \.self) { _ in
                VStack(spacing: 3) {
                    ForEach(0..<3) { _ in
                        Capsule()
                            .fill(.linearGradient(colors: [ScopePalette.shadow, ScopePalette.bakelite],
                                                  startPoint: .top, endPoint: .bottom))
                            .frame(height: 3)
                            .shadow(color: Color(hex: "#F2E4C7").opacity(0.7), radius: 0, y: 1)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

enum ScopeSignal {
    case green, amber, red, off

    var color: Color {
        switch self {
        case .green: ScopePalette.signalGreen
        case .amber: ScopePalette.signalAmber
        case .red: ScopePalette.signalRed
        case .off: ScopePalette.muted
        }
    }
}

struct ScopePilotLamp: View {
    let signal: ScopeSignal
    var diameter: CGFloat = 13

    var body: some View {
        let color = signal.color
        let lit = signal != .off
        Circle()
            .fill(.linearGradient(colors: [ScopePalette.muted, ScopePalette.puttyLight, ScopePalette.shadow],
                                  startPoint: .top, endPoint: .bottom))
            .overlay {
                Circle()
                    .fill(.radialGradient(stops: lit ? [
                        .init(color: .white, location: 0),
                        .init(color: color, location: 0.25),
                        .init(color: color, location: 0.63),
                        .init(color: ScopePalette.shadow, location: 1)
                    ] : [
                        .init(color: color, location: 0),
                        .init(color: ScopePalette.shadow, location: 1)
                    ], center: UnitPoint(x: 0.36, y: 0.32), startRadius: 0, endRadius: diameter * 0.46))
                    .padding(diameter * 0.17)
                    .shadow(color: color.opacity(lit ? 0.68 : 0), radius: lit ? diameter * 0.30 : 0)
            }
            .overlay { Circle().strokeBorder(ScopePalette.shadow.opacity(0.75), lineWidth: 0.75) }
            .frame(width: diameter, height: diameter)
            .accessibilityHidden(true)
    }
}

struct ScopeBezel: ViewModifier {
    func body(content: Content) -> some View {
        let bezel = RoundedRectangle(cornerRadius: 12)
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background {
                bezel.fill(.linearGradient(stops: [
                    .init(color: Color(hex: "#69503B"), location: 0),
                    .init(color: ScopePalette.bakelite, location: 0.045),
                    .init(color: ScopePalette.chassis, location: 0.86),
                    .init(color: Color(hex: "#513827"), location: 0.97),
                    .init(color: ScopePalette.shadow, location: 1)
                ], startPoint: .top, endPoint: .bottom))
                .overlay {
                    bezel.strokeBorder(.linearGradient(colors: [Color(hex: "#987554"), ScopePalette.shadow],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                                       lineWidth: 1.5)
                }
                .shadow(color: ScopePalette.shadow.opacity(0.65), radius: 2, y: 2)
            }
    }
}

struct ScopePushButtonStyle: ButtonStyle {
    var active = false
    var tall = false
    var dark = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let socket = RoundedRectangle(cornerRadius: 4)
        let skirt = RoundedRectangle(cornerRadius: 3)
        let face = RoundedRectangle(cornerRadius: 2)
        let travel: CGFloat = configuration.isPressed ? 4 : (active ? 3 : 0)
        let bevel = active ? [Color(hex: "#FFC578"), Color(hex: "#953714")]
            : dark ? [Color(hex: "#85644C"), Color(hex: "#2E2018")]
            : [Color(hex: "#FCF0D8"), Color(hex: "#A99675")]
        let surface = dark ? [Color(hex: "#654831"), Color(hex: "#37261C")]
            : [Color(hex: "#F3E8D1"), Color(hex: "#CFC0A3")]
        return configuration.label
            .font(tall ? ScopePalette.stencil : ScopePalette.keyLegend)
            .tracking(0.8)
            .foregroundStyle(dark && !active ? ScopePalette.ivory : ScopePalette.ink)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: tall ? 34 : 22)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                skirt.fill(.linearGradient(colors: bevel, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay {
                        face.fill(.linearGradient(colors: surface, startPoint: .top, endPoint: .bottom))
                            .overlay {
                                if active {
                                    face.fill(.ellipticalGradient(
                                        colors: [ScopePalette.tungsten, Color(hex: "#F89448"), ScopePalette.ember],
                                        center: UnitPoint(x: 0.5, y: 0.38), endRadiusFraction: 0.55
                                    ))
                                }
                            }
                            .overlay {
                                face.strokeBorder(.linearGradient(colors: [ScopePalette.ivory.opacity(0.66), .clear],
                                                                 startPoint: .top, endPoint: .bottom), lineWidth: 0.5)
                            }
                            .padding(1.5)
                    }
            }
            .brightness(configuration.isPressed ? -0.08 : 0)
            .offset(y: travel)
            .padding(.bottom, 4)
            .background {
                socket.fill(ScopePalette.shadow)
                    .padding(-0.75)
                    .shadow(color: ScopePalette.shadow.opacity(0.5), radius: 0.75, y: 1)
                skirt.fill(.linearGradient(colors: [ScopePalette.shadow, bevel[1]],
                                           startPoint: .top, endPoint: .bottom))
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.52)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: configuration.isPressed)
    }
}

struct ScopeKeyBank<Option: Hashable, KeyLabel: View>: View {
    let options: [Option]
    let selection: Option
    var tall = true
    let onSelect: (Option) -> Void
    @ViewBuilder let label: (Option) -> KeyLabel

    var body: some View {
        HStack(spacing: 7) {
            ForEach(options, id: \.self) { option in
                Button { onSelect(option) } label: {
                    label(option).frame(maxWidth: .infinity)
                }
                .buttonStyle(ScopePushButtonStyle(active: option == selection, tall: tall))
                .accessibilityAddTraits(option == selection ? .isSelected : [])
            }
        }
        .padding(tall ? 5 : 3)
        .scopeWell(cornerRadius: 5)
    }
}

struct ScopeRockerSwitch: ToggleStyle {
    var large = false
    var stacked = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            if stacked {
                VStack(spacing: 4) {
                    configuration.label.fixedSize()
                    rocker(isOn: configuration.isOn)
                }
                .contentShape(Rectangle())
            } else {
                HStack(spacing: 7) {
                    configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                    rocker(isOn: configuration.isOn)
                }
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }

    private func rocker(isOn: Bool) -> some View {
        let collar = RoundedRectangle(cornerRadius: large ? 5 : 3)
        let track = RoundedRectangle(cornerRadius: 2)
        let width: CGFloat = large ? 34 : 22
        let height: CGFloat = large ? 46 : 24
        let actuatorHeight = height * 0.54
        let endClearance: CGFloat = large ? 1.5 : 1
        let travel = (height - actuatorHeight) / 2 - endClearance
        let legendOffset = (actuatorHeight + endClearance) / 2

        return ZStack {
            track.fill(ScopePalette.recess.shadow(.inner(color: .black, radius: 2, y: 1)))
                .overlay {
                    track.strokeBorder(.linearGradient(colors: [.black, Color(hex: "#5A4331")],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 1)
                }

            HStack {
                ForEach(0..<2) { index in
                    RoundedRectangle(cornerRadius: 0.5)
                        .fill(ScopePalette.bakelite)
                        .frame(width: 1)
                        .frame(maxWidth: .infinity, alignment: index == 0 ? .leading : .trailing)
                }
            }
            .padding(.horizontal, large ? 3 : 2)
            .padding(.vertical, large ? 3 : 2)

            trackLegend("OFF", color: Color(hex: "#8A7B67"), width: width - 6)
                .offset(y: -legendOffset)
            trackLegend("ON", color: ScopePalette.readout, width: width - 6)
                .offset(y: legendOffset)

            actuator
                .frame(width: width - (large ? 6 : 4), height: actuatorHeight)
                .offset(y: isOn ? -travel : travel)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isOn)
        }
        .frame(width: width, height: height)
        .clipShape(track)
        .padding(large ? 4 : 2.5)
        .background {
            collar.fill(.linearGradient(stops: [
                .init(color: Color(hex: "#5A4331"), location: 0),
                .init(color: ScopePalette.shadow, location: 0.45),
                .init(color: ScopePalette.bakelite, location: 1)
            ], startPoint: .top, endPoint: .bottom))
            .overlay {
                collar.strokeBorder(.linearGradient(colors: [ScopePalette.shadow, Color(hex: "#866A50")],
                                                    startPoint: .top, endPoint: .bottom))
            }
            .shadow(color: ScopePalette.shadow.opacity(0.45), radius: 1, y: 1)
        }
        .accessibilityHidden(true)
    }

    private func trackLegend(_ title: String, color: Color, width: CGFloat) -> some View {
        Text(verbatim: title)
            .font(large ? ScopePalette.microLegend : ScopePalette.nanoLegend)
            .tracking(large ? 0.5 : 0.2)
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .frame(width: width)
    }

    private var actuator: some View {
        let block = RoundedRectangle(cornerRadius: large ? 2.5 : 1.5)
        return block.fill(.linearGradient(stops: [
            .init(color: Color(hex: "#FFF4DC"), location: 0),
            .init(color: Color(hex: "#FFF4DC"), location: 0.12),
            .init(color: ScopePalette.ivory, location: 0.16),
            .init(color: Color(hex: "#CABB9E"), location: 0.82),
            .init(color: Color(hex: "#9A8262"), location: 0.86),
            .init(color: Color(hex: "#66513C"), location: 1)
        ], startPoint: .top, endPoint: .bottom))
        .overlay {
            block.strokeBorder(.linearGradient(colors: [ScopePalette.ivory, ScopePalette.muted],
                                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.85), radius: large ? 1.5 : 1, y: large ? 2 : 1.5)
        .overlay {
            VStack(spacing: large ? 2 : 1) {
                ForEach(0..<(large ? 3 : 2), id: \.self) { _ in
                    Capsule()
                        .fill(.linearGradient(colors: [Color(hex: "#FFFAE9"), Color(hex: "#A38D70")],
                                              startPoint: .top, endPoint: .bottom))
                        .frame(height: large ? 2 : 1.5)
                        .shadow(color: ScopePalette.muted.opacity(0.7), radius: 0, y: 0.5)
                }
            }
            .padding(.horizontal, large ? 4 : 3)
            .padding(.bottom, large ? 2 : 1)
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

extension View {
    func scopeLegend() -> some View {
        font(ScopePalette.stencil).tracking(0.8)
    }

    func scopeListTitle() -> some View {
        font(ScopePalette.stencil)
            .tracking(0.25)
            .fixedSize(horizontal: false, vertical: true)
    }

    func scopeSection() -> some View {
        padding(4)
            .background(ScopePalette.puttyLight.opacity(0.35))
            .overlay {
                Rectangle().strokeBorder(ScopePalette.muted.opacity(0.65), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
    }

    func scopePanel() -> some View {
        let panel = RoundedRectangle(cornerRadius: 5)
        return background(ScopePalette.puttyLight.opacity(0.38), in: panel)
            .overlay {
                panel.strokeBorder(ScopePalette.muted.opacity(0.56), lineWidth: 0.75)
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

    private static let dialSize: CGFloat = 72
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

        VStack(spacing: 6) {
            Text(title).scopeLegend().fixedSize()
            dial(angle: angle)
                .frame(width: Self.dialSize, height: Self.dialSize)
                .contentShape(Circle())
                .onTapGesture { isFocused = true }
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
            Text(readout).frame(minWidth: 58).scopeField()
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
            Circle()
                .fill(.linearGradient(colors: [Color(hex: "#755641"), ScopePalette.bakelite, ScopePalette.shadow],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay { Circle().strokeBorder(ScopePalette.shadow, lineWidth: 0.75) }
                .shadow(color: ScopePalette.shadow.opacity(0.65), radius: 1.5, y: 2)
                .frame(width: 55, height: 55)
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                func point(radius: Double, angle: Double) -> CGPoint {
                    let radians = angle * .pi / 180
                    return CGPoint(x: center.x + sin(radians) * radius, y: center.y - cos(radians) * radius)
                }
                var ticks = Path()
                var majorTicks = Path()
                for tick in -8...8 {
                    let degrees = Double(tick) * Self.sweep / 16
                    let end = point(radius: 35, angle: degrees)
                    if tick.isMultiple(of: 8) {
                        majorTicks.move(to: point(radius: 29, angle: degrees))
                        majorTicks.addLine(to: end)
                    } else {
                        ticks.move(to: point(radius: tick.isMultiple(of: 4) ? 30.5 : 32.5, angle: degrees))
                        ticks.addLine(to: end)
                    }
                }
                context.stroke(ticks, with: .color(ScopePalette.muted), lineWidth: 0.85)
                context.stroke(majorTicks.offsetBy(dx: 0, dy: 0.7), with: .color(ScopePalette.ivory), lineWidth: 1.5)
                context.stroke(majorTicks, with: .color(ScopePalette.ink), lineWidth: 1.35)

                var fluteShadows = Path()
                var fluteHighlights = Path()
                for flute in 0..<36 {
                    let degrees = angle + Double(flute) * 10
                    fluteShadows.move(to: point(radius: 22, angle: degrees + 2))
                    fluteShadows.addLine(to: point(radius: 27, angle: degrees + 2))
                    fluteHighlights.move(to: point(radius: 22, angle: degrees - 1))
                    fluteHighlights.addLine(to: point(radius: 26.5, angle: degrees - 1))
                }
                let light = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [Color(hex: "#C0906B"), Color(hex: "#60402E"), Color(hex: "#855E42")]),
                    startPoint: CGPoint(x: 12, y: 12), endPoint: CGPoint(x: 61, y: 61)
                )
                context.stroke(fluteShadows, with: .color(ScopePalette.shadow), lineWidth: 1.3)
                context.stroke(fluteHighlights, with: light, lineWidth: 1)
            }
            Circle()
                .fill(.linearGradient(colors: [Color(hex: "#987255"), ScopePalette.shadow],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Circle()
                        .fill(.linearGradient(colors: [Color(hex: "#74533D"), ScopePalette.bakelite, ScopePalette.chassis],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                        .padding(1.75)
                }
                .overlay { Circle().strokeBorder(ScopePalette.shadow, lineWidth: 0.65) }
                .overlay(alignment: .top) {
                    Capsule()
                        .fill(ScopePalette.shadow)
                        .overlay {
                            Capsule()
                                .fill(.linearGradient(colors: [ScopePalette.ember, ScopePalette.glow],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing))
                                .padding(1)
                        }
                        .shadow(color: Color(hex: "#A47753"), radius: 0, x: 0.45, y: 0.55)
                        .frame(width: 4, height: 14)
                        .padding(.top, 4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .rotationEffect(.degrees(angle))
                }
                .frame(width: 44, height: 44)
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
        var state = drag ?? Drag(radial: hypot(start.x - center, start.y - center) >= Self.dialSize / 3,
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
