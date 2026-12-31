import Foundation
import CoreGraphics
import ImageIO

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift scripts/render_icon.swift <output-png-path>\n", stderr)
    exit(1)
}

let outputPath = CommandLine.arguments[1]
let width = 1024
let height = 1024

guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
    fputs("ERROR: Failed to create sRGB color space\n", stderr)
    exit(1)
}

let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
guard let ctx = CGContext(
    data: nil,
    width: width,
    height: height,
    bitsPerComponent: 8,
    bytesPerRow: width * 4,
    space: colorSpace,
    bitmapInfo: bitmapInfo
) else {
    fputs("ERROR: Failed to allocate 1024x1024 RGBA CGContext\n", stderr)
    exit(1)
}

ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)
ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))

func rgb(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(colorSpace: colorSpace, components: [r, g, b, alpha])!
}

let colYellow = rgb(0xFFE01B)
let colGreen = rgb(0x00A33E)
let colCream = rgb(0xFFF8D6)
let colCoral = rgb(0xFF6A4D)
let colInk = rgb(0x141414)
let colShadow = CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.22])!

func makeSquirclePath(cx: CGFloat, cy: CGFloat, half: CGFloat, n: CGFloat, segments: Int) -> CGPath {
    let path = CGMutablePath()
    let exp = 2.0 / n
    for i in 0..<segments {
        let t = (CGFloat(i) / CGFloat(segments)) * 2.0 * CGFloat.pi
        let ct = cos(t)
        let st = sin(t)
        let x = cx + half * (ct >= 0 ? 1.0 : -1.0) * pow(abs(ct), exp)
        let y = cy + half * (st >= 0 ? 1.0 : -1.0) * pow(abs(st), exp)
        if i == 0 {
            path.move(to: CGPoint(x: x, y: y))
        } else {
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }
    path.closeSubpath()
    return path
}

let squircleOuter = makeSquirclePath(cx: 512.0, cy: 512.0, half: 412.0, n: 5.0, segments: 512)
let squircleBorder = makeSquirclePath(cx: 512.0, cy: 512.0, half: 405.0, n: 5.0, segments: 512)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 22, color: colShadow)
ctx.addPath(squircleOuter)
ctx.setFillColor(colYellow)
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(squircleBorder)
ctx.setStrokeColor(colInk)
ctx.setLineWidth(14.0)
ctx.setLineJoin(.round)
ctx.strokePath()
ctx.restoreGState()

let emblemSize: CGFloat = 680.0
let boxX: CGFloat = (1024.0 - emblemSize) * 0.5
let boxY: CGFloat = (1024.0 - emblemSize) * 0.5 + 6.0
let s: CGFloat = emblemSize / 48.0
let sw: CGFloat = 2.2 * s
let cx: CGFloat = boxX + emblemSize * 0.5

func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
    let px = boxX + (x / 48.0) * emblemSize
    let pyDown = boxY + (y / 48.0) * emblemSize
    return CGPoint(x: px, y: 1024.0 - pyDown)
}

func fromDown(_ x: CGFloat, _ yDown: CGFloat) -> CGPoint {
    return CGPoint(x: x, y: 1024.0 - yDown)
}

let leafPath = CGMutablePath()
leafPath.move(to: pt(24.5, 6.0))
leafPath.addLine(to: pt(30.5, 3.6))
leafPath.addLine(to: pt(36.0, 8.0))
leafPath.addLine(to: pt(29.0, 9.6))
leafPath.closeSubpath()

ctx.saveGState()
ctx.addPath(leafPath)
ctx.setFillColor(colGreen)
ctx.fillPath()
ctx.addPath(leafPath)
ctx.setStrokeColor(colInk)
ctx.setLineWidth(sw * 0.85)
ctx.setLineJoin(.round)
ctx.setLineCap(.round)
ctx.strokePath()
ctx.restoreGState()

func makePearPath(cyUnits: CGFloat, ryUnits: CGFloat, rxTopUnits: CGFloat, rxBotUnits: CGFloat, segments: Int) -> CGPath {
    let path = CGMutablePath()
    let ry = ryUnits * s
    let rxTop = rxTopUnits * s
    let rxBot = rxBotUnits * s
    let cyDown = boxY + cyUnits * s
    for i in 0..<segments {
        let t = (CGFloat(i) / CGFloat(segments)) * 2.0 * CGFloat.pi
        let sn = sin(t)
        let cs = cos(t)
        let blend = min(max((sn + 1.0) * 0.5, 0.0), 1.0)
        let rx = rxTop + (rxBot - rxTop) * blend
        let p = fromDown(cx + cs * rx, cyDown + sn * ry)
        if i == 0 {
            path.move(to: p)
        } else {
            path.addLine(to: p)
        }
    }
    path.closeSubpath()
    return path
}

let outerPear = makePearPath(cyUnits: 25.8, ryUnits: 17.5, rxTopUnits: 9.2, rxBotUnits: 14.0, segments: 256)
let innerFlesh = makePearPath(cyUnits: 26.2, ryUnits: 13.6, rxTopUnits: 6.5, rxBotUnits: 10.6, segments: 256)

ctx.saveGState()
ctx.addPath(outerPear)
ctx.setFillColor(colGreen)
ctx.fillPath()

ctx.addPath(innerFlesh)
ctx.setFillColor(colCream)
ctx.fillPath()

ctx.addPath(outerPear)
ctx.setStrokeColor(colInk)
ctx.setLineWidth(sw)
ctx.setLineJoin(.round)
ctx.strokePath()
ctx.restoreGState()

let pitCyDown = boxY + 30.5 * s
let pitRx = 5.4 * s
let pitRy = 6.0 * s
let pitCenter = fromDown(cx, pitCyDown)
let pitRect = CGRect(
    x: pitCenter.x - pitRx,
    y: pitCenter.y - pitRy,
    width: pitRx * 2.0,
    height: pitRy * 2.0
)

ctx.saveGState()
ctx.setFillColor(colCoral)
ctx.fillEllipse(in: pitRect)
ctx.setStrokeColor(colInk)
ctx.setLineWidth(sw * 0.9)
ctx.strokeEllipse(in: pitRect)
ctx.restoreGState()

guard let cgImage = ctx.makeImage() else {
    fputs("ERROR: Failed to materialize CGImage from context\n", stderr)
    exit(1)
}

let url = URL(fileURLWithPath: outputPath)
let pngType = "public.png" as CFString
guard let dest = CGImageDestinationCreateWithURL(url as CFURL, pngType, 1, nil) else {
    fputs("ERROR: Failed to create PNG image destination at \(outputPath)\n", stderr)
    exit(1)
}
CGImageDestinationAddImage(dest, cgImage, nil)
guard CGImageDestinationFinalize(dest) else {
    fputs("ERROR: Failed to finalize PNG write at \(outputPath)\n", stderr)
    exit(1)
}
