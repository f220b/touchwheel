import SwiftUI
import TouchWheelKit

@Observable
final class TrimModel {
    var start = 0.0
    var end: Double
    init(duration: Double) { end = duration }
}

/// Trim Video: drag the orange ends on the filmstrip, or type the start and end.
struct TrimView: View {
    let video: VideoModel
    let close: () -> Void
    let onTrim: (Double, Double) -> Void
    let model: TrimModel
    private let minLength = 0.1

    var body: some View {
        ToolSheet(title: "Trim Video", close: close) {
            VStack(spacing: 10) {
                PhotoWell { PlayerSurface(player: video.player).padding(10) }
                HStack {
                    Text("Drag the ends to trim")
                    Spacer()
                    Text("\(Tools.timecode(model.end - model.start)) selected").monospacedDigit()
                }
                .font(.caption).foregroundStyle(.secondary)
                GeometryReader { geo in timeline(width: geo.size.width) }.frame(height: 56)
                HStack(spacing: 6) {
                    Text("Start").foregroundStyle(.secondary)
                    field(Binding(get: { model.start }, set: { setStart($0) }))
                    Spacer()
                    Text("End").foregroundStyle(.secondary)
                    field(Binding(get: { model.end }, set: { setEnd($0) }))
                }
                Transport(video: video, range: model.start...model.end)
            }
            .font(.system(size: 12))
            .padding(14)
        } footer: {
            Button("Reset") { model.start = 0; model.end = video.duration }
                .disabled(model.start == 0 && model.end == video.duration)
            Spacer()
            Button("Apply") { onTrim(model.start, model.end) }.primaryAction()
                .disabled(model.start == 0 && model.end == video.duration)
        }
    }

    private func field(_ value: Binding<Double>) -> some View {
        TextField("", value: value, format: TimecodeFormat())
            .textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 76)
    }

    private func setStart(_ t: Double) { model.start = min(max(t, 0), model.end - minLength); video.seek(model.start) }
    private func setEnd(_ t: Double) { model.end = max(min(t, video.duration), model.start + minLength); video.seek(model.end) }

    private func timeline(width: CGFloat) -> some View {
        let x = { (t: Double) in CGFloat(t / max(video.duration, 0.01)) * width }
        let a = x(model.start), b = x(model.end)
        return ZStack(alignment: .topLeading) {
            Filmstrip(video: video)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { video.seek(Double($0.location.x / width) * video.duration) })
            // Dim what gets cut.
            Path { p in
                p.addRect(CGRect(x: 0, y: 0, width: a, height: 56))
                p.addRect(CGRect(x: b, y: 0, width: width - b, height: 56))
            }
            .fill(Color.black.opacity(0.55)).allowsHitTesting(false)
            Rectangle().strokeBorder(accent, lineWidth: 3)
                .frame(width: max(b - a, 1), height: 56).offset(x: a).allowsHitTesting(false)
            Rectangle().fill(Color.white).frame(width: 2, height: 56).offset(x: x(video.time) - 1).allowsHitTesting(false)
            handle(at: a, width: width) { setStart($0) }
            handle(at: b - 12, width: width) { setEnd($0) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .coordinateSpace(name: "trim")
    }

    /// Orange grip; dragging it moves that end to the pointer's time.
    private func handle(at x: CGFloat, width: CGFloat, _ set: @escaping (Double) -> Void) -> some View {
        Rectangle().fill(accent)
            .overlay(Capsule().fill(Color.white).frame(width: 2, height: 18))
            .frame(width: 12, height: 56)
            .contentShape(Rectangle().inset(by: -6))
            .offset(x: x)
            .gesture(DragGesture(coordinateSpace: .named("trim"))
                .onChanged { set(Double($0.location.x / width) * video.duration) })
            .onHover { ($0 ? NSCursor.resizeLeftRight : NSCursor.arrow).set() }
    }
}
