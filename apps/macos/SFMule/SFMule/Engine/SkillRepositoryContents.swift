import Foundation
import Yams

nonisolated enum SkillRepositoryContents {
    private static let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isExecutableKey, .fileSizeKey]

    static func isValidName(_ name: String) -> Bool {
        name.utf8.count <= 64 && name.wholeMatch(of: /[a-z0-9]+(?:-[a-z0-9]+)*/) != nil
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
        guard file.isRegularFile == true, let size = file.fileSize, size <= 128 * 1024,
              let text = String(data: try Data(contentsOf: manifest), encoding: .utf8) else {
            throw StoreError.invalid("SKILL.md 必须是小于等于 128 KB 的 UTF-8 文件")
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else {
            throw StoreError.invalid("SKILL.md 缺少 YAML frontmatter")
        }
        let metadata: [String: Any]?
        do { metadata = try Yams.load(yaml: lines[1..<end].joined(separator: "\n")) as? [String: Any] }
        catch { throw StoreError.invalid("SKILL.md 的 YAML frontmatter 无效") }
        guard let name = metadata?["name"] as? String, isValidName(name) else {
            throw StoreError.invalid("name 必须是 1–64 字符的小写 Skill 标识")
        }
        guard parts.count == 1 || name == directory.lastPathComponent else {
            throw StoreError.invalid("name 必须与 Skill 目录名一致")
        }
        guard let description = metadata?["description"] as? String,
              !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              description.count <= 1024 else { throw StoreError.invalid("description 必须是 1–1024 字符的文本") }

        var bytes = 0
        var files = 0
        var hasScripts = false
        try walk(directory) { url, values in
            guard values.isSymbolicLink != true, values.isDirectory == true || values.isRegularFile == true else {
                throw StoreError.invalid("Skill 包含符号链接或非普通文件")
            }
            guard url.lastPathComponent != "SKILL.md" || url.path == manifest.path else {
                throw StoreError.invalid("目录包含其他 Skill，请选择各自的 Skill 目录")
            }
            files += 1
            if values.isRegularFile == true { bytes += values.fileSize ?? 0 }
            guard bytes <= 20 * 1024 * 1024, files <= 2_000 else {
                throw StoreError.invalid("Skill 超过 20 MB 或 2,000 项的安装限制")
            }
            if values.isRegularFile == true && (values.isExecutable == true || url.path.hasPrefix(directory.path + "/scripts/")) {
                hasScripts = true
            }
        }
        return GitHubSkill(repository: repository, commit: commit, path: path, name: name,
                           description: description, hasScripts: hasScripts, declaresAllowedTools: metadata?["allowed-tools"] != nil)
    }

    private static func walk(_ root: URL, visit: (URL, URLResourceValues) throws -> Void) throws {
        let fm = FileManager.default
        var directories = [root]
        while let directory = directories.popLast() {
            try Task.checkCancellation()
            for entry in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(resourceKeys)) {
                let values = try entry.resourceValues(forKeys: resourceKeys)
                // Keep paths relative to the checkout's spelling (macOS may add /private when enumerating).
                let url = directory.appendingPathComponent(entry.lastPathComponent, isDirectory: values.isDirectory == true)
                try visit(url, values)
                if values.isDirectory == true, values.isSymbolicLink != true { directories.append(url) }
            }
        }
    }
}
