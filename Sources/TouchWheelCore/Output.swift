import Foundation

/// `name.ext`, else `name 2.ext`, `name 3.ext`… — the first one that doesn't exist yet. Empty `ext` = folder.
public func uniqueURL(in dir: URL, name: String, ext: String,
                      exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
    var n = 1
    while true {
        let base = n == 1 ? name : "\(name) \(n)"
        let url = dir.appendingPathComponent(ext.isEmpty ? base : "\(base).\(ext)")
        if !exists(url) { return url }
        n += 1
    }
}

/// Where output for `source` goes: its own folder, or ~/Downloads when that isn't writable.
public func outputDirectory(for source: URL) -> (url: URL, isFallback: Bool) {
    let dir = source.deletingLastPathComponent()
    if FileManager.default.isWritableFile(atPath: dir.path) { return (dir, false) }
    return (FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0], true)
}

/// Moves (or copies) `item` into `dir` under a collision-free name. Never overwrites.
package func place(_ item: URL, in dir: URL, name: String, ext: String, copy: Bool = false) throws -> URL {
    for _ in 0..<1000 {
        let dest = uniqueURL(in: dir, name: name, ext: ext)
        do {
            if copy {
                try FileManager.default.copyItem(at: item, to: dest)
            } else {
                try FileManager.default.moveItem(at: item, to: dest)
            }
            return dest
        } catch CocoaError.fileWriteFileExists {
            continue   // someone took the name between the check and the move
        }
    }
    throw ConvertError.failed("Couldn't find a free file name in \(dir.path)")
}

/// Compares paths, not URLs: Windows Foundation gives `deletingLastPathComponent()` a trailing slash that a
/// plain folder URL lacks, so URL equality said "different" and Move renamed the file inside its own folder.
/// ponytail: case-sensitive; on Windows "c:\x" vs "C:\x" renames to `name 2` instead of a no-op (nothing lost).
func sameFolder(_ a: URL, _ b: URL) -> Bool {
    func key(_ u: URL) -> String {
        var p = u.standardizedFileURL.path
        while p.count > 1, p.hasSuffix("/") || p.hasSuffix("\\") { p.removeLast() }
        return p
    }
    return key(a) == key(b)
}

/// Copy or Move from the Control wheel: same naming rules as conversions, so nothing is overwritten.
/// Returns the new location; moving into the folder it is already in does nothing.
@concurrent
public func transfer(_ item: URL, to dir: URL, move: Bool) async throws -> URL {
    if move, sameFolder(item.deletingLastPathComponent(), dir) { return item }
    let isFolder = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    let name = isFolder ? item.lastPathComponent : item.deletingPathExtension().lastPathComponent
    return try place(item, in: dir, name: name, ext: isFolder ? "" : item.pathExtension, copy: !move)
}

public enum ConvertError: LocalizedError {
    case unreadable(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let name): "Couldn't read \(name)"
        case .failed(let message): message
        }
    }
}

public struct ConvertResult: Sendable {
    public let url: URL
    /// True when the source folder wasn't writable and the output went to ~/Downloads.
    public let inDownloads: Bool
}

/// Runs `write` into a temp item, then moves the result next to `source` as `name.ext` (collision-safe;
/// ~/Downloads if that folder isn't writable). On failure the temp folder is removed, so nothing is left behind.
package func produce(nextTo source: URL, name: String, ext: String,
                     _ write: (URL) async throws -> Void) async throws -> ConvertResult {
    let (dir, fallback) = outputDirectory(for: source)
    let work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: dir, create: true)
    defer { try? FileManager.default.removeItem(at: work) }
    let temp = work.appendingPathComponent(ext.isEmpty ? "out" : "out.\(ext)")
    try await write(temp)
    return ConvertResult(url: try place(temp, in: dir, name: name, ext: ext), inDownloads: fallback)
}
