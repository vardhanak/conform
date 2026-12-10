import CoreGraphics
import Foundation

/// The Conform icon, drawn in code: a large dashed page (the original file), a smaller solid page
/// inside it (the result that fits the limit) with a conversion symbol, and an arrow pointing inward.
enum IconArt {
    static func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
    }

    /// Page outline with a folded top-right corner, in top-left-origin coordinates.
    static func page(_ r: CGRect, fold: CGFloat, radius: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX + radius, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - fold, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + fold))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - radius))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX - radius, y: r.maxY), radius: radius)
        p.addLine(to: CGPoint(x: r.minX + radius, y: r.maxY))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY - radius), radius: radius)
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + radius, y: r.minY), radius: radius)
        p.closeSubpath()
        return p
    }

    static func arrowHead(_ ctx: CGContext, tip: CGPoint, angle: CGFloat, size: CGFloat) {
        let p = CGMutablePath()
        p.move(to: tip)
        p.addLine(to: CGPoint(x: tip.x - size * cos(angle - 0.5), y: tip.y - size * sin(angle - 0.5)))
        p.addLine(to: CGPoint(x: tip.x - size * cos(angle + 0.5), y: tip.y - size * sin(angle + 0.5)))
        p.closeSubpath()
        ctx.addPath(p)
        ctx.fillPath()
    }

    /// Draws the icon into a square context of `size` points (origin bottom-left, as CoreGraphics expects).
    static func draw(in ctx: CGContext, size: CGFloat) {
        ctx.saveGState()
        // Work in a 1024 grid with a top-left origin.
        ctx.translateBy(x: 0, y: size)
        ctx.scaleBy(x: size / 1024, y: -size / 1024)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!

        // Body: macOS icon grid, 824 pt square with continuous-looking corners, soft drop shadow.
        let body = CGRect(x: 100, y: 100, width: 824, height: 824)
        let bodyPath = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: rgb(0x000000, 0.28))
        ctx.addPath(bodyPath); ctx.setFillColor(rgb(0x2A3FD0)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(bodyPath); ctx.clip()
        let bg = CGGradient(colorsSpace: cs, colors: [rgb(0x5A8BFF), rgb(0x3355F0), rgb(0x1F2DA6)] as CFArray, locations: [0, 0.5, 1])!
        ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
        // Gentle top sheen.
        let sheen = CGGradient(colorsSpace: cs, colors: [rgb(0xFFFFFF, 0.18), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 520), options: [])
        ctx.restoreGState()

        // Original file: large dashed page.
        let big = CGRect(x: 250, y: 196, width: 500, height: 620)
        ctx.saveGState()
        ctx.addPath(page(big, fold: 110, radius: 34))
        ctx.setStrokeColor(rgb(0xFFFFFF, 0.62))
        ctx.setLineWidth(15)
        ctx.setLineDash(phase: 0, lengths: [38, 26])
        ctx.setLineJoin(.round); ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()

        // Arrow from the large page's corner toward the smaller page.
        ctx.saveGState()
        ctx.setStrokeColor(rgb(0xFFFFFF)); ctx.setFillColor(rgb(0xFFFFFF))
        ctx.setLineWidth(30); ctx.setLineCap(.round)
        let from = CGPoint(x: 702, y: 300), to = CGPoint(x: 612, y: 400)
        ctx.move(to: from); ctx.addLine(to: CGPoint(x: to.x + 22, y: to.y - 24)); ctx.strokePath()
        arrowHead(ctx, tip: to, angle: atan2(to.y - from.y, to.x - from.x), size: 74)
        ctx.restoreGState()

        // Result: smaller solid page, bottom-left aligned inside the original.
        let small = CGRect(x: 250, y: 412, width: 330, height: 404)
        let smallPath = page(small, fold: 84, radius: 30)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 24, color: rgb(0x0B1466, 0.35))
        ctx.addPath(smallPath); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath()
        ctx.restoreGState()
        // Folded corner.
        let fold = CGMutablePath()
        fold.move(to: CGPoint(x: small.maxX - 84, y: small.minY))
        fold.addLine(to: CGPoint(x: small.maxX - 84, y: small.minY + 62))
        fold.addQuadCurve(to: CGPoint(x: small.maxX - 62, y: small.minY + 84), control: CGPoint(x: small.maxX - 84, y: small.minY + 84))
        fold.addLine(to: CGPoint(x: small.maxX, y: small.minY + 84))
        fold.closeSubpath()
        ctx.addPath(fold); ctx.setFillColor(rgb(0xC9D6FF)); ctx.fillPath()

        // Conversion symbol: two arcs chasing each other, each ending in a curved arrowhead.
        let c = CGPoint(x: small.midX, y: small.midY + 22), r: CGFloat = 84
        ctx.saveGState()
        ctx.setStrokeColor(rgb(0x2F55F2)); ctx.setFillColor(rgb(0x2F55F2))
        ctx.setLineWidth(26); ctx.setLineCap(.butt)
        for start in [CGFloat.pi * 0.08, CGFloat.pi * 1.08] {
            let end = start + .pi * 0.62
            ctx.addArc(center: c, radius: r, startAngle: start, endAngle: end, clockwise: false)
            ctx.strokePath()
            ctx.addEllipse(in: CGRect(x: c.x + r * cos(start) - 13, y: c.y + r * sin(start) - 13, width: 26, height: 26))
            ctx.fillPath()
            let w: CGFloat = 36, reach: CGFloat = 0.62
            let head = CGMutablePath()
            head.move(to: CGPoint(x: c.x + (r + w) * cos(end), y: c.y + (r + w) * sin(end)))
            head.addLine(to: CGPoint(x: c.x + r * cos(end + reach), y: c.y + r * sin(end + reach)))
            head.addLine(to: CGPoint(x: c.x + (r - w) * cos(end), y: c.y + (r - w) * sin(end)))
            head.closeSubpath()
            ctx.addPath(head)
            ctx.setLineJoin(.round)
            ctx.fillPath()
        }
        ctx.restoreGState()
        ctx.restoreGState()
    }
}
