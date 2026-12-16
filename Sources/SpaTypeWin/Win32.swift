import Foundation
import SpaTypeCore
import WinSDK

// MARK: Strings

/// UTF-16, NUL-terminated, for LPCWSTR parameters.
func wide(_ text: String) -> [WCHAR] { Array(text.utf16) + [0] }

/// A UTF-16 string that lives for the whole run (window class names).
func wideForever(_ text: String) -> UnsafePointer<WCHAR> {
    let units = wide(text)
    let pointer = UnsafeMutablePointer<WCHAR>.allocate(capacity: units.count)
    pointer.initialize(from: units, count: units.count)
    return UnsafePointer(pointer)
}

func rgb(_ r: UInt32, _ g: UInt32, _ b: UInt32) -> COLORREF { r | g << 8 | b << 16 }

// MARK: Keys

enum Key {
    static let back: UInt16 = 0x08, tab: UInt16 = 0x09, enter: UInt32 = 0x0D, shift: UInt16 = 0x10, hangul: UInt16 = 0x15
    /// VK_KANJI: 半角/全角 (Alt+` on US keyboards), the Microsoft Japanese IME's on/off.
    static let kanji: UInt16 = 0x19

    /// dwExtraInfo on everything we send, so the hook skips only our own input. Keys injected by remappers
    /// (PowerToys turning Caps Lock into 한/영) still reach it.
    static let ownInput: ULONG_PTR = 0x5350_5459  // "SPTY"

    /// Shift, Ctrl, left Alt, Win, Caps Lock: don't end the word on their own. Right Alt is left out on purpose:
    /// on many Korean keyboards it is the 한/영 key.
    static let modifiers: Set<UInt32> = [0x10, 0x11, 0x12, 0x14, 0x5B, 0x5C, 0xA0, 0xA1, 0xA2, 0xA3, 0xA4]

    /// VK_PROCESSKEY, VK_PACKET, and 0xFF (no key): never typed by the user, so they neither type nor end a word.
    static let ignored: Set<UInt32> = [0xE5, 0xE7, 0xFF]

    /// Virtual key → the character it types on a US layout. The low-level hook sees physical keys before the IME,
    /// so this holds in 한 mode too, and maps straight onto SpaTypeCore's `KeyStroke`.
    static let characters: [UInt32: Character] = {
        var map: [UInt32: Character] = [
            0x20: " ", 0xBA: ";", 0xBB: "=", 0xBC: ",", 0xBD: "-", 0xBE: ".", 0xBF: "/", 0xC0: "`",
            0xDB: "[", 0xDC: "\\", 0xDD: "]", 0xDE: "'",
        ]
        for vk in UInt32(0x41)...0x5A { map[vk] = Character(Unicode.Scalar(vk + 0x20)!) }  // A–Z → a–z
        for vk in UInt32(0x30)...0x39 { map[vk] = Character(Unicode.Scalar(vk)!) }  // 0–9
        return map
    }()

    static func stroke(vk: UInt32, shift: Bool) -> KeyStroke? {
        guard let character = characters[vk], let base = KeyStroke.from(ascii: String(character)).first else { return nil }
        return KeyStroke(keyCode: base.keyCode, shift: shift)
    }

    /// `KeyStroke.keyCode` → virtual key, for replaying keys through the IME.
    static let virtualKeys: [UInt16: UInt16] = {
        var map: [UInt16: UInt16] = [:]
        for (vk, character) in characters {
            if let stroke = KeyStroke.from(ascii: String(character)).first { map[stroke.keyCode] = UInt16(vk) }
        }
        return map
    }()
}

/// Shift / Ctrl / Alt … held right now. Called from the hook, where this already includes earlier key-downs.
func isDown(_ vk: Int32) -> Bool { GetAsyncKeyState(vk) < 0 }

// MARK: Sending input

func keyInput(_ vk: UInt16, up: Bool) -> INPUT {
    var input = INPUT()
    input.type = DWORD(1)  // INPUT_KEYBOARD
    input.ki.wVk = vk
    input.ki.wScan = WORD(truncatingIfNeeded: MapVirtualKeyW(UINT(vk), 0))  // MAPVK_VK_TO_VSC
    input.ki.dwFlags = up ? 0x2 : 0  // KEYEVENTF_KEYUP
    input.ki.dwExtraInfo = Key.ownInput
    return input
}

func press(_ vk: UInt16, shift: Bool = false) -> [INPUT] {
    let key = [keyInput(vk, up: false), keyInput(vk, up: true)]
    return shift ? [keyInput(Key.shift, up: false)] + key + [keyInput(Key.shift, up: true)] : key
}

/// The keys of `strokes`, as presses the IME composes exactly as if typed by hand.
/// Space goes without Shift: it types the same space, and Shift+Space is an IME shortcut (전자/반자 in the Microsoft
/// Korean IME, which turns English into ｗｉｄｅ letters; 한/영 with some settings). A space typed a beat before
/// Shift was let go (ㅆ then space) must not replay as that shortcut.
func presses(_ strokes: [KeyStroke]) -> [INPUT] {
    strokes.flatMap { stroke in
        Key.virtualKeys[stroke.keyCode].map { press($0, shift: stroke.shift && !stroke.isSpace) } ?? []
    }
}

/// `text` as Unicode characters (KEYEVENTF_UNICODE): lands as-is, whatever the IME mode.
func typing(_ text: String) -> [INPUT] {
    text.utf16.flatMap { unit in
        [false, true].map { up in
            var input = INPUT()
            input.type = DWORD(1)
            input.ki.wScan = unit
            input.ki.dwFlags = 0x4 | (up ? 0x2 : 0)
            input.ki.dwExtraInfo = Key.ownInput
            return input
        }
    }
}

/// One SendInput call: Windows inserts the whole batch without the user's keys landing in between.
func send(_ inputs: [INPUT]) {
    var inputs = inputs
    let sent = SendInput(UINT(inputs.count), &inputs, Int32(MemoryLayout<INPUT>.size))
    if sent != inputs.count { Diagnostics.log("SendInput sent \(sent)/\(inputs.count), error \(GetLastError())") }
}

// MARK: The focused window

enum Focus {
    static func threadInfo() -> GUITHREADINFO? {
        var info = GUITHREADINFO()
        info.cbSize = DWORD(MemoryLayout<GUITHREADINFO>.size)
        return GetGUIThreadInfo(0, &info) ? info : nil  // 0 = the foreground thread
    }

    static var window: HWND? { threadInfo()?.hwndFocus ?? GetForegroundWindow() }

    /// The foreground app's IME, from its keyboard layout: "ko" (Microsoft IME, 한/영 lives inside it), "ja"
    /// (Microsoft Japanese IME, あ/A), or nil for anything else.
    static var imeLanguage: String? {
        let layout = GetKeyboardLayout(GetWindowThreadProcessId(GetForegroundWindow(), nil))
        switch UInt(bitPattern: layout) & 0xFFFF {
        case 0x0412: return "ko"
        case 0x0411: return "ja"
        default: return nil
        }
    }

    /// Loaded at runtime: the IMM module isn't linked by default.
    private typealias GetDefaultIMEWnd = @convention(c) (HWND?) -> HWND?
    private static let getDefaultIMEWnd: GetDefaultIMEWnd? = {
        guard let lib = LoadLibraryW(wide("imm32.dll")), let proc = GetProcAddress(lib, "ImmGetDefaultIMEWnd") else { return nil }
        return unsafeBitCast(proc, to: GetDefaultIMEWnd.self)
    }()

    /// 한/あ (true) or 영/A (false) in the focused window, or nil when it can't be read (elevated or frozen app, no IME).
    /// Asked through WM_IME_CONTROL, the usual cross-process way.
    /// ponytail: some TSF apps may misreport; the Mac app double-checks against the caret, add that if betas report it.
    static func nativeMode() -> Bool? {
        guard let ime = imeWindow() else { return nil }
        // IMC_GETOPENSTATUS, IMC_GETCONVERSIONMODE (IME_CMODE_NATIVE = 1: 한글, or kana in Japanese)
        guard let open = control(ime, 0x5), let conversion = control(ime, 0x1) else { return nil }
        if open != lastReading.open || conversion != lastReading.conversion {
            lastReading = (open, conversion)  // raw, for reports where the IME's answer looks wrong
            Diagnostics.log("ime open \(open) conversion 0x\(String(conversion, radix: 16)) in \(exeName())")
        }
        let wide = conversion & fullShape != 0
        if wide != lastFullShape {
            lastFullShape = wide
            Diagnostics.log("full-width \(wide ? "on" : "off") in \(exeName())")
        }
        return open != 0 && conversion & 1 != 0
    }

    /// IME_CMODE_FULLSHAPE: 전자 (ｗｉｄｅ letters).
    private static let fullShape: UInt = 0x8
    private static var lastFullShape = false
    private static var lastReading: (open: UInt, conversion: UInt) = (0, 0)

    /// Puts the focused window's IME in 한 or 영 directly, rather than pressing 한/영: a pressed key goes through
    /// the user's remapper (PowerToys swapping 한/영 and Caps Lock would turn it into Caps Lock). Synchronous, so it
    /// lands before any SendInput sent after it. False when the IME can't be reached.
    /// 전자 (full-width) is always turned off on the way: SpaType never leaves English typing ｗｉｄｅ.
    static func setNativeMode(_ on: Bool) -> Bool {
        // IMC_GETCONVERSIONMODE; anything past the defined flags is a bad reading: press 한/영 instead.
        guard let ime = imeWindow(), let conversion = control(ime, 0x1), conversion <= 0xFFFF else { return false }
        if imeLanguage == "ja" {
            // Microsoft Japanese IME: open is あ, closed is A (半角英数). Opened, it types hiragana: NATIVE | FULLSHAPE,
            // not KATAKANA (0x2); the rest (romaji or kana typing) stays as the user set it.
            guard control(ime, 0x6, on ? 1 : 0) != nil else { return false }  // IMC_SETOPENSTATUS
            return !on || control(ime, 0x2, LPARAM(conversion & ~0x2 | 0x1 | fullShape)) != nil
        }
        if on, control(ime, 0x6, 1) == nil { return false }  // IMC_SETOPENSTATUS
        let mode = (on ? conversion | 1 : conversion & ~1) & ~fullShape
        return control(ime, 0x2, LPARAM(mode)) != nil  // IMC_SETCONVERSIONMODE
    }

    private static func imeWindow() -> HWND? {
        guard let window else { return nil }
        return getDefaultIMEWnd?(window)
    }

    /// WM_IME_CONTROL with SMTO_ABORTIFHUNG: never hang on a frozen app.
    private static func control(_ ime: HWND, _ command: WPARAM, _ value: LPARAM = 0) -> UInt? {
        var result: DWORD_PTR = 0
        return SendMessageTimeoutW(ime, 0x283, command, value, 0x2, 100, &result) != 0 ? UInt(result) : nil
    }

    /// A classic password box (Edit with ES_PASSWORD). Browser password fields aren't visible this way.
    static var isPasswordField: Bool {
        guard let window = threadInfo()?.hwndFocus else { return false }
        return GetWindowLongW(window, -16) & 0x20 != 0  // GWL_STYLE, ES_PASSWORD
    }

    /// File name of the foreground app's exe, lowercased ("code.exe").
    static func exeName() -> String {
        var pid: DWORD = 0
        GetWindowThreadProcessId(GetForegroundWindow(), &pid)
        guard let process = OpenProcess(DWORD(0x1000), false, pid) else { return "" }  // PROCESS_QUERY_LIMITED_INFORMATION
        defer { CloseHandle(process) }
        var buffer = [WCHAR](repeating: 0, count: 1024)
        var size = DWORD(buffer.count)
        guard QueryFullProcessImageNameW(process, 0, &buffer, &size) else { return "" }
        let path = String(decoding: buffer.prefix(Int(size)), as: UTF16.self)
        return String(path[path.index(after: path.lastIndex(of: "\\") ?? path.startIndex)...]).lowercased()
    }
}

// MARK: Package

/// Installed from the Microsoft Store (MSIX) rather than run from the zip.
enum Package {
    /// The package family name, or nil when not packaged. Loaded at runtime (kernel32, Windows 8+).
    static let familyName: String? = {
        typealias GetName = @convention(c) (UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<WCHAR>?) -> Int32
        guard let lib = LoadLibraryW(wide("kernel32.dll")), let proc = GetProcAddress(lib, "GetCurrentPackageFamilyName") else { return nil }
        let getName = unsafeBitCast(proc, to: GetName.self)
        var length: UInt32 = 0
        guard getName(&length, nil) == 122 else { return nil }  // ERROR_INSUFFICIENT_BUFFER: packaged (15700 = not packaged)
        var buffer = [WCHAR](repeating: 0, count: Int(length))
        guard getName(&length, &buffer) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF16.self)
    }()
    static var isPackaged: Bool { familyName != nil }
}

// MARK: Diagnostics

/// Opt-in (tray menu), like the Mac app. Records app names, IME readings and errors, never what is typed.
enum Diagnostics {
    /// Kept in `Prefs`, so it stays on across restarts.
    static var enabled: Bool {
        get { Prefs.diagnostics }
        set {
            Prefs.diagnostics = newValue
            if newValue { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        }
    }
    /// %LOCALAPPDATA%\SpaType. From the Store package, writes there are redirected into the package's own folder,
    /// so write there directly: that's also a path Explorer can open.
    static let folder: URL = {
        let local = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LOCALAPPDATA"] ?? NSTemporaryDirectory())
        guard let family = Package.familyName else { return local.appendingPathComponent("SpaType") }
        return ["Packages", family, "LocalCache", "Local", "SpaType"].reduce(local) { $0.appendingPathComponent($1) }
    }()
    static let file = folder.appendingPathComponent("spatype.log")

    static func log(_ line: String) {
        guard enabled, let data = "\(Date()) \(line)\n".data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(data)
            handle.closeFile()
        } else {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file)
        }
    }
}
