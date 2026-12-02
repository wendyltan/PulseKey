import Foundation

public enum PresetRuleID: String, Codable, CaseIterable, Identifiable, Sendable {
    case destructiveDelete = "destructive_delete"
    case forcePush = "force_push"
    case sensitiveCredentials = "sensitive_credentials"
    case remoteScriptExec = "remote_script_exec"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .destructiveDelete: return "破坏性删除 (rm -rf / diskutil)"
        case .forcePush: return "强制覆盖历史 (git push -f / reset)"
        case .sensitiveCredentials: return "敏感凭据访问 (.ssh / .aws / keychain)"
        case .remoteScriptExec: return "外链脚本管道 (curl | sh)"
        }
    }

    public var patterns: [String] {
        switch self {
        case .destructiveDelete:
            return [
                #"(?:^|[;&|\s])(?:sudo\s+)?rm\s+(?:-[A-Za-z]*[rR][A-Za-z]*f|-[A-Za-z]*f[A-Za-z]*[rR]|--recursive\s+--force|--force\s+--recursive)\b"#,
                #"(?:^|[;&|\s])(?:sudo\s+)?(?:mkfs(?:\.[a-z0-9]+)?|newfs_[a-z0-9]+)\b"#,
                #"(?:^|[;&|\s])(?:sudo\s+)?dd\b[^\n]*\bof=/dev/"#,
                #"(?:^|[;&|\s])(?:sudo\s+)?diskutil\s+(?:eraseDisk|eraseVolume|partitionDisk|zeroDisk)\b"#,
                #"(?:^|[;&|\s])(?:sudo\s+)?srm\b"#
            ]
        case .forcePush:
            return [
                #"(?:^|[;&|\s])git\s+push\b[^\n]*(?:\s-f\b|\s--force\b|\s--force-with-lease\b|\+[^\s]+)"#,
                #"(?:^|[;&|\s])git\s+reset\s+--hard\b"#,
                #"(?:^|[;&|\s])git\s+clean\s+-[A-Za-z]*f[A-Za-z]*d"#
            ]
        case .sensitiveCredentials:
            return [
                #"(?:~|/Users/[^/\s]+|/root)/\.ssh/(?:id_rsa|id_ed25519|id_ecdsa|authorized_keys|config)\b"#,
                #"(?:~|/Users/[^/\s]+|/root)/\.aws/credentials\b"#,
                #"(?:^|[;&|\s])security\s+find-(?:generic|internet)-password\b"#,
                #"(?:^|[;&|\s])(?:cat|less|head|tail|pbcopy|scp|curl)\b[^\n]*(?:/etc/shadow|\.env(?:\.local|\.production)?\b|\.netrc\b)"#
            ]
        case .remoteScriptExec:
            return [
                #"\b(?:curl|wget)\b[^\n|]*\|\s*(?:sudo\s+)?(?:sh|bash|zsh|fish|python3?|perl|ruby)\b"#,
                #"\beval\s+["']?\$\(\s*(?:curl|wget)\b"#
            ]
        }
    }
}

public struct CustomRegexRule: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var pattern: String
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        pattern: String,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.isEnabled = isEnabled
    }
}

public struct RuleMatch: Equatable, Sendable {
    public let ruleID: String
    public let ruleName: String
    public let matchedPattern: String
    public let isCustom: Bool

    public init(ruleID: String, ruleName: String, matchedPattern: String, isCustom: Bool) {
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.matchedPattern = matchedPattern
        self.isCustom = isCustom
    }
}

public struct HighRiskRuleEngine: Sendable {
    public let enabledPresets: Set<PresetRuleID>
    public let customRules: [CustomRegexRule]

    public init(
        enabledPresets: Set<PresetRuleID> = Set(PresetRuleID.allCases),
        customRules: [CustomRegexRule] = []
    ) {
        self.enabledPresets = enabledPresets
        self.customRules = customRules
    }

    public static func validateRegex(_ pattern: String) -> Error? {
        guard !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return NSError(
                domain: "PulseKey.HighRiskRuleEngine",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Pattern cannot be empty"]
            )
        }
        do {
            _ = try NSRegularExpression(pattern: pattern, options: [])
            return nil
        } catch {
            return error
        }
    }

    public func evaluate(command: String) -> RuleMatch? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)

        for preset in PresetRuleID.allCases where enabledPresets.contains(preset) {
            for pattern in preset.patterns {
                if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                   regex.firstMatch(in: trimmed, options: [], range: fullRange) != nil {
                    return RuleMatch(
                        ruleID: preset.rawValue,
                        ruleName: preset.displayName,
                        matchedPattern: pattern,
                        isCustom: false
                    )
                }
            }
        }

        for custom in customRules where custom.isEnabled {
            let pattern = custom.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pattern.isEmpty,
                  let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            if regex.firstMatch(in: trimmed, options: [], range: fullRange) != nil {
                let slug = Self.slugify(custom.name)
                return RuleMatch(
                    ruleID: slug.isEmpty ? "custom_\(custom.id.uuidString.prefix(8))" : slug,
                    ruleName: custom.name,
                    matchedPattern: pattern,
                    isCustom: true
                )
            }
        }

        return nil
    }

    private static func slugify(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let lowered = name.lowercased().replacingOccurrences(of: " ", with: "_")
        let filtered = lowered.unicodeScalars.filter { allowed.contains($0) }
        return String(String.UnicodeScalarView(filtered).prefix(24))
    }
}
