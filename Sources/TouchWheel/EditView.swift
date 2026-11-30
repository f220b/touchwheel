import SwiftUI
import TouchWheelKit

@Observable
final class EditModel {
    var values: [Adjustment: Double] = [:]
    var showOriginal = false
}

/// Edit Photo: sliders with a live preview. Press and hold the photo to compare with the original.
struct EditView: View {
    let image: CGImage   // upright preview
    let close: () -> Void
    let onSave: ([Adjustment: Double]) -> Void
    let model = EditModel()

    private var sections: [String] { Adjustment.allCases.map(\.section).reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
    private var edited: Bool { model.values.values.contains { $0 != 0 } }

    var body: some View {
        ToolSheet(title: "Edit Photo", close: close) {
            VStack(spacing: 0) {
                PhotoWell {
                    let shown = model.showOriginal || !edited ? image : (Tools.adjusted(image, model.values) ?? image)
                    Image(decorative: shown, scale: 1).resizable().scaledToFit().padding(10)
                        .overlay(alignment: .topLeading) {
                            if model.showOriginal {
                                Text("Original").font(.caption.weight(.semibold)).foregroundStyle(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(.black.opacity(0.5), in: Capsule()).padding(16)
                            }
                        }
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { _ in if edited { model.showOriginal = true } }
                            .onEnded { _ in model.showOriginal = false })
                        .help("Press and hold to see the original")
                }
                .frame(height: 300)
                .padding(12)

                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(sections, id: \.self) { section in
                            Text(section).sectionLabel().padding(.top, 8)
                            ForEach(Adjustment.allCases.filter { $0.section == section }, id: \.self) { row($0) }
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 12)
                }
            }
        } footer: {
            Button("Reset") { model.values = [:] }.disabled(!edited)
            Spacer()
            Button("Save Edited Copy") { onSave(model.values) }.primaryAction().disabled(!edited)
        }
    }

    private func row(_ a: Adjustment) -> some View {
        let v = model.values[a] ?? 0
        return HStack(spacing: 10) {
            Text(a.rawValue.capitalized).frame(width: 90, alignment: .leading)
            Slider(value: Binding(get: { v }, set: { model.values[a] = abs($0) < (a == .exposure ? 0.02 : 1) ? 0 : $0 }),
                   in: a.range)
                .controlSize(.small).tint(accent)
            Text(a.format(v)).monospacedDigit().foregroundStyle(.secondary).frame(width: 62, alignment: .trailing)
            Button { model.values[a] = 0 } label: {
                Image(systemName: "arrow.counterclockwise").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .buttonStyle(PressScale())
            .opacity(v == 0 ? 0.3 : 1)
            .disabled(v == 0)
            .help("Reset \(a.rawValue)")
        }
        .font(.system(size: 12))
    }
}
