import Foundation

/// Generic system-core protection list + user-editable exclusion policy.
/// Never hardcodes proprietary third-party remote-desktop tools.
public struct ExclusionPolicy: Sendable, Equatable {
    public static let systemProtectedProcessNames: [String] = [
        "launchd",
        "kernel_task",
        "WindowServer",
        "WindowManager",
        "loginwindow",
        "Finder",
        "Dock",
        "SystemUIServer",
        "ControlCenter",
        "CoreServicesUIAgent",
        "sshd",
        "securityd",
        "notifyd",
        "syslogd",
        "diskarbitrationd",
        "opendirectoryd",
        "usbd",
        "PulseKey",
        "PulseKeyApp",
        "pulsekey-gate"
    ]

    public static let systemProtectedBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.loginwindow",
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.WindowManager"
    ]

    public let userExclusions: [UserExclusionEntry]
    public let currentPID: Int32

    public init(
        userExclusions: [UserExclusionEntry] = [],
        currentPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) {
        self.userExclusions = userExclusions
        self.currentPID = currentPID
    }

    public func isSystemProtected(_ sample: ProcessSample) -> Bool {
        if sample.pid == currentPID || sample.pid <= 1 {
            return true
        }
        let lowered = sample.name.lowercased()
        if Self.systemProtectedProcessNames.contains(where: { $0.lowercased() == lowered }) {
            return true
        }
        if let bundle = sample.bundleIdentifier?.lowercased(),
           Self.systemProtectedBundleIDs.contains(bundle) {
            return true
        }
        return false
    }

    public func isUserExcluded(_ sample: ProcessSample) -> Bool {
        userExclusions.contains { entry in
            if let entryBundle = entry.bundleIdentifier, !entryBundle.isEmpty,
               let sampleBundle = sample.bundleIdentifier,
               entryBundle.caseInsensitiveCompare(sampleBundle) == .orderedSame {
                return true
            }
            return entry.processName.caseInsensitiveCompare(sample.name) == .orderedSame
        }
    }

    public func isProtected(_ sample: ProcessSample) -> Bool {
        isSystemProtected(sample) || isUserExcluded(sample)
    }

    public func isProtected(processName: String, bundleIdentifier: String? = nil) -> Bool {
        let synthetic = ProcessSample(
            pid: 999_999,
            pgid: 999_999,
            ppid: 1,
            name: processName,
            bundleIdentifier: bundleIdentifier
        )
        return isProtected(synthetic)
    }
}
