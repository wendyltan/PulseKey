import Foundation

public final class PreferencesStore: Sendable {
    public let fileURL: URL

    public static var defaultFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return appSupport
            .appendingPathComponent("PulseKey", isDirectory: true)
            .appendingPathComponent("preferences.json")
    }

    public init(fileURL: URL = PreferencesStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    public func load() -> PulseKeyPreferences {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(PulseKeyPreferences.self, from: data) else {
            return .default
        }
        return decoded
    }

    @discardableResult
    public func save(_ preferences: PulseKeyPreferences) -> Bool {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(preferences)
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
