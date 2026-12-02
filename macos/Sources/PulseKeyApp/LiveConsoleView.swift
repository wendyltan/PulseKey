import AppKit
import PulseKeyCore
import SwiftUI

struct LiveConsoleView: View {
    let store: PulseKeyStore
    let isVisible: Bool
    var limit: CGFloat = 180

    var body: some View {
        if isVisible && !store.liveConsoleCards.isEmpty {
            ScopeScroll(limit: limit) {
                VStack(spacing: 1) {
                    ForEach(store.liveConsoleCards) { card in
                        cardView(card)
                    }
                }
            }
        } else {
            Label("暂无活动", systemImage: "terminal")
                .font(ScopePalette.body)
                .foregroundStyle(ScopePalette.muted)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        }
    }

    private func cardView(_ card: LiveConsoleCard) -> some View {
        Button {
            store.triggerFocusJump(agentID: card.agentID)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(verbatim: card.tag)
                        .font(ScopePalette.silk)
                        .foregroundStyle(Color(hex: card.color))
                    Text(verbatim: card.title)
                        .font(ScopePalette.body.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let startedAt = card.startedAt {
                        Text(startedAt, style: .timer)
                            .font(ScopePalette.silk)
                            .foregroundStyle(ScopePalette.muted)
                    }
                    Image(systemName: "arrow.up.right")
                        .font(ScopePalette.silk)
                        .foregroundStyle(ScopePalette.phosphor)
                        .accessibilityHidden(true)
                }

                ForEach(card.operations) { operation in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusColor(operation.status))
                            .frame(width: 4, height: 4)
                            .accessibilityLabel(statusLabel(operation.status))
                        Text(verbatim: operation.summary)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(ScopePalette.muted)
                            .lineLimit(1)
                    }
                    .help(operation.summary)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ScopePalette.panel)
            .overlay(alignment: .leading) {
                Rectangle().fill(Color(hex: card.color).opacity(0.55)).frame(width: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("切换到对应应用")
    }

    private func statusColor(_ status: LiveConsoleOperation.Status) -> Color {
        switch status {
        case .running, .completed: ScopePalette.phosphor
        case .failed: ScopePalette.alarm
        case .waiting: ScopePalette.amber
        case .unknown: ScopePalette.muted
        }
    }

    private func statusLabel(_ status: LiveConsoleOperation.Status) -> String {
        switch status {
        case .running: "运行中"
        case .completed: "已完成"
        case .failed: "失败"
        case .waiting: "等待中"
        case .unknown: "未知状态"
        }
    }
}

// MenuBarExtra may keep its SwiftUI content mounted after the window closes.
struct PopoverWindowVisibility: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Observer {
        Observer()
    }

    func updateNSView(_ view: Observer, context: Context) {
        let needsInitialCheck = view.onChange == nil
        view.onChange = onChange
        if needsInitialCheck { view.scheduleCheck() }
    }

    static func dismantleNSView(_ view: Observer, coordinator: Void) {
        view.stopObserving()
    }

    final class Observer: NSView {
        var onChange: ((Bool) -> Void)?
        private var lastVisible = false
        private var checkScheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window {
                for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                             NSWindow.didDeminiaturizeNotification] {
                    center.addObserver(self, selector: #selector(windowChanged(_:)), name: name, object: window)
                }
                center.addObserver(self, selector: #selector(windowClosing(_:)), name: NSWindow.willCloseNotification,
                                   object: window)
            }
            scheduleCheck()
        }

        func stopObserving() {
            NotificationCenter.default.removeObserver(self)
            let clearVisibility = lastVisible ? onChange : nil
            onChange = nil
            lastVisible = false
            if let clearVisibility {
                DispatchQueue.main.async { clearVisibility(false) }
            }
        }

        func scheduleCheck() {
            guard !checkScheduled else { return }
            checkScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                checkScheduled = false
                checkVisibility()
            }
        }

        @objc private func windowChanged(_ notification: Notification) {
            checkVisibility()
        }

        private func checkVisibility() {
            report(window?.isVisible == true && window?.isMiniaturized == false &&
                   window?.occlusionState.contains(.visible) == true)
        }

        @objc private func windowClosing(_ notification: Notification) {
            report(false)
        }

        private func report(_ visible: Bool) {
            guard lastVisible != visible else { return }
            lastVisible = visible
            onChange?(visible)
        }
    }
}
