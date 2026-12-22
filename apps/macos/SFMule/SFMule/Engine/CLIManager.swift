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
                authDetail: "未检测到 `\(provider.binaryName)`，请先安装（安装命令：\(provider.installCommand)）。",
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

    private func probeAuth(provider: CLIProviderKind, binaryPath: String) async -> (Bool, String) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        switch provider {
        case .copilot:
            let cfgDir = "\(home)/.copilot"
            let hasLocalConfig = FileManager.default.fileExists(atPath: "\(cfgDir)/config.json")
            if let ghPath = ShellRunner.findBinary("gh"),
               let gh = try? await ShellRunner.run(executable: ghPath, arguments: ["auth", "status"], timeoutSeconds: 6),
               gh.exitCode == 0 {
                return (true, "已检测到本机 GitHub 登录凭据")
            }
            if hasLocalConfig {
                return (true, "已检测到 Copilot CLI 本地配置（~/.copilot）")
            }
            return (false, "尚未检测到登录凭据，可点击「启动官方登录」运行 copilot login，或配置 BYOK Provider")
        case .claude:
            if let res = try? await ShellRunner.run(executable: binaryPath, arguments: ["auth", "status"], timeoutSeconds: 6),
               res.exitCode == 0 {
                return (true, "已检测到 Claude Code 登录态")
            }
            let hasConfigFile = FileManager.default.fileExists(atPath: "\(home)/.claude.json")
            let hasDir = FileManager.default.fileExists(atPath: "\(home)/.claude")
            if hasConfigFile || hasDir {
                return (true, "已检测到本地 Claude Code 配置（~/.claude）")
            }
            return (false, "尚未检测到登录凭据，可点击「启动官方登录」运行 claude auth login，或配置自定义 Anthropic 兼容 Provider")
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
