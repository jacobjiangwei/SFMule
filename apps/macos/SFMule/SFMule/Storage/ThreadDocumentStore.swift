import Foundation

nonisolated struct ThreadProjection: Sendable {
    let url: URL
    let markdown: String
    let lineRanges: [Int64: (start: Int, end: Int)]
    let compactTOC: String
}

nonisolated enum ThreadDocumentStore {
    static func render(
        root: ChatMessage,
        replies: [ChatMessage],
        members: [Member]
    ) -> (markdown: String, lineRanges: [Int64: (start: Int, end: Int)], compactTOC: String) {
        let byID = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0) })
        let all = [root] + replies
        let subject = firstNonEmptyLine(root.body, maxChars: 120)
        var seenAuthors = Set<String>()
        let participants = all.compactMap { msg -> String? in
            guard seenAuthors.insert(msg.authorID).inserted else { return nil }
            return byID[msg.authorID].map { "@\($0.username)" } ?? msg.authorID
        }
        let updatedISO = SQLValue.iso(all.last?.createdAt ?? root.createdAt)

        // Build per-message rendered blocks first so we can compute exact 1-based line ranges.
        let blocks: [(msg: ChatMessage, lines: [String])] = all.map { msg in
            let author = byID[msg.authorID].map { "@\($0.username) (\($0.displayName))" } ?? msg.authorID
            var section: [String] = [
                "## [#\(msg.id)] \(author) · \(SQLValue.iso(msg.createdAt))",
            ]
            if !msg.attachments.isEmpty {
                let attDesc = msg.attachments.map { "\($0.name) (`\($0.localPath)`)" }.joined(separator: ", ")
                section.append("Attachments: \(attDesc)")
            }
            section.append("")
            section.append(contentsOf: msg.body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n"))
            section.append("")
            return (msg, section)
        }

        // Fixed header layout: 6 meta lines + 2 TOC header lines + all.count TOC rows + 2 separator lines.
        let headerLineCount = 6 + 2 + all.count + 2
        var cursor = headerLineCount + 1
        var ranges: [Int64: (start: Int, end: Int)] = [:]
        var tocRows: [String] = []
        var compactLines: [String] = []

        for entry in blocks {
            let start = cursor
            let end = cursor + max(0, entry.lines.count - 1)
            ranges[entry.msg.id] = (start, end)
            cursor = end + 1

            let handle = byID[entry.msg.authorID].map { "@\($0.username)" } ?? entry.msg.authorID
            let preview = firstNonEmptyLine(entry.msg.body, maxChars: 72).replacingOccurrences(of: "|", with: "/")
            let attMark = entry.msg.attachments.isEmpty ? "" : " [+\(entry.msg.attachments.count)图]"
            tocRows.append("| #\(entry.msg.id) | \(handle) | L\(start)-L\(end) | \(preview)\(attMark) |")
            compactLines.append("- #\(entry.msg.id) \(handle) [L\(start)-L\(end)]: \(preview)\(attMark)")
        }

        var lines: [String] = [
            "# Thread #\(root.id): \(subject)",
            "",
            "- Participants: \(participants.joined(separator: ", "))",
            "- Messages: \(all.count) | Updated: \(updatedISO)",
            "",
            "## Index",
            "| Message | Author | Lines | Preview |",
            "| :--- | :--- | :--- | :--- |",
        ]
        lines.append(contentsOf: tocRows)
        lines.append("")
        lines.append("---")
        for entry in blocks { lines.append(contentsOf: entry.lines) }

        let compact = compactLines.suffix(15).joined(separator: "\n")
        return (lines.joined(separator: "\n"), ranges, compact)
    }

    static func write(
        paths: WorkspacePaths,
        workspaceID: String,
        root: ChatMessage,
        replies: [ChatMessage],
        members: [Member]
    ) throws -> ThreadProjection {
        let dir = paths.threadsDir(workspaceID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = paths.threadMarkdownURL(workspaceID, threadID: root.id)
        let rendered = render(root: root, replies: replies, members: members)
        try rendered.markdown.write(to: url, atomically: true, encoding: .utf8)
        return ThreadProjection(url: url, markdown: rendered.markdown, lineRanges: rendered.lineRanges, compactTOC: rendered.compactTOC)
    }

    private static func firstNonEmptyLine(_ body: String, maxChars: Int) -> String {
        let line = body.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
        return line.count > maxChars ? String(line.prefix(maxChars)) + "…" : line
    }
}
