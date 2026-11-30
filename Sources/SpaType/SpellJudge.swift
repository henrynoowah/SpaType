import AppKit
import NaturalLanguage
import SpaTypeCore

/// Scores words with the system spell checker, falling back to language identification.
final class SpellJudge: WordJudging {
    private let checker = NSSpellChecker.shared
    private lazy var available = Set(checker.availableLanguages)

    func plausibility(of word: String, language: String) -> Double {
        if let spellLanguage = spellLanguage(for: language) {
            let miss = checker.checkSpelling(
                of: word, startingAt: 0, language: spellLanguage,
                wrap: false, inSpellDocumentWithTag: 0, wordCount: nil
            )
            if miss.location == NSNotFound { return 1.0 }

            // A near-miss ("teh") is a typo, not a wrong input source — don't flag it as gibberish.
            let range = NSRange(location: 0, length: (word as NSString).length)
            let guesses = checker.guesses(
                forWordRange: range, in: word, language: spellLanguage, inSpellDocumentWithTag: 0
            ) ?? []
            let lower = word.lowercased()
            if guesses.contains(where: { Engine.editDistance($0.lowercased(), lower) <= 1 }) { return 0.45 }
            return 0.1
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(word)
        return recognizer.languageHypotheses(withMaximum: 5)[NLLanguage(rawValue: language)] ?? 0
    }

    /// The checker's top guess when it is clearly the one meant. Measured on macOS 27:
    /// - its first guess can be wrong when several words are one edit away ("helo" → help, "adress" → dress),
    ///   so in that case it is only trusted for a swapped pair ("recieve" → receive, "teh" → the);
    /// - Korean guesses are syllable-level, so several are always one edit away, but the first is the right one
    ///   ("갑지기" → 갑자기, "안녕하세여" → 안녕하세요, "됬다" → 됐다).
    /// `correction()` isn't used: it is the same first guess, and never answers for Korean.
    func correction(of word: String, language: String) -> String? {
        guard let spellLanguage = spellLanguage(for: language) else { return nil }
        let miss = checker.checkSpelling(
            of: word, startingAt: 0, language: spellLanguage,
            wrap: false, inSpellDocumentWithTag: 0, wordCount: nil
        )
        guard miss.location != NSNotFound else { return nil }
        let range = NSRange(location: 0, length: (word as NSString).length)
        let guesses = checker.guesses(
            forWordRange: range, in: word, language: spellLanguage, inSpellDocumentWithTag: 0
        ) ?? []
        let lower = word.lowercased()
        let close = guesses.filter { Engine.editDistance($0.lowercased(), lower, transpositions: true) <= 1 }
        guard let top = guesses.first, close.first == top else { return nil }
        let swapped = Engine.editDistance(top.lowercased(), lower) == 2
        return close.count == 1 || swapped || language == "ko" ? top : nil
    }

    private func spellLanguage(for code: String) -> String? {
        if available.contains(code) { return code }
        return available.sorted().first { $0.hasPrefix(code + "_") }
    }
}
