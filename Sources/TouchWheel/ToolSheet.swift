import AppKit
import SwiftUI

/// Tool window: no traffic lights, our own header (round × + centred title), content, and a footer bar.
enum ToolWindow {
    private static var open: [NSWindow] = []

    /// `view` gets a `close` action that closes this window.
    @discardableResult
    static func show(title: String, size: CGSize, _ view: (_ close: @escaping () -> Void) -> some View) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = title   // still used by Mission Control and VoiceOver
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.isMovableByWindowBackground = true
        let host = NSHostingController(rootView: view { [weak window] in window?.close() })
        host.sizingOptions = []   // keep our size; otherwise the window grows to the content's ideal height
        window.contentViewController = host
        window.setContentSize(size)
        window.isReleasedWhenClosed = false
        window.center()
        open.append(window)
        let id = ObjectIdentifier(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { open.removeAll { ObjectIdentifier($0) == id } }
        }
        bringToFront(window)
        return window
    }
}

/// Puts one of our windows above the app the file was dragged from. Since macOS 14 `activate()` is only a request,
/// and the drag source (Finder) usually keeps focus, which left new windows behind it; so order it front regardless.
func bringToFront(_ window: NSWindow) {
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
}

struct ToolSheet<Content: View, Footer: View>: View {
    let title: String
    let close: () -> Void
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title).font(.system(size: 13, weight: .semibold))
                HStack {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(.quaternary, in: Circle())
                    }
                    .buttonStyle(PressScale())
                    .keyboardShortcut(.cancelAction)
                    .help("Close")
                    Spacer()
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider()
            HStack(spacing: 8) { footer }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .ignoresSafeArea(edges: .top)   // the header sits where the (transparent) title bar is
        .background(.background)
    }
}

/// Instant press feedback for icon buttons.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(duration: 0.16, bounce: 0), value: configuration.isPressed)
    }
}

extension View {
    /// The window's main action: accent-tinted, Return triggers it.
    func primaryAction() -> some View {
        buttonStyle(.borderedProminent).tint(accent).keyboardShortcut(.defaultAction)
    }

    func sectionLabel() -> some View {
        font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
    }
}

/// Dark rounded well a photo sits in.
struct PhotoWell<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Where an image of `size` sits, aspect-fit and centred, inside `space`.
func aspectFit(_ size: CGSize, in space: CGSize) -> CGRect {
    let scale = min(space.width / size.width, space.height / size.height)
    let fitted = CGSize(width: size.width * scale, height: size.height * scale)
    return CGRect(x: (space.width - fitted.width) / 2, y: (space.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
}

/// View point inside `frame` (where the picture is drawn) → pixels of a picture of `size`.
func pixel(_ p: CGPoint, _ frame: CGRect, _ size: CGSize) -> CGPoint {
    CGPoint(x: (p.x - frame.minX) / frame.width * size.width, y: (p.y - frame.minY) / frame.height * size.height)
}

/// `s` with the sides at handle (hx, hy) ∈ {-1, 0, 1}² moved by (dx, dy); stays inside `bounds` and at least `minSide`.
func resized(_ s: CGRect, _ hx: Int, _ hy: Int, by dx: CGFloat, _ dy: CGFloat, in bounds: CGRect, minSide: CGFloat) -> CGRect {
    var minX = s.minX, maxX = s.maxX, minY = s.minY, maxY = s.maxY
    if hx < 0 { minX = min(max(s.minX + dx, bounds.minX), s.maxX - minSide) }
    if hx > 0 { maxX = max(min(s.maxX + dx, bounds.maxX), s.minX + minSide) }
    if hy < 0 { minY = min(max(s.minY + dy, bounds.minY), s.maxY - minSide) }
    if hy > 0 { maxY = max(min(s.maxY + dy, bounds.maxY), s.minY + minSide) }
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
}
