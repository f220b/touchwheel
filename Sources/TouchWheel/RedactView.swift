import AppKit
import SwiftUI
import TouchWheelKit

@Observable
final class RedactModel {
    /// Boxes in full-size pixels, origin top-left. Photos ignore the time range.
    var boxes: [VideoRedaction] = []
    var history: [[VideoRedaction]] = []
    var selected: Int?
    var blur = false
    var color = RGB(0, 0, 0)
    var status = ""
    var detecting = false
    /// The boxes before this drag, which box is dragged, and how: a new box, a move (0, 0), or a handle (hx, hy).
    var drag: (before: [VideoRedaction], index: Int, new: Bool, hx: Int, hy: Int)?

    var style: RedactStyle { blur ? .blur : .solid(color) }

    struct Handle: Hashable { let x, y: Int }
    static let handles = [-1, 0, 1].flatMap { x in [-1, 0, 1].map { Handle(x: x, y: $0) } }.filter { $0 != Handle(x: 0, y: 0) }

    /// Drag on the picture, in pixels: on the selected box's handle resizes it, inside a box moves it, elsewhere draws a new
    /// box lasting `span`. Only boxes in `visible` can be grabbed.
    func drag(from start: CGPoint, to p: CGPoint, tolerance: CGFloat, size: CGSize,
              visible: (VideoRedaction) -> Bool = { _ in true }, span: ClosedRange<Double> = 0...Double.infinity) {
        if drag == nil {
            let before = boxes
            if let i = selected, visible(before[i]), let h = Self.handles.first(where: { h in
                let b = before[i].rect
                return hypot([b.minX, b.midX, b.maxX][h.x + 1] - start.x, [b.minY, b.midY, b.maxY][h.y + 1] - start.y) < tolerance
            }) {
                drag = (before, i, false, h.x, h.y)
            } else if let i = before.lastIndex(where: { visible($0) && $0.rect.contains(start) }) {
                drag = (before, i, false, 0, 0)
            } else {
                boxes.append(VideoRedaction(rect: CGRect(origin: start, size: .zero), start: span.lowerBound, end: span.upperBound))
                drag = (before, before.count, true, 0, 0)
            }
            selected = drag?.index
        }
        guard let d = drag else { return }
        let bounds = CGRect(origin: .zero, size: size)
        let dx = p.x - start.x, dy = p.y - start.y
        if d.new {
            boxes[d.index].rect = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(dx), height: abs(dy)).intersection(bounds)
            return
        }
        let s = d.before[d.index].rect
        if d.hx == 0 && d.hy == 0 {
            boxes[d.index].rect.origin = CGPoint(x: min(max(s.minX + dx, 0), bounds.width - s.width),
                                                 y: min(max(s.minY + dy, 0), bounds.height - s.height))
            return
        }
        boxes[d.index].rect = resized(s, d.hx, d.hy, by: dx, dy, in: bounds, minSide: tolerance)
    }

    func endDrag(moved: Bool) {
        guard let d = drag else { return }
        drag = nil
        if d.new && (!moved || min(boxes[d.index].rect.width, boxes[d.index].rect.height) < 2) {
            // A click on the picture (or a sliver) adds nothing; it just clears the selection.
            boxes = d.before
            selected = nil
        } else if moved {
            history.append(d.before)
        }
    }

    func add(_ new: [VideoRedaction]) {
        history.append(boxes)
        boxes += new
        selected = boxes.count - 1
    }

    func undo() {
        guard let last = history.popLast() else { return }
        boxes = last
        selected = nil
    }

    func deleteSelected() {
        guard let i = selected, boxes.indices.contains(i) else { return }
        history.append(boxes)
        boxes.remove(at: i)
        selected = nil
    }

    func reset() {
        history.append(boxes)
        boxes = []
        selected = nil
    }
}

/// The picture with box outlines and handles; drag to draw, move or resize. `time` limits it to boxes showing then.
struct RedactCanvas<Background: View>: View {
    let model: RedactModel
    let pixelSize: CGSize
    var time: Double?
    var span: ClosedRange<Double> = 0...Double.infinity
    @ViewBuilder let background: Background

    private func visible(_ b: VideoRedaction) -> Bool { time.map { $0 >= b.start && $0 <= b.end } ?? true }

    var body: some View {
        GeometryReader { geo in canvas(aspectFit(pixelSize, in: geo.size)) }
    }

    private func canvas(_ frame: CGRect) -> some View {
        let k = frame.width / pixelSize.width
        return ZStack(alignment: .topLeading) {
            background
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
            ForEach(model.boxes.indices, id: \.self) { i in
                if visible(model.boxes[i]) {
                    let b = model.boxes[i].rect
                    let view = CGRect(x: frame.minX + b.minX * k, y: frame.minY + b.minY * k, width: b.width * k, height: b.height * k)
                    let on = model.selected == i
                    Rectangle()
                        .strokeBorder(accent.opacity(on ? 1 : 0.5), lineWidth: on ? 2 : 1)
                        .frame(width: view.width, height: view.height)
                        .offset(x: view.minX, y: view.minY)
                    if on {
                        ForEach(RedactModel.handles, id: \.self) { h in
                            let corner = h.x != 0 && h.y != 0
                            RoundedRectangle(cornerRadius: 2)
                                .fill(accent)
                                .frame(width: corner ? 10 : (h.x == 0 ? 18 : 5), height: corner ? 10 : (h.x == 0 ? 5 : 18))
                                .position(x: [view.minX, view.midX, view.maxX][h.x + 1], y: [view.minY, view.midY, view.maxY][h.y + 1])
                        }
                    }
                }
            }
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged {
                model.drag(from: pixel($0.startLocation, frame, pixelSize), to: pixel($0.location, frame, pixelSize), tolerance: 10 / k,
                           size: pixelSize, visible: visible, span: span)
            }
            .onEnded { model.endDrag(moved: hypot($0.translation.width, $0.translation.height) > 3) })
        .onHover { inside in (inside ? NSCursor.crosshair : NSCursor.arrow).set() }
    }

}

/// Style and Color rows, plus Undo / Delete; shared by the photo and video windows.
struct RedactControls: View {
    let model: RedactModel
    let hint: String

    var body: some View {
        HStack {
            Text(hint).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .keyboardShortcut("z").disabled(model.history.isEmpty).help("Undo")
            Button { model.deleteSelected() } label: { Image(systemName: "trash") }
                .keyboardShortcut(.delete, modifiers: []).disabled(model.selected == nil).help("Delete selected box")
        }
        redactRow("Style") {
            Picker("Style", selection: Binding(get: { model.blur }, set: { model.blur = $0 })) {
                Text("Solid").tag(false)
                Text("Blur").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        redactRow("Color") {
            ColorPicker("Color", selection: Binding<CGColor>(
                get: { model.color.cgColor },
                set: { c in if let rgb = RGB(cgColor: c) { model.color = rgb } }), supportsOpacity: false)
                .labelsHidden().disabled(model.blur)
        }
    }
}

func redactRow(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
    HStack(spacing: 8) {
        Text(label).foregroundStyle(.secondary)
        Spacer()
        content()
    }
    .frame(minHeight: 22)
}

/// Redact Photo: cover areas with a solid colour or blur. Drag to add boxes; Faces / Text find them on this Mac.
struct RedactView: View {
    let image: CGImage   // upright preview
    let pixelSize: CGSize
    let close: () -> Void
    let onSave: ([CGRect], RedactStyle) -> Void
    let model = RedactModel()

    var body: some View {
        ToolSheet(title: "Redact Photo", close: close) {
            VStack(alignment: .leading, spacing: 10) {
                PhotoWell {
                    RedactCanvas(model: model, pixelSize: pixelSize) {
                        Image(decorative: Tools.redacted(image, model.boxes.map(\.rect), model.style, fullSize: pixelSize) ?? image,
                              scale: 1).resizable()
                    }
                    .padding(10)
                }
                RedactControls(model: model, hint: "Drag on the photo to cover an area. Drag a box to move it, or its handles to resize.")
                redactRow("Detect") {
                    if model.detecting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(model.status).foregroundStyle(.secondary)
                    }
                    Button("Faces") { detect(.faces) }.disabled(model.detecting)
                    Button("Text") { detect(.text) }.disabled(model.detecting)
                }
            }
            .font(.system(size: 12))
            .padding(14)
        } footer: {
            Button("Reset") { model.reset() }.disabled(model.boxes.isEmpty)
            Spacer()
            Button("Save Redacted Copy") { onSave(model.boxes.map(\.rect), model.style) }.primaryAction().disabled(model.boxes.isEmpty)
        }
    }

    private func detect(_ what: Detection) {
        model.detecting = true
        Task {
            let found = (try? await Tools.detect(what, in: image)) ?? []
            model.detecting = false
            let noun = what == .faces ? "face" : "line of text"
            guard !found.isEmpty else { model.status = "No \(what == .faces ? "faces" : "text") found"; return }
            model.add(found.map {
                VideoRedaction(rect: CGRect(x: $0.minX * pixelSize.width, y: $0.minY * pixelSize.height,
                                            width: $0.width * pixelSize.width, height: $0.height * pixelSize.height), start: 0, end: .infinity)
            })
            model.status = found.count == 1 ? "Covered 1 \(noun)" : "Covered \(found.count) \(what == .faces ? "faces" : "lines of text")"
        }
    }
}
