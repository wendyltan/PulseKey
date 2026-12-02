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
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 340),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        panel.title = "PulseKey Live"
        panel.contentMinSize = NSSize(width: 320, height: 160)
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: FloatingConsoleContent(store: store) { [weak panel] pinned in
            panel?.level = pinned ? .floating : .normal
        })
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

private struct FloatingConsoleContent: View {
    let store: PulseKeyStore
    let onPin: (Bool) -> Void
    @State private var pinned = false
    @State private var isVisible = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 7) {
            Toggle(isOn: $pinned) {
                Label("置顶", systemImage: pinned ? "pin.fill" : "pin")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .onChange(of: pinned) { _, pinned in onPin(pinned) }

            LiveConsoleView(store: store, isVisible: isVisible)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(10)
        .background(WindowVisibility { visible in
            store.setConsoleVisible(visible, on: .floatingWindow)
            if isVisible != visible { isVisible = visible }
        })
    }
}
