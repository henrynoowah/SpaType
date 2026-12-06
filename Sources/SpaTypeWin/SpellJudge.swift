import SpaTypeCore
import WinSDK

/// Scores English words with the Windows spell checker (spellcheck.h, Windows 8+), like NSSpellChecker on the Mac.
/// spellcheck.h isn't in Swift's WinSDK module, so the few COM calls go through the vtables directly.
/// Korean needs no checker: the engine judges it by how the jamo compose.
final class SpellJudge: WordJudging {
    private var checker: UnsafeMutableRawPointer?
    var isAvailable: Bool { checker != nil }

    private typealias TextCall = @convention(c) (UnsafeMutableRawPointer, UnsafePointer<WCHAR>, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT

    /// Needs COM initialized on this thread, and every call made from it.
    init() {
        var clsid = GUID(Data1: 0x7AB3_6653, Data2: 0x1796, Data3: 0x484B, Data4: (0xBD, 0xFA, 0xE7, 0x4F, 0x1D, 0xB7, 0xC1, 0xDC))  // SpellCheckerFactory
        var iid = GUID(Data1: 0x8E01_8A9D, Data2: 0x2415, Data3: 0x4677, Data4: (0xBF, 0x08, 0x79, 0x4E, 0xA6, 0x1F, 0x94, 0xBB))  // ISpellCheckerFactory
        var factory: UnsafeMutableRawPointer?
        guard CoCreateInstance(&clsid, nil, DWORD(1), &iid, &factory) == 0, let factory else {  // CLSCTX_INPROC_SERVER
            Diagnostics.log("spell checker factory unavailable")
            return
        }
        defer { Self.release(factory) }
        var checker: UnsafeMutableRawPointer?
        if Self.method(factory, 5, TextCall.self)(factory, wide("en-US"), &checker) == 0 {  // CreateSpellChecker
            self.checker = checker
        } else {
            Diagnostics.log("no en-US spell checker")
        }
    }

    func plausibility(of word: String, language: String) -> Double {
        guard language == "en", let misspelled = isMisspelled(word) else { return 0 }
        if !misspelled { return 1 }
        // A near-miss ("helo") is a typo, not a wrong input source — don't flag it as gibberish.
        let lower = word.lowercased()
        return suggestions(for: word).contains { Engine.editDistance($0.lowercased(), lower) <= 1 } ? 0.45 : 0.1
    }

    /// The checker's top suggestion when it is clearly the one meant (same rule as the Mac's `SpellJudge`):
    /// with several words one edit away the first can be wrong ("helo" → help), so then only a swapped pair
    /// ("recieve" → receive) is trusted. English only: Korean is never misspelled to Windows here.
    func correction(of word: String, language: String) -> String? {
        guard language == "en", isMisspelled(word) == true else { return nil }
        let guesses = suggestions(for: word)
        let lower = word.lowercased()
        let close = guesses.filter { Engine.editDistance($0.lowercased(), lower, transpositions: true) <= 1 }
        guard let top = guesses.first, close.first == top else { return nil }
        let swapped = Engine.editDistance(top.lowercased(), lower) == 2
        return close.count == 1 || swapped ? top : nil
    }

    func isMisspelled(_ word: String) -> Bool? {
        guard let checker else { return nil }
        var errors: UnsafeMutableRawPointer?
        guard Self.method(checker, 4, TextCall.self)(checker, wide(word), &errors) == 0, let errors else { return nil }  // Check
        defer { Self.release(errors) }
        typealias Next = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        var error: UnsafeMutableRawPointer?
        let result = Self.method(errors, 3, Next.self)(errors, &error)  // IEnumSpellingError::Next, S_FALSE when empty
        if let error { Self.release(error) }
        return result == 0 && error != nil
    }

    func suggestions(for word: String) -> [String] {
        guard let checker else { return [] }
        var list: UnsafeMutableRawPointer?
        guard Self.method(checker, 5, TextCall.self)(checker, wide(word), &list) >= 0, let list else { return [] }  // Suggest
        defer { Self.release(list) }
        typealias Next = @convention(c) (UnsafeMutableRawPointer, ULONG, UnsafeMutablePointer<UnsafeMutablePointer<WCHAR>?>, UnsafeMutablePointer<ULONG>) -> HRESULT
        var found: [String] = []
        while found.count < 10 {
            var text: UnsafeMutablePointer<WCHAR>?
            var fetched: ULONG = 0
            guard Self.method(list, 3, Next.self)(list, 1, &text, &fetched) == 0, fetched == 1, let text else { break }  // IEnumString::Next
            found.append(String(decodingCString: text, as: UTF16.self))
            CoTaskMemFree(text)
        }
        return found
    }

    private static func method<T>(_ object: UnsafeMutableRawPointer, _ index: Int, _ type: T.Type) -> T {
        let vtable = object.load(as: UnsafePointer<UnsafeRawPointer>.self)
        return unsafeBitCast(vtable[index], to: type)
    }

    private static func release(_ object: UnsafeMutableRawPointer) {
        typealias Release = @convention(c) (UnsafeMutableRawPointer) -> ULONG
        _ = method(object, 2, Release.self)(object)
    }
}

/// English renders as the US layout: the Korean 2-set and the 영 side of the Korean IME both sit on it.
struct USRenderer: LayoutRendering {
    func render(_ strokes: [KeyStroke], in source: SourceDescriptor) -> String {
        String(strokes.compactMap(\.ascii))
    }
}
