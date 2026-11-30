import AppKit
import QuickLookThumbnailing

/// Small always-on-top thumbnail of a file. Drag the picture to drag the file out again;
/// drag the name strip to move the window; × closes it.
final class FloatPanel: NSPanel {
    private static var open: [FloatPanel] = []   // keeps panels alive until closed
    static let thumb: CGFloat = 132

    static func show(_ url: URL, at point: CGPoint, offset: Int) {
        let panel = FloatPanel(url: url)
        let step = CGFloat(offset) * 24
        panel.setFrameOrigin(CGPoint(x: point.x - panel.frame.width / 2 + step, y: point.y - panel.frame.height / 2 - step))
        panel.orderFrontRegardless()
        open.append(panel)
    }

    private init(url: URL) {
        let size = CGSize(width: Self.thumb + 16, height: Self.thumb + 40)
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let base = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        base.material = .popover
        base.blendingMode = .behindWindow
        base.state = .active
        base.wantsLayer = true
        base.layer?.cornerRadius = 14
        base.layer?.masksToBounds = true

        let image = DragOutView(url: url, frame: CGRect(x: 8, y: 32, width: Self.thumb, height: Self.thumb))
        let name = NSTextField(labelWithString: url.lastPathComponent)
        name.font = .systemFont(ofSize: 11, weight: .medium)
        name.textColor = .secondaryLabelColor
        name.lineBreakMode = .byTruncatingMiddle
        name.alignment = .center
        name.frame = CGRect(x: 8, y: 8, width: Self.thumb, height: 16)

        let close = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close")!,
                             target: nil, action: #selector(closeFloat))
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        close.frame = CGRect(x: size.width - 26, y: size.height - 26, width: 20, height: 20)

        base.addSubview(image)
        base.addSubview(name)
        base.addSubview(close)
        contentView = base
        close.target = self
    }

    override var canBecomeKey: Bool { false }

    @objc private func closeFloat() {
        orderOut(nil)
        Self.open.removeAll { $0 === self }
    }
}

/// Shows the file's thumbnail and is a dragging source for the file URL (reads only; never deletes).
final class DragOutView: NSView, NSDraggingSource {
    private let url: URL
    private var image: NSImage
    private var dragStarted = false

    init(url: URL, frame: CGRect) {
        self.url = url
        image = NSWorkspace.shared.icon(forFile: url.path)
        super.init(frame: frame)
        let request = QLThumbnailGenerator.Request(fileAt: url, size: frame.size,
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .all)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            guard let rep else { return }
            let thumbnail = rep.nsImage
            Task { @MainActor in
                self?.image = thumbnail
                self?.needsDisplay = true
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var imageRect: CGRect {
        let s = image.size
        guard s.width > 0, s.height > 0 else { return bounds }
        let scale = min(bounds.width / s.width, bounds.height / s.height)
        let size = CGSize(width: s.width * scale, height: s.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = imageRect
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
        image.draw(in: rect)
    }

    override func mouseDown(with event: NSEvent) { dragStarted = false }

    override func mouseDragged(with event: NSEvent) {
        guard !dragStarted else { return }
        dragStarted = true
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(imageRect, contents: image)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    /// Same operations Finder offers, so the destination behaves as it would for a Finder drag.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .link, .generic] : [.copy, .generic]
    }
}
