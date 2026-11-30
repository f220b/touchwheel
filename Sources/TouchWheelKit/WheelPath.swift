import CoreGraphics
@_exported import TouchWheelCore

extension WheelGeometry {
    /// Rounded wedge outline in a y-down square of side `diameter`, centred in it.
    public static func wedgePath(index: Int, count: Int) -> CGPath {
        let c = CGPoint(x: baseRadius, y: baseRadius)
        let step = 2 * .pi / CGFloat(count)
        let mid = angle(of: index, count: count) - .pi / 2   // to CG's angle (0 = +x), y-down
        // Shrink by the corner radius, then grow back with a round-joined stroke: rounded corners.
        let ro = outerRadius - cornerRadius, ri = innerRadius + cornerRadius
        let d = gap / 2 + cornerRadius                        // keeps the gap a constant width
        let ao = asin(d / ro), ai = asin(d / ri)

        let p = CGMutablePath()
        p.addArc(center: c, radius: ro, startAngle: mid - step / 2 + ao, endAngle: mid + step / 2 - ao, clockwise: false)
        p.addArc(center: c, radius: ri, startAngle: mid + step / 2 - ai, endAngle: mid - step / 2 + ai, clockwise: true)
        p.closeSubpath()
        let stroke = p.copy(strokingWithWidth: cornerRadius * 2, lineCap: .round, lineJoin: .round, miterLimit: 1)
        return p.union(stroke)
    }
}
