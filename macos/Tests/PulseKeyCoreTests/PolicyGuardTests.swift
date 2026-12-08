import Foundation
import XCTest
@testable import PulseKeyCore

/// Static and runtime policy guards replacing prose rules in AGENTS.md.
final class PolicyGuardTests: XCTestCase {
    private func macosSourcesRoot() -> URL {
        // .../macos/Tests/PulseKeyCoreTests/PolicyGuardTests.swift -> .../macos/Sources
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources")
    }

    private func swiftFiles(under root: URL) throws -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            results.append(url)
        }
        return results
    }

    private func stripComments(from source: String) -> String {
        var out: [String] = []
        var inBlockComment = false
        for line in source.components(separatedBy: .newlines) {
            var current = line
            if inBlockComment {
                if let endRange = current.range(of: "*/") {
                    current = String(current[endRange.upperBound...])
                    inBlockComment = false
                } else {
                    out.append("")
                    continue
                }
            }
            while let startRange = current.range(of: "/*") {
                if let endRange = current.range(of: "*/", range: startRange.upperBound..<current.endIndex) {
                    current.removeSubrange(startRange.lowerBound..<endRange.upperBound)
                } else {
                    current = String(current[..<startRange.lowerBound])
                    inBlockComment = true
                    break
                }
            }
            if let lineComment = current.range(of: "//") {
                let prefix = String(current[..<lineComment.lowerBound])
                // Keep URL literals like "https://..." intact.
                if !prefix.hasSuffix(":") {
                    current = prefix
                }
            }
            out.append(current)
        }
        return out.joined(separator: "\n")
    }

    func testSourcesNeverInvokeSIGKILL() throws {
        let files = try swiftFiles(under: macosSourcesRoot())
        XCTAssertFalse(files.isEmpty, "Expected Swift source files under macos/Sources")
        for file in files {
            let code = stripComments(from: try String(contentsOf: file, encoding: .utf8))
            XCTAssertFalse(
                code.contains("SIGKILL"),
                "Policy violation: \(file.lastPathComponent) must never use SIGKILL (soft-freeze uses SIGSTOP/SIGCONT only)"
            )
        }
    }

    func testSourcesNeverUseProxyMITMOrInjectionAPIs() throws {
        let forbiddenTokens = [
            "URLProtocol",
            "DYLD_INSERT_LIBRARIES",
            "CFNetworkCopyProxies",
            "MITMProxy",
        ]
        let files = try swiftFiles(under: macosSourcesRoot())
        for file in files {
            let code = stripComments(from: try String(contentsOf: file, encoding: .utf8))
            for token in forbiddenTokens {
                XCTAssertFalse(
                    code.contains(token),
                    "Policy violation: \(file.lastPathComponent) references forbidden interception/injection token '\(token)'"
                )
            }
        }
    }

    func testCoreDoesNotHardcodeProprietaryRemoteTools() throws {
        let coreRoot = macosSourcesRoot().appendingPathComponent("PulseKeyCore")
        let files = try swiftFiles(under: coreRoot)
        let forbiddenPattern = try NSRegularExpression(
            pattern: #"\b(rdc|remote\s+desktop\s+commander)\b"#,
            options: [.caseInsensitive]
        )
        for file in files {
            let code = stripComments(from: try String(contentsOf: file, encoding: .utf8))
            let range = NSRange(code.startIndex..<code.endIndex, in: code)
            XCTAssertNil(
                forbiddenPattern.firstMatch(in: code, options: [], range: range),
                "Policy violation: \(file.lastPathComponent) must not hardcode proprietary remote tools; use generic/user exclusions"
            )
        }
    }

    func testDefaultEnrolledAgentsIsOptInEmpty() {
        XCTAssertTrue(PulseKeyPreferences.default.enrolledAgents.isEmpty)
    }
}
