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

func catmullRomClosedPath(_ points: [CGPoint]) -> CGPath {
    let path = CGMutablePath()
    let count = points.count
    guard count >= 3 else { return path }
    path.move(to: points[0])
    for i in 0..<count {
        let p0 = points[(i - 1 + count) % count]
        let p1 = points[i]
        let p2 = points[(i + 1) % count]
        let p3 = points[(i + 2) % count]
        let c1 = CGPoint(
            x: p1.x + (p2.x - p0.x) / 6.0,
            y: p1.y + (p2.y - p0.y) / 6.0
        )
        let c2 = CGPoint(
            x: p2.x - (p3.x - p1.x) / 6.0,
            y: p2.y - (p3.y - p1.y) / 6.0
        )
        path.addCurve(to: p2, control1: c1, control2: c2)
    }
    path.closeSubpath()
    return path
}

func makeSquirclePoints(cx: CGFloat, cy: CGFloat, half: CGFloat, n: CGFloat, count: Int) -> [CGPoint] {
    let exp = 2.0 / n
    var pts: [CGPoint] = []
    pts.reserveCapacity(count)
    for i in 0..<count {
        let t = (CGFloat(i) / CGFloat(count)) * 2.0 * CGFloat.pi
        let ct = cos(t)
        let st = sin(t)
        let x = cx + half * (ct >= 0 ? 1.0 : -1.0) * pow(abs(ct), exp)
        let y = cy + half * (st >= 0 ? 1.0 : -1.0) * pow(abs(st), exp)
        pts.append(CGPoint(x: x, y: y))
    }
    return pts
}

let squircleOuter = catmullRomClosedPath(makeSquirclePoints(cx: 512.0, cy: 512.0, half: 412.0, n: 5.0, count: 64))
let squircleInner = catmullRomClosedPath(makeSquirclePoints(cx: 512.0, cy: 512.0, half: 398.0, n: 5.0, count: 64))

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 22, color: colShadow)
ctx.addPath(squircleOuter)
ctx.setFillColor(colInk)
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(squircleInner)
ctx.setFillColor(colYellow)
ctx.fillPath()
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

func makePearPoint(_ t: CGFloat, cyUnits: CGFloat, ryUnits: CGFloat, rxTopUnits: CGFloat, rxBotUnits: CGFloat) -> CGPoint {
    let ry = ryUnits * s
    let rxTop = rxTopUnits * s
    let rxBot = rxBotUnits * s
    let cyDown = boxY + cyUnits * s
    let sn = sin(t)
    let cs = cos(t)
    let blend = min(max((sn + 1.0) * 0.5, 0.0), 1.0)
    let rx = rxTop + (rxBot - rxTop) * blend
    return fromDown(cx + cs * rx, cyDown + sn * ry)
}

func makePearPath(cyUnits: CGFloat, ryUnits: CGFloat, rxTopUnits: CGFloat, rxBotUnits: CGFloat, count: Int) -> CGPath {
    var pts: [CGPoint] = []
    pts.reserveCapacity(count)
    for i in 0..<count {
        let t = (CGFloat(i) / CGFloat(count)) * 2.0 * CGFloat.pi
        pts.append(makePearPoint(t, cyUnits: cyUnits, ryUnits: ryUnits, rxTopUnits: rxTopUnits, rxBotUnits: rxBotUnits))
    }
    return catmullRomClosedPath(pts)
}

func makeOffsetPearPath(cyUnits: CGFloat, ryUnits: CGFloat, rxTopUnits: CGFloat, rxBotUnits: CGFloat, offset: CGFloat, count: Int) -> CGPath {
    let eps: CGFloat = 0.002
    var pts: [CGPoint] = []
    pts.reserveCapacity(count)
    for i in 0..<count {
        let t = (CGFloat(i) / CGFloat(count)) * 2.0 * CGFloat.pi
        let p = makePearPoint(t, cyUnits: cyUnits, ryUnits: ryUnits, rxTopUnits: rxTopUnits, rxBotUnits: rxBotUnits)
        let pPrev = makePearPoint(t - eps, cyUnits: cyUnits, ryUnits: ryUnits, rxTopUnits: rxTopUnits, rxBotUnits: rxBotUnits)
        let pNext = makePearPoint(t + eps, cyUnits: cyUnits, ryUnits: ryUnits, rxTopUnits: rxTopUnits, rxBotUnits: rxBotUnits)
        let tx = pNext.x - pPrev.x
        let ty = pNext.y - pPrev.y
        let tLen = hypot(tx, ty)
        guard tLen > 0 else {
            pts.append(p)
            continue
        }
        let nx = -ty / tLen
        let ny = tx / tLen
        pts.append(CGPoint(x: p.x + nx * offset, y: p.y + ny * offset))
    }
    return catmullRomClosedPath(pts)
}

func makeLeafPath() -> CGPath {
    let base = pt(24.0, 8.6)
    let tip = pt(36.2, 5.1)
    let upperC1 = pt(25.2, 3.0)
    let upperC2 = pt(31.8, 2.0)
    let lowerC1 = pt(33.2, 9.6)
    let lowerC2 = pt(28.0, 10.6)

    let path = CGMutablePath()
    path.move(to: base)
    path.addCurve(to: tip, control1: upperC1, control2: upperC2)
    path.addCurve(to: base, control1: lowerC1, control2: lowerC2)
    path.closeSubpath()
    return path
}

let leafInkWidth = sw * 0.85
let leafShape = makeLeafPath()

ctx.saveGState()
ctx.addPath(leafShape)
ctx.setFillColor(colInk)
ctx.setStrokeColor(colInk)
ctx.setLineWidth(leafInkWidth)
ctx.setLineJoin(.round)
ctx.setLineCap(.round)
ctx.drawPath(using: .fillStroke)
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(leafShape)
ctx.setFillColor(colGreen)
ctx.fillPath()
ctx.restoreGState()

let outerPearInk = makeOffsetPearPath(cyUnits: 25.8, ryUnits: 17.5, rxTopUnits: 9.2, rxBotUnits: 14.0, offset: sw * 0.5, count: 48)
let outerPearGreen = makeOffsetPearPath(cyUnits: 25.8, ryUnits: 17.5, rxTopUnits: 9.2, rxBotUnits: 14.0, offset: -sw * 0.5, count: 48)
let innerFlesh = makePearPath(cyUnits: 26.2, ryUnits: 13.6, rxTopUnits: 6.5, rxBotUnits: 10.6, count: 48)

ctx.saveGState()
ctx.addPath(outerPearInk)
ctx.setFillColor(colInk)
ctx.fillPath()

ctx.addPath(outerPearGreen)
ctx.setFillColor(colGreen)
ctx.fillPath()

ctx.addPath(innerFlesh)
ctx.setFillColor(colCream)
ctx.fillPath()
ctx.restoreGState()

let pitCyDown = boxY + 30.5 * s
let pitRx = 5.4 * s
let pitRy = 6.0 * s
let pitInkSw = sw * 0.9
let pitCenter = fromDown(cx, pitCyDown)
let pitOuterRect = CGRect(
    x: pitCenter.x - (pitRx + pitInkSw * 0.5),
    y: pitCenter.y - (pitRy + pitInkSw * 0.5),
    width: (pitRx + pitInkSw * 0.5) * 2.0,
    height: (pitRy + pitInkSw * 0.5) * 2.0
)
let pitInnerRect = CGRect(
    x: pitCenter.x - (pitRx - pitInkSw * 0.5),
    y: pitCenter.y - (pitRy - pitInkSw * 0.5),
    width: (pitRx - pitInkSw * 0.5) * 2.0,
    height: (pitRy - pitInkSw * 0.5) * 2.0
)

ctx.saveGState()
ctx.setFillColor(colInk)
ctx.fillEllipse(in: pitOuterRect)
ctx.setFillColor(colCoral)
ctx.fillEllipse(in: pitInnerRect)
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
