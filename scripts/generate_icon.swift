import AppKit
import CoreGraphics
import Foundation

func makeContinuousSquirclePath(rect: CGRect, radius: CGFloat) -> CGPath {
    // True smooth macOS continuous corner squircle
    let path = CGMutablePath()
    let minX = rect.minX
    let minY = rect.minY
    let maxX = rect.maxX
    let maxY = rect.maxY
    let r = min(radius, min(rect.width, rect.height) * 0.45)
    let k: CGFloat = 1.48
    let c: CGFloat = 0.46

    path.move(to: CGPoint(x: minX + r * k, y: maxY))
    path.addLine(to: CGPoint(x: maxX - r * k, y: maxY))
    path.addCurve(
        to: CGPoint(x: maxX, y: maxY - r * k),
        control1: CGPoint(x: maxX - r * c, y: maxY),
        control2: CGPoint(x: maxX, y: maxY - r * c)
    )
    path.addLine(to: CGPoint(x: maxX, y: minY + r * k))
    path.addCurve(
        to: CGPoint(x: maxX - r * k, y: minY),
        control1: CGPoint(x: maxX, y: minY + r * c),
        control2: CGPoint(x: maxX - r * c, y: minY)
    )
    path.addLine(to: CGPoint(x: minX + r * k, y: minY))
    path.addCurve(
        to: CGPoint(x: minX, y: minY + r * k),
        control1: CGPoint(x: minX + r * c, y: minY),
        control2: CGPoint(x: minX, y: minY + r * c)
    )
    path.addLine(to: CGPoint(x: minX, y: maxY - r * k))
    path.addCurve(
        to: CGPoint(x: minX + r * k, y: maxY),
        control1: CGPoint(x: minX, y: maxY - r * c),
        control2: CGPoint(x: minX + r * c, y: maxY)
    )
    path.closeSubpath()
    return path
}

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
}

func renderIcon(pixelSize: Int, includeShadow: Bool) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixelSize, height: pixelSize)

    guard let nsContext = NSGraphicsContext(bitmapImageRep: rep) else {
        fatalError("Unable to create graphics context")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsContext
    let ctx = nsContext.cgContext
    let s = CGFloat(pixelSize) / 1024.0
    ctx.scaleBy(x: s, y: s)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = makeContinuousSquirclePath(rect: tileRect, radius: 184)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    // Outer macOS ambient drop shadow
    if includeShadow {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 26, color: color(0, 0, 0, 0.36))
        ctx.addPath(tilePath)
        ctx.setFillColor(color(12, 20, 42, 1.0))
        ctx.fillPath()
        ctx.restoreGState()
    }

    // Clip to squircle tile
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    // Base rich gradient background
    let bgGradient = CGGradient(
        colorsSpace: cs,
        colors: [color(11, 18, 38), color(17, 30, 61), color(22, 43, 84)] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: 512, y: 100),
        end: CGPoint(x: 512, y: 924),
        options: []
    )

    // Subtle radial glow behind speedometer
    let glowGradient = CGGradient(
        colorsSpace: cs,
        colors: [color(56, 189, 248, 0.24), color(52, 211, 153, 0.08), color(15, 23, 42, 0.0)] as CFArray,
        locations: [0.0, 0.45, 1.0]
    )!
    ctx.drawRadialGradient(
        glowGradient,
        startCenter: CGPoint(x: 512, y: 545),
        startRadius: 20,
        endCenter: CGPoint(x: 512, y: 545),
        endRadius: 380,
        options: []
    )

    // Speedometer geometry
    let center = CGPoint(x: 512, y: 535)
    let radius: CGFloat = 250
    let startAngle: CGFloat = 212 * .pi / 180.0
    let endAngle: CGFloat = -32 * .pi / 180.0

    // Background gauge track
    ctx.saveGState()
    let trackPath = CGMutablePath()
    trackPath.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
    ctx.addPath(trackPath)
    ctx.setStrokeColor(color(255, 255, 255, 0.12))
    ctx.setLineWidth(50)
    ctx.setLineCap(.round)
    ctx.strokePath()
    ctx.restoreGState()

    // Tick marks along outer rim
    for step in 0...8 {
        let frac = CGFloat(step) / 8.0
        let angle = startAngle - frac * (244.0 * .pi / 180.0)
        let innerR: CGFloat = radius - 52
        let outerR: CGFloat = radius - 38
        ctx.saveGState()
        ctx.move(to: CGPoint(x: center.x + cos(angle) * innerR, y: center.y + sin(angle) * innerR))
        ctx.addLine(to: CGPoint(x: center.x + cos(angle) * outerR, y: center.y + sin(angle) * outerR))
        ctx.setStrokeColor(color(255, 255, 255, step >= 5 ? 0.45 : 0.22))
        ctx.setLineWidth(step % 2 == 0 ? 7 : 4)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Active glowing gradient arc (from 212 deg clockwise to +22 deg)
    let activeEndAngle: CGFloat = 22 * .pi / 180.0
    let arcPath = CGMutablePath()
    arcPath.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: activeEndAngle, clockwise: true)
    let strokedArc = arcPath.copy(strokingWithWidth: 50, lineCap: .round, lineJoin: .round, miterLimit: 10)

    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 24, color: color(52, 211, 153, 0.45))
    ctx.addPath(strokedArc)
    ctx.clip()
    let arcGradient = CGGradient(
        colorsSpace: cs,
        colors: [color(59, 130, 246), color(34, 211, 238), color(52, 211, 153)] as CFArray,
        locations: [0.0, 0.5, 1.0]
    )!
    ctx.drawLinearGradient(
        arcGradient,
        start: CGPoint(x: center.x - radius, y: center.y - 120),
        end: CGPoint(x: center.x + radius, y: center.y + 180),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()

    // Subtle Clash proxy node triangle network at bottom center
    let topNode = center
    let leftNode = CGPoint(x: 382, y: 312)
    let rightNode = CGPoint(x: 642, y: 312)

    ctx.saveGState()
    ctx.setStrokeColor(color(125, 211, 252, 0.50))
    ctx.setLineWidth(11)
    ctx.setLineCap(.round)
    ctx.move(to: leftNode)
    ctx.addLine(to: topNode)
    ctx.addLine(to: rightNode)
    ctx.move(to: leftNode)
    ctx.addLine(to: rightNode)
    ctx.strokePath()
    ctx.restoreGState()

    for nodeCenter in [leftNode, rightNode] {
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 10, color: color(56, 189, 248, 0.45))
        ctx.setFillColor(color(224, 242, 254))
        ctx.fillEllipse(in: CGRect(x: nodeCenter.x - 24, y: nodeCenter.y - 24, width: 48, height: 48))
        ctx.setFillColor(color(14, 165, 233))
        ctx.fillEllipse(in: CGRect(x: nodeCenter.x - 11, y: nodeCenter.y - 11, width: 22, height: 22))
        ctx.restoreGState()
    }

    // Tapered Speedometer Needle pointing toward ~26 degrees
    let needleAngle: CGFloat = 26 * .pi / 180.0
    let needleLength: CGFloat = 188
    let tailLength: CGFloat = 34
    let perpAngle = needleAngle + .pi / 2.0

    let tip = CGPoint(x: center.x + cos(needleAngle) * needleLength, y: center.y + sin(needleAngle) * needleLength)
    let baseLeft = CGPoint(
        x: center.x - cos(needleAngle) * tailLength + cos(perpAngle) * 16,
        y: center.y - sin(needleAngle) * tailLength + sin(perpAngle) * 16
    )
    let baseRight = CGPoint(
        x: center.x - cos(needleAngle) * tailLength - cos(perpAngle) * 16,
        y: center.y - sin(needleAngle) * tailLength - sin(perpAngle) * 16
    )

    let needlePath = CGMutablePath()
    needlePath.move(to: baseLeft)
    needlePath.addLine(to: tip)
    needlePath.addLine(to: baseRight)
    needlePath.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 16, color: color(0, 0, 0, 0.45))
    ctx.addPath(needlePath)
    ctx.setFillColor(color(248, 250, 252))
    ctx.fillPath()
    ctx.restoreGState()

    // Central Hub
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: color(0, 0, 0, 0.35))
    ctx.setFillColor(color(248, 250, 252))
    ctx.fillEllipse(in: CGRect(x: center.x - 42, y: center.y - 42, width: 84, height: 84))
    ctx.setFillColor(color(16, 185, 129))
    ctx.fillEllipse(in: CGRect(x: center.x - 20, y: center.y - 20, width: 40, height: 40))
    ctx.restoreGState()

    // Crisp inner glass rim border
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.setStrokeColor(color(255, 255, 255, 0.14))
    ctx.setLineWidth(4)
    ctx.strokePath()
    ctx.restoreGState()

    ctx.restoreGState() // end tile clip
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let outputDir = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "Resources/AppIcon.iconset"

let fm = FileManager.default
try? fm.removeItem(atPath: outputDir)
try fm.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

let specs: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for spec in specs {
    let rep = renderIcon(pixelSize: spec.pixels, includeShadow: spec.pixels >= 64)
    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode \(spec.name)")
    }
    let url = URL(fileURLWithPath: outputDir).appendingPathComponent(spec.name)
    try pngData.write(to: url)
}

print("Generated iconset at \(outputDir)")
