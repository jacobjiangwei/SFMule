import Foundation
import Yams

nonisolated enum SkillRepositoryContents {
    private static let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isExecutableKey, .fileSizeKey]
    private static let ignoredDirectories: Set<String> = [
        ".git", "node_modules", ".build", "DerivedData", "Pods", "dist", "build", "target", ".venv", "__pycache__", ".next",
    ]

    static func isValidName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 128, name != ".", name != ".." else { return false }
        return name.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9_.-]*/) != nil
    }

    static func discoverLocalSkillDirectories(under root: URL) throws -> [URL] {
        var skillDirs: [URL] = []
        var seenNames = Set<String>()
        try walk(root) { url, _ in
            guard url.lastPathComponent == "SKILL.md" else { return }
            let dir = url.deletingLastPathComponent()
            guard dir.standardizedFileURL.path != root.standardizedFileURL.path else { return }
            let name = dir.lastPathComponent
            guard isValidName(name), seenNames.insert(name.lowercased()).inserted else { return }
            skillDirs.append(dir)
        }
        return skillDirs.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func inspect(root: URL, repository: URL, commit: String) throws -> GitHubSkillInspection {
        var skills: [GitHubSkill] = []
        var rejected: [String] = []
        try walk(root) { url, _ in
            guard url.lastPathComponent == "SKILL.md" else { return }
            let path = String(url.path.dropFirst(root.path.count + 1))
            do { skills.append(try verify(root: root, path: path, repository: repository, commit: commit)) }
            catch let error as StoreError { rejected.append("\(path)：\(error.localizedDescription)") }
        }
        return GitHubSkillInspection(repository: repository, commit: commit,
                                     skills: skills.sorted { ($0.name, $0.path) < ($1.name, $1.path) },
                                     rejected: rejected.sorted())
    }

    static func verify(root: URL, path: String, repository: URL, commit: String) throws -> GitHubSkill {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.last == "SKILL.md", parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw StoreError.invalid("Skill 路径无效")
        }
        var manifest = root
        for part in parts {
            manifest.appendPathComponent(String(part))
            guard try manifest.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw StoreError.invalid("Skill 不支持符号链接")
            }
        }
        let directory = manifest.deletingLastPathComponent()
        let file = try manifest.resourceValues(forKeys: resourceKeys)
        guard file.isRegularFile == true, let size = file.fileSize, size <= 5 * 1024 * 1024,
              let text = String(data: try Data(contentsOf: manifest), encoding: .utf8) else {
            throw StoreError.invalid("SKILL.md 必须是有效的 UTF-8 文本文件（≤ 5 MB）")
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else {
            throw StoreError.invalid("SKILL.md 缺少 YAML frontmatter")
        }
        let metadata: [String: Any]?
        do { metadata = try Yams.load(yaml: lines[1..<end].joined(separator: "\n")) as? [String: Any] }
        catch { throw StoreError.invalid("SKILL.md 的 YAML frontmatter 无效") }
        let fallbackName = parts.count > 1 ? directory.lastPathComponent : ""
        let rawName = ((metadata?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName
        guard isValidName(rawName) else {
            throw StoreError.invalid("name 必须是有效的 Skill 标识")
        }
        let description = (metadata?["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedDescription = description.isEmpty ? rawName : description

        var hasScripts = false
        try walk(directory) { url, values in
            guard values.isSymbolicLink != true, values.isDirectory == true || values.isRegularFile == true else {
                throw StoreError.invalid("Skill 包含符号链接或非普通文件")
            }
            guard url.lastPathComponent != "SKILL.md" || url.path == manifest.path else {
                throw StoreError.invalid("目录包含其他 Skill，请选择各自的 Skill 目录")
            }
            if values.isRegularFile == true && (values.isExecutable == true || url.path.hasPrefix(directory.path + "/scripts/")) {
                hasScripts = true
            }
        }
        return GitHubSkill(repository: repository, commit: commit, path: path, name: rawName,
                           description: resolvedDescription, hasScripts: hasScripts, declaresAllowedTools: metadata?["allowed-tools"] != nil)
    }

    private static func walk(_ root: URL, visit: (URL, URLResourceValues) throws -> Void) throws {
        let fm = FileManager.default
        var directories = [root]
        while let directory = directories.popLast() {
            try Task.checkCancellation()
            for entry in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(resourceKeys)) {
                let values = try entry.resourceValues(forKeys: resourceKeys)
                if values.isDirectory == true, ignoredDirectories.contains(entry.lastPathComponent) { continue }
                // Keep paths relative to the checkout's spelling (macOS may add /private when enumerating).
                let url = directory.appendingPathComponent(entry.lastPathComponent, isDirectory: values.isDirectory == true)
                try visit(url, values)
                if values.isDirectory == true, values.isSymbolicLink != true { directories.append(url) }
            }
        }
    }
}
