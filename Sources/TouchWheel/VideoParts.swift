import AVFoundation
import AVKit
import SwiftUI
import TouchWheelKit

/// The video a tool window works on: player, current time, and a strip of thumbnails.
@Observable
final class VideoModel {
    let asset: AVURLAsset
    let player: AVPlayer
    let info: VideoInfo
    var time = 0.0
    var playing = false
    /// Playback pauses here (Trim plays only the part it keeps).
    var stopAt: Double?
    var thumbnails: [CGImage] = []

    var duration: Double { info.duration }

    init(url: URL, info: VideoInfo) {
        self.info = info
        asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .spectral   // Change Speed previews keep the pitch, like the saved copy
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        // Also fires when time jumps (seek, frame step), so the time label always follows.
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = t.seconds
                if let stop = self.stopAt, self.player.rate != 0, t.seconds >= stop { self.player.pause() }
                self.playing = self.player.rate != 0
            }
        }
    }

    func seek(_ t: Double) {
        time = min(max(t, 0), duration)
        player.seek(to: Tools.time(time), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func step(_ frames: Int) {
        player.pause()
        player.currentItem?.step(byCount: frames)
    }

    /// Plays or pauses. With a `range`, playback starts inside it and stops at its end.
    func toggle(in range: ClosedRange<Double>? = nil) {
        if playing {
            player.pause()
        } else {
            stopAt = range?.upperBound
            if let range, !range.contains(time) || time >= range.upperBound - 0.02 { seek(range.lowerBound) }
            else if range == nil, time >= duration - 0.02 { seek(0) }
            player.play()
        }
        playing.toggle()
    }

    func loadThumbnails(count: Int = 12) async {
        guard thumbnails.isEmpty, duration > 0 else { return }
        let generator = Tools.frameGenerator(asset, maxSize: CGSize(width: 160, height: 160))
        generator.requestedTimeToleranceBefore = .positiveInfinity   // any nearby frame is fine for a thumbnail
        generator.requestedTimeToleranceAfter = .positiveInfinity
        let times = (0..<count).map { Tools.time(duration * (Double($0) + 0.5) / Double(count)) }
        for await result in generator.images(for: times) {
            if let image = try? result.image { thumbnails.append(image) }
        }
    }
}

/// AVPlayerView without controls that never takes the mouse, so gestures drawn over it work.
struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = PassivePlayerView()
        view.player = player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()   // closing the window stops the sound
    }

    private final class PassivePlayerView: AVPlayerView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// ◁| ▶ |▷ and "0:01.60 / 0:04.00".
struct Transport: View {
    let video: VideoModel
    var play = true
    var steps = true
    var range: ClosedRange<Double>?

    var body: some View {
        HStack(spacing: 14) {
            if steps { icon("backward.frame", "Previous frame") { video.step(-1) } }
            if play { icon(video.playing ? "pause.fill" : "play.fill", video.playing ? "Pause" : "Play") { video.toggle(in: range) } }
            if steps { icon("forward.frame", "Next frame") { video.step(1) } }
            Spacer()
            Text("\(Tools.timecode(video.time)) / \(Tools.timecode(video.duration))")
                .monospacedDigit().foregroundStyle(.secondary)
        }
        .font(.system(size: 12))
    }

    private func icon(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .help(help)
    }
}

struct Scrubber: View {
    let video: VideoModel
    var body: some View {
        Slider(value: Binding(get: { video.time }, set: { video.seek($0) }), in: 0...max(video.duration, 0.01))
            .controlSize(.small).tint(accent)
    }
}

/// Thumbnails across the whole video; loads them on first appearance.
struct Filmstrip: View {
    let video: VideoModel
    var body: some View {
        HStack(spacing: 0) {
            ForEach(video.thumbnails.indices, id: \.self) { i in
                Image(decorative: video.thumbnails[i], scale: 1).resizable().scaledToFill()
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity).clipped()
            }
        }
        .background(Color(white: 0.09))
        .task { await video.loadThumbnails() }
    }
}

/// Text field that shows and accepts "0:01.60" (also "1.6" or "1:02").
struct TimecodeFormat: ParseableFormatStyle {
    var parseStrategy: Strategy { Strategy() }
    func format(_ value: Double) -> String { Tools.timecode(value) }

    struct Strategy: ParseStrategy {
        func parse(_ value: String) throws -> Double {
            guard let s = Tools.seconds(fromTimecode: value) else { throw CocoaError(.formatting) }
            return s
        }
    }
}
