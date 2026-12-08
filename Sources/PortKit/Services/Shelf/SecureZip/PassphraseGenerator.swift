// SPDX-License-Identifier: GPL-3.0-or-later
// Mac Island original code (MIS). Not derived from Vorssaint.

import Foundation

/// Source of 32-bit random values. Injectable so tests can force the rejection-sampling path.
protocol RandomSource {
    mutating func nextUInt32() -> UInt32
}

/// Draws from `SecRandomCopyBytes`. Never falls back to a weaker generator: a failure stops the process.
struct SystemRandomSource: RandomSource {
    mutating func nextUInt32() -> UInt32 {
        var value: UInt32 = 0
        let status = withUnsafeMutableBytes(of: &value) { SecRandomCopyBytes(kSecRandomDefault, 4, $0.baseAddress!) }
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return value
    }
}

/// "tulipe-carton-mardi-bleu-ferme-orage-7": `wordCount` words from the list, then one digit, joined by hyphens.
struct PassphraseGenerator {
    let words: [String]
    let wordCount: Int

    init(words: [String] = FrenchWordList.words, wordCount: Int = 6) {
        self.words = words
        self.wordCount = wordCount
    }

    func generate<R: RandomSource>(using random: inout R) -> String {
        precondition(!words.isEmpty, "empty word list")
        var parts = (0..<wordCount).map { _ in words[Self.uniform(below: words.count, using: &random)] }
        parts.append(String(Self.uniform(below: 10, using: &random)))
        return parts.joined(separator: "-")
    }

    func generate() -> String {
        var random = SystemRandomSource()
        return generate(using: &random)
    }

    /// Uniform value in 0..<bound without modulo bias: values from the biased tail are redrawn.
    static func uniform<R: RandomSource>(below bound: Int, using random: inout R) -> Int {
        precondition(bound > 0 && bound <= Int(UInt32.max), "bound out of range")
        let range = UInt64(1) << 32
        let limit = range - range % UInt64(bound)  // largest multiple of bound that fits in 2^32
        while true {
            let value = UInt64(random.nextUInt32())
            if value < limit { return Int(value % UInt64(bound)) }
        }
    }
}
