import os
import SwiftUI
import TouchWheelKit

@Observable
final class RedactTimeline {
    /// Boxes before a time-bar drag, and what it moves: start (-1), end (1) or the whole range (0).
    var drag: (before: [VideoRedaction], mode: Int)?
    /// Range being drawn on the "Drag to add" row.
    var adding: ClosedRange<Double>?
}

/// Redact Video: boxes as in Redact Photo, each with its own time range. The preview is drawn by the export's renderer.
struct RedactVideoView: View {
    let video: VideoModel
    let close: () -> Void
    let onSave: ([VideoRedaction], RedactStyle) -> Void
    let model = RedactModel()
    let timeline = RedactTimeline()
    /// What the preview renderer reads on every frame (it runs off the main thread).
    let feed = OSAllocatedUnfairLock<([VideoRedaction], RedactStyle)>(initialState: ([], .solid(RGB(0, 0, 0))))

    private var duration: Double { max(video.duration, 0.01) }

    var body: some View {
        ToolSheet(title: "Redact Video", close: close) {
            VStack(alignment: .leading, spacing: 8) {
                PhotoWell {
                    RedactCanvas(model: model, pixelSize: video.info.size, time: video.time, span: 0...video.duration) {
                        PlayerSurface(player: video.player)
                    }
                    .padding(10)
                }
                RedactControls(model: model, hint: "Drag on the video to cover an area. Set when each box shows below.")
                Divider()
                Text("Redactions").sectionLabel()
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.boxes.indices, id: \.self) { i in
                            lane("\(i + 1)") { bar(i, width: $0) }
                        }
                        lane("\(model.boxes.count + 1)") { addLane(width: $0) }
                    }
                }
                .frame(maxHeight: 120)
                .fixedSize(horizontal: false, vertical: true)
                lane(nil) { width in
                    Filmstrip(video: video)
                        .overlay(alignment: .leading) { playhead(width) }
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { video.seek(time(at: $0.location.x, width)) })
                }
                .frame(height: 36)
                Transport(video: video)
            }
            .font(.system(size: 12))
            .padding(14)
        } footer: {
            Button("Reset") { model.reset() }.disabled(model.boxes.isEmpty)
            Spacer()
            Button("Save Redacted Copy") { onSave(model.boxes, model.style) }.primaryAction().disabled(model.boxes.isEmpty)
        }
        .task { await attachPreview() }
        .onChange(of: model.boxes) { sync() }
        .onChange(of: model.style) { sync() }
    }

    private func attachPreview() async {
        let feed = feed
        guard let composition = try? await Tools.redactionComposition(video.asset, { feed.withLock { $0 } }) else { return }
        video.player.currentItem?.videoComposition = composition
    }

    private func sync() {
        let now = (model.boxes, model.style)
        feed.withLock { $0 = now }
        if !video.playing { video.seek(video.time) }   // redraw the paused frame
    }

    private func time(at x: CGFloat, _ width: CGFloat) -> Double { min(max(Double(x / width) * duration, 0), duration) }

    /// A numbered row; `content` gets the row's width.
    private func lane(_ number: String?, @ViewBuilder _ content: @escaping (CGFloat) -> some View) -> some View {
        HStack(spacing: 8) {
            Group {
                if let number { Text(number).monospacedDigit() } else { Image(systemName: "film") }
            }
            .foregroundStyle(.secondary).frame(width: 16)
            GeometryReader { geo in content(geo.size.width) }
        }
        .frame(height: 20)
    }

    private func playhead(_ width: CGFloat) -> some View {
        Rectangle().fill(Color.primary.opacity(0.8)).frame(width: 1.5)
            .offset(x: CGFloat(video.time / duration) * width).allowsHitTesting(false)
    }

    // MARK: Time bars

    private func bar(_ i: Int, width: CGFloat) -> some View {
        let b = model.boxes[i]
        let x0 = CGFloat(b.start / duration) * width, x1 = CGFloat(min(b.end, duration) / duration) * width
        let on = model.selected == i
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.quinary)
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(accent.opacity(on ? 0.9 : 0.45))
                .overlay { Text("Box \(i + 1)").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white).lineLimit(1) }
                .overlay(alignment: .leading) { grip }
                .overlay(alignment: .trailing) { grip }
                .frame(width: max(x1 - x0, 10))
                .offset(x: x0)
            playhead(width)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { dragBar(i, from: $0.startLocation.x, by: $0.translation.width, width: width, x0: x0, x1: x1) }
            .onEnded { endBar(i, moved: abs($0.translation.width) > 2) })
    }

    private var grip: some View { Capsule().fill(Color.white).frame(width: 2, height: 10).padding(.horizontal, 4) }

    private func dragBar(_ i: Int, from x: CGFloat, by dx: CGFloat, width: CGFloat, x0: CGFloat, x1: CGFloat) {
        if timeline.drag == nil {
            let mode = abs(x - x0) < 10 ? -1 : abs(x - x1) < 10 ? 1 : 0
            timeline.drag = (model.boxes, mode)
            model.selected = i
        }
        guard let (before, mode) = timeline.drag else { return }
        let s = before[i], dt = Double(dx / width) * duration, minLength = 0.1
        let end = min(s.end, duration)
        switch mode {
        case -1:
            model.boxes[i].start = min(max(s.start + dt, 0), end - minLength)
            video.seek(model.boxes[i].start)
        case 1:
            model.boxes[i].end = max(min(end + dt, duration), s.start + minLength)
            video.seek(model.boxes[i].end)
        default:
            let length = end - s.start
            model.boxes[i].start = min(max(s.start + dt, 0), duration - length)
            model.boxes[i].end = model.boxes[i].start + length
            video.seek(model.boxes[i].start)
        }
    }

    private func endBar(_ i: Int, moved: Bool) {
        guard let (before, _) = timeline.drag else { return }
        timeline.drag = nil
        if moved {
            model.history.append(before)
        } else if !(model.boxes[i].start...model.boxes[i].end).contains(video.time) {
            video.seek(model.boxes[i].start)   // a click shows the box
        }
    }

    /// Drag across it to add a box for that time; a click adds one for the whole video. The box starts in the middle.
    private func addLane(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.quinary)
            Text("Drag to add").font(.system(size: 10)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            if let r = timeline.adding {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(accent.opacity(0.35))
                    .frame(width: CGFloat((r.upperBound - r.lowerBound) / duration) * width)
                    .offset(x: CGFloat(r.lowerBound / duration) * width)
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                let a = time(at: g.startLocation.x, width), b = time(at: g.location.x, width)
                timeline.adding = min(a, b)...max(a, b)
            }
            .onEnded { g in
                let range = abs(g.translation.width) > 2 ? (timeline.adding ?? 0...duration) : 0...duration
                timeline.adding = nil
                let size = video.info.size
                let rect = CGRect(x: size.width * 0.35, y: size.height * 0.35, width: size.width * 0.3, height: size.height * 0.3)
                model.add([VideoRedaction(rect: rect, start: range.lowerBound, end: max(range.upperBound, range.lowerBound + 0.1))])
                if !range.contains(video.time) { video.seek(range.lowerBound) }
            })
    }
}
