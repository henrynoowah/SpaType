import Foundation
import SpaTypeCore
import WinSDK

let version = "0.2.2"

/// Created by main before the hooks are installed; the C callbacks below reach it through this global.
let controller = Controller()

/// Routes keys to the engine, shows the panel, applies a suggestion on Tab (or Enter, or on its own), and runs the tray icon.
/// Everything runs on the main thread: hooks, timers and window messages all arrive through its message loop.
///
/// Windows differs from the Mac in one way that shapes all of this: Korean is one input source (Microsoft IME)
/// with a 한/영 *mode*, not two sources. "Switching" sets that mode through the IME (pressing 한/영 only as a fallback).
final class Controller {
    let english = SourceDescriptor(id: "en", language: "en", kind: .layout, displayName: "영")
    let korean = SourceDescriptor(id: "ko", language: "ko", kind: .korean2Set, displayName: "한")
    var sources: [SourceDescriptor] { [english, korean] }

    let judge = SpellJudge()
    private(set) lazy var engine = Engine(layoutRenderer: USRenderer(), judge: judge)
    let panel = Panel()
    private(set) var window: HWND?

    var enabled = true {
        didSet { Tray.refreshIcon() }  // faded while off, like the Mac's menu bar icon
    }
    /// The mode keys are going through, read from the IME at the start of each word.
    private var current: SourceDescriptor?
    private var pausedSuggestion: Suggestion?
    private var excludedApp = false
    /// Tab or Enter whose key-down accepted a suggestion: its key-up is swallowed too.
    private var swallowedUpKey: UInt32?
    /// What puts the last auto-conversion back, while Backspace would still mean "not that" (nothing typed since).
    private var undo: Suggestion?
    /// Set once the auto-conversion's typing is done, unless keys typed meanwhile came after it.
    private var undoWhenDone: Suggestion?
    /// Taken from `undo` by the hook's Backspace, applied by `undoLast`.
    private var undoing: Suggestion?
    /// Typing stopped for `Prefs.typoFixDelay` with the panel up: the word being typed counts as finished.
    private var typingPaused = false
    /// What the panel will show once the caret lookup for `caretGeneration` comes back.
    private var pending: Suggestion?
    /// Selected text that reads as typed in the wrong mode: Tab replaces it (see `selectionFound`).
    private var selection: Suggestion?
    private var selectionGeneration: WPARAM = 0
    private var caretGeneration: WPARAM = 0

    /// The keys of the line so far, in `lineSource`: re-judged when the IME turns out to have misreported 한/영.
    private var lineStrokes: [KeyStroke] = []
    private var lineSource: SourceDescriptor?
    /// The mode keys are really going through when the IME reports the other one (seen on Windows 11's Notepad:
    /// 영 while typing 한). Found from what lands before the caret, like the Mac's `staleActual`.
    private var staleActual: SourceDescriptor?
    private var staleHits = 0
    private var verifyGeneration: WPARAM = 0
    private var verifyTyped: Character?
    private var verifyReported: SourceDescriptor?

    /// Terminals, editors and password managers, as on the Mac (`AppController.excludedBundlePrefixes`).
    private let excludedApps: Set<String> = [
        "windowsterminal.exe", "cmd.exe", "powershell.exe", "pwsh.exe", "conhost.exe", "openconsole.exe", "mintty.exe",
        "code.exe", "cursor.exe", "windsurf.exe", "zed.exe", "devenv.exe", "idea64.exe", "pycharm64.exe",
        "webstorm64.exe", "goland64.exe", "rider64.exe", "clion64.exe", "studio64.exe",
        "1password.exe", "keepass.exe", "keepassxc.exe", "bitwarden.exe",
    ]

    enum Message {
        static let key = UINT(WM_APP) + 1, accept = UINT(WM_APP) + 2, tray = UINT(WM_APP) + 3
        static let autoConvert = UINT(WM_APP) + 4, caret = UINT(WM_APP) + 5, update = UINT(WM_APP) + 6
        static let typed = UINT(WM_APP) + 7, typist = UINT(WM_APP) + 8, undo = UINT(WM_APP) + 9
        static let selection = UINT(WM_APP) + 10
    }
    enum Timer {
        static let show: UINT_PTR = 1, pause: UINT_PTR = 2, typoFix: UINT_PTR = 3, updateCheck: UINT_PTR = 4
        static let verify: UINT_PTR = 5, caretTimeout: UINT_PTR = 6, correctionWatchdog: UINT_PTR = 7
        static let selection: UINT_PTR = 8
    }

    /// Typist jobs queued and not done yet, with what to log when each is. While any is, typed keys are held.
    private var correctionNotes: [String?] = []
    private var correcting: Bool { !correctionNotes.isEmpty }
    /// Keys typed during a correction: held back, then typed (and judged) once it's in, as on the Mac.
    private var heldKeys: [(vk: UInt32, shift: Bool)] = []
    private var heldKeyUps: Set<UInt32> = []
    private var lastBeforeKind = ""
    /// Before-caret checks in a row that agreed with the IME: after 3 the app is trusted (until focus or 한/영
    /// changes), so UI Automation isn't asked about every letter while a syllable is being composed.
    private var verifyAgreements = 0
    private var caretLate = false
    /// The window focus was last in: focus events that leave it where it was don't reset anything.
    private var focusedWindows: (foreground: HWND?, focus: HWND?) = (nil, nil)
    /// Diagnostics lines already written this run, so a cause that repeats on every key is logged once.
    private var loggedOnce: Set<String> = []

    init() {
        let className = wideForever("SpaTypeMain")
        var windowClass = WNDCLASSEXW()
        windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        windowClass.lpfnWndProc = mainProc
        windowClass.hInstance = GetModuleHandleW(nil)
        windowClass.lpszClassName = className
        RegisterClassExW(&windowClass)
        // A hidden top-level window (not message-only): the tray menu needs one it can bring to the front.
        window = CreateWindowExW(0, className, wide("SpaType"), DWORD(0x8000_0000), 0, 0, 0, 0, nil, nil, GetModuleHandleW(nil), nil)
    }

    func start() {
        guard SetWindowsHookExW(WH_KEYBOARD_LL, keyboardHook, GetModuleHandleW(nil), 0) != nil,
              SetWindowsHookExW(WH_MOUSE_LL, mouseHook, GetModuleHandleW(nil), 0) != nil
        else {
            Diagnostics.log("hooks failed: \(GetLastError())")
            return
        }
        // Foreground app and focused field changes (WINEVENT_OUTOFCONTEXT: delivered through our message loop).
        SetWinEventHook(DWORD(0x3), DWORD(0x3), nil, focusHook, 0, 0, 0)  // EVENT_SYSTEM_FOREGROUND
        SetWinEventHook(DWORD(0x8005), DWORD(0x8005), nil, focusHook, 0, 0, 0)  // EVENT_OBJECT_FOCUS
        Tray.add(window)
        Caret.start(notifying: window, with: Message.caret, characterMessage: Message.typed, selectionMessage: Message.selection)
        Typist.start(notifying: window, with: Message.typist)
        focusChanged()
        Diagnostics.log("SpaType \(version) started, spell checker \(judge.isAvailable ? "ok" : "missing")")
        if Updater.justUpdated {
            Tray.notify("SpaType \(version)(으)로 업데이트했어요", "트레이 아이콘을 클릭하면 설정을 볼 수 있어요.", onClick: SettingsWindow.show)
        }
        if Updater.isSupported {
            Updater.check(userInitiated: false)
            SetTimer(window, Timer.updateCheck, 86_400_000, nil)  // and once a day, like the Mac
        }
    }

    // MARK: Hook (synchronous: decides only whether Tab / Enter is ours)

    /// Called for every key system-wide, so it only posts the key and returns. True swallows the key.
    func keyboard(down: Bool, vk: UInt32, ours: Bool, injected: Bool = false) -> Bool {
        if ours { return false }  // our own SendInput; other injected keys (remapped 한/영) go on like typed ones
        if !down, heldKeyUps.remove(vk) != nil { return true }
        if down, correcting, !Key.modifiers.contains(vk), !(isDown(0x11) || isDown(0x12) || isDown(0x5B) || isDown(0x5C)) {
            // Typed while a correction is still going in: held, then typed after it (in the mode it leaves).
            heldKeys.append((vk, isDown(0x10)))
            heldKeyUps.insert(vk)
            return true
        }
        // Backspace as the first key after an auto-conversion puts it back, like undoing an autocorrection.
        if !down, vk == UInt32(Key.back), swallowedUpKey == vk {
            swallowedUpKey = nil
            return true
        }
        if down, let pending = undo {
            undo = nil  // any other key: the chance is gone
            let modified = isDown(0x10) || isDown(0x11) || isDown(0x12) || isDown(0x5B) || isDown(0x5C)
            if vk == UInt32(Key.back), enabled, !modified {
                undoing = pending
                swallowedUpKey = vk
                PostMessageW(window, Message.undo, 0, 0)
                return true
            }
        }
        let isTab = vk == UInt32(Key.tab), isEnter = vk == Key.enter
        if isTab || (isEnter && Prefs.enterAccepts) {
            if !down {
                guard swallowedUpKey == vk else { return false }
                swallowedUpKey = nil
                return true
            }
            // No modifiers: Shift+Enter stays a plain line break in chat apps.
            let modified = isDown(0x10) || isDown(0x11) || isDown(0x12) || isDown(0x5B) || isDown(0x5C)
            if enabled, panel.isVisible, !modified {
                // What gets applied is worked out once the keys posted before this one have reached the engine.
                swallowedUpKey = vk
                PostMessageW(window, Message.accept, isEnter ? 1 : 0, 0)
                return true
            }
            if isTab { return false }
        }
        // Shift + arrows / Home / End / PgUp / PgDn, or Ctrl+A, just selected text: look at it once the app has.
        if !down, (isDown(0x10) && (0x21...0x28).contains(vk)) || (vk == 0x41 && isDown(0x11)) {
            selectionMayHaveChanged()
        }
        if down {
            let shortcut = isDown(0x11) || isDown(0x12) || isDown(0x5B) || isDown(0x5C)
            let flags = (isDown(0x10) ? 1 : 0) | (shortcut ? 2 : 0) | (injected ? 4 : 0)
            PostMessageW(window, Message.key, WPARAM(vk), LPARAM(flags))
        }
        return false
    }

    // MARK: Keys → engine (mirrors AppController.handleKeyDown on the Mac)

    func handleKey(vk: UInt32, flags: Int) {
        KillTimer(window, Timer.pause)
        KillTimer(window, Timer.typoFix)
        pausedSuggestion = nil
        typingPaused = false
        guard enabled, !Key.modifiers.contains(vk) else { return }
        if Key.ignored.contains(vk) {
            // Not a key the user pressed: VK_PROCESSKEY / VK_PACKET / 0xFF, which an IME or a tool can inject.
            logOnce("ignored key 0x\(String(vk, radix: 16))\(flags & 4 != 0 ? " (injected)" : "") in \(Focus.exeName())")
            return
        }
        let shortcut = flags & 2 != 0
        engine.config.spellFix = Prefs.spellFix && judge.isAvailable

        if excludedApp || Focus.isPasswordField { resetAll(); return }
        if vk == UInt32(Key.hangul) {
            staleActual = nil  // switched by hand: trust the IME's reading again
            staleHits = 0
            verifyAgreements = 0
        }
        if vk == UInt32(Key.back) {
            engine.backspace()
            _ = lineStrokes.popLast()
            if !engine.hasRun, !engine.isLongWord { hidePanel() }
            schedulePause()
            return
        }
        if vk == Key.enter, !shortcut {
            engine.lineBreak()  // keep "wrong source" in mind for the next line
            lineStrokes = []
            hidePanel()
            return
        }
        guard !shortcut, let stroke = Key.stroke(vk: vk, shift: flags & 1 != 0) else {
            if !engine.currentWord.isEmpty || engine.hasRun {
                // Which key, never which text: only keys that don't type anything get here.
                logOnce("reset by key 0x\(String(vk, radix: 16))\(flags & 4 != 0 ? " (injected)" : "")\(shortcut ? " with Ctrl/Alt/Win" : "") in \(Focus.exeName())")
            }
            resetAll()  // shortcuts, arrows, Esc, 한/영, 한자 …
            return
        }
        if engine.currentWord.isEmpty {
            // A new word: read the mode now. It can't change mid-word without a key or click that resets anyway.
            let mode = Focus.koreanLayout ? Focus.hangulMode() : nil
            let source: SourceDescriptor? = mode == nil ? nil : staleActual ?? (mode == true ? korean : english)
            if source != current { Diagnostics.log("mode \(source?.displayName ?? "unknown") in \(Focus.exeName())") }
            current = source
        }
        guard let current else { resetAll(); return }
        if lineSource != current { lineStrokes = [] }
        lineSource = current
        lineStrokes.append(stroke)
        judge(engine.type(stroke, current: current, alternatives: sources))
        if staleActual == nil, verifyAgreements < 3, !correcting, let typed = stroke.ascii, typed.isLetter {
            // Once the app has drawn the key, check it landed as the IME said it would.
            verifyTyped = typed
            verifyReported = current
            SetTimer(window, Timer.verify, 60, nil)
        }
    }

    /// What the character before the caret says about the mode keys really go through, when it contradicts
    /// `reported`: Hangul while 영 is reported, or the plain typed letter while 한 is.
    static func contradiction(reported: SourceDescriptor, typed: Character, before: Character,
                              english: SourceDescriptor, korean: SourceDescriptor) -> SourceDescriptor? {
        let hangul = before.unicodeScalars.contains {
            (0x1100...0x11FF).contains($0.value) || (0x3131...0x318E).contains($0.value) || (0xAC00...0xD7A3).contains($0.value)
        }
        if reported == english, hangul { return korean }
        if reported == korean, !hangul, before.lowercased() == typed.lowercased() { return english }
        return nil
    }

    /// The check after a letter came back. Two contradictions in a row: the IME is misreporting in this app;
    /// judge the line again as typed in the real mode, so the gibberish is caught.
    func verified(_ generation: WPARAM) {
        guard enabled, staleActual == nil, generation == verifyGeneration,
              let reported = verifyReported, reported == current, let typed = verifyTyped
        else { return }
        let read = Caret.characterBefore
        let kind = read.map { c in
            c.unicodeScalars.contains { (0x1100...0x11FF).contains($0.value) || (0x3131...0x318E).contains($0.value) || (0xAC00...0xD7A3).contains($0.value) }
                ? "hangul" : c.isASCII && c.isLetter ? "latin" : "other"
        } ?? "none"
        if kind != lastBeforeKind {
            lastBeforeKind = kind  // what kind of character, never which one
            Diagnostics.log("before-caret read: \(kind) in \(Focus.exeName())")
        }
        guard let before = read,
              let actual = Self.contradiction(reported: reported, typed: typed, before: before, english: english, korean: korean)
        else {
            staleHits = 0
            verifyAgreements += 1  // also when nothing can be read: asking again won't help
            return
        }
        verifyAgreements = 0
        staleHits += 1
        guard staleHits >= 2 else { return }
        Diagnostics.log("typing \(actual.displayName) while the IME reports \(reported.displayName) in \(Focus.exeName())")
        staleActual = actual
        current = actual
        lineSource = actual
        engine.reset()
        var last: Suggestion?
        for key in lineStrokes { last = engine.type(key, current: actual, alternatives: sources) }
        judge(last)
    }

    private func judge(_ suggestion: Suggestion?) {
        if let suggestion {
            if Prefs.autoConvert.shouldConvert(suggestion) {
                // Converted without Tab, once the keys already typed after this one have reached the engine.
                PostMessageW(window, Message.autoConvert, 0, 0)
            } else {
                SetTimer(window, Timer.show, 40, nil)  // let the app draw the space so the caret is current
            }
        } else {
            if !engine.hasRun, !engine.isLongWord { hidePanel() }
            schedulePause()
        }
    }

    /// A wrong-mode run long enough for Settings → 자동 변환, judged again with every key typed since.
    func autoConvert() {
        guard enabled else { return }
        guard let suggestion = engine.currentSuggestion(includingCurrentWord: true),
              Prefs.autoConvert.shouldConvert(suggestion)
        else {
            SetTimer(window, Timer.show, 40, nil)  // no longer converts on its own: just suggest
            return
        }
        resetAll()
        apply(suggestion)
        undoWhenDone = engine.undoing(suggestion)
    }

    /// Backspace right after an auto-conversion (see `keyboard`).
    func undoLast() {
        guard let suggestion = undoing else { return }
        undoing = nil
        resetAll()
        apply(suggestion)
    }

    private func schedulePause() {
        // Every keystroke once we know the user is in the wrong mode, or for a long word without spaces.
        SetTimer(window, Timer.pause, engine.isHot || engine.isLongWord ? 30 : 350, nil)
    }

    func timerFired(_ id: UINT_PTR) {
        if id == Timer.updateCheck {
            Updater.check(userInitiated: false)  // repeats; not a typing timer
            return
        }
        KillTimer(window, id)
        if id == Timer.correctionWatchdog {
            correctionStuck()
            return
        }
        guard enabled else { return }
        if id == Timer.caretTimeout {
            caretTimedOut()
            return
        }
        if id == Timer.selection {
            selectionGeneration &+= 1
            Caret.requestSelection(selectionGeneration)
            return
        }
        if id == Timer.verify {
            verifyGeneration &+= 1
            Caret.requestCharacterBeforeCaret(verifyGeneration)
            return
        }
        if id == Timer.show {
            guard engine.currentWord.isEmpty, let suggestion = engine.currentSuggestion() else { return }
            show(suggestion)
        } else if id == Timer.pause {
            guard let current, let suggestion = engine.pauseSuggestion(current: current, alternatives: sources) else {
                if !engine.hasRun { hidePanel() }
                return
            }
            pausedSuggestion = suggestion
            show(suggestion)
        } else if id == Timer.typoFix {
            // Typing paused with the panel up: fix the word being typed too (as the Mac does).
            guard panel.isVisible || pending != nil, let suggestion = engineSuggestion() else { return }
            typingPaused = true
            show(suggestion)
        }
    }

    /// Asks for the caret (on the caret thread); the panel shows when the answer comes back.
    private func show(_ suggestion: Suggestion) {
        let shown = typingPaused ? engine.finishingWord(suggestion) : suggestion
        logOnce("suggesting \(suggestion.from.displayName)→\(suggestion.target.displayName) in \(Focus.exeName())")
        pending = shown
        if panel.isVisible { present(shown, near: panel.anchor) }  // new text now, moved when the caret is in
        caretGeneration &+= 1
        Caret.request(caretGeneration)
        SetTimer(window, Timer.caretTimeout, 150, nil)  // the caret thread may be stuck in a slow app
        if !typingPaused, Prefs.spellFix, judge.isAvailable {
            SetTimer(window, Timer.typoFix, UINT(Prefs.typoFixDelay), nil)
        }
    }

    /// The caret lookup for `generation` is done.
    func caretFound(_ generation: WPARAM) {
        guard enabled, generation == caretGeneration, let shown = pending else { return }
        KillTimer(window, Timer.caretTimeout)
        if let caret = Caret.result {
            present(shown, near: caret)  // also moves a panel the timeout put up
        } else if !panel.isVisible {
            present(shown, near: mouse())  // no caret anywhere (some games, old toolkits): near the mouse
        }
    }

    /// No answer from the caret thread in time (UI Automation calls into an app busy composing can take long):
    /// show the panel anyway, where we can tell without asking the app. A late answer still moves it.
    private func caretTimedOut() {
        guard let shown = pending, !panel.isVisible || panel.anchor.bottom <= panel.anchor.top else {
            return  // already up with the new text, at the last caret
        }
        if !caretLate {
            caretLate = true
            Diagnostics.log("caret late (>150ms) in \(Focus.exeName())")
        }
        present(shown, near: Caret.quickLocate() ?? mouse())
    }

    /// The Mac's three lines: route (with how many typos were fixed), what accepting types, and how to.
    private func present(_ s: Suggestion, near box: RECT) {
        let fixed = s.fixedWordIndices.count
        panel.show(route: "\(s.from.displayName) → \(s.target.displayName)" + (fixed > 0 ? " · 오타 \(fixed)개 고침" : ""),
                   preview: s.preview,
                   hint: (Prefs.enterAccepts ? "Tab·Enter" : "Tab") + " 바꾸기 · 계속 입력하면 무시",
                   near: box)
    }

    private func mouse() -> RECT {
        var cursor = POINT()
        GetCursorPos(&cursor)
        return RECT(left: cursor.x, top: cursor.y, right: cursor.x + 1, bottom: cursor.y + 16)
    }

    private func hidePanel() {
        panel.hide()
        pending = nil
        selection = nil
        selectionGeneration &+= 1
        caretGeneration &+= 1  // a lookup still running is no longer wanted
        KillTimer(window, Timer.typoFix)
        KillTimer(window, Timer.caretTimeout)
    }

    // MARK: Selected text (mirrors AppController.checkSelection on the Mac)

    /// A mouse-up or a selecting key: the app may have a new selection in a moment.
    func selectionMayHaveChanged() {
        SetTimer(window, Timer.selection, 150, nil)
    }

    /// The selection lookup for `generation` is done. Text typed in 영 that reads as Korean (`dltkdgks`) gets the
    /// panel; Tab replaces it. Only 영 → 한, as on the Mac (Hangul back to keys isn't done).
    func selectionFound(_ generation: WPARAM) {
        guard generation == selectionGeneration, enabled, !correcting, !panel.isVisible, !excludedApp,
              !Focus.isPasswordField, let selected = Caret.selection,
              selected.text.count <= 200, !selected.text.contains(where: \.isNewline),
              let strokes = KeyStroke.strokes(for: selected.text, in: english, renderer: USRenderer())
        else { return }
        engine.config.spellFix = Prefs.spellFix && judge.isAvailable
        guard let found = engine.selectionSuggestion(for: strokes, from: english, alternatives: sources) else { return }
        // With 한 already on, typed text would go through the IME: replay the keys there instead.
        let suggestion = found.replacingSelection(replayingKeys: Focus.hangulMode() == true)
        present(suggestion, near: selected.box ?? Caret.result ?? mouse())
        selection = suggestion
        logOnce("suggesting for a selection in \(Focus.exeName())")
    }

    // MARK: Accept

    /// What accepting would do now, from the engine's current state rather than what the panel last showed.
    private func engineSuggestion() -> Suggestion? {
        engine.currentSuggestion(includingCurrentWord: true)
            ?? current.flatMap { engine.pauseSuggestion(current: $0, alternatives: sources) }
            ?? pausedSuggestion
    }

    /// Tab, or Enter (`enter`) with Settings → Enter로도 바꾸기: Enter ends the word being typed, so it is
    /// spell-fixed too, and is typed after the fix so a chat message goes out corrected.
    func accept(enter: Bool) {
        if let selected = selection, panel.isVisible {
            resetAll()
            apply(selected)  // replaced as it is; Enter doesn't add a line break after it
            return
        }
        let returnKey = enter ? press(UInt16(Key.enter)) : []
        engine.config.spellFix = Prefs.spellFix && judge.isAvailable
        guard let found = engineSuggestion(), panel.isVisible else {
            // The panel went away before we got here: give the app its key back.
            send(enter ? returnKey : press(Key.tab))
            return
        }
        let suggestion = enter || typingPaused ? engine.finishingWord(found) : found
        resetAll()
        apply(suggestion, then: returnKey)
    }

    /// Delete what's on screen, put the intended text in, and leave the IME in the intended mode, typed by the
    /// `Typist` a key at a time (Windows 11's Notepad drops keys sent in one burst). Keys typed meanwhile are held.
    private func apply(_ suggestion: Suggestion, then trailing: [INPUT] = []) {
        current = nil
        lineStrokes = []
        // Where the IME misreports its mode, setting it through the IME isn't trusted either: press 한/영.
        let useKey = staleActual != nil
        if useKey { staleActual = suggestion.target == korean ? korean : english }  // where 한/영 leaves it
        let direction = "\(suggestion.from.displayName)→\(suggestion.target.displayName)"
        startCorrection(Self.steps(for: suggestion, trailing: trailing, useKey: useKey),
                        note: "applied \(direction), \(suggestion.deleteCount) deleted (paced \(Typist.keyGap)ms)")
    }

    /// What a correction sends, in order.
    ///
    /// From 영: delete and type the text (Unicode lands as-is) while still in 영, then switch to 한 and type the
    /// syllable still being composed through the IME, so the next key can join it. Switched first, the Microsoft
    /// Korean IME swallowed the Backspaces.
    /// From 한: switch to 영 first (leaving 한 also commits the syllable being composed, where Backspace would only
    /// remove one jamo), then delete and replay the keys.
    /// From 영 with keys to replay (undoing a 한→영 fix): delete in 영, then switch to 한 and replay through the IME.
    static func steps(for suggestion: Suggestion, trailing: [INPUT], useKey: Bool) -> [Typist.Step] {
        let deletes = Array(repeating: press(Key.back), count: suggestion.deleteCount).flatMap { $0 }
        var steps: [Typist.Step]
        if suggestion.typesText {
            steps = [.keys(deletes, gap: Typist.keyGap), .pause(Typist.phasePause),
                     .keys(typing(suggestion.replacement), gap: Typist.keyGap), .pause(Typist.phasePause),
                     .hangul(true, useKey: useKey)]
            if !suggestion.tailReplay.isEmpty {
                steps += [.pause(Typist.phasePause), .keys(presses(suggestion.tailReplay), gap: Typist.keyGap)]
            }
        } else if suggestion.from.kind == .layout {
            steps = [.keys(deletes, gap: Typist.keyGap), .pause(Typist.phasePause), .hangul(true, useKey: useKey),
                     .pause(Typist.phasePause), .keys(presses(suggestion.replay), gap: Typist.keyGap)]
        } else {
            steps = [.hangul(false, useKey: useKey), .pause(Typist.phasePause),
                     .keys(deletes + presses(suggestion.replay), gap: Typist.keyGap)]
        }
        if !trailing.isEmpty { steps.append(.keys(trailing, gap: Typist.keyGap)) }
        return steps
    }

    private func startCorrection(_ steps: [Typist.Step], note: String?) {
        correctionNotes.append(note)
        Typist.run(steps)
        SetTimer(window, Timer.correctionWatchdog, 5000, nil)
    }

    /// A Typist job is in. Once the last one is, type the keys held meanwhile (and let the engine see them);
    /// keys held while those go in are typed after them in turn.
    func typistDone() {
        guard correcting else { return }
        let note = correctionNotes.removeFirst()
        let result = Typist.lastResult
        if let note {
            let via = result.viaKey.map { $0 ? ", via key" : ", via ime" } ?? ""
            Diagnostics.log("\(note)\(via), \(heldKeys.count) keys held, \(result.milliseconds)ms, in \(Focus.exeName())")
        }
        guard !correcting else { return }
        KillTimer(window, Timer.correctionWatchdog)
        // Keys typed during the fix landed after it: Backspace would then mean one of those.
        if heldKeys.isEmpty { undo = undoWhenDone }
        undoWhenDone = nil
        guard !heldKeys.isEmpty else { return }
        let held = heldKeys
        heldKeys = []
        startCorrection([.keys(held.flatMap { press(UInt16($0.vk), shift: $0.shift) }, gap: Typist.keyGap)], note: nil)
        for key in held where enabled { handleKey(vk: key.vk, flags: key.shift ? 1 : 0) }
    }

    /// Never keep the keyboard held: a job that didn't report back in 5s is given up on.
    private func correctionStuck() {
        guard correcting else { return }
        Diagnostics.log("correction didn't finish in 5s, \(heldKeys.count) keys held, in \(Focus.exeName())")
        correctionNotes = []
        send(heldKeys.flatMap { press(UInt16($0.vk), shift: $0.shift) })
        heldKeys = []
    }

    private func logOnce(_ line: @autoclosure () -> String) {
        guard Diagnostics.enabled else { return }
        let line = line()
        if loggedOnce.insert(line).inserted { Diagnostics.log(line) }
    }

    // MARK: Resets

    func resetAll() {
        undo = nil
        engine.reset()
        hidePanel()
        pausedSuggestion = nil
        current = nil
        typingPaused = false
        lineStrokes = []
        verifyGeneration &+= 1
        staleHits = 0
        KillTimer(window, Timer.show)
        KillTimer(window, Timer.pause)
        KillTimer(window, Timer.verify)
    }

    func focusChanged() {
        // IMEs raise focus events of their own while composing (candidate and composition windows); those must
        // not end the word. A real move changes the foreground window or its focused one; a click resets anyway.
        let now = (foreground: GetForegroundWindow(), focus: Focus.threadInfo()?.hwndFocus)
        if now.foreground == focusedWindows.foreground, now.focus == focusedWindows.focus {
            if !engine.currentWord.isEmpty || engine.hasRun { logOnce("focus event kept the word in \(Focus.exeName())") }
            return
        }
        focusedWindows = now
        if !engine.currentWord.isEmpty || engine.hasRun { logOnce("focus moved mid-word in \(Focus.exeName())") }
        resetAll()
        staleActual = nil
        verifyAgreements = 0
        caretLate = false
        let exe = Focus.exeName()
        excludedApp = excludedApps.contains(exe)
        if !excludedApp { Caret.prepare() }
    }
}

// MARK: C callbacks

private let keyboardHook: HOOKPROC = { code, wParam, lParam in
    if code == HC_ACTION, let event = UnsafeMutablePointer<KBDLLHOOKSTRUCT>(bitPattern: Int(lParam))?.pointee {
        let message = UINT(wParam)
        let down = message == UINT(WM_KEYDOWN) || message == UINT(WM_SYSKEYDOWN)
        let up = message == UINT(WM_KEYUP) || message == UINT(WM_SYSKEYUP)
        if (down || up), controller.keyboard(down: down, vk: event.vkCode, ours: event.dwExtraInfo == Key.ownInput,
                                             injected: event.flags & 0x10 != 0) {  // LLKHF_INJECTED
            return 1
        }
    }
    return CallNextHookEx(nil, code, wParam, lParam)
}

/// A click probably moved the caret.
private let mouseHook: HOOKPROC = { code, wParam, lParam in
    if code == HC_ACTION, [0x201, 0x204, 0x207].contains(UINT(wParam)) {  // L/R/M button down
        controller.resetAll()
    } else if code == HC_ACTION, UINT(wParam) == 0x202 {  // left button up: a drag or double-click may have selected text
        controller.selectionMayHaveChanged()
    }
    return CallNextHookEx(nil, code, wParam, lParam)
}

private let focusHook: WINEVENTPROC = { _, _, _, _, _, _, _ in
    controller.focusChanged()
}

private let mainProc: WNDPROC = { window, message, wParam, lParam in
    switch message {
    case Controller.Message.key: controller.handleKey(vk: UInt32(wParam), flags: Int(lParam))
    case Controller.Message.accept: controller.accept(enter: wParam == 1)
    case Controller.Message.autoConvert: controller.autoConvert()
    case Controller.Message.caret: controller.caretFound(wParam)
    case Controller.Message.update: Updater.handle(wParam)
    case Controller.Message.typed: controller.verified(wParam)
    case Controller.Message.typist: controller.typistDone()
    case Controller.Message.undo: controller.undoLast()
    case Controller.Message.selection: controller.selectionFound(wParam)
    case Controller.Message.tray:
        switch UINT(lParam & 0xFFFF) {
        case 0x202: SettingsWindow.show()  // left button up: the window, as most tray apps do
        case 0x205: Tray.showMenu(window)  // right button up
        case 0x405: Tray.balloonClicked()  // NIN_BALLOONUSERCLICK
        default: break
        }
    case UINT(WM_TIMER): controller.timerFired(UINT_PTR(wParam))
    case UINT(WM_COMMAND): Tray.command(Int(wParam & 0xFFFF))
    case UINT(0x1A), UINT(0x7E), UINT(0x2E0):  // WM_SETTINGCHANGE, WM_DISPLAYCHANGE, WM_DPICHANGED
        Tray.refreshIcon()  // light/dark taskbar, or a new scale
        return DefWindowProcW(window, message, wParam, lParam)
    case Tray.taskbarCreated where Tray.taskbarCreated != 0:
        Tray.add(window)  // Explorer restarted
    default: return DefWindowProcW(window, message, wParam, lParam)
    }
    return 0
}

// MARK: Tray

enum Tray {
    enum Item: Int {
        case toggle = 1, settings, openLog, checkUpdate, installUpdate, report, quit
    }

    /// What clicking the current notification balloon does.
    private static var onBalloonClick: (() -> Void)?

    private static func iconData(_ window: HWND?) -> NOTIFYICONDATAW {
        var data = NOTIFYICONDATAW()
        data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        data.hWnd = window
        data.uID = 1
        return data
    }

    /// Copies `text` into a fixed-size WCHAR field of NOTIFYICONDATAW, cut to fit.
    private static func fill<T>(_ field: inout T, _ text: String) {
        withUnsafeMutableBytes(of: &field) { buffer in
            let units = Array(text.utf16.prefix(buffer.count / 2 - 1)) + [0]
            units.withUnsafeBytes { buffer.copyMemory(from: $0) }
        }
    }

    static func add(_ window: HWND?) {
        var data = iconData(window)
        data.uFlags = UINT(0x1 | 0x2 | 0x4)  // NIF_MESSAGE | NIF_ICON | NIF_TIP
        data.uCallbackMessage = Controller.Message.tray
        data.hIcon = icon()
        fill(&data.szTip, "SpaType \(version)")
        Shell_NotifyIconW(DWORD(0), &data)  // NIM_ADD
    }

    /// Sent to every top-level window when Explorer (re)creates the taskbar: the icon has to be added again.
    static let taskbarCreated = RegisterWindowMessageW(wide("TaskbarCreated"))

    /// Redraws the icon for the current state: on/off, update waiting, taskbar theme and size.
    static func refreshIcon() {
        var data = iconData(controller.window)
        data.uFlags = UINT(0x2)  // NIF_ICON
        data.hIcon = icon()
        Shell_NotifyIconW(DWORD(1), &data)  // NIM_MODIFY
    }

    static func remove(_ window: HWND?) {
        var data = iconData(window)
        Shell_NotifyIconW(DWORD(2), &data)  // NIM_DELETE
    }

    static func setTip(_ text: String) {
        var data = iconData(controller.window)
        data.uFlags = UINT(0x4)  // NIF_TIP
        fill(&data.szTip, text)
        Shell_NotifyIconW(DWORD(1), &data)  // NIM_MODIFY
    }

    /// A notification from the tray icon (a toast on Windows 10/11); clicking it runs `onClick`.
    static func notify(_ title: String, _ text: String, onClick: (() -> Void)? = nil) {
        var data = iconData(controller.window)
        data.uFlags = UINT(0x10)  // NIF_INFO
        data.dwInfoFlags = DWORD(0x1)  // NIIF_INFO
        fill(&data.szInfoTitle, title)
        fill(&data.szInfo, text)
        onBalloonClick = onClick
        Shell_NotifyIconW(DWORD(1), &data)  // NIM_MODIFY
    }

    static func balloonClicked() {
        let action = onBalloonClick
        onBalloonClick = nil
        action?()
    }

    private static var drawn: HICON?

    /// Drawn like the Mac's menu bar icon; else SpaType.ico next to the exe, else the generic app icon.
    static func icon() -> HICON? {
        if let made = TrayIcon.make(size: TrayIcon.traySize, light: TrayIcon.lightTaskbar,
                                    badge: Updater.available != nil, dimmed: !controller.enabled) {
            if let drawn { DestroyIcon(drawn) }  // the shell keeps its own copy
            drawn = made
            return made
        }
        let size = GetSystemMetrics(49)  // SM_CXSMICON
        if let handle = LoadImageW(nil, wide(App.folder + "\\SpaType.ico"), UINT(1), size, size, UINT(0x10)) {  // IMAGE_ICON, LR_LOADFROMFILE
            return handle.assumingMemoryBound(to: HICON__.self)
        }
        return LoadIconW(nil, UnsafePointer<WCHAR>(bitPattern: 32512))  // IDI_APPLICATION
    }

    static func showMenu(_ window: HWND?) {
        let menu = CreatePopupMenu()
        func add(_ title: String, _ item: Item?, checked: Bool = false, disabled: Bool = false) {
            let flags = (checked ? 0x8 : 0) | (disabled ? 0x1 : 0)  // MF_CHECKED, MF_GRAYED
            AppendMenuW(menu, UINT(flags), UINT_PTR(item?.rawValue ?? 0), wide(title))
        }
        func separator() { AppendMenuW(menu, UINT(0x800), 0, nil) }

        add("SpaType \(version)", nil, disabled: true)
        if !controller.judge.isAvailable { add("영어 맞춤법 검사기를 찾을 수 없어요", nil, disabled: true) }
        separator()
        add("켜기", .toggle, checked: controller.enabled)
        add("설정…", .settings)
        if Diagnostics.enabled { add("진단 기록 열기", .openLog) }
        separator()
        if Updater.isSupported {  // the Store updates its own package
            if Updater.isInstalling {
                add("업데이트 설치 중…", nil, disabled: true)
            } else if let release = Updater.available {
                add("SpaType \(release.version) 설치…", .installUpdate)
            } else {
                add(Updater.isChecking ? "새 버전 확인 중…" : "새 버전 확인…", .checkUpdate, disabled: Updater.isChecking)
            }
        }
        add("문제 알리기…", .report)
        separator()
        add("종료", .quit)

        var point = POINT()
        GetCursorPos(&point)
        SetForegroundWindow(window)  // so the menu closes when clicking elsewhere
        TrackPopupMenu(menu, UINT(0x2), point.x, point.y, 0, window, nil)  // TPM_RIGHTBUTTON; the choice arrives as WM_COMMAND
        DestroyMenu(menu)
    }

    static func command(_ id: Int) {
        switch Item(rawValue: id) {
        case .toggle:
            controller.enabled.toggle()
            controller.resetAll()
            SettingsWindow.refresh()
        case .settings: SettingsWindow.show()
        case .openLog: open(Diagnostics.file.path)
        case .checkUpdate: Updater.check(userInitiated: true)
        case .installUpdate: Updater.promptInstall()
        case .report: open("https://github.com/henrynoowah/SpaType/issues/new")
        case .quit:
            remove(controller.window)
            PostQuitMessage(0)
        case nil: break
        }
    }

    static func open(_ target: String) {
        ShellExecuteW(nil, wide("open"), wide(target), nil, nil, 1)  // SW_SHOWNORMAL
    }
}

/// HKCU\…\Run, the per-user "start at sign-in" list. Zip build only: a packaged app's HKCU writes go to a private copy.
enum StartAtLogin {
    private static let key = wide("Software\\Microsoft\\Windows\\CurrentVersion\\Run")
    private static let name = wide("SpaType")
    private static let currentUser = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))  // HKEY_CURRENT_USER

    static var isOn: Bool {
        get {
            var size: DWORD = 0
            return RegGetValueW(currentUser, key, name, DWORD(0x2), nil, nil, &size) == 0  // RRF_RT_REG_SZ
        }
        set {
            if newValue {
                var buffer = [WCHAR](repeating: 0, count: 1024)
                let length = Int(GetModuleFileNameW(nil, &buffer, DWORD(buffer.count)))
                let command = wide("\"" + String(decoding: buffer.prefix(length), as: UTF16.self) + "\"")
                RegSetKeyValueW(currentUser, key, name, DWORD(1), command, DWORD(command.count * 2))  // REG_SZ
            } else {
                RegDeleteKeyValueW(currentUser, key, name)
            }
        }
    }
}
