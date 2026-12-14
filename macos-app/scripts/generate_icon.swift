import AppKit
import CoreGraphics
import Foundation

let size: CGFloat = 1024
let outPNG = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(size),
    pixelsHigh: Int(size),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fatalError("Failed to create bitmap")
}

NSGraphicsContext.saveGraphicsState()
let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = nsCtx
let ctx = nsCtx.cgContext
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)
ctx.interpolationQuality = .high

let cs = CGColorSpaceCreateDeviceRGB()

// 1. macOS Icon Canvas Padding (Apple HIG standard: ~100px margin around 824x824 squircle)
let inset: CGFloat = 100
let squircleRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let squircleRadius: CGFloat = 185

func squirclePath(in rect: CGRect, radius: CGFloat) -> CGPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).cgPath
}

// Outer soft drop shadow
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -22), blur: 36, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.24))
ctx.addPath(squirclePath(in: squircleRect, radius: squircleRadius))
ctx.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

// Clip inside squircle
ctx.saveGState()
ctx.addPath(squirclePath(in: squircleRect, radius: squircleRadius))
ctx.clip()

// Clean Apple Ceramic White-to-Ice-Blue subtle background gradient
let bgColors = [
    CGColor(red: 0.99, green: 0.995, blue: 1.0, alpha: 1.0),
    CGColor(red: 0.91, green: 0.94, blue: 0.985, alpha: 1.0)
] as CFArray
if let bgGrad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: size / 2, y: squircleRect.maxY),
        end: CGPoint(x: size / 2, y: squircleRect.minY),
        options: []
    )
}

// Soft ambient color bloom in upper right (Apple Photos subtle warmth)
let bloomColors = [
    CGColor(red: 0.25, green: 0.62, blue: 1.0, alpha: 0.14),
    CGColor(red: 0.25, green: 0.62, blue: 1.0, alpha: 0.0)
] as CFArray
if let bloomGrad = CGGradient(colorsSpace: cs, colors: bloomColors, locations: [0.0, 1.0]) {
    ctx.drawRadialGradient(
        bloomGrad,
        startCenter: CGPoint(x: 740, y: 740),
        startRadius: 0,
        endCenter: CGPoint(x: 740, y: 740),
        endRadius: 440,
        options: [.drawsBeforeStartLocation]
    )
}

// Helper to draw a layered glossy Apple photo card
func drawPhotoCard(
    center: CGPoint,
    cardSize: CGSize,
    angleDeg: CGFloat,
    topColor: CGColor,
    bottomColor: CGColor,
    showMountain: Bool
) {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: angleDeg * .pi / 180)

    let rect = CGRect(
        x: -cardSize.width / 2,
        y: -cardSize.height / 2,
        width: cardSize.width,
        height: cardSize.height
    )
    let corner: CGFloat = 54
    let path = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner).cgPath

    // Card drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 32, color: CGColor(red: 0.05, green: 0.10, blue: 0.22, alpha: 0.22))
    ctx.addPath(path)
    ctx.setFillColor(topColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Gradient fill inside card
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    if let grad = CGGradient(colorsSpace: cs, colors: [topColor, bottomColor] as CFArray, locations: [0, 1]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: 0, y: rect.maxY),
            end: CGPoint(x: 0, y: rect.minY),
            options: []
        )
    }

    if showMountain {
        // Minimalist Apple Photos sun + gentle horizon hills inside the front card
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
        ctx.fillEllipse(in: CGRect(x: rect.minX + 62, y: rect.maxY - 128, width: 64, height: 64))

        // Back hill
        let hill1 = CGMutablePath()
        hill1.move(to: CGPoint(x: rect.minX - 10, y: rect.minY))
        hill1.addLine(to: CGPoint(x: rect.minX + 125, y: rect.minY + 140))
        hill1.addQuadCurve(to: CGPoint(x: rect.minX + 175, y: rect.minY + 140), control: CGPoint(x: rect.minX + 150, y: rect.minY + 165))
        hill1.addLine(to: CGPoint(x: rect.maxX + 10, y: rect.minY))
        hill1.closeSubpath()
        ctx.addPath(hill1)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.34))
        ctx.fillPath()

        // Front hill
        let hill2 = CGMutablePath()
        hill2.move(to: CGPoint(x: rect.minX + 110, y: rect.minY))
        hill2.addLine(to: CGPoint(x: rect.maxX - 105, y: rect.minY + 168))
        hill2.addQuadCurve(to: CGPoint(x: rect.maxX - 55, y: rect.minY + 168), control: CGPoint(x: rect.maxX - 80, y: rect.minY + 194))
        hill2.addLine(to: CGPoint(x: rect.maxX + 20, y: rect.minY))
        hill2.closeSubpath()
        ctx.addPath(hill2)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.56))
        ctx.fillPath()
    }

    // Subtle top specular highlight
    let glossColors = [
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.32),
        CGColor(red: 1, green: 1, blue: 1, alpha: 0.0)
    ] as CFArray
    if let gloss = CGGradient(colorsSpace: cs, colors: glossColors, locations: [0, 1]) {
        ctx.drawLinearGradient(
            gloss,
            start: CGPoint(x: 0, y: rect.maxY),
            end: CGPoint(x: 0, y: rect.midY),
            options: []
        )
    }
    ctx.restoreGState()

    // Crisp 1.5pt glass rim
    ctx.addPath(path)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.52))
    ctx.setLineWidth(4)
    ctx.strokePath()

    ctx.restoreGState()
}

// 2. Three neatly ordered overlapping photo cards (representing past -> present chronological order)
// Back card (warm amber/gold - earliest memory)
drawPhotoCard(
    center: CGPoint(x: 378, y: 580),
    cardSize: CGSize(width: 315, height: 315),
    angleDeg: 11,
    topColor: CGColor(red: 1.0, green: 0.74, blue: 0.18, alpha: 1.0),
    bottomColor: CGColor(red: 0.99, green: 0.48, blue: 0.12, alpha: 1.0),
    showMountain: false
)

// Middle card (coral pink / magenta)
drawPhotoCard(
    center: CGPoint(x: 500, y: 530),
    cardSize: CGSize(width: 335, height: 335),
    angleDeg: 3,
    topColor: CGColor(red: 1.0, green: 0.36, blue: 0.52, alpha: 1.0),
    bottomColor: CGColor(red: 0.78, green: 0.24, blue: 0.85, alpha: 1.0),
    showMountain: false
)

// Front card (signature Apple Blue with serene mountain photo glyph)
drawPhotoCard(
    center: CGPoint(x: 614, y: 472),
    cardSize: CGSize(width: 365, height: 365),
    angleDeg: -4,
    topColor: CGColor(red: 0.14, green: 0.65, blue: 1.0, alpha: 1.0),
    bottomColor: CGColor(red: 0.0, green: 0.42, blue: 0.94, alpha: 1.0),
    showMountain: true
)

// 3. Signature chronological badge (crisp floating glass circle with clock/sort mark at bottom-left)
let badgeCenter = CGPoint(x: 336, y: 314)
let badgeRadius: CGFloat = 104
let badgeRect = CGRect(
    x: badgeCenter.x - badgeRadius,
    y: badgeCenter.y - badgeRadius,
    width: badgeRadius * 2,
    height: badgeRadius * 2
)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 26, color: CGColor(red: 0.04, green: 0.10, blue: 0.24, alpha: 0.24))
ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.96))
ctx.fillEllipse(in: badgeRect)
ctx.restoreGState()

// Crisp ring around clock badge
ctx.setStrokeColor(CGColor(red: 0.0, green: 0.44, blue: 0.89, alpha: 0.18))
ctx.setLineWidth(5)
ctx.strokeEllipse(in: badgeRect.insetBy(dx: 2.5, dy: 2.5))

// Draw crisp circular chronological arrow + clock hands inside badge
ctx.saveGState()
ctx.setStrokeColor(CGColor(red: 0.0, green: 0.44, blue: 0.89, alpha: 1.0))
ctx.setLineWidth(18)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)

// 285-degree clockwise arc representing chronological order
let arcR: CGFloat = 55
let startA: CGFloat = .pi * 0.25   // 45° (top-right, arrow tip)
let endA: CGFloat = .pi * 1.88     // ~338° (bottom-right, tail)
ctx.addArc(
    center: badgeCenter,
    radius: arcR,
    startAngle: endA,
    endAngle: startA,
    clockwise: true
)
ctx.strokePath()

// Crisp clockwise arrowhead tangent at 45° (pointing down-right)
let tip = CGPoint(x: badgeCenter.x + cos(startA) * arcR, y: badgeCenter.y + sin(startA) * arcR)
ctx.move(to: CGPoint(x: tip.x - 24, y: tip.y + 4))
ctx.addLine(to: tip)
ctx.addLine(to: CGPoint(x: tip.x - 3, y: tip.y + 26))
ctx.strokePath()

// Minimal clock hands at center
ctx.setLineWidth(15)
ctx.move(to: CGPoint(x: badgeCenter.x, y: badgeCenter.y + 28))
ctx.addLine(to: badgeCenter)
ctx.addLine(to: CGPoint(x: badgeCenter.x + 22, y: badgeCenter.y - 12))
ctx.strokePath()
ctx.restoreGState()

// Subtle inner rim on main squircle
ctx.addPath(squirclePath(in: squircleRect.insetBy(dx: 2, dy: 2), radius: squircleRadius - 2))
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.7))
ctx.setLineWidth(4)
ctx.strokePath()

ctx.restoreGState()
NSGraphicsContext.restoreGraphicsState()

guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fatalError("Failed to encode PNG")
}
try pngData.write(to: URL(fileURLWithPath: outPNG))
print("Wrote \(outPNG)")

// Also write native multi-resolution Apple .icns bundle directly
if CommandLine.arguments.count > 2 {
    let outICNS = CommandLine.arguments[2]
    let masterImg = NSImage(data: pngData)!

    func resizedPNG(px: Int) -> Data {
        let r = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        let c = NSGraphicsContext(bitmapImageRep: r)!
        c.imageInterpolation = .high
        NSGraphicsContext.current = c
        masterImg.draw(
            in: CGRect(x: 0, y: 0, width: px, height: px),
            from: CGRect(x: 0, y: 0, width: 1024, height: 1024),
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()
        return r.representation(using: .png, properties: [:])!
    }

    // Standard Apple PNG-in-ICNS OSTypes
    let chunks: [(String, Int)] = [
        ("icp4", 16),
        ("icp5", 32),
        ("icp6", 64),
        ("ic07", 128),
        ("ic08", 256),
        ("ic09", 512),
        ("ic10", 1024),
        ("ic11", 32),
        ("ic12", 64),
        ("ic13", 256),
        ("ic14", 512),
    ]

    var body = Data()
    for (fourCC, px) in chunks {
        let payload = px == 1024 ? pngData : resizedPNG(px: px)
        body.append(fourCC.data(using: .ascii)!)
        var chunkLen = UInt32(8 + payload.count).bigEndian
        body.append(Data(bytes: &chunkLen, count: 4))
        body.append(payload)
    }

    var icns = Data()
    icns.append("icns".data(using: .ascii)!)
    var totalLen = UInt32(8 + body.count).bigEndian
    icns.append(Data(bytes: &totalLen, count: 4))
    icns.append(body)
    try icns.write(to: URL(fileURLWithPath: outICNS))
    print("Wrote \(outICNS) (\(icns.count) bytes)")
}
