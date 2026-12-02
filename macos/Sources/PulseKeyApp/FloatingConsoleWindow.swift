import AppKit
import SwiftUI

@MainActor
final class FloatingConsoleWindow: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private weak var store: PulseKeyStore?

    func show(store: PulseKeyStore) {
        if let panel {
            if panel.isMiniaturized { panel.deminiaturize(nil) }
            panel.makeKeyAndOrderFront(nil)
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 400),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        panel.title = "PulseKey Live"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = NSColor(ScopePalette.chassis)
        panel.contentMinSize = NSSize(width: 380, height: 360)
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
    @State private var pinned = false
    @State private var isVisible = false

    var body: some View {
        VStack(spacing: 8) {
            ScopeHeader(store: store) {
                Button {
                    pinned.toggle()
                    onPin(pinned)
                } label: {
                    Label("置顶", systemImage: pinned ? "pin.fill" : "pin")
                }
                .buttonStyle(ScopeKeyStyle(active: pinned))
                .accessibilityAddTraits(pinned ? .isSelected : [])
            }

            GeometryReader { geometry in
                let hasActivity = isVisible && !store.liveConsoleCards.isEmpty
                let consoleReserve = hasActivity ? 116.0 : 30.0
                let traceHeight = geometry.size.height - consoleReserve - 68
                VStack(spacing: 8) {
                    ScopeDisplay(store: store, isVisible: isVisible, minimumTraceHeight: traceHeight)
                    LiveConsoleView(store: store, isVisible: isVisible, limit: .infinity)
                }
            }
        }
        .modifier(ScopeChassis())
        .background {
            PopoverWindowVisibility { visible in
                store.setConsoleVisible(visible, on: .floatingWindow)
                isVisible = visible
            }
        }
    }
}
