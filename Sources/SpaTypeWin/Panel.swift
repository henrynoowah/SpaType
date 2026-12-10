import WinSDK

/// The suggestion under the caret: topmost, never takes focus, clicks go through it.
final class Panel {
    private(set) var isVisible = false
    /// The caret box it was last placed under.
    private(set) var anchor = RECT()
    private var window: HWND?

    /// One line of the panel, as the Mac's: the route (영 → 한), the preview, then the hint.
    fileprivate struct Line {
        var text: [WCHAR]
        var font: HFONT?
        var color: COLORREF
        var rect = RECT()
    }

    // Read by the window procedure (a C callback, so no captures).
    fileprivate static var lines: [Line] = []
    fileprivate static var small: HFONT?
    fileprivate static var large: HFONT?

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

        // DEFAULT_CHARSET, CLEARTYPE_QUALITY
        Panel.small = CreateFontW(-scaled(12), 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 5, 0, wide("Malgun Gothic"))
        Panel.large = CreateFontW(-scaled(16), 0, 0, 0, 600, 0, 0, 0, 1, 0, 0, 5, 0, wide("Malgun Gothic"))
    }

    /// Shows the three lines just under `caret` (a box in screen pixels), or above it when there's no room below,
    /// kept inside that monitor's work area.
    func show(route: String, preview: String, hint: String, near caret: RECT) {
        guard let window else { return }
        anchor = caret
        var lines = [
            Line(text: wide(route), font: Panel.small, color: rgb(160, 160, 170)),
            Line(text: wide(preview), font: Panel.large, color: rgb(245, 245, 245)),
            Line(text: wide(hint), font: Panel.small, color: rgb(120, 120, 130)),
        ]
        let padX = scaled(11), padY = scaled(7), spacing = scaled(2)
        let dc = GetDC(window)
        var widest: Int32 = 0, top = padY
        for i in lines.indices {
            let previous = SelectObject(dc, UnsafeMutableRawPointer(lines[i].font))
            var size = SIZE()
            GetTextExtentPoint32W(dc, lines[i].text, Int32(lines[i].text.count - 1), &size)
            SelectObject(dc, previous)
            widest = max(widest, size.cx)
            lines[i].rect = RECT(left: padX, top: top, right: 0, bottom: top + size.cy)
            top += size.cy + spacing
        }
        ReleaseDC(window, dc)
        // As on the Mac: 180–470 wide, a long preview cut short with "…".
        let width = min(max(widest + 2 * padX, scaled(180)), scaled(470))
        for i in lines.indices { lines[i].rect.right = width - padX }
        let height = top - spacing + padY
        Panel.lines = lines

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

    SetBkMode(dc, 1)  // TRANSPARENT
    let format = UINT(0x20 | 0x800 | 0x8000)  // DT_SINGLELINE | DT_NOPREFIX | DT_END_ELLIPSIS
    for var line in Panel.lines {
        SelectObject(dc, UnsafeMutableRawPointer(line.font))
        SetTextColor(dc, line.color)
        DrawTextW(dc, line.text, -1, &line.rect, format)
    }
    EndPaint(window, &paint)
    return 0
}

/// `points` at the system's scale (96 DPI = 100%).
private func scaled(_ points: Int32) -> Int32 { points * Int32(GetDpiForSystem()) / 96 }
