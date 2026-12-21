import Foundation

nonisolated enum MarkdownColumnAlignment: Equatable, Sendable {
    case leading, center, trailing
}

nonisolated struct MarkdownListItem: Equatable, Sendable {
    let indent: Int
    let marker: String
    let checked: Bool?
    let text: String
}

nonisolated enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case list(ordered: Bool, items: [MarkdownListItem])
    case blockquote(String)
    case thematicBreak
    case table(headers: [String], alignments: [MarkdownColumnAlignment], rows: [[String]])
    case code(language: String, source: String)
    case mermaid(String)
}

nonisolated enum MarkdownParser {
    static func parse(_ input: String) -> [MarkdownBlock] {
        let lines = input.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { i += 1; continue }

            if let fence = parseFenceOpen(trimmed) {
                var body: [String] = []
                i += 1
                while i < lines.count {
                    let closeTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    if closeTrim.hasPrefix(String(repeating: fence.char, count: fence.count)),
                       closeTrim.allSatisfy({ $0 == fence.char }) { i += 1; break }
                    body.append(lines[i]); i += 1
                }
                let src = body.joined(separator: "\n")
                blocks.append(fence.lang.lowercased() == "mermaid" ? .mermaid(src) : .code(language: fence.lang, source: src))
                continue
            }

            if isThematicBreak(trimmed) { blocks.append(.thematicBreak); i += 1; continue }

            if let heading = parseHeading(trimmed) {
                blocks.append(.heading(level: heading.level, text: heading.text)); i += 1; continue
            }

            if trimmed.hasPrefix(">") {
                var quoted: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    var content = String(t.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quoted.append(content); i += 1
                }
                blocks.append(.blockquote(quoted.joined(separator: "\n")))
                continue
            }

            if i + 1 < lines.count, let alignments = parseTableSeparator(lines[i + 1]), line.contains("|") {
                let headers = splitTableRow(line)
                if !headers.isEmpty {
                    i += 2
                    var rows: [[String]] = []
                    while i < lines.count {
                        let rTrim = lines[i].trimmingCharacters(in: .whitespaces)
                        if rTrim.isEmpty || !rTrim.contains("|") || parseFenceOpen(rTrim) != nil { break }
                        rows.append(splitTableRow(lines[i]))
                        i += 1
                    }
                    blocks.append(.table(headers: headers, alignments: alignments, rows: rows))
                    continue
                }
            }

            if let firstItem = parseListItem(line) {
                var items = [firstItem.item]
                let ordered = firstItem.ordered
                i += 1
                while i < lines.count {
                    let cur = lines[i]
                    let curTrim = cur.trimmingCharacters(in: .whitespaces)
                    if curTrim.isEmpty { break }
                    if let next = parseListItem(cur) {
                        items.append(next.item); i += 1
                    } else if cur.hasPrefix("  ") || cur.hasPrefix("\t"), let last = items.popLast() {
                        items.append(MarkdownListItem(indent: last.indent, marker: last.marker,
                                                      checked: last.checked, text: last.text + "\n" + curTrim))
                        i += 1
                    } else { break }
                }
                blocks.append(.list(ordered: ordered, items: items))
                continue
            }

            var para: [String] = [line]
            i += 1
            while i < lines.count {
                let next = lines[i]
                let nt = next.trimmingCharacters(in: .whitespaces)
                if nt.isEmpty || parseFenceOpen(nt) != nil || isThematicBreak(nt) || parseHeading(nt) != nil
                    || nt.hasPrefix(">") || parseListItem(next) != nil
                    || (i + 1 < lines.count && next.contains("|") && parseTableSeparator(lines[i + 1]) != nil) {
                    break
                }
                para.append(next); i += 1
            }
            blocks.append(.paragraph(para.joined(separator: "\n")))
        }
        return blocks
    }

    static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") { s.removeLast() }
        var cells: [String] = []
        var cur = ""
        var inCode = false
        var escaped = false
        for ch in s {
            if escaped { cur.append(ch); escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if ch == "`" { inCode.toggle(); cur.append(ch); continue }
            if ch == "|" && !inCode {
                cells.append(normalizeCell(cur)); cur = ""
            } else {
                cur.append(ch)
            }
        }
        cells.append(normalizeCell(cur))
        return cells
    }

    private static func normalizeCell(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
    }

    private static func parseTableSeparator(_ line: String) -> [MarkdownColumnAlignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") || trimmed.contains("-") else { return nil }
        let parts = splitTableRow(trimmed)
        guard parts.count >= 2 || trimmed.contains("|") else { return nil }
        var aligns: [MarkdownColumnAlignment] = []
        for raw in parts {
            let p = raw.trimmingCharacters(in: .whitespaces)
            guard p.count >= 1, p.range(of: #"^:?-+:?$"#, options: .regularExpression) != nil else { return nil }
            let left = p.hasPrefix(":"), right = p.hasSuffix(":")
            aligns.append(left && right ? .center : (right ? .trailing : .leading))
        }
        return aligns.isEmpty ? nil : aligns
    }

    private static func parseFenceOpen(_ trimmed: String) -> (char: Character, count: Int, lang: String)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let rest = String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces)
        if first == "`" && rest.contains("`") { return nil }
        let lang = rest.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        return (first, count, lang)
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        let hashes = trimmed.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes), trimmed.count > hashes else { return nil }
        let after = trimmed.dropFirst(hashes)
        guard after.first == " " || after.first == "\t" else { return nil }
        let title = after.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"\s+#+$"#, with: "", options: .regularExpression)
        return title.isEmpty ? nil : (hashes, title)
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { !$0.isWhitespace }
        guard compact.count >= 3, let c = compact.first, c == "-" || c == "*" || c == "_" else { return false }
        return compact.allSatisfy { $0 == c }
    }

    private static func parseListItem(_ line: String) -> (ordered: Bool, item: MarkdownListItem)? {
        let spaces = line.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
        let rest = String(line.drop(while: { $0 == " " || $0 == "\t" }))
        let indent = spaces / 2
        if rest.count >= 2, let first = rest.first, (first == "-" || first == "*" || first == "+"),
           rest.dropFirst().first == " " {
            let body = String(rest.dropFirst(2))
            if body.hasPrefix("[ ] ") {
                return (false, MarkdownListItem(indent: indent, marker: "•", checked: false, text: String(body.dropFirst(4))))
            }
            if body.hasPrefix("[x] ") || body.hasPrefix("[X] ") {
                return (false, MarkdownListItem(indent: indent, marker: "•", checked: true, text: String(body.dropFirst(4))))
            }
            return (false, MarkdownListItem(indent: indent, marker: "•", checked: nil, text: body))
        }
        if let match = rest.range(of: #"^(\d{1,3})[.)]\s+"#, options: .regularExpression) {
            let prefix = String(rest[match]).trimmingCharacters(in: .whitespaces)
            return (true, MarkdownListItem(indent: indent, marker: prefix, checked: nil, text: String(rest[match.upperBound...])))
        }
        return nil
    }
}
