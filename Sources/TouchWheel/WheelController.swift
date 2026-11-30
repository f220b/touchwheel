import AppKit
import OSLog
import SwiftUI
import TouchWheelKit

let log = Logger(subsystem: "app.touchwheel", category: "wheel")

/// Watches for file drags by polling (no Accessibility / Input Monitoring needed) and shows the wheel.
final class WheelController {
    let model = WheelModel()
    let hud = HUDPanel()
    private lazy var panel = WheelPanel(controller: self)
    private var timer: Timer?

    // Drag detection state.
    private var mouseWasDown = false
    private var baselineChangeCount = 0
    private var inDrag = false
    private var urls: [URL] = []

    /// Wheel centre in screen coordinates while shown.
    private(set) var center: CGPoint = .zero

    /// Polls only while the left button is down: a mouse-down monitor (no permission needed for mouse events)
    /// starts the 60 Hz timer and the first tick with the button up stops it, so an idle app does no work.
    func start() {
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { _ in MainActor.assumeIsolated { self.mouseDown() } }
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in self.mouseDown(); return event }
    }

    private func mouseDown() {
        guard timer == nil else { return }
        // A new drag clears the drag pasteboard, bumping changeCount; remember where we started.
        mouseWasDown = true
        baselineChangeCount = NSPasteboard(name: .drag).changeCount
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated { self.tick() }
        }
        t.tolerance = 0.004
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let down = NSEvent.pressedMouseButtons & 1 != 0
        guard down else {
            timer?.invalidate()
            timer = nil
            if mouseWasDown { mouseWasDown = false; endDrag() }
            return
        }
        let pasteboard = NSPasteboard(name: .drag)
        if !inDrag {
            guard pasteboard.changeCount != baselineChangeCount else { return }
            inDrag = true
            urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            if !urls.isEmpty { log.notice("drag started: \(self.urls.map(\.lastPathComponent), privacy: .public)") }
        }
        guard !urls.isEmpty else { return }   // not a file drag
        update(wheel: Self.wheel(for: NSEvent.modifierFlags))
    }

    static func wheel(for flags: NSEvent.ModifierFlags) -> Wheel? {
        .held(shift: flags.contains(.shift), command: flags.contains(.command), control: flags.contains(.control))
    }

    private func update(wheel: Wheel?) {
        guard let wheel else {
            if panel.isVisible { hide() }   // modifier released: cancel
            return
        }
        if !panel.isVisible {
            center = NSEvent.mouseLocation
            model.sizeText = Self.sizeText(urls)
            panel.show(centeredAt: center)
            model.present(wheel: wheel, items: wheelItems(wheel, for: urls))
        } else if model.wheel != wheel {
            model.set(wheel: wheel, items: wheelItems(wheel, for: urls))   // swap in place
        }
        model.hovered = segment(atScreen: NSEvent.mouseLocation)
    }

    private func endDrag() {
        inDrag = false
        urls = []
        // Releasing the mouse always ends the wheel. A drop on it arrives just after mouse-up and hides it
        // itself; the short delay only covers cancelled drops, where macOS may never send draggingEnded.
        guard panel.dropView.dragInside else { return hide() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            if !self.mouseWasDown { self.hide() }   // unless a new drag has already started
        }
    }

    func hide() {
        panel.orderOut(nil)
        panel.dropView.dragInside = false
        model.hovered = nil
    }

    /// The wedge's item under a screen point, if any.
    func item(atScreen p: CGPoint) -> WheelItem? {
        segment(atScreen: p).flatMap { model.items.indices.contains($0) ? model.items[$0] : nil }
    }

    func segment(atScreen p: CGPoint) -> Int? {
        WheelGeometry.segment(at: CGPoint(x: p.x - center.x, y: p.y - center.y), count: model.items.count)
    }

    /// Called by the drop view with the wedge's action.
    func drop(_ dropped: [URL], atScreen p: CGPoint) -> Bool {
        guard let item = item(atScreen: p) else { return false }
        hide()   // the choice is made; pickers and the HUD must not open under the wheel
        log.notice("drop: \(item.caption, privacy: .public) <- \(dropped.map(\.lastPathComponent), privacy: .public)")
        switch item {
        case .convert(let format): convert(dropped, to: format)
        // After the drag session has finished, so pickers and sheets don't run inside it.
        case .action(let action): DispatchQueue.main.async { self.perform(action, on: dropped) }
        case .tool(let tool): DispatchQueue.main.async { self.run(tool, on: dropped) }
        }
        return true
    }

    private func convert(_ urls: [URL], to format: Format) {
        jobs(urls, title: "Convert to \(format.label)") { url, progress in
            let result = try await Converter.convert(url, to: format, progress: progress)
            guard result.inDownloads else { return result.url.lastPathComponent }
            Notifier.shared.post("Saved to Downloads",
                                 "\(url.deletingLastPathComponent().path) isn't writable, so \(result.url.lastPathComponent) went to Downloads.")
            return "\(result.url.lastPathComponent) to Downloads (folder isn't writable)"
        }
    }

    /// One HUD row per file, run one after another; `work` returns the success message, shown after `prefix`.
    func jobs(_ urls: [URL], title: String, prefix: String = "Saved ",
              _ work: @escaping (URL, @escaping @Sendable (Double) -> Void) async throws -> String) {
        let rows = urls.map { hud.start("\(title) \($0.lastPathComponent)", at: center) }
        let hud = hud.model
        Task {
            for (url, row) in zip(urls, rows) {
                do {
                    let message = try await work(url) { p in Task { @MainActor in hud.update(row, .running(p)) } }
                    hud.update(row, .done(prefix + message))
                    log.notice("\(title, privacy: .public): \(message, privacy: .public)")
                } catch {
                    let message = describe(error)
                    hud.update(row, .failed(message))
                    log.error("\(title, privacy: .public) failed: \(url.lastPathComponent, privacy: .public): \(message, privacy: .public)")
                }
            }
        }
    }

    func flash(_ title: String, _ state: HUDModel.Job.State) {
        hud.model.update(hud.start(title, at: center), state)
    }

    static func sizeText(_ urls: [URL]) -> String {
        let sizes = urls.map { (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil }
        if urls.count == 1, sizes[0] == nil { return "Folder" }
        let total = sizes.reduce(0) { $0 + ($1 ?? 0) }
        let text = ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
        return urls.count == 1 ? text : "\(urls.count) items · \(text)"
    }
}

/// Error text for the HUD: the description plus the reason, when there is one.
nonisolated func describe(_ error: any Error) -> String {
    let e = error as NSError
    return [e.localizedDescription, e.localizedFailureReason].compactMap { $0 }.joined(separator: " ")
}

/// Borderless, non-activating, transparent panel that hosts the wheel and accepts the drop.
final class WheelPanel: NSPanel {
    static let padding: CGFloat = 28            // room for the shadow
    static let captionHeight: CGFloat = 44
    let dropView: DropView

    init(controller: WheelController) {
        let d = WheelGeometry.diameter, pad = Self.padding
        let size = CGSize(width: d + pad * 2, height: d + Self.captionHeight + pad * 2)
        dropView = DropView(controller: controller)
        super.init(contentRect: CGRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let root = NSView(frame: CGRect(origin: .zero, size: size))
        let host = NSHostingView(rootView: WheelView(model: controller.model))
        host.frame = root.bounds
        dropView.frame = root.bounds
        root.addSubview(host)
        root.addSubview(dropView)   // on top, so it is the drag destination
        contentView = root
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(centeredAt c: CGPoint) {
        // Wheel centre sits `padding + radius` from the top of the panel.
        let top = Self.padding + WheelGeometry.baseRadius
        var origin = CGPoint(x: c.x - frame.width / 2, y: c.y + top - frame.height)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(c) }) {
            let v = screen.visibleFrame
            origin.x = min(max(origin.x, v.minX), v.maxX - frame.width)
            origin.y = min(max(origin.y, v.minY), v.maxY - frame.height)
        }
        setFrameOrigin(origin)
        orderFrontRegardless()
    }
}

/// Transparent overlay that is the NSDraggingDestination. It only ever reads the dropped URLs.
final class DropView: NSView {
    private unowned let controller: WheelController
    var dragInside = false

    init(controller: WheelController) {
        self.controller = controller
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragInside = true
        return operation(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(sender) }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { dragInside = false }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return controller.drop(urls, atScreen: screenPoint(sender))
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        dragInside = false
        controller.hide()
    }

    /// Over a wedge: accept with whatever the source allows (we never move or delete anything).
    /// Hub or outside the ring: reject, so the drag returns to its source.
    private func operation(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard controller.item(atScreen: screenPoint(sender)) != nil else { return [] }
        let mask = sender.draggingSourceOperationMask
        return [.copy, .generic, .link, .move].first { mask.contains($0) } ?? []
    }

    private func screenPoint(_ sender: any NSDraggingInfo) -> CGPoint {
        window?.convertPoint(toScreen: sender.draggingLocation) ?? .zero
    }
}
