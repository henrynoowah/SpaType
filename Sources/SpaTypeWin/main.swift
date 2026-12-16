// SpaType for Windows: tray app. Notices text typed in the wrong 한/영 (or Japanese あ/A) mode, shows the fix under the caret,
// and Tab (or Enter, or 자동 변환) applies it. Settings live in a window of their own (Settings.swift).
// Shares SpaTypeCore (the engine) with the Mac app.
//
// `SpaTypeWin.exe --selftest <file>` checks the spell checker and the engine on this machine (used by CI).
import Foundation
import SpaTypeCore
import WinSDK

_ = CoInitializeEx(nil, DWORD(0x2))  // COINIT_APARTMENTTHREADED, for the spell checker
_ = SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT(bitPattern: -4))  // per-monitor v2: real caret coordinates
UILanguage.japanese = GetUserDefaultUILanguage() & 0x3FF == 0x11  // LANG_JAPANESE: the UI in Japanese

/// Runs the checks that need real Windows, writes the results to `path`, and returns the number of failures.
func selfTest(writingTo path: String) -> Int32 {
    var lines: [String] = [], failures: Int32 = 0
    func check(_ name: String, _ ok: Bool, _ detail: Any = "") {
        lines.append("\(ok ? "ok  " : "FAIL") \(name) \(detail)")
        if !ok { failures += 1 }
    }
    let judge = controller.judge
    check("en-US spell checker loaded", judge.isAvailable)
    check("'hello' is English", judge.plausibility(of: "hello", language: "en") >= 0.9, judge.plausibility(of: "hello", language: "en"))
    check("'gksrmffh' is not", judge.plausibility(of: "gksrmffh", language: "en") <= 0.35, judge.plausibility(of: "gksrmffh", language: "en"))
    check("'helo' is a near miss", judge.plausibility(of: "helo", language: "en") == 0.45, judge.suggestions(for: "helo"))
    check("VK G → g", Key.stroke(vk: 0x47, shift: false)?.ascii == "g")
    check("VK Shift+1 → !", Key.stroke(vk: 0x31, shift: true)?.ascii == "!")
    check("run from the zip, not a package", !Package.isPackaged, Package.familyName ?? "")
    check("keyCode round trip", KeyStroke.from(ascii: "hello").allSatisfy { Key.virtualKeys[$0.keyCode] != nil })

    func feed(_ keys: String, current: SourceDescriptor) -> Suggestion? {
        let engine = Engine(layoutRenderer: USRenderer(), judge: judge)
        for stroke in KeyStroke.from(ascii: keys) {
            _ = engine.type(stroke, current: current, alternatives: controller.sources)
        }
        return engine.currentSuggestion()
    }
    let toKorean = feed("gksrmffh rkqwkrl ", current: controller.english)
    check("영 'gksrmffh rkqwkrl' → 한글로 갑자기", toKorean?.preview == "한글로 갑자기", toKorean?.preview ?? "nil")
    check("…typed as text, then 한/영", toKorean?.typesText == true && toKorean?.replacement == "한글로 갑자기 ")
    check("영 'hello world' is left alone", feed("hello world ", current: controller.english) == nil)
    let toEnglish = feed("hello world ", current: controller.korean)
    check("한 'ㅗ디ㅣㅐ 재깅' → hello world", toEnglish?.preview == "hello world", toEnglish?.preview ?? "nil")
    let replay = toEnglish?.replay ?? []
    check("…replayed as keys", toEnglish?.typesText == false && !replay.isEmpty && presses(replay).count == 2 * replay.count)
    check("15 keys: 보통 suggests, 강하게 converts", toKorean.map { !AutoConvert.normal.shouldConvert($0) && AutoConvert.eager.shouldConvert($0) } == true)
    check("'recieve' is corrected to 'receive'", judge.correction(of: "recieve", language: "en") == "receive",
          judge.correction(of: "recieve", language: "en") ?? "nil")
    check("'hello' needs no correction", judge.correction(of: "hello", language: "en") == nil)
    check("UI Automation available (caret in Chrome, WinUI, Office)", Caret.automationAvailable)
    let space = KeyStroke.from(ascii: " ").map { KeyStroke(keyCode: $0.keyCode, shift: true) }
    check("Shift+Space replays without Shift (전자/반자 shortcut)", presses(space).count == 2)
    let typo = feed("this is englush ", current: controller.korean)
    check("한 'this is englush' (typo last) is still caught", typo?.preview == "this is englush", typo?.preview ?? "nil")
    let plain = feed("this is english ", current: controller.korean)
    check("한 'this is english' is caught", plain?.preview == "this is english",
          "\(plain?.preview ?? "nil") | " + ["this", "is", "english"].map { "\($0) \(judge.plausibility(of: $0, language: "en"))" }.joined(separator: ", "))
    do {
        let engine = Engine(layoutRenderer: USRenderer(), judge: judge)
        var trace: [String] = []
        for stroke in KeyStroke.from(ascii: "this is english") {
            let s = engine.type(stroke, current: controller.korean, alternatives: controller.sources)
            if stroke.isSpace { trace.append("space→\(s?.preview ?? "nil")") }
        }
        let paused = engine.pauseSuggestion(current: controller.korean, alternatives: controller.sources)
        check("…and when typing stops after 'english'", paused?.preview == "this is english",
              (trace + ["pause→\(paused?.preview ?? "nil")"]).joined(separator: " "))
    }
    let (en, ko) = (controller.english, controller.korean)
    check("Hangul before the caret while 영 is reported → 한",
          Controller.contradiction(reported: en, typed: "h", before: "소", english: en, korean: ko) == ko)
    check("the typed letter while 한 is reported → 영",
          Controller.contradiction(reported: ko, typed: "s", before: "s", english: en, korean: ko) == en)
    check("agreeing readings are left alone",
          Controller.contradiction(reported: en, typed: "h", before: "h", english: en, korean: ko) == nil
          && Controller.contradiction(reported: ko, typed: "h", before: "소", english: en, korean: ko) == nil)
    if let toKorean {
        let order = Controller.steps(for: toKorean, trailing: [], useKey: false).map(\.summary)
        check("영→한: delete, type, then 한", order == ["keys \(toKorean.deleteCount)", "pause", "keys \(toKorean.replacement.utf16.count)", "pause", "native"],
              order.joined(separator: ", "))
    }
    if let toEnglish {
        let order = Controller.steps(for: toEnglish, trailing: press(UInt16(Key.enter)), useKey: true).map(\.summary)
        check("한→영: 영 first, then delete and replay, Enter last",
              order == ["direct", "pause", "keys \(toEnglish.deleteCount + toEnglish.replay.count)", "keys 1"], order.joined(separator: ", "))
    }
    if let found = controller.engine.selectionSuggestion(for: KeyStroke.from(ascii: "dltkdgks"), from: controller.english, alternatives: controller.sources) {
        let order = Controller.steps(for: found.replacingSelection(replayingKeys: true), trailing: [], useKey: false).map(\.summary)
        check("selection with 한 on: delete in 영, then 한, then replay", order == ["keys 1", "pause", "native", "pause", "keys 8"], order.joined(separator: ", "))
    }
    do {  // The Microsoft Japanese IME: あ/A in place of 한/영.
        controller.native = controller.japanese
        defer { controller.native = controller.korean }
        let toJapanese = feed("arigatou ", current: controller.english)
        check("A 'arigatou' → ありがとう", toJapanese?.target == controller.japanese && toJapanese?.preview == "ありがとう",
              toJapanese?.preview ?? "nil")
        if let toJapanese {
            let order = Controller.steps(for: toJapanese, trailing: [], useKey: false).map(\.summary)
            check("A→あ: delete, あ, then replay without the space (it would convert)",
                  order == ["keys 9", "pause", "native", "pause", "keys 8"], order.joined(separator: ", "))
        }
        let engine = Engine(layoutRenderer: USRenderer(), judge: judge)
        for stroke in KeyStroke.from(ascii: "hello") { _ = engine.type(stroke, current: controller.japanese, alternatives: controller.sources) }
        let fromJapanese = engine.pauseSuggestion(current: controller.japanese, alternatives: controller.sources)
        check("あ 'へっぉ' (paused) → hello", fromJapanese?.preview == "hello" && fromJapanese?.deleteCount == 3,
              fromJapanese?.preview ?? "nil")
        if let fromJapanese {
            let order = Controller.steps(for: fromJapanese, trailing: [], useKey: false).map(\.summary)
            check("あ→A: delete the composing kana, A, then replay", order == ["keys 3", "pause", "direct", "pause", "keys 5"],
                  order.joined(separator: ", "))
        }
    }
    check("Shift+G is one key for the typist", Typist.groups(press(0x47, shift: true) + press(0x48)).map(\.count) == [4, 2])
    for size in [16, 20, 24, 32] {
        let made = TrayIcon.make(size: size, light: false, badge: size == 24, dimmed: false)
        check("tray icon draws at \(size) px", made != nil)
        if let made { DestroyIcon(made) }
    }
    if let plain = TrayIcon.coverage(size: 32, badge: false), let badged = TrayIcon.coverage(size: 32, badge: true) {
        func at(_ c: [UInt8], _ x: Int, _ y: Int) -> UInt8 { c[y * 32 + x] }
        let keyPixels = plain.key.filter { $0 > 200 }.count
        check("tray icon: clear corners, solid key, letters cut out",
              at(plain.key, 0, 0) == 0 && at(plain.key, 16, 16) > 200 && keyPixels > 300 && keyPixels < 32 * 32 * 9 / 10,
              "\(keyPixels) solid px")
        check("tray icon: the update dot sits top-right, clear of the key",
              at(badged.dot, 26, 6) > 200 && at(badged.key, 26, 6) == 0 && badged.dot.filter { $0 > 0 }.count < 120)
        // A picture for the CI log: # key, o dot.
        for (name, c) in [("plain", plain), ("update", badged)] {
            lines.append("  \(name):")
            for y in 0..<32 {
                lines.append("    " + String((0..<32).map { x in at(c.dot, x, y) > 127 ? "o" : at(c.key, x, y) > 127 ? "#" : at(c.key, x, y) > 40 ? "+" : "." }))
            }
        }
    } else {
        check("tray icon coverage", false)
    }
    let listed = ["0.1.0-beta.9", "0.1.0-beta.10", "0.1.0-beta.8"].map { Updater.Release(version: $0, zipURL: "", size: 0, pageURL: "") }
    check("update picks the newest version, not the first listed", Updater.newest(listed)?.version == "0.1.0-beta.10",
          Updater.newest(listed)?.version ?? "nil")
    check("update versions order", ReleaseVersion.isNewer("0.1.0-beta.10", than: "0.1.0-beta.9") && ReleaseVersion.isNewer("9.0.0", than: version) && ReleaseVersion.isNewer(version, than: "0.1.0-beta.11"))

    try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    return failures
}

let arguments = CommandLine.arguments
if arguments.count >= 3, arguments[1] == "--selftest" {
    exit(selfTest(writingTo: arguments[2]))
}

// Restarted by the updater: the old copy must be gone first (it holds the single-instance mutex, and two copies
// would double every correction). From beta.6 on it ends itself right after starting this one; beta.4 and .5
// hang on their way out (seen: SpaTypeWin.exe.old left in Task Manager), so a copy still there after a beat is ended.
if let flag = arguments.firstIndex(of: "--updated-from"), flag + 1 < arguments.count, let pid = DWORD(arguments[flag + 1]) {
    if let old = OpenProcess(DWORD(0x0010_0000 | 0x1), false, pid) {  // SYNCHRONIZE | PROCESS_TERMINATE
        if WaitForSingleObject(old, 3000) != 0 {  // not WAIT_OBJECT_0
            Diagnostics.log("old copy (pid \(pid)) still running after the update, ending it")
            TerminateProcess(old, 0)
            WaitForSingleObject(old, 3000)
        }
        CloseHandle(old)
    }
    Updater.justUpdated = true
    Diagnostics.log("started after updating from pid \(pid)")
}

// One SpaType at a time (a second copy would double every correction).
_ = CreateMutexW(nil, false, wide("SpaTypeWin.SingleInstance"))
if GetLastError() == DWORD(183) {  // ERROR_ALREADY_EXISTS
    if Updater.justUpdated { Diagnostics.log("another SpaType is running, the updated copy quits") }
    exit(0)
}

Updater.removeLeftovers()
controller.start()
var message = MSG()
while GetMessageW(&message, nil, 0, 0) {
    // Tab, Esc and arrow keys inside the settings window.
    if let settings = SettingsWindow.handle, IsDialogMessageW(settings, &message) { continue }
    TranslateMessage(&message)
    DispatchMessageW(&message)
}
// Quit from the tray menu: end at once, so no copy lingers holding the mutex (see `App.quitNow`).
App.quitNow()
