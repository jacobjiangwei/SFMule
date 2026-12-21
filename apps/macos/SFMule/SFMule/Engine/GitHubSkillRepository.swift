import Foundation

nonisolated struct GitHubSkill: Identifiable, Hashable, Sendable {
    let repository: URL
    let commit: String
    let path: String
    let name: String
    let description: String
    let hasScripts: Bool
    let declaresAllowedTools: Bool
    var id: String { "\(repository.absoluteString)#\(commit):\(path)" }
}

nonisolated struct GitHubSkillInspection: Sendable {
    let repository: URL
    let commit: String
    let skills: [GitHubSkill]
    let rejected: [String]
}

actor GitHubSkillRepository {
    nonisolated static func repositoryURL(_ address: String) throws -> URL {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let error = StoreError.invalid("请输入完整的公开 GitHub 仓库地址：https://github.com/owner/repo")
        guard let parts = URLComponents(string: value), parts.scheme?.lowercased() == "https",
              parts.host?.lowercased() == "github.com", parts.port == nil,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { throw error }
        let path = parts.percentEncodedPath.split(separator: "/")
        guard path.count == 2, path[0].wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9-]*/) != nil else { throw error }
        var repo = String(path[1])
        if repo.hasSuffix(".git") { repo.removeLast(4) }
        guard repo.wholeMatch(of: /[a-zA-Z0-9_.-]+/) != nil, repo != ".", repo != "..",
              parts.percentEncodedPath == "/\(path[0])/\(path[1])" || parts.percentEncodedPath == "/\(path[0])/\(path[1])/" else {
            throw error
        }
        guard let url = URL(string: "https://github.com/\(path[0])/\(repo)") else { throw error }
        return url
    }

    func inspect(_ address: String) async throws -> GitHubSkillInspection {
        let url = try Self.repositoryURL(address)
        return try await withCheckout(url, revision: nil) { root, commit in
            try SkillRepositoryContents.inspect(root: root, repository: url, commit: commit)
        }
    }

    func withCheckout<T: Sendable>(
        _ repository: URL, revision: String?,
        _ operation: @Sendable (URL, String) throws -> T
    ) async throws -> T {
        let url = try Self.repositoryURL(repository.absoluteString)
        if let revision, revision.wholeMatch(of: /[0-9a-f]{40}/) == nil {
            throw StoreError.invalid("已验证的 GitHub 提交编号无效")
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sfmule-skill-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let checkout = root.appendingPathComponent("content", isDirectory: true)
        let gitDir = root.appendingPathComponent("repository.git", isDirectory: true)
        try fm.createDirectory(at: checkout, withIntermediateDirectories: false)
        let env = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": root.path,
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_TERMINAL_PROMPT": "0", "GIT_LFS_SKIP_SMUDGE": "1",
        ]
        _ = try await git(["init", "--quiet", "--template=", "--separate-git-dir", gitDir.path], cwd: checkout, env: env)
        _ = try await git(["fetch", "--quiet", "--depth=1", "--no-tags", "--no-recurse-submodules", "--",
                           url.absoluteString + ".git", revision ?? "HEAD"], cwd: checkout, env: env)
        let commit = try await git(["rev-parse", "FETCH_HEAD"], cwd: checkout, env: env)
        guard commit.wholeMatch(of: /[0-9a-f]{40}/) != nil, revision == nil || revision == commit else {
            throw StoreError.invalid("无法确认与预检一致的 GitHub 提交")
        }
        _ = try await git(["checkout", "--quiet", "--detach", commit], cwd: checkout, env: env)
        try fm.removeItem(at: checkout.appendingPathComponent(".git"))
        try Task.checkCancellation()
        return try operation(checkout, commit)
    }

    private func git(_ arguments: [String], cwd: URL, env: [String: String]) async throws -> String {
        try Task.checkCancellation()
        let output = try await ShellRunner.runStreaming(
            executable: "/usr/bin/git", arguments: [
                "-c", "core.hooksPath=/dev/null", "-c", "protocol.allow=never",
                "-c", "protocol.https.allow=always", "-c", "http.followRedirects=false",
            ] + arguments, cwd: cwd, timeoutSeconds: 60, environment: env, onLine: { _ in }
        )
        guard output.exitCode == 0 else {
            let detail = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = detail.isEmpty ? "Git 未返回错误详情（退出码 \(output.exitCode)），请检查网络后重试" : String(detail.prefix(240))
            throw StoreError.invalid("无法读取公开 GitHub 仓库：\(message)")
        }
        return output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
