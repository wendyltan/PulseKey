import AppKit
import SwiftUI

@MainActor
final class FloatingConsoleWindow: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private weak var store: PulseKeyStore?

    func show(store: PulseKeyStore) {
        if let panel {
            bringToFront(panel)
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 535),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        panel.title = "PULSEKEY LIVE"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = NSColor(ScopePalette.chassis)
        panel.contentMinSize = NSSize(width: 440, height: 500)
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self

        let host = NSHostingView(rootView: FloatingConsoleContent(store: store) { [weak panel] pinned in
            panel?.level = pinned ? .floating : .normal
        })
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        self.store = store
        panel.center()
        bringToFront(panel)
    }

    private func bringToFront(_ panel: NSPanel) {
        NSApp.activate()
        if panel.isMiniaturized { panel.deminiaturize(nil) }
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        store?.setConsoleVisible(false, on: .floatingWindow)
        panel = nil
    }
}

struct FloatingConsoleContent: View {
    let store: PulseKeyStore
    let onPin: (Bool) -> Void
    @State private var pinned = true
    @State private var isVisible = false

    var body: some View {
        VStack(spacing: 8) {
            ScopeHeader(store: store) {
                Button {
                    pinned.toggle()
                    onPin(pinned)
                } label: {
                    Text("PIN")
                }
                .buttonStyle(ScopePushButtonStyle(active: pinned))
                .help("置顶悬浮窗")
                .accessibilityAddTraits(pinned ? .isSelected : [])
            }

            GeometryReader { geometry in
                let traceHeight = max(198, geometry.size.height * 0.55 - 42)
                VStack(spacing: 9) {
                    ScopeDisplay(store: store, isVisible: isVisible, traceHeight: traceHeight)
                        .modifier(ScopeBezel())
                        .layoutPriority(1)
                    ScopeVent(banks: 4)
                        .padding(.horizontal, 7)
                        .layoutPriority(1)
                    LiveConsoleView(store: store, isVisible: isVisible)
                }
            }
        }
        // AppKit paints the backing behind this inset shell and its separate title bar.
        .modifier(ScopeChassis(matchesContainer: false))
        .background {
            PopoverWindowVisibility { visible in
                store.setConsoleVisible(visible, on: .floatingWindow)
                isVisible = visible
            }
        }
    }
}
