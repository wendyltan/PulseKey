import SwiftUI

enum ScopePalette {
    static let chassis = Color(hex: "#1A1816")
    static let panel = Color(hex: "#23201D")
    static let recess = Color(hex: "#12100E")
    static let edge = Color(hex: "#3A352F")
    static let ink = Color(hex: "#E8E2D5")
    static let muted = Color(hex: "#9C9488")
    static let amber = Color(hex: "#F5A623")
    static let connected = Color(hex: "#58CF94")
    static let alarm = Color(hex: "#FF706C")
    static let topLight = Color(hex: "#C9AC87").opacity(0.28)

    static let silk = Font.system(size: 10, weight: .semibold, design: .monospaced)
    static let body = Font.system(size: 12)
}

struct ScopeChassis: ViewModifier {
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        content
            .foregroundStyle(ScopePalette.ink)
            .tint(ScopePalette.amber)
            .preferredColorScheme(.dark)
            .padding(14)
            .background {
                shape.fill(
                    LinearGradient(colors: [ScopePalette.panel, ScopePalette.chassis],
                                   startPoint: .top, endPoint: .bottom)
                )
            }
            .background(ScopePalette.chassis)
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
                            context.fill(screw, with: .color(ScopePalette.recess))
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
    var tint = ScopePalette.amber
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        let travel: CGFloat = configuration.isPressed ? 2 : (active ? 1 : 0)
        let face = active ? [Color(hex: "#493B2C"), Color(hex: "#30271E")] :
            [Color(hex: "#413A33"), Color(hex: "#2B2723")]
        configuration.label
            .font(ScopePalette.silk)
            .foregroundStyle(active ? tint : ScopePalette.ink)
            .padding(.horizontal, 9)
            .frame(minHeight: 25)
            .background {
                shape.fill(LinearGradient(colors: face, startPoint: .top, endPoint: .bottom))
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [ScopePalette.topLight, .clear],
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
                shape.fill(ScopePalette.recess).padding(.top, 2)
            }
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.50)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: configuration.isPressed)
    }
}

struct ScopeKeyBank<Option: Hashable, KeyLabel: View>: View {
    let options: [Option]
    let selection: Option
    let onSelect: (Option) -> Void
    @ViewBuilder let label: (Option) -> KeyLabel

    var body: some View {
        HStack(spacing: 5) {
            ForEach(options, id: \.self) { option in
                Button { onSelect(option) } label: {
                    label(option).frame(maxWidth: .infinity)
                }
                .buttonStyle(ScopeKeyStyle(active: option == selection))
                .accessibilityAddTraits(option == selection ? .isSelected : [])
            }
        }
        .padding(4)
        .scopeWell(cornerRadius: 7)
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

                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(ScopePalette.recess)
                        .overlay(Capsule().strokeBorder(ScopePalette.edge))
                    Capsule()
                        .fill(LinearGradient(colors: [Color(hex: "#8E7C66"), Color(hex: "#4B4137")],
                                             startPoint: .top, endPoint: .bottom))
                        .overlay(Capsule().strokeBorder(ScopePalette.topLight))
                        .shadow(color: .black.opacity(0.8), radius: 1, y: 1)
                        .frame(width: 17, height: 12)
                        .overlay {
                            Circle()
                                .fill(configuration.isOn ? ScopePalette.amber : ScopePalette.recess)
                                .frame(width: 5, height: 5)
                        }
                        .padding(3)
                }
                .frame(width: 37, height: 18)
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
                    .foregroundStyle(ScopePalette.amber)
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
                        .fill(ScopePalette.recess)
                        .overlay(Capsule().strokeBorder(ScopePalette.edge))
                        .frame(width: width, height: 4)
                        .offset(x: inset, y: 4)
                    Capsule()
                        .fill(ScopePalette.amber.opacity(0.72))
                        .frame(width: position, height: 2)
                        .offset(x: inset, y: 4)
                    let thumb = RoundedRectangle(cornerRadius: 4)
                    thumb
                        .fill(LinearGradient(colors: [Color(hex: "#927F67"), Color(hex: "#5C4F41")],
                                             startPoint: .top, endPoint: .bottom))
                        .overlay { thumb.strokeBorder(ScopePalette.topLight) }
                        .overlay { Capsule().fill(ScopePalette.ink.opacity(0.8)).frame(width: 1, height: 8) }
                        .shadow(color: .black.opacity(0.8), radius: 1, y: 2)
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
            .scopeWell(cornerRadius: 5)
    }

    func scopeWell(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        return background(ScopePalette.recess, in: shape)
            .overlay { shape.strokeBorder(ScopePalette.edge).allowsHitTesting(false) }
    }
}
