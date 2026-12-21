import Foundation

nonisolated struct MentionQuery: Equatable {
    let range: NSRange
    let text: String

    static func atCaret(in text: String, selection: NSRange) -> MentionQuery? {
        guard selection.length == 0, let caret = Range(selection, in: text)?.lowerBound else { return nil }
        let prefix = text[..<caret]
        guard let at = prefix.lastIndex(of: "@") else { return nil }
        if at != text.startIndex {
            let previous = text[text.index(before: at)]
            guard previous.isWhitespace || "([{（【“\"'".contains(previous) else { return nil }
        }
        let query = text[text.index(after: at)..<caret]
        guard query.allSatisfy(isNameCharacter) else { return nil }
        var end = caret
        while end < text.endIndex, isNameCharacter(text[end]) { end = text.index(after: end) }
        return MentionQuery(range: NSRange(at..<end, in: text), text: String(query))
    }

    func candidates(in members: [Member]) -> [Member] {
        let query = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        func folded(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        }
        func rank(_ member: Member) -> Int {
            let username = folded(member.username), name = folded(member.displayName)
            if username == query { return 0 }
            if username.hasPrefix(query) { return 1 }
            if name.split(whereSeparator: \.isWhitespace).contains(where: { $0.hasPrefix(query) }) { return 2 }
            return 3
        }
        return members.enumerated().filter {
            query.isEmpty || folded($0.element.username).contains(query) || folded($0.element.displayName).contains(query)
        }.sorted {
            let a = rank($0.element), b = rank($1.element)
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
    }

    func completion(in source: String, username: String) -> (replacement: String, caret: Int) {
        let end = NSMaxRange(range)
        let nsSource = source as NSString
        let hasSpace = end < nsSource.length && nsSource.substring(with: NSRange(location: end, length: 1)) == " "
        let replacement = "@\(username)" + (hasSpace ? "" : " ")
        return (replacement, range.location + replacement.utf16.count + (hasSpace ? 1 : 0))
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        character == "_" || character == "-" ||
            character.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || CharacterSet.nonBaseCharacters.contains($0) }
    }
}
