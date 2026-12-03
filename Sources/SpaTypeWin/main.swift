// Windows spike: checks the risky parts of a Windows port on a real PC before the app is built.
//
// Run SpaTypeWin.exe, then type in Notepad / Chrome / KakaoTalk / Word …
//   - every key logs the window class, keyboard layout, IME 한/영 mode and caret position
//   - F8 fixes the word just typed: English keys → Hangul, or Hangul → English
//     (Backspace × N → type the result as Unicode → press 한/영 so the next keys come out right)
// Everything is also appended to spatype-spike.log next to where it was started.
//
// ponytail: console + log only. Tray, suggestion panel and engine judging come once this checks out.
import Foundation
import SpaTypeCore
import WinSDK

_ = SetConsoleOutputCP(65001)  // UTF-8, so Hangul prints instead of mojibake on a cp949 console
let logFile = fopen("spatype-spike.log", "a")

func log(_ line: String) {
    print(line)
    if let logFile {
        fputs(line + "\n", logFile)
        fflush(logFile)
    }
}

// MARK: Keys

/// Windows virtual-key → the character on a US layout, so keys map onto SpaTypeCore's `KeyStroke`.
/// The low-level hook sees physical keys before the IME, so this holds in 한 mode too.
let vkCharacters: [UInt32: Character] = {
    var map: [UInt32: Character] = [
        0x20: " ", 0xBA: ";", 0xBB: "=", 0xBC: ",", 0xBD: "-", 0xBE: ".", 0xBF: "/", 0xC0: "`",
        0xDB: "[", 0xDC: "\\", 0xDD: "]", 0xDE: "'",
    ]
    for vk in UInt32(0x41)...0x5A { map[vk] = Character(Unicode.Scalar(vk + 0x20)!) }  // A–Z → a–z
    for vk in UInt32(0x30)...0x39 { map[vk] = Character(Unicode.Scalar(vk)!) }  // 0–9
    return map
}()

func stroke(vk: UInt32, shift: Bool) -> KeyStroke? {
    guard let character = vkCharacters[vk], let base = KeyStroke.from(ascii: String(character)).first else { return nil }
    return KeyStroke(keyCode: base.keyCode, shift: shift)
}

enum VK {
    static let back: UInt16 = 0x08, space: UInt32 = 0x20, hangul: UInt16 = 0x15, f8: UInt32 = 0x77
    /// Shift, Ctrl, Alt (both sides), Win, Caps Lock: don't end the word.
    static let modifiers: Set<UInt32> = [0x10, 0x11, 0x12, 0x14, 0x5B, 0x5C, 0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5]
}

func isDown(_ vk: Int32) -> Bool { GetAsyncKeyState(vk) < 0 }

// MARK: IME, layout, caret

/// Loaded at runtime so the build doesn't depend on imm.h being in the WinSDK module.
typealias ImmGetDefaultIMEWnd = @convention(c) (HWND?) -> HWND?
let immGetDefaultIMEWnd: ImmGetDefaultIMEWnd? = {
    guard let lib = LoadLibraryW(Array("imm32.dll".utf16) + [0]),
          let proc = GetProcAddress(lib, "ImmGetDefaultIMEWnd") else { return nil }
    return unsafeBitCast(proc, to: ImmGetDefaultIMEWnd.self)
}()

struct IMEState {
    let open: Bool
    let conversion: UInt
    /// IME_CMODE_HANGUL (= NATIVE) while the IME is open.
    var hangul: Bool { open && conversion & 1 != 0 }
}

func guiThreadInfo() -> GUITHREADINFO? {
    var info = GUITHREADINFO()
    info.cbSize = DWORD(MemoryLayout<GUITHREADINFO>.size)
    return GetGUIThreadInfo(0, &info) ? info : nil  // 0 = the foreground thread
}

/// Asks the focused window's IME through WM_IME_CONTROL — the usual cross-process way, and the part
/// most likely to misreport in modern (TSF) apps. That's what this spike is here to find out.
func imeState() -> IMEState? {
    guard let window = guiThreadInfo()?.hwndFocus ?? GetForegroundWindow(),
          let ime = immGetDefaultIMEWnd?(window) else { return nil }
    func control(_ command: WPARAM) -> UInt? {
        var result: DWORD_PTR = 0
        // WM_IME_CONTROL, SMTO_ABORTIFHUNG: never hang on a frozen app.
        let ok = SendMessageTimeoutW(ime, 0x283, command, 0, 0x2, 100, &result)
        return ok != 0 ? UInt(result) : nil
    }
    guard let open = control(0x5), let conversion = control(0x1) else { return nil }  // IMC_GETOPENSTATUS, IMC_GETCONVERSIONMODE
    return IMEState(open: open != 0, conversion: conversion)
}

func className(_ window: HWND?) -> String {
    var buffer = [WCHAR](repeating: 0, count: 256)
    let length = GetClassNameW(window, &buffer, 256)
    return String(decoding: buffer.prefix(Int(length)), as: UTF16.self)
}

func hex(_ value: UInt) -> String { "0x" + String(value, radix: 16) }

func caret() -> String {
    guard let info = guiThreadInfo(), let window = info.hwndCaret else { return "none" }
    var point = POINT(x: info.rcCaret.left, y: info.rcCaret.bottom)
    _ = ClientToScreen(window, &point)
    return "\(point.x),\(point.y)"
}

func describe() -> String {
    let foreground = GetForegroundWindow()
    let layout = GetKeyboardLayout(GetWindowThreadProcessId(foreground, nil))
    let ime = imeState().map { "ime=\($0.open ? "on" : "off") conv=\(hex($0.conversion)) → \($0.hangul ? "한" : "영")" } ?? "ime=?"
    return "[\(className(foreground))] layout=\(hex(UInt(bitPattern: layout) & 0xFFFF)) \(ime) caret=\(caret())"
}

// MARK: Correction

func keyPress(_ vk: UInt16) -> [INPUT] {
    [false, true].map { up in
        var input = INPUT()
        input.type = DWORD(1)  // INPUT_KEYBOARD
        input.ki.wVk = vk
        input.ki.dwFlags = up ? 0x2 : 0  // KEYEVENTF_KEYUP
        return input
    }
}

func typing(_ text: String) -> [INPUT] {
    text.utf16.flatMap { unit in
        [false, true].map { up in
            var input = INPUT()
            input.type = DWORD(1)
            input.ki.wScan = unit
            input.ki.dwFlags = 0x4 | (up ? 0x2 : 0)  // KEYEVENTF_UNICODE
            return input
        }
    }
}

func send(_ inputs: [INPUT]) {
    var inputs = inputs
    let sent = SendInput(UINT(inputs.count), &inputs, Int32(MemoryLayout<INPUT>.size))
    if sent != inputs.count { log("  SendInput sent \(sent)/\(inputs.count), error \(GetLastError())") }
}

/// Keys of the word being typed (reset by Space and any non-text key).
var word: [KeyStroke] = []

func fixWord() {
    guard !word.isEmpty else { return log("F8: no word typed") }
    let ime = imeState()
    let english = String(word.compactMap(\.ascii))
    let korean = Dubeolsik.compose(word).text
    if ime?.hangul == true {
        // 한 → 영: 한/영 first, which also commits the syllable still being composed
        // (Backspace inside a composition would only remove one jamo).
        log("F8 한→영: \(korean) → \(english)")
        send(keyPress(VK.hangul) + Array(repeating: keyPress(VK.back), count: korean.count).flatMap { $0 } + typing(english))
    } else {
        log("F8 영→한: \(english) → \(korean)\(ime == nil ? "  (IME state unknown, assumed 영)" : "")")
        send(Array(repeating: keyPress(VK.back), count: english.count).flatMap { $0 } + typing(korean) + keyPress(VK.hangul))
    }
    word = []
    _ = SetTimer(nil, 0, 250, nil)  // log the mode once the 한/영 press has landed
}

// MARK: Hook and message loop

let mainThread = GetCurrentThreadId()
let keyMessage = UINT(WM_APP) + 1
let fixMessage = UINT(WM_APP) + 2

/// Runs on every key system-wide, so it only posts to the loop and returns. Our own SendInput keys are skipped.
let hookProc: HOOKPROC = { code, wParam, lParam in
    if code == HC_ACTION, wParam == WPARAM(WM_KEYDOWN) || wParam == WPARAM(WM_SYSKEYDOWN),
       let event = UnsafeMutablePointer<KBDLLHOOKSTRUCT>(bitPattern: Int(lParam))?.pointee,
       event.flags & 0x10 == 0 {  // LLKHF_INJECTED
        if event.vkCode == VK.f8 {
            _ = PostThreadMessageW(mainThread, fixMessage, 0, 0)
            return 1  // swallow F8
        }
        let flags = (isDown(0x10) ? 1 : 0) | (isDown(0x11) || isDown(0x12) ? 2 : 0)  // Shift, Ctrl/Alt
        _ = PostThreadMessageW(mainThread, keyMessage, WPARAM(event.vkCode), LPARAM(flags))
    }
    return CallNextHookEx(nil, code, wParam, lParam)
}

func handleKey(vk: UInt32, flags: Int) {
    let shift = flags & 1 != 0, shortcut = flags & 2 != 0
    var note = ""
    if vk == UInt32(VK.back) {
        _ = word.popLast()
    } else if vk == VK.space {
        word = []
    } else if !shortcut, let stroke = stroke(vk: vk, shift: shift) {
        word.append(stroke)
    } else if !VK.modifiers.contains(vk) {
        if vk == UInt32(VK.hangul) { note = " (한/영 by hand)" }
        word = []
    }
    let keys = String(word.compactMap(\.ascii))
    log("key \(hex(UInt(vk)))\(note)  word=\"\(keys)\" (\(Dubeolsik.compose(word).text))  \(describe())")
}

let layoutCount = GetKeyboardLayoutList(0, nil)
var layouts = [HKL?](repeating: nil, count: Int(layoutCount))
_ = GetKeyboardLayoutList(layoutCount, &layouts)
log("SpaType Windows spike — installed layouts: \(layouts.map { hex(UInt(bitPattern: $0)) }.joined(separator: " "))")
log("imm32: \(immGetDefaultIMEWnd == nil ? "not loaded" : "ok"). Type somewhere, F8 fixes the last word, Ctrl+C here quits.")

if SetWindowsHookExW(WH_KEYBOARD_LL, hookProc, GetModuleHandleW(nil), 0) == nil {
    log("SetWindowsHookExW failed: \(GetLastError())")
    exit(1)
}

var message = MSG()
while GetMessageW(&message, nil, 0, 0) {
    switch message.message {
    case keyMessage: handleKey(vk: UInt32(message.wParam), flags: Int(message.lParam))
    case fixMessage: fixWord()
    case UINT(WM_TIMER):
        _ = KillTimer(nil, message.wParam)
        log("  after 한/영: \(describe())")
    default:
        TranslateMessage(&message)
        DispatchMessageW(&message)
    }
}
