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
                authDetail: String(localized: "Install `\(provider.binaryName)` on this Mac first."), checkedAt: now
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

    private func probeAuth(provider: CLIProviderKind, binaryPath: String) async -> (Bool, String) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        switch provider {
        case .copilot:
            let cfgDir = "\(home)/.copilot"
            let hasLocalConfig = FileManager.default.fileExists(atPath: "\(cfgDir)/config.json")
            if let ghPath = ShellRunner.findBinary("gh"),
               let gh = try? await ShellRunner.run(executable: ghPath, arguments: ["auth", "status"], timeoutSeconds: 6),
               gh.exitCode == 0 {
                return (true, String(localized: "Found local GitHub CLI credentials."))
            }
            if hasLocalConfig {
                return (true, String(localized: "Found local Copilot CLI configuration (~/.copilot)."))
            }
            return (false, String(localized: "No credentials found. Use Sign in with CLI to run copilot login."))
        case .claude:
            if let res = try? await ShellRunner.run(executable: binaryPath, arguments: ["auth", "status"], timeoutSeconds: 6),
               res.exitCode == 0 {
                return (true, String(localized: "Found a Claude Code sign-in. Support is coming later."))
            }
            let hasDir = FileManager.default.fileExists(atPath: "\(home)/.claude")
            return (hasDir, hasDir ? String(localized: "Found ~/.claude. Support is coming later.") : String(localized: "Not signed in. Use the button below to run claude auth login in Terminal."))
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
        let script = """
        tell application "Terminal"
            activate
            do script "\(cmd.replacingOccurrences(of: "\"", with: "\\\""))"
        end tell
        """
        _ = try? await ShellRunner.run(executable: "/usr/bin/osascript", arguments: ["-e", script], timeoutSeconds: 10)
    }
}
