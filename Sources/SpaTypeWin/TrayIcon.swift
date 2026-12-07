import WinSDK

/// The tray icon, drawn in code like the Mac's `MenuBarIcon`: a solid keycap with "s" top-right and "ㄴ" bottom-left
/// knocked out of it, in one color that follows the taskbar (dark on a light taskbar, white on a dark one).
/// An orange-red dot top-right while an update is waiting; faded while SpaType is off.
///
/// Drawn at 4× with GDI, then averaged down, so the edges are smooth at every tray size (16 px at 100%, 24 at 150%…).
enum TrayIcon {
    /// Units of the Mac's 18 pt menu bar icon, so the proportions match.
    private static let units = 18.0
    private static let badgeColor: (r: Double, g: Double, b: Double) = (0xF2, 0x50, 0x22)

    /// The icon for the tray at `size` pixels, or nil if GDI fails (the caller falls back to SpaType.ico).
    static func make(size: Int, light: Bool, badge: Bool, dimmed: Bool) -> HICON? {
        guard size > 0, let covered = coverage(size: size, badge: badge) else { return nil }
        let (key, dot) = covered
        let ink: Double = light ? 0x1C : 0xFF
        let fade = dimmed ? 0.4 : 1.0
        var pixels = [UInt32](repeating: 0, count: size * size)  // BGRA, straight alpha (as in .ico files)
        for i in 0..<pixels.count {
            let k = Double(key[i]) / 255 * fade, d = Double(dot[i]) / 255 * fade
            let alpha = d + k * (1 - d)
            guard alpha > 0 else { continue }
            func channel(_ dotColor: Double) -> UInt32 { UInt32(((dotColor * d + ink * k * (1 - d)) / alpha).rounded()) }
            pixels[i] = UInt32((alpha * 255).rounded()) << 24 | channel(badgeColor.r) << 16 | channel(badgeColor.g) << 8 | channel(badgeColor.b)
        }
        return icon(from: pixels, size: size)
    }

    /// How much of each pixel (row by row, 0–255) the keycap and the dot cover. Public for the self-test.
    static func coverage(size: Int, badge: Bool) -> (key: [UInt8], dot: [UInt8])? {
        let scale = 4, big = size * scale
        let u = Double(big) / units
        guard let canvas = Canvas(size: big) else { return nil }
        defer { canvas.close() }

        // With a dot the key shrinks toward the bottom-left, leaving the top-right corner for it.
        let key = badge ? (left: 0.5, top: 3.5, right: 14.5, bottom: 17.5) : (left: 1.0, top: 1.0, right: 17.0, bottom: 17.0)
        let side = key.right - key.left, radius = 3.6 * side / 16
        canvas.roundRect(Int32(key.left * u), Int32(key.top * u), Int32(key.right * u), Int32(key.bottom * u), Int32(2 * radius * u))
        let inset = 3.0 * side / 16, em = side / 16
        canvas.knockOut("s", font: "Segoe UI Black", weight: 900, height: 7.4 * em * u,
                        corner: (x: (key.right - inset) * u, y: (key.top + inset) * u), topRight: true)
        canvas.knockOut("ㄴ", font: "Malgun Gothic", weight: 700, height: 8.6 * em * u,
                        corner: (x: (key.left + inset) * u, y: (key.bottom - inset) * u), topRight: false)

        let dotCenter = (x: 14.6, y: 3.4), dotRadius = 3.0, gap = 1.3
        var keyCoverage = [UInt8](repeating: 0, count: size * size)
        var dotCoverage = [UInt8](repeating: 0, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                var keySum = 0, dotSum = 0
                for sy in 0..<scale {
                    for sx in 0..<scale {
                        let px = x * scale + sx, py = y * scale + sy
                        var inKey = canvas.pixel(px, py) > 127
                        if badge {
                            let dx = (Double(px) + 0.5) / u - dotCenter.x, dy = (Double(py) + 0.5) / u - dotCenter.y
                            let distance = (dx * dx + dy * dy).squareRoot()
                            if distance <= dotRadius { dotSum += 1 }
                            if distance <= dotRadius + gap { inKey = false }  // a clear ring around the dot
                        }
                        if inKey { keySum += 1 }
                    }
                }
                keyCoverage[y * size + x] = UInt8(keySum * 255 / (scale * scale))
                dotCoverage[y * size + x] = UInt8(dotSum * 255 / (scale * scale))
            }
        }
        return (keyCoverage, dotCoverage)
    }

    /// The tray's icon size: the small-icon metric at the taskbar's DPI.
    static var traySize: Int {
        let taskbar = FindWindowW(wide("Shell_TrayWnd"), nil)
        var dpi = taskbar.map { GetDpiForWindow($0) } ?? 0
        if dpi == 0 { dpi = GetDpiForSystem() }
        return Int(GetSystemMetricsForDpi(49, dpi))  // SM_CXSMICON
    }

    /// The taskbar is light (Settings → 개인 설정 → 색 → 기본 Windows 모드 = 밝게).
    static var lightTaskbar: Bool {
        let currentUser = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))  // HKEY_CURRENT_USER
        var value: DWORD = 0
        var size = DWORD(MemoryLayout<DWORD>.size)
        let key = wide("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize")
        guard RegGetValueW(currentUser, key, wide("SystemUsesLightTheme"), DWORD(0x10), nil, &value, &size) == 0 else {
            return false  // Windows 11's default taskbar is dark
        }
        return value != 0
    }

    private static func icon(from pixels: [UInt32], size: Int) -> HICON? {
        var header = BITMAPINFO()
        header.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        header.bmiHeader.biWidth = LONG(size)
        header.bmiHeader.biHeight = -LONG(size)  // top-down
        header.bmiHeader.biPlanes = 1
        header.bmiHeader.biBitCount = 32
        var bits: UnsafeMutableRawPointer?
        guard let color = CreateDIBSection(nil, &header, UINT(0), &bits, nil, 0), let bits else { return nil }  // DIB_RGB_COLORS
        defer { DeleteObject(UnsafeMutableRawPointer(color)) }
        pixels.withUnsafeBytes { bits.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        // The AND mask is ignored where the color bitmap has alpha, but must exist: all zeros.
        let maskBytes = [UInt8](repeating: 0, count: ((size + 15) / 16) * 2 * size)
        guard let mask = CreateBitmap(Int32(size), Int32(size), 1, 1, maskBytes) else { return nil }
        defer { DeleteObject(UnsafeMutableRawPointer(mask)) }
        var info = ICONINFO(fIcon: true, xHotspot: 0, yHotspot: 0, hbmMask: mask, hbmColor: color)
        return CreateIconIndirect(&info)
    }
}

/// A white-on-black 32-bit GDI drawing surface (only the red channel is read back).
private struct Canvas {
    let dc: HDC
    let bitmap: HBITMAP
    let previous: HGDIOBJ?
    let bits: UnsafeMutablePointer<UInt32>
    let size: Int

    init?(size: Int) {
        var header = BITMAPINFO()
        header.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        header.bmiHeader.biWidth = LONG(size)
        header.bmiHeader.biHeight = -LONG(size)
        header.bmiHeader.biPlanes = 1
        header.bmiHeader.biBitCount = 32
        var raw: UnsafeMutableRawPointer?
        guard let dc = CreateCompatibleDC(nil) else { return nil }
        guard let bitmap = CreateDIBSection(dc, &header, UINT(0), &raw, nil, 0), let raw else {
            DeleteDC(dc)
            return nil
        }
        let pixels = raw.bindMemory(to: UInt32.self, capacity: size * size)
        pixels.initialize(repeating: 0, count: size * size)
        self.dc = dc
        self.bitmap = bitmap
        self.size = size
        bits = pixels
        previous = SelectObject(dc, UnsafeMutableRawPointer(bitmap))
    }

    func close() {
        SelectObject(dc, previous)
        DeleteObject(UnsafeMutableRawPointer(bitmap))
        DeleteDC(dc)
    }

    func pixel(_ x: Int, _ y: Int) -> UInt32 { (bits[y * size + x] >> 16) & 0xFF }

    func roundRect(_ left: Int32, _ top: Int32, _ right: Int32, _ bottom: Int32, _ diameter: Int32) {
        let brush = SelectObject(dc, GetStockObject(0))  // WHITE_BRUSH
        let pen = SelectObject(dc, GetStockObject(8))  // NULL_PEN
        RoundRect(dc, left, top, right + 1, bottom + 1, diameter, diameter)  // NULL_PEN draws one pixel short
        SelectObject(dc, pen)
        SelectObject(dc, brush)
    }

    /// Draws `text` in black so its inked part (not its line box) sits against `corner`.
    func knockOut(_ text: String, font name: String, weight: Int32, height: Double, corner: (x: Double, y: Double), topRight: Bool) {
        guard let font = CreateFontW(-Int32(height.rounded()), 0, 0, 0, weight, 0, 0, 0, 1, 0, 0, 3, 0, wide(name)) else { return }  // NONANTIALIASED_QUALITY
        defer { DeleteObject(UnsafeMutableRawPointer(font)) }
        let previousFont = SelectObject(dc, UnsafeMutableRawPointer(font))
        defer { SelectObject(dc, previousFont) }
        guard let unit = text.utf16.first else { return }
        var metrics = GLYPHMETRICS()
        var identity = MAT2(eM11: FIXED(fract: 0, value: 1), eM12: FIXED(fract: 0, value: 0),
                            eM21: FIXED(fract: 0, value: 0), eM22: FIXED(fract: 0, value: 1))
        guard GetGlyphOutlineW(dc, UINT(unit), UINT(0), &metrics, 0, nil, &identity) != DWORD(0xFFFF_FFFF) else { return }  // GGO_METRICS
        let width = Int32(metrics.gmBlackBoxX), height = Int32(metrics.gmBlackBoxY)
        let origin = metrics.gmptGlyphOrigin  // ink's top-left, from the pen position on the baseline (y up)
        let x = topRight ? Int32(corner.x.rounded()) - width - origin.x : Int32(corner.x.rounded()) - origin.x
        let y = topRight ? Int32(corner.y.rounded()) + origin.y : Int32(corner.y.rounded()) - height + origin.y
        SetTextAlign(dc, UINT(24))  // TA_BASELINE | TA_LEFT
        SetBkMode(dc, 1)  // TRANSPARENT
        SetTextColor(dc, 0)
        let units = Array(text.utf16)
        TextOutW(dc, x, y, units, Int32(units.count))
    }
}
