import SwiftUI
import TouchWheelKit

@Observable
final class MetadataModel {
    var search = ""
    var edits: [MetadataField: String] = [:]
    var removed: Set<MetadataField> = []

    /// New value, or nil for a removed tag.
    var changes: [MetadataField: String?] {
        var c: [MetadataField: String?] = edits.filter { $0.value != $0.key.value }.mapValues { $0 }
        for field in removed { c[field] = .some(nil) }
        return c
    }
}

/// Any file: inspect every field; change or remove the editable ones; Remove All strips everything.
struct MetadataView: View {
    let url: URL
    let fields: [MetadataField]
    let close: () -> Void
    let onSave: ([MetadataField: String?]) -> Void
    let onStripAll: () -> Void
    let model = MetadataModel()

    private var visible: [MetadataField] {
        let q = model.search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return fields }
        return fields.filter { $0.group.localizedCaseInsensitiveContains(q) || Self.title($0.key).localizedCaseInsensitiveContains(q)
            || $0.value.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        ToolSheet(title: "Metadata", close: close) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(url.lastPathComponent).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    TextField("Search metadata", text: Binding(get: { model.search }, set: { model.search = $0 }))
                        .textFieldStyle(.roundedBorder).frame(width: 200)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                if fields.contains(where: { $0.group == "GPS" && !model.removed.contains($0) }) {
                    Label("This photo contains its GPS location", systemImage: "location.fill")
                        .font(.callout).foregroundStyle(accent).padding(.horizontal, 16).padding(.bottom, 8)
                }
                if fields.isEmpty {
                    ContentUnavailableView("No metadata", systemImage: "tag.slash")
                } else if visible.isEmpty {
                    ContentUnavailableView.search(text: model.search)
                } else {
                    list
                }
            }
        } footer: {
            Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Remove All", action: onStripAll).disabled(!Tools.canEditMetadata(url))
            Button("Save") { onSave(model.changes) }.primaryAction().disabled(model.changes.isEmpty)
        }
    }

    private var hint: String {
        let format = Format(fileExtension: url.pathExtension)
        guard Tools.canEditMetadata(url), let format else { return "\(url.pathExtension.uppercased()) files can be inspected but not changed." }
        return switch format.kind {
        case .image: "For photos, Remove All also clears hidden camera and processing data. HDR and portrait effects may change."
        case .video, .audio: "Saves a copy without re-encoding. Remove All also drops location and personal data."
        default: "Saves a copy; the original is untouched."
        }
    }

    private var list: some View {
        let groups = visible.map(\.group).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(groups, id: \.self) { group in
                    Text(group).sectionLabel().padding(.top, 14).padding(.bottom, 6)
                    ForEach(visible.filter { $0.group == group }, id: \.self) { row($0) }
                    Divider().padding(.top, 8)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 12)
        }
    }

    private func row(_ field: MetadataField) -> some View {
        let removed = model.removed.contains(field)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(Self.title(field.key) + ":")
                .frame(width: 170, alignment: .trailing)
                .lineLimit(1).truncationMode(.middle)
            if field.editable && !removed {
                TextField(field.key, text: Binding(get: { model.edits[field] ?? field.value }, set: { model.edits[field] = $0 }))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.quinary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                Text(field.value)
                    .strikethrough(removed)
                    .foregroundStyle(removed ? .tertiary : .primary)
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            }
            Button {
                if removed { model.removed.remove(field) } else { model.removed.insert(field) }
            } label: {
                Image(systemName: removed ? "arrow.uturn.backward.circle" : "minus.circle")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
            }
            .buttonStyle(PressScale())
            .opacity(field.editable ? 1 : 0)
            .disabled(!field.editable)
            .help(removed ? "Keep this field" : "Remove this field")
        }
        .font(.system(size: 13))
        .padding(.vertical, 2)
    }

    /// "ExifImageHeight" → "Exif Image Height".
    static func title(_ key: String) -> String {
        var out = ""
        for (i, c) in key.enumerated() {
            if i > 0, c.isUppercase, let prev = out.last, prev.isLowercase { out.append(" ") }
            out.append(c)
        }
        return out
    }
}
