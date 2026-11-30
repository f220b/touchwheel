import AppKit
import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import TouchWheelKit

/// Fresh temp folder per test; fixtures are generated, never committed.
private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tw-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makePNG(in dir: URL) throws -> URL {
    let ctx = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 1, green: 0.33, blue: 0, alpha: 0.5))
    ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 48))
    let url = dir.appendingPathComponent("pic.png")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    #expect(CGImageDestinationFinalize(dest))
    return url
}

private func makeWAV(in dir: URL) throws -> URL {
    let url = dir.appendingPathComponent("tone.wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100,
                                                           AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16])
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050)!
    buffer.frameLength = 22_050   // 0.5 s of 440 Hz
    for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![0][i] = sin(Float(i) * 2 * .pi * 440 / 44_100) * 0.5 }
    try file.write(from: buffer)
    return url
}

private func makeMOV(in dir: URL) async throws -> URL {
    let url = dir.appendingPathComponent("clip.mov")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                       AVVideoWidthKey: 64, AVVideoHeightKey: 64])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<10 {   // 1 s at 10 fps
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &pb)
        CVPixelBufferLockBaseAddress(pb!, [])
        memset(CVPixelBufferGetBaseAddress(pb!), Int32(frame * 25), CVPixelBufferGetDataSize(pb!))
        CVPixelBufferUnlockBaseAddress(pb!, [])
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        adaptor.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
    return url
}

private func makePDF(in dir: URL) throws -> URL {
    let url = dir.appendingPathComponent("doc.pdf")
    var box = CGRect(x: 0, y: 0, width: 200, height: 100)
    let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
    for page in 1...2 {
        ctx.beginPDFPage(nil)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSAttributedString(string: "Hello page \(page)").draw(at: CGPoint(x: 20, y: 40))
        ctx.endPDFPage()
    }
    ctx.closePDF()
    return url
}

private func imageSize(_ url: URL) -> CGSize? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
          let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
    return CGSize(width: w, height: h)
}

@Test func `WebP comes from libwebp, the rest from the probe`() {
    #expect(Format.webp.isWritable)   // offered even though ImageIO can't write it
    #expect(Format.avif.isWritable == imageIOWritableTypes.contains("public.avif"))
}

@Test func `File extensions map to the expected types`() {
    #expect([Format.jpg, .bmp, .webp, .html, .txt].map(\.utType) == [.jpeg, .bmp, .webP, .html, .plainText])
}

@Test(arguments: [Format.png, .jpg, .heic, .tiff, .bmp, .avif, .webp, .pdf].filter(\.isWritable))
func `image round trip`(_ target: Format) async throws {
    let dir = try tempDir()
    let png = try makePNG(in: dir)
    let source = target == .png ? try await Converter.convert(png, to: .tiff).url : png
    let out = try await Converter.convert(source, to: target).url
    #expect(out.pathExtension == target.rawValue)
    if target == .pdf {
        #expect(PDFDocument(url: out)?.pageCount == 1)
    } else {
        #expect(imageSize(out) == CGSize(width: 64, height: 48))
    }
}

@Test func `never overwrites, never touches the source`() async throws {
    let dir = try tempDir()
    let png = try makePNG(in: dir)
    let before = try Data(contentsOf: png)
    let first = try await Converter.convert(png, to: .jpg).url
    let second = try await Converter.convert(png, to: .jpg).url
    #expect(first.lastPathComponent == "pic.jpg")
    #expect(second.lastPathComponent == "pic 2.jpg")
    #expect(try Data(contentsOf: png) == before)
}

@Test(arguments: [Format.m4a, .aiff, .caf, .flac])
func `audio round trip`(_ target: Format) async throws {
    let dir = try tempDir()
    let out = try await Converter.convert(try makeWAV(in: dir), to: target).url
    let back = try await Converter.convert(out, to: .wav).url
    let file = try AVAudioFile(forReading: back)
    #expect(abs(Double(file.length) / file.fileFormat.sampleRate - 0.5) < 0.05)
}

@Test func `video round trip`() async throws {
    let dir = try tempDir()
    let mov = try await makeMOV(in: dir)
    let mp4 = try await Converter.convert(mov, to: .mp4).url
    #expect(try await AVURLAsset(url: mp4).load(.duration).seconds > 0.8)
    let gif = try await Converter.convert(mp4, to: .gif).url
    let frames = CGImageSourceCreateWithURL(gif as CFURL, nil).map(CGImageSourceGetCount) ?? 0
    #expect(frames == 10)
}

@Test func `failed job leaves no file behind`() async throws {
    let dir = try tempDir()
    let mov = try await makeMOV(in: dir)   // video only, so there is no audio to extract
    await #expect(throws: ConvertError.self) { try await Converter.convert(mov, to: .m4a) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["clip.mov"])
}

@Test @MainActor func `document round trip`() async throws {
    let dir = try tempDir()
    let rtf = dir.appendingPathComponent("note.rtf")
    let text = NSAttributedString(string: "Touch Wheel round trip", attributes: [.font: NSFont.boldSystemFont(ofSize: 14)])
    try text.rtf(from: NSRange(location: 0, length: text.length))!.write(to: rtf)

    for target in [Format.docx, .html, .txt, .odt] {
        let out = try await Converter.convert(rtf, to: target).url
        let back = try await Converter.convert(out, to: .txt).url
        #expect(try String(contentsOf: back, encoding: .utf8).contains("Touch Wheel round trip"), "\(target)")
    }
    let pdf = try await Converter.convert(rtf, to: .pdf).url
    #expect(PDFDocument(url: pdf)?.string?.contains("Touch Wheel round trip") == true)
}

@Test func `pdf to pages and text`() async throws {
    let dir = try tempDir()
    let pdf = try makePDF(in: dir)
    let folder = try await Converter.convert(pdf, to: .png).url
    #expect(folder.lastPathComponent == "doc")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["Page 1.png", "Page 2.png"])
    #expect(imageSize(folder.appendingPathComponent("Page 1.png")) == CGSize(width: 400, height: 200))
    let txt = try await Converter.convert(pdf, to: .txt).url
    #expect(try String(contentsOf: txt, encoding: .utf8).contains("Hello page 2"))
}

