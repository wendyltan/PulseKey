import Darwin
import Foundation
import PulseKeyCore

@main
struct PulseKeyGateCLI {
    static func main() {
        Darwin.signal(SIGPIPE, SIG_IGN)
        let args = Array(CommandLine.arguments.dropFirst())
        if args.isEmpty || args.contains("--help") || args.contains("-h") {
            printUsage()
            Foundation.exit(args.isEmpty ? 2 : 0)
        }

        var agentName = ProcessInfo.processInfo.environment["PULSEKEY_AGENT"] ?? "CLI"
        var socketPath = ProcessInfo.processInfo.environment["PULSEKEY_SOCKET"] ?? GateSocketDefaults.defaultSocketPath
        var timeoutMs = 30_000
        var commandArgs: [String] = []
        var shellCommandString: String?

        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            if arg == "--" {
                commandArgs = Array(args[(idx + 1)...])
                break
            } else if arg == "--agent", idx + 1 < args.count {
                agentName = args[idx + 1]
                idx += 2
            } else if arg == "--socket", idx + 1 < args.count {
                socketPath = args[idx + 1]
                idx += 2
            } else if arg == "--timeout", idx + 1 < args.count {
                timeoutMs = Int(args[idx + 1]) ?? 30_000
                idx += 2
            } else if arg == "-c", idx + 1 < args.count {
                shellCommandString = args[idx + 1]
                idx += 2
            } else {
                commandArgs = Array(args[idx...])
                break
            }
        }

        let commandText: String
        if let shellCommandString {
            commandText = shellCommandString
        } else {
            commandText = commandArgs.joined(separator: " ")
        }

        guard !commandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            fputs("pulsekey-gate: missing command to execute\n", stderr)
            Foundation.exit(2)
        }

        let request = GateBridgeRequest(
            agent: agentName,
            command: commandText,
            cwd: FileManager.default.currentDirectoryPath,
            timeoutMs: timeoutMs
        )

        let client = GateSocketClient(socketPath: socketPath)
        do {
            let response = try client.send(request)
            if response.allowsExecution {
                let code = executeCommand(shellString: shellCommandString, args: commandArgs)
                Foundation.exit(code)
            } else {
                fputs("[PulseKey Gate] Blocked (\(response.outcome.rawValue)): \(response.reason)\n", stderr)
                Foundation.exit(77)
            }
        } catch {
            // If PulseKeyApp is not running, evaluate local preferences safely:
            // if gate guard is disabled or command matches no enabled rule, pass through;
            // if command matches a high-risk rule while app/hardware is absent, fail closed.
            let prefs = PreferencesStore().load()
            if !prefs.gateGuardEnabled {
                let code = executeCommand(shellString: shellCommandString, args: commandArgs)
                Foundation.exit(code)
            }
            let engine = HighRiskRuleEngine(
                enabledPresets: prefs.enabledPresetRuleIDs,
                customRules: prefs.customRules
            )
            if let match = engine.evaluate(command: commandText) {
                fputs("[PulseKey Gate] Blocked (app offline, matched '\(match.ruleID)'): \(commandText)\n", stderr)
                Foundation.exit(77)
            }
            let code = executeCommand(shellString: shellCommandString, args: commandArgs)
            Foundation.exit(code)
        }
    }

    private static func executeCommand(shellString: String?, args: [String]) -> Int32 {
        let process = Process()
        if let shellString {
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-c", shellString]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = args
        }
        process.standardInput = FileHandle.standardInput
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError

        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            fputs("pulsekey-gate: failed to execute command: \(error)\n", stderr)
            return 126
        }
    }

    private static func printUsage() {
        let text = """
        Usage:
          pulsekey-gate [--agent <name>] [--socket <path>] [--timeout <ms>] -- <command> [args...]
          pulsekey-gate [--agent <name>] -c "<shell command>"
        """
        print(text)
    }
}
