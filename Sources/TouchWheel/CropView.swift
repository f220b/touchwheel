import SwiftUI
import TouchWheelKit

/// Selection state. An @Observable class rather than @State: Command Line Tools don't ship SwiftUI's macro plugin.
@Observable
final class CropSelection {
    /// Fractions of the upright image, origin top-left — what `Tools.crop` takes.
    var rect = CGRect(x: 0, y: 0, width: 1, height: 1)
    var aspect = CropAspect.free
    var dragStart: CGRect?
}

enum CropAspect: String, CaseIterable, Identifiable {
    case free = "Free", square = "1:1", wide = "16:9", tall = "9:16", fourThree = "4:3", threeFour = "3:4"
    var id: Self { self }
    var ratio: CGFloat? {
        switch self {
        case .free: nil
        case .square: 1
        case .wide: 16 / 9
        case .tall: 9 / 16
        case .fourThree: 4 / 3
        case .threeFour: 3 / 4
        }
    }
}

/// Crop window: drag inside the box to move it, drag a corner or edge to resize, pick a ratio or type W × H.
/// `background` is the picture (a photo, or a video player); `extra` goes under the size fields.
struct CropView<Background: View, Extra: View>: View {
    var title = "Crop"
    let pixelSize: CGSize
    let close: () -> Void
    let onCrop: (CGRect) -> Void
    var state = CropSelection()
    @ViewBuilder let background: Background
    @ViewBuilder let extra: Extra
    private let minSide: CGFloat = 0.05

    /// Locked ratio in fraction units (width / height of the 0…1 rect).
    private var fractionRatio: CGFloat? { state.aspect.ratio.map { $0 * pixelSize.height / pixelSize.width } }

    var body: some View {
        ToolSheet(title: title, close: close) {
            VStack(alignment: .leading, spacing: 12) {
                PhotoWell {
                    GeometryReader { geo in canvas(aspectFit(pixelSize, in: geo.size)) }.padding(14)
                }
                HStack {
                    Text("Aspect ratio").foregroundStyle(.secondary)
                    Spacer()
                    Picker("Aspect ratio", selection: Binding(get: { state.aspect }, set: { aspect in
                        state.aspect = aspect
                        state.rect = aspect.ratio.map { Tools.largestRect(aspect: $0, in: pixelSize) } ?? CGRect(x: 0, y: 0, width: 1, height: 1)
                    })) {
                        ForEach(CropAspect.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                HStack(spacing: 6) {
                    Text("W").foregroundStyle(.secondary)
                    pixelField(width: true)
                    Text("H").foregroundStyle(.secondary).padding(.leading, 6)
                    pixelField(width: false)
                    Text("px").foregroundStyle(.secondary)
                }
                extra
            }
            .font(.system(size: 13))
            .padding(16)
        } footer: {
            Button("Reset") {
                state.aspect = .free
                state.rect = CGRect(x: 0, y: 0, width: 1, height: 1)
            }
            .disabled(state.rect == CGRect(x: 0, y: 0, width: 1, height: 1))
            Spacer()
            Button("Apply") { onCrop(state.rect) }.primaryAction()
        }
    }

    private func canvas(_ frame: CGRect) -> some View {
        let sel = CGRect(x: frame.minX + state.rect.minX * frame.width, y: frame.minY + state.rect.minY * frame.height,
                         width: state.rect.width * frame.width, height: state.rect.height * frame.height)
        return ZStack(alignment: .topLeading) {
            background
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
            Path { p in p.addRect(frame); p.addRect(sel) }
                .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
            // Rule-of-thirds grid while dragging, like Photos.
            Path { p in
                for i in 1...2 {
                    let x = sel.minX + sel.width * CGFloat(i) / 3, y = sel.minY + sel.height * CGFloat(i) / 3
                    p.move(to: CGPoint(x: x, y: sel.minY)); p.addLine(to: CGPoint(x: x, y: sel.maxY))
                    p.move(to: CGPoint(x: sel.minX, y: y)); p.addLine(to: CGPoint(x: sel.maxX, y: y))
                }
            }
            .stroke(Color.white.opacity(0.5), lineWidth: 0.5)
            .opacity(state.dragStart == nil ? 0 : 1)
            .animation(.easeOut(duration: 0.15), value: state.dragStart == nil)
            .allowsHitTesting(false)
            Rectangle()
                .strokeBorder(accent, lineWidth: 2)
                .contentShape(Rectangle())
                .frame(width: sel.width, height: sel.height)
                .offset(x: sel.minX, y: sel.minY)
                .gesture(DragGesture().onChanged { move(by: $0.translation, in: frame.size) }.onEnded { _ in state.dragStart = nil })
            ForEach(handles, id: \.self) { h in
                let corner = h.x != 0 && h.y != 0
                let horizontalBar = h.x == 0
                RoundedRectangle(cornerRadius: 2)
                    .fill(accent)
                    .frame(width: corner ? 12 : (horizontalBar ? 22 : 5), height: corner ? 12 : (horizontalBar ? 5 : 22))
                    .frame(width: 28, height: 28)   // bigger hit target than the visible handle
                    .contentShape(Rectangle())
                    .position(x: [sel.minX, sel.midX, sel.maxX][h.x + 1], y: [sel.minY, sel.midY, sel.maxY][h.y + 1])
                    .gesture(DragGesture()
                        .onChanged { resize(h.x, h.y, by: $0.translation, in: frame.size) }
                        .onEnded { _ in state.dragStart = nil })
            }
        }
    }

    /// Corners always; edge bars only when the ratio is free.
    private var handles: [RedactModel.Handle] {
        state.aspect == .free ? RedactModel.handles : RedactModel.handles.filter { $0.x != 0 && $0.y != 0 }
    }

    private func pixelField(width: Bool) -> some View {
        let full = width ? pixelSize.width : pixelSize.height
        return TextField(width ? "W" : "H", value: Binding(
            get: { Int(((width ? state.rect.width : state.rect.height) * full).rounded()) },
            set: { setPixels($0, width: width) }), format: .number.grouping(.never))
            .textFieldStyle(.roundedBorder).frame(width: 72).monospacedDigit()
    }

    /// Typed size: keeps the box centred where it is, clamps to the image, and keeps a locked ratio.
    private func setPixels(_ px: Int, width: Bool) {
        var w = state.rect.width, h = state.rect.height
        if width { w = min(max(CGFloat(px) / pixelSize.width, minSide), 1) } else { h = min(max(CGFloat(px) / pixelSize.height, minSide), 1) }
        if let r = fractionRatio {
            if width { h = w / r } else { w = h * r }
            if h > 1 { h = 1; w = r }
            if w > 1 { w = 1; h = 1 / r }
        }
        let x = min(max(state.rect.midX - w / 2, 0), 1 - w), y = min(max(state.rect.midY - h / 2, 0), 1 - h)
        state.rect = CGRect(x: x, y: y, width: w, height: h)
    }

    private func move(by t: CGSize, in size: CGSize) {
        let start = state.dragStart ?? state.rect
        state.dragStart = start
        state.rect.origin.x = min(max(start.minX + t.width / size.width, 0), 1 - start.width)
        state.rect.origin.y = min(max(start.minY + t.height / size.height, 0), 1 - start.height)
    }

    /// Drags the handle at (hx, hy) ∈ {-1, 0, 1}²; the opposite side stays put. With a ratio, height follows width.
    private func resize(_ hx: Int, _ hy: Int, by t: CGSize, in size: CGSize) {
        let s = state.dragStart ?? state.rect
        state.dragStart = s
        let dx = t.width / size.width, dy = t.height / size.height
        let free = resized(s, hx, hy, by: dx, dy, in: CGRect(x: 0, y: 0, width: 1, height: 1), minSide: minSide)
        guard let r = fractionRatio else { state.rect = free; return }
        var w = free.width, h = w / r
        let roomY = hy > 0 ? 1 - s.minY : s.maxY
        if h > roomY { h = roomY; w = h * r }
        state.rect = CGRect(x: hx > 0 ? s.minX : s.maxX - w, y: hy > 0 ? s.minY : s.maxY - h, width: w, height: h)
    }
}
