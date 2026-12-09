import Foundation
import WinSDK

/// Finds the text caret on screen, on a thread of its own.
///
/// Most apps don't report a Win32 caret (Chrome, Edge, Electron, the new Notepad, Office), so this also asks
/// MSAA and UI Automation. Those are calls into the other app's process: made from the main thread they would
/// stall the low-level keyboard hook that runs there, slowing every keystroke system-wide (and Windows drops a
/// hook that keeps timing out). So the main thread posts a request, and the answer comes back as a window message.
///
/// Tried in order, each checked to be on screen and inside the foreground window:
/// 1. the Win32 caret (GetGUIThreadInfo): classic apps;
/// 2. MSAA OBJID_CARET: Chrome, Edge, Electron, Firefox;
/// 3. UI Automation TextPattern2 caret range, or the selection: WinUI/UWP, the new Notepad, Office;
/// 4. the focused element's frame, when it is one line high: at least next to the field.
enum Caret {
    /// What the last request found, in screen pixels (nil: nothing; the caller falls back to the mouse).
    static var result: RECT? {
        lock.lock()
        defer { lock.unlock() }
        return found
    }

    private static let lock = NSLock()
    private static var found: RECT?
    private static var threadID: DWORD = 0
    private static var notify: HWND?
    private static var notifyMessage: UINT = 0
    private static var lastMethod = ""

    private enum Request {
        static let locate = UINT(WM_APP) + 1, warmUp = UINT(WM_APP) + 2, characterBefore = UINT(WM_APP) + 3
        static let selection = UINT(WM_APP) + 4
    }

    /// What the last `requestSelection` found: the selected text (nil: none, or no TextPattern) and its box.
    static var selection: (text: String, box: RECT?)? {
        lock.lock()
        defer { lock.unlock() }
        return foundSelection
    }
    private static var foundSelection: (text: String, box: RECT?)?
    private static var selectionMessage: UINT = 0

    /// What the last `requestCharacterBeforeCaret` found.
    static var characterBefore: Character? {
        lock.lock()
        defer { lock.unlock() }
        return foundCharacter
    }
    private static var foundCharacter: Character?
    private static var characterMessage: UINT = 0

    /// Starts the worker. `message` is posted to `window` with the request's generation once `result` is ready,
    /// `characterMessage` once `characterBefore` is, `selectionMessage` once `selection` is.
    static func start(notifying window: HWND?, with message: UINT, characterMessage: UINT, selectionMessage: UINT) {
        notify = window
        notifyMessage = message
        self.characterMessage = characterMessage
        self.selectionMessage = selectionMessage
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            _ = CoInitializeEx(nil, DWORD(0x0))  // COINIT_MULTITHREADED
            Caret.threadID = GetCurrentThreadId()
            var message = MSG()
            _ = PeekMessageW(&message, nil, 0, 0, UINT(0))  // PM_NOREMOVE: creates the queue before anyone posts
            ready.signal()
            while GetMessageW(&message, nil, 0, 0) {
                // Keys arrive faster than lookups, and one into an app busy composing a syllable can take long:
                // take everything queued, answer only the newest of each, and the caret first (the panel waits on it).
                var locate: WPARAM?, character: WPARAM?, selection: WPARAM?, warm = false
                repeat {
                    switch message.message {
                    case Request.locate: locate = message.wParam
                    case Request.characterBefore: character = message.wParam
                    case Request.selection: selection = message.wParam
                    case Request.warmUp: warm = true
                    default: break
                    }
                } while PeekMessageW(&message, nil, 0, 0, UINT(1))  // PM_REMOVE
                if let generation = locate {
                    let rect = Caret.locate()
                    Caret.lock.lock()
                    Caret.found = rect
                    Caret.lock.unlock()
                    PostMessageW(Caret.notify, Caret.notifyMessage, generation, 0)
                }
                if warm { Caret.warmUp() }
                if let generation = character {
                    let element = UIA.focusedElement()
                    let character = element.flatMap { UIA.characterBeforeCaret(of: $0) }
                    if let element { VTable.release(element) }
                    Caret.lock.lock()
                    Caret.foundCharacter = character
                    Caret.lock.unlock()
                    PostMessageW(Caret.notify, Caret.characterMessage, generation, 0)
                }
                if let generation = selection {
                    let element = UIA.focusedElement()
                    let found = element.flatMap { UIA.selection(of: $0) }
                    if let element { VTable.release(element) }
                    Caret.lock.lock()
                    Caret.foundSelection = found
                    Caret.lock.unlock()
                    PostMessageW(Caret.notify, Caret.selectionMessage, generation, 0)
                }
            }
        }
        thread.start()
        ready.wait()
    }

    /// Looks for the caret; `notifyMessage` with `generation` follows.
    static func request(_ generation: WPARAM) {
        PostThreadMessageW(threadID, Request.locate, generation, 0)
    }

    /// Reads the character before the caret (what the last key really typed); `characterMessage` follows.
    static func requestCharacterBeforeCaret(_ generation: WPARAM) {
        PostThreadMessageW(threadID, Request.characterBefore, generation, 0)
    }

    /// Reads the focused field's selection; `selectionMessage` follows.
    static func requestSelection(_ generation: WPARAM) {
        PostThreadMessageW(threadID, Request.selection, generation, 0)
    }

    /// The focused window changed: ask for its caret once, so Chrome and Electron (which build their
    /// accessibility tree only when asked, like `AXManualAccessibility` on the Mac) have it ready by the first word.
    static func prepare() {
        PostThreadMessageW(threadID, Request.warmUp, 0, 0)
    }

    /// The Win32 caret only: answered by the window manager, never by the app, so the main thread can ask it
    /// when the worker is slow.
    static func quickLocate() -> RECT? {
        guard let rect = win32Caret(Focus.threadInfo()), isPlausible(rect, in: foregroundFrame()) else { return nil }
        return rect
    }

    // MARK: Lookup (worker thread)

    private static func locate() -> RECT? {
        let info = Focus.threadInfo()
        let focus = info?.hwndFocus ?? GetForegroundWindow()
        let frame = foregroundFrame()
        func accept(_ rect: RECT?, _ method: String) -> RECT? {
            guard let rect, isPlausible(rect, in: frame) else { return nil }
            if method != lastMethod {
                lastMethod = method
                Diagnostics.log("caret via \(method) in \(Focus.exeName())")
            }
            return rect
        }
        if let rect = accept(win32Caret(info), "win32") { return rect }
        if let rect = accept(msaaCaret(focus), "msaa") { return rect }
        let element = UIA.focusedElement()
        defer { if let element { VTable.release(element) } }
        if let element {
            if let rect = accept(UIA.caret(of: element), "uia") { return rect }
            if let rect = UIA.frame(of: element), rect.bottom - rect.top < scaled(120, for: focus),
               let rect = accept(rect, "field") {
                return rect
            }
        }
        if lastMethod != "mouse" {
            lastMethod = "mouse"
            Diagnostics.log("no caret in \(Focus.exeName()), near the mouse")
        }
        return nil
    }

    private static func warmUp() {
        guard let focus = Focus.threadInfo()?.hwndFocus ?? GetForegroundWindow(),
              let object = MSAA.caretObject(focus) else { return }
        VTable.release(object)
    }

    /// The caret Win32 apps report (CreateCaret / SetCaretPos), in screen coordinates.
    private static func win32Caret(_ info: GUITHREADINFO?) -> RECT? {
        guard let info, let window = info.hwndCaret else { return nil }
        var topLeft = POINT(x: info.rcCaret.left, y: info.rcCaret.top)
        var bottomRight = POINT(x: info.rcCaret.right, y: info.rcCaret.bottom)
        guard ClientToScreen(window, &topLeft), ClientToScreen(window, &bottomRight) else { return nil }
        return RECT(left: topLeft.x, top: topLeft.y, right: max(bottomRight.x, topLeft.x + 1), bottom: bottomRight.y)
    }

    private static func msaaCaret(_ window: HWND?) -> RECT? {
        guard let window, let caret = MSAA.caretObject(window) else { return nil }
        defer { VTable.release(caret) }
        return MSAA.location(of: caret)
    }

    /// The foreground window's frame, where a real caret has to be (with a margin for frames drawn outside).
    private static func foregroundFrame() -> RECT? {
        guard let window = GetForegroundWindow() else { return nil }
        var frame = RECT()
        return GetWindowRect(window, &frame) ? frame : nil
    }

    /// Chromium and UIA sometimes answer with (0,0), an empty box, or a stale spot outside the window.
    private static func isPlausible(_ rect: RECT, in frame: RECT?) -> Bool {
        guard rect.bottom > rect.top, rect.left != 0 || rect.top != 0 else { return false }
        var copy = rect
        guard MonitorFromRect(&copy, DWORD(0)) != nil else { return false }  // MONITOR_DEFAULTTONULL: off every screen
        guard let frame else { return true }
        let margin: Int32 = 40
        return rect.left >= frame.left - margin && rect.left <= frame.right + margin
            && rect.bottom >= frame.top - margin && rect.top <= frame.bottom + margin
    }

    private static func scaled(_ value: Int32, for window: HWND?) -> Int32 {
        let dpi = window.map { GetDpiForWindow($0) } ?? 96
        return value * Int32(dpi == 0 ? 96 : dpi) / 96
    }
}

// MARK: COM by hand

/// oleacc.h and UIAutomationClient.h aren't in Swift's WinSDK module, so, as in `SpellJudge`, the few calls
/// go through the vtables directly. Indices are the method's position in the interface (IUnknown takes 0–2).
enum VTable {
    static func method<T>(_ object: UnsafeMutableRawPointer, _ index: Int, _ type: T.Type) -> T {
        let vtable = object.load(as: UnsafePointer<UnsafeRawPointer>.self)
        return unsafeBitCast(vtable[index], to: type)
    }

    static func release(_ object: UnsafeMutableRawPointer) {
        typealias Release = @convention(c) (UnsafeMutableRawPointer) -> ULONG
        _ = method(object, 2, Release.self)(object)
    }

    /// A function from a system DLL, loaded on first use (these DLLs aren't linked).
    static func function<T>(_ library: String, _ name: String, _ type: T.Type) -> T? {
        guard let module = LoadLibraryW(wide(library)), let proc = GetProcAddress(module, name) else { return nil }
        return unsafeBitCast(proc, to: type)
    }
}

/// MSAA (oleacc.dll): the caret object Chromium and Firefox expose for magnifiers.
private enum MSAA {
    typealias FromWindow = @convention(c) (HWND?, DWORD, UnsafePointer<GUID>, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
    static let fromWindow = VTable.function("oleacc.dll", "AccessibleObjectFromWindow", FromWindow.self)
    static var iid = GUID(Data1: 0x6187_36E0, Data2: 0x3C3D, Data3: 0x11CF, Data4: (0x81, 0x0C, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71))  // IID_IAccessible

    static func caretObject(_ window: HWND) -> UnsafeMutableRawPointer? {
        var object: UnsafeMutableRawPointer?
        guard let fromWindow, fromWindow(window, DWORD(bitPattern: -8), &iid, &object) == 0 else { return nil }  // OBJID_CARET
        return object
    }

    /// The VARIANT accLocation takes by value. A 24-byte struct is passed as a pointer to a copy on both x64 and
    /// ARM64 Windows, so a pointer to this layout is what the callee receives either way.
    struct ChildSelf {
        var vt: UInt16 = 3  // VT_I4
        var reserved: (UInt16, UInt16, UInt16) = (0, 0, 0)
        var value: Int64 = 0  // CHILDID_SELF
        var padding: Int64 = 0
    }

    static func location(of object: UnsafeMutableRawPointer) -> RECT? {
        typealias Location = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>,
                                             UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>, UnsafeRawPointer) -> HRESULT
        var x: Int32 = 0, y: Int32 = 0, width: Int32 = 0, height: Int32 = 0
        var child = ChildSelf()
        let location = VTable.method(object, 22, Location.self)  // IAccessible::accLocation
        let status = withUnsafeBytes(of: &child) { location(object, &x, &y, &width, &height, $0.baseAddress!) }
        guard status == 0 else { return nil }
        return RECT(left: x, top: y, right: x + max(width, 1), bottom: y + height)
    }
}

/// UI Automation: the caret range of the focused element's text.
private enum UIA {
    /// Created on the worker thread on first use (COM is initialized there), kept for the whole run.
    static let automation: UnsafeMutableRawPointer? = {
        var clsid = GUID(Data1: 0xFF48_DBA4, Data2: 0x60EF, Data3: 0x4201, Data4: (0xAA, 0x87, 0x54, 0x10, 0x3E, 0xEF, 0x59, 0x4E))  // CUIAutomation
        var iid = GUID(Data1: 0x30CB_E57D, Data2: 0xD9D0, Data3: 0x452A, Data4: (0xAB, 0x13, 0x7A, 0xC5, 0xAC, 0x48, 0x25, 0xEE))  // IUIAutomation
        var object: UnsafeMutableRawPointer?
        guard CoCreateInstance(&clsid, nil, DWORD(1), &iid, &object) == 0 else {  // CLSCTX_INPROC_SERVER
            Diagnostics.log("UI Automation unavailable")
            return nil
        }
        return object
    }()

    typealias GetObject = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT

    static func focusedElement() -> UnsafeMutableRawPointer? {
        guard let automation else { return nil }
        var element: UnsafeMutableRawPointer?
        guard VTable.method(automation, 8, GetObject.self)(automation, &element) == 0 else { return nil }  // GetFocusedElement
        return element
    }

    static func frame(of element: UnsafeMutableRawPointer) -> RECT? {
        typealias GetRect = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<RECT>) -> HRESULT
        var rect = RECT()
        guard VTable.method(element, 43, GetRect.self)(element, &rect) == 0 else { return nil }  // get_CurrentBoundingRectangle
        return rect
    }

    typealias PatternAs = @convention(c) (UnsafeMutableRawPointer, Int32, UnsafePointer<GUID>, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT

    /// TextPattern2.GetCaretRange: the caret itself, even with nothing selected. Retained: the caller releases it.
    private static func caretRange(_ element: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
        var iid = GUID(Data1: 0x506A_921A, Data2: 0xFCC9, Data3: 0x409F, Data4: (0xB2, 0x3B, 0x37, 0xEB, 0x74, 0x10, 0x68, 0x72))
        var pattern: UnsafeMutableRawPointer?
        guard VTable.method(element, 14, PatternAs.self)(element, 10024, &iid, &pattern) == 0, let pattern else { return nil }  // GetCurrentPatternAs(UIA_TextPattern2Id)
        defer { VTable.release(pattern) }
        typealias CaretRange = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        var active: Int32 = 0
        var range: UnsafeMutableRawPointer?
        guard VTable.method(pattern, 10, CaretRange.self)(pattern, &active, &range) == 0 else { return nil }  // GetCaretRange
        return range
    }

    /// TextPattern.GetSelection()[0]: the (usually empty) selection sits at the caret. Retained.
    private static func selectionRange(_ element: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? {
        var iid = GUID(Data1: 0x32EB_A289, Data2: 0x3583, Data3: 0x42C9, Data4: (0x9C, 0x59, 0x3B, 0x6D, 0x9A, 0x1E, 0x9B, 0x6A))
        var pattern: UnsafeMutableRawPointer?
        guard VTable.method(element, 14, PatternAs.self)(element, 10014, &iid, &pattern) == 0, let pattern else { return nil }  // GetCurrentPatternAs(UIA_TextPatternId)
        defer { VTable.release(pattern) }
        var ranges: UnsafeMutableRawPointer?
        guard VTable.method(pattern, 5, GetObject.self)(pattern, &ranges) == 0, let ranges else { return nil }  // GetSelection
        defer { VTable.release(ranges) }
        typealias Length = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>) -> HRESULT
        typealias Element = @convention(c) (UnsafeMutableRawPointer, Int32, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        var count: Int32 = 0
        guard VTable.method(ranges, 3, Length.self)(ranges, &count) == 0, count > 0 else { return nil }  // get_Length
        var range: UnsafeMutableRawPointer?
        guard VTable.method(ranges, 4, Element.self)(ranges, 0, &range) == 0 else { return nil }  // GetElement
        return range
    }

    static func caret(of element: UnsafeMutableRawPointer) -> RECT? {
        if let range = caretRange(element) {
            defer { VTable.release(range) }
            if let rect = caretRect(of: range) { return rect }
        }
        guard let range = selectionRange(element) else { return nil }
        defer { VTable.release(range) }
        // A selection's own box ends at its last character; the caret is usually at its end.
        if let boxes = rectangles(of: range), let last = boxes.last {
            return RECT(left: last.right, top: last.top, right: last.right + 1, bottom: last.bottom)
        }
        return caretRect(of: range)
    }

    /// The character right before the caret, or the last one of a short selection (a syllable being composed
    /// shows up as one in some apps).
    static func characterBeforeCaret(of element: UnsafeMutableRawPointer) -> Character? {
        guard let range = selectionRange(element) ?? caretRange(element) else { return nil }
        defer { VTable.release(range) }
        if let text = text(of: range), !text.isEmpty {
            return text.count <= 4 ? text.last : nil  // longer: a real selection, not a composition
        }
        var copy: UnsafeMutableRawPointer?
        guard VTable.method(range, 3, GetObject.self)(range, &copy) == 0, let copy else { return nil }  // Clone
        defer { VTable.release(copy) }
        typealias MoveEndpoint = @convention(c) (UnsafeMutableRawPointer, Int32, Int32, Int32, UnsafeMutablePointer<Int32>) -> HRESULT
        var moved: Int32 = 0
        // MoveEndpointByUnit(Start, TextUnit_Character, -1)
        guard VTable.method(copy, 14, MoveEndpoint.self)(copy, 0, 0, -1, &moved) == 0, moved != 0 else { return nil }
        return text(of: copy)?.last
    }

    /// The selected text, up to `limit` characters (one more says it's longer), and the box around it.
    static func selection(of element: UnsafeMutableRawPointer, limit: Int32 = 201) -> (text: String, box: RECT?)? {
        guard let range = selectionRange(element) else { return nil }
        defer { VTable.release(range) }
        guard let text = text(of: range, upTo: limit), !text.isEmpty else { return nil }
        let box = rectangles(of: range).map { boxes in
            boxes.dropFirst().reduce(boxes[0]) {
                RECT(left: min($0.left, $1.left), top: min($0.top, $1.top), right: max($0.right, $1.right), bottom: max($0.bottom, $1.bottom))
            }
        }
        return (text, box)
    }

    /// IUIAutomationTextRange::GetText (up to `limit` characters).
    private static func text(of range: UnsafeMutableRawPointer, upTo limit: Int32 = 16) -> String? {
        typealias GetText = @convention(c) (UnsafeMutableRawPointer, Int32, UnsafeMutablePointer<UnsafeMutablePointer<WCHAR>?>) -> HRESULT
        typealias Free = @convention(c) (UnsafeMutablePointer<WCHAR>?) -> Void
        var text: UnsafeMutablePointer<WCHAR>?
        guard VTable.method(range, 12, GetText.self)(range, limit, &text) == 0, let text else { return nil }
        defer { VTable.function("oleaut32.dll", "SysFreeString", Free.self)?(text) }  // a BSTR
        return String(decodingCString: text, as: UTF16.self)
    }

    /// An empty range often has no box: measure the character before it (its right edge is the caret),
    /// or at the very start, the one after it (its left edge).
    private static func caretRect(of range: UnsafeMutableRawPointer) -> RECT? {
        if let box = rectangles(of: range)?.first { return RECT(left: box.left, top: box.top, right: box.left + 1, bottom: box.bottom) }
        typealias Clone = GetObject
        typealias MoveEndpoint = @convention(c) (UnsafeMutableRawPointer, Int32, Int32, Int32, UnsafeMutablePointer<Int32>) -> HRESULT
        for (endpoint, step) in [(Int32(0), Int32(-1)), (Int32(1), Int32(1))] {  // Start back one / End forward one
            var copy: UnsafeMutableRawPointer?
            guard VTable.method(range, 3, Clone.self)(range, &copy) == 0, let copy else { return nil }  // Clone
            defer { VTable.release(copy) }
            var moved: Int32 = 0
            // MoveEndpointByUnit(endpoint, TextUnit_Character, step)
            guard VTable.method(copy, 14, MoveEndpoint.self)(copy, endpoint, 0, step, &moved) == 0, moved != 0,
                  let box = rectangles(of: copy)?.last
            else { continue }
            let x = step < 0 ? box.right : box.left
            return RECT(left: x, top: box.top, right: x + 1, bottom: box.bottom)
        }
        return nil
    }

    /// GetBoundingRectangles: a SAFEARRAY of doubles, four per line box (left, top, width, height).
    private static func rectangles(of range: UnsafeMutableRawPointer) -> [RECT]? {
        guard let array = SafeArray.read(range) else { return nil }
        var boxes: [RECT] = []
        var index = 0
        while index + 3 < array.count {
            let left = Int32(array[index].rounded()), top = Int32(array[index + 1].rounded())
            let width = Int32(array[index + 2].rounded()), height = Int32(array[index + 3].rounded())
            if height > 0 { boxes.append(RECT(left: left, top: top, right: left + max(width, 0), bottom: top + height)) }
            index += 4
        }
        return boxes.isEmpty ? nil : boxes
    }
}

/// The few oleaut32 calls needed to read a SAFEARRAY of doubles.
private enum SafeArray {
    typealias Bound = @convention(c) (UnsafeMutableRawPointer, UINT, UnsafeMutablePointer<Int32>) -> HRESULT
    typealias Access = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
    typealias Plain = @convention(c) (UnsafeMutableRawPointer) -> HRESULT
    static let lower = VTable.function("oleaut32.dll", "SafeArrayGetLBound", Bound.self)
    static let upper = VTable.function("oleaut32.dll", "SafeArrayGetUBound", Bound.self)
    static let access = VTable.function("oleaut32.dll", "SafeArrayAccessData", Access.self)
    static let unaccess = VTable.function("oleaut32.dll", "SafeArrayUnaccessData", Plain.self)
    static let destroy = VTable.function("oleaut32.dll", "SafeArrayDestroy", Plain.self)

    /// Calls IUIAutomationTextRange::GetBoundingRectangles on `range` and copies the doubles out.
    static func read(_ range: UnsafeMutableRawPointer) -> [Double]? {
        guard let lower, let upper, let access, let unaccess, let destroy else { return nil }
        typealias GetArray = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> HRESULT
        var array: UnsafeMutableRawPointer?
        guard VTable.method(range, 10, GetArray.self)(range, &array) == 0, let array else { return nil }  // GetBoundingRectangles
        defer { _ = destroy(array) }
        var low: Int32 = 0, high: Int32 = -1
        guard lower(array, 1, &low) == 0, upper(array, 1, &high) == 0, high >= low else { return nil }
        var data: UnsafeMutableRawPointer?
        guard access(array, &data) == 0, let data else { return nil }
        defer { _ = unaccess(array) }
        let count = Int(high - low + 1)
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Double.self), count: count))
    }
}

extension Caret {
    /// UI Automation can be created on this machine (the self-test runs it on the main thread).
    static var automationAvailable: Bool {
        var clsid = GUID(Data1: 0xFF48_DBA4, Data2: 0x60EF, Data3: 0x4201, Data4: (0xAA, 0x87, 0x54, 0x10, 0x3E, 0xEF, 0x59, 0x4E))
        var iid = GUID(Data1: 0x30CB_E57D, Data2: 0xD9D0, Data3: 0x452A, Data4: (0xAB, 0x13, 0x7A, 0xC5, 0xAC, 0x48, 0x25, 0xEE))
        var object: UnsafeMutableRawPointer?
        guard CoCreateInstance(&clsid, nil, DWORD(1), &iid, &object) == 0, let object else { return false }
        VTable.release(object)
        return true
    }
}
