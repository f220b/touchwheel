import Foundation

/// Wheel layout. Angles are measured clockwise from 12 o'clock; wedge 0 is centred at the top.
public enum WheelGeometry {
    public static let diameter: CGFloat = 320
    public static let baseRadius: CGFloat = diameter / 2
    public static let outerRadius: CGFloat = baseRadius - 8
    public static let innerRadius: CGFloat = 64
    package static let gap: CGFloat = 6
    package static let cornerRadius: CGFloat = 12

    /// Wedge under `offset` (from the wheel centre, y pointing up), or nil for the hub and outside.
    public static func segment(at offset: CGPoint, count: Int) -> Int? {
        let r = hypot(offset.x, offset.y)
        guard count > 0, r >= innerRadius, r <= baseRadius else { return nil }
        var theta = atan2(offset.x, offset.y)          // 0 at top, clockwise positive
        if theta < 0 { theta += 2 * .pi }
        let step = 2 * .pi / CGFloat(count)
        return Int((theta + step / 2) / step) % count  // gaps belong to the nearest wedge
    }

    /// Centre angle of wedge `index`.
    public static func angle(of index: Int, count: Int) -> CGFloat {
        CGFloat(index) * 2 * .pi / CGFloat(count)
    }

    /// Where a wedge's label sits, as an offset from the centre in y-down coordinates.
    public static func labelOffset(index: Int, count: Int) -> CGSize {
        let a = angle(of: index, count: count)
        let r = (outerRadius + innerRadius) / 2 + 4
        return CGSize(width: r * sin(a), height: -r * cos(a))
    }
}
