import AppKit
import SwiftUI
import TouchWheelKit

@Observable
final class WheelModel {
    private(set) var wheel: Wheel = .convert
    private(set) var items: [WheelItem] = []
    var hovered: Int?
    var sizeText = ""
    var shown = false

    /// Fresh appearance: reset to the hidden state, then animate in on the next turn.
    func present(wheel: Wheel, items: [WheelItem]) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            shown = false
            set(wheel: wheel, items: items)
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        DispatchQueue.main.async {
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.15, bounce: 0)) {
                self.shown = true
            }
        }
    }

    func set(wheel: Wheel, items: [WheelItem]) {
        self.wheel = wheel
        self.items = items
        hovered = nil
    }
}

let accent = Color(red: 1, green: 0x55 / 255.0, blue: 0)

struct WheelView: View {
    let model: WheelModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hoveredItem: WheelItem? {
        model.hovered.flatMap { model.items.indices.contains($0) ? model.items[$0] : nil }
    }

    var body: some View {
        VStack(spacing: 10) {
            wheel
            Text(hoveredItem?.caption ?? (model.items.isEmpty ? "Nothing applies to this file" : model.wheel.title))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(VisualEffect().clipShape(Capsule()))
        }
        .padding(WheelPanel.padding)
        .frame(maxHeight: .infinity, alignment: .top)
        .scaleEffect(model.shown || reduceMotion ? 1 : 0.92, anchor: UnitPoint(x: 0.5, y: 0.45))
        .opacity(model.shown ? 1 : 0)
        .transaction { if !model.shown { $0.animation = nil } }
    }

    private var wheel: some View {
        let d = WheelGeometry.diameter
        return ZStack {
            VisualEffect().clipShape(Circle())
            ForEach(Array(model.items.enumerated()), id: \.offset) { i, item in
                wedge(i, item)
            }
            pill
        }
        .frame(width: d, height: d)
        .compositingGroup()
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
    }

    private func wedge(_ i: Int, _ item: WheelItem) -> some View {
        let hot = model.hovered == i
        let count = model.items.count
        let shape = WedgeShape(index: i, count: count)
        let offset = WheelGeometry.labelOffset(index: i, count: count)
        return ZStack {
            shape.fill(hot ? (item.isDestructive ? Color(nsColor: .systemRed) : accent) : (scheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.62)))
            shape.stroke(Color.white.opacity(hot ? 0 : (scheme == .dark ? 0.08 : 0.5)), lineWidth: 1)
            VStack(spacing: 6) {
                if let symbol = item.symbol {
                    Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                }
                Text(item.label)
                    .font(.system(size: item.symbol == nil ? 16 : 11, weight: .semibold))
                    .tracking(item.symbol == nil ? 0.4 : 0.6)
            }
            .foregroundStyle(hot ? Color.white : Color.primary)
            .offset(offset)
        }
    }

    private var pill: some View {
        Text(hoveredItem?.label ?? model.sizeText)
            .font(.system(size: 13, weight: .semibold))
            .tracking(0.6)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 14)
            .frame(width: 104, height: 38)
            .background(scheme == .dark ? Color(white: 0.22) : Color.white, in: Capsule())
            .shadow(color: .black.opacity(0.08), radius: 4, y: 1)
    }
}

nonisolated struct WedgeShape: Shape {
    let index: Int
    let count: Int

    func path(in rect: CGRect) -> Path {
        Path(WheelGeometry.wedgePath(index: index, count: count))
    }
}

/// Behind-window blur for the circular base.
struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
