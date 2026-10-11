import SwiftUI

/// Notch silhouette: flush with the top edge, small concave "ears" at the top
/// corners that blend into the bezel, convex rounded bottom corners.
/// The shape's rect includes the ears (width = body + 2 × ear).
nonisolated struct NotchShape: Shape {
    var bottomRadius: CGFloat
    var ear: CGFloat = 6

    var animatableData: CGFloat {
        get { bottomRadius }
        set { bottomRadius = newValue }
    }

    func path(in r: CGRect) -> Path {
        let e = min(ear, r.height / 2)
        let left = r.minX + e
        let right = r.maxX - e
        let br = min(bottomRadius, (right - left) / 2, r.height - e)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: left, y: r.minY + e), control: CGPoint(x: left, y: r.minY))
        p.addLine(to: CGPoint(x: left, y: r.maxY - br))
        p.addArc(tangent1End: CGPoint(x: left, y: r.maxY), tangent2End: CGPoint(x: left + br, y: r.maxY), radius: br)
        p.addLine(to: CGPoint(x: right - br, y: r.maxY))
        p.addArc(tangent1End: CGPoint(x: right, y: r.maxY), tangent2End: CGPoint(x: right, y: r.maxY - br), radius: br)
        p.addLine(to: CGPoint(x: right, y: r.minY + e))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: right, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Home window silhouette: the notch column on top flows into the window body
/// through concave fillets, so window and notch read as one object.
nonisolated struct HomeSilhouette: Shape {
    var columnWidth: CGFloat
    var columnHeight: CGFloat
    var cornerRadius: CGFloat = 20
    var fillet: CGFloat = 10
    var ear: CGFloat = 6

    func path(in r: CGRect) -> Path {
        let cx = r.midX
        let cl = cx - columnWidth / 2
        let cr = cx + columnWidth / 2
        let top = r.minY + columnHeight
        let f = min(fillet, columnHeight - ear)
        let rad = cornerRadius
        var p = Path()
        p.move(to: CGPoint(x: cl - ear, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: cl, y: r.minY + ear), control: CGPoint(x: cl, y: r.minY))
        p.addLine(to: CGPoint(x: cl, y: top - f))
        p.addQuadCurve(to: CGPoint(x: cl - f, y: top), control: CGPoint(x: cl, y: top))
        p.addLine(to: CGPoint(x: r.minX + rad, y: top))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: top), tangent2End: CGPoint(x: r.minX, y: top + rad), radius: rad)
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - rad))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX + rad, y: r.maxY), radius: rad)
        p.addLine(to: CGPoint(x: r.maxX - rad, y: r.maxY))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.maxY - rad), radius: rad)
        p.addLine(to: CGPoint(x: r.maxX, y: top + rad))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: top), tangent2End: CGPoint(x: r.maxX - rad, y: top), radius: rad)
        p.addLine(to: CGPoint(x: cr + f, y: top))
        p.addQuadCurve(to: CGPoint(x: cr, y: top - f), control: CGPoint(x: cr, y: top))
        p.addLine(to: CGPoint(x: cr, y: r.minY + ear))
        p.addQuadCurve(to: CGPoint(x: cr + ear, y: r.minY), control: CGPoint(x: cr, y: r.minY))
        p.closeSubpath()
        return p
    }
}
