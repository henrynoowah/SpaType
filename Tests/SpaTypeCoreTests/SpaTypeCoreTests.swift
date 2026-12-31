import XCTest
@testable import SpaTypeCore

final class HangulTests: XCTestCase {
    func testComposesUserExample() {
        XCTAssertEqual(Dubeolsik.compose(ascii: "gksrmffh rkqwkrl qkRuTdmf Eo").text, "한글로 갑자기 바꼈을 때")
    }

    func testFinalMovesToNextSyllable() {
        XCTAssertEqual(Dubeolsik.compose(ascii: "dkssudgktpdy").text, "안녕하세요")
        XCTAssertEqual(Dubeolsik.compose(ascii: "dlfrdj").text, "읽어")   // ㄹ+ㄱ -> ㄺ
        XCTAssertEqual(Dubeolsik.compose(ascii: "dlfrj").text, "일거")    // ㄺ + ㅓ splits
        XCTAssertEqual(Dubeolsik.compose(ascii: "rhkswl").text, "관지")
    }

    func testEnglishLooksLikeBrokenKorean() {
        let hello = Dubeolsik.compose(ascii: "hello")
        XCTAssertEqual(hello.text, "ㅗ디ㅣㅐ")
        XCTAssertGreaterThan(hello.orphanJamoCount, 0)
        XCTAssertLessThan(hello.plausibility, 0.35)
        XCTAssertEqual(Dubeolsik.compose(ascii: "gksrmf").plausibility, 1.0)
    }

    func testChatShorthandIsKorean() {
        for keys in ["zzzz", "zzgg", "bb", "nnn", "dd", "dz", "rt", "ee"] {
            XCTAssertEqual(Dubeolsik.compose(ascii: keys).plausibility, 1.0, Dubeolsik.compose(ascii: keys).text)
        }
        XCTAssertEqual(Dubeolsik.compose(ascii: "whgdkzzz").plausibility, 1.0, "좋아ㅋㅋㅋ")
        XCTAssertLessThan(Dubeolsik.compose(ascii: "test").plausibility, 0.35, "ㅅㄷㄴㅅ: English typed in Korean")
    }
}

final class RomajiTests: XCTestCase {
    func testBasics() {
        XCTAssertEqual(Romaji.convert(ascii: "konnichiha").text, "こんにちは")
        XCTAssertEqual(Romaji.convert(ascii: "arigatou").text, "ありがとう")
        XCTAssertEqual(Romaji.convert(ascii: "kitte").text, "きって")
        XCTAssertEqual(Romaji.convert(ascii: "toukyou").text, "とうきょう")
        XCTAssertEqual(Romaji.convert(ascii: "shinbun").text, "しんぶん")
    }

    func testEnglishIsNotRomaji() {
        XCTAssertEqual(Romaji.convert(ascii: "hello").text, "へっぉ")
        XCTAssertLessThan(Romaji.convert(ascii: "hello").plausibility, 0.8)
        XCTAssertLessThan(Romaji.convert(ascii: "world").plausibility, 0.8)
        XCTAssertEqual(Romaji.convert(ascii: "arigatou").plausibility, 1.0)
    }
}

// MARK: - Engine

private struct FakeLayouts: LayoutRendering {
    /// Minimal ЙЦУКЕН for the keys used in tests.
    static let russian: [Character: Character] = [
        "g": "п", "h": "р", "b": "и", "d": "в", "t": "е", "n": "т", "v": "м", "j": "о", "k": "л", "l": "д",
        "r": "к", "e": "у", "y": "н", "u": "г", "i": "ш", "o": "щ", "p": "з", "a": "ф", "s": "ы", "f": "а",
        "q": "й", "w": "ц", "z": "я", "x": "ч", "c": "с", "m": "ь", ",": "б", ".": "ю", " ": " ",
    ]
    func render(_ strokes: [KeyStroke], in source: SourceDescriptor) -> String {
        let ascii = String(strokes.compactMap { $0.ascii })
        switch source.language {
        case "ru": return String(ascii.lowercased().map { Self.russian[$0] ?? $0 })
        default: return ascii
        }
    }
}

private struct FakeJudge: WordJudging {
    var words: [String: Set<String>] = [
        "en": ["hello", "world", "the", "and", "make", "spa"],
        "ru": ["привет", "мир"],
    ]
    init(extra: Set<String> = []) { words["en"]!.formUnion(extra) }
    /// One letter off a real word ("wkf" ~ "wok"): SpellJudge scores these 0.45.
    let nearMisses: Set<String> = ["wkf", "englush"]
    func plausibility(of word: String, language: String) -> Double {
        if words[language]?.contains(word.lowercased()) == true { return 1.0 }
        return language == "en" && nearMisses.contains(word.lowercased()) ? 0.45 : 0.1
    }
    func correction(of word: String, language: String) -> String? { ["갑지기": "갑자기"][word] }
}

final class EngineTests: XCTestCase {
    let en = SourceDescriptor(id: "abc", language: "en", kind: .layout, displayName: "ABC")
    let ko = SourceDescriptor(id: "ko", language: "ko", kind: .korean2Set, displayName: "2-Set Korean")
    let ja = SourceDescriptor(id: "ja", language: "ja", kind: .japaneseRomaji, displayName: "Hiragana")
    let ru = SourceDescriptor(id: "ru", language: "ru", kind: .layout, displayName: "Russian")

    func testSuggestionForArbitraryStrokes() {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        let s = engine.suggestion(for: KeyStroke.from(ascii: "dkssud wkf"), from: en, target: ko)
        XCTAssertEqual(s.preview, "안녕 잘")
        XCTAssertEqual(s.original, "dkssud wkf")
        XCTAssertEqual(s.deleteCount, 10)
    }

    func testStrokesForTextReadBackFromTheLayout() {
        XCTAssertEqual(KeyStroke.strokes(for: "dltkdgks", in: en, renderer: FakeLayouts()), KeyStroke.from(ascii: "dltkdgks"))
        XCTAssertEqual(KeyStroke.strokes(for: "Hi there", in: en, renderer: FakeLayouts()), KeyStroke.from(ascii: "Hi there"))
        XCTAssertEqual(KeyStroke.strokes(for: "привет", in: ru, renderer: FakeLayouts()), KeyStroke.from(ascii: "ghbdtn"))
        XCTAssertNil(KeyStroke.strokes(for: "이상한", in: en, renderer: FakeLayouts()))
    }

    func testSelectionSuggestion() {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        let keys = { KeyStroke.from(ascii: $0) }

        let s = engine.selectionSuggestion(for: keys("dltkdgks"), from: en, alternatives: [en, ko])
        XCTAssertEqual(s?.target, ko)
        XCTAssertEqual(s?.preview, "이상한")
        XCTAssertEqual(s?.replacement, "이상한")   // typed in full, nothing left composing

        let selected = s!.replacingSelection(replayingKeys: false)
        XCTAssertEqual(selected.deleteCount, 1)   // one delete removes the selection
        XCTAssertTrue(selected.tailReplay.isEmpty)
        XCTAssertTrue(selected.typesText)
        XCTAssertFalse(s!.replacingSelection(replayingKeys: true).typesText)   // 한 already on: replay through the IME

        XCTAssertEqual(engine.selectionSuggestion(for: keys("dhsmf skfTlrk"), from: en, alternatives: [en, ko])?.preview, "오늘 날씨가")
        XCTAssertNil(engine.selectionSuggestion(for: keys("hello world"), from: en, alternatives: [en, ko]))
        XCTAssertNil(engine.selectionSuggestion(for: keys("hello dltkdgks"), from: en, alternatives: [en, ko]))   // half intended
    }

    func typed(_ text: String, spellFix: Bool) -> Engine {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        engine.config.spellFix = spellFix
        for stroke in KeyStroke.from(ascii: text) { engine.type(stroke, current: en, alternatives: [en, ko]) }
        return engine
    }

    func testSpellFixCorrectsFinishedWordsInTheTarget() throws {
        let s = try XCTUnwrap(typed("gksrmffh rkqwlrl ", spellFix: true).currentSuggestion())
        XCTAssertEqual(s.preview, "한글로 갑자기")
        XCTAssertEqual(s.replacement, "한글로 갑자기 ")
        XCTAssertEqual(s.deleteCount, "gksrmffh rkqwlrl ".count, "deletes what's on screen, not the fixed text")
        let off = try XCTUnwrap(typed("gksrmffh rkqwlrl ", spellFix: false).currentSuggestion())
        XCTAssertEqual(off.preview, "한글로 갑지기")
        XCTAssertEqual(s.fixedWordIndices, [1], "갑자기 is shown as fixed")
        XCTAssertEqual(off.fixedWordIndices, [])
    }

    func testSpellFixLeavesTheWordBeingTyped() throws {
        let s = try XCTUnwrap(typed("gksrmffh rkqwlrl", spellFix: true).currentSuggestion(includingCurrentWord: true))
        XCTAssertEqual(s.preview, "한글로 갑지기")
        XCTAssertFalse(s.tailReplay.isEmpty)
    }

    func testEnterFinishesTheWordBeingTyped() throws {
        let engine = typed("gksrmffh rkqwlrl", spellFix: true)
        let s = engine.finishingWord(try XCTUnwrap(engine.currentSuggestion(includingCurrentWord: true)))
        XCTAssertEqual(s.replacement, "한글로 갑자기")
        XCTAssertEqual(s.tailReplay, [], "typed as text: Enter follows, nothing joins the last syllable")
        XCTAssertEqual(s.deleteCount, "gksrmffh rkqwlrl".count)
        let off = typed("gksrmffh rkqwlrl", spellFix: false)
        let unfixed = off.finishingWord(try XCTUnwrap(off.currentSuggestion(includingCurrentWord: true)))
        XCTAssertEqual(unfixed.replacement, "한글로 갑지기", "no spell fix, but still typed in full")
        XCTAssertEqual(unfixed.tailReplay, [])
    }

    func testAIFixOfFinishedWordsSurvivesTypingOn() throws {
        // Asked about "한글로 갑지기 ", answered while "rk" (가, still composing) was typed after it.
        let s = try XCTUnwrap(typed("gksrmffh rkqwlrl rk", spellFix: false).currentSuggestion(includingCurrentWord: true))
        let fixed = try XCTUnwrap(s.replacingPrefix("한글로 갑지기 ", with: "한글로 갑자기 "))
        XCTAssertEqual(fixed.preview, "한글로 갑자기 가")
        XCTAssertEqual(fixed.fixedWordIndices, [1])
        XCTAssertEqual(fixed.replacement, "한글로 갑자기 ")
        XCTAssertEqual(fixed.tailReplay, s.tailReplay)
        XCTAssertEqual(fixed.replay, s.replay)
        XCTAssertEqual(fixed.deleteCount, s.deleteCount)
        XCTAssertNil(s.replacingPrefix("한글로 갑지가 ", with: "x "), "text changed since: the answer no longer applies")
    }

    func testPausedFixAppliesWordByWord() throws {
        // Paused on "갑지기" (mid-word, no space): the model fixed both words.
        let engine = typed("dkssudgktpdu rkqwlrl", spellFix: false)
        let paused = engine.finishingWord(try XCTUnwrap(engine.currentSuggestion(includingCurrentWord: true)))
        XCTAssertEqual(paused.replacement, "안녕하세여 갑지기")
        let fixed = paused.applyingFix(of: "안녕하세여 갑지기", as: "안녕하세요 갑자기")
        XCTAssertEqual(fixed.replacement, "안녕하세요 갑자기")
        XCTAssertEqual(fixed.fixedWordIndices, [0, 1])

        // Then typing went on inside that word: its fix may no longer fit, the earlier word's still does.
        for stroke in KeyStroke.from(ascii: "fk") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        let later = try XCTUnwrap(engine.currentSuggestion(includingCurrentWord: true))
            .applyingFix(of: "안녕하세여 갑지기", as: "안녕하세요 갑자기")
        XCTAssertEqual(later.preview, "안녕하세요 갑지기라")
    }

    func testSpellingOnlyRejectsRewrites() {
        XCTAssertTrue(Engine.isSpellingOnly("안녕하세여 감사합니당", "안녕하세요 감사합니다"))
        XCTAssertFalse(Engine.isSpellingOnly("안녕하세여", "안녕하세요 반가워요"), "added a word")
        XCTAssertFalse(Engine.isSpellingOnly("ㅋㅋ 고마워", "정말 감사합니다"), "rewrote the sentence")
    }

    func testSwappedLettersCountAsOneEdit() {
        XCTAssertEqual(Engine.editDistance("teh", "the"), 2)
        XCTAssertEqual(Engine.editDistance("teh", "the", transpositions: true), 1)
        XCTAssertEqual(Engine.editDistance("helo", "hello", transpositions: true), 1)
    }

    func feed(_ text: String, current: SourceDescriptor, alternatives: [SourceDescriptor]) -> Suggestion? {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        var last: Suggestion?
        for stroke in KeyStroke.from(ascii: text) {
            last = engine.type(stroke, current: current, alternatives: alternatives)
        }
        return last
    }

    func testEnglishToKoreanRunAcrossWords() throws {
        let s = try XCTUnwrap(feed("gksrmffh rkqwkrl qkRuTdmf Eo ", current: en, alternatives: [en, ko]))
        XCTAssertEqual(s.target, ko)
        XCTAssertEqual(s.preview, "한글로 갑자기 바꼈을 때")
        XCTAssertEqual(s.deleteCount, "gksrmffh rkqwkrl qkRuTdmf Eo ".count)
        XCTAssertEqual(s.replay.count, "gksrmffh rkqwkrl qkRuTdmf Eo ".count)
    }

    func testReplacementIsTheExactTextIncludingSpaces() throws {
        let s = try XCTUnwrap(feed("gksrmffh rkqwkrl ", current: en, alternatives: [en, ko]))
        XCTAssertEqual(s.replacement, "한글로 갑자기 ", "typed directly, so the trailing space must be kept")
    }

    func testMidWordKeepsLastSyllableForTheIME() throws {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        for stroke in KeyStroke.from(ascii: "gksrmffh rk") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        let s = try XCTUnwrap(engine.currentSuggestion(includingCurrentWord: true))
        XCTAssertEqual(s.replacement, "한글로 ")
        XCTAssertEqual(s.tailReplay, KeyStroke.from(ascii: "rk"), "가 stays open for a following ㄴ etc.")
    }

    func testDanglingConsonantIsTheTail() throws {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        for stroke in KeyStroke.from(ascii: "gksrmffhr") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        let s = try XCTUnwrap(engine.pauseSuggestion(current: en, alternatives: [en, ko]))
        // The ㄱ becomes 로's final consonant (록), so the whole syllable stays open for the IME:
        // a following vowel then splits it back into 로 + 가, just like typing by hand.
        XCTAssertEqual(s.replacement, "한글")
        XCTAssertEqual(s.tailReplay, KeyStroke.from(ascii: "fhr"))
    }

    func testKoreanToEnglish() throws {
        let s = try XCTUnwrap(feed("hello world ", current: ko, alternatives: [en, ko]))
        XCTAssertEqual(s.target, en)
        XCTAssertEqual(s.preview, "hello world")
        XCTAssertEqual(s.original, "ㅗ디ㅣㅐ 재깅")
        XCTAssertEqual(s.deleteCount, "ㅗ디ㅣㅐ 재깅 ".count)
    }

    func testEnglishToJapanese() throws {
        let s = try XCTUnwrap(feed("arigatou ", current: en, alternatives: [en, ja]))
        XCTAssertEqual(s.target, ja)
        XCTAssertEqual(s.preview, "ありがとう")
        XCTAssertFalse(s.replay.contains { $0.isSpace }, "space would trigger kanji conversion")
    }

    /// English typed with Japanese on: judged mid-word (Space converts), the composing kana deleted one by one.
    func testJapaneseToEnglish() throws {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge(extra: ["name"]))
        func type(_ text: String) { for k in KeyStroke.from(ascii: text) { engine.type(k, current: ja, alternatives: [en, ja]) } }

        type("hello")
        let s = try XCTUnwrap(engine.pauseSuggestion(current: ja, alternatives: [en, ja]))
        XCTAssertEqual(s.target, en)
        XCTAssertEqual(s.original, "へっぉ")
        XCTAssertEqual(s.deleteCount, 3)
        XCTAssertEqual(s.preview, "hello")
        XCTAssertFalse(s.typesText, "replayed after leaving Japanese")
        XCTAssertFalse(AutoConvert.eager.shouldConvert(s), "out of Japanese only with Tab")

        type(" ")   // converts in the IME: nothing carries over
        XCTAssertFalse(engine.hasRun)
        XCTAssertTrue(engine.currentWord.isEmpty)

        type("world")
        XCTAssertEqual(engine.pauseSuggestion(current: ja, alternatives: [en, ja])?.preview, "world")
        engine.backspace()   // takes a whole kana: start over
        XCTAssertTrue(engine.currentWord.isEmpty)

        engine.reset(); type("name")   // なめ reads as Japanese too
        XCTAssertNil(engine.pauseSuggestion(current: ja, alternatives: [en, ja]))
        engine.reset(); type("Hello")   // Shift letters aren't romaji in the IME: the count would be off
        XCTAssertNil(engine.pauseSuggestion(current: ja, alternatives: [en, ja]))
    }

    func testEnglishToRussian() throws {
        let s = try XCTUnwrap(feed("ghbdtn ", current: en, alternatives: [en, ru, ko]))
        XCTAssertEqual(s.target, ru)
        XCTAssertEqual(s.preview, "привет")
    }

    func testLaughInKoreanIsNotEnglish() {
        // "zzzz" is in the English dictionary; ㅋㅋㅋㅋ is still what was meant.
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge(extra: ["zzzz"]))
        var last: Suggestion?
        for stroke in KeyStroke.from(ascii: "zzzz ") { last = engine.type(stroke, current: ko, alternatives: [en, ko]) }
        XCTAssertNil(last)
    }

    func testRealWordsAreLeftAlone() {
        XCTAssertNil(feed("hello and make ", current: en, alternatives: [en, ko, ja]))
    }

    func testCodeIsLeftAlone() {
        XCTAssertNil(feed("gks2rmf ", current: en, alternatives: [en, ko]))
    }

    func testShortWordsBeforeDetectionJoinTheRun() throws {
        let s = try XCTUnwrap(feed("dl rjtdms dkwlr ", current: en, alternatives: [en, ko]))
        XCTAssertEqual(s.preview, "이 것은 아직")
        XCTAssertEqual(s.deleteCount, "dl rjtdms dkwlr ".count)
    }

    func testNearMissWordBeforeDetectionJoinsTheRun() throws {
        // "wkf" looks like an English typo of "wok", but reads as 잘 and the sentence goes on in Korean.
        let s = try XCTUnwrap(feed("wkf ehlrh dlTsk ", current: en, alternatives: [en, ko]))
        XCTAssertEqual(s.preview, "잘 되고 있나")
        XCTAssertEqual(s.deleteCount, "wkf ehlrh dlTsk ".count)
    }

    func testRealEnglishWordStillEndsTheLeadingWords() throws {
        let s = try XCTUnwrap(feed("the ehlrh dlTsk ", current: en, alternatives: [en, ko]))
        XCTAssertEqual(s.preview, "되고 있나")
    }

    func testTypoInsideRunDoesNotDropEarlierWords() throws {
        // "rkqwkrlk" has a stray ㅏ, so it isn't clean Korean — but it isn't English either.
        let text = "gksrmffh rkqwkrlk qkRuTdmf "
        let s = try XCTUnwrap(feed(text, current: en, alternatives: [en, ko]))
        XCTAssertTrue(s.preview.hasPrefix("한글로 "))
        XCTAssertTrue(s.preview.hasSuffix(" 바꼈을"))
        XCTAssertEqual(s.deleteCount, text.count)
    }

    func testBackspaceAfterSpaceReopensWord() throws {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        for stroke in KeyStroke.from(ascii: "gksrmffh rkqwkr ") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        engine.backspace()   // the space
        engine.backspace()   // the stray "r"
        for stroke in KeyStroke.from(ascii: "rl ") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        let s = try XCTUnwrap(engine.currentSuggestion())
        XCTAssertEqual(s.preview, "한글로 갑자기")
        XCTAssertEqual(s.deleteCount, "gksrmffh rkqwkrl ".count)
    }

    func testAcceptMidWordIncludesHalfTypedWord() throws {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        for stroke in KeyStroke.from(ascii: "gksrmffh rkqw") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        XCTAssertTrue(engine.hasRun)
        let s = try XCTUnwrap(engine.currentSuggestion(includingCurrentWord: true))
        XCTAssertEqual(s.preview, "한글로 갑ㅈ")
        XCTAssertEqual(s.deleteCount, "gksrmffh rkqw".count)
    }

    func testCommonSlipIsFixedOnItsOwn() throws {
        let s = try XCTUnwrap(feed("spa ", current: en, alternatives: [en, ko]))
        XCTAssertEqual(s.preview, "넴")
    }

    func testCommonSlipAfterRealWordIsLeftAlone() {
        XCTAssertNil(feed("the spa ", current: en, alternatives: [en, ko]))
    }

    func testPauseSuggestionFixesWordBeforeEnter() throws {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        for stroke in KeyStroke.from(ascii: "spq") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        let s = try XCTUnwrap(engine.pauseSuggestion(current: en, alternatives: [en, ko]))
        XCTAssertEqual(s.preview, "넵")
        XCTAssertEqual(s.deleteCount, 3)
        XCTAssertEqual(s.replay.count, 3, "no trailing space is added")
        XCTAssertTrue(engine.currentWord.count == 3, "pausing must not consume the word")
    }

    func testPauseSuggestionIgnoresRealWords() {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        for stroke in KeyStroke.from(ascii: "hello") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        XCTAssertNil(engine.pauseSuggestion(current: en, alternatives: [en, ko]))
    }

    func testNextLineIsPrimedAfterEnter() throws {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        for stroke in KeyStroke.from(ascii: "gksrmffh ") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        engine.lineBreak()
        XCTAssertTrue(engine.isHot)
        // A short word that wouldn't start a run on its own is caught mid-word on the primed line.
        for stroke in KeyStroke.from(ascii: "dl") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        let s = try XCTUnwrap(engine.pauseSuggestion(current: en, alternatives: [en, ko]))
        XCTAssertEqual(s.preview, "이")
        XCTAssertEqual(s.deleteCount, 2, "only the new line is fixed")
    }

    func testPrimedLineEndsOnRealWord() {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        for stroke in KeyStroke.from(ascii: "gksrmffh ") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        engine.lineBreak()
        for stroke in KeyStroke.from(ascii: "hello ") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        XCTAssertFalse(engine.isHot)
    }

    func testPrimedLineDropsWhenSourceChanges() {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        for stroke in KeyStroke.from(ascii: "gksrmffh ") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        engine.lineBreak()
        for stroke in KeyStroke.from(ascii: "dl") { engine.type(stroke, current: ko, alternatives: [en, ko]) }
        XCTAssertNil(engine.pauseSuggestion(current: ko, alternatives: [en, ko]))
    }

    func testLongWordWithoutSpacesIsJudgedLive() throws {
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        for stroke in KeyStroke.from(ascii: "gksrmffhrkqwkrl") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        XCTAssertTrue(engine.isLongWord)
        let s = try XCTUnwrap(engine.pauseSuggestion(current: en, alternatives: [en, ko]))
        XCTAssertEqual(s.preview, "한글로갑자기")
        XCTAssertEqual(s.deleteCount, "gksrmffhrkqwkrl".count)
    }

    func testLongWordEndingInDanglingConsonantStillMatches() throws {
        // "gksrmffhr" = 한글록 — the ㄱ is waiting to move on to a following vowel.
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge())
        for stroke in KeyStroke.from(ascii: "gksrmffhr") { engine.type(stroke, current: en, alternatives: [en, ko]) }
        let s = try XCTUnwrap(engine.pauseSuggestion(current: en, alternatives: [en, ko]))
        XCTAssertEqual(s.target, ko)
        XCTAssertEqual(s.replay.count, 9, "the dangling key is replayed too")
    }

    func testRunEndsOnCorrectWord() {
        XCTAssertNil(feed("gksrmf hello ", current: en, alternatives: [en, ko]))
    }
    func testAutoConvertThresholdCountsKeysNotSpaces() throws {
        // "gksrmffh rkqwkrl " = 15 keys besides the spaces: one short of 보통 (16), past 강하게 (10).
        let s = try XCTUnwrap(feed("gksrmffh rkqwkrl ", current: en, alternatives: [en, ko]))
        XCTAssertFalse(AutoConvert.normal.shouldConvert(s))
        XCTAssertTrue(AutoConvert.eager.shouldConvert(s))
        XCTAssertFalse(AutoConvert.off.shouldConvert(s))
        let longer = try XCTUnwrap(feed("gksrmffh rkqwkrl dk ", current: en, alternatives: [en, ko]))
        XCTAssertTrue(AutoConvert.normal.shouldConvert(longer))
    }
    func testReleaseVersionOrder() {
        XCTAssertTrue(ReleaseVersion.isNewer("0.1.0-beta.10", than: "0.1.0-beta.3"))
        XCTAssertTrue(ReleaseVersion.isNewer("0.1.0", than: "0.1.0-beta.9"))
        XCTAssertTrue(ReleaseVersion.isNewer("windows-v0.1.0-beta.4", than: "0.1.0-beta.3"))
        XCTAssertTrue(ReleaseVersion.isNewer("0.2.0-beta.1", than: "0.1.9"))
        XCTAssertTrue(ReleaseVersion.isNewer("v0.1.21", than: "0.1.20"))
        XCTAssertFalse(ReleaseVersion.isNewer("0.1.0-beta.3", than: "0.1.0-beta.3"))
        XCTAssertFalse(ReleaseVersion.isNewer("0.1.0-beta.3", than: "0.1.0"))
        XCTAssertFalse(ReleaseVersion.isNewer("0.1.0-alpha.9", than: "0.1.0-beta.1"))
        XCTAssertTrue(ReleaseVersion.isNewer("0.1.0-beta.1.1", than: "0.1.0-beta.1"))
    }
    func testEnglishTypedIn한IsCaught() throws {
        // "소ㅑㄴ ㅑㄴ 두히ㅑ노" — reported from Windows, where it went unnoticed (the IME misreported 영).
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge(extra: ["this", "is", "english"]))
        var last: Suggestion?
        for stroke in KeyStroke.from(ascii: "this is english ") { last = engine.type(stroke, current: ko, alternatives: [en, ko]) ?? last }
        XCTAssertEqual(try XCTUnwrap(last).preview, "this is english")
    }
    func testTypoAtTheEndKeepsTheRun() throws {
        // "소ㅑㄴ ㅑㄴ 두히ㅕ노": the last word is a typo (englush), and 두히ㅕ노 has a stray vowel.
        let engine = Engine(layoutRenderer: FakeLayouts(), judge: FakeJudge(extra: ["this", "is"]))
        var last: Suggestion?
        for stroke in KeyStroke.from(ascii: "this is englush ") { last = engine.type(stroke, current: ko, alternatives: [en, ko]) }
        let s = try XCTUnwrap(last)
        XCTAssertEqual(s.preview, "this is englush")
        XCTAssertEqual(s.deleteCount, "소ㅑㄴ ㅑㄴ 두히ㅕ노 ".count)
    }
}

final class KeyHoldTests: XCTestCase {
    func testKeepsKeysInOrderUntilReleased() {
        var hold = KeyHold<String>()
        XCTAssertFalse(hold.hold("a down", keyCode: 0, isDown: true), "nothing is held before a switch")
        hold.begin()
        XCTAssertFalse(hold.hold("a up", keyCode: 0, isDown: false), "pressed before the switch: let go normally")
        XCTAssertTrue(hold.hold("s down", keyCode: 1, isDown: true))
        XCTAssertTrue(hold.hold("d down", keyCode: 2, isDown: true))
        XCTAssertTrue(hold.hold("s up", keyCode: 1, isDown: false))
        XCTAssertEqual(hold.release(), ["s down", "d down", "s up"])
        XCTAssertFalse(hold.hold("d up", keyCode: 2, isDown: false), "released after the hold: goes straight through")
        XCTAssertEqual(hold.release(), [])
    }

    func testAKeyThatCannotBeKeptPassesThrough() {
        var hold = KeyHold<String>()
        hold.begin()
        XCTAssertFalse(hold.hold(nil, keyCode: 0, isDown: true))
        XCTAssertFalse(hold.hold("up", keyCode: 0, isDown: false))
        XCTAssertEqual(hold.release(), [])
    }
}
