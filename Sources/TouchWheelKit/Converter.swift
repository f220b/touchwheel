import AppKit
import AVFoundation
import CWebP
import ImageIO
@preconcurrency import PDFKit   // PDFDocument is shared with the page-encoding workers (rendering is locked)
import TouchWheelCore
import UniformTypeIdentifiers

/// Image formats this macOS's ImageIO can write (the startup probe).
public let imageIOWritableTypes = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])

extension Format {
    var utType: UTType { UTType(filenameExtension: rawValue) ?? .data }

    /// Quality setting changes the output size.
    public var isLossy: Bool { [.jpg, .heic, .webp, .avif].contains(self) }

    /// Whether this build can produce the format: ImageIO for images (WebP via libwebp), native APIs otherwise.
    public var isWritable: Bool { kind != .image || self == .webp || imageIOWritableTypes.contains(utType.identifier) }
}

public enum Converter {
    /// Converts `source` to `format` next to it. Works in a temp folder, so a failure leaves nothing behind.
    @concurrent
    public static func convert(_ source: URL, to format: Format,
                               progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ConvertResult {
        guard let input = Format(fileExtension: source.pathExtension) else { throw ConvertError.unreadable(source.lastPathComponent) }
        // PDF → images makes a folder of pages; everything else makes one file.
        let pagesFolder = input == .pdf && format.kind == .image
        let name = source.deletingPathExtension().lastPathComponent
        return try await produce(nextTo: source, name: name, ext: pagesFolder ? "" : format.rawValue) { temp in
            switch (input.kind, format) {
            case (.image, .pdf): try imageToPDF(source, temp)
            case (.image, _): try image(source, to: format, temp)
            case (.video, .gif): try await videoToGIF(source, temp, progress)
            case (.video, _): try await export(source, to: format, temp, progress)
            case (.audio, _): try audio(source, to: format, temp, progress)
            case (.document, _): try await MainActor.run { try document(source, from: input, to: format, temp) }
            case (.pdf, .txt): try pdfToText(source, temp)
            case (.pdf, _): try pdfToImages(source, to: format, temp, progress)
            }
        }
    }

    // MARK: Images

    /// Image with EXIF orientation applied (full size, or scaled to `scale`), plus its metadata.
    static func orientedImage(_ url: URL, scale: Double = 1) throws -> (CGImage, [CFString: Any]) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { throw ConvertError.unreadable(url.lastPathComponent) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int((Double(max(w, h)) * scale).rounded())),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
        else { throw ConvertError.unreadable(url.lastPathComponent) }
        return (image, props)
    }

    // ponytail: first frame only for animated GIF/HEICS input; add frame copying if anyone needs animation kept.
    static func image(_ source: URL, to format: Format, _ out: URL) throws {
        let (image, props) = try orientedImage(source)
        try encode(image, props, as: format, to: out)
    }

    /// Writes an upright image in `format`, keeping the metadata in `props`.
    static func encode(_ image: CGImage, _ props: [CFString: Any], as format: Format, quality: Double = 0.9, to out: URL) throws {
        var image = image, props = props
        if format == .webp { return try writeWebP(image, quality: quality, out) }

        if format == .jpg, image.alphaInfo != .none, image.alphaInfo != .noneSkipLast, image.alphaInfo != .noneSkipFirst {
            image = try flattened(image)   // JPEG has no alpha; transparent pixels would turn black
        }
        // Pixels are already upright, so drop the orientation tag.
        props[kCGImagePropertyOrientation] = 1
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        props[kCGImageDestinationLossyCompressionQuality] = quality

        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, format.utType.identifier as CFString, 1, nil)
        else { throw ConvertError.failed("This Mac can't write \(format.label)") }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ConvertError.failed("Couldn't encode \(format.label)") }
    }

    static func flattened(_ image: CGImage) throws -> CGImage {
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let ctx = bitmap(image.width, image.height, alpha: .noneSkipLast) else { throw ConvertError.failed("Out of memory") }
        ctx.setFillColor(.white)
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        guard let result = ctx.makeImage() else { throw ConvertError.failed("Out of memory") }
        return result
    }

    static func writeWebP(_ image: CGImage, quality: Double, _ out: URL) throws {
        let w = image.width, h = image.height
        guard w <= 16383, h <= 16383 else { throw ConvertError.failed("WebP is limited to 16383 px per side") }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = bitmap(w, h, data: buf.baseAddress) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw ConvertError.failed("Out of memory") }
        // CoreGraphics gives premultiplied alpha; WebP wants straight alpha.
        for i in stride(from: 0, to: rgba.count, by: 4) where rgba[i + 3] != 0 && rgba[i + 3] != 255 {
            let a = Int(rgba[i + 3])
            for c in 0..<3 { rgba[i + c] = UInt8(min(255, Int(rgba[i + c]) * 255 / a)) }
        }
        var output: UnsafeMutablePointer<UInt8>?
        let size = WebPEncodeRGBA(rgba, Int32(w), Int32(h), Int32(w * 4), Float(quality * 100), &output)
        defer { WebPFree(output) }
        guard size > 0, let output else { throw ConvertError.failed("WebP encoding failed") }
        try Data(bytes: output, count: size).write(to: out)
    }

    static func imageToPDF(_ source: URL, _ out: URL) throws {
        let (image, props) = try orientedImage(source)
        let dpi = props[kCGImagePropertyDPIWidth] as? Double ?? 72
        var box = CGRect(x: 0, y: 0, width: Double(image.width) * 72 / dpi, height: Double(image.height) * 72 / dpi)
        guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else { throw ConvertError.failed("Couldn't create PDF") }
        ctx.beginPDFPage(nil)
        ctx.draw(image, in: box)
        ctx.endPDFPage()
        ctx.closePDF()
    }

    // MARK: Video

    /// Video re-wrap/re-encode. `preset` overrides the default choice (used by Compress).
    /// `metadata` replaces the asset's tags; an empty list also drops per-track location and personal data.
    static func export(_ source: URL, to format: Format, _ out: URL, preset forced: String? = nil, metadata: [AVMetadataItem]? = nil,
                       _ progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        let type = fileType(format)
        var preset = AVAssetExportPresetAppleM4A
        if let forced {
            guard await AVAssetExportSession.compatibility(ofExportPreset: forced, with: asset, outputFileType: type)
            else { throw ConvertError.failed("That setting doesn't work for \(source.lastPathComponent)") }
            preset = forced
        } else if format != .m4a {
            // Re-wrap without re-encoding when the codecs fit the new container.
            let canPassThrough = await AVAssetExportSession.compatibility(ofExportPreset: AVAssetExportPresetPassthrough,
                                                                         with: asset, outputFileType: type)
            preset = canPassThrough ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality
        } else if try await asset.loadTracks(withMediaType: .audio).isEmpty {
            throw ConvertError.failed("\(source.lastPathComponent) has no audio track")
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: preset)
        else { throw ConvertError.failed("Can't export \(source.lastPathComponent) as \(format.label)") }
        if let metadata {
            session.metadata = metadata
            if metadata.isEmpty { session.metadataItemFilter = .forSharing() }
        }
        try await run(session, to: out, as: type, progress)
    }

    static func fileType(_ format: Format) -> AVFileType {
        switch format {
        case .mp4: .mp4
        case .m4v: .m4v
        case .m4a: .m4a
        default: .mov
        }
    }

    static func run(_ session: AVAssetExportSession, to out: URL, as type: AVFileType,
                    _ progress: @escaping @Sendable (Double) -> Void) async throws {
        if #available(macOS 15, *) {
            // Watching states while exporting is the API's intended concurrent use; the SDK just isn't annotated.
            nonisolated(unsafe) let watched = session
            let watcher = Task {
                for await state in watched.states(updateInterval: 0.2) {
                    if case .exporting(let p) = state { progress(p.fractionCompleted) }
                }
            }
            defer { watcher.cancel() }
            try await session.export(to: out, as: type)
        } else {
            session.outputURL = out
            session.outputFileType = type
            await session.export()
            if let error = session.error { throw error }
            guard session.status == .completed else { throw ConvertError.failed("Export \(session.status)") }
        }
    }

    static func videoToGIF(_ source: URL, _ out: URL, _ progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        let seconds = try await asset.load(.duration).seconds
        guard seconds > 0 else { throw ConvertError.unreadable(source.lastPathComponent) }
        // ponytail: 10 fps, 480 px, at most 300 frames (longer clips get fewer fps). Make these options if needed.
        let count = min(300, max(1, Int(seconds * 10)))
        let step = seconds / Double(count)
        let times = (0..<count).map { CMTime(seconds: Double($0) * step, preferredTimescale: 600) }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        generator.requestedTimeToleranceBefore = CMTime(seconds: step / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore

        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, count, nil)
        else { throw ConvertError.failed("Couldn't create GIF") }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: step]] as CFDictionary
        var done = 0
        for await result in generator.images(for: times) {
            CGImageDestinationAddImage(dest, try result.image, frame)
            done += 1
            progress(Double(done) / Double(count))
        }
        guard CGImageDestinationFinalize(dest) else { throw ConvertError.failed("Couldn't encode GIF") }
    }

    // MARK: Audio

    static func audio(_ source: URL, to format: Format, _ out: URL, _ progress: @Sendable (Double) -> Void) throws {
        let input = try AVAudioFile(forReading: source)
        let pcm = input.processingFormat
        let depth = min(max(input.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int ?? 16, 16), 24)
        var settings: [String: Any] = [AVSampleRateKey: pcm.sampleRate, AVNumberOfChannelsKey: pcm.channelCount]
        switch format {
        case .m4a:
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = 256_000
        case .flac:
            settings[AVFormatIDKey] = kAudioFormatFLAC
            settings[AVEncoderBitDepthHintKey] = depth
        default:   // wav, aiff, caf: integer PCM
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = depth
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = format == .aiff
        }
        let output = try AVAudioFile(forWriting: out, settings: settings, commonFormat: pcm.commonFormat, interleaved: pcm.isInterleaved)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 1 << 16) else { throw ConvertError.failed("Out of memory") }
        while input.framePosition < input.length {
            try input.read(into: buffer)
            if buffer.frameLength == 0 { break }
            try output.write(from: buffer)
            progress(Double(input.framePosition) / Double(input.length))
        }
        if #available(macOS 15, *) { output.close() }
    }

    // MARK: Documents

    @MainActor
    static func document(_ source: URL, from input: Format, to format: Format, _ out: URL) throws {
        let text = try NSAttributedString(url: source, options: [.documentType: documentType(input)], documentAttributes: nil)
        if format == .pdf { return try printPDF(text, out) }
        let range = NSRange(location: 0, length: text.length)
        let data = try text.data(from: range, documentAttributes: [
            .documentType: documentType(format),
            .characterEncoding: String.Encoding.utf8.rawValue,
        ])
        try data.write(to: out)
    }

    static func documentType(_ format: Format) -> NSAttributedString.DocumentType {
        switch format {
        case .docx: .officeOpenXML
        case .rtf: .rtf
        case .html: .html
        case .odt: .openDocument
        default: .plain
        }
    }

    /// Paginates through AppKit's print system and saves the PDF instead of printing.
    @MainActor
    static func printPDF(_ text: NSAttributedString, _ out: URL) throws {
        let info = NSPrintInfo(dictionary: [.jobSavingURL: out])
        info.jobDisposition = .save
        info.isVerticallyCentered = false
        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let view = NSTextView(frame: CGRect(x: 0, y: 0, width: width, height: 1))
        view.textStorage?.setAttributedString(text)
        view.sizeToFit()
        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        guard op.run(), FileManager.default.fileExists(atPath: out.path) else { throw ConvertError.failed("Couldn't create PDF") }
    }

    // MARK: PDF

    static func pdfToText(_ source: URL, _ out: URL) throws {
        guard let pdf = PDFDocument(url: source) else { throw ConvertError.unreadable(source.lastPathComponent) }
        try (pdf.string ?? "").write(to: out, atomically: false, encoding: .utf8)
    }

    /// One image per page at 144 dpi, in a folder.
    static func pdfToImages(_ source: URL, to format: Format, _ folder: URL, _ progress: @Sendable (Double) -> Void) throws {
        guard let pdf = PDFDocument(url: source), pdf.pageCount > 0 else { throw ConvertError.unreadable(source.lastPathComponent) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        // Encoding is ~85 % of the time (bench/results.md), so pages encode in parallel. Rendering stays serial
        // under the lock: PDFKit isn't documented as thread-safe.
        let lock = NSLock(), count = pdf.pageCount
        nonisolated(unsafe) var done = 0, failure: Error?
        DispatchQueue.concurrentPerform(iterations: count) { i in
            do {
                let image: CGImage = try lock.withLock {
                    guard failure == nil, let page = pdf.page(at: i) else { throw CancellationError() }
                    let box = page.bounds(for: .mediaBox)
                    let rotated = page.rotation % 180 != 0
                    let size = CGSize(width: (rotated ? box.height : box.width) * 2, height: (rotated ? box.width : box.height) * 2)
                    guard let image = page.thumbnail(of: size, for: .mediaBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
                    else { throw ConvertError.failed("Couldn't render page \(i + 1)") }
                    return image
                }
                guard let dest = CGImageDestinationCreateWithURL(folder.appendingPathComponent("Page \(i + 1).\(format.rawValue)") as CFURL,
                                                                 format.utType.identifier as CFString, 1, nil)
                else { throw ConvertError.failed("Couldn't render page \(i + 1)") }
                CGImageDestinationAddImage(dest, format == .jpg ? try flattened(image) : image,
                                           [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
                guard CGImageDestinationFinalize(dest) else { throw ConvertError.failed("Couldn't encode page \(i + 1)") }
                lock.withLock { done += 1; progress(Double(done) / Double(count)) }
            } catch is CancellationError {
            } catch {
                lock.withLock { if failure == nil { failure = error } }
            }
        }
        if let failure { throw failure }
    }
}

/// Wedges for the dragged files, offering only formats this Mac can write.
public func wheelItems(_ wheel: Wheel, for urls: [URL]) -> [WheelItem] {
    wheelItems(wheel, for: urls, canWrite: \.isWritable)
}
