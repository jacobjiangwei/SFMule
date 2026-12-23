import AppKit
import Foundation

actor CLIManager {
    func checkAll() async -> [CLIHealthStatus] {
        var results: [CLIHealthStatus] = []
        for provider in CLIProviderKind.allCases {
            results.append(await check(provider))
        }
        return results
    }

    func check(_ provider: CLIProviderKind) async -> CLIHealthStatus {
        let now = Date()
        guard let path = ShellRunner.findBinary(provider.binaryName) else {
            return CLIHealthStatus(
                provider: provider, binaryPath: nil, version: nil,
                isInstalled: false, isAuthenticated: false,
                authDetail: String(localized: "Install `\(provider.binaryName)` on this Mac first (\(provider.installCommand))."),
                checkedAt: now
            )
        }
        let verRes = try? await ShellRunner.run(executable: path, arguments: ["--version"], timeoutSeconds: 8)
        let version = verRes?.stdout
            .split(separator: "\n")
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        let (authed, detail) = await probeAuth(provider: provider, binaryPath: path)
        return CLIHealthStatus(
            provider: provider, binaryPath: path, version: version,
            isInstalled: true, isAuthenticated: authed, authDetail: detail, checkedAt: now
        )
    }

    nonisolated static func installCommand(for provider: CLIProviderKind) -> String {
        provider.installCommand
    }

    nonisolated static func terminalAppleScript(for command: String) -> String {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        tell application "Terminal"
            activate
            do script "\(escaped)"
        end tell
        """
    }

    nonisolated static func parseClaudeAuthStatusJSON(_ stdout: String) -> (loggedIn: Bool, detail: String)? {
        guard let data = stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let loggedIn = json["loggedIn"] as? Bool else {
            return nil
        }
        if loggedIn {
            let method = (json["authMethod"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let method, !method.isEmpty {
                return (true, String(localized: "Signed in to Claude Code (\(method))."))
            }
            return (true, String(localized: "Signed in to Claude Code."))
        }
        return (false, String(localized: "Not signed in. Sign in with CLI to run claude auth login, or configure a custom Anthropic-compatible provider."))
    }

    nonisolated static func hasCopilotLoggedInUser(in configData: Data) -> Bool {
        guard !configData.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: configData) as? [String: Any] else {
            return false
        }
        if let users = json["logged_in_users"] as? [Any], !users.isEmpty { return true }
        if let users = json["logged_in_users"] as? [String: Any], !users.isEmpty { return true }
        if let last = json["last_logged_in_user"] as? [String: Any], !last.isEmpty { return true }
        if let last = json["last_logged_in_user"] as? String, !last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if let tokens = json["copilot_tokens"] as? [String: Any], !tokens.isEmpty { return true }
        return false
    }

    private func probeAuth(provider: CLIProviderKind, binaryPath: String) async -> (Bool, String) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let env = ProcessInfo.processInfo.environment
        switch provider {
        case .copilot:
            for key in ["COPILOT_GITHUB_TOKEN", "GH_TOKEN", "GITHUB_TOKEN"] {
                if let val = env[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty {
                    return (true, String(localized: "Signed in via \(key) environment token."))
                }
            }
            if let kc = try? await ShellRunner.run(executable: "/usr/bin/security", arguments: ["find-generic-password", "-s", "copilot-cli"], timeoutSeconds: 4),
               kc.exitCode == 0 {
                return (true, String(localized: "Signed in via Copilot CLI credentials in Keychain."))
            }
            let configPath = "\(home)/.copilot/config.json"
            if let data = FileManager.default.contents(atPath: configPath),
               Self.hasCopilotLoggedInUser(in: data) {
                return (true, String(localized: "Signed in via local Copilot CLI account."))
            }
            if let ghPath = ShellRunner.findBinary("gh"),
               let gh = try? await ShellRunner.run(executable: ghPath, arguments: ["auth", "status"], timeoutSeconds: 6),
               gh.exitCode == 0 {
                return (true, String(localized: "Signed in via GitHub CLI credentials."))
            }
            return (false, String(localized: "No credentials found. Sign in with CLI to run copilot login, or configure a BYOK provider."))
        case .claude:
            if let key = env["ANTHROPIC_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                return (true, String(localized: "Signed in via ANTHROPIC_API_KEY environment variable."))
            }
            if let res = try? await ShellRunner.run(executable: binaryPath, arguments: ["auth", "status", "--json"], timeoutSeconds: 6) {
                if let parsed = Self.parseClaudeAuthStatusJSON(res.stdout) {
                    return parsed
                }
                if res.exitCode == 0 {
                    return (true, String(localized: "Signed in to Claude Code."))
                }
            }
            return (false, String(localized: "Not signed in. Sign in with CLI to run claude auth login, or configure a custom Anthropic-compatible provider."))
        }
    }

    func launchOfficialLogin(provider: CLIProviderKind) async {
        let cmd: String
        switch provider {
        case .copilot:
            let bin = ShellRunner.findBinary("copilot") ?? "copilot"
            cmd = "\(bin) login --web-flow"
        case .claude:
            let bin = ShellRunner.findBinary("claude") ?? "claude"
            cmd = "\(bin) auth login"
        }
        await runInTerminal(cmd)
    }

    /// Launches Terminal to run the official install command after explicit user confirmation.
    func launchOfficialInstall(provider: CLIProviderKind) async {
        await runInTerminal(Self.installCommand(for: provider))
    }

    private func runInTerminal(_ command: String) async {
        let script = Self.terminalAppleScript(for: command)
        _ = try? await ShellRunner.run(executable: "/usr/bin/osascript", arguments: ["-e", script], timeoutSeconds: 10)
    }
}
