import TouchWheelCore
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import Vision

public enum RedactStyle: Hashable, Sendable {
    case solid(RGB)
    case blur
}

public enum Detection: Sendable {
    case faces, text
}

extension Tools {
    /// `image` with every rect covered. Rects are in `fullSize` pixels, origin top-left, so a preview draws the same boxes.
    public static func redacted(_ image: CGImage, _ rects: [CGRect], _ style: RedactStyle, fullSize: CGSize) -> CGImage? {
        let w = image.width, h = image.height
        let all = CGRect(x: 0, y: 0, width: w, height: h)
        guard let ctx = bitmap(w, h) else { return nil }
        ctx.draw(image, in: all)
        var cover: CGImage?
        switch style {
        case .solid(let c):
            ctx.setFillColor(c.cgColor)
        case .blur:
            guard let made = ciContext.createCGImage(obscured(CIImage(cgImage: image)), from: all) else { return nil }
            cover = made
        }
        let sx = CGFloat(w) / fullSize.width, sy = CGFloat(h) / fullSize.height
        for r in rects {
            let box = CGRect(x: r.minX * sx, y: CGFloat(h) - r.maxY * sy, width: r.width * sx, height: r.height * sy)   // CG's y is up
            if let cover {
                ctx.saveGState()
                ctx.clip(to: box)
                ctx.draw(cover, in: all)
                ctx.restoreGState()
            } else {
                ctx.fill(box)
            }
        }
        return ctx.makeImage()
    }

    /// Pixelated, then blurred: a plain blur of text can sometimes be undone. Block size follows the picture's size.
    static func obscured(_ image: CIImage) -> CIImage {
        let block = max(6, max(image.extent.width, image.extent.height) * 0.02)
        let pixels = CIFilter.pixellate()
        pixels.inputImage = image.clampedToExtent()
        pixels.scale = Float(block)
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = pixels.outputImage
        blur.radius = Float(block / 2)
        return (blur.outputImage ?? image).cropped(to: image.extent)
    }

    /// Writes a redacted copy with no metadata: an embedded thumbnail or GPS tag could give away what was covered.
    @concurrent
    public static func redact(_ source: URL, _ rects: [CGRect], _ style: RedactStyle) async throws -> ConvertResult {
        let format = try inputFormat(source)
        return try await produce(nextTo: source, name: name(source, "redacted"), ext: source.pathExtension) { out in
            let (image, _) = try Converter.orientedImage(source)
            guard let result = redacted(image, rects, style, fullSize: CGSize(width: image.width, height: image.height))
            else { throw ConvertError.failed("Out of memory") }
            try Converter.encode(result, [:], as: format, quality: 0.95, to: out)
        }
    }

    /// Faces or lines of text found on this Mac (Vision), as fractions of the image with origin top-left.
    @concurrent
    public static func detect(_ what: Detection, in image: CGImage) async throws -> [CGRect] {
        let request: VNImageBasedRequest
        switch what {
        case .faces:
            request = VNDetectFaceRectanglesRequest()
        case .text:
            let r = VNRecognizeTextRequest()
            r.recognitionLevel = .fast   // boxes are all we need; .accurate loads a model that can take tens of seconds
            r.usesLanguageCorrection = false
            request = r
        }
        try VNImageRequestHandler(cgImage: image).perform([request])
        // Face boxes stop at the brows and chin; grow them to cover hair and jaw. Text gets a small margin.
        let pad = what == .faces ? 0.2 : 0.1
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        return (request.results as? [VNDetectedObjectObservation] ?? []).map { o in
            let b = o.boundingBox.insetBy(dx: -o.boundingBox.width * pad, dy: -o.boundingBox.height * pad)
            return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height).intersection(unit)   // Vision's y is up
        }
    }
}
