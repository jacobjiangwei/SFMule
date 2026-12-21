import Foundation
import SwiftUI

nonisolated enum CodeSyntaxHighlighter {
    private struct Palette {
        static let plain = Color(red: 0.90, green: 0.92, blue: 0.95)
        static let keyword = Color(red: 1.00, green: 0.48, blue: 0.45)
        static let type = Color(red: 0.47, green: 0.75, blue: 1.00)
        static let string = Color(red: 0.65, green: 0.84, blue: 1.00)
        static let number = Color(red: 0.48, green: 0.78, blue: 0.99)
        static let comment = Color(red: 0.54, green: 0.58, blue: 0.64)
        static let attribute = Color(red: 0.82, green: 0.66, blue: 1.00)
        static let added = Color(red: 0.49, green: 0.91, blue: 0.58)
        static let removed = Color(red: 1.00, green: 0.53, blue: 0.50)
    }

    private struct CompiledRegexes {
        static let hashComment = try! NSRegularExpression(pattern: #"#[^\n]*"#)
        static let sqlComment = try! NSRegularExpression(pattern: #"--[^\n]*"#)
        static let cComment = try! NSRegularExpression(pattern: #"//[^\n]*|/\*[\s\S]*?\*/"#)
        static let stringLiteral = try! NSRegularExpression(pattern: #"\"(?:\\.|[^\"\\\n])*\"|'(?:\\.|[^'\\\n])*'"#)
        static let attribute = try! NSRegularExpression(pattern: #"@\w+"#)
        static let number = try! NSRegularExpression(pattern: #"\b\d+(?:\.\d+)?\b"#)
        static let typeName = try! NSRegularExpression(pattern: #"\b[A-Z][A-Za-z0-9_]*\b"#)

        static let keywords: [String: NSRegularExpression] = {
            let map: [String: [String]] = [
                "swift": ["import", "struct", "class", "enum", "actor", "protocol", "extension", "func", "let", "var",
                          "if", "else", "guard", "switch", "case", "default", "for", "while", "repeat", "return", "throw",
                          "throws", "try", "catch", "async", "await", "private", "public", "internal", "fileprivate",
                          "static", "final", "nonisolated", "some", "any", "where", "in", "as", "is", "nil", "true", "false",
                          "self", "Self", "init", "deinit", "defer", "do", "typealias", "mutating", "override", "weak"],
                "ts": ["import", "export", "from", "const", "let", "var", "function", "return", "if", "else", "switch",
                       "case", "default", "for", "while", "class", "interface", "type", "enum", "extends", "implements",
                       "async", "await", "try", "catch", "finally", "throw", "new", "typeof", "keyof", "as", "null",
                       "undefined", "true", "false", "this", "private", "public", "readonly", "void"],
                "py": ["import", "from", "as", "def", "class", "return", "if", "elif", "else", "for", "while", "in",
                       "try", "except", "finally", "raise", "with", "yield", "lambda", "async", "await", "pass", "break",
                       "continue", "and", "or", "not", "is", "None", "True", "False", "self"],
                "go": ["package", "import", "func", "type", "struct", "interface", "var", "const", "if", "else", "for",
                       "range", "switch", "case", "default", "return", "go", "defer", "select", "chan", "map", "nil",
                       "true", "false", "error"],
                "rust": ["use", "mod", "pub", "fn", "struct", "enum", "trait", "impl", "let", "mut", "const", "if", "else",
                         "match", "for", "while", "loop", "in", "return", "async", "await", "where", "self", "Self",
                         "true", "false", "Some", "None", "Ok", "Err"],
                "sh": ["if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "case", "esac", "function",
                       "local", "export", "set", "exit", "return", "echo", "cd", "ls", "git", "swift", "xcodebuild", "npm"],
                "sql": ["SELECT", "FROM", "WHERE", "JOIN", "LEFT", "INNER", "ON", "GROUP", "BY", "ORDER", "LIMIT",
                        "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE", "CREATE", "TABLE", "INDEX", "IF", "NOT",
                        "EXISTS", "AND", "OR", "AS", "NULL", "PRIMARY", "KEY", "DEFAULT", "DISTINCT", "CASE", "WHEN", "END"],
            ]
            var out: [String: NSRegularExpression] = [:]
            for (lang, words) in map {
                let pattern = "\\b(?:" + words.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")\\b"
                let opts: NSRegularExpression.Options = lang == "sql" ? [.caseInsensitive] : []
                if let regex = try? NSRegularExpression(pattern: pattern, options: opts) { out[lang] = regex }
            }
            return out
        }()
    }

    private static let cache = HighlightCache(limit: 1500)

    static func normalizeLanguage(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "typescript", "tsx", "javascript", "js", "jsx", "ts": return "ts"
        case "python", "py": return "py"
        case "golang", "go": return "go"
        case "rs", "rust": return "rust"
        case "bash", "zsh", "shell", "sh": return "sh"
        case "sqlite", "postgres", "mysql", "sql": return "sql"
        case "diff", "patch": return "diff"
        case "json", "jsonc": return "json"
        default: return raw.lowercased()
        }
    }

    static func highlight(_ source: String, language: String) -> AttributedString {
        let lang = normalizeLanguage(language)
        if source.isEmpty || source.utf16.count > 24_000 {
            var plain = AttributedString(source)
            plain.foregroundColor = Palette.plain
            return plain
        }
        let cacheKey = "\(lang)\u{0}\(source)"
        if let hit = cache.get(cacheKey) { return hit }

        let result: AttributedString
        if lang == "diff" {
            result = highlightDiff(source)
        } else {
            var attributed = AttributedString(source)
            attributed.foregroundColor = Palette.plain
            let ns = source as NSString
            let fullRange = NSRange(location: 0, length: ns.length)
            var masked = [Bool](repeating: false, count: ns.length)

            func apply(_ regex: NSRegularExpression, color: Color, lock: Bool = false) {
                for match in regex.matches(in: source, range: fullRange) {
                    let r = match.range
                    guard r.length > 0, r.location >= 0, NSMaxRange(r) <= ns.length else { continue }
                    if !lock && (r.location..<NSMaxRange(r)).contains(where: { masked[$0] }) { continue }
                    if lock && masked[r.location] { continue }
                    if let range = Range(r, in: source), let attrRange = Range(range, in: attributed) {
                        attributed[attrRange].foregroundColor = color
                    }
                    if lock { for i in r.location..<NSMaxRange(r) { masked[i] = true } }
                }
            }

            if lang == "py" || lang == "sh" || lang == "yaml" || lang == "yml" {
                apply(CompiledRegexes.hashComment, color: Palette.comment, lock: true)
            } else if lang == "sql" {
                apply(CompiledRegexes.sqlComment, color: Palette.comment, lock: true)
            } else {
                apply(CompiledRegexes.cComment, color: Palette.comment, lock: true)
            }
            apply(CompiledRegexes.stringLiteral, color: Palette.string, lock: true)
            apply(CompiledRegexes.attribute, color: Palette.attribute)
            apply(CompiledRegexes.number, color: Palette.number)
            if let kw = CompiledRegexes.keywords[lang] { apply(kw, color: Palette.keyword) }
            if lang != "sh" && lang != "json" && lang != "sql" {
                apply(CompiledRegexes.typeName, color: Palette.type)
            }
            result = attributed
        }
        cache.set(cacheKey, value: result)
        return result
    }

    private static func highlightDiff(_ source: String) -> AttributedString {
        var out = AttributedString()
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        for (idx, line) in lines.enumerated() {
            var seg = AttributedString(String(line) + (idx + 1 < lines.count ? "\n" : ""))
            if line.hasPrefix("+") && !line.hasPrefix("+++") { seg.foregroundColor = Palette.added }
            else if line.hasPrefix("-") && !line.hasPrefix("---") { seg.foregroundColor = Palette.removed }
            else if line.hasPrefix("@@") { seg.foregroundColor = Palette.attribute }
            else { seg.foregroundColor = Palette.plain }
            out.append(seg)
        }
        return out
    }
}

private nonisolated final class HighlightCache: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var storage: [String: AttributedString] = [:]

    init(limit: Int) { self.limit = limit }

    func get(_ key: String) -> AttributedString? {
        lock.lock(); defer { lock.unlock() }
        return storage[key]
    }

    func set(_ key: String, value: AttributedString) {
        lock.lock(); defer { lock.unlock() }
        if storage.count >= limit { storage.removeAll(keepingCapacity: true) }
        storage[key] = value
    }
}
