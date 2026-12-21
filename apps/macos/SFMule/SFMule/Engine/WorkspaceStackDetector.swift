import Foundation

nonisolated enum WorkspaceStackKind: String, Codable, Sendable {
    case appleXcode
    case swiftPackage
    case webNode
    case go
    case rust
    case python
    case unknown
}

nonisolated struct WorkspaceStackProfile: Equatable, Sendable {
    let kind: WorkspaceStackKind
    let displayName: String
    let projectFile: String?
    let suggestedBuildCommand: String?
    let suggestedTestCommand: String?
    let recommendedSkills: [String]

    var summaryLine: String {
        if let cmd = suggestedBuildCommand {
            return "\(displayName)（推荐构建检查：`\(cmd)`）"
        }
        return displayName
    }
}

nonisolated enum WorkspaceStackDetector {
    static func detect(at directory: String) -> WorkspaceStackProfile {
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let fm = FileManager.default
        let candidates = candidateDirectories(root: root, fm: fm)

        // 1. Apple Xcode (.xcworkspace / .xcodeproj)
        for dir in candidates {
            let items = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            if let xcproj = items.sorted().first(where: { $0.hasSuffix(".xcodeproj") }) {
                let rel = relativePath(base: root, target: dir.appendingPathComponent(xcproj))
                let scheme = String(xcproj.dropLast(".xcodeproj".count))
                return WorkspaceStackProfile(
                    kind: .appleXcode,
                    displayName: "Apple Xcode (\(scheme))",
                    projectFile: rel,
                    suggestedBuildCommand: "xcodebuild -project '\(rel)' -list",
                    suggestedTestCommand: nil,
                    recommendedSkills: ["stack-apple-verify"]
                )
            }
            if let xcws = items.sorted().first(where: { $0.hasSuffix(".xcworkspace") && !$0.hasPrefix("project.") }) {
                let rel = relativePath(base: root, target: dir.appendingPathComponent(xcws))
                let name = String(xcws.dropLast(".xcworkspace".count))
                return WorkspaceStackProfile(
                    kind: .appleXcode,
                    displayName: "Apple Xcode Workspace (\(name))",
                    projectFile: rel,
                    suggestedBuildCommand: "xcodebuild -workspace '\(rel)' -list",
                    suggestedTestCommand: nil,
                    recommendedSkills: ["stack-apple-verify"]
                )
            }
        }

        // 2. Swift Package
        if fm.fileExists(atPath: root.appendingPathComponent("Package.swift").path) {
            return WorkspaceStackProfile(
                kind: .swiftPackage,
                displayName: "Swift Package",
                projectFile: "Package.swift",
                suggestedBuildCommand: "swift build",
                suggestedTestCommand: "swift test",
                recommendedSkills: ["stack-apple-verify"]
            )
        }

        // 3. Web / Node.js
        let pkgURL = root.appendingPathComponent("package.json")
        if let data = try? Data(contentsOf: pkgURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let scripts = json["scripts"] as? [String: String] ?? [:]
            let buildCmd = scripts["typecheck"] != nil ? "npm run typecheck"
                : (scripts["build"] != nil ? "npm run build" : nil)
            let testCmd = scripts["test"] != nil ? "npm test" : nil
            return WorkspaceStackProfile(
                kind: .webNode,
                displayName: "Node / Web",
                projectFile: "package.json",
                suggestedBuildCommand: buildCmd,
                suggestedTestCommand: testCmd,
                recommendedSkills: ["stack-web-verify"]
            )
        }

        // 4. Go / Rust / Python
        if fm.fileExists(atPath: root.appendingPathComponent("go.mod").path) {
            return WorkspaceStackProfile(kind: .go, displayName: "Go", projectFile: "go.mod",
                                         suggestedBuildCommand: "go build ./...", suggestedTestCommand: "go test ./...", recommendedSkills: [])
        }
        if fm.fileExists(atPath: root.appendingPathComponent("Cargo.toml").path) {
            return WorkspaceStackProfile(kind: .rust, displayName: "Rust", projectFile: "Cargo.toml",
                                         suggestedBuildCommand: "cargo check", suggestedTestCommand: "cargo test", recommendedSkills: [])
        }
        if fm.fileExists(atPath: root.appendingPathComponent("pyproject.toml").path) {
            return WorkspaceStackProfile(kind: .python, displayName: "Python", projectFile: "pyproject.toml",
                                         suggestedBuildCommand: "python3 -m compileall -q .", suggestedTestCommand: "pytest", recommendedSkills: [])
        }
        return WorkspaceStackProfile(kind: .unknown, displayName: "通用目录", projectFile: nil,
                                     suggestedBuildCommand: nil, suggestedTestCommand: nil, recommendedSkills: [])
    }

    private static func candidateDirectories(root: URL, fm: FileManager) -> [URL] {
        var dirs = [root]
        let skip: Set<String> = [".git", "node_modules", ".build", "DerivedData", "Pods", ".venv", "dist", "build"]
        let children = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard !skip.contains(child.lastPathComponent),
                  (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            dirs.append(child)
        }
        return dirs
    }

    private static func relativePath(base: URL, target: URL) -> String {
        let b = base.standardizedFileURL.path
        let t = target.standardizedFileURL.path
        return t.hasPrefix(b + "/") ? String(t.dropFirst(b.count + 1)) : target.lastPathComponent
    }
}
