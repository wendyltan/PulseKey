import AppKit
import Darwin
import PulseKeyCore
import SwiftUI

@main
struct PulseKeyMenuBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = PulseKeyStore()
    @State private var floatingConsole = FloatingConsoleWindow()

    var body: some Scene {
        MenuBarExtra {
            PulseKeyPopoverView(store: store) { floatingConsole.show(store: store) }
        } label: {
            Image(systemName: menuBarSymbolName)
                .symbolRenderingMode(.monochrome)
                .accessibilityLabel("PulseKey · \(store.connectionStatus.badgeLabel)")
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarSymbolName: String {
        switch store.connectionStatus {
        case .frozen:
            return "snowflake"
        case .gatePending:
            return "exclamationmark.triangle.fill"
        case .offline:
            return "waveform.path.ecg"
        case .connected:
            switch store.latestPulse.state {
            case .waiting:
                return "bell.badge.waveform.fill"
            case .error:
                return "exclamationmark.triangle.fill"
            case .frozen:
                return "snowflake"
            case .running, .idle:
                return "waveform.path.ecg"
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Darwin.signal(SIGPIPE, SIG_IGN)
        NSApp.setActivationPolicy(.accessory)
    }
}
