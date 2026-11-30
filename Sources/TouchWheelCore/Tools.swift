import Foundation
#if canImport(CoreGraphics)
import CoreGraphics   // CGRect/CGSize initialisers live here on Apple platforms; Foundation has them elsewhere
#endif

/// Command wheel tools. Every tool writes a copy next to the source (`name compressed.jpg`, …), never the original.
/// The platform-free helpers live here; each platform adds the tools themselves in an extension.
public enum Tools {
    package static func inputFormat(_ source: URL) throws -> Format {
        guard let f = Format(fileExtension: source.pathExtension) else { throw ConvertError.unreadable(source.lastPathComponent) }
        return f
    }

    /// Output base name for a tool: `photo` + `cropped` → `photo cropped` (then `uniqueURL` adds ` 2`, ` 3`…).
    package static func name(_ source: URL, _ suffix: String) -> String {
        "\(source.deletingPathExtension().lastPathComponent) \(suffix)"
    }

    /// Largest rect of `aspect` (width / height, in pixels) centred in an image of `size`, as fractions.
    public static func largestRect(aspect: Double, in size: CGSize) -> CGRect {
        let imageAspect = size.width / size.height
        let w = aspect < imageAspect ? aspect / imageAspect : 1
        let h = aspect < imageAspect ? 1 : imageAspect / aspect
        return CGRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)
    }

    /// "0:01.60"
    public static func timecode(_ seconds: Double) -> String {
        let cs = Int((max(0, seconds) * 100).rounded())
        return String(format: "%d:%02d.%02d", cs / 6000, cs / 100 % 60, cs % 100)
    }

    /// "1:02.5", "62.5" or "0:01:02.5" → seconds.
    public static func seconds(fromTimecode text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for part in parts {
            guard let v = Double(part), v >= 0 else { return nil }
            total = total * 60 + v
        }
        return total
    }
}
