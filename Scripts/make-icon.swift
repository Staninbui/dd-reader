#!/usr/bin/env swift
// Draws the DD Reader app icon and writes Resources/AppIcon.iconset + AppIcon.icns.
// Usage: swift Scripts/make-icon.swift
import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let resources = root.appendingPathComponent("Resources")
let iconset = resources.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Continuous-corner "squircle" close to the macOS icon grid shape.
func squircle(_ r: CGRect, radius: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let k = min(radius * 1.28195, min(r.width, r.height) / 2)
    let a = k / 1.28195
    func point(_ corner: CGPoint, _ dx: CGFloat, _ dy: CGFloat, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: corner.x + dx * x * a, y: corner.y + dy * y * a)
    }
    func corner(_ c: CGPoint, _ dx: CGFloat, _ dy: CGFloat, start: Bool) {
        // Apple-like corner made of three cubic segments, mirrored per corner.
        let pts: [CGPoint] = [
            point(c, dx, dy, 1.28195, 0), point(c, dx, dy, 0.91667, 0), point(c, dx, dy, 0.68440, 0),
            point(c, dx, dy, 0.47256, 0.07501), point(c, dx, dy, 0.27197, 0.14602),
            point(c, dx, dy, 0.14602, 0.27197), point(c, dx, dy, 0.07501, 0.47256),
            point(c, dx, dy, 0, 0.68440), point(c, dx, dy, 0, 0.91667), point(c, dx, dy, 0, 1.28195)
        ]
        let list = start ? pts : pts.reversed()
        if p.isEmpty { p.move(to: list[0]) } else { p.addLine(to: list[0]) }
        p.addCurve(to: list[3], control1: list[1], control2: list[2])
        p.addCurve(to: list[6], control1: list[4], control2: list[5])
        p.addCurve(to: list[9], control1: list[7], control2: list[8])
    }
    corner(CGPoint(x: r.minX, y: r.minY), 1, 1, start: true)
    corner(CGPoint(x: r.minX, y: r.maxY), 1, -1, start: false)
    corner(CGPoint(x: r.maxX, y: r.maxY), -1, -1, start: true)
    corner(CGPoint(x: r.maxX, y: r.minY), -1, 1, start: false)
    p.closeSubpath()
    return p
}

func capsule(_ ctx: CGContext, _ r: CGRect, _ fill: CGColor) {
    ctx.setFillColor(fill)
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil))
    ctx.fillPath()
}

/// All geometry is expressed on a 1024 canvas with a top-left origin.
func draw(_ ctx: CGContext, pixels: CGFloat) {
    let s = pixels / 1024
    ctx.translateBy(x: 0, y: pixels)
    ctx.scaleBy(x: s, y: -s)
    let small = pixels <= 32
    let medium = pixels > 32 && pixels <= 64

    // Body with soft drop shadow inside the transparent margin.
    let body = small ? CGRect(x: 64, y: 64, width: 896, height: 896) : CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = squircle(body, radius: body.width * 0.225)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * s), blur: 28 * s, color: color(0x000000, 0.32))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x1B2436))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let gradient = CGGradient(colorsSpace: space, colors: [color(0x2E3D5B), color(0x1B2436)] as CFArray,
                              locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: body.minY), end: CGPoint(x: 0, y: body.maxY), options: [])
    if !small {
        ctx.addPath(squircle(body.insetBy(dx: 10, dy: 10), radius: body.width * 0.215))
        ctx.setStrokeColor(color(0xFFFFFF, 0.13))
        ctx.setLineWidth(4)
        ctx.strokePath()
    }
    ctx.restoreGState()

    // Paper sheet with a folded corner.
    let paper = small ? CGRect(x: 208, y: 144, width: 608, height: 736) : CGRect(x: 274, y: 220, width: 476, height: 586)
    let fold: CGFloat = small ? 190 : 112
    let corner: CGFloat = small ? 56 : 30
    ctx.saveGState()
    if pixels >= 128 {
        ctx.translateBy(x: paper.midX, y: paper.midY)
        ctx.rotate(by: -3.2 * .pi / 180)
        ctx.translateBy(x: -paper.midX, y: -paper.midY)
    }
    let sheet = CGMutablePath()
    sheet.move(to: CGPoint(x: paper.minX + corner, y: paper.minY))
    sheet.addLine(to: CGPoint(x: paper.maxX - fold, y: paper.minY))
    sheet.addLine(to: CGPoint(x: paper.maxX, y: paper.minY + fold))
    sheet.addArc(tangent1End: CGPoint(x: paper.maxX, y: paper.maxY),
                 tangent2End: CGPoint(x: paper.minX, y: paper.maxY), radius: corner)
    sheet.addArc(tangent1End: CGPoint(x: paper.minX, y: paper.maxY),
                 tangent2End: CGPoint(x: paper.minX, y: paper.minY), radius: corner)
    sheet.addArc(tangent1End: CGPoint(x: paper.minX, y: paper.minY),
                 tangent2End: CGPoint(x: paper.maxX, y: paper.minY), radius: corner)
    sheet.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * s), blur: 34 * s, color: color(0x000000, 0.38))
    ctx.addPath(sheet)
    ctx.setFillColor(color(0xFAF8F3))
    ctx.fillPath()
    ctx.restoreGState()

    let flap = CGMutablePath()
    flap.move(to: CGPoint(x: paper.maxX - fold, y: paper.minY))
    flap.addLine(to: CGPoint(x: paper.maxX - fold, y: paper.minY + fold - corner))
    flap.addArc(tangent1End: CGPoint(x: paper.maxX - fold, y: paper.minY + fold),
                tangent2End: CGPoint(x: paper.maxX, y: paper.minY + fold), radius: corner)
    flap.addLine(to: CGPoint(x: paper.maxX, y: paper.minY + fold))
    flap.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: -4 * s, height: -6 * s), blur: 14 * s, color: color(0x000000, 0.22))
    ctx.addPath(flap)
    ctx.setFillColor(color(0xD98A55))
    ctx.fillPath()
    ctx.restoreGState()

    let ink = color(0x8D96A6)
    let soft = color(0xAEB6C2)
    let amber = color(0xF59E0B)
    if small {
        // Three thick rows per column so 16/32 px stay legible.
        for (i, y) in [CGFloat(380), 532, 684].enumerated() {
            if i == 1 {
                capsule(ctx, CGRect(x: 262, y: y - 14, width: 236, height: 112), amber)
            } else {
                capsule(ctx, CGRect(x: 272, y: y, width: 216, height: 80), ink)
            }
            capsule(ctx, CGRect(x: 540, y: y, width: 216, height: 80), ink)
        }
    } else {
        let h: CGFloat = medium ? 30 : 17
        let step: CGFloat = medium ? 68 : 40
        let count = medium ? 5 : 9
        let left = paper.minX + 50, right = paper.midX + 22
        let width = paper.width / 2 - 70
        capsule(ctx, CGRect(x: left, y: paper.minY + 62, width: width * 1.04, height: h * 1.45), color(0x6F798C))
        let top = paper.minY + 140
        let highlightRow = medium ? 2 : 3
        for row in 0..<count {
            let y = top + CGFloat(row) * step
            let last = row == count - 1
            if row == highlightRow {
                capsule(ctx, CGRect(x: left - 12, y: y - h * 0.75, width: width + 24, height: h * 2.5), amber)
                capsule(ctx, CGRect(x: left, y: y, width: width * 0.94, height: h), color(0x9A6410, 0.75))
            } else {
                capsule(ctx, CGRect(x: left, y: y, width: width * (last ? 0.66 : 1), height: h), soft)
            }
            capsule(ctx, CGRect(x: right, y: y - 24, width: width * (last || row == 3 ? 0.62 : 1), height: h),
                    row == 4 && !medium ? ink : soft)
        }
    }
    ctx.restoreGState()

    // Minimal silver reading lens over the highlighted line of the left column.
    guard pixels > 32 else { return }
    let center = CGPoint(x: 392, y: medium ? 492 : 486)
    let radius: CGFloat = medium ? 132 : 112
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 24 * s, color: color(0x000000, 0.34))
    let handle = CGMutablePath()
    handle.move(to: CGPoint(x: center.x + radius * 0.72, y: center.y + radius * 0.72))
    handle.addLine(to: CGPoint(x: center.x + radius * 1.36, y: center.y + radius * 1.36))
    ctx.addPath(handle)
    ctx.setStrokeColor(color(0xC9D0DA))
    ctx.setLineWidth(medium ? 58 : 38)
    ctx.setLineCap(.round)
    ctx.strokePath()
    ctx.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    ctx.setStrokeColor(color(0xDDE3EC))
    ctx.setLineWidth(medium ? 40 : 24)
    ctx.strokePath()
    ctx.restoreGState()
    ctx.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    ctx.setFillColor(color(0x9FC4F5, 0.16))
    ctx.fillPath()
    if !medium {
        ctx.addArc(center: center, radius: radius - 30, startAngle: .pi * 1.12, endAngle: .pi * 1.52, clockwise: false)
        ctx.setStrokeColor(color(0xFFFFFF, 0.85))
        ctx.setLineWidth(13)
        ctx.setLineCap(.round)
        ctx.strokePath()
    }
}

func png(pixels: Int) -> Data {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(ctx, pixels: CGFloat(pixels))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try png(pixels: size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(pixels: size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
try png(pixels: 1024).write(to: resources.appendingPathComponent("AppIcon-preview.png"))

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
print("Wrote \(resources.appendingPathComponent("AppIcon.icns").path)")
