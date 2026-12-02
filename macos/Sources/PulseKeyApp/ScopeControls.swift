import SwiftUI

enum ScopePalette {
    static let black = Color(hex: "#05080D")
    static let panel = Color(hex: "#0B111A")
    static let edge = Color(hex: "#28424A")
    static let ink = Color(hex: "#E4EFEE")
    static let muted = Color(hex: "#9DB3B8")
    static let phosphor = Color(hex: "#87F4CF")
    static let amber = Color(hex: "#F3BD75")
    static let alarm = Color(hex: "#FF827F")

    static let silk = Font.system(size: 10, weight: .semibold, design: .monospaced)
    static let body = Font.system(size: 12)
}

struct ScopeChassis: ViewModifier {
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        content
            .foregroundStyle(ScopePalette.ink)
            .tint(ScopePalette.phosphor)
            .preferredColorScheme(.dark)
            .padding(14)
            .background {
                shape.fill(
                    LinearGradient(colors: [ScopePalette.panel, ScopePalette.black],
                                   startPoint: .top, endPoint: .bottom)
                )
            }
            .background(ScopePalette.black)
            .overlay {
                shape.strokeBorder(ScopePalette.edge, lineWidth: 1 / displayScale)
                    .padding(1)
                    .allowsHitTesting(false)
            }
            .overlay {
                Canvas { context, size in
                    for x in [8.0, size.width - 8] {
                        for y in [8.0, size.height - 8] {
                            let screw = Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4))
                            context.fill(screw, with: .color(ScopePalette.black))
                            context.stroke(screw, with: .color(ScopePalette.edge), lineWidth: 1)
                            var slot = Path()
                            slot.move(to: CGPoint(x: x - 1, y: y + 1))
                            slot.addLine(to: CGPoint(x: x + 1, y: y - 1))
                            context.stroke(slot, with: .color(ScopePalette.muted.opacity(0.5)), lineWidth: 0.5)
                        }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

struct ScopeKeyStyle: ButtonStyle {
    var active = false
    var tint = ScopePalette.phosphor
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        configuration.label
            .font(ScopePalette.silk)
            .foregroundStyle(active ? tint : ScopePalette.ink)
            .padding(.horizontal, 9)
            .frame(minHeight: 27)
            .background {
                shape.fill(
                    LinearGradient(colors: configuration.isPressed ? [ScopePalette.black, ScopePalette.panel] :
                                    [Color(hex: "#1B2830"), ScopePalette.panel],
                                   startPoint: .top, endPoint: .bottom)
                )
            }
            .overlay {
                shape.strokeBorder(active ? tint.opacity(0.5) : ScopePalette.edge, lineWidth: 1)
            }
            .overlay(alignment: .top) {
                if active {
                    Capsule()
                        .fill(tint)
                        .frame(height: 2)
                        .padding(.horizontal, 9)
                        .shadow(color: tint.opacity(0.6), radius: 3)
                }
            }
            .contentShape(shape)
            .offset(y: configuration.isPressed ? 1 : 0)
            .opacity(isEnabled ? 1 : 0.45)
    }
}

struct ScopeKeyBank<Option: Hashable, KeyLabel: View>: View {
    let options: [Option]
    let selection: Option
    let onSelect: (Option) -> Void
    @ViewBuilder let label: (Option) -> KeyLabel

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                Button { onSelect(option) } label: {
                    label(option).frame(maxWidth: .infinity)
                }
                .buttonStyle(ScopeKeyStyle(active: option == selection))
                .accessibilityAddTraits(option == selection ? .isSelected : [])
            }
        }
        .padding(3)
        .background(ScopePalette.black, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(ScopePalette.edge.opacity(0.65)))
    }
}

struct ScopeToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                configuration.label
                    .font(ScopePalette.body)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(configuration.isOn ? "ON" : "OFF")
                    .font(ScopePalette.silk)
                    .foregroundStyle(configuration.isOn ? ScopePalette.phosphor : ScopePalette.muted)
                    .frame(width: 23, alignment: .trailing)

                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(ScopePalette.black)
                        .overlay(Capsule().strokeBorder(ScopePalette.edge))
                    Capsule()
                        .fill(LinearGradient(colors: [Color(hex: "#A7B9BB"), Color(hex: "#3D5056")],
                                             startPoint: .top, endPoint: .bottom))
                        .frame(width: 15, height: 11)
                        .overlay {
                            Circle()
                                .fill(configuration.isOn ? ScopePalette.phosphor : ScopePalette.panel)
                                .frame(width: 4, height: 4)
                                .shadow(color: configuration.isOn ? ScopePalette.phosphor : .clear, radius: 3)
                        }
                        .padding(3)
                }
                .frame(width: 35, height: 17)
            }
            .frame(minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }
}

struct ScopeFader: View {
    let title: String
    let unit: String
    let value: Int
    let range: ClosedRange<Int>
    let step: Int
    let onChange: (Int) -> Void
    @GestureState private var draggedValue: Int?
    @FocusState private var focused: Bool

    var body: some View {
        let readout = "\(draggedValue ?? value)\(unit)"
        VStack(spacing: 2) {
            HStack {
                Text(title).font(ScopePalette.body)
                Spacer()
                Text(readout)
                    .font(ScopePalette.silk)
                    .foregroundStyle(ScopePalette.phosphor)
            }
            GeometryReader { geometry in
                let inset = 8.0
                let width = max(geometry.size.width - inset * 2, 1)
                let clamped = min(max(draggedValue ?? value, range.lowerBound), range.upperBound)
                let ratio = Double(clamped - range.lowerBound) / Double(range.upperBound - range.lowerBound)
                let position = ratio * width
                ZStack(alignment: .leading) {
                    Canvas { context, size in
                        var ticks = Path()
                        let steps = (range.upperBound - range.lowerBound) / step
                        for index in 0...steps {
                            let x = inset + width * Double(index) / Double(steps)
                            ticks.move(to: CGPoint(x: x, y: 3))
                            ticks.addLine(to: CGPoint(x: x, y: index.isMultiple(of: 5) ? 10 : 7))
                        }
                        context.stroke(ticks, with: .color(ScopePalette.muted.opacity(0.55)), lineWidth: 0.7)
                    }
                    Capsule()
                        .fill(ScopePalette.black)
                        .overlay(Capsule().strokeBorder(ScopePalette.edge))
                        .frame(width: width, height: 4)
                        .offset(x: inset, y: 4)
                    Capsule()
                        .fill(ScopePalette.phosphor.opacity(0.65))
                        .frame(width: position, height: 2)
                        .offset(x: inset, y: 4)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(LinearGradient(colors: [Color(hex: "#859DA2"), Color(hex: "#30444C")],
                                             startPoint: .top, endPoint: .bottom))
                        .overlay { Rectangle().fill(ScopePalette.phosphor).frame(width: 1, height: 10) }
                        .frame(width: inset * 2, height: 14)
                        .offset(x: position, y: 3)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($draggedValue) { drag, state, _ in
                            state = snapped((drag.location.x - inset) / width)
                        }
                        .onEnded { drag in
                            focused = true
                            let next = snapped((drag.location.x - inset) / width)
                            if next != value { onChange(next) }
                        }
                )
            }
            .frame(height: 25)
        }
        .focusable()
        .focused($focused)
        .onKeyPress(.leftArrow) { adjust(-1); return .handled }
        .onKeyPress(.rightArrow) { adjust(1); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(readout)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(1)
            case .decrement: adjust(-1)
            @unknown default: break
            }
        }
    }

    private func snapped(_ ratio: Double) -> Int {
        let span = range.upperBound - range.lowerBound
        let offset = Int((min(max(ratio, 0), 1) * Double(span) / Double(step)).rounded()) * step
        return range.lowerBound + offset
    }

    private func adjust(_ direction: Int) {
        let next = min(max(value + step * direction, range.lowerBound), range.upperBound)
        if next != value { onChange(next) }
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
    func scopeField() -> some View {
        font(ScopePalette.body)
            .padding(6)
            .background(ScopePalette.black, in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(ScopePalette.edge).allowsHitTesting(false))
    }
}
