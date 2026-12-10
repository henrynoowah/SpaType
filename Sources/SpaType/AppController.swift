import AppKit
import ApplicationServices
import Carbon
import SpaTypeCore

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let catalog = InputSourceCatalog()
    private lazy var engine = Engine(layoutRenderer: catalog, judge: SpellJudge())
    private let monitor = KeyMonitor()
    private let panel = SuggestionPanel()
    private let corrector = Corrector()
    private let updater = Updater()

    private var statusItem: NSStatusItem!
    private var enabled = true
    private var frontmostBundleID: String?
    private var pendingShow: DispatchWorkItem?
    /// Fires when typing pauses mid-word, so a lone "spa" can be fixed before Enter.
    private var pauseWork: DispatchWorkItem?
    private var pausedSuggestion: Suggestion?
    private let pauseDelay: TimeInterval = 0.35

    // AI second opinion: the keys of the current line (one source), and a counter that makes stale answers drop.
    private var lineStrokes: [KeyStroke] = []
    private var lineSource: SourceDescriptor?
    private var aiWork: DispatchWorkItem?
    /// The menu bar says an input method (한) is on, but the app is actually getting plain letters — a switch
    /// the app never picked up. While set, keys are judged as typed through this layout instead.
    private var staleActual: SourceDescriptor?
    private var staleHits = 0
    private var aiGeneration = 0
    /// The Apple model's spelling fix for the run's finished words, applied while the run still starts with them.
    private var aiFix: (raw: String, fixed: String)?
    /// One fix request at a time; bumping the generation (run dropped) makes a late answer drop.
    private var aiFixRunning = false
    private var aiFixQueued = false
    private var aiFixGeneration = 0
    /// Typing stopped for `Prefs.typoFixDelay`: the word being typed counts as finished, and the model is asked.
    private var typingPaused = false
    private var typoFixWork: DispatchWorkItem?

    /// Already-typed text the user selected that reads as the wrong source: shown in the panel, Tab replaces it.
    private var selection: Suggestion?
    private var selectionWork: DispatchWorkItem?
    // Tab (and Enter, per Settings) accepts the suggestion; we also swallow the matching key-up.
    private var swallowedUpKey: UInt16?
    /// What puts the last auto-conversion back, while Backspace would still mean "not that" (nothing typed since).
    private var undo: Suggestion?
    /// Keys held back while a correction runs (their key-ups are swallowed too).
    private var heldKeys: Set<UInt16> = []

    /// Apps where "gibberish" is usually intentional (shells, editors, password managers).
    private let excludedBundlePrefixes = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.microsoft.VSCode", "com.jetbrains.",
        "dev.warp.", "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "dev.zed.", "com.todesktop.230313mzl4w4u92",
        "com.1password.", "com.agilebits.", "com.bitwarden.",
    ]

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.registerDefaults()
        catalog.reload()
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        setUpStatusItem()
        observeSystem()

        monitor.handler = { [weak self] type, event in
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let flags = event.flags
            if keyCode == FastSwitch.keyCode, type == .keyDown || type == .keyUp, Prefs.fastSwitch != nil {
                if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { self?.fastSwitch() }
                return true
            }
            if self?.holdDuringCorrection(type: type, keyCode: keyCode, flags: flags) == true { return true }
            // The tap delivers on the main run loop. Handle each key right here, in order, so that by the
            // time Tab arrives the engine has seen every key typed before it.
            if self?.interceptAcceptKey(type: type, keyCode: keyCode, flags: flags) == true { return true }
            let autorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if self?.interceptUndo(type: type, keyCode: keyCode, flags: flags, autorepeat: autorepeat) == true { return true }
            if type != .keyUp { self?.handle(type: type, keyCode: keyCode, flags: flags) }
            if type == .leftMouseUp || (type == .keyUp && Self.selectsText(keyCode, flags)) { self?.scheduleSelectionCheck() }
            return false
        }
        startWhenPermitted(prompt: true)
        FastSwitch.apply(Prefs.fastSwitch)

        if Prefs.aiJudge || Prefs.typoFix.usesAI { AIJudge.prewarm() }
        updater.check { [weak self] _ in self?.refreshIcon() }
        Timer.scheduledTimer(withTimeInterval: 86_400, repeats: true) { [weak self] _ in
            self?.updater.check { _ in self?.refreshIcon() }
        }
    }

    /// Leave the right ⌘ / Caps Lock working as before once SpaType isn't there to turn F19 into a switch.
    func applicationWillTerminate(_ notification: Notification) {
        if Prefs.fastSwitch != nil { FastSwitch.apply(nil) }
    }

    /// The fast-switch key went down: switch now instead of on release, like pressing the shortcut by hand.
    private func fastSwitch() {
        if let hotkey = Corrector.previousSourceHotkey() {
            Corrector.press(hotkey.keyCode, modifiers: hotkey.flags, source: CGEventSource(stateID: .privateState))
        } else if let other = catalog.sources.first(where: { $0.id != catalog.current?.id }) {
            catalog.select(other)   // the shortcut is turned off in System Settings
        }
    }

    private func startWhenPermitted(prompt: Bool) {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if prompt, !CGPreflightListenEventAccess() { CGRequestListenEventAccess() }
        if trusted, monitor.start() {
            updateStatusTitle()
            return
        }
        updateStatusTitle()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.startWhenPermitted(prompt: false)
        }
    }

    private func observeSystem() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
            [weak self] note in
            guard let self else { return }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self.frontmostBundleID = app?.bundleIdentifier
            if let pid = app?.processIdentifier { CaretLocator.enableAccessibility(for: pid) }
            self.clearStale()
            self.resetAll()
        }

        // .deliverImmediately: AppKit suspends distributed notifications for inactive apps, and a menu bar
        // app is always inactive, so the default (.coalesce) would deliver these late, in batches.
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(
            self, selector: #selector(selectedSourceChanged),
            name: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, suspensionBehavior: .deliverImmediately
        )
        distributed.addObserver(
            self, selector: #selector(enabledSourcesChanged),
            name: NSNotification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
            object: nil, suspensionBehavior: .deliverImmediately
        )
    }

    /// The user switched by hand (e.g. noticed the gibberish) — our bookkeeping is stale.
    @objc private func selectedSourceChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.corrector.isBusy else { return }
            // Our own switch, reported late: the auto-conversion can still be undone.
            let ours = self.undo.flatMap { $0.from.id == self.catalog.current?.id ? $0 : nil }
            self.clearStale()
            self.resetAll()
            self.undo = ours
        }
    }

    @objc private func enabledSourcesChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.catalog.reload()
            self?.resetAll()
        }
    }

    // MARK: - Event handling

    private func handle(type: CGEventType, keyCode: UInt16, flags: CGEventFlags) {
        guard enabled, !corrector.isBusy else { return }
        switch type {
        case .keyDown: handleKeyDown(keyCode, flags)
        default: resetAll()   // mouse click: caret probably moved
        }
    }

    private func handleKeyDown(_ keyCode: UInt16, _ flags: CGEventFlags) {
        pauseWork?.cancel()
        pausedSuggestion = nil
        cancelAI()
        typoFixWork?.cancel()
        typingPaused = false
        engine.config.spellFix = Prefs.typoFix.usesSpell

        if IsSecureEventInputEnabled() || isExcludedApp { resetAll(); return }
        if keyCode == USLayout.delete {
            engine.backspace()
            _ = lineStrokes.popLast()
            if !engine.hasRun, !engine.isLongWord { hidePanel() }
            schedulePause()
            return
        }
        let shortcutModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
        if (keyCode == 36 || keyCode == 76), flags.intersection(shortcutModifiers).isEmpty {
            engine.lineBreak()   // Return / keypad Enter: keep "wrong source" in mind for the next line
            lineStrokes = []
            hidePanel()
            return
        }
        if !flags.intersection(shortcutModifiers).isEmpty || !USLayout.isTextKey(keyCode) {
            resetAll()   // shortcuts, arrows, return, tab, esc …
            return
        }
        guard let reported = catalog.current, let current = currentSource, catalog.sources.count > 1 else {
            resetAll(); return
        }

        let stroke = KeyStroke(keyCode: keyCode, shift: flags.contains(.maskShift))
        if lineSource != current { lineStrokes = [] }
        lineSource = current
        lineStrokes.append(stroke)
        judge(engine.type(stroke, current: current, alternatives: catalog.sources))
        if reported.kind == .korean2Set, staleActual == nil, let typed = stroke.ascii, typed.isLetter {
            // Let the app draw the key, then look at what actually landed before the caret.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.checkStale(stroke: stroke, typed: typed, reported: reported)
            }
        }
    }

    /// What to do after the engine has seen a key.
    private func judge(_ suggestion: Suggestion?) {
        if let suggestion {
            if shouldAutoConvert(suggestion) {
                apply(suggestion, undoable: true)   // keys typed from here on are held and replayed after the fix
            } else {
                scheduleShow()
            }
        } else {
            if !engine.hasRun, !engine.isLongWord { hidePanel() }
            // Mid-word inside a run (or a long word) the panel stays up; either way, re-judge.
            schedulePause()
        }
    }

    /// The source keys are really going through: the reported one, unless the app missed a switch.
    private var currentSource: SourceDescriptor? { staleActual ?? catalog.current }

    /// With 한 on, a letter key should leave Hangul before the caret. The plain letter twice in a row means
    /// the app is really in a layout (ABC): judge the line again as typed there, so the gibberish is caught.
    private func checkStale(stroke: KeyStroke, typed: Character, reported: SourceDescriptor) {
        guard staleActual == nil, catalog.current == reported, !corrector.isBusy,
              let before = CaretLocator.characterBeforeCaret()
        else { return }
        guard before == typed,
              let actual = catalog.sources.first(where: { $0.kind == .layout && catalog.render([stroke], in: $0) == String(typed) })
        else { staleHits = 0; return }
        staleHits += 1
        guard staleHits >= 2 else { return }
        log.debug("app is typing \(actual.id, privacy: .public) while the menu bar says \(reported.id, privacy: .public)")
        staleActual = actual
        lineSource = actual
        engine.reset()
        var last: Suggestion?
        for key in lineStrokes { last = engine.type(key, current: actual, alternatives: catalog.sources) }
        judge(last)
    }

    private func clearStale() {
        staleActual = nil
        staleHits = 0
    }

    /// A wrong-source run long enough (per Settings) is converted at the word boundary without Tab.
    private func shouldAutoConvert(_ suggestion: Suggestion) -> Bool { Prefs.autoConvert.shouldConvert(suggestion) }

    /// While a correction is typing, the user's keys would land in the middle of it (and in the old source):
    /// hold them, and the corrector replays them once it's done. Shortcuts pass through.
    private func holdDuringCorrection(type: CGEventType, keyCode: UInt16, flags: CGEventFlags) -> Bool {
        if type == .keyUp { return heldKeys.remove(keyCode) != nil }
        guard type == .keyDown, corrector.isBusy,
              flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        else { return false }
        heldKeys.insert(keyCode)
        corrector.enqueue(KeyStroke(keyCode: keyCode, shift: flags.contains(.maskShift)))
        return true
    }

    /// Called synchronously from the event tap (main thread). Swallows Tab / Enter only while a suggestion is showing.
    private func interceptAcceptKey(type: CGEventType, keyCode: UInt16, flags: CGEventFlags) -> Bool {
        let isEnter = keyCode == 36 || keyCode == 76
        guard keyCode == USLayout.tab || (isEnter && Prefs.enterAccepts) else { return false }
        if type == .keyUp {
            defer { if swallowedUpKey == keyCode { swallowedUpKey = nil } }
            return swallowedUpKey == keyCode
        }
        // No modifiers: Shift+Enter stays a plain newline in chat apps.
        guard type == .keyDown, enabled, !corrector.isBusy,
              flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty,
              panel.isVisible, let accepted = acceptableSuggestion()
        else { return false }
        swallowedUpKey = keyCode
        // A selection is replaced as it is; Enter doesn't add a line break after it.
        let replacesSelection = selection != nil
        // Enter ends the word being typed, so it can be spell-fixed too.
        let suggestion = isEnter && !replacesSelection ? withAIFix(engine.finishingWord(accepted)) : accepted
        // Capture the suggestion now; apply it after the tap callback returns. Enter is then replayed
        // after the fix (through the corrector's held-key queue), so a chat message goes out corrected.
        DispatchQueue.main.async { [weak self] in
            self?.apply(suggestion)
            if isEnter, !replacesSelection { self?.corrector.enqueue(KeyStroke(keyCode: keyCode, shift: false)) }
        }
        return true
    }

    /// Backspace as the first key after an auto-conversion puts it back, like undoing an autocorrection.
    /// Only after auto-conversion: after Tab the user chose the fix, so Backspace means editing it.
    private func interceptUndo(type: CGEventType, keyCode: UInt16, flags: CGEventFlags, autorepeat: Bool) -> Bool {
        if type == .keyUp {
            guard keyCode == USLayout.delete, swallowedUpKey == keyCode else { return false }
            swallowedUpKey = nil
            return true
        }
        guard let undo else { return false }
        self.undo = nil   // any other key or click: the chance is gone
        guard type == .keyDown, keyCode == USLayout.delete, !autorepeat, enabled, !corrector.isBusy,
              flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
        else { return false }
        swallowedUpKey = keyCode
        DispatchQueue.main.async { [weak self] in self?.apply(undo) }
        return true
    }

    private func apply(_ suggestion: Suggestion, undoable: Bool = false) {
        guard !corrector.isBusy else { return }
        hidePanel()
        engine.reset()
        lineStrokes = []
        corrector.apply(suggestion, catalog: catalog) { [weak self] keysFollowed in
            guard let self else { return }
            self.clearStale()   // the corrector re-synced the app with the switch
            self.engine.reset()
            // Keys typed during the fix landed after it: Backspace would then mean one of those.
            if undoable, !keysFollowed { self.undo = self.engine.undoing(suggestion) }
        }
    }

    /// What accepting would do right now, computed from the engine's current state (not from what the
    /// panel happened to show last), so a just-typed key is never left out or left behind.
    private func acceptableSuggestion() -> Suggestion? {
        if let selection { return selection }
        return engineSuggestion().map(withTypoFixes)
    }

    /// The suggestion before any pause-time fixes.
    private func engineSuggestion() -> Suggestion? {
        if let run = engine.currentSuggestion(includingCurrentWord: true) { return run }
        if let current = currentSource,
           let live = engine.pauseSuggestion(current: current, alternatives: catalog.sources) {
            return live
        }
        return pausedSuggestion
    }

    /// Once typing has paused, the word being typed is fixed too; then the model's fix goes on top.
    private func withTypoFixes(_ suggestion: Suggestion) -> Suggestion {
        withAIFix(typingPaused ? engine.finishingWord(suggestion) : suggestion)
    }

    private func withAIFix(_ suggestion: Suggestion) -> Suggestion {
        guard let fix = aiFix else { return suggestion }
        return suggestion.applyingFix(of: fix.raw, as: fix.fixed)
    }

    private var isExcludedApp: Bool {
        guard let id = frontmostBundleID else { return false }
        return excludedBundlePrefixes.contains { id.hasPrefix($0) }
    }

    // MARK: - Selected text

    /// Shift+arrows / Home / End / Page keys, or ⌘A: the key-up after a keyboard selection.
    private static func selectsText(_ keyCode: UInt16, _ flags: CGEventFlags) -> Bool {
        let moves: Set<UInt16> = [123, 124, 125, 126, 115, 119, 116, 121]
        return (flags.contains(.maskShift) && moves.contains(keyCode)) || (flags.contains(.maskCommand) && keyCode == 0)
    }

    /// The app updates its selection after the mouse-up / key-up: look a beat later.
    private func scheduleSelectionCheck() {
        selectionWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.checkSelection() }
        selectionWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Selected text typed in the wrong source ("dltkdgks"): show what it should be; Tab replaces it.
    /// Read as typed in a plain layout (the current one first), judged like typing.
    /// ponytail: plain layouts only; selected Hangul back to English needs syllable → key decomposition.
    private func checkSelection() {
        guard enabled, !corrector.isBusy, !panel.isVisible, !IsSecureEventInputEnabled(), !isExcludedApp,
              let current = currentSource, catalog.sources.count > 1,
              let text = CaretLocator.selectedText(), text.count <= 200, !text.contains(where: \.isNewline)
        else { return }
        let layouts = catalog.sources.filter { $0.kind == .layout }
        for from in layouts.filter({ $0 == current }) + layouts.filter({ $0 != current }) {
            guard let strokes = KeyStroke.strokes(for: text, in: from, renderer: catalog),
                  let found = engine.selectionSuggestion(for: strokes, from: from, alternatives: catalog.sources)
            else { continue }
            // With 한 already on, typed text would go through the IME: replay the keys through it instead.
            let suggestion = found.replacingSelection(replayingKeys: current.kind != .layout)
            selection = suggestion
            panel.show(suggestion, near: CaretLocator.selectionRect() ?? CaretLocator.caretRect())
            return
        }
    }

    // MARK: - Panel

    private func scheduleShow() {
        pendingShow?.cancel()
        // Wait a beat so the app has drawn the space and the caret position is current.
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.engine.currentWord.isEmpty,
                  let suggestion = self.engine.currentSuggestion() else { return }
            self.show(suggestion)
        }
        pendingShow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: work)
    }

    private func schedulePause() {
        pauseWork?.cancel()
        // Follow every keystroke instead of waiting once we know the user is in the wrong source,
        // or when a long first word is being typed without spaces. The short beat lets the app draw the
        // key first, so the caret position we read is current.
        let delay = engine.isHot || engine.isLongWord ? 0.03 : pauseDelay
        let work = DispatchWorkItem { [weak self] in
            guard let self, let current = self.currentSource else { return }
            guard let suggestion = self.engine.pauseSuggestion(current: current, alternatives: self.catalog.sources) else {
                if !self.engine.hasRun {
                    self.hidePanel()   // the growing word stopped looking wrong
                    self.scheduleAIJudge(current: current)
                }
                return
            }
            self.pausedSuggestion = suggestion
            self.show(suggestion)
        }
        pauseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// The engine found nothing: once typing has really paused, let the on-device model look at the whole line.
    /// It only suggests (panel + Tab/Enter); it never auto-converts.
    private func scheduleAIJudge(current: SourceDescriptor) {
        cancelAI()
        let words = lineStrokes.split(whereSeparator: \.isSpace)
        guard Prefs.aiJudge, current.kind == .layout, lineSource == current,
              words.count >= 2 || lineStrokes.filter({ !$0.isSpace }).count >= 6
        else { return }
        let generation = aiGeneration
        let line = lineStrokes
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let options = self.catalog.sources.filter { $0.language != current.language }
                .map { self.engine.suggestion(for: line, from: current, target: $0) }
            guard let first = options.first else { return }
            let readings = [first.original] + options.map(\.preview)
            Task { @MainActor [weak self] in
                guard let index = await AIJudge.pick(readings), index > 0,
                      let self, self.aiGeneration == generation, !self.corrector.isBusy
                else { return }
                let suggestion = options[index - 1]
                self.pausedSuggestion = suggestion
                self.panel.show(suggestion, near: CaretLocator.caretRect())
            }
        }
        aiWork = work
        // The pause item may have fired after only a beat (long words); the model waits for a real pause.
        DispatchQueue.main.asyncAfter(deadline: .now() + pauseDelay, execute: work)
    }

    /// Shows an engine suggestion; once typing pauses, the word being typed is fixed too and the model is asked.
    private func show(_ suggestion: Suggestion) {
        panel.show(withTypoFixes(suggestion), near: CaretLocator.caretRect(), aiNote: aiNote)
        typoFixWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.typingPaused = true
            self.requestAIFix()
            self.refreshPanel()
        }
        typoFixWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Prefs.typoFixDelay, execute: work)
    }

    /// The model is checking, or has checked exactly what's shown and changed nothing (fixed words show in green).
    private var aiNote: String? {
        if aiFixRunning { return "AI 확인 중" }
        guard let fix = aiFix, fix.raw == fix.fixed, let base = engineSuggestion(),
              engine.finishingWord(base).replacement == fix.raw
        else { return nil }
        return "AI 확인 완료"
    }

    private func refreshPanel() {
        guard panel.isVisible, let current = acceptableSuggestion() else { return }
        panel.show(current, near: CaretLocator.caretRect(), aiNote: aiNote)
    }

    /// Asks the model about everything typed so far, once typing has paused. One request at a time: an answer
    /// (about half a second) is applied word by word even if typing went on, and a pause that came while it was
    /// running asks again when it returns.
    private func requestAIFix() {
        guard Prefs.typoFix.usesAI, !corrector.isBusy, let base = engineSuggestion(), base.typesText else { return }
        guard !aiFixRunning else { aiFixQueued = true; return }
        let raw = engine.finishingWord(base).replacement
        guard raw != aiFix?.raw else { return }
        let trailing = String(raw.reversed().prefix(while: \.isWhitespace).reversed())
        let generation = aiFixGeneration
        aiFixRunning = true
        Task { @MainActor [weak self] in
            let fixed = await AIJudge.fix(String(raw.dropLast(trailing.count)))
            guard let self else { return }
            self.aiFixRunning = false
            if self.aiFixGeneration == generation, !self.corrector.isBusy {
                // No fix for the longer text still keeps an earlier fix of its finished words.
                let unchanged = self.aiFix.flatMap { old in
                    let head = Suggestion.finishedWords(old.raw)
                    return raw.hasPrefix(head) ? Suggestion.finishedWords(old.fixed) + raw.dropFirst(head.count) : nil
                } ?? raw
                self.aiFix = (raw, fixed.map { $0 + trailing } ?? unchanged)
            }
            if self.aiFixQueued {
                self.aiFixQueued = false
                self.requestAIFix()
            }
            self.refreshPanel()
        }
    }

    private func cancelAI() {
        aiWork?.cancel()
        aiWork = nil
        aiGeneration += 1
    }

    private func hidePanel() {
        selection = nil
        selectionWork?.cancel()
        selectionWork = nil
        cancelAI()
        pendingShow?.cancel()
        pendingShow = nil
        pauseWork?.cancel()
        pauseWork = nil
        pausedSuggestion = nil
        aiFix = nil
        aiFixGeneration += 1
        aiFixQueued = false
        typoFixWork?.cancel()
        typingPaused = false
        panel.hide()
    }

    private func resetAll() {
        undo = nil
        lineStrokes = []
        engine.reset()
        hidePanel()
    }

    // MARK: - Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        statusItem.button?.image = MenuBarIcon.make()
        updateStatusTitle()
    }

    /// Dims the menu bar icon while detection is paused or permissions are missing.
    /// A dot on the icon while a newer release is waiting; installing relaunches the app, which clears it.
    private func refreshIcon() {
        statusItem?.button?.image = MenuBarIcon.make(badge: updater.available != nil)
    }

    private func updateStatusTitle() {
        let active = enabled && monitor.isRunning
        statusItem?.button?.appearsDisabled = !active
        statusItem?.button?.toolTip = active ? "SpaType" : "SpaType (일시정지 또는 권한 필요)"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let toggle = NSMenuItem(title: enabled ? "감지 일시정지" : "감지 다시 시작", action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)
        menu.addItem(.separator())

        let header = NSMenuItem(title: "감지하는 입력 소스", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        for source in catalog.sources {
            let item = NSMenuItem(title: "   \(source.displayName)  (\(source.language))", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        if catalog.sources.count < 2 {
            let warn = NSMenuItem(title: "   지원되는 입력 소스가 2개 이상 필요해요", action: nil, keyEquivalent: "")
            warn.isEnabled = false
            menu.addItem(warn)
        }
        menu.addItem(.separator())

        if !AXIsProcessTrusted() || !monitor.isRunning {
            let permission = NSMenuItem(title: "손쉬운 사용 권한 필요 — 설정 열기…", action: #selector(openPrivacySettings), keyEquivalent: "")
            permission.target = self
            menu.addItem(permission)
            menu.addItem(.separator())
        }

        let settings = NSMenuItem(title: "설정…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let update: NSMenuItem
        if updater.isInstalling {
            update = NSMenuItem(title: "업데이트 설치 중…", action: nil, keyEquivalent: "")
            update.isEnabled = false
        } else if let release = updater.available {
            update = NSMenuItem(title: "SpaType \(release.version) 설치…", action: #selector(installUpdate), keyEquivalent: "")
        } else {
            update = NSMenuItem(title: "업데이트 확인 (현재 \(updater.currentVersion))", action: #selector(checkForUpdate), keyEquivalent: "")
        }
        update.target = self
        menu.addItem(update)

        let quit = NSMenuItem(title: "SpaType 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc private func toggleEnabled() {
        enabled.toggle()
        resetAll()
        updateStatusTitle()
    }

    @objc private func openSettings() {
        SettingsWindow.show()
    }

    @objc private func checkForUpdate() {
        updater.check { [weak self] release in
            self?.refreshIcon()
            if release != nil {
                self?.installUpdate()
            } else {
                Self.alert("최신 버전이에요", "SpaType \(self?.updater.currentVersion ?? "") 을(를) 쓰고 있어요.")
            }
        }
    }

    @objc private func installUpdate() {
        guard let release = updater.available else { return }
        NSApp.activate(ignoringOtherApps: true)
        let confirm = NSAlert()
        confirm.messageText = "SpaType \(release.version) 설치"
        confirm.informativeText = "새 버전을 받아 설치하고 다시 실행해요."
        confirm.addButton(withTitle: "설치")
        confirm.addButton(withTitle: "릴리즈 노트 보기")
        confirm.addButton(withTitle: "취소")
        switch confirm.runModal() {
        case .alertFirstButtonReturn:
            updater.install(release) { error in
                if Self.alert("업데이트하지 못했어요", error.localizedDescription, extra: "릴리즈 페이지 열기") {
                    NSWorkspace.shared.open(release.pageURL)
                }
            }
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(release.pageURL)
        default:
            break
        }
    }

    /// Returns true if the extra button was clicked.
    @discardableResult
    private static func alert(_ title: String, _ text: String, extra: String? = nil) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "확인")
        if let extra { alert.addButton(withTitle: extra) }
        return alert.runModal() == .alertSecondButtonReturn
    }

    @objc private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
