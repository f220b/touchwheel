import SwiftUI
import TouchWheelKit

/// What the Compress window hands back.
struct CompressChoice {
    var strong = false
    var scale = 1.0
    var videoPreset = 0
    var useTarget = false
    var targetMB = 1.0

    var quality: Double { strong ? 0.55 : 0.8 }
    var targetBytes: Int? { useTarget ? Int(targetMB * 1_000_000) : nil }
}

@Observable
final class CompressModel {
    var choice = CompressChoice()
}

struct CompressView: View {
    let urls: [URL]
    let video: Bool
    let close: () -> Void
    let onCompress: (CompressChoice) -> Void
    let model = CompressModel()

    private static let sizes: [(String, Double)] = [("Keep original dimensions", 1), ("75%", 0.75), ("50%", 0.5), ("25%", 0.25)]

    private var choice: Binding<CompressChoice> { Binding(get: { model.choice }, set: { model.choice = $0 }) }
    private var totalBytes: Int { urls.map(Tools.fileSize).reduce(0, +) }
    private var hasLossless: Bool { urls.contains { !(Format(fileExtension: $0.pathExtension)?.isLossy ?? true) } }

    var body: some View {
        ToolSheet(title: "Compress", close: close) {
            VStack(alignment: .leading, spacing: 14) {
                Text(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Text("Original size: \(ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file))")
                    .font(.system(size: 13, weight: .medium))

                Text("Compression preset").font(.system(size: 13, weight: .semibold)).padding(.top, 4)
                if video {
                    Picker("Preset", selection: choice.videoPreset) {
                        ForEach(Tools.videoPresets.indices, id: \.self) { Text(Tools.videoPresets[$0].label).tag($0) }
                    }
                    .pickerStyle(.radioGroup).labelsHidden()
                } else {
                    Picker("Preset", selection: choice.strong) {
                        Text("Balanced").tag(false)
                        Text("Strong").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

                    HStack {
                        Text("Image size")
                        Picker("Image size", selection: choice.scale) {
                            ForEach(Self.sizes, id: \.1) { Text($0.0).tag($0.1) }
                        }
                        .labelsHidden().fixedSize()
                    }
                    Divider()
                    HStack(spacing: 8) {
                        Toggle("Compress to target file size", isOn: choice.useTarget)
                        if model.choice.useTarget {
                            TextField("MB", value: choice.targetMB, format: .number.precision(.fractionLength(0...2)))
                                .textFieldStyle(.roundedBorder).frame(width: 64).multilineTextAlignment(.trailing)
                            Text("MB").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(20)
        } footer: {
            Text("Saves a smaller copy next to the original.").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Compress") { onCompress(model.choice) }
                .primaryAction()
                .disabled(model.choice.useTarget && model.choice.targetMB <= 0)
        }
    }

    private var hint: String {
        let base = model.choice.strong ? "Smallest files; some quality loss may be visible." : "Smaller files with little visible quality loss."
        return hasLossless ? base + " PNG, TIFF, BMP and GIF are lossless: only a smaller size or a target makes them smaller." : base
    }
}
