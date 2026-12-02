import AppKit
import PulseKeyCore
import SwiftUI

struct LiveConsoleView: View {
    let store: PulseKeyStore
    let isVisible: Bool

    var body: some View {
        if !isVisible {
            Color.clear
        } else if store.liveConsoleCards.isEmpty {
            ContentUnavailableView("暂无活动", systemImage: "terminal")
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(store.liveConsoleCards) { card in
                        cardView(card)
                    }
                }
                .padding(2)
            }
        }
    }

    private func cardView(_ card: LiveConsoleCard) -> some View {
        Button {
            store.triggerFocusJump(agentID: card.agentID)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(verbatim: card.tag)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(hex: card.color))
                    Text(verbatim: card.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if let startedAt = card.startedAt {
                        Text(startedAt, style: .timer)
                            .font(.system(size: 10, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                ForEach(card.operations) { operation in
                    HStack(spacing: 7) {
                        Circle()
                            .fill(statusColor(operation.status))
                            .frame(width: 5, height: 5)
                            .accessibilityLabel(statusLabel(operation.status))
                        Text(verbatim: operation.summary)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                    }
                    .help(operation.summary)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("切换到对应应用")
    }

    private func statusColor(_ status: LiveConsoleOperation.Status) -> Color {
        switch status {
        case .running: .cyan
        case .completed: .green
        case .failed: .red
        case .waiting: .orange
        case .unknown: .secondary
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
struct WindowVisibility: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Observer {
        Observer()
    }

    func updateNSView(_ view: Observer, context: Context) {
        view.onChange = onChange
        view.scheduleCheck()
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
            DispatchQueue.main.async { clearVisibility?(false) }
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
