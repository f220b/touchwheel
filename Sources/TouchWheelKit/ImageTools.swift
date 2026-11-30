import TouchWheelCore
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation
import ImageIO

/// Plain sRGB colour that can cross actors (CGColor can't).
public struct RGB: Hashable, Sendable {
    public let r, g, b: Double
    public var a = 1.0
    public init(_ r: Double, _ g: Double, _ b: Double, a: Double = 1) { (self.r, self.g, self.b, self.a) = (r, g, b, a) }
    public init(hex: Int) { self.init(Double(hex >> 16 & 0xFF) / 255, Double(hex >> 8 & 0xFF) / 255, Double(hex & 0xFF) / 255) }
    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    /// Opaque sRGB value of any colour (e.g. from a ColorPicker), or nil if it can't be converted.
    public init?(cgColor: CGColor) {
        guard let c = cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components,
              c.count >= 3 else { return nil }
        self.init(c[0], c[1], c[2])
    }
}

/// 8-bit sRGB context. Pass `data` (w × h × 4 bytes) to own the pixels.
func bitmap(_ w: Int, _ h: Int, alpha: CGImageAlphaInfo = .premultipliedLast, data: UnsafeMutableRawPointer? = nil) -> CGContext? {
    CGContext(data: data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: data == nil ? 0 : w * 4,
              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue)
}

// MARK: Edit

/// One slider in the Edit window. Every value is 0 when untouched.
public enum Adjustment: String, CaseIterable, Sendable {
    case exposure, brightness, contrast, highlights, shadows, gamma
    case temperature, tint, saturation, vibrance, hue
    case sharpness, vignette

    public var section: String {
        switch self {
        case .exposure, .brightness, .contrast, .highlights, .shadows, .gamma: "Light"
        case .temperature, .tint, .saturation, .vibrance, .hue: "Color"
        case .sharpness, .vignette: "Detail"
        }
    }

    public var range: ClosedRange<Double> {
        switch self {
        case .exposure: -3...3
        case .hue: -180...180
        case .sharpness: 0...100
        default: -100...100
        }
    }

    public func format(_ v: Double) -> String {
        switch self {
        case .exposure: String(format: "%.2f EV", v)
        case .hue: "\(Int(v.rounded()))°"
        default: (v > 0 ? "+" : "") + "\(Int(v.rounded()))"
        }
    }
}

extension Tools {
    static let ciContext = CIContext()

    /// `image` with the slider values applied. Untouched sliders add no filter.
    public static func adjusted(_ image: CGImage, _ values: [Adjustment: Double]) -> CGImage? {
        let input = CIImage(cgImage: image)
        var out = input
        func v(_ a: Adjustment) -> Float { Float(values[a] ?? 0) }

        if v(.exposure) != 0 {
            let f = CIFilter.exposureAdjust(); f.inputImage = out; f.ev = v(.exposure); out = f.outputImage ?? out
        }
        if v(.brightness) != 0 || v(.contrast) != 0 || v(.saturation) != 0 {
            let f = CIFilter.colorControls(); f.inputImage = out
            f.brightness = v(.brightness) / 100 * 0.25
            f.contrast = 1 + v(.contrast) / 100 * 0.5
            f.saturation = 1 + v(.saturation) / 100
            out = f.outputImage ?? out
        }
        if v(.highlights) != 0 || v(.shadows) != 0 {
            let f = CIFilter.highlightShadowAdjust(); f.inputImage = out
            f.highlightAmount = 1 + v(.highlights) / 100
            f.shadowAmount = v(.shadows) / 100
            out = f.outputImage ?? out
        }
        if v(.gamma) != 0 {
            let f = CIFilter.gammaAdjust(); f.inputImage = out; f.power = pow(2, -v(.gamma) / 100); out = f.outputImage ?? out
        }
        if v(.temperature) != 0 || v(.tint) != 0 {
            // Telling CI the scene's neutral is bluer (higher K) than it is pushes the picture warmer.
            let f = CIFilter.temperatureAndTint(); f.inputImage = out
            f.neutral = CIVector(x: CGFloat(6500 + v(.temperature) * 30), y: CGFloat(-v(.tint)))
            f.targetNeutral = CIVector(x: 6500, y: 0)
            out = f.outputImage ?? out
        }
        if v(.vibrance) != 0 {
            let f = CIFilter.vibrance(); f.inputImage = out; f.amount = v(.vibrance) / 100; out = f.outputImage ?? out
        }
        if v(.hue) != 0 {
            let f = CIFilter.hueAdjust(); f.inputImage = out; f.angle = v(.hue) * .pi / 180; out = f.outputImage ?? out
        }
        if v(.sharpness) != 0 {
            let f = CIFilter.sharpenLuminance(); f.inputImage = out; f.sharpness = v(.sharpness) / 50; out = f.outputImage ?? out
        }
        if v(.vignette) != 0 {
            let f = CIFilter.vignetteEffect(); f.inputImage = out
            f.center = CGPoint(x: input.extent.midX, y: input.extent.midY)
            f.radius = Float(max(input.extent.width, input.extent.height)) * 0.6
            f.intensity = v(.vignette) / 100
            f.falloff = 0.6
            out = f.outputImage ?? out
        }
        return ciContext.createCGImage(out.cropped(to: input.extent), from: input.extent)
    }

    @concurrent
    public static func edit(_ source: URL, _ values: [Adjustment: Double]) async throws -> ConvertResult {
        let format = try inputFormat(source)
        return try await produce(nextTo: source, name: name(source, "edited"), ext: source.pathExtension) { out in
            let (image, props) = try Converter.orientedImage(source)
            guard let edited = adjusted(image, values) else { throw ConvertError.failed("Couldn't apply the edits") }
            try Converter.encode(edited, props, as: format, quality: 0.95, to: out)
        }
    }
}

// MARK: Add background

public enum Backdrop: Hashable, Sendable {
    case color(RGB)
    case gradient([RGB])   // top-left → bottom-right
    case image(URL)        // aspect-filled behind the photo
}

/// Add BG settings, in pixels of the full-size output.
public struct FrameStyle: Hashable, Sendable {
    public var padding: Double
    public var corner: Double
    public var shadow: Double
    /// Canvas width / height, or nil to hug the photo.
    public var ratio: Double?
    public init(padding: Double, corner: Double, shadow: Double, ratio: Double?) {
        (self.padding, self.corner, self.shadow, self.ratio) = (padding, corner, shadow, ratio)
    }

    public func scaled(_ s: Double) -> FrameStyle { FrameStyle(padding: padding * s, corner: corner * s, shadow: shadow * s, ratio: ratio) }
}

extension Tools {
    /// Canvas size for a photo of `size`: photo plus padding, grown on one axis to reach `ratio`.
    public static func canvasSize(for size: CGSize, _ style: FrameStyle) -> CGSize {
        var w = size.width + 2 * style.padding, h = size.height + 2 * style.padding
        if let r = style.ratio { if w / h < r { w = h * r } else { h = w / r } }
        return CGSize(width: w.rounded(), height: h.rounded())
    }

    /// `image` centred on `backdrop` with rounded corners and a soft shadow.
    public static func framed(_ image: CGImage, on backdrop: Backdrop, _ style: FrameStyle) -> CGImage? {
        let canvas = canvasSize(for: CGSize(width: image.width, height: image.height), style)
        guard let ctx = bitmap(Int(canvas.width), Int(canvas.height)) else { return nil }
        let full = CGRect(origin: .zero, size: canvas)
        switch backdrop {
        case .color(let c):
            ctx.setFillColor(c.cgColor)
            ctx.fill(full)
        case .gradient(let colors):
            let locations = colors.indices.map { CGFloat($0) / CGFloat(max(colors.count - 1, 1)) }
            if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map(\.cgColor) as CFArray,
                                  locations: locations) {
                ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: canvas.height), end: CGPoint(x: canvas.width, y: 0),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        case .image(let url):
            if let bg = preview(url, maxPixel: Int(max(canvas.width, canvas.height))) {
                let s = max(canvas.width / CGFloat(bg.width), canvas.height / CGFloat(bg.height))
                let size = CGSize(width: CGFloat(bg.width) * s, height: CGFloat(bg.height) * s)
                ctx.draw(bg, in: CGRect(x: (canvas.width - size.width) / 2, y: (canvas.height - size.height) / 2,
                                        width: size.width, height: size.height))
            }
        }
        let photo = CGRect(x: ((canvas.width - CGFloat(image.width)) / 2).rounded(), y: ((canvas.height - CGFloat(image.height)) / 2).rounded(),
                           width: CGFloat(image.width), height: CGFloat(image.height))
        let radius = min(style.corner, photo.width / 2, photo.height / 2)
        // Transparency layer, so the shadow follows the rounded photo (and any transparency in it).
        if style.shadow > 0 {
            ctx.setShadow(offset: CGSize(width: 0, height: -style.shadow * 0.35), blur: style.shadow, color: CGColor(gray: 0, alpha: 0.35))
        }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(CGPath(roundedRect: photo, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.clip()
        ctx.draw(image, in: photo)
        ctx.endTransparencyLayer()
        return ctx.makeImage()
    }

    @concurrent
    public static func addBackground(_ source: URL, _ backdrop: Backdrop, _ style: FrameStyle) async throws -> ConvertResult {
        let format = try inputFormat(source)
        return try await produce(nextTo: source, name: name(source, "background"), ext: source.pathExtension) { out in
            let (image, props) = try Converter.orientedImage(source)
            guard let result = framed(image, on: backdrop, style) else { throw ConvertError.failed("Out of memory") }
            try Converter.encode(result, props, as: format, quality: 0.95, to: out)
        }
    }
}

// MARK: Annotate

public struct Annotation: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case arrow, rect, ellipse, pen, highlighter
        case text(String)
        case number(Int)
    }

    public let id = UUID()
    public var kind: Kind
    /// Pixels of the full-size upright image, origin top-left. Shapes use the first and last point.
    public var points: [CGPoint]
    public var color: RGB

    public init(_ kind: Kind, at points: [CGPoint], color: RGB) {
        (self.kind, self.points, self.color) = (kind, points, color)
    }

    /// Stroke width for a photo of `size`; text and labels scale from it.
    public static func unit(_ size: CGSize) -> Double { max(2, max(size.width, size.height) * 0.005) }

    /// Area it covers (for picking it up with the select tool).
    public func bounds(in size: CGSize) -> CGRect {
        let u = Self.unit(size)
        guard let first = points.first else { return .null }
        switch kind {
        case .text(let s):
            let line = Self.line(s, u, color)
            let w = CTLineGetTypographicBounds(line, nil, nil, nil)
            return CGRect(x: first.x, y: first.y, width: w, height: u * 8)
        case .number:
            return CGRect(x: first.x - u * 5, y: first.y - u * 5, width: u * 10, height: u * 10)
        default:
            let xs = points.map(\.x), ys = points.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                .insetBy(dx: -u * 3, dy: -u * 3)
        }
    }

    public mutating func move(by d: CGSize) {
        points = points.map { CGPoint(x: $0.x + d.width, y: $0.y + d.height) }
    }

    static func line(_ s: String, _ u: Double, _ color: RGB) -> CTLine {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, u * 7, nil)!
        let attrs: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font,
                                                    .init(kCTForegroundColorAttributeName as String): color.cgColor]
        return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
    }

    /// Draws into a context whose coordinates are full-size image pixels, origin top-left.
    func draw(in ctx: CGContext, size: CGSize) {
        let u = Self.unit(size)
        guard let a = points.first, let b = points.last else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(color.cgColor)
        ctx.setFillColor(color.cgColor)
        ctx.setLineWidth(u)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch kind {
        case .arrow:
            let angle = atan2(b.y - a.y, b.x - a.x), head = u * 5
            let tip = { (t: Double) in CGPoint(x: b.x - head * cos(angle + t), y: b.y - head * sin(angle + t)) }
            ctx.move(to: a)
            ctx.addLine(to: CGPoint(x: b.x - head * 0.8 * cos(angle), y: b.y - head * 0.8 * sin(angle)))
            ctx.strokePath()
            ctx.move(to: b)
            ctx.addLine(to: tip(0.45))
            ctx.addLine(to: tip(-0.45))
            ctx.fillPath()
        case .rect:
            ctx.stroke(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)))
        case .ellipse:
            ctx.strokeEllipse(in: CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y)))
        case .pen, .highlighter:
            if kind == .highlighter {
                ctx.setLineWidth(u * 5)
                ctx.setStrokeColor(color.cgColor.copy(alpha: 0.4)!)
                ctx.setLineCap(.butt)
            }
            ctx.addLines(between: points)
            ctx.strokePath()
        case .text(let s):
            // The context is flipped (y down); flip text back so it isn't upside down.
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.textPosition = CGPoint(x: a.x, y: a.y + u * 6.5)
            CTLineDraw(Self.line(s, u, color), ctx)
        case .number(let n):
            let r = u * 5
            ctx.fillEllipse(in: CGRect(x: a.x - r, y: a.y - r, width: 2 * r, height: 2 * r))
            let light = color.r * 0.3 + color.g * 0.59 + color.b * 0.11 > 0.7
            let line = Self.line("\(n)", u, light ? RGB(0, 0, 0) : RGB(1, 1, 1))
            let w = CTLineGetTypographicBounds(line, nil, nil, nil)
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.textPosition = CGPoint(x: a.x - w / 2, y: a.y + u * 2.4)
            CTLineDraw(line, ctx)
        }
    }
}

extension Tools {
    /// `image` with `annotations` drawn on top. `fullSize` is the full image's pixel size (annotation coordinates).
    public static func annotated(_ image: CGImage, _ annotations: [Annotation], fullSize: CGSize) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = bitmap(w, h) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: CGFloat(w) / fullSize.width, y: -CGFloat(h) / fullSize.height)
        for a in annotations { a.draw(in: ctx, size: fullSize) }
        return ctx.makeImage()
    }

    @concurrent
    public static func annotate(_ source: URL, _ annotations: [Annotation]) async throws -> ConvertResult {
        let format = try inputFormat(source)
        return try await produce(nextTo: source, name: name(source, "annotated"), ext: source.pathExtension) { out in
            let (image, props) = try Converter.orientedImage(source)
            let size = CGSize(width: image.width, height: image.height)
            guard let result = annotated(image, annotations, fullSize: size) else { throw ConvertError.failed("Out of memory") }
            try Converter.encode(result, props, as: format, quality: 0.95, to: out)
        }
    }
}
