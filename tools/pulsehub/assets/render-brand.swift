// Resolution-independent reconstruction of the approved six-module PulseHub mark.
// Coordinates are normalized to a 1024-point canvas, top-left origin.
import AppKit
import CoreGraphics
import Foundation

func rgba(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 255)/255, green: CGFloat((hex >> 8) & 255)/255,
            blue: CGFloat(hex & 255)/255, alpha: alpha)
}
func shape(_ build: (CGMutablePath) -> Void) -> CGPath {
    let p = CGMutablePath(); build(p); p.closeSubpath(); return p
}
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func gradient(_ ctx: CGContext, _ path: CGPath, _ top: UInt32, _ bottom: UInt32, edge: CGFloat = 0) {
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let bounds = path.boundingBoxOfPath
    let colors = [rgba(top), rgba(bottom)] as CFArray
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: pt(bounds.midX, bounds.minY), end: pt(bounds.midX, bounds.maxY), options: [])
    ctx.restoreGState()
    if edge > 0 {
        ctx.addPath(path); ctx.setStrokeColor(rgba(0xFFFFFF, 0.28)); ctx.setLineWidth(edge); ctx.strokePath()
    }
}
func diamond() -> CGPath {
    shape { p in
        p.move(to: pt(512, 96))
        p.addQuadCurve(to: pt(547, 108), control: pt(529, 96))
        p.addLine(to: pt(669, 190))
        p.addQuadCurve(to: pt(669, 249), control: pt(713, 220))
        p.addLine(to: pt(547, 331))
        p.addQuadCurve(to: pt(477, 331), control: pt(512, 355))
        p.addLine(to: pt(355, 249))
        p.addQuadCurve(to: pt(355, 190), control: pt(311, 220))
        p.addLine(to: pt(477, 108))
        p.addQuadCurve(to: pt(512, 96), control: pt(495, 96))
    }
}
func panel() -> CGPath {
    shape { p in
        p.move(to: pt(298, 239))
        p.addQuadCurve(to: pt(336, 240), control: pt(317, 226))
        p.addLine(to: pt(426, 299))
        p.addQuadCurve(to: pt(446, 335), control: pt(446, 311))
        p.addLine(to: pt(446, 406))
        p.addQuadCurve(to: pt(422, 444), control: pt(446, 433))
        p.addLine(to: pt(291, 497))
        p.addQuadCurve(to: pt(243, 466), control: pt(243, 516))
        p.addLine(to: pt(243, 307))
        p.addQuadCurve(to: pt(264, 263), control: pt(243, 279))
        p.addLine(to: pt(298, 239))
    }
}
func mark(_ ctx: CGContext) {
    let hub = shape { p in
        p.move(to: pt(512, 140)); p.addLine(to: pt(762, 300))
        p.addQuadCurve(to: pt(800, 359), control: pt(800, 320))
        p.addLine(to: pt(800, 665)); p.addQuadCurve(to: pt(762, 724), control: pt(800, 704))
        p.addLine(to: pt(512, 884)); p.addLine(to: pt(262, 724))
        p.addQuadCurve(to: pt(224, 665), control: pt(224, 704))
        p.addLine(to: pt(224, 359)); p.addQuadCurve(to: pt(262, 300), control: pt(224, 320))
    }
    gradient(ctx, hub, 0x174E88, 0x0B1E3A)
    let top = diamond(), left = panel()
    gradient(ctx, top, 0x75CCFF, 0x0A84FF, edge: 4)
    gradient(ctx, left, 0xB7A1FF, 0x7157D9, edge: 4)
    ctx.saveGState(); ctx.translateBy(x: 1024, y: 0); ctx.scaleBy(x: -1, y: 1)
    gradient(ctx, left, 0x63EAF3, 0x08B4D3, edge: 4)
    ctx.restoreGState()
    ctx.saveGState(); ctx.translateBy(x: 0, y: 1024); ctx.scaleBy(x: 1, y: -1)
    gradient(ctx, left, 0x9272E8, 0xC6A0FF, edge: 4)
    gradient(ctx, top, 0x2353DA, 0x50B9FF, edge: 4)
    ctx.restoreGState()
    ctx.saveGState(); ctx.translateBy(x: 1024, y: 1024); ctx.scaleBy(x: -1, y: -1)
    gradient(ctx, left, 0x20BA96, 0x77E9AF, edge: 4)
    ctx.restoreGState()
    let wave = CGMutablePath()
    wave.move(to: pt(270, 512)); wave.addLine(to: pt(449, 512))
    wave.addQuadCurve(to: pt(466, 500), control: pt(460, 512))
    wave.addLine(to: pt(503, 434)); wave.addQuadCurve(to: pt(514, 434), control: pt(509, 422))
    wave.addLine(to: pt(541, 580)); wave.addQuadCurve(to: pt(552, 581), control: pt(546, 593))
    wave.addLine(to: pt(576, 526)); wave.addQuadCurve(to: pt(594, 512), control: pt(582, 512))
    wave.addLine(to: pt(754, 512))
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 15, color: rgba(0x55C6FF, 0.8))
    ctx.addPath(wave); ctx.setStrokeColor(rgba(0xFFFFFF)); ctx.setLineWidth(13)
    ctx.setLineCap(.round); ctx.setLineJoin(.round); ctx.strokePath()
    ctx.restoreGState()
}
func render(size: Int, tile: Bool, to url: URL) throws {
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(size)/1024
    context.translateBy(x: 0, y: CGFloat(size)); context.scaleBy(x: scale, y: -scale)
    if tile {
        let frame = CGRect(x: 92, y: 92, width: 840, height: 840)
        let plate = CGPath(roundedRect: frame, cornerWidth: 192, cornerHeight: 192, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -8), blur: 27, color: rgba(0x0B1E3A, 0.25))
        context.addPath(plate); context.setFillColor(rgba(0xE8EEF8)); context.fillPath()
        context.restoreGState()
        gradient(context, plate, 0xF9FCFF, 0xCFDCF1, edge: 5)
        context.translateBy(x: 145, y: 145); context.scaleBy(x: 0.717, y: 0.717)
    } else {
        context.translateBy(x: -102, y: -102); context.scaleBy(x: 1.20, y: 1.20)
    }
    mark(context)
    let data = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    try data.write(to: url)
}
guard CommandLine.arguments.count == 3 else { fatalError("usage: render-brand ICONSET MARK_PNG") }
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let variants = [(16,1),(16,2),(32,1),(32,2),(128,1),(128,2),(256,1),(256,2),(512,1),(512,2)]
for (base, factor) in variants {
    let name = "icon_\(base)x\(base)\(factor == 2 ? "@2x" : "").png"
    try render(size: base * factor, tile: true, to: folder.appendingPathComponent(name))
}
try render(size: 512, tile: false, to: URL(fileURLWithPath: CommandLine.arguments[2]))
