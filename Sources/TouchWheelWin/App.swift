#if os(Windows)
import Foundation
import TouchWheelCore
import WinSDK

// Tray icon (the macOS menu-bar item), Launch at Login, balloon notifications and the Control-wheel actions.

let wmTray = UINT(WM_APP + 1)
let runKey = wide(#"Software\Microsoft\Windows\CurrentVersion\Run"#)
let valueName = wide("TouchWheel")
let hkcu = HKEY(bitPattern: UInt(0x8000_0001))   // HKEY_CURRENT_USER
var tray = NOTIFYICONDATAW()

/// Copies `s` into a fixed-size WCHAR tuple field (NOTIFYICONDATAW's szTip, szInfo…), truncating if needed.
func setField<T>(_ field: inout T, _ s: String) {
    withUnsafeMutableBytes(of: &field) { buf in
        let units = Array(s.utf16.prefix(buf.count / 2 - 1)) + [0]
        units.withUnsafeBytes { buf.copyMemory(from: $0) }
    }
}

public func runApp() {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT(bitPattern: -4))   // per-monitor v2
    OleInitialize(nil)
    let overlay = Overlay.shared
    overlay.create()

    // The tray icon talks to the overlay window; its messages are handled below.
    tray.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
    tray.hWnd = overlay.hwnd
    tray.uID = 1
    tray.uFlags = UINT(NIF_ICON | NIF_MESSAGE | NIF_TIP)
    tray.uCallbackMessage = wmTray
    tray.hIcon = LoadIconW(nil, UnsafePointer<WCHAR>(bitPattern: 32512))   // IDI_APPLICATION
    setField(&tray.szTip, "Touch Wheel")
    Shell_NotifyIconW(DWORD(NIM_ADD), &tray)   // its clicks arrive in Overlay.handle as wmTray

    var msg = MSG()
    while GetMessageW(&msg, nil, 0, 0) {
        TranslateMessage(&msg)
        DispatchMessageW(&msg)
    }
    Shell_NotifyIconW(DWORD(NIM_DELETE), &tray)
}

func showMenu(_ hwnd: HWND?) {
    let menu = CreatePopupMenu()
    defer { DestroyMenu(menu) }
    AppendMenuW(menu, UINT(MF_STRING) | (loginEnabled() ? UINT(MF_CHECKED) : 0), 1, wide("Launch at Login"))
    AppendMenuW(menu, UINT(MF_SEPARATOR), 0, nil)
    AppendMenuW(menu, UINT(MF_STRING), 2, wide("Quit Touch Wheel"))
    var p = POINT()
    GetCursorPos(&p)
    SetForegroundWindow(hwnd)   // otherwise the menu doesn't close when clicking elsewhere
    // The choice arrives as WM_COMMAND (Win32 BOOL imports as Bool, so TPM_RETURNCMD's id would be lost).
    TrackPopupMenu(menu, UINT(TPM_RIGHTBUTTON), p.x, p.y, 0, hwnd, nil)
    PostMessageW(hwnd, UINT(WM_NULL), 0, 0)
}

func menuCommand(_ id: Int) {
    switch id {
    case 1: setLogin(!loginEnabled())
    case 2: PostQuitMessage(0)
    default: break
    }
}

// MARK: Launch at Login (HKCU Run key: per user, no admin)

func loginEnabled() -> Bool {
    RegGetValueW(hkcu, runKey, valueName, dw(RRF_RT_REG_SZ), nil, nil, nil) == ERROR_SUCCESS
}

func setLogin(_ on: Bool) {
    guard on else { RegDeleteKeyValueW(hkcu, runKey, valueName); return }
    var exe = [WCHAR](repeating: 0, count: 32768)
    GetModuleFileNameW(nil, &exe, DWORD(exe.count))
    let command = wide("\"\(String(decoding: exe.prefix { $0 != 0 }, as: UTF16.self))\"")
    RegSetKeyValueW(hkcu, runKey, valueName, dw(REG_SZ), command, DWORD(command.count * 2))
}

// MARK: Notifications (tray balloons; the progress card isn't built on Windows yet)

func notify(_ title: String, _ body: String) {
    var n = tray
    n.uFlags = UINT(NIF_INFO)
    setField(&n.szInfoTitle, title)
    setField(&n.szInfo, body)
    Shell_NotifyIconW(DWORD(NIM_MODIFY), &n)
}

// MARK: Dropped on a wedge

func run(_ item: WheelItem, _ paths: [String]) {
    let urls = paths.map { URL(fileURLWithPath: $0) }
    switch item {
    case .action(.copyPath): copyPaths(paths)
    case .action(.terminal): openTerminal(urls)
    case .action(.delete): recycle(paths)
    case .action(.copy): transfer(urls, move: false)
    case .action(.move): transfer(urls, move: true)
    // ponytail: the rest are the next slices (decisions.md, open items); say so instead of silently doing nothing.
    default: notify(item.caption, "Not built on Windows yet.")
    }
}

func copyPaths(_ paths: [String]) {
    let text = wide(paths.joined(separator: "\r\n"))
    guard OpenClipboard(Overlay.shared.hwnd) else { return }
    defer { CloseClipboard() }
    EmptyClipboard()
    guard let mem = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(text.count * 2)), let dst = GlobalLock(mem) else { return }
    text.withUnsafeBytes { dst.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    GlobalUnlock(mem)
    SetClipboardData(UINT(CF_UNICODETEXT), mem)
    notify("Copy Path", paths.count == 1 ? paths[0] : "\(paths.count) paths copied")
}

/// Windows Terminal at each file's folder (or the folder itself); cmd.exe if Terminal isn't installed.
func openTerminal(_ urls: [URL]) {
    let folders = urls.map { url in
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? url : url.deletingLastPathComponent()
    }
    for dir in folders.reduce(into: [URL]()) { if !$0.contains($1) { $0.append($1) } } {
        let path = dir.withUnsafeFileSystemRepresentation { String(cString: $0!) }
        let r = ShellExecuteW(nil, wide("open"), wide("wt.exe"), wide(terminalArguments(path)), nil, SW_SHOWNORMAL)
        if Int(bitPattern: r) <= 32 {
            ShellExecuteW(nil, wide("open"), wide("cmd.exe"), wide(cmdArguments(path)), nil, SW_SHOWNORMAL)
        }
    }
}

/// Recycle Bin, undoable, no confirmation (same as the macOS Trash action).
func recycle(_ paths: [String]) {
    var list = doubleNullList(paths)
    let ok = list.withUnsafeMutableBufferPointer { buf -> Bool in
        var op = SHFILEOPSTRUCTW()
        op.wFunc = UINT(FO_DELETE)
        op.pFrom = UnsafePointer(buf.baseAddress)
        op.fFlags = FILEOP_FLAGS(FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT)
        return SHFileOperationW(&op) == 0
    }
    notify("Move to Recycle Bin", ok ? "\(paths.count == 1 ? "1 item" : "\(paths.count) items") moved" : "Couldn't recycle")
}

/// Asks for a folder, then copies or moves with the shared never-overwrite rule (`transfer` in TouchWheelCore).
func transfer(_ urls: [URL], move: Bool) {
    var info = BROWSEINFOW()
    let title = wide(move ? "Move to…" : "Copy to…")
    var dest: String?
    title.withUnsafeBufferPointer { t in
        info.lpszTitle = t.baseAddress
        info.ulFlags = UINT(BIF_RETURNONLYFSDIRS | BIF_NEWDIALOGSTYLE)
        guard let pidl = SHBrowseForFolderW(&info) else { return }
        defer { CoTaskMemFree(UnsafeMutableRawPointer(pidl)) }
        var buf = [WCHAR](repeating: 0, count: Int(MAX_PATH) + 1)
        if SHGetPathFromIDListW(pidl, &buf) { dest = String(decoding: buf.prefix { $0 != 0 }, as: UTF16.self) }
    }
    guard let dest else { return }   // cancelled: nothing changes
    let dir = URL(fileURLWithPath: dest, isDirectory: true)
    Task {
        for url in urls {
            do {
                let result = try await TouchWheelCore.transfer(url, to: dir, move: move)
                notify(move ? "Move" : "Copy", result == url ? "Already in \(dir.lastPathComponent)"
                                                            : "\(move ? "Moved" : "Copied") to \(dir.lastPathComponent)\\\(result.lastPathComponent)")
            } catch {
                notify(move ? "Move failed" : "Copy failed", "\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
    }
}
#endif
