import AppKit
import CoreGraphics
import Foundation

// Usage: swift scripts/generate_icon.swift <output.icns> [preview-256.png]
let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: generate_icon.swift <output.icns> [preview.png]\n", stderr)
    exit(1)
}

let outputICNSURL = URL(fileURLWithPath: args[1])
let previewURL = args.count >= 3 ? URL(fileURLWithPath: args[2]) : nil

try FileManager.default.createDirectory(at: outputICNSURL.deletingLastPathComponent(), withIntermediateDirectories: true)

func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

func renderIcon(pointSize: Int, scale: Int) -> Data? {
    let s = CGFloat(pointSize)
    let pixels = pointSize * scale
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        return nil
    }
    // Setting logical size in points ensures @2x PNGs carry 144 DPI metadata required by iconutil.
    rep.size = NSSize(width: s, height: s)

    NSGraphicsContext.saveGraphicsState()
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        NSGraphicsContext.restoreGraphicsState()
        return nil
    }
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // 1. Standard macOS squircle inset with soft drop shadow
    let inset = s * 0.085
    let bodyRect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = bodyRect.width * 0.225
    let squirclePath = NSBezierPath(roundedRect: bodyRect, xRadius: cornerRadius, yRadius: cornerRadius)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.045,
        color: color(0x000000, alpha: 0.42).cgColor
    )
    color(0x131B2E).setFill()
    squirclePath.fill()
    ctx.restoreGState()

    // 2. Deep midnight-to-indigo-slate vertical gradient background
    ctx.saveGState()
    squirclePath.addClip()
    let bgGradient = NSGradient(colorsAndLocations:
        (color(0x1E2A4A), 0.0),
        (color(0x151E34), 0.55),
        (color(0x0E1525), 1.0)
    )
    // NSGradient angle 270 draws top -> bottom in AppKit coordinates
    bgGradient?.draw(in: squirclePath, angle: 270)

    // Subtle radial glow behind the disk donut
    let center = CGPoint(x: s * 0.5, y: s * 0.52)
    if let glow = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            color(0x3B82F6, alpha: 0.24).cgColor,
            color(0x5E5CE6, alpha: 0.10).cgColor,
            color(0x0E1525, alpha: 0.0).cgColor,
        ] as CFArray,
        locations: [0.0, 0.55, 1.0]
    ) {
        ctx.drawRadialGradient(
            glow,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: bodyRect.width * 0.55,
            options: []
        )
    }

    // Subtle top specular highlight band
    let topShineRect = NSRect(x: bodyRect.minX, y: bodyRect.midY, width: bodyRect.width, height: bodyRect.height * 0.5)
    let shineGradient = NSGradient(starting: color(0xFFFFFF, alpha: 0.08), ending: color(0xFFFFFF, alpha: 0.0))
    shineGradient?.draw(in: topShineRect, angle: 270)
    ctx.restoreGState()

    // Crisp translucent inner border highlight
    let borderPath = NSBezierPath(roundedRect: bodyRect.insetBy(dx: s * 0.004, dy: s * 0.004), xRadius: cornerRadius, yRadius: cornerRadius)
    borderPath.lineWidth = max(1.0, s * 0.009)
    color(0xFFFFFF, alpha: 0.14).setStroke()
    borderPath.stroke()

    // 3. Multi-segment disk space donut ring
    let ringRadius = bodyRect.width * 0.305
    let ringWidth = bodyRect.width * 0.135

    // Dark recessed track behind segments
    let trackPath = NSBezierPath()
    trackPath.appendArc(withCenter: center, radius: ringRadius, startAngle: 0, endAngle: 360, clockwise: false)
    trackPath.lineWidth = ringWidth + max(1.0, s * 0.012)
    color(0x0B101D, alpha: 0.85).setStroke()
    trackPath.stroke()

    // Category segments summing to 100%, clockwise from top (90 deg in AppKit coords)
    let segments: [(fraction: CGFloat, hexStart: UInt32, hexEnd: UInt32)] = [
        (0.36, 0x0A84FF, 0x38A3FF), // Documents / Blue
        (0.24, 0xFF375F, 0xFF6482), // Videos / Coral
        (0.18, 0xFF9F0A, 0xFFB84D), // Images / Amber
        (0.12, 0xBF5AF2, 0xD284FF), // Audio / Purple
        (0.10, 0x32D74B, 0x5EE875), // Code & Dev / Green
    ]
    let gapDegrees: CGFloat = 6.0
    var cursorAngle: CGFloat = 90.0

    for seg in segments {
        let sweep = seg.fraction * 360.0
        let startDeg = cursorAngle - gapDegrees * 0.5
        let endDeg = cursorAngle - sweep + gapDegrees * 0.5
        cursorAngle -= sweep

        guard startDeg > endDeg else { continue }

        ctx.saveGState()
        let arcPath = CGMutablePath()
        arcPath.addArc(
            center: center,
            radius: ringRadius,
            startAngle: startDeg * .pi / 180.0,
            endAngle: endDeg * .pi / 180.0,
            clockwise: true
        )
        let stroked = arcPath.copy(
            strokingWithWidth: ringWidth,
            lineCap: .butt,
            lineJoin: .miter,
            miterLimit: 10
        )
        ctx.addPath(stroked)
        ctx.clip()

        let startPt = CGPoint(
            x: center.x + cos(startDeg * .pi / 180.0) * ringRadius,
            y: center.y + sin(startDeg * .pi / 180.0) * ringRadius
        )
        let endPt = CGPoint(
            x: center.x + cos(endDeg * .pi / 180.0) * ringRadius,
            y: center.y + sin(endDeg * .pi / 180.0) * ringRadius
        )
        if let grad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [color(seg.hexStart).cgColor, color(seg.hexEnd).cgColor] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(grad, start: startPt, end: endPt, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        ctx.restoreGState()
    }

    // 4. Inner luminous disk hub
    let hubRadius = ringRadius - ringWidth * 0.66
    let hubRect = NSRect(x: center.x - hubRadius, y: center.y - hubRadius, width: hubRadius * 2, height: hubRadius * 2)
    let hubPath = NSBezierPath(ovalIn: hubRect)
    color(0x162038, alpha: 0.92).setFill()
    hubPath.fill()
    hubPath.lineWidth = max(1.0, s * 0.01)
    color(0xFFFFFF, alpha: 0.16).setStroke()
    hubPath.stroke()

    // Subtle concentric SSD platter ring inside hub
    let innerRingR = hubRadius * 0.48
    let innerRingRect = NSRect(x: center.x - innerRingR, y: center.y - innerRingR, width: innerRingR * 2, height: innerRingR * 2)
    let innerRing = NSBezierPath(ovalIn: innerRingRect)
    innerRing.lineWidth = max(0.75, s * 0.012)
    color(0x93C5FD, alpha: 0.35).setStroke()
    innerRing.stroke()

    let spindleR = hubRadius * 0.18
    let spindlePath = NSBezierPath(ovalIn: NSRect(x: center.x - spindleR, y: center.y - spindleR, width: spindleR * 2, height: spindleR * 2))
    color(0xE0F2FE, alpha: 0.72).setFill()
    spindlePath.fill()

    // 5. Emerald Read-Only Safety Shield Badge (bottom-right)
    let shieldW = bodyRect.width * 0.30
    let shieldH = shieldW * 1.14
    let shieldCenter = CGPoint(x: bodyRect.maxX - shieldW * 0.68, y: bodyRect.minY + shieldH * 0.64)

    func makeShieldPath(width w: CGFloat, height h: CGFloat, center c: CGPoint) -> NSBezierPath {
        let p = NSBezierPath()
        let top = c.y + h * 0.50
        let shoulderY = c.y + h * 0.30
        let midY = c.y - h * 0.05
        let bottom = c.y - h * 0.50
        let halfW = w * 0.50

        p.move(to: NSPoint(x: c.x, y: top))
        p.curve(
            to: NSPoint(x: c.x + halfW, y: shoulderY),
            controlPoint1: NSPoint(x: c.x + halfW * 0.42, y: top - h * 0.02),
            controlPoint2: NSPoint(x: c.x + halfW * 0.78, y: shoulderY + h * 0.09)
        )
        p.line(to: NSPoint(x: c.x + halfW, y: midY))
        p.curve(
            to: NSPoint(x: c.x, y: bottom),
            controlPoint1: NSPoint(x: c.x + halfW, y: bottom + h * 0.25),
            controlPoint2: NSPoint(x: c.x + halfW * 0.48, y: bottom + h * 0.09)
        )
        p.curve(
            to: NSPoint(x: c.x - halfW, y: midY),
            controlPoint1: NSPoint(x: c.x - halfW * 0.48, y: bottom + h * 0.09),
            controlPoint2: NSPoint(x: c.x - halfW, y: bottom + h * 0.25)
        )
        p.line(to: NSPoint(x: c.x - halfW, y: shoulderY))
        p.curve(
            to: NSPoint(x: c.x, y: top),
            controlPoint1: NSPoint(x: c.x - halfW * 0.78, y: shoulderY + h * 0.09),
            controlPoint2: NSPoint(x: c.x - halfW * 0.42, y: top - h * 0.02)
        )
        p.close()
        return p
    }

    let shieldPath = makeShieldPath(width: shieldW, height: shieldH, center: shieldCenter)

    // Shield drop shadow
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.012),
        blur: s * 0.032,
        color: color(0x000000, alpha: 0.48).cgColor
    )
    color(0x16A34A).setFill()
    shieldPath.fill()
    ctx.restoreGState()

    // Shield gradient fill
    let shieldGrad = NSGradient(starting: color(0x34D399), ending: color(0x16A34A))
    shieldGrad?.draw(in: shieldPath, angle: 270)

    // Crisp outer rim on shield
    shieldPath.lineWidth = max(1.2, s * 0.018)
    color(0xFFFFFF, alpha: 0.92).setStroke()
    shieldPath.stroke()

    // White checkmark inside shield
    let check = NSBezierPath()
    check.move(to: NSPoint(x: shieldCenter.x - shieldW * 0.20, y: shieldCenter.y + shieldH * 0.01))
    check.line(to: NSPoint(x: shieldCenter.x - shieldW * 0.04, y: shieldCenter.y - shieldH * 0.14))
    check.line(to: NSPoint(x: shieldCenter.x + shieldW * 0.23, y: shieldCenter.y + shieldH * 0.16))
    check.lineWidth = max(1.5, shieldW * 0.115)
    check.lineCapStyle = .round
    check.lineJoinStyle = .round
    color(0xFFFFFF, alpha: 0.98).setStroke()
    check.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

// Standard Apple ICNS container chunks carrying raw PNG payloads.
let icnsChunks: [(fourCC: String, pointSize: Int, scale: Int)] = [
    ("icp4", 16, 1),   // 16x16
    ("ic11", 16, 2),   // 16x16@2x (32px)
    ("icp5", 32, 1),   // 32x32
    ("ic12", 32, 2),   // 32x32@2x (64px)
    ("icp6", 64, 1),   // 64x64
    ("ic07", 128, 1),  // 128x128
    ("ic13", 128, 2),  // 128x128@2x (256px)
    ("ic08", 256, 1),  // 256x256
    ("ic14", 256, 2),  // 256x256@2x (512px)
    ("ic09", 512, 1),  // 512x512
    ("ic10", 512, 2),  // 512x512@2x (1024px)
]

var bodyData = Data()
for spec in icnsChunks {
    guard let png = renderIcon(pointSize: spec.pointSize, scale: spec.scale) else {
        fputs("ERROR: Failed to render chunk \(spec.fourCC)\n", stderr)
        exit(1)
    }
    bodyData.append(contentsOf: spec.fourCC.utf8)
    var chunkLength = UInt32(8 + png.count).bigEndian
    withUnsafeBytes(of: &chunkLength) { bodyData.append(contentsOf: $0) }
    bodyData.append(png)
}

var icnsData = Data()
icnsData.append(contentsOf: "icns".utf8)
var totalLength = UInt32(8 + bodyData.count).bigEndian
withUnsafeBytes(of: &totalLength) { icnsData.append(contentsOf: $0) }
icnsData.append(bodyData)

try icnsData.write(to: outputICNSURL, options: [.atomic])

if let previewURL {
    try FileManager.default.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let previewPNG = renderIcon(pointSize: 256, scale: 1) else {
        fputs("ERROR: Failed to render preview PNG\n", stderr)
        exit(1)
    }
    try previewPNG.write(to: previewURL, options: [.atomic])
}

print("Generated ICNS at \(outputICNSURL.path) (\(icnsData.count) bytes)")
