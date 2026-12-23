import Foundation

nonisolated struct GateCheckResult: Equatable, Sendable {
    let passed: Bool
    let reason: String
    let changedUIFiles: [String]
}

nonisolated struct BuildCheckResult: Equatable, Sendable {
    let passed: Bool
    let command: String
    let exitCode: Int32
    let summary: String
    let outputTail: String
}

nonisolated enum DeliveryGateEngine {
    static func isQARole(_ role: String) -> Bool {
        let lower = role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "qa" || lower.hasPrefix("qa ") || lower.hasSuffix(" qa") || lower.contains("质量")
    }

    static func isEngineerRole(_ role: String) -> Bool {
        guard !isQARole(role) else { return false }
        let lower = role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("engineer") || lower.contains("developer") || lower.contains("开发") || lower.contains("工程")
    }

    static func implementerIDs(in members: [Member]) -> Set<String> {
        Set(members.filter { $0.kind == .agent && isEngineerRole($0.role) }.map(\.id))
    }

    static func isSignOffText(_ body: String) -> Bool {
        body.components(separatedBy: .newlines).contains { line in
            let cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "*`# "))
                .uppercased()
            return cleaned == "SIGN-OFF" || cleaned.hasPrefix("SIGN-OFF ") || cleaned.hasPrefix("SIGN-OFF:")
                || cleaned.hasPrefix("SIGN-OFF：")
        }
    }

    static func evaluateQASignOff(
        diff: WorkspaceDiffSnapshot,
        messages: [ChatMessage],
        qaAgentID: String,
        implementerIDs: Set<String>? = nil
    ) -> GateCheckResult {
        let uiPaths = diff.uiFiles.map(\.path)
        guard !uiPaths.isEmpty else {
            return GateCheckResult(passed: true, reason: "无 UI 文件改动，无需强制截图证据。", changedUIFiles: [])
        }
        // Require real image evidence posted by QA AFTER the latest implementation message.
        let scopedImplementers = (implementerIDs?.isEmpty == false) ? implementerIDs : nil
        let latestImplID = messages.filter { msg in
            if let scopedImplementers {
                return scopedImplementers.contains(msg.authorID)
            }
            return msg.authorID != qaAgentID && msg.authorID != ChatDatabase.localHumanID
        }.map(\.id).max() ?? 0
        let hasValidScreenshot = messages.contains { msg in
            msg.authorID == qaAgentID && msg.id > latestImplID && msg.attachments.contains { att in
                att.mimeType.hasPrefix("image/") && FileManager.default.fileExists(atPath: att.localPath)
            }
        }
        if hasValidScreenshot {
            return GateCheckResult(passed: true, reason: "已核验真实运行截图证据。", changedUIFiles: uiPaths)
        }
        let sample = uiPaths.prefix(5).joined(separator: ", ")
        let extra = uiPaths.count > 5 ? " 等共 \(uiPaths.count) 个" : ""
        return GateCheckResult(
            passed: false,
            reason: "硬门禁拦截：本次改动包含 UI 文件（\(sample)\(extra)），但自上次开发提交后本 Thread 尚无真实运行截图附件。请先实际启动应用/模拟器/浏览器验证核心交互与运行日志，使用 chat_reply_thread(..., imagePaths: [...]) 附带真实截图后再发布 SIGN-OFF。",
            changedUIFiles: uiPaths
        )
    }

    static func scanDiffRedFlags(
        directory: String,
        files: [ChangedFileDiff],
        baseBranch: String? = nil,
        resolvedDiffRef: String? = nil
    ) async -> [String] {
        var flags: [String] = []
        let tracked = files.filter { $0.status != .deleted && $0.status != .untracked }
        let byPath = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })

        func checkLine(path: String, isUI: Bool, lineNum: Int, text: String) {
            if isUI && (text.contains("isDemoMode") || text.localizedCaseInsensitiveContains("demo 体验") || text.contains("DEBUG_")) {
                flags.append("\(path):\(lineNum) 疑似在正式 UI 引入调试/Demo 入口：\(text.trimmingCharacters(in: .whitespaces).prefix(80))")
            }
            if path.hasSuffix(".swift") && text.contains("ForEach(") && text.contains("UUID()") {
                flags.append("\(path):\(lineNum) ForEach 使用临时 UUID() 可能导致滚动重置/视图重建")
            }
            if !path.lowercased().contains("test") && text.contains("fatalError(") {
                flags.append("\(path):\(lineNum) 新增 fatalError() 可能导致运行崩溃")
            }
        }

        // Scan ALL tracked changes in a single fast git subprocess instead of N×3 per-file git calls.
        if !tracked.isEmpty {
            let ref = (resolvedDiffRef?.isEmpty == false ? resolvedDiffRef! : nil) ?? "HEAD"
            if let res = try? await ShellRunner.run(
                executable: "git",
                arguments: ["-C", directory, "diff", "--no-color", "-U0", ref],
                timeoutSeconds: 15
            ), res.exitCode == 0 {
                var currentPath = ""
                var currentLine = 0
                let hunkRegex = try? NSRegularExpression(pattern: #"^@@ -\d+(?:,\d+)? \+(\d+)"#)
                for line in res.stdout.components(separatedBy: .newlines) {
                    if line.hasPrefix("+++ b/") {
                        currentPath = String(line.dropFirst(6))
                    } else if line.hasPrefix("@@") {
                        if let m = hunkRegex?.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
                            currentLine = Int((line as NSString).substring(with: m.range(at: 1))) ?? 0
                        }
                    } else if line.hasPrefix("+") && !line.hasPrefix("+++") && !currentPath.isEmpty {
                        let isUI = byPath[currentPath]?.isUIFile ?? WorkspaceDiffEngine.isUIFile(currentPath)
                        checkLine(path: currentPath, isUI: isUI, lineNum: currentLine, text: String(line.dropFirst()))
                        currentLine += 1
                        if flags.count >= 12 { return flags }
                    }
                }
            }
        }

        // Scan up to 10 untracked UI files directly from disk without spawning git.
        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        for file in files.filter({ $0.status == .untracked && $0.isUIFile }).prefix(10) {
            let url = dirURL.appendingPathComponent(file.path)
            guard let data = try? Data(contentsOf: url), data.count <= 120_000,
                  let text = String(data: data, encoding: .utf8) else { continue }
            for (idx, line) in text.components(separatedBy: .newlines).enumerated() {
                checkLine(path: file.path, isUI: true, lineNum: idx + 1, text: line)
                if flags.count >= 12 { return flags }
            }
        }
        return flags
    }

    static func runBuildCheck(directory: String, customCommand: String? = nil) async -> BuildCheckResult {
        let trimmed = customCommand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stack = WorkspaceStackDetector.detect(at: directory)
        guard let command = trimmed.isEmpty ? stack.suggestedBuildCommand : trimmed else {
            return BuildCheckResult(
                passed: true, command: "", exitCode: 0,
                summary: "未检测到可自动执行的构建命令（\(stack.displayName)），跳过构建门禁。",
                outputTail: ""
            )
        }
        do {
            let res = try await ShellRunner.run(
                executable: "/bin/zsh",
                arguments: ["-lc", command],
                cwd: URL(fileURLWithPath: directory, isDirectory: true),
                timeoutSeconds: 180
            )
            let combined = [res.stdout, res.stderr]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            let tail = combined.components(separatedBy: .newlines).suffix(40).joined(separator: "\n")
            return BuildCheckResult(
                passed: res.exitCode == 0,
                command: command,
                exitCode: res.exitCode,
                summary: res.exitCode == 0 ? "构建校验通过（\(command)）" : "构建校验失败（exit \(res.exitCode)：\(command)）",
                outputTail: tail
            )
        } catch {
            return BuildCheckResult(
                passed: false, command: command, exitCode: -1,
                summary: "构建命令无法执行：\(error.localizedDescription)",
                outputTail: error.localizedDescription
            )
        }
    }
}
