import AVFoundation
import SwiftUI
import TouchWheelKit

// MARK: Change speed

@Observable
final class SpeedModel {
    var index = 2
}

/// Change Video Speed: 0.25× … 4×; playing the preview uses the chosen speed.
struct SpeedView: View {
    static let speeds = [0.25, 0.5, 1, 1.5, 2, 4]

    let video: VideoModel
    let close: () -> Void
    let onApply: (Double) -> Void
    let model = SpeedModel()

    private var speed: Double { Self.speeds[model.index] }

    var body: some View {
        ToolSheet(title: "Change Video Speed", close: close) {
            VStack(alignment: .leading, spacing: 10) {
                PhotoWell { PlayerSurface(player: video.player).padding(10) }
                HStack {
                    Text("Playback speed").foregroundStyle(.secondary)
                    Spacer()
                    Text(Self.label(speed)).monospacedDigit()
                }
                Slider(value: Binding(get: { Double(model.index) }, set: { setIndex(Int($0.rounded())) }),
                       in: 0...Double(Self.speeds.count - 1), step: 1)
                    .controlSize(.small).tint(accent)
                GeometryReader { geo in
                    // Under the slider's stops (the knob travels about 8 pt in from each end).
                    ForEach(Self.speeds.indices, id: \.self) { i in
                        Button(Self.label(Self.speeds[i])) { setIndex(i) }
                            .buttonStyle(.plain)
                            .foregroundStyle(i == model.index ? Color.primary : Color.secondary)
                            .position(x: 8 + (geo.size.width - 16) * CGFloat(i) / CGFloat(Self.speeds.count - 1), y: 6)
                    }
                }
                .frame(height: 14)
                .font(.system(size: 10))
                Transport(video: video, steps: false)
            }
            .font(.system(size: 12))
            .padding(14)
        } footer: {
            Text("Audio keeps its pitch.").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Apply") { onApply(speed) }.primaryAction().disabled(speed == 1)
        }
    }

    static func label(_ s: Double) -> String { String(format: "%g×", s) }

    private func setIndex(_ i: Int) {
        model.index = i
        video.player.defaultRate = Float(speed)
        if video.playing { video.player.rate = Float(speed) }
    }
}

// MARK: Save frames

@Observable
final class FramesModel {
    struct Pick: Identifiable {
        let id = UUID()
        let time: Double
        let thumbnail: CGImage
    }
    var picks: [Pick] = []
}

/// Video Snapshots: step to exact frames, add them, save each as a full-resolution PNG.
struct FramesView: View {
    let video: VideoModel
    let close: () -> Void
    let onSave: ([Double]) -> Void
    let model = FramesModel()

    var body: some View {
        ToolSheet(title: "Video Snapshots", close: close) {
            VStack(alignment: .leading, spacing: 10) {
                PhotoWell { PlayerSurface(player: video.player).padding(10) }
                Scrubber(video: video)
                Transport(video: video, play: false)
                Divider()
                HStack {
                    Text("\(model.picks.count) selected").foregroundStyle(.secondary)
                    Spacer()
                    Button("Add Frame", action: add)
                        .disabled(model.picks.contains { abs($0.time - video.time) < 0.001 })
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(model.picks) { pick($0) }
                    }
                }
                .frame(height: 50)
            }
            .font(.system(size: 12))
            .padding(14)
        } footer: {
            Spacer()
            Button(model.picks.count == 1 ? "Save 1 Frame" : model.picks.isEmpty ? "Save Frames" : "Save \(model.picks.count) Frames") {
                onSave(model.picks.map(\.time))
            }
            .primaryAction().disabled(model.picks.isEmpty)
        }
    }

    private func pick(_ p: FramesModel.Pick) -> some View {
        Image(decorative: p.thumbnail, scale: 1).resizable().scaledToFill()
            .frame(width: 72, height: 44).clipped()
            .overlay(alignment: .bottomLeading) {
                Text(Tools.timecode(p.time)).font(.system(size: 9, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3)).padding(3)
            }
            .overlay(alignment: .topTrailing) {
                Button { model.picks.removeAll { $0.id == p.id } } label: {
                    Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 14, height: 14).background(.black.opacity(0.7), in: Circle())
                }
                .buttonStyle(PressScale()).padding(3).help("Remove")
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .onTapGesture { video.seek(p.time) }
    }

    private func add() {
        let t = video.player.currentTime().seconds   // exact, also right after a frame step
        Task {
            let generator = Tools.frameGenerator(video.asset, maxSize: CGSize(width: 200, height: 200))
            guard let image = try? await generator.image(at: Tools.time(t)).image else { return }
            model.picks.append(.init(time: t, thumbnail: image))
            model.picks.sort { $0.time < $1.time }
        }
    }
}

// MARK: Join

@Observable
final class JoinModel {
    struct Clip: Identifiable {
        let id = UUID()
        let url: URL
        var thumbnail: CGImage?
    }
    var clips: [Clip]
    init(_ urls: [URL]) { clips = urls.map { Clip(url: $0) } }
}

/// Join Videos: put the clips in order, then combine them into one MP4.
struct JoinView: View {
    let close: () -> Void
    let onJoin: ([URL]) -> Void
    let model: JoinModel

    var body: some View {
        ToolSheet(title: "Join Videos", close: close) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Playback order").foregroundStyle(.secondary)
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(Array(model.clips.enumerated()), id: \.element.id) { i, clip in row(i, clip) }
                    }
                }
            }
            .font(.system(size: 13))
            .padding(16)
            .task { await loadThumbnails() }
        } footer: {
            Text("One MP4 at the first clip's size.").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Join Videos") { onJoin(model.clips.map(\.url)) }.primaryAction()
        }
    }

    private func row(_ i: Int, _ clip: JoinModel.Clip) -> some View {
        HStack(spacing: 12) {
            Text("\(i + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 16)
            Group {
                if let t = clip.thumbnail { Image(decorative: t, scale: 1).resizable().scaledToFit() } else { Color.secondary.opacity(0.2) }
            }
            .frame(width: 52, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(clip.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            Spacer()
            VStack(spacing: 3) {
                arrow("chevron.up", "Play earlier", i > 0) { move(i, by: -1) }
                arrow("chevron.down", "Play later", i < model.clips.count - 1) { move(i, by: 1) }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func arrow(_ symbol: String, _ help: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .frame(width: 44, height: 18)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(PressScale())
        .disabled(!enabled).opacity(enabled ? 1 : 0.35)
        .help(help)
    }

    private func move(_ i: Int, by d: Int) {
        withAnimation(.spring(duration: 0.25, bounce: 0)) { model.clips.swapAt(i, i + d) }
    }

    private func loadThumbnails() async {
        for i in model.clips.indices where model.clips[i].thumbnail == nil {
            let generator = Tools.frameGenerator(AVURLAsset(url: model.clips[i].url), maxSize: CGSize(width: 120, height: 120))
            generator.requestedTimeToleranceAfter = .positiveInfinity
            model.clips[i].thumbnail = try? await generator.image(at: .zero).image
        }
    }
}
