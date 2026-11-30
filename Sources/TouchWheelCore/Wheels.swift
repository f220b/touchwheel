import Foundation

/// Which wheel a held modifier opens.
public enum Wheel: Sendable, CaseIterable {
    case convert   // Shift
    case tools     // Command
    case actions   // Control

    /// The wheel for the held modifiers; Shift wins, then Command, then Control (decisions.md D5).
    /// Windows passes Ctrl as `command` and Alt as `control`.
    public static func held(shift: Bool, command: Bool, control: Bool) -> Wheel? {
        shift ? .convert : command ? .tools : control ? .actions : nil
    }

    public var title: String {
        switch self {
        case .convert: "Convert formats"
        case .tools: "File tools"
        case .actions: "File actions"
        }
    }
}

public enum FileKind: Sendable {
    case image, video, audio, document, pdf
}

public enum Format: String, Sendable, CaseIterable {
    case png, jpg, heic, tiff, bmp, gif, webp, avif, pdf
    case mp4, mov, m4v, m4a, mp3, wav, aiff, caf, flac
    case docx, rtf, html, txt, odt

    /// Input format from a file extension, folding common aliases.
    public init?(fileExtension ext: String) {
        let e = ext.lowercased()
        let aliases = ["jpeg": "jpg", "tif": "tiff", "heif": "heic", "aif": "aiff", "htm": "html"]
        self.init(rawValue: aliases[e] ?? e)
    }

    public var kind: FileKind {
        switch self {
        case .png, .jpg, .heic, .tiff, .bmp, .gif, .webp, .avif: .image
        case .mp4, .mov, .m4v: .video
        case .m4a, .mp3, .wav, .aiff, .caf, .flac: .audio
        case .docx, .rtf, .html, .txt, .odt: .document
        case .pdf: .pdf
        }
    }

    public var label: String { rawValue.uppercased() }
}

public enum Tool: String, Sendable, CaseIterable {
    case compress, metadata, edit, annotate, addBackground, crop, redact, trim, speed, frames, join

    public var label: String { self == .addBackground ? "ADD BG" : rawValue.uppercased() }

    public var caption: String {
        switch self {
        case .addBackground: "Add background"
        case .speed: "Change speed"
        case .frames: "Save frames"
        case .join: "Join videos"
        default: rawValue.capitalized
        }
    }

    public var symbol: String {
        switch self {
        case .compress: "arrow.down.right.and.arrow.up.left"
        case .metadata: "tag.slash"
        case .edit: "slider.horizontal.3"
        case .annotate: "pencil.line"
        case .addBackground: "photo.artframe"
        case .crop: "crop"
        case .redact: "eye.slash"
        case .trim: "timeline.selection"
        case .speed: "gauge.with.dots.needle.67percent"
        case .frames: "camera.viewfinder"
        case .join: "film.stack"
        }
    }

    package func applies(to kind: FileKind) -> Bool {
        switch self {
        case .compress: [.image, .video].contains(kind)
        case .metadata: true
        case .crop, .redact: [.image, .video].contains(kind)
        case .edit, .annotate, .addBackground: kind == .image   // video/PDF versions aren't built
        case .trim, .speed, .frames, .join: kind == .video
        }
    }
}

public enum Action: String, Sendable, CaseIterable {
    case airdrop, float, copy, move, copyPath, terminal, delete

    public var label: String { self == .copyPath ? "COPY PATH" : rawValue.uppercased() }

    public var caption: String {
        switch self {
        case .airdrop: "AirDrop"
        case .copyPath: "Copy Path"
        case .delete: "Move to Trash"
        default: rawValue.capitalized
        }
    }

    public var symbol: String {
        switch self {
        case .airdrop: "antenna.radiowaves.left.and.right"
        case .float: "pin"
        case .copy: "doc.on.doc"
        case .move: "rectangle.portrait.and.arrow.forward"
        case .copyPath: "doc.text"
        case .terminal: "apple.terminal"
        case .delete: "trash"
        }
    }
}

/// One wedge on a wheel.
public enum WheelItem: Hashable, Sendable {
    case convert(Format)
    case tool(Tool)
    case action(Action)

    public var label: String {
        switch self {
        case .convert(let f): f.label
        case .tool(let t): t.label
        case .action(let a): a.label
        }
    }

    /// Caption under the wheel while this wedge is hovered.
    public var caption: String {
        switch self {
        case .convert(let f): "Convert to \(f.label)"
        case .tool(let t): t.caption
        case .action(let a): a.caption
        }
    }

    /// Removes the file from where it was; drawn in red as a warning.
    public var isDestructive: Bool { self == .action(.delete) }

    public var symbol: String? {
        switch self {
        case .convert: nil
        case .tool(let t): t.symbol
        case .action(let a): a.symbol
        }
    }
}

/// Conversion targets per input kind, in clockwise-from-top display order.
package func convertTargets(for kind: FileKind) -> [Format] {
    switch kind {
    case .image: [.png, .jpg, .webp, .heic, .tiff, .avif, .bmp, .pdf]
    case .video: [.mp4, .mov, .m4v, .gif, .m4a]
    case .audio: [.m4a, .wav, .aiff, .caf, .flac]
    case .document: [.docx, .rtf, .html, .txt, .odt, .pdf]
    case .pdf: [.png, .jpg, .txt]
    }
}

/// Wedges for `wheel` given the dragged files. Several files get only what applies to all of them.
/// `canWrite` is the platform's probe for which formats this machine can produce.
public func wheelItems(_ wheel: Wheel, for urls: [URL], canWrite: (Format) -> Bool) -> [WheelItem] {
    if wheel == .actions { return Action.allCases.map(WheelItem.action) }
    let formats = urls.map { $0.hasDirectoryPath ? nil : Format(fileExtension: $0.pathExtension) }
    guard !formats.isEmpty, !formats.contains(nil) else { return [] }
    let inputs = formats.compactMap { $0 }

    switch wheel {
    case .convert:
        return convertTargets(for: inputs[0].kind)
            .filter { target in
                canWrite(target) && inputs.allSatisfy { $0 != target && convertTargets(for: $0.kind).contains(target) }
            }
            .map(WheelItem.convert)
    case .tools:
        return Tool.allCases
            .filter { tool in inputs.allSatisfy { tool.applies(to: $0.kind) } && (tool != .join || inputs.count > 1) }
            .map(WheelItem.tool)
    case .actions:
        return []
    }
}
