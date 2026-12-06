import Foundation
import SpaTypeCore
import WinSDK

/// SpaType's preferences, as DWORDs under HKCU\Software\SpaType (the Mac keeps the same ones in UserDefaults).
/// Read once, written through on every change. From the Store package, HKCU writes go to the package's private
/// copy of the hive, which is kept too.
enum Prefs {
    private static let key = wide("Software\\SpaType")
    private static let currentUser = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))  // HKEY_CURRENT_USER

    static let typoFixDelayChoices: [UInt32] = [200, 300, 500, 700, 1000, 1500, 2000]  // milliseconds

    static var autoConvert = AutoConvert(rawValue: read("autoConvert", AutoConvert.defaultValue.rawValue)) ?? .defaultValue {
        didSet { write("autoConvert", autoConvert.rawValue) }
    }
    /// Enter, while a suggestion is showing, converts and then still types Enter.
    static var enterAccepts = read("enterAccepts", 1) != 0 {
        didSet { write("enterAccepts", enterAccepts ? 1 : 0) }
    }
    /// Fix English typos with the Windows spell checker while converting (the Mac's 오타 교정 → 맞춤법 검사기).
    static var spellFix = read("spellFix", 1) != 0 {
        didSet { write("spellFix", spellFix ? 1 : 0) }
    }
    /// Milliseconds of no typing before the word being typed is fixed too.
    static var typoFixDelay = clampDelay(read("typoFixDelay", 500)) {
        didSet { write("typoFixDelay", Int(typoFixDelay)) }
    }
    /// The opt-in diagnostic log.
    static var diagnostics = read("diagnostics", 0) != 0 {
        didSet { write("diagnostics", diagnostics ? 1 : 0) }
    }

    /// Every preference above back to its default (start at sign-in is left alone, as on the Mac).
    static func reset() {
        autoConvert = .defaultValue
        enterAccepts = true
        spellFix = true
        typoFixDelay = 500
        diagnostics = false
    }

    private static func clampDelay(_ value: Int) -> UInt32 { UInt32(min(max(value, 200), 2000)) }

    private static func read(_ name: String, _ fallback: Int) -> Int {
        var value: DWORD = 0
        var size = DWORD(MemoryLayout<DWORD>.size)
        guard RegGetValueW(currentUser, key, wide(name), DWORD(0x10), nil, &value, &size) == 0 else { return fallback }  // RRF_RT_REG_DWORD
        return Int(value)
    }

    private static func write(_ name: String, _ value: Int) {
        var data = DWORD(truncatingIfNeeded: value)
        let status = RegSetKeyValueW(currentUser, key, wide(name), DWORD(4), &data, DWORD(MemoryLayout<DWORD>.size))  // REG_DWORD
        if status != 0 { Diagnostics.log("saving \(name) failed: \(status)") }
    }
}

/// The settings window: Win32 controls laid out like the Mac's (title and explanation on the left, the control
/// on the right), in sections. Changes apply as they are made.
enum SettingsWindow {
    private(set) static var handle: HWND?

    private enum ID: Int {
        case autoConvert = 101, enterAccepts, spellFix, typoFixDelay, enabled, startAtLogin, diagnostics, openLog, reset, update
    }

    private enum Kind { case combo, check, button }

    private struct Control {
        let window: HWND?
        let kind: Kind
        var title = ""
    }

    private struct Row {
        let title: HWND?
        let caption: HWND?
        let controls: [Control]  // right to left
    }

    private enum Item {
        case header(HWND?), separator(HWND?), row(Row)
    }

    private static var items: [Item] = []
    private static var footer: (version: HWND?, reset: Control)?
    private static var controls: [ID: HWND?] = [:]
    private static var captions: [ID: HWND?] = [:]
    /// Static texts drawn gray (explanations, the version).
    private static var grayTexts: Set<Int> = []
    private static var headers: [HWND?] = []
    private static var dpi: UINT = 96
    private static var bodyFont: HFONT?
    private static var headerFont: HFONT?
    private static var classRegistered = false
    private static let className = wideForever("SpaTypeSettings")

    // MARK: Opening

    static func show() {
        if let handle {
            ShowWindow(handle, 9)  // SW_RESTORE
            SetForegroundWindow(handle)
            return
        }
        if !classRegistered {
            var windowClass = WNDCLASSEXW()
            windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            windowClass.lpfnWndProc = settingsProc
            windowClass.hInstance = GetModuleHandleW(nil)
            windowClass.lpszClassName = className
            windowClass.hbrBackground = GetSysColorBrush(5)  // COLOR_WINDOW
            windowClass.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32512))  // IDC_ARROW
            RegisterClassExW(&windowClass)
            classRegistered = true
        }

        // On the monitor with the mouse (where the tray was clicked), so the window gets that monitor's DPI.
        var cursor = POINT()
        GetCursorPos(&cursor)
        var monitor = MONITORINFO()
        monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        GetMonitorInfoW(MonitorFromPoint(cursor, DWORD(2)), &monitor)  // MONITOR_DEFAULTTONEAREST
        let area = monitor.rcWork
        // WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX; WS_EX_CONTROLPARENT (Tab moves between the controls)
        handle = CreateWindowExW(DWORD(0x10000), className, wide("SpaType 설정"), DWORD(0xC0_0000 | 0x8_0000 | 0x2_0000),
                                 (area.left + area.right) / 2, (area.top + area.bottom) / 2, 100, 100,
                                 nil, nil, GetModuleHandleW(nil), nil)
        guard let handle else { return }
        if let icon = Tray.icon() {
            SendMessageW(handle, UINT(0x80), 0, LPARAM(Int(bitPattern: icon)))  // WM_SETICON, ICON_SMALL
            SendMessageW(handle, UINT(0x80), 1, LPARAM(Int(bitPattern: icon)))  // ICON_BIG
        }
        dpi = GetDpiForWindow(handle)
        build()
        makeFonts()
        refresh()

        var frame = RECT()
        GetWindowRect(handle, &frame)
        let width = frame.right - frame.left, height = frame.bottom - frame.top
        SetWindowPos(handle, nil, (area.left + area.right - width) / 2, (area.top + area.bottom - height) / 2, 0, 0,
                     UINT(0x1 | 0x4 | 0x10))  // SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE
        ShowWindow(handle, 5)  // SW_SHOW
        SetForegroundWindow(handle)
    }

    /// Something changed elsewhere (the tray menu): show it, if open.
    static func refresh() {
        guard handle != nil else { return }
        let spellAvailable = controller.judge.isAvailable
        select(.autoConvert, Prefs.autoConvert.rawValue)
        check(.enterAccepts, Prefs.enterAccepts)
        select(.spellFix, Prefs.spellFix ? 1 : 0)
        let delays = Prefs.typoFixDelayChoices
        let delay = delays.indices.min { abs(Int(delays[$0]) - Int(Prefs.typoFixDelay)) < abs(Int(delays[$1]) - Int(Prefs.typoFixDelay)) } ?? 2
        select(.typoFixDelay, delay)
        check(.enabled, controller.enabled)
        if !Package.isPackaged { check(.startAtLogin, StartAtLogin.isOn) }
        check(.diagnostics, Diagnostics.enabled)

        EnableWindow(controls[.spellFix] ?? nil, spellAvailable)
        EnableWindow(controls[.typoFixDelay] ?? nil, spellAvailable && Prefs.spellFix)
        EnableWindow(controls[.openLog] ?? nil, Diagnostics.enabled)

        if Updater.isSupported {
            let button = controls[.update] ?? nil
            if Updater.isInstalling {
                setCaption(.update, "설치하는 중이에요. 끝나면 SpaType이 다시 실행돼요.")
                SetWindowTextW(button, wide("설치 중…"))
            } else if let release = Updater.available {
                setCaption(.update, "\(release.version)이(가) 나왔어요 (지금 \(version)). 설치하면 SpaType이 다시 실행돼요.")
                SetWindowTextW(button, wide("설치"))
            } else {
                setCaption(.update, Updater.isChecking ? "새 버전을 확인하는 중이에요."
                    : Updater.hasChecked ? "\(version)이 최신 버전이에요. 하루에 한 번 확인하고, 새 버전이 나오면 알려 드려요."
                    : "지금 \(version)이에요. 하루에 한 번 확인하고, 새 버전이 나오면 알려 드려요.")
                SetWindowTextW(button, wide("확인"))
            }
            EnableWindow(button, !Updater.isInstalling && !Updater.isChecking)
        }
        setCaption(.autoConvert, Prefs.autoConvert.caption)
        setCaption(.spellFix, !spellAvailable
            ? "영어 맞춤법 검사기를 찾을 수 없어요. Windows 언어 설정에 영어(미국)를 추가하면 쓸 수 있어요."
            : Prefs.spellFix ? "Windows 맞춤법 검사기로 영어 오타도 같이 고쳐요 (recieve → receive)." : "다시 친 글자 그대로 바꿔요.")
        layout()
    }

    // MARK: Building

    private static func build() {
        items = []
        controls = [:]
        captions = [:]
        grayTexts = []
        headers = []

        section("변환")
        row(.autoConvert, "자동 변환", "", combo: AutoConvert.allCases.map(\.title))
        row(.enterAccepts, "Enter로도 바꾸기", "제안이 떠 있을 때 Enter를 누르면 바꾼 뒤 Enter를 입력해요. 채팅은 고쳐진 문장이 전송돼요.", check: true)
        section("오타 교정")
        row(.spellFix, "오타 교정", "", combo: ["끄기", "맞춤법 검사기"])
        row(.typoFixDelay, "교정 대기 시간", "입력을 이만큼 멈추면 치던 단어까지 고쳐요.",
            combo: Prefs.typoFixDelayChoices.map { String(format: "%.1f초", Double($0) / 1000) })
        section("일반")
        row(.enabled, "SpaType 켜기", "끄면 감지하지도, 제안하지도 않아요. 트레이 메뉴에서도 켜고 끌 수 있어요.", check: true)
        if Package.isPackaged {
            row(.startAtLogin, "로그인할 때 실행", "Microsoft Store 버전은 Windows 설정의 시작 앱에서 켜고 꺼요.", button: "Windows 설정 열기")
        } else {
            row(.startAtLogin, "로그인할 때 실행", "Windows에 로그인하면 SpaType을 바로 실행해요.", check: true)
        }
        row(.diagnostics, "진단 기록 남기기",
            "앱 이름, 한/영 상태, 캐럿을 찾은 방법, 오류를 이 PC의 기록 파일에 남겨요. 입력한 글자는 남지 않고, 기기 밖으로 나가지 않아요.",
            check: true, extra: (.openLog, "기록 열기"))
        if Updater.isSupported {  // the Store updates its own package
            row(.update, "업데이트", "", button: "확인")
        }

        let versionText = staticText("SpaType \(version) (베타)", gray: true)
        let reset = Control(window: button(.reset, "기본값으로 초기화"), kind: .button, title: "기본값으로 초기화")
        footer = (versionText, reset)
    }

    private static func section(_ title: String) {
        if !items.isEmpty { items.append(.separator(child("STATIC", "", style: 0x10))) }  // SS_ETCHEDHORZ
        let header = staticText(title, gray: false)
        headers.append(header)
        items.append(.header(header))
    }

    private static func row(_ id: ID, _ title: String, _ caption: String, combo: [String]? = nil, check: Bool = false,
                            button label: String? = nil, extra: (ID, String)? = nil) {
        // The title comes right before its control: screen readers name a control without text after it.
        let titleText = staticText(title, gray: false)
        var list: [Control] = []
        if let combo {
            // CBS_DROPDOWNLIST | WS_VSCROLL | WS_TABSTOP
            let box = child("COMBOBOX", "", style: 0x3 | 0x20_0000 | 0x1_0000, id: id)
            for item in combo {
                _ = wide(item).withUnsafeBufferPointer { SendMessageW(box, UINT(0x143), 0, LPARAM(Int(bitPattern: $0.baseAddress))) }  // CB_ADDSTRING
            }
            list.append(Control(window: box, kind: .combo))
            controls[id] = box
        } else if check {
            let box = child("BUTTON", "", style: 0x3 | 0x1_0000, id: id)  // BS_AUTOCHECKBOX | WS_TABSTOP
            list.append(Control(window: box, kind: .check))
            controls[id] = box
        } else if let label {
            list.append(Control(window: button(id, label), kind: .button, title: label))
            controls[id] = list.last?.window
        }
        if let extra {
            let (extraID, extraLabel) = extra
            let extraButton = button(extraID, extraLabel)
            controls[extraID] = extraButton
            list.append(Control(window: extraButton, kind: .button, title: extraLabel))
        }
        let captionText = staticText(caption, gray: true)
        captions[id] = captionText
        items.append(.row(Row(title: titleText, caption: captionText, controls: list)))
    }

    private static func child(_ className: String, _ text: String, style: Int, id: ID? = nil) -> HWND? {
        // WS_CHILD | WS_VISIBLE
        CreateWindowExW(0, wide(className), wide(text), DWORD(0x4000_0000 | 0x1000_0000 | style), 0, 0, 0, 0,
                        handle, HMENU(bitPattern: id?.rawValue ?? 0), GetModuleHandleW(nil), nil)
    }

    private static func staticText(_ text: String, gray: Bool) -> HWND? {
        let window = child("STATIC", text, style: 0x80)  // SS_NOPREFIX (word-wrapping SS_LEFT)
        if gray { grayTexts.insert(Int(bitPattern: window)) }
        return window
    }

    private static func button(_ id: ID, _ title: String) -> HWND? {
        child("BUTTON", title, style: 0x1_0000, id: id)  // BS_PUSHBUTTON | WS_TABSTOP
    }

    // MARK: Fonts and layout

    /// The system's message font (맑은 고딕 on Korean Windows) at this window's DPI; headers in bold, a bit larger.
    private static func makeFonts() {
        if let bodyFont { DeleteObject(UnsafeMutableRawPointer(bodyFont)) }
        if let headerFont { DeleteObject(UnsafeMutableRawPointer(headerFont)) }
        var metrics = NONCLIENTMETRICSW()
        let size = UINT(MemoryLayout<NONCLIENTMETRICSW>.size)
        metrics.cbSize = size
        SystemParametersInfoForDpi(UINT(0x29), size, &metrics, 0, dpi)  // SPI_GETNONCLIENTMETRICS
        var font = metrics.lfMessageFont
        bodyFont = CreateFontIndirectW(&font)
        font.lfWeight = 700
        font.lfHeight = font.lfHeight * 6 / 5
        headerFont = CreateFontIndirectW(&font)

        var children: [HWND?] = []
        for item in items {
            switch item {
            case .header(let window): children.append(window)
            case .separator: break
            case .row(let row): children += [row.title, row.caption] + row.controls.map(\.window)
            }
        }
        if let footer { children += [footer.version, footer.reset.window] }
        for window in children {
            let font = headers.contains(where: { $0 == window }) ? headerFont : bodyFont
            SendMessageW(window, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: font)), 1)
        }
    }

    /// Stacks the sections top to bottom, measuring each wrapped explanation, then sizes the window to fit.
    private static func layout() {
        guard let handle else { return }
        let scale = Double(dpi) / 96
        func px(_ value: Double) -> Int32 { Int32((value * scale).rounded()) }
        let width = px(560), margin = px(24), gap = px(20), controlColumn = px(170)
        let textWidth = width - 2 * margin - controlColumn - gap
        let checkSize = GetSystemMetricsForDpi(71, dpi) + px(4)  // SM_CXMENUCHECK
        let buttonHeight = px(28), comboWidth = px(150)

        let dc = GetDC(handle)
        defer { ReleaseDC(handle, dc) }
        func height(of window: HWND?, font: HFONT?, width: Int32) -> Int32 {
            let previous = SelectObject(dc, UnsafeMutableRawPointer(font))
            defer { SelectObject(dc, previous) }
            var text = self.text(of: window)
            if text.count <= 1 { return 0 }  // just the terminating NUL
            var rect = RECT(left: 0, top: 0, right: width, bottom: 0)
            DrawTextW(dc, &text, -1, &rect, UINT(0x400 | 0x10 | 0x800))  // DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX
            return rect.bottom
        }
        func buttonWidth(_ button: HWND?) -> Int32 {
            let previous = SelectObject(dc, UnsafeMutableRawPointer(bodyFont))
            defer { SelectObject(dc, previous) }
            var size = SIZE()
            let text = self.text(of: button)  // its current label ("확인" / "설치")
            GetTextExtentPoint32W(dc, text, Int32(text.count - 1), &size)
            return max(size.cx + px(28), px(72))
        }
        func place(_ window: HWND?, _ x: Int32, _ y: Int32, _ w: Int32, _ h: Int32) {
            MoveWindow(window, x, y, w, h, true)
        }

        var y = margin
        for item in items {
            switch item {
            case .separator(let line):
                y += px(8)
                place(line, margin, y, width - 2 * margin, 2)
                y += px(18)
            case .header(let header):
                let h = height(of: header, font: headerFont, width: width - 2 * margin)
                place(header, margin, y, width - 2 * margin, h)
                y += h + px(12)
            case .row(let row):
                let titleHeight = height(of: row.title, font: bodyFont, width: textWidth)
                let captionHeight = height(of: row.caption, font: bodyFont, width: textWidth)
                place(row.title, margin, y, textWidth, titleHeight)
                place(row.caption, margin, y + titleHeight + px(2), textWidth, captionHeight)
                var right = width - margin, controlHeight: Int32 = 0
                for control in row.controls.reversed() {
                    switch control.kind {
                    case .combo:
                        // A drop-down list's height includes the list; the closed box takes the font's height.
                        place(control.window, right - comboWidth, y - px(3), comboWidth, px(240))
                        var box = RECT()
                        GetWindowRect(control.window, &box)
                        controlHeight = max(controlHeight, box.bottom - box.top - px(3))
                        right -= comboWidth + px(8)
                    case .check:
                        place(control.window, right - checkSize, y, checkSize, checkSize)
                        controlHeight = max(controlHeight, checkSize)
                        right -= checkSize + px(8)
                    case .button:
                        let w = buttonWidth(control.window)
                        place(control.window, right - w, y - px(4), w, buttonHeight)
                        controlHeight = max(controlHeight, buttonHeight - px(4))
                        right -= w + px(8)
                    }
                }
                y += max(titleHeight + px(2) + captionHeight, controlHeight) + px(16)
            }
        }
        if let footer {
            y += px(4)
            let w = buttonWidth(footer.reset.window)
            place(footer.reset.window, width - margin - w, y, w, buttonHeight)
            let versionHeight = height(of: footer.version, font: bodyFont, width: width - 3 * margin - w)
            place(footer.version, margin, y + (buttonHeight - versionHeight) / 2, width - 3 * margin - w, versionHeight)
            y += buttonHeight
        }
        y += margin

        var frame = RECT(left: 0, top: 0, right: width, bottom: y)
        AdjustWindowRectExForDpi(&frame, DWORD(0xC0_0000 | 0x8_0000 | 0x2_0000), false, DWORD(0x10000), dpi)
        SetWindowPos(handle, nil, 0, 0, frame.right - frame.left, frame.bottom - frame.top,
                     UINT(0x2 | 0x4 | 0x10))  // SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE
        InvalidateRect(handle, nil, true)
    }

    // MARK: Controls

    private static func text(of window: HWND?) -> [WCHAR] {
        let length = Int(GetWindowTextLengthW(window))
        var buffer = [WCHAR](repeating: 0, count: length + 1)
        GetWindowTextW(window, &buffer, Int32(buffer.count))
        return buffer
    }

    private static func select(_ id: ID, _ index: Int) {
        SendMessageW(controls[id] ?? nil, UINT(0x14E), WPARAM(index), 0)  // CB_SETCURSEL
    }

    private static func selection(_ id: ID) -> Int {
        Int(SendMessageW(controls[id] ?? nil, UINT(0x147), 0, 0))  // CB_GETCURSEL
    }

    private static func check(_ id: ID, _ on: Bool) {
        SendMessageW(controls[id] ?? nil, UINT(0xF1), on ? 1 : 0, 0)  // BM_SETCHECK
    }

    private static func isChecked(_ id: ID) -> Bool {
        SendMessageW(controls[id] ?? nil, UINT(0xF0), 0, 0) == 1  // BM_GETCHECK
    }

    private static func setCaption(_ id: ID, _ text: String) {
        SetWindowTextW(captions[id] ?? nil, wide(text))
    }

    // MARK: Messages

    fileprivate static func command(id: Int, code: Int) {
        let changed = code == 1 || code == 0  // CBN_SELCHANGE / BN_CLICKED
        switch ID(rawValue: id) {
        case .autoConvert where code == 1:
            Prefs.autoConvert = AutoConvert(rawValue: selection(.autoConvert)) ?? .defaultValue
        case .enterAccepts where changed: Prefs.enterAccepts = isChecked(.enterAccepts)
        case .spellFix where code == 1: Prefs.spellFix = selection(.spellFix) == 1
        case .typoFixDelay where code == 1:
            let choices = Prefs.typoFixDelayChoices
            Prefs.typoFixDelay = choices[min(max(selection(.typoFixDelay), 0), choices.count - 1)]
        case .enabled where changed:
            controller.enabled = isChecked(.enabled)
            controller.resetAll()
        case .startAtLogin where changed:
            if Package.isPackaged { Tray.open("ms-settings:startupapps") } else { StartAtLogin.isOn = isChecked(.startAtLogin) }
        case .diagnostics where changed: Diagnostics.enabled = isChecked(.diagnostics)
        case .openLog where changed: Tray.open(Diagnostics.file.path)
        case .reset where changed: Prefs.reset()
        case .update where changed:
            if Updater.available != nil { Updater.promptInstall() } else { Updater.check(userInitiated: true) }
        default:
            if id == 2, let handle { DestroyWindow(handle) }  // IDCANCEL: Esc
            return
        }
        refresh()
    }

    fileprivate static func colorStatic(dc: WPARAM, control: LPARAM) -> LRESULT {
        let context = HDC(bitPattern: UInt(dc))
        SetBkColor(context, GetSysColor(5))  // COLOR_WINDOW
        SetTextColor(context, grayTexts.contains(Int(control)) ? rgb(96, 96, 104) : GetSysColor(8))  // COLOR_WINDOWTEXT
        return LRESULT(Int(bitPattern: GetSysColorBrush(5)))
    }

    /// Moved to a monitor with another scale: new fonts, new layout, at the place Windows suggests.
    fileprivate static func dpiChanged(_ newDPI: UINT, suggested: LPARAM) {
        guard let handle else { return }
        dpi = newDPI
        makeFonts()
        layout()
        if let rect = UnsafeMutablePointer<RECT>(bitPattern: Int(suggested))?.pointee {
            SetWindowPos(handle, nil, rect.left, rect.top, 0, 0, UINT(0x1 | 0x4 | 0x10))  // SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE
        }
    }

    fileprivate static func destroyed() {
        handle = nil
        items = []
        footer = nil
        controls = [:]
        captions = [:]
    }
}

private let settingsProc: WNDPROC = { window, message, wParam, lParam in
    switch message {
    case UINT(WM_COMMAND):
        SettingsWindow.command(id: Int(wParam & 0xFFFF), code: Int((wParam >> 16) & 0xFFFF))
        return 0
    case UINT(0x138):  // WM_CTLCOLORSTATIC (labels and check boxes): the window's own background
        return SettingsWindow.colorStatic(dc: wParam, control: lParam)
    case UINT(0x2E0):  // WM_DPICHANGED
        SettingsWindow.dpiChanged(UINT(wParam & 0xFFFF), suggested: lParam)
        return 0
    case UINT(0x10):  // WM_CLOSE
        DestroyWindow(window)
        return 0
    case UINT(0x2):  // WM_DESTROY
        SettingsWindow.destroyed()
        return 0
    default:
        return DefWindowProcW(window, message, wParam, lParam)
    }
}
