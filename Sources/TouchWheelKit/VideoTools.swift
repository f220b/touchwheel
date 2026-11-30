import TouchWheelCore
import AVFoundation
import CoreImage
import Foundation
import ImageIO

public struct VideoInfo: Sendable {
    public let duration: Double
    /// Pixel size as the video is shown (rotation applied).
    public let size: CGSize
}

/// One covered area in a video: upright video pixels (origin top-left), shown from `start` to `end` seconds.
public struct VideoRedaction: Hashable, Sendable {
    public var rect: CGRect
    public var start, end: Double
    public init(rect: CGRect, start: Double, end: Double) { (self.rect, self.start, self.end) = (rect, start, end) }
}

/// Video tools: Trim, Crop, Change Speed, Save Frames, Join, Redact. Same rule as the image tools: a copy next to the source.
extension Tools {
    public static func videoInfo(_ url: URL) async throws -> VideoInfo {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first
        else { throw ConvertError.failed("\(url.lastPathComponent) has no video") }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let shown = size.applying(transform)
        return VideoInfo(duration: duration, size: CGSize(width: abs(shown.width), height: abs(shown.height)))
    }

    // MARK: Trim

    /// Keeps `start…end` seconds. Passthrough, so nothing is re-encoded.
    @concurrent
    public static func trim(_ source: URL, from start: Double, to end: Double,
                            progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ConvertResult {
        let format = try inputFormat(source)
        return try await produce(nextTo: source, name: name(source, "trimmed"), ext: source.pathExtension) { out in
            let session = try await exportSession(AVURLAsset(url: source), AVAssetExportPresetPassthrough, format)
            session.timeRange = CMTimeRange(start: time(start), end: time(end))
            try await Converter.run(session, to: out, as: Converter.fileType(format), progress)
        }
    }

    // MARK: Crop

    /// Crops to `rect` in upright pixels (origin top-left). Sides are rounded to even numbers, which H.264/HEVC need.
    @concurrent
    public static func cropVideo(_ source: URL, to rect: CGRect,
                                 progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ConvertResult {
        let format = try inputFormat(source)
        let r = CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(),
                       width: max(2, (rect.width / 2).rounded() * 2), height: max(2, (rect.height / 2).rounded() * 2))
        return try await produce(nextTo: source, name: name(source, "cropped"), ext: source.pathExtension) { out in
            let asset = AVURLAsset(url: source)
            let composition = try await AVMutableVideoComposition.videoComposition(with: asset) { request in
                let e = request.sourceImage.extent
                let area = CGRect(x: e.minX + r.minX, y: e.maxY - r.maxY, width: r.width, height: r.height)   // CI's y is up
                request.finish(with: request.sourceImage.cropped(to: area)
                    .transformed(by: CGAffineTransform(translationX: -area.minX, y: -area.minY)), context: nil)
            }
            composition.renderSize = r.size
            let session = try await exportSession(asset, AVAssetExportPresetHighestQuality, format)
            session.videoComposition = composition
            try await Converter.run(session, to: out, as: Converter.fileType(format), progress)
        }
    }

    // MARK: Speed

    /// A copy playing `rate` times as fast (0.25…4). Audio keeps its pitch.
    @concurrent
    public static func changeSpeed(_ source: URL, by rate: Double,
                                   progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ConvertResult {
        let format = try inputFormat(source)
        let label = String(format: "%gx", rate)
        return try await produce(nextTo: source, name: name(source, label), ext: source.pathExtension) { out in
            let asset = AVURLAsset(url: source)
            let duration = try await asset.load(.duration)
            let whole = CMTimeRange(start: .zero, duration: duration)
            let composition = AVMutableComposition()
            try await composition.insertTimeRange(whole, of: asset, at: .zero)
            if let source = try await asset.loadTracks(withMediaType: .video).first {
                let transform = try await source.load(.preferredTransform)
                for track in composition.tracks(withMediaType: .video) { track.preferredTransform = transform }
            }
            composition.scaleTimeRange(whole, toDuration: CMTimeMultiplyByFloat64(duration, multiplier: 1 / rate))
            let session = try await exportSession(composition, AVAssetExportPresetHighestQuality, format)
            session.audioTimePitchAlgorithm = .spectral
            try await Converter.run(session, to: out, as: Converter.fileType(format), progress)
        }
    }

    // MARK: Frames

    /// One full-resolution PNG per time, exact frame (no tolerance), named `name frame 1.60s.png`.
    @concurrent
    public static func saveFrames(_ source: URL, at times: [Double]) async throws -> [ConvertResult] {
        let generator = frameGenerator(AVURLAsset(url: source))
        var results: [ConvertResult] = []
        for t in times {
            let image = try await generator.image(at: time(t)).image
            results.append(try await produce(nextTo: source, name: name(source, String(format: "frame %.2fs", t)), ext: "png") { out in
                try Converter.encode(image, [:], as: .png, to: out)
            })
        }
        return results
    }

    /// Exact-frame, upright image generator; `maxSize` limits thumbnails.
    public static func frameGenerator(_ asset: AVAsset, maxSize: CGSize = .zero) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = maxSize
        return generator
    }

    // MARK: Join

    private struct Clip: Sendable {
        let start: Double
        let orientation: CGImagePropertyOrientation
    }

    /// Plays `sources` one after another in a single MP4. The first clip's size is the canvas; others are fitted inside it.
    @concurrent
    public static func join(_ sources: [URL], progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ConvertResult {
        guard let first = sources.first, sources.count > 1 else { throw ConvertError.failed("Join needs at least two videos") }
        return try await produce(nextTo: first, name: name(first, "joined"), ext: "mp4") { out in
            let composition = AVMutableComposition()
            guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
                  let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw ConvertError.failed("Out of memory") }
            var clips: [Clip] = []
            var cursor = CMTime.zero
            var canvas = CGSize.zero
            for url in sources {
                let asset = AVURLAsset(url: url)
                guard let v = try await asset.loadTracks(withMediaType: .video).first
                else { throw ConvertError.failed("\(url.lastPathComponent) has no video") }
                let (range, transform, size) = try await v.load(.timeRange, .preferredTransform, .naturalSize)
                try video.insertTimeRange(range, of: v, at: cursor)
                if let a = try await asset.loadTracks(withMediaType: .audio).first {   // silent clips leave a gap
                    let aRange = try await a.load(.timeRange).intersection(range)
                    if !aRange.isEmpty { try audio.insertTimeRange(aRange, of: a, at: cursor + (aRange.start - range.start)) }
                }
                clips.append(Clip(start: cursor.seconds, orientation: orientation(transform)))
                if canvas == .zero {
                    let shown = size.applying(transform)
                    canvas = CGSize(width: (abs(shown.width) / 2).rounded() * 2, height: (abs(shown.height) / 2).rounded() * 2)
                }
                cursor = cursor + range.duration
            }
            if audio.segments.isEmpty { composition.removeTrack(audio) }
            let fixed = clips, size = canvas
            let videoComposition = try await AVMutableVideoComposition.videoComposition(with: composition) { request in
                let t = request.compositionTime.seconds
                let clip = fixed.last { $0.start <= t + 0.0001 } ?? fixed[0]
                var image = request.sourceImage.oriented(clip.orientation)
                image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
                let scale = min(size.width / image.extent.width, size.height / image.extent.height)
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                image = image.transformed(by: CGAffineTransform(translationX: (size.width - image.extent.width) / 2,
                                                                y: (size.height - image.extent.height) / 2))
                let black = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
                request.finish(with: image.composited(over: black), context: nil)
            }
            videoComposition.renderSize = size
            let session = try await exportSession(composition, AVAssetExportPresetHighestQuality, .mp4)
            session.videoComposition = videoComposition
            try await Converter.run(session, to: out, as: .mp4, progress)
        }
    }

    /// The rotation a track's preferred transform applies (phones store portrait video sideways).
    static func orientation(_ t: CGAffineTransform) -> CGImagePropertyOrientation {
        switch (t.a.rounded(), t.b.rounded(), t.c.rounded(), t.d.rounded()) {
        case (0, 1, -1, 0): .right
        case (0, -1, 1, 0): .left
        case (-1, 0, 0, -1): .down
        default: .up
        }
    }

    // MARK: Redact

    /// Video with `boxes` covered, re-encoded, with no metadata (a location tag could give away what was covered).
    @concurrent
    public static func redactVideo(_ source: URL, _ boxes: [VideoRedaction], _ style: RedactStyle,
                                   progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> ConvertResult {
        let format = try inputFormat(source)
        return try await produce(nextTo: source, name: name(source, "redacted"), ext: source.pathExtension) { out in
            let asset = AVURLAsset(url: source)
            let session = try await exportSession(asset, AVAssetExportPresetHighestQuality, format)
            session.videoComposition = try await redactionComposition(asset) { (boxes, style) }
            session.metadata = []
            session.metadataItemFilter = .forSharing()
            try await Converter.run(session, to: out, as: Converter.fileType(format), progress)
        }
    }

    /// Draws the redactions on every frame. `current` is read per frame, so a live preview can change it while playing.
    public static func redactionComposition(_ asset: AVAsset,
                                            _ current: @escaping @Sendable () -> ([VideoRedaction], RedactStyle)) async throws -> AVVideoComposition {
        try await AVMutableVideoComposition.videoComposition(with: asset) { request in
            let source = request.sourceImage, e = source.extent
            let (boxes, style) = current()
            let t = request.compositionTime.seconds
            let active = boxes.filter { t >= $0.start && t <= $0.end }
            guard !active.isEmpty else { return request.finish(with: source, context: nil) }
            let cover = switch style {
            case .blur: obscured(source)
            case .solid(let c): CIImage(color: CIColor(red: c.r, green: c.g, blue: c.b))
            }
            var out = source
            for b in active {
                let area = CGRect(x: e.minX + b.rect.minX, y: e.maxY - b.rect.maxY, width: b.rect.width, height: b.rect.height)
                out = cover.cropped(to: area).composited(over: out)
            }
            request.finish(with: out.cropped(to: e), context: nil)
        }
    }

    // MARK: Helpers

    public static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

    static func exportSession(_ asset: AVAsset, _ preset: String, _ format: Format) async throws -> AVAssetExportSession {
        guard await AVAssetExportSession.compatibility(ofExportPreset: preset, with: asset, outputFileType: Converter.fileType(format)),
              let session = AVAssetExportSession(asset: asset, presetName: preset)
        else { throw ConvertError.failed("Can't write this video as \(format.label)") }
        return session
    }
}
