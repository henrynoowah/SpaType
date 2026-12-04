import Foundation
import SpaTypeCore
import WinSDK

let version = "0.1.0-beta.1"

/// Created by main before the hooks are installed; the C callbacks below reach it through this global.
let controller = Controller()

/// Routes keys to the engine, shows the panel, applies a suggestion on Tab, and runs the tray icon.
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

    var enabled = true
    /// The mode keys are going through, read from the IME at the start of each word.
    private var current: SourceDescriptor?
    private var pausedSuggestion: Suggestion?
    private var excludedApp = false
    private var swallowTabUp = false

    /// Terminals, editors and password managers, as on the Mac (`AppController.excludedBundlePrefixes`).
    private let excludedApps: Set<String> = [
        "windowsterminal.exe", "cmd.exe", "powershell.exe", "pwsh.exe", "conhost.exe", "openconsole.exe", "mintty.exe",
        "code.exe", "cursor.exe", "windsurf.exe", "zed.exe", "devenv.exe", "idea64.exe", "pycharm64.exe",
        "webstorm64.exe", "goland64.exe", "rider64.exe", "clion64.exe", "studio64.exe",
        "1password.exe", "keepass.exe", "keepassxc.exe", "bitwarden.exe",
    ]

    enum Message {
        static let key = UINT(WM_APP) + 1, accept = UINT(WM_APP) + 2, tray = UINT(WM_APP) + 3
    }
    enum Timer {
        static let show: UINT_PTR = 1, pause: UINT_PTR = 2
    }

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
        focusChanged()
        Diagnostics.log("SpaType \(version) started, spell checker \(judge.isAvailable ? "ok" : "missing")")
    }

    // MARK: Hook (synchronous: decides only whether Tab is ours)

    /// Called for every key system-wide, so it only posts the key and returns. True swallows the key.
    func keyboard(down: Bool, vk: UInt32, ours: Bool) -> Bool {
        if ours { return false }  // our own SendInput; other injected keys (remapped 한/영) go on like typed ones
        if vk == UInt32(Key.tab) {
            if !down {
                defer { swallowTabUp = false }
                return swallowTabUp
            }
            guard enabled, panel.isVisible, !isDown(0x10), !isDown(0x11), !isDown(0x12), !isDown(0x5B) else { return false }
            // What gets applied is worked out once the keys posted before this Tab have reached the engine.
            swallowTabUp = true
            PostMessageW(window, Message.accept, 0, 0)
            return true
        }
        if down {
            let shortcut = isDown(0x11) || isDown(0x12) || isDown(0x5B) || isDown(0x5C)
            let flags = (isDown(0x10) ? 1 : 0) | (shortcut ? 2 : 0)
            PostMessageW(window, Message.key, WPARAM(vk), LPARAM(flags))
        }
        return false
    }

    // MARK: Keys → engine (mirrors AppController.handleKeyDown on the Mac)

    func handleKey(vk: UInt32, flags: Int) {
        KillTimer(window, Timer.pause)
        pausedSuggestion = nil
        guard enabled, !Key.modifiers.contains(vk) else { return }
        let shortcut = flags & 2 != 0

        if excludedApp || Focus.isPasswordField { resetAll(); return }
        if vk == UInt32(Key.back) {
            engine.backspace()
            if !engine.hasRun, !engine.isLongWord { panel.hide() }
            schedulePause()
            return
        }
        if vk == Key.enter, !shortcut {
            engine.lineBreak()  // keep "wrong source" in mind for the next line
            panel.hide()
            return
        }
        guard !shortcut, let stroke = Key.stroke(vk: vk, shift: flags & 1 != 0) else {
            resetAll()  // shortcuts, arrows, Esc, 한/영, 한자 …
            return
        }
        if engine.currentWord.isEmpty {
            // A new word: read the mode now. It can't change mid-word without a key or click that resets anyway.
            let mode = Focus.koreanLayout ? Focus.hangulMode() : nil
            let source = mode.map { $0 ? korean : english }
            if source != current { Diagnostics.log("mode \(source?.displayName ?? "unknown") in \(Focus.exeName())") }
            current = source
        }
        guard let current else { resetAll(); return }
        judge(engine.type(stroke, current: current, alternatives: sources))
    }

    private func judge(_ suggestion: Suggestion?) {
        if suggestion != nil {
            SetTimer(window, Timer.show, 40, nil)  // let the app draw the space so the caret is current
        } else {
            if !engine.hasRun, !engine.isLongWord { panel.hide() }
            schedulePause()
        }
    }

    private func schedulePause() {
        // Every keystroke once we know the user is in the wrong mode, or for a long word without spaces.
        SetTimer(window, Timer.pause, engine.isHot || engine.isLongWord ? 30 : 350, nil)
    }

    func timerFired(_ id: UINT_PTR) {
        KillTimer(window, id)
        guard enabled else { return }
        if id == Timer.show {
            guard engine.currentWord.isEmpty, let suggestion = engine.currentSuggestion() else { return }
            show(suggestion)
        } else if id == Timer.pause {
            guard let current, let suggestion = engine.pauseSuggestion(current: current, alternatives: sources) else {
                if !engine.hasRun { panel.hide() }
                return
            }
            pausedSuggestion = suggestion
            show(suggestion)
        }
    }

    private func show(_ suggestion: Suggestion) {
        var cursor = POINT()
        GetCursorPos(&cursor)
        // ponytail: no caret in Chrome/Electron → near the mouse; UI Automation's TextPattern would find it.
        panel.show(suggestion.preview, near: Focus.caret() ?? POINT(x: cursor.x, y: cursor.y + 16))
    }

    // MARK: Accept

    func accept() {
        let suggestion = engine.currentSuggestion(includingCurrentWord: true)
            ?? current.flatMap { engine.pauseSuggestion(current: $0, alternatives: sources) }
            ?? pausedSuggestion
        guard let suggestion, panel.isVisible else {
            send(press(Key.tab))  // the panel went away before we got here: give the app its Tab back
            return
        }
        resetAll()
        apply(suggestion)
    }

    /// Delete what's on screen, put the intended text in, and leave the IME in the intended mode — in one batch.
    /// The mode is set through the IME first (immediate, unlike the queued batch); pressing 한/영 is the fallback.
    private func apply(_ suggestion: Suggestion) {
        let toKorean = suggestion.typesText
        let viaIME = Focus.setHangulMode(toKorean)
        let toggle = viaIME ? [] : press(Key.hangul)
        let deletes = Array(repeating: press(Key.back), count: suggestion.deleteCount).flatMap { $0 }
        var inputs: [INPUT] = []
        if toKorean {
            // From 영: type the finished text directly (Unicode lands as-is in 한). A syllable still being
            // composed (accepted mid-word) goes through the IME afterwards so the next key can join it.
            inputs += deletes + typing(suggestion.replacement) + toggle + presses(suggestion.tailReplay)
        } else {
            // From 한: leaving 한 first also commits the syllable being composed (Backspace inside a
            // composition would only remove one jamo); then delete and replay the keys in 영.
            inputs += toggle + deletes + presses(suggestion.replay)
        }
        send(inputs)
        current = nil
        Diagnostics.log("applied \(suggestion.from.displayName)→\(suggestion.target.displayName) via \(viaIME ? "ime" : "key"), \(suggestion.deleteCount) deleted, in \(Focus.exeName())")
    }

    // MARK: Resets

    func resetAll() {
        engine.reset()
        panel.hide()
        pausedSuggestion = nil
        current = nil
        KillTimer(window, Timer.show)
        KillTimer(window, Timer.pause)
    }

    func focusChanged() {
        resetAll()
        let exe = Focus.exeName()
        excludedApp = excludedApps.contains(exe)
    }
}

// MARK: C callbacks

private let keyboardHook: HOOKPROC = { code, wParam, lParam in
    if code == HC_ACTION, let event = UnsafeMutablePointer<KBDLLHOOKSTRUCT>(bitPattern: Int(lParam))?.pointee {
        let message = UINT(wParam)
        let down = message == UINT(WM_KEYDOWN) || message == UINT(WM_SYSKEYDOWN)
        let up = message == UINT(WM_KEYUP) || message == UINT(WM_SYSKEYUP)
        if (down || up), controller.keyboard(down: down, vk: event.vkCode, ours: event.dwExtraInfo == Key.ownInput) {
            return 1
        }
    }
    return CallNextHookEx(nil, code, wParam, lParam)
}

/// A click probably moved the caret.
private let mouseHook: HOOKPROC = { code, wParam, lParam in
    if code == HC_ACTION, [0x201, 0x204, 0x207].contains(UINT(wParam)) {  // L/R/M button down
        controller.resetAll()
    }
    return CallNextHookEx(nil, code, wParam, lParam)
}

private let focusHook: WINEVENTPROC = { _, _, _, _, _, _, _ in
    controller.focusChanged()
}

private let mainProc: WNDPROC = { window, message, wParam, lParam in
    switch message {
    case Controller.Message.key: controller.handleKey(vk: UInt32(wParam), flags: Int(lParam))
    case Controller.Message.accept: controller.accept()
    case Controller.Message.tray:
        if [0x202, 0x205].contains(UINT(lParam & 0xFFFF)) { Tray.showMenu(window) }  // left / right button up
    case UINT(WM_TIMER): controller.timerFired(UINT_PTR(wParam))
    case UINT(WM_COMMAND): Tray.command(Int(wParam & 0xFFFF))
    default: return DefWindowProcW(window, message, wParam, lParam)
    }
    return 0
}

// MARK: Tray

enum Tray {
    enum Item: Int {
        case toggle = 1, startAtLogin, diagnostics, openLog, releases, report, quit
    }

    static func add(_ window: HWND?) {
        var data = NOTIFYICONDATAW()
        data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        data.hWnd = window
        data.uID = 1
        data.uFlags = UINT(0x1 | 0x2 | 0x4)  // NIF_MESSAGE | NIF_ICON | NIF_TIP
        data.uCallbackMessage = Controller.Message.tray
        data.hIcon = icon()
        withUnsafeMutableBytes(of: &data.szTip) { buffer in
            let tip = Array("SpaType \(version)".utf16.prefix(buffer.count / 2 - 1)) + [0]
            tip.withUnsafeBytes { buffer.copyMemory(from: $0) }
        }
        Shell_NotifyIconW(DWORD(0), &data)  // NIM_ADD
        // ponytail: not re-added if Explorer restarts (TaskbarCreated); restart SpaType in that case.
    }

    static func remove(_ window: HWND?) {
        var data = NOTIFYICONDATAW()
        data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        data.hWnd = window
        data.uID = 1
        Shell_NotifyIconW(DWORD(2), &data)  // NIM_DELETE
    }

    /// SpaType.ico next to the exe, else the generic app icon.
    private static func icon() -> HICON? {
        var buffer = [WCHAR](repeating: 0, count: 1024)
        let length = Int(GetModuleFileNameW(nil, &buffer, DWORD(buffer.count)))
        let exe = String(decoding: buffer.prefix(length), as: UTF16.self)
        let folder = exe[..<(exe.lastIndex(of: "\\") ?? exe.endIndex)]
        let size = GetSystemMetrics(49)  // SM_CXSMICON
        if let handle = LoadImageW(nil, wide(folder + "\\SpaType.ico"), UINT(1), size, size, UINT(0x10)) {  // IMAGE_ICON, LR_LOADFROMFILE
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

        add("SpaType \(version) (베타)", nil, disabled: true)
        if !controller.judge.isAvailable { add("영어 맞춤법 검사기를 찾을 수 없어요", nil, disabled: true) }
        separator()
        add("켜기", .toggle, checked: controller.enabled)
        // From the Store, sign-in start is the package's startup task, which the user controls in Settings.
        if Package.isPackaged { add("로그인할 때 실행 설정…", .startAtLogin) } else { add("로그인할 때 실행", .startAtLogin, checked: StartAtLogin.isOn) }
        add("진단 기록 남기기", .diagnostics, checked: Diagnostics.enabled)
        if Diagnostics.enabled { add("진단 기록 열기", .openLog) }
        separator()
        if !Package.isPackaged { add("새 버전 확인…", .releases) }  // the Store updates it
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
        case .startAtLogin:
            if Package.isPackaged { open("ms-settings:startupapps") } else { StartAtLogin.isOn.toggle() }
        case .diagnostics: Diagnostics.enabled.toggle()
        case .openLog: open(Diagnostics.file.path)
        case .releases: open("https://github.com/henrynoowah/SpaType/releases")
        case .report: open("https://github.com/henrynoowah/SpaType/issues/new")
        case .quit:
            remove(controller.window)
            PostQuitMessage(0)
        case nil: break
        }
    }

    private static func open(_ target: String) {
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
