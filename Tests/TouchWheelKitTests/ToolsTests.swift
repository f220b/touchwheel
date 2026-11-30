import AVFoundation
import Foundation
import ImageIO
import Testing
import PDFKit
import UniformTypeIdentifiers
@testable import TouchWheelKit

private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tw-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// 80×40 image: top half opaque red, bottom half transparent.
private func topHalfImage() -> CGImage {
    let ctx = CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 20, width: 80, height: 20))   // CG's y is up, so this is the top half
    return ctx.makeImage()!
}

private func write(_ image: CGImage, _ url: URL, _ type: UTType, _ props: [CFString: Any] = [:]) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
}

private func properties(_ url: URL) -> [CFString: Any] {
    CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any] ?? [:]
}

/// Average alpha of the decoded image, 0…1.
private func meanAlpha(_ url: URL) -> Double {
    let image = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }!
    var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
    drawRGBA(image, into: &px)
    return Double(stride(from: 3, to: px.count, by: 4).map { Int(px[$0]) }.reduce(0, +)) / Double(px.count / 4) / 255
}

@Test func `compress image scales and keeps format`() async throws {
    let dir = try tempDir()
    let png = dir.appendingPathComponent("pic.png")
    write(topHalfImage(), png, .png)
    let out = try await Tools.compressImage(png, scale: 0.5, quality: 0.8).url
    #expect(out.lastPathComponent == "pic compressed.png")
    #expect(Tools.uprightSize(out) == CGSize(width: 40, height: 20))
}

@Test func `strip removes GPS and EXIF but keeps orientation`() async throws {
    let dir = try tempDir()
    let jpg = dir.appendingPathComponent("photo.jpg")
    write(topHalfImage(), jpg, .jpeg, [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.97, kCGImagePropertyGPSLatitudeRef: "N",
                                        kCGImagePropertyGPSLongitude: 77.59, kCGImagePropertyGPSLongitudeRef: "E"],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:01:02 03:04:05"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "TestCam"],
    ])
    #expect((await Tools.metadata(jpg)).contains { $0.group == "GPS" && $0.key == "Latitude" })

    let out = try await Tools.stripMetadata(jpg).url
    #expect(out.lastPathComponent == "photo stripped.jpg")
    let p = properties(out)
    #expect(p[kCGImagePropertyGPSDictionary] == nil)
    #expect((p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] == nil)
    #expect((p[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] == nil)
    #expect(Tools.uprightSize(out) == CGSize(width: 40, height: 80))   // still rotated upright
    #expect(p[kCGImagePropertyOrientation] as? Int == 6)               // tag kept: the lossless copy path ran, not a re-encode
}

@Test func `crop uses top-left fractions of the upright image`() async throws {
    let dir = try tempDir()
    let png = dir.appendingPathComponent("half.png")
    write(topHalfImage(), png, .png)
    let top = try await Tools.crop(png, to: CGRect(x: 0, y: 0, width: 1, height: 0.5)).url
    #expect(top.lastPathComponent == "half cropped.png")
    #expect(Tools.uprightSize(top) == CGSize(width: 80, height: 20))
    #expect(meanAlpha(top) > 0.99)
    let bottom = try await Tools.crop(png, to: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.5)).url
    #expect(bottom.lastPathComponent == "half cropped 2.png")
    #expect(meanAlpha(bottom) < 0.01)
}

/// 1 s H.264 clip (10 fps) with `tags` as its asset metadata. Stored pixels: left half white, right half black;
/// `transform` is the track's rotation, as phones write it.
private func makeClip(_ url: URL, tags: [AVMetadataItem] = [], width: Int = 64, height: Int = 64,
                      transform: CGAffineTransform = .identity) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    writer.metadata = tags
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                       AVVideoWidthKey: width, AVVideoHeightKey: height])
    input.transform = transform
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<10 {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pb)
        CVPixelBufferLockBaseAddress(pb!, [])
        let base = CVPixelBufferGetBaseAddress(pb!)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(pb!)
        for y in 0..<height { for x in 0..<width { memset(base + y * row + x * 4, x < width / 2 ? 255 : 0, 4) } }
        CVPixelBufferUnlockBaseAddress(pb!, [])
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        adaptor.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
}

@Test func `compress video with a preset`() async throws {
    let url = try tempDir().appendingPathComponent("clip.mov")
    try await makeClip(url)
    let out = try await Tools.compressVideo(url, preset: Tools.videoPresets[2].preset).url
    #expect(out.lastPathComponent == "clip compressed.mov")
    #expect(try await AVURLAsset(url: out).load(.duration).seconds > 0.8)
}

/// 200×200 noisy image, so JPEG size actually depends on quality.
private func noiseImage() -> CGImage {
    var gen = SystemRandomNumberGenerator()
    let px = Data((0..<200 * 200 * 4).map { _ in UInt8.random(in: 0...255, using: &gen) })
    // The image owns its bytes. (Passing `&array` to CGContext(data:) leaves a dangling pointer once the call returns.)
    return CGImage(width: 200, height: 200, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 800,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                   provider: CGDataProvider(data: px as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

/// Draws `image` as premultiplied sRGB RGBA into `px`, keeping the buffer pointer valid while the context uses it.
private func drawRGBA(_ image: CGImage, into px: inout [UInt8]) {
    px.withUnsafeMutableBytes { buf in
        let ctx = CGContext(data: buf.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
}

/// Mean (r, g, b) of the image, 0…1.
private func meanColor(_ image: CGImage) -> (Double, Double, Double) {
    var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
    drawRGBA(image, into: &px)
    let n = Double(px.count / 4) * 255
    func sum(_ o: Int) -> Double { Double(stride(from: o, to: px.count, by: 4).map { Int(px[$0]) }.reduce(0, +)) / n }
    return (sum(0), sum(1), sum(2))
}

private func gray(_ size: Int = 40) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    return ctx.makeImage()!
}

@Test func `compress to a target size gets under it`() async throws {
    let dir = try tempDir()
    let jpg = dir.appendingPathComponent("noise.jpg"), png = dir.appendingPathComponent("noise.png")
    write(noiseImage(), jpg, .jpeg, [kCGImageDestinationLossyCompressionQuality: 1.0])
    write(noiseImage(), png, .png)
    let target = 30_000
    #expect(Tools.fileSize(jpg) > target)
    let small = try await Tools.compressImage(jpg, scale: 1, quality: 0.9, targetBytes: target).url
    #expect(Tools.fileSize(small) <= target)
    #expect(Tools.uprightSize(small) == CGSize(width: 200, height: 200))   // quality alone was enough
    let smallPNG = try await Tools.compressImage(png, scale: 1, quality: 0.9, targetBytes: target).url
    #expect(Tools.fileSize(smallPNG) <= target)
    #expect(Tools.uprightSize(smallPNG)!.width < 200)                       // PNG had to shrink
}

@Test func `metadata save changes and removes tags losslessly`() async throws {
    let dir = try tempDir()
    let jpg = dir.appendingPathComponent("photo.jpg")
    write(topHalfImage(), jpg, .jpeg, [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:01:02 03:04:05",
                                         kCGImagePropertyExifISOSpeedRatings: [100]],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "TestCam", kCGImagePropertyTIFFModel: "One"],
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.97, kCGImagePropertyGPSLatitudeRef: "N"],
    ])
    let fields = (await Tools.metadata(jpg))
    let make = try #require(fields.first { $0.key == "Make" }), model = try #require(fields.first { $0.key == "Model" })
    let lat = try #require(fields.first { $0.key == "Latitude" })
    #expect(make.editable && lat.editable)
    #expect(fields.first { $0.key == "PixelWidth" }?.editable == false)

    let out = try await Tools.saveMetadata(jpg, changes: [make: "OtherCam", model: nil, lat: "48.5"]).url
    #expect(out.lastPathComponent == "photo metadata.jpg")
    let p = properties(out)
    let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
    #expect(tiff?[kCGImagePropertyTIFFMake] as? String == "OtherCam")
    #expect(tiff?[kCGImagePropertyTIFFModel] == nil)
    #expect((p[kCGImagePropertyGPSDictionary] as? [CFString: Any])?[kCGImagePropertyGPSLatitude] as? Double == 48.5)
    #expect((p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String
            == "2024:01:02 03:04:05")                                       // untouched tags stay
    #expect(p[kCGImagePropertyOrientation] as? Int == 6)

    await #expect(throws: (any Error).self) { try await Tools.saveMetadata(jpg, changes: [lat: "north"]) }
}

@Test func `adjustments change the picture the right way`() {
    let base = gray()
    #expect(Tools.adjusted(base, [:]).map(meanColor)?.0 ?? 0 > 0.49)
    let bright = meanColor(Tools.adjusted(base, [.exposure: 1])!)
    #expect(bright.0 > 0.6)
    let warm = meanColor(Tools.adjusted(base, [.temperature: 60])!)
    #expect(warm.0 > warm.2 + 0.05)                                         // warmer = more red than blue
    let gray = meanColor(Tools.adjusted(base, [.saturation: -100, .hue: 90])!)
    #expect(abs(gray.0 - gray.2) < 0.02)
}

@Test func `frame adds padding, ratio and keeps the photo centred`() {
    let photo = topHalfImage()                                              // 80×40
    let auto = FrameStyle(padding: 10, corner: 0, shadow: 0, ratio: nil)
    #expect(Tools.canvasSize(for: CGSize(width: 80, height: 40), auto) == CGSize(width: 100, height: 60))
    #expect(Tools.canvasSize(for: CGSize(width: 80, height: 40), FrameStyle(padding: 10, corner: 0, shadow: 0, ratio: 1))
            == CGSize(width: 100, height: 100))
    let out = Tools.framed(photo, on: .color(RGB(0, 0, 1)), FrameStyle(padding: 10, corner: 8, shadow: 6, ratio: 1))!
    #expect(out.width == 100 && out.height == 100)
    let c = meanColor(out)
    #expect(c.2 > 0.5 && c.0 > 0.1)                                         // mostly blue, with the red photo on it
}

@Test func `annotations draw at preview scale and move`() {
    let full = CGSize(width: 400, height: 400)
    var box = Annotation(.rect, at: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 300)], color: RGB(1, 0, 0))
    #expect(box.bounds(in: full).contains(CGPoint(x: 100, y: 100)))
    box.move(by: CGSize(width: 50, height: 0))
    #expect(box.points.first == CGPoint(x: 150, y: 100))
    let label = Annotation(.number(3), at: [CGPoint(x: 200, y: 200)], color: RGB(0, 0, 1))
    let text = Annotation(.text("Hi"), at: [CGPoint(x: 10, y: 10)], color: RGB(0, 0, 0))
    #expect(text.bounds(in: full).width > 0)

    let preview = gray(100)                                                 // a quarter of full size
    let drawn = Tools.annotated(preview, [box, label, text], fullSize: full)!
    #expect(drawn.width == 100)
    func px(_ x: Int, _ y: Int) -> [UInt8] {
        let d = CFDataGetBytePtr(drawn.dataProvider!.data)!, o = y * drawn.bytesPerRow + x * 4
        return [d[o], d[o + 1], d[o + 2]]
    }
    let edge = px(37, 25), labelEdge = px(50, 48)                            // full (150,100) after the move; near (200,192)
    #expect(edge[0] > 150 && edge[2] < 100)                                 // red box corner, at preview scale
    #expect(labelEdge[2] > 200)                                             // blue label
}

@Test func `redaction covers boxes at preview scale and nothing else`() {
    let full = CGSize(width: 400, height: 400)
    let box = CGRect(x: 100, y: 0, width: 100, height: 100)                 // full-size px, top-left origin
    let solid = Tools.redacted(gray(100), [box], .solid(RGB(1, 0, 0)), fullSize: full)!
    func px(_ image: CGImage, _ x: Int, _ y: Int) -> [UInt8] {
        let d = CFDataGetBytePtr(image.dataProvider!.data)!, o = y * image.bytesPerRow + x * 4
        return [d[o], d[o + 1], d[o + 2]]
    }
    #expect(px(solid, 37, 12) == [255, 0, 0])                               // inside, at quarter scale
    #expect(px(solid, 60, 12)[0] < 140 && px(solid, 37, 30)[0] < 140)       // right of and below the box: still gray

    let noise = noiseImage()                                                // 200×200
    let blurred = Tools.redacted(noise, [CGRect(x: 0, y: 0, width: 100, height: 200)], .blur, fullSize: CGSize(width: 200, height: 200))!
    let spread = { (x0: Int) in (0..<50).map { Int(px(blurred, x0 + $0, 100)[0]) }.max()! - (0..<50).map { Int(px(blurred, x0 + $0, 100)[0]) }.min()! }
    #expect(spread(20) < 80 && spread(130) > 200)                           // left half smoothed, right half still noise
}

@Test func `redacted copy carries no metadata`() async throws {
    let jpg = try tempDir().appendingPathComponent("photo.jpg")
    write(gray(80), jpg, .jpeg, [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.97, kCGImagePropertyGPSLatitudeRef: "N"],
                                 kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "TestCam"]])
    let out = try await Tools.redact(jpg, [CGRect(x: 0, y: 0, width: 40, height: 40)], .solid(RGB(0, 0, 0))).url
    #expect(out.lastPathComponent == "photo redacted.jpg")
    let p = properties(out)
    #expect(p[kCGImagePropertyGPSDictionary] == nil && (p[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] == nil)
}

@Test func `text detection finds a line of text`() async throws {
    let ctx = CGContext(data: nil, width: 600, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(.white)
    ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 200))
    ctx.textPosition = CGPoint(x: 40, y: 120)                               // top half (CG's y is up)
    let attrs = [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 56, nil)]
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "SECRET 4521", attributes: attrs)), ctx)
    let boxes = try await Tools.detect(.text, in: ctx.makeImage()!)
    #expect(boxes.count == 1)
    #expect(boxes.first.map { $0.midY < 0.5 && $0.minX < 0.2 } == true)    // top-left origin
}

@Test func `video metadata lists tags and tracks, and saves without re-encoding`() async throws {
    let url = try tempDir().appendingPathComponent("clip.mov")
    let title = AVMutableMetadataItem()
    title.identifier = .commonIdentifierTitle
    title.value = "Holiday" as NSString
    try await makeClip(url, tags: [title])

    let fields = await Tools.metadata(url)
    let tag = try #require(fields.first { $0.group == "Tags" && $0.key == "Title" })
    #expect(tag.value == "Holiday" && tag.editable)
    #expect(fields.contains { $0.group == "Track 1 · Video" && $0.key == "Codec" && $0.value == "H.264" })
    #expect(fields.contains { $0.group == "File" && $0.key == "Duration" })

    let saved = try await Tools.saveMetadata(url, changes: [tag: "Trip"]).url
    #expect(saved.lastPathComponent == "clip metadata.mov")
    #expect((await Tools.metadata(saved)).first { $0.key == "Title" }?.value == "Trip")
    let stripped = try await Tools.stripMetadata(url).url
    #expect(!(await Tools.metadata(stripped)).contains { $0.group == "Tags" })
    #expect((await Tools.metadata(stripped)).contains { $0.key == "Dimensions" })   // the video is still there
}

@Test func `pdf metadata edits and strips document info`() async throws {
    let url = try tempDir().appendingPathComponent("doc.pdf")
    let doc = PDFDocument()
    doc.insert(PDFPage(image: NSImage(cgImage: gray(), size: NSSize(width: 40, height: 40)))!, at: 0)
    doc.documentAttributes = [PDFDocumentAttribute.titleAttribute: "Draft", PDFDocumentAttribute.authorAttribute: "Someone"]
    #expect(doc.write(to: url))

    let fields = await Tools.metadata(url)
    let title = try #require(fields.first { $0.key == "Title" }), author = try #require(fields.first { $0.key == "Author" })
    #expect(title.value == "Draft" && title.editable)
    let saved = try await Tools.saveMetadata(url, changes: [title: "Final", author: nil]).url
    let after = await Tools.metadata(saved)
    #expect(after.first { $0.key == "Title" }?.value == "Final" && !after.contains { $0.key == "Author" })
    let stripped = await Tools.metadata(try await Tools.stripMetadata(url).url)
    #expect(!stripped.contains { $0.key == "Title" || $0.key == "Author" })
    #expect(stripped.contains { $0.key == "Pages" && $0.value == "1" })
}

@Test func `plain documents are read-only`() async throws {
    let txt = try tempDir().appendingPathComponent("notes.txt")
    try "hi".write(to: txt, atomically: true, encoding: .utf8)
    #expect((await Tools.metadata(txt)).contains { $0.key == "Size" })
    #expect(!Tools.canEditMetadata(txt) && !Tools.canEditMetadata(URL(fileURLWithPath: "/a.mp3")))
    await #expect(throws: (any Error).self) { try await Tools.stripMetadata(txt) }
}

// MARK: Video tools

private func duration(_ url: URL) async throws -> Double { try await AVURLAsset(url: url).load(.duration).seconds }

/// Frame at `t` (upright) and its mean brightness 0…1 over `rect` (fractions, top-left origin).
private func brightness(_ url: URL, at t: Double, in rect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) async throws -> (CGSize, Double) {
    let image = try await Tools.frameGenerator(AVURLAsset(url: url)).image(at: CMTime(seconds: t, preferredTimescale: 600)).image
    let w = image.width, h = image.height
    let crop = image.cropping(to: CGRect(x: rect.minX * Double(w), y: rect.minY * Double(h), width: rect.width * Double(w), height: rect.height * Double(h)).integral)!
    return (CGSize(width: w, height: h), meanColor(crop).0)
}

private let portrait = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 32, ty: 0)   // 90° clockwise, like an iPhone

@Test func `trim keeps the chosen section`() async throws {
    let url = try tempDir().appendingPathComponent("clip.mov")
    try await makeClip(url)
    let out = try await Tools.trim(url, from: 0.2, to: 0.7).url
    #expect(out.lastPathComponent == "clip trimmed.mov")
    #expect(abs(try await duration(out) - 0.5) < 0.12)
}

@Test func `video crop works on the upright picture`() async throws {
    let url = try tempDir().appendingPathComponent("phone.mov")
    try await makeClip(url, width: 64, height: 32, transform: portrait)   // shows as 32×64, top half white
    #expect(try await Tools.videoInfo(url).size == CGSize(width: 32, height: 64))
    let out = try await Tools.cropVideo(url, to: CGRect(x: 0, y: 0, width: 32, height: 31)).url   // odd height → 32
    let (size, light) = try await brightness(out, at: 0.5)
    #expect(size == CGSize(width: 32, height: 32))
    #expect(light > 0.8)
}

@Test func `speed changes duration`() async throws {
    let url = try tempDir().appendingPathComponent("clip.mov")
    try await makeClip(url)
    let out = try await Tools.changeSpeed(url, by: 2).url
    #expect(out.lastPathComponent == "clip 2x.mov")
    #expect(abs(try await duration(out) - 0.5) < 0.12)
}

@Test func `frames save as full-size PNGs`() async throws {
    let url = try tempDir().appendingPathComponent("clip.mov")
    try await makeClip(url)
    let out = try await Tools.saveFrames(url, at: [0.5, 0])
    #expect(out.map(\.url.lastPathComponent) == ["clip frame 0.50s.png", "clip frame 0.00s.png"])
    #expect(Tools.uprightSize(out[0].url) == CGSize(width: 64, height: 64))
}

@Test func `join plays clips in order on the first clip's canvas`() async throws {
    let dir = try tempDir()
    let a = dir.appendingPathComponent("a.mov"), b = dir.appendingPathComponent("b.mov")
    try await makeClip(a)                                                     // 64×64
    try await makeClip(b, width: 64, height: 32, transform: portrait)         // 32×64, top half white
    let out = try await Tools.join([a, b]).url
    #expect(out.lastPathComponent == "a joined.mp4")
    #expect(abs(try await duration(out) - 2) < 0.15)
    let (size, _) = try await brightness(out, at: 0.5)
    #expect(size == CGSize(width: 64, height: 64))
    let top = try await brightness(out, at: 1.5, in: CGRect(x: 0.3, y: 0.05, width: 0.4, height: 0.4)).1
    let bottom = try await brightness(out, at: 1.5, in: CGRect(x: 0.3, y: 0.55, width: 0.4, height: 0.4)).1
    #expect(top > 0.8 && bottom < 0.2)                                         // second clip shown upright
}

@Test func `video redaction covers only its time range`() async throws {
    let url = try tempDir().appendingPathComponent("clip.mov")
    try await makeClip(url)
    let box = VideoRedaction(rect: CGRect(x: 0, y: 0, width: 32, height: 64), start: 0.5, end: 1)   // the white half
    let out = try await Tools.redactVideo(url, [box], .solid(RGB(0, 0, 0))).url
    let left = CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.8)
    #expect(try await brightness(out, at: 0.2, in: left).1 > 0.8)             // before the range: untouched
    #expect(try await brightness(out, at: 0.7, in: left).1 < 0.2)             // inside it: covered
}
