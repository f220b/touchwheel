import AppKit
import SwiftUI
import TouchWheelKit

@Observable
final class BackgroundModel {
    var backdrop: Backdrop
    var style: FrameStyle
    let initial: (Backdrop, FrameStyle)

    init(longSide: Double) {
        let backdrop = BackgroundView.gradients[0]
        let style = FrameStyle(padding: (longSide * 0.08).rounded(), corner: (longSide * 0.02).rounded(),
                               shadow: (longSide * 0.02).rounded(), ratio: nil)
        (self.backdrop, self.style, initial) = (backdrop, style, (backdrop, style))
    }
}

/// Add BG: put the photo on a colour, gradient or another picture, with padding, rounded corners and a shadow.
struct BackgroundView: View {
    let image: CGImage   // upright preview
    let pixelSize: CGSize
    let close: () -> Void
    let onSave: (Backdrop, FrameStyle) -> Void
    let model: BackgroundModel

    static let gradients: [Backdrop] = [
        [0xFF5F6D, 0xFFC371], [0xF7797D, 0xFBD786, 0xC6FFDD], [0x4FACFE, 0x00F2FE], [0xA18CD1, 0xFBC2EB],
        [0xFF9A8B, 0xFF6A88, 0xFF99AC], [0x43E97B, 0x38F9D7], [0x30CFD0, 0x330867], [0xFA709A, 0xFEE140],
    ].map { .gradient($0.map { RGB(hex: $0) }) }
    static let solids: [Backdrop] = [0xFFFFFF, 0xF2F2F7, 0xF5C542, 0x9BCB4B, 0x4CA36A, 0x3E9A94, 0x6CC6DA, 0x3366D6, 0x1F2A44, 0x000000]
        .map { .color(RGB(hex: $0)) }
    private static let ratios: [(String, Double?)] = [("Auto", nil), ("1:1", 1), ("16:9", 16 / 9), ("4:5", 4 / 5)]

    private var longSide: Double { max(pixelSize.width, pixelSize.height) }

    var body: some View {
        ToolSheet(title: "Add BG", close: close) {
            VStack(alignment: .leading, spacing: 12) {
                // Rendered by the same code that writes the file, at preview scale.
                Image(decorative: preview, scale: 1)
                    .resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(12)
                    .background(.quinary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                HStack(alignment: .top) {
                    Text("Background").foregroundStyle(.secondary).frame(width: 80, alignment: .leading)
                    VStack(alignment: .leading, spacing: 8) {
                        swatchRow(Self.gradients) { imageButton }
                        swatchRow(Self.solids) { customColor }
                    }
                }
                slider("Padding", \.padding, 0...(longSide * 0.4).rounded())
                slider("Corners", \.corner, 0...(longSide * 0.1).rounded())
                slider("Shadow", \.shadow, 0...(longSide * 0.08).rounded())
                HStack {
                    Text("Ratio").foregroundStyle(.secondary)
                    Spacer()
                    Picker("Ratio", selection: Binding<Double>(get: { model.style.ratio ?? 0 }, set: { model.style.ratio = $0 == 0 ? nil : $0 })) {
                        ForEach(Self.ratios, id: \.0) { r in Text(r.0).tag(r.1 ?? 0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            .font(.system(size: 12))
            .padding(16)
        } footer: {
            Button("Reset") { (model.backdrop, model.style) = model.initial }
                .disabled(model.backdrop == model.initial.0 && model.style == model.initial.1)
            Spacer()
            Button("Save with Background") { onSave(model.backdrop, model.style) }.primaryAction()
        }
    }

    private var usesImage: Bool {
        if case .image = model.backdrop { return true }
        return false
    }

    private var imageButton: some View {
        Button(action: pickImage) {
            Image(systemName: "photo.badge.plus")
                .frame(width: 26, height: 26)
                .background(.quinary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(ring(selected: usesImage))
        }
        .buttonStyle(PressScale())
        .help("Use another picture as the background")
    }

    private var customColor: some View {
        let binding = Binding<CGColor>(
            get: {
                if case .color(let c) = model.backdrop { return c.cgColor }
                return CGColor(gray: 1, alpha: 1)
            },
            set: { c in if let rgb = RGB(cgColor: c) { model.backdrop = .color(rgb) } })
        return ColorPicker("Custom colour", selection: binding, supportsOpacity: false).labelsHidden()
    }

    private var preview: CGImage {
        Tools.framed(image, on: model.backdrop, model.style.scaled(Double(image.width) / pixelSize.width)) ?? image
    }

    private func swatchRow(_ items: [Backdrop], @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 6) {
            ForEach(items, id: \.self) { b in
                Button { model.backdrop = b } label: {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(fill(b))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.black.opacity(0.1)))
                        .frame(width: 26, height: 26)
                        .overlay(ring(selected: model.backdrop == b))
                }
                .buttonStyle(PressScale())
            }
            trailing()
        }
    }

    private func ring(selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(accent, lineWidth: 2)
            .padding(-3)
            .opacity(selected ? 1 : 0)
    }

    private func fill(_ b: Backdrop) -> AnyShapeStyle {
        switch b {
        case .color(let c): AnyShapeStyle(Color(cgColor: c.cgColor))
        case .gradient(let cs): AnyShapeStyle(LinearGradient(colors: cs.map { Color(cgColor: $0.cgColor) },
                                                             startPoint: .topLeading, endPoint: .bottomTrailing))
        case .image: AnyShapeStyle(.quinary)
        }
    }

    private func slider(_ label: String, _ key: WritableKeyPath<FrameStyle, Double>, _ range: ClosedRange<Double>) -> some View {
        HStack(spacing: 10) {
            Text(label).foregroundStyle(.secondary).frame(width: 80, alignment: .leading)
            Slider(value: Binding(get: { model.style[keyPath: key] }, set: { model.style[keyPath: key] = $0.rounded() }), in: range)
                .controlSize(.small).tint(accent)
            Text("\(Int(model.style[keyPath: key])) px").monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
        }
    }

    private func pickImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture for the background"
        if panel.runModal() == .OK, let url = panel.url { model.backdrop = .image(url) }
    }
}
