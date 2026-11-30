// Windows adapter rules with no Win32 calls, so they are unit-tested on every platform (TouchWheelWinTests).

/// OLE drop effects (DROPEFFECT_COPY = 1, MOVE = 2, LINK = 4).
public let dropCopy: UInt32 = 1, dropMove: UInt32 = 2, dropLink: UInt32 = 4

/// Effect to report to the drag source. Never MOVE: Explorer deletes the source file after a drop that reports
/// MOVE, which would break "the original is never modified". Copy, else link, else refuse.
public func safeDropEffect(allowed: UInt32, overWedge: Bool) -> UInt32 {
    guard overWedge else { return 0 }
    if allowed & dropCopy != 0 { return dropCopy }
    if allowed & dropLink != 0 { return dropLink }
    return 0
}

/// Arguments for `wt.exe` (Windows Terminal) to open in `dir`. A trailing backslash would escape the closing quote.
public func terminalArguments(_ dir: String) -> String {
    "-d \"\(dir.hasSuffix("\\") ? dir + "." : dir)\""
}

/// Fallback when Windows Terminal isn't installed.
public func cmdArguments(_ dir: String) -> String {
    "/K cd /d \"\(dir.hasSuffix("\\") ? dir + "." : dir)\""
}

/// `SHFileOperationW` wants a double-NUL-terminated list of paths.
public func doubleNullList(_ paths: [String]) -> [UInt16] {
    paths.flatMap { Array($0.utf16) + [0] } + [0]
}
