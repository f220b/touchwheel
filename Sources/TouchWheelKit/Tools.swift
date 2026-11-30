import AVFoundation
import Foundation
import ImageIO
import TouchWheelCore

/// One row in the Metadata window.
public struct MetadataField: Hashable, Sendable {
    public let group: String
    public let key: String
    public let value: String
    /// A plain string or number that maps to an EXIF/TIFF/GPS/IPTC tag, so it can be changed or removed.
    public var editable = false
    var isNumber = false
    /// Position in the asset's metadata list (audio and video), to find the item again when saving.
    var index: Int?
}

extension Tools {
    // MARK: Compress

    /// Image: scales pixel size by `scale` and re-encodes in the same format at `quality`.
    /// With `targetBytes`, lowers quality (lossy formats) and then pixel size until the file fits.
    @concurrent
    public static func compressImage(_ source: URL, scale: Double, quality: Double, targetBytes: Int? = nil) async throws -> ConvertResult {
        let format = try inputFormat(source)
        return try await produce(nextTo: source, name: name(source, "compressed"), ext: source.pathExtension) { out in
            var scale = scale
            for _ in 0..<15 {
                let (image, props) = try Converter.orientedImage(source, scale: scale)
                func fits(_ q: Double) throws -> Bool {
                    try Converter.encode(image, props, as: format, quality: q, to: out)
                    return targetBytes.map { fileSize(out) <= $0 } ?? true
                }
                if try fits(quality) { return }
                if format.isLossy {
                    // Binary search for the highest quality that fits.
                    var lo = 0.05, hi = quality, best: Double?
                    for _ in 0..<6 {
                        let q = (lo + hi) / 2
                        if try fits(q) { best = q; lo = q } else { hi = q }
                    }
                    if let best { _ = try fits(best); return }
                }
                scale *= 0.8
            }
            throw ConvertError.failed("Couldn't get it under \(ByteCountFormatter.string(fromByteCount: Int64(targetBytes ?? 0), countStyle: .file))")
        }
    }

    /// Reads the size fresh each time (URL.resourceValues caches it, which breaks re-encode loops).
    public static func fileSize(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }

    /// Video choices for Compress: (label, AVAssetExportSession preset).
    public static let videoPresets: [(label: String, preset: String)] = [
        ("HEVC, up to 1080p", AVAssetExportPresetHEVC1920x1080),
        ("H.264, up to 720p", AVAssetExportPreset1280x720),
        ("H.264, up to 540p", AVAssetExportPreset960x540),
    ]

    @concurrent
    public static func compressVideo(_ source: URL, preset: String,
                                     progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ConvertResult {
        let format = try inputFormat(source)
        return try await produce(nextTo: source, name: name(source, "compressed"), ext: source.pathExtension) { out in
            try await Converter.export(source, to: format, out, preset: preset, progress)
        }
    }

    // MARK: Metadata

    /// Every field of any file: File rows first, then the format's own (EXIF/GPS/TIFF…, tags/tracks/chapters, PDF info).
    @concurrent
    public static func metadata(_ source: URL) async -> [MetadataField] {
        let rows = fileRows(source)
        switch Format(fileExtension: source.pathExtension)?.kind {
        case .image: return rows + imageMetadata(source)
        case .video, .audio: return rows + (await mediaMetadata(source))
        case .pdf: return rows + pdfMetadata(source)
        default: return rows
        }
    }

    /// Image properties flattened into rows, grouped by dictionary (EXIF, GPS, TIFF, …).
    static func imageMetadata(_ source: URL) -> [MetadataField] {
        guard let src = CGImageSourceCreateWithURL(source as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] else { return [] }
        let tags = CGImageSourceCopyMetadataAtIndex(src, 0, nil)
        var rows: [MetadataField] = []
        for (key, value) in props.sorted(by: { $0.key < $1.key }) {
            if let dict = value as? [String: Any] {
                let group = key.trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
                rows += dict.sorted { $0.key < $1.key }.map { field in
                    let scalar = field.value is String || field.value is NSNumber
                    let tagged = tags.flatMap { CGImageMetadataCopyTagMatchingImageProperty($0, key as CFString, field.key as CFString) } != nil
                    return MetadataField(group: group, key: field.key, value: describe(field.value),
                                         editable: scalar && tagged, isNumber: field.value is NSNumber)
                }
            } else {
                rows.append(MetadataField(group: "General", key: key, value: describe(value)))
            }
        }
        return rows
    }

    static func describe(_ value: Any) -> String {
        let text = switch value {
        case let array as [Any]: array.map(describe).joined(separator: ", ")
        case let dict as [String: Any]: dict.sorted { $0.key < $1.key }.map { "\($0.key): \(describe($0.value))" }.joined(separator: "; ")
        default: "\(value)"
        }
        return text.count > 200 ? String(text.prefix(200)) + "…" : text
    }

    /// Writes a copy with EXIF, GPS, IPTC and XMP removed. Keeps orientation so the picture still shows upright.
    /// Lossless where ImageIO can copy the image data as-is (JPEG, PNG, TIFF, HEIC); otherwise re-encodes at high quality.
    @concurrent
    public static func stripMetadata(_ source: URL) async throws -> ConvertResult {
        let format = try inputFormat(source)
        switch format.kind {
        case .video, .audio: return try await rewriteMedia(source, "stripped") { _ in [] }
        case .pdf: return try await rewritePDF(source, "stripped") { $0 = [:] }
        case .document: throw ConvertError.failed("Can't change metadata in \(format.label) files")
        case .image: break
        }
        return try await produce(nextTo: source, name: name(source, "stripped"), ext: source.pathExtension) { out in
            guard let src = CGImageSourceCreateWithURL(source as CFURL, nil), let type = CGImageSourceGetType(src)
            else { throw ConvertError.unreadable(source.lastPathComponent) }
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
            // Replacement metadata holding only the orientation. (ImageIO rejects kCGImageDestinationOrientation
            // alongside kCGImageDestinationMetadata, so orientation has to live inside the metadata.)
            let keep = CGImageMetadataCreateMutable()
            CGImageMetadataSetValueMatchingImageProperty(keep, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation,
                                                         (props[kCGImagePropertyOrientation] ?? 1) as CFTypeRef)
            let options: [CFString: Any] = [
                kCGImageDestinationMetadata: keep,
                kCGImageDestinationMergeMetadata: false,
                kCGImageMetadataShouldExcludeGPS: true,
                kCGImageMetadataShouldExcludeXMP: true,
            ]
            if let dest = CGImageDestinationCreateWithURL(out as CFURL, type, 1, nil),
               CGImageDestinationCopyImageSource(dest, src, options as CFDictionary, nil) { return }
            // Fallback: re-encode upright pixels with no metadata at all.
            try? FileManager.default.removeItem(at: out)
            let (image, _) = try Converter.orientedImage(source)
            try Converter.encode(image, [:], as: format, quality: 0.95, to: out)
        }
    }

    /// Writes a copy with `changes` applied (new value, or nil to remove the tag). Lossless: image data is copied as-is.
    @concurrent
    public static func saveMetadata(_ source: URL, changes: [MetadataField: String?]) async throws -> ConvertResult {
        switch try inputFormat(source).kind {
        case .video, .audio: return try await saveMediaMetadata(source, changes)
        case .pdf: return try await savePDFMetadata(source, changes)
        default: break
        }
        return try await produce(nextTo: source, name: name(source, "metadata"), ext: source.pathExtension) { out in
            guard let src = CGImageSourceCreateWithURL(source as CFURL, nil), let type = CGImageSourceGetType(src),
                  let tags = CGImageSourceCopyMetadataAtIndex(src, 0, nil)
            else { throw ConvertError.unreadable(source.lastPathComponent) }
            let meta = CGImageMetadataCreateMutable()
            for (field, value) in changes {
                let dict = "{\(field.group)}" as CFString, key = field.key as CFString
                guard let tag = CGImageMetadataCopyTagMatchingImageProperty(tags, dict, key),
                      let prefix = CGImageMetadataTagCopyPrefix(tag), let tagName = CGImageMetadataTagCopyName(tag) else { continue }
                guard let value else {
                    CGImageMetadataSetValueWithPath(meta, nil, "\(prefix):\(tagName)" as CFString, kCFNull)
                    continue
                }
                CGImageMetadataSetValueMatchingImageProperty(meta, dict, key, try typed(field, value))
            }
            let options: [CFString: Any] = [kCGImageDestinationMetadata: meta, kCGImageDestinationMergeMetadata: true]
            guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type, 1, nil),
                  CGImageDestinationCopyImageSource(dest, src, options as CFDictionary, nil)
            else { throw ConvertError.failed("This format doesn't support editing metadata") }
        }
    }

    // MARK: Crop

    /// Crops to `rect`, given as fractions of the upright image (origin top-left).
    @concurrent
    public static func crop(_ source: URL, to rect: CGRect) async throws -> ConvertResult {
        let format = try inputFormat(source)
        return try await produce(nextTo: source, name: name(source, "cropped"), ext: source.pathExtension) { out in
            let (image, props) = try Converter.orientedImage(source)
            let w = Double(image.width), h = Double(image.height)
            let pixels = CGRect(x: rect.minX * w, y: rect.minY * h, width: rect.width * w, height: rect.height * h).integral
            guard let cropped = image.cropping(to: pixels) else { throw ConvertError.failed("Crop area is outside the image") }
            try Converter.encode(cropped, props, as: format, quality: 0.95, to: out)
        }
    }

    /// Pixel size after orientation is applied.
    public static func uprightSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let rotated = [5, 6, 7, 8].contains(p[kCGImagePropertyOrientation] as? Int ?? 1)
        return rotated ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

}

extension Tools {
    /// Upright preview no larger than `maxPixel` on its long side (for the crop window).
    public static func preview(_ url: URL, maxPixel: Int = 1600) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }
}
