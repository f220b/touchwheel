#if os(Windows)
import Foundation
import TouchWheelCore
import WinSDK

// The wheel: drag detection, a layered always-on-top window drawn from the shared WheelGeometry, and the OLE
// drop target. Everything runs on the UI thread (Win32 message loop), like the macOS main actor.
//
// Detection mirrors macOS (decisions.md D1) without needing any permission: a low-level mouse hook only starts a
// 60 Hz timer on left-button-down; the timer stops on button-up, so an idle app does no work. Windows has no
// global "drag pasteboard", so once the mouse has moved past the drag threshold with a modifier held, the window
// opens as an invisible probe (alpha 1/255, still a drop target). It draws the wheel only when an OLE drag with
// files (CF_HDROP) enters it; no files within 400 ms means it was an ordinary drag, and it stays hidden.

let timerID: UINT_PTR = 1
let wmRunDrop = UINT(WM_APP + 2)

func dw<T: BinaryInteger>(_ x: T) -> DWORD { DWORD(truncatingIfNeeded: x) }
func wide(_ s: String) -> [WCHAR] { Array(s.utf16) + [0] }
func key(_ vk: Int32) -> Bool { GetAsyncKeyState(vk) < 0 }

final class Overlay {
    static let shared = Overlay()
    var hwnd: HWND?

    // Drag state.
    var timerRunning = false
    var downAt = POINT(), moved = false, rejected = false
    var visible = false, shownAt = 0.0
    var wheel: Wheel = .convert
    var center = POINT()
    var scale = 1.0
    var files: [String] = []
    var items: [WheelItem] = []
    var hovered: Int?
    var pending: (WheelItem, [String])?

    func create() {
        let className = wide("TouchWheelOverlay")
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.lpfnWndProc = { hwnd, msg, wParam, lParam in Overlay.shared.handle(hwnd, msg, wParam, lParam) }
        wc.hInstance = GetModuleHandleW(nil)
        className.withUnsafeBufferPointer { wc.lpszClassName = $0.baseAddress; RegisterClassExW(&wc) }
        hwnd = CreateWindowExW(dw(WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW), className, nil,
                               dw(WS_POPUP), 0, 0, 1, 1, nil, nil, GetModuleHandleW(nil), nil)
        _ = RegisterDragDrop(hwnd, DropTarget.make())
        // A low-level mouse hook needs no admin rights or permission prompt. It only flips the timer on.
        _ = SetWindowsHookExW(WH_MOUSE_LL, { code, wParam, lParam in
            if code >= 0, wParam == WPARAM(WM_LBUTTONDOWN) { Overlay.shared.mouseDown() }
            return CallNextHookEx(nil, code, wParam, lParam)
        }, GetModuleHandleW(nil), 0)
    }

    func mouseDown() {
        guard !timerRunning else { return }
        timerRunning = true
        GetCursorPos(&downAt)
        moved = false
        rejected = false
        SetTimer(hwnd, timerID, 16, nil)
    }

    func tick() {
        guard key(VK_LBUTTON) else {
            KillTimer(hwnd, timerID)
            timerRunning = false
            if visible { hide() }   // a drop has already been handled by Drop(), which runs before button-up
            return
        }
        var p = POINT()
        GetCursorPos(&p)
        if !moved {
            let tx = GetSystemMetrics(SM_CXDRAG), ty = GetSystemMetrics(SM_CYDRAG)
            guard abs(p.x - downAt.x) > tx || abs(p.y - downAt.y) > ty else { return }
            moved = true
        }
        guard !rejected, let held = Wheel.held(shift: key(VK_SHIFT), command: key(VK_CONTROL), control: key(VK_MENU)) else {
            if visible { hide() }   // modifier released: cancel
            return
        }
        if !visible {
            show(held, at: p)
        } else if held != wheel {
            wheel = held
            items = files.isEmpty ? [] : wheelItems(held, for: files.map { URL(fileURLWithPath: $0) }, canWrite: canWrite)
            render()
        }
        if files.isEmpty, now() - shownAt > 0.4 { hide(); rejected = true }
    }

    func show(_ held: Wheel, at p: POINT) {
        wheel = held
        center = p
        files = []
        items = []
        hovered = nil
        visible = true
        shownAt = now()
        render()   // invisible probe until DragEnter brings files
        ShowWindow(hwnd, SW_SHOWNOACTIVATE)
    }

    func hide() {
        visible = false
        ShowWindow(hwnd, SW_HIDE)
    }

    /// Called by DragEnter with the dragged files.
    func enter(_ paths: [String]) {
        files = paths
        items = wheelItems(wheel, for: paths.map { URL(fileURLWithPath: $0) }, canWrite: canWrite)
        render()
    }

    /// Wedge under a screen point (physical pixels), if any. Same hit test as macOS.
    func segment(at p: POINTL) -> Int? {
        let dx = Double(p.x - center.x) / scale, dy = Double(center.y - p.y) / scale   // y up, in points
        return WheelGeometry.segment(at: CGPoint(x: dx, y: dy), count: items.count)
    }

    func hover(_ p: POINTL) {
        let s = segment(at: p)
        if s != hovered { hovered = s; render() }
    }

    /// Records the drop and runs it after DoDragDrop has returned (dialogs must not open inside the drag loop).
    func drop(_ paths: [String], at p: POINTL) -> Bool {
        guard let s = segment(at: p), items.indices.contains(s) else { return false }
        pending = (items[s], paths)
        hide()
        PostMessageW(hwnd, wmRunDrop, 0, 0)
        return true
    }

    func handle(_ hwnd: HWND?, _ msg: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
        switch Int32(msg) {
        case WM_TIMER: tick(); return 0
        case Int32(wmRunDrop):
            if let (item, paths) = pending { pending = nil; run(item, paths) }
            return 0
        case WM_COMMAND:   // tray menu choice
            menuCommand(Int(wParam & 0xFFFF))
            return 0
        case Int32(wmTray):
            if lParam == LPARAM(WM_RBUTTONUP) || lParam == LPARAM(WM_LBUTTONUP) { showMenu(hwnd) }
            return 0
        default: return DefWindowProcW(hwnd, msg, wParam, lParam)
        }
    }

    // MARK: Drawing

    /// Draws the wheel into a premultiplied BGRA bitmap and hands it to the layered window. Wedge shapes come from
    /// the same angle/radius rules as the hit test (no rounded corners; see decisions.md).
    func render() {
        guard let hwnd else { return }
        // Move first, so GetDpiForWindow reports the monitor under the cursor (per-monitor DPI aware).
        SetWindowPos(hwnd, HWND(bitPattern: -1), center.x, center.y, 1, 1, UINT(SWP_NOACTIVATE))
        scale = Double(GetDpiForWindow(hwnd)) / 96
        let d = Double(WheelGeometry.diameter), captionH = 44.0
        let w = Int(d * scale), h = Int((d + captionH) * scale)
        let cx = Double(w) / 2, cy = d * scale / 2

        let screen = GetDC(nil)
        defer { ReleaseDC(nil, screen) }
        let mem = CreateCompatibleDC(screen)
        defer { DeleteDC(mem) }
        var bmi = BITMAPINFO()
        bmi.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        bmi.bmiHeader.biWidth = LONG(w)
        bmi.bmiHeader.biHeight = -LONG(h)   // top-down
        bmi.bmiHeader.biPlanes = 1
        bmi.bmiHeader.biBitCount = 32
        var bits: UnsafeMutableRawPointer?
        guard let dib = CreateDIBSection(mem, &bmi, UINT(DIB_RGB_COLORS), &bits, nil, 0), let bits else { return }
        defer { DeleteObject(dib) }
        let old = SelectObject(mem, dib)
        defer { SelectObject(mem, old) }
        let px = bits.assumingMemoryBound(to: UInt8.self)

        if files.isEmpty {
            for i in 0..<(w * h) { px[i * 4 + 3] = 1 }   // probe: invisible, but still under the cursor for OLE
        } else {
            drawWheel(px, w, h, cx, cy)
            drawText(mem, px, w, h, cx, cy)
        }

        var size = SIZE(cx: LONG(w), cy: LONG(h))
        var src = POINT(), dst = POINT(x: center.x - LONG(cx), y: center.y - LONG(cy))
        var blend = BLENDFUNCTION(BlendOp: BYTE(AC_SRC_OVER), BlendFlags: 0, SourceConstantAlpha: 255, AlphaFormat: BYTE(AC_SRC_ALPHA))
        UpdateLayeredWindow(hwnd, screen, &dst, &size, mem, &src, 0, &blend, dw(ULW_ALPHA))
    }

    func drawWheel(_ px: UnsafeMutablePointer<UInt8>, _ w: Int, _ h: Int, _ cx: Double, _ cy: Double) {
        let n = items.count, step = n > 0 ? 2 * Double.pi / Double(n) : 0
        let inner = Double(WheelGeometry.innerRadius), outer = Double(WheelGeometry.outerRadius)
        let base = Double(WheelGeometry.baseRadius), gap = Double(WheelGeometry.gap)
        func clamp(_ v: Double) -> Double { min(1, max(0, v)) }
        for y in 0..<h {
            for x in 0..<w {
                let dx = (Double(x) + 0.5 - cx) / scale, dy = (cy - Double(y) - 0.5) / scale
                let r = (dx * dx + dy * dy).squareRoot()
                // Base disc: dark, slightly translucent (Windows layered windows get no blur; decisions.md).
                var a = clamp((base - r) * scale + 0.5) * 0.88
                var (cr, cg, cb) = (0.12, 0.12, 0.14)
                if n > 0, let s = WheelGeometry.segment(at: CGPoint(x: dx, y: dy), count: n) {
                    var theta = atan2(dx, dy) - Double(s) * step
                    theta = remainder(theta, 2 * Double.pi)
                    let edge = (step / 2 - abs(theta)) * r - gap / 2           // distance to the gap, in points
                    let cov = clamp(min(r - inner, outer - r, edge) * scale + 0.5)
                    let lit: (Double, Double, Double) = s == hovered
                        ? (items[s].isDestructive ? (1, 0.23, 0.19) : (1, 0.333, 0))   // #FF3B30 / #FF5500
                        : (0.26, 0.26, 0.29)
                    cr += (lit.0 - cr) * cov; cg += (lit.1 - cg) * cov; cb += (lit.2 - cb) * cov
                    a += (1 - a) * cov * 0.6
                }
                let o = (y * w + x) * 4
                px[o] = UInt8(cb * a * 255); px[o + 1] = UInt8(cg * a * 255); px[o + 2] = UInt8(cr * a * 255); px[o + 3] = UInt8(a * 255)
            }
        }
    }

    /// GDI text clears alpha, so labels are drawn white-on-black into a second bitmap and used as a coverage mask.
    func drawText(_ dc: HDC?, _ px: UnsafeMutablePointer<UInt8>, _ w: Int, _ h: Int, _ cx: Double, _ cy: Double) {
        var bmi = BITMAPINFO()
        bmi.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        bmi.bmiHeader.biWidth = LONG(w); bmi.bmiHeader.biHeight = -LONG(h); bmi.bmiHeader.biPlanes = 1; bmi.bmiHeader.biBitCount = 32
        var bits: UnsafeMutableRawPointer?
        guard let maskDC = CreateCompatibleDC(dc), let dib = CreateDIBSection(maskDC, &bmi, UINT(DIB_RGB_COLORS), &bits, nil, 0),
              let bits else { return }
        defer { DeleteObject(dib); DeleteDC(maskDC) }
        let oldBmp = SelectObject(maskDC, dib)
        let font = CreateFontW(-Int32(12 * scale), 0, 0, 0, FW_SEMIBOLD, 0, 0, 0, dw(DEFAULT_CHARSET), dw(OUT_DEFAULT_PRECIS),
                               dw(CLIP_DEFAULT_PRECIS), dw(ANTIALIASED_QUALITY), dw(DEFAULT_PITCH), wide("Segoe UI"))
        let oldFont = SelectObject(maskDC, font)
        defer { SelectObject(maskDC, oldFont); DeleteObject(font); SelectObject(maskDC, oldBmp) }
        SetBkMode(maskDC, TRANSPARENT)
        SetTextColor(maskDC, 0x00FF_FFFF)

        func text(_ s: String, x: Double, y: Double) {
            var r = RECT(left: LONG(x - 60 * scale), top: LONG(y - 10 * scale), right: LONG(x + 60 * scale), bottom: LONG(y + 10 * scale))
            _ = DrawTextW(maskDC, wide(s), -1, &r, UINT(DT_CENTER | DT_VCENTER | DT_SINGLELINE))
        }
        for (i, item) in items.enumerated() {
            let o = WheelGeometry.labelOffset(index: i, count: items.count)   // y-down points
            text(item.label, x: cx + Double(o.width) * scale, y: cy + Double(o.height) * scale)
        }
        text(sizeText(files), x: cx, y: cy)
        let caption = hovered.flatMap { items.indices.contains($0) ? items[$0].caption : nil } ?? wheel.title
        text(caption, x: cx, y: Double(h) - 22 * scale)

        let mask = bits.assumingMemoryBound(to: UInt8.self)
        for i in 0..<(w * h) {
            let t = Double(mask[i * 4]) / 255
            guard t > 0 else { continue }
            for c in 0..<4 { px[i * 4 + c] = UInt8(255 * t + Double(px[i * 4 + c]) * (1 - t)) }
        }
    }
}

func now() -> Double { Double(GetTickCount64()) / 1000 }

/// "3 items · 2.1 MB", "Folder" or "840 KB", as on macOS.
func sizeText(_ paths: [String]) -> String {
    let sizes = paths.map { (try? FileManager.default.attributesOfItem(atPath: $0)[.type] as? FileAttributeType) == .typeDirectory
        ? nil : (try? FileManager.default.attributesOfItem(atPath: $0)[.size] as? Int) ?? nil }
    if paths.count == 1, sizes[0] == nil { return "Folder" }
    let text = ByteCountFormatter.string(fromByteCount: Int64(sizes.reduce(0) { $0 + ($1 ?? 0) }), countStyle: .file)
    return paths.count == 1 ? text : "\(paths.count) items · \(text)"
}

/// Image outputs Windows can write in this slice: none yet (WIC conversion is the next step), so the Convert
/// wheel shows non-image targets only. ponytail: replace with a WIC encoder probe when image conversion lands.
func canWrite(_ format: Format) -> Bool { format.kind != .image }

// MARK: OLE drop target

/// Minimal IDropTarget: one static instance, so reference counting is a no-op. It only ever reads the file list
/// and never reports MOVE (see safeDropEffect), so the source file is never touched.
enum DropTarget {
    static let vtbl = IDropTargetVtbl(
        QueryInterface: { this, riid, out in
            guard let riid, let out else { return HRESULT(bitPattern: 0x8000_4003) }   // E_POINTER (a C cast macro, not imported)
            var unknown = IID_IUnknown, target = IID_IDropTarget
            let size = MemoryLayout<IID>.size   // IsEqualGUID is a C macro, so compare bytes
            if memcmp(riid, &unknown, size) == 0 || memcmp(riid, &target, size) == 0 { out.pointee = UnsafeMutableRawPointer(this); return S_OK }
            out.pointee = nil
            return HRESULT(bitPattern: 0x8000_4002)   // E_NOINTERFACE
        },
        AddRef: { _ in 1 },
        Release: { _ in 1 },
        DragEnter: { _, data, _, pt, effect in
            let paths = files(in: data)
            if !paths.isEmpty { Overlay.shared.enter(paths) }
            effect?.pointee = safeDropEffect(allowed: effect?.pointee ?? 0, overWedge: Overlay.shared.segment(at: pt) != nil)
            return S_OK
        },
        DragOver: { _, _, pt, effect in
            Overlay.shared.hover(pt)
            effect?.pointee = safeDropEffect(allowed: effect?.pointee ?? 0, overWedge: Overlay.shared.segment(at: pt) != nil)
            return S_OK
        },
        DragLeave: { _ in S_OK },
        Drop: { _, data, _, pt, effect in
            let allowed = effect?.pointee ?? 0
            let ok = Overlay.shared.drop(files(in: data), at: pt)
            effect?.pointee = safeDropEffect(allowed: allowed, overWedge: ok)
            return S_OK
        })
    /// Allocated once and never freed, so the pointers OLE holds stay valid for the life of the process.
    static func make() -> UnsafeMutablePointer<IDropTarget> {
        let table = UnsafeMutablePointer<IDropTargetVtbl>.allocate(capacity: 1)
        table.initialize(to: vtbl)
        let object = UnsafeMutablePointer<IDropTarget>.allocate(capacity: 1)
        object.initialize(to: IDropTarget(lpVtbl: table))
        return object
    }

    /// Paths from a CF_HDROP payload; empty when the drag carries no files.
    static func files(in data: UnsafeMutablePointer<IDataObject>?) -> [String] {
        guard let data else { return [] }
        var format = FORMATETC(cfFormat: CLIPFORMAT(CF_HDROP), ptd: nil, dwAspect: dw(DVASPECT_CONTENT.rawValue), lindex: -1,
                               tymed: dw(TYMED_HGLOBAL.rawValue))
        var medium = STGMEDIUM()
        guard data.pointee.lpVtbl.pointee.GetData?(data, &format, &medium) == S_OK else { return [] }
        defer { ReleaseStgMedium(&medium) }
        let drop = medium.hGlobal?.assumingMemoryBound(to: HDROP__.self)
        let count = DragQueryFileW(drop, 0xFFFF_FFFF, nil, 0)
        return (0..<count).map { (i: UINT) -> String in
            var buf = [WCHAR](repeating: 0, count: Int(DragQueryFileW(drop, i, nil, 0)) + 1)
            DragQueryFileW(drop, i, &buf, UINT(buf.count))
            return String(decoding: buf.prefix { $0 != 0 }, as: UTF16.self)
        }
    }
}
#endif
