import SwiftUI
import TouchWheelKit

@Observable
final class AnnotateModel {
    var annotations: [Annotation] = []
    var history: [[Annotation]] = []
    var tool = AnnotateView.Tool.arrow
    var color = AnnotateView.palette[0]
    var text = ""
    var selected: UUID?
    /// In-progress shape or stroke, drawn but not yet committed.
    var draft: Annotation?
    /// Points of the annotation being moved, and the list before the move (for undo).
    var moveOrigin: ([CGPoint], [Annotation])?

    func commit(_ a: Annotation) {
        history.append(annotations)
        annotations.append(a)
    }
}

/// Annotate Photo: arrows, text, boxes, ellipses, pen, highlighter and numbered labels.
struct AnnotateView: View {
    enum Tool: String, CaseIterable {
        case select, arrow, text, rect, ellipse, pen, highlighter, number

        var symbol: String {
            switch self {
            case .select: "cursorarrow"
            case .arrow: "arrow.up.right"
            case .text: "textformat"
            case .rect: "rectangle"
            case .ellipse: "circle"
            case .pen: "pencil.tip"
            case .highlighter: "highlighter"
            case .number: "1.circle"
            }
        }

        var hint: String {
            switch self {
            case .select: "Drag an annotation to move it. Delete removes the selected one."
            case .arrow: "Drag from the tail toward the arrowhead."
            case .text: "Type the text, then click the photo where it should go."
            case .rect, .ellipse: "Drag across the area to mark."
            case .pen: "Draw freely on the photo."
            case .highlighter: "Drag over what should stand out."
            case .number: "Click to drop the next numbered label."
            }
        }
    }

    static let palette = [0xFF3B30, 0xFF5500, 0xFFCC00, 0x34C759, 0x007AFF, 0xAF52DE, 0x000000, 0xFFFFFF].map { RGB(hex: $0) }

    let image: CGImage   // upright preview
    let pixelSize: CGSize
    let close: () -> Void
    let onSave: ([Annotation]) -> Void
    let model = AnnotateModel()

    var body: some View {
        ToolSheet(title: "Annotate Photo", close: close) {
            VStack(alignment: .leading, spacing: 10) {
                PhotoWell {
                    GeometryReader { geo in canvas(aspectFit(pixelSize, in: geo.size)) }.padding(10)
                }
                toolbar
                HStack(spacing: 8) {
                    ForEach(Self.palette, id: \.self) { c in
                        Button { pick(c) } label: {
                            Circle().fill(Color(cgColor: c.cgColor))
                                .overlay(Circle().strokeBorder(.black.opacity(0.15)))
                                .frame(width: 18, height: 18)
                                .overlay(Circle().strokeBorder(accent, lineWidth: 2).padding(-4).opacity(model.color == c ? 1 : 0))
                        }
                        .buttonStyle(PressScale())
                    }
                    if model.tool == .text {
                        TextField("Text", text: Binding(get: { model.text }, set: { model.text = $0 }))
                            .textFieldStyle(.roundedBorder).frame(maxWidth: 200)
                    }
                    Spacer()
                    Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }
                        .keyboardShortcut("z").disabled(model.history.isEmpty).help("Undo")
                    Button { deleteSelected() } label: { Image(systemName: "trash") }
                        .keyboardShortcut(.delete, modifiers: []).disabled(model.selected == nil).help("Delete selected")
                }
                Text(model.tool.hint).font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
        } footer: {
            Button("Reset") {
                model.history.append(model.annotations)
                model.annotations = []
                model.selected = nil
            }
            .disabled(model.annotations.isEmpty)
            Spacer()
            Button("Save Annotated Copy") { onSave(model.annotations) }.primaryAction().disabled(model.annotations.isEmpty)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            ForEach(Tool.allCases, id: \.self) { tool in
                let on = model.tool == tool
                Button { model.tool = tool; if tool != .select { model.selected = nil } } label: {
                    Image(systemName: tool.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(on ? AnyShapeStyle(accent) : AnyShapeStyle(.quinary),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(PressScale())
                .help(tool.rawValue.capitalized)
            }
        }
    }

    private func canvas(_ frame: CGRect) -> some View {
        let all = model.annotations + (model.draft.map { [$0] } ?? [])
        let shown = Tools.annotated(image, all, fullSize: pixelSize) ?? image
        let k = frame.width / pixelSize.width
        return ZStack(alignment: .topLeading) {
            Image(decorative: shown, scale: 1).resizable()
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
            if let id = model.selected, let a = model.annotations.first(where: { $0.id == id }) {
                let b = a.bounds(in: pixelSize)
                RoundedRectangle(cornerRadius: 3)
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .shadow(color: .black.opacity(0.5), radius: 1)
                    .frame(width: b.width * k, height: b.height * k)
                    .offset(x: frame.minX + b.minX * k, y: frame.minY + b.minY * k)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { drag(from: pixel($0.startLocation, frame, pixelSize), to: pixel($0.location, frame, pixelSize)) }
            .onEnded { end(at: pixel($0.location, frame, pixelSize), moved: hypot($0.translation.width, $0.translation.height) > 3) })
        .onHover { inside in
            (inside && model.tool != .select ? NSCursor.crosshair : NSCursor.arrow).set()
        }
    }

    private func drag(from start: CGPoint, to p: CGPoint) {
        switch model.tool {
        case .select:
            if model.moveOrigin == nil {
                let hit = model.annotations.last { $0.bounds(in: pixelSize).contains(start) }
                model.selected = hit?.id
                if let hit { model.moveOrigin = (hit.points, model.annotations) }
            }
            guard let id = model.selected, let (origin, _) = model.moveOrigin,
                  let i = model.annotations.firstIndex(where: { $0.id == id }) else { return }
            model.annotations[i].points = origin
            model.annotations[i].move(by: CGSize(width: p.x - start.x, height: p.y - start.y))
        case .arrow: model.draft = Annotation(.arrow, at: [start, p], color: model.color)
        case .rect: model.draft = Annotation(.rect, at: [start, p], color: model.color)
        case .ellipse: model.draft = Annotation(.ellipse, at: [start, p], color: model.color)
        case .pen, .highlighter:
            if model.draft == nil { model.draft = Annotation(model.tool == .pen ? .pen : .highlighter, at: [start], color: model.color) }
            model.draft?.points.append(p)
        case .text, .number: break
        }
    }

    private func end(at p: CGPoint, moved: Bool) {
        switch model.tool {
        case .select:
            if moved, let (_, before) = model.moveOrigin { model.history.append(before) }
            model.moveOrigin = nil
        case .text:
            let s = model.text.trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { model.commit(Annotation(.text(s), at: [p], color: model.color)) }
        case .number:
            let n = model.annotations.filter { if case .number = $0.kind { true } else { false } }.count + 1
            model.commit(Annotation(.number(n), at: [p], color: model.color))
        default:
            if let d = model.draft, moved { model.commit(d) }
        }
        model.draft = nil
    }

    /// Picks the colour for new marks, and recolours the selected one.
    private func pick(_ c: RGB) {
        model.color = c
        if let id = model.selected, let i = model.annotations.firstIndex(where: { $0.id == id }) {
            model.history.append(model.annotations)
            model.annotations[i].color = c
        }
    }

    private func undo() {
        guard let last = model.history.popLast() else { return }
        model.annotations = last
        if let id = model.selected, !last.contains(where: { $0.id == id }) { model.selected = nil }
    }

    private func deleteSelected() {
        guard let id = model.selected else { return }
        model.history.append(model.annotations)
        model.annotations.removeAll { $0.id == id }
        model.selected = nil
    }
}
