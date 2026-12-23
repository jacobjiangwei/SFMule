import Foundation

nonisolated enum DiffFileStatus: String, Codable, Sendable {
    case modified = "M"
    case added = "A"
    case deleted = "D"
    case renamed = "R"
    case untracked = "?"
}

nonisolated enum DiffLineKind: Equatable, Sendable {
    case context, added, removed, hunkHeader, meta
}

nonisolated struct DiffLine: Identifiable, Equatable, Sendable {
    let id: Int
    let kind: DiffLineKind
    let oldLine: Int?
    let newLine: Int?
    let text: String
}

nonisolated struct ChangedFileDiff: Identifiable, Equatable, Sendable {
    var id: String { path }
    let path: String
    let status: DiffFileStatus
    let additions: Int
    let deletions: Int
    let isUIFile: Bool
}

nonisolated enum DiffScopeMode: String, Codable, Sendable {
    case prBranch
    case workingTree
    case initialRepo
}

nonisolated struct WorkspaceDiffSnapshot: Equatable, Sendable {
    let directory: String
    let isGitRepository: Bool
    let branch: String
    let baseBranch: String
    let resolvedDiffRef: String?
    let mode: DiffScopeMode
    let files: [ChangedFileDiff]

    var trackedFiles: [ChangedFileDiff] { files.filter { $0.status != .untracked } }
    var untrackedFiles: [ChangedFileDiff] { files.filter { $0.status == .untracked } }
    var totalAdditions: Int { files.reduce(0) { $0 + $1.additions } }
    var totalDeletions: Int { files.reduce(0) { $0 + $1.deletions } }
    var trackedAdditions: Int { trackedFiles.reduce(0) { $0 + $1.additions } }
    var trackedDeletions: Int { trackedFiles.reduce(0) { $0 + $1.deletions } }
    var uiFiles: [ChangedFileDiff] { files.filter(\.isUIFile) }
    var isEmpty: Bool { files.isEmpty }
}

nonisolated enum WorkspaceDiffEngine {
    static func isUIFile(_ path: String) -> Bool {
        let lower = path.lowercased()
        if lower.contains("/tests/") || lower.hasPrefix("tests/")
            || lower.hasSuffix("tests.swift") || lower.hasSuffix("test.swift")
            || lower.hasSuffix(".test.ts") || lower.hasSuffix(".test.tsx") || lower.hasSuffix(".spec.ts") {
            return false
        }
        let uiExts = [".tsx", ".jsx", ".vue", ".svelte", ".css", ".scss", ".html", ".storyboard", ".xib"]
        if uiExts.contains(where: { lower.hasSuffix($0) }) { return true }
        if lower.hasSuffix(".swift") {
            let markers = ["view", "screen", "sheet", "modal", "row", "card", "tab", "overlay",
                           "dashboard", "paywall", "onboarding", "settings", "navigation", "/ui/", "/components/", "/pages/"]
            return markers.contains(where: { lower.contains($0) })
        }
        return false
    }

    private static let ignoredUntrackedSegments: Set<String> = [
        ".DS_Store", "DerivedData", ".build", "node_modules", ".next", "dist", "build", "Pods", "target", ".venv", "__pycache__",
    ]

    private static func isIgnoredUntrackedPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        return parts.contains(where: { ignoredUntrackedSegments.contains($0) })
    }

    static func inspect(directory: String, baseBranch: String? = nil) async -> WorkspaceDiffSnapshot {
        let base = baseBranch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        guard let probe = try? await ShellRunner.run(executable: "git", arguments: ["-C", directory, "rev-parse", "--is-inside-work-tree"], timeoutSeconds: 10),
              probe.exitCode == 0, probe.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
            return WorkspaceDiffSnapshot(directory: directory, isGitRepository: false, branch: "", baseBranch: base, resolvedDiffRef: nil, mode: .workingTree, files: [])
        }
        let branch = (try? await ShellRunner.run(executable: "git", arguments: ["-C", directory, "rev-parse", "--abbrev-ref", "HEAD"], timeoutSeconds: 10))?
            .stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let diffRef = await resolveDiffBase(directory: directory, currentBranch: branch, baseBranch: base)
        let mode: DiffScopeMode = if diffRef == nil {
            .initialRepo
        } else if !base.isEmpty && base != branch && diffRef != "HEAD" {
            .prBranch
        } else {
            .workingTree
        }
        var statusMap: [String: DiffFileStatus] = [:]
        var statsMap: [String: (Int, Int)] = [:]

        if let diffRef {
            if let ns = try? await ShellRunner.run(executable: "git", arguments: ["-C", directory, "diff", "--name-status", diffRef], timeoutSeconds: 15), ns.exitCode == 0 {
                for line in ns.stdout.components(separatedBy: .newlines) where !line.isEmpty {
                    let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                    guard cols.count >= 2 else { continue }
                    let code = String(cols[0].prefix(1))
                    let path = cols.last ?? cols[1]
                    statusMap[path] = DiffFileStatus(rawValue: code) ?? .modified
                }
            }
            if let num = try? await ShellRunner.run(executable: "git", arguments: ["-C", directory, "diff", "--numstat", diffRef], timeoutSeconds: 15), num.exitCode == 0 {
                parseNumstat(num.stdout, into: &statsMap)
            }
        }
        var untrackedCounted = 0
        if mode != .initialRepo,
           let st = try? await ShellRunner.run(executable: "git", arguments: ["-C", directory, "status", "--porcelain=v1", "-uall"], timeoutSeconds: 15), st.exitCode == 0 {
            for line in st.stdout.components(separatedBy: .newlines) where line.count >= 4 {
                let code = String(line.prefix(2))
                var path = String(line.dropFirst(3)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if let arrow = path.range(of: " -> ") { path = String(path[arrow.upperBound...]) }
                if code == "??" {
                    guard !isIgnoredUntrackedPath(path) else { continue }
                    statusMap[path] = .untracked
                    if untrackedCounted < 30 {
                        untrackedCounted += 1
                        let full = dirURL.appendingPathComponent(path)
                        statsMap[path] = (countTextLines(at: full), 0)
                    }
                } else if statusMap[path] == nil {
                    let ch = code.trimmingCharacters(in: .whitespaces).first.map(String.init) ?? "M"
                    statusMap[path] = DiffFileStatus(rawValue: ch) ?? .modified
                }
            }
        }
        let files = statusMap.keys.sorted().map { path -> ChangedFileDiff in
            let stat = statsMap[path] ?? (0, 0)
            return ChangedFileDiff(path: path, status: statusMap[path] ?? .modified,
                                   additions: stat.0, deletions: stat.1, isUIFile: isUIFile(path))
        }
        return WorkspaceDiffSnapshot(directory: directory, isGitRepository: true, branch: branch, baseBranch: base, resolvedDiffRef: diffRef, mode: mode, files: files)
    }

    static func fileDiffLines(directory: String, file: ChangedFileDiff, baseBranch: String? = nil, resolvedDiffRef: String? = nil) async -> [DiffLine] {
        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        if file.status == .untracked {
            let url = dirURL.appendingPathComponent(file.path)
            guard let data = try? Data(contentsOf: url), data.count <= 200_000,
                  let text = String(data: data, encoding: .utf8) else {
                return [DiffLine(id: 0, kind: .meta, oldLine: nil, newLine: nil, text: "（二进制文件或超过 200 KB，请在 Finder 中查看）")]
            }
            let rawLines = text.components(separatedBy: .newlines).prefix(1200)
            return rawLines.enumerated().map { idx, line in
                DiffLine(id: idx, kind: .added, oldLine: nil, newLine: idx + 1, text: line)
            }
        }
        let diffRef: String
        if let resolvedDiffRef, !resolvedDiffRef.isEmpty {
            diffRef = resolvedDiffRef
        } else {
            let base = baseBranch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let branch = (try? await ShellRunner.run(executable: "git", arguments: ["-C", directory, "rev-parse", "--abbrev-ref", "HEAD"], timeoutSeconds: 10))?
                .stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            diffRef = await resolveDiffBase(directory: directory, currentBranch: branch, baseBranch: base) ?? "HEAD"
        }
        guard let res = try? await ShellRunner.run(
            executable: "git",
            arguments: ["-C", directory, "diff", "--no-color", "-U3", diffRef, "--", file.path],
            timeoutSeconds: 15
        ), res.exitCode == 0 else {
            return []
        }
        return parseUnifiedDiff(res.stdout)
    }

    static func parseUnifiedDiff(_ raw: String) -> [DiffLine] {
        let hunkRegex = try? NSRegularExpression(pattern: #"^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@"#)
        var out: [DiffLine] = []
        var oldNum = 0, newNum = 0, nextID = 0
        for line in raw.components(separatedBy: .newlines) {
            if line.hasPrefix("diff --git ") || line.hasPrefix("index ") || line.hasPrefix("--- ") || line.hasPrefix("+++ ") { continue }
            if line.hasPrefix("@@") {
                if let m = hunkRegex?.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
                    let ns = line as NSString
                    oldNum = Int(ns.substring(with: m.range(at: 1))) ?? 0
                    newNum = Int(ns.substring(with: m.range(at: 2))) ?? 0
                }
                out.append(DiffLine(id: nextID, kind: .hunkHeader, oldLine: nil, newLine: nil, text: line))
            } else if line.hasPrefix("+") {
                out.append(DiffLine(id: nextID, kind: .added, oldLine: nil, newLine: newNum, text: String(line.dropFirst())))
                newNum += 1
            } else if line.hasPrefix("-") {
                out.append(DiffLine(id: nextID, kind: .removed, oldLine: oldNum, newLine: nil, text: String(line.dropFirst())))
                oldNum += 1
            } else if line.hasPrefix(" ") {
                out.append(DiffLine(id: nextID, kind: .context, oldLine: oldNum, newLine: newNum, text: String(line.dropFirst())))
                oldNum += 1; newNum += 1
            } else if line.hasPrefix("\\") {
                out.append(DiffLine(id: nextID, kind: .meta, oldLine: nil, newLine: nil, text: line))
            } else { continue }
            nextID += 1
            if nextID >= 2500 {
                out.append(DiffLine(id: nextID, kind: .meta, oldLine: nil, newLine: nil, text: "… Diff 超过 2500 行，已截断"))
                break
            }
        }
        return out
    }

    private static func resolveDiffBase(directory: String, currentBranch: String, baseBranch: String) async -> String? {
        if !baseBranch.isEmpty && baseBranch != currentBranch {
            for candidate in ["origin/\(baseBranch)", baseBranch] {
                if let mb = try? await ShellRunner.run(executable: "git", arguments: ["-C", directory, "merge-base", candidate, "HEAD"], timeoutSeconds: 10),
                   mb.exitCode == 0 {
                    let sha = mb.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !sha.isEmpty { return sha }
                }
            }
        }
        if let head = try? await ShellRunner.run(executable: "git", arguments: ["-C", directory, "rev-parse", "--verify", "HEAD"], timeoutSeconds: 10),
           head.exitCode == 0 {
            return "HEAD"
        }
        return nil
    }

    private static func parseNumstat(_ stdout: String, into map: inout [String: (Int, Int)]) {
        for line in stdout.components(separatedBy: .newlines) where !line.isEmpty {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cols.count >= 3 else { continue }
            map[cols[2]] = (Int(cols[0]) ?? 0, Int(cols[1]) ?? 0)
        }
    }

    private static func countTextLines(at url: URL) -> Int {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.intValue, size <= 512_000,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return 0 }
        return text.isEmpty ? 0 : text.components(separatedBy: .newlines).count
    }
}
