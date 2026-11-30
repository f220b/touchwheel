import TouchWheelCore
import AVFoundation
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Metadata for files that aren't images: audio/video (tags, tracks, chapters), PDF (document info), anything (File rows).
extension Tools {
    /// Whether Save and Remove All can write this file. Audio/video only in containers AVFoundation can re-wrap losslessly.
    public static func canEditMetadata(_ url: URL) -> Bool {
        guard let f = Format(fileExtension: url.pathExtension) else { return false }
        return f.kind == .image || f.kind == .pdf || [.mp4, .mov, .m4v, .m4a].contains(f)
    }

    static func fileRows(_ url: URL) -> [MetadataField] {
        let v = try? url.resourceValues(forKeys: [.contentTypeKey, .creationDateKey, .contentModificationDateKey])
        let rows: [(String, String?)] = [
            ("Kind", v?.contentType?.localizedDescription),
            ("Size", ByteCountFormatter.string(fromByteCount: Int64(fileSize(url)), countStyle: .file)),
            ("Created", v?.creationDate?.formatted(date: .abbreviated, time: .shortened)),
            ("Modified", v?.contentModificationDate?.formatted(date: .abbreviated, time: .shortened)),
        ]
        return rows.compactMap { k, value in value.map { MetadataField(group: "File", key: k, value: $0) } }
    }

    /// An edited value as the field's type: a number for numeric fields, text otherwise.
    static func typed(_ field: MetadataField, _ value: String) throws -> NSObject {
        guard field.isNumber else { return value as NSString }
        guard let n = Double(value.trimmingCharacters(in: .whitespaces)) else { throw ConvertError.failed("\(field.key) needs a number") }
        return n as NSNumber
    }

    // MARK: Audio and video

    static func mediaMetadata(_ source: URL) async -> [MetadataField] {
        let asset = AVURLAsset(url: source)
        let writable = canEditMetadata(source)
        var rows: [MetadataField] = []
        if let d = try? await asset.load(.duration), d.isNumeric {
            rows.append(MetadataField(group: "File", key: "Duration", value: clock(d)))
        }
        for (i, item) in ((try? await asset.load(.metadata)) ?? []).enumerated() {
            guard let value = try? await item.load(.value) else { continue }
            let scalar = value is NSString || value is NSNumber
            rows.append(MetadataField(group: "Tags", key: label(item), value: describe(value),
                                      editable: writable && scalar, isNumber: value is NSNumber, index: i))
        }
        for (i, track) in ((try? await asset.load(.tracks)) ?? []).enumerated() {
            rows += await trackRows(track, number: i + 1)
        }
        let chapters = (try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages)) ?? []
        for (i, chapter) in chapters.enumerated() {
            let titleItem = chapter.items.first { $0.commonKey == .commonKeyTitle }
            let title = (try? await titleItem?.load(.stringValue)) ?? nil
            rows.append(MetadataField(group: "Chapters", key: "Chapter \(i + 1)", value: "\(clock(chapter.timeRange.start))  \(title ?? "")"))
        }
        return rows
    }

    static func trackRows(_ track: AVAssetTrack, number: Int) async -> [MetadataField] {
        guard let (formats, bitRate, language) = try? await track.load(.formatDescriptions, .estimatedDataRate, .languageCode)
        else { return [] }
        let type = track.mediaType
        let names: [AVMediaType: String] = [.video: "Video", .audio: "Audio", .text: "Text", .subtitle: "Subtitles",
                                            .closedCaption: "Captions", .timecode: "Timecode", .metadata: "Metadata"]
        var info: [(String, String)] = []
        if let f = formats.first {
            info.append(("Codec", codecName(CMFormatDescriptionGetMediaSubType(f))))
            if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee {
                info.append(("Sample Rate", "\(Int(asbd.mSampleRate)) Hz"))
                info.append(("Channels", "\(asbd.mChannelsPerFrame)"))
            }
        }
        if type == .video, let (size, fps) = try? await track.load(.naturalSize, .nominalFrameRate) {
            info.append(("Dimensions", "\(Int(size.width)) × \(Int(size.height))"))
            if fps > 0 { info.append(("Frame Rate", String(format: "%.3g fps", fps))) }
        }
        if bitRate > 0 { info.append(("Bit Rate", "\(Int(bitRate / 1000)) kbps")) }
        if let language, language != "und" { info.append(("Language", language)) }
        let group = "Track \(number) · \(names[type] ?? type.rawValue)"
        return info.map { MetadataField(group: group, key: $0.0, value: $0.1) }
    }

    static func codecName(_ code: FourCharCode) -> String {
        let raw = String(bytes: [24, 16, 8, 0].map { UInt8(code >> $0 & 0xFF) }, encoding: .macOSRoman) ?? "?"
        let known = ["avc1": "H.264", "hvc1": "HEVC", "hev1": "HEVC", "ap4h": "ProRes 4444", "apcn": "ProRes 422",
                     "aac ": "AAC", "lpcm": "PCM", ".mp3": "MP3", "alac": "Apple Lossless", "fLaC": "FLAC", "ac-3": "AC-3"]
        return known[raw] ?? raw.trimmingCharacters(in: .whitespaces)
    }

    static func label(_ item: AVMetadataItem) -> String {
        let raw = item.commonKey?.rawValue ?? (item.key as? String) ?? item.identifier?.rawValue ?? "Tag"
        let short = raw.replacingOccurrences(of: "com.apple.quicktime.", with: "")
        return short.prefix(1).uppercased() + short.dropFirst()
    }

    static func clock(_ t: CMTime) -> String {
        Duration.seconds(t.seconds).formatted(.time(pattern: t.seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    static func saveMediaMetadata(_ source: URL, _ changes: [MetadataField: String?]) async throws -> ConvertResult {
        try await rewriteMedia(source, "metadata") { items in
            try items.enumerated().compactMap { i, item in
                guard let (field, value) = changes.first(where: { $0.key.index == i }) else { return item }
                guard let value else { return nil }
                let edited = item.mutableCopy() as! AVMutableMetadataItem
                edited.value = try typed(field, value) as? NSCopying & NSObjectProtocol
                return edited
            }
        }
    }

    /// Re-wraps audio/video without re-encoding, with the asset's tags replaced by `edit(tags)`.
    static func rewriteMedia(_ source: URL, _ suffix: String,
                             _ edit: @escaping ([AVMetadataItem]) throws -> [AVMetadataItem]) async throws -> ConvertResult {
        let format = try inputFormat(source)
        guard canEditMetadata(source) else { throw ConvertError.failed("Can't change metadata in \(format.label) files") }
        return try await produce(nextTo: source, name: name(source, suffix), ext: source.pathExtension) { out in
            let items = try edit(try await AVURLAsset(url: source).load(.metadata))
            try await Converter.export(source, to: format, out, preset: AVAssetExportPresetPassthrough, metadata: items) { _ in }
        }
    }

    // MARK: PDF

    static let pdfEditable: Set<String> = ["Title", "Author", "Subject", "Keywords", "Creator", "Producer"]

    static func pdfMetadata(_ source: URL) -> [MetadataField] {
        guard let doc = PDFDocument(url: source) else { return [] }
        let info = (doc.documentAttributes ?? [:]).map { ("\($0.key)", $0.value) }.sorted { $0.0 < $1.0 }
        return [MetadataField(group: "File", key: "Pages", value: "\(doc.pageCount)")]
            + info.map { MetadataField(group: "Document", key: $0.0, value: describe($0.1), editable: pdfEditable.contains($0.0)) }
    }

    static func savePDFMetadata(_ source: URL, _ changes: [MetadataField: String?]) async throws -> ConvertResult {
        try await rewritePDF(source, "metadata") { info in
            for (field, value) in changes {
                info[field.key] = field.key == "Keywords"
                    ? value.map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
                    : value
            }
        }
    }

    static func rewritePDF(_ source: URL, _ suffix: String,
                           _ edit: @escaping (inout [AnyHashable: Any]) -> Void) async throws -> ConvertResult {
        try await produce(nextTo: source, name: name(source, suffix), ext: "pdf") { out in
            guard let doc = PDFDocument(url: source) else { throw ConvertError.unreadable(source.lastPathComponent) }
            var info = doc.documentAttributes ?? [:]
            edit(&info)
            doc.documentAttributes = info
            guard doc.write(to: out) else { throw ConvertError.failed("Couldn't write \(source.lastPathComponent)") }
        }
    }
}
