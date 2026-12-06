import WinSDK

/// The suggestion under the caret: topmost, never takes focus, clicks go through it.
final class Panel {
    private(set) var isVisible = false
    /// The caret box it was last placed under.
    private(set) var anchor = RECT()
    private var window: HWND?

    // Read by the window procedure (a C callback, so no captures).
    fileprivate static var text: [WCHAR] = []
    fileprivate static let hint = wide("Tab")
    fileprivate static var hintX: Int32 = 0
    fileprivate static var font: HFONT?
    fileprivate static let padding: Int32 = 10

    init() {
        let className = wideForever("SpaTypePanel")
        var windowClass = WNDCLASSEXW()
        windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        windowClass.lpfnWndProc = panelProc
        windowClass.hInstance = GetModuleHandleW(nil)
        windowClass.lpszClassName = className
        RegisterClassExW(&windowClass)

        // WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TRANSPARENT; WS_POPUP
        let exStyle = DWORD(0x8 | 0x80 | 0x0800_0000 | 0x0008_0000 | 0x20)
        window = CreateWindowExW(exStyle, className, nil, DWORD(0x8000_0000), 0, 0, 0, 0, nil, nil, GetModuleHandleW(nil), nil)
        SetLayeredWindowAttributes(window, 0, 240, DWORD(0x2))  // LWA_ALPHA
        var round: UInt32 = 2  // DWMWA_WINDOW_CORNER_PREFERENCE = DWMWCP_ROUND (Windows 11; ignored before)
        _ = DwmSetWindowAttribute(window, DWORD(33), &round, DWORD(MemoryLayout<UInt32>.size))

        let height = -Int32(15 * GetDpiForSystem() / 96)
        Panel.font = CreateFontW(height, 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 5, 0, wide("Malgun Gothic"))  // DEFAULT_CHARSET, CLEARTYPE_QUALITY
    }

    /// Shows `text` just under `caret` (a box in screen pixels), or above it when there's no room below,
    /// kept inside that monitor's work area.
    func show(_ text: String, near caret: RECT) {
        guard let window else { return }
        anchor = caret
        Panel.text = wide(text)
        let dc = GetDC(window)
        let previous = SelectObject(dc, UnsafeMutableRawPointer(Panel.font))
        var textSize = SIZE(), hintSize = SIZE()
        GetTextExtentPoint32W(dc, Panel.text, Int32(Panel.text.count - 1), &textSize)
        GetTextExtentPoint32W(dc, Panel.hint, Int32(Panel.hint.count - 1), &hintSize)
        SelectObject(dc, previous)
        ReleaseDC(window, dc)

        let gap: Int32 = 14
        Panel.hintX = Panel.padding + textSize.cx + gap
        let width = Panel.hintX + hintSize.cx + Panel.padding
        let height = max(textSize.cy, hintSize.cy) + 12
        var x = caret.left, y = caret.bottom + 4
        var monitor = MONITORINFO()
        monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        var box = caret
        if GetMonitorInfoW(MonitorFromRect(&box, DWORD(2)), &monitor) {  // MONITOR_DEFAULTTONEAREST
            let area = monitor.rcWork
            x = min(max(x, area.left), area.right - width)
            if y + height > area.bottom { y = caret.top - height - 4 }  // no room below: above the line instead
        }
        // HWND_TOPMOST; SWP_NOACTIVATE | SWP_SHOWWINDOW
        SetWindowPos(window, HWND(bitPattern: -1), x, y, width, height, UINT(0x10 | 0x40))
        InvalidateRect(window, nil, true)
        isVisible = true
    }

    func hide() {
        guard isVisible else { return }
        ShowWindow(window, 0)  // SW_HIDE
        isVisible = false
    }
}

private let panelProc: WNDPROC = { window, message, wParam, lParam in
    guard message == UINT(WM_PAINT) else { return DefWindowProcW(window, message, wParam, lParam) }
    var paint = PAINTSTRUCT()
    let dc = BeginPaint(window, &paint)
    var bounds = RECT()
    GetClientRect(window, &bounds)
    let background = CreateSolidBrush(rgb(36, 36, 40))
    FillRect(dc, &bounds, background)
    DeleteObject(UnsafeMutableRawPointer(background))

    SelectObject(dc, UnsafeMutableRawPointer(Panel.font))
    SetBkMode(dc, 1)  // TRANSPARENT
    let format = UINT(0x20 | 0x4 | 0x800)  // DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX
    var textRect = RECT(left: Panel.padding, top: 0, right: bounds.right, bottom: bounds.bottom)
    SetTextColor(dc, rgb(245, 245, 245))
    DrawTextW(dc, Panel.text, -1, &textRect, format)
    var hintRect = RECT(left: Panel.hintX, top: 0, right: bounds.right, bottom: bounds.bottom)
    SetTextColor(dc, rgb(150, 150, 160))
    DrawTextW(dc, Panel.hint, -1, &hintRect, format)
    EndPaint(window, &paint)
    return 0
}
