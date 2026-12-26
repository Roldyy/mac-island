import Foundation

/// The entries of the island's search with their words folded once, and the ranking. Pure: no view, no defaults.
public struct IslandSearchIndex: Sendable {
    private struct Indexed: Sendable {
        let entry: IslandSearchEntry
        let phrase: String
        let title: [String]
        let keywords: [String]
    }

    private let indexed: [Indexed]
    public var entries: [IslandSearchEntry] { indexed.map(\.entry) }

    public init(entries: [IslandSearchEntry]) {
        indexed = entries.map { entry in
            let title = IslandSearchWords.tokens(entry.title)
            let keywords = Set((entry.keywords + [entry.subtitle]).flatMap(IslandSearchWords.tokens)).subtracting(title)
            return Indexed(entry: entry, phrase: title.joined(separator: " "), title: title, keywords: Array(keywords))
        }
    }

    /// Best results first, equal ones in catalog order. An empty query finds nothing: the view shows its suggestions.
    public func search(_ query: String, limit: Int = 30) -> [IslandSearchEntry] {
        let all = IslandSearchWords.tokens(query)
        let meaningful = all.filter { !IslandSearchWords.stop.contains($0) }
        let words = meaningful.isEmpty ? all : meaningful
        guard !words.isEmpty else { return [] }
        // "raccourci" alone is a real question; next to another word it only dresses it.
        let hard = words.filter { !IslandSearchWords.soft.contains($0) }
        let required = hard.isEmpty ? words : hard
        let optional = hard.isEmpty ? [] : words.filter { IslandSearchWords.soft.contains($0) }
        let wantsSwitch = words.contains { IslandSearchWords.switchWords.contains($0) }
        let wantsShortcut = words.contains { IslandSearchWords.shortcutWords.contains($0) }

        let scored = indexed.map { (item: $0, match: Self.match($0, required: required, optional: optional)) }
        // Every word first. Only when nothing holds them all is the bar lowered to more than half of the words.
        let complete = scored.filter { $0.match.found == required.count }
        let kept = complete.isEmpty ? scored.filter { $0.match.found * 2 > required.count } : complete
        return kept.enumerated()
            .map { offset, hit -> (score: Int, offset: Int, entry: IslandSearchEntry) in
                let shortcut = wantsShortcut && hit.item.entry.shortcut != nil ? 60 : 0
                let score = hit.match.score + Self.phraseBonus(hit.item.phrase, words: required) + Self.bias(hit.item.entry.kind)
                    + shortcut + (wantsSwitch && hit.item.entry.kind == .toggle ? 80 : 0)
                return (score, offset, hit.item.entry)
            }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.offset < $1.offset }
            .prefix(limit).map(\.entry)
    }

    // MARK: - Scoring

    private static func match(_ item: Indexed, required: [String], optional: [String]) -> (found: Int, score: Int) {
        var found = 0, score = 0
        for word in required {
            let value = wordScore(word, item)
            if value > 0 { found += 1; score += value }
        }
        for word in optional { score += wordScore(word, item) / 2 }
        return (found, score)
    }

    private static func wordScore(_ word: String, _ item: Indexed) -> Int {
        let direct = max(best(word, in: item.title, exact: 100, prefix: 80, infix: 45, typo: 35),
                         best(word, in: item.keywords, exact: 55, prefix: 42, infix: 20, typo: 15))
        guard direct < 60, let same = IslandSearchWords.synonyms[word] else { return direct }
        if !same.isDisjoint(with: item.title) { return max(direct, 60) }
        return same.isDisjoint(with: item.keywords) ? direct : max(direct, 38)
    }

    private static func best(_ word: String, in candidates: [String], exact: Int, prefix: Int, infix: Int, typo: Int) -> Int {
        var value = 0
        for candidate in candidates {
            if candidate == word { return exact }
            if candidate.hasPrefix(word) { value = max(value, prefix) }
            else if value < infix, word.count >= 3, candidate.contains(word) { value = infix }
            else if value < typo, isTypo(word, of: candidate) { value = typo }
        }
        return value
    }

    /// The title read in the order typed counts more than scattered words.
    private static func phraseBonus(_ title: String, words: [String]) -> Int {
        let phrase = words.joined(separator: " ")
        if title == phrase { return 120 }
        return title.hasPrefix(phrase) ? 50 : 0
    }

    /// Doing the thing beats reading its settings, which beats one option of them; a switch comes last unless asked for.
    private static func bias(_ kind: IslandSearchEntry.Kind) -> Int {
        switch kind {
        case .command: 20
        case .shortcut: 12
        case .page: 10
        case .setting: 0
        case .toggle: -15
        }
    }

    /// One slip (missing, extra, wrong or swapped letter) from 4 letters on, two from 8.
    static func isTypo(_ word: String, of candidate: String) -> Bool {
        let a = Array(word), b = Array(candidate)
        guard a.count >= 4, b.count >= 4 else { return false }
        let allowed = a.count >= 8 ? 2 : 1
        guard abs(a.count - b.count) <= allowed else { return false }
        var beforeLast = [Int](), last = Array(0...b.count)
        for i in 1...a.count {
            var row = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...b.count {
                row[j] = min(last[j] + 1, row[j - 1] + 1, last[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { row[j] = min(row[j], beforeLast[j - 2] + 1) }
            }
            beforeLast = last
            last = row
        }
        return last[b.count] <= allowed
    }
}
