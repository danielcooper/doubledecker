import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Draws the Doubledecker app icon in a 1024-point design space at any pixel size:
// a double-decker bus whose upper deck windows hold dashboard cards (the
// A2UI decks) and whose lower deck windows are terminals.

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [r, g, b, a])!
}

func roundedRect(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fill(_ ctx: CGContext, _ path: CGPath, _ fill: CGColor) {
    ctx.addPath(path)
    ctx.setFillColor(fill)
    ctx.fillPath()
}

func draw(in ctx: CGContext, pixels: Int) {
    let scale = CGFloat(pixels) / 1024
    let small = pixels <= 64
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: scale, y: -scale) // top-left origin, 1024 units

    // Background tile, following the macOS icon grid (824pt body inside 1024).
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = roundedRect(tile, 185)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 24, color: color(0, 0, 0, 0.35))
    fill(ctx, tilePath, color(0.10, 0.13, 0.22))
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    let sky = CGGradient(colorsSpace: sRGB, colors: [
        color(0.20, 0.30, 0.50),
        color(0.11, 0.16, 0.30),
        color(0.06, 0.08, 0.16),
    ] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(sky, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])

    // Road.
    fill(ctx, CGPath(rect: CGRect(x: 100, y: 800, width: 824, height: 124), transform: nil), color(0.05, 0.06, 0.11))
    if !small {
        ctx.setFillColor(color(1, 1, 1, 0.18))
        for x in stride(from: 130, to: 900, by: 120) {
            ctx.fill(CGRect(x: CGFloat(x), y: 866, width: 64, height: 10))
        }
    }

    // The bus.
    let body = CGRect(x: 178, y: 214, width: 668, height: 574)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 26), blur: 40, color: color(0, 0, 0, 0.5))
    fill(ctx, roundedRect(body, 64), color(0.72, 0.09, 0.12))
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(roundedRect(body, 64))
    ctx.clip()
    let paint = CGGradient(colorsSpace: sRGB, colors: [
        color(0.95, 0.27, 0.25),
        color(0.82, 0.12, 0.15),
        color(0.62, 0.06, 0.09),
    ] as CFArray, locations: [0, 0.5, 1])!
    ctx.drawLinearGradient(paint, start: CGPoint(x: 512, y: body.minY), end: CGPoint(x: 512, y: body.maxY), options: [])
    // Cream band between the decks.
    ctx.setFillColor(color(0.98, 0.91, 0.76))
    ctx.fill(CGRect(x: body.minX, y: 486, width: body.width, height: small ? 34 : 26))
    ctx.restoreGState()

    // Upper deck: dashboard cards.
    let upper = [CGRect(x: 222, y: 262, width: 176, height: 184),
                 CGRect(x: 424, y: 262, width: 176, height: 184),
                 CGRect(x: 626, y: 262, width: 176, height: 184)]
    for (index, window) in upper.enumerated() {
        fill(ctx, roundedRect(window, 26), color(0.93, 0.96, 1.0))
        guard !small else { continue }
        let inset = window.insetBy(dx: 24, dy: 26)
        switch index {
        case 0: // bar chart
            let heights: [CGFloat] = [0.45, 0.8, 0.6, 1.0]
            let barWidth = (inset.width - 3 * 12) / 4
            for (bar, height) in heights.enumerated() {
                let h = inset.height * height
                fill(ctx, roundedRect(CGRect(x: inset.minX + CGFloat(bar) * (barWidth + 12), y: inset.maxY - h, width: barWidth, height: h), 6),
                     color(0.23, 0.51, 0.96))
            }
        case 1: // a stat and a badge
            fill(ctx, roundedRect(CGRect(x: inset.minX, y: inset.minY, width: 74, height: 16), 8), color(0.55, 0.60, 0.70))
            fill(ctx, roundedRect(CGRect(x: inset.minX, y: inset.minY + 34, width: 112, height: 50), 12), color(0.15, 0.18, 0.26))
            fill(ctx, roundedRect(CGRect(x: inset.minX, y: inset.maxY - 28, width: 92, height: 28), 14), color(0.20, 0.72, 0.40))
        default: // a donut
            let center = CGPoint(x: inset.midX, y: inset.midY)
            let radius = min(inset.width, inset.height) / 2
            let slices: [(CGFloat, CGColor)] = [(0.55, color(0.23, 0.51, 0.96)), (0.25, color(0.20, 0.72, 0.40)), (0.20, color(0.96, 0.60, 0.20))]
            var start = -CGFloat.pi / 2
            for (share, slice) in slices {
                let end = start + share * 2 * .pi
                ctx.move(to: center)
                ctx.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
                ctx.closePath()
                ctx.setFillColor(slice)
                ctx.fillPath()
                start = end
            }
            ctx.addEllipse(in: CGRect(x: center.x - radius * 0.5, y: center.y - radius * 0.5, width: radius, height: radius))
            ctx.setFillColor(color(0.93, 0.96, 1.0))
            ctx.fillPath()
        }
    }

    // Lower deck: terminals.
    let lower = [CGRect(x: 222, y: 548, width: 176, height: 170),
                 CGRect(x: 424, y: 548, width: 176, height: 170),
                 CGRect(x: 626, y: 548, width: 176, height: 170)]
    for (index, window) in lower.enumerated() {
        fill(ctx, roundedRect(window, 26), color(0.07, 0.08, 0.11))
        guard !small else { continue }
        let left = window.minX + 24
        if index == 1 {
            // >_ prompt
            ctx.setStrokeColor(color(0.35, 0.92, 0.55))
            ctx.setLineWidth(14)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: CGPoint(x: left + 8, y: window.midY - 30))
            ctx.addLine(to: CGPoint(x: left + 44, y: window.midY))
            ctx.addLine(to: CGPoint(x: left + 8, y: window.midY + 30))
            ctx.strokePath()
            fill(ctx, roundedRect(CGRect(x: left + 62, y: window.midY + 22, width: 52, height: 14), 7), color(0.35, 0.92, 0.55))
        } else {
            // scrolling output
            let widths: [CGFloat] = index == 0 ? [110, 74, 124, 60] : [96, 128, 70, 104]
            for (line, width) in widths.enumerated() {
                let y = window.minY + 30 + CGFloat(line) * 30
                let tint = line == widths.count - 1 ? color(0.35, 0.92, 0.55, 0.9) : color(0.85, 0.88, 0.95, 0.55)
                fill(ctx, roundedRect(CGRect(x: left, y: y, width: width, height: 12), 6), tint)
            }
        }
    }

    // Headlight and wheels.
    fill(ctx, roundedRect(CGRect(x: 812, y: 730, width: 24, height: 34), 10), color(1.0, 0.86, 0.45))
    for x in [CGFloat(330), 694] {
        let wheel = CGRect(x: x - 72, y: 728, width: 144, height: 144)
        ctx.addEllipse(in: wheel)
        ctx.setFillColor(color(0.08, 0.08, 0.10))
        ctx.fillPath()
        ctx.addEllipse(in: wheel.insetBy(dx: 38, dy: 38))
        ctx.setFillColor(color(0.62, 0.65, 0.72))
        ctx.fillPath()
    }

    // Subtle top highlight on the tile.
    let sheen = CGGradient(colorsSpace: sRGB, colors: [color(1, 1, 1, 0.10), color(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 420), options: [])
    ctx.restoreGState()
}

func render(pixels: Int, to url: URL) {
    let ctx = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.interpolationQuality = .high
    draw(in: ctx, pixels: pixels)
    let image = ctx.makeImage()!
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
}

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for pixels in [16, 32, 64, 128, 256, 512, 1024] {
    render(pixels: pixels, to: output.appendingPathComponent("icon_\(pixels).png"))
}
