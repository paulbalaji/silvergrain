// Render the six-blade mark from website/aperture.svg directly at each macOS icon size.
// xcrun swift Scripts/icon.swift .build/Silvergrain.iconset
import CoreGraphics
import Foundation
import ImageIO

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func ink(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
    let channels = [16, 8, 0].map { CGFloat(rgb >> $0 & 255) / 255 }
    return CGColor(colorSpace: space, components: channels + [alpha])!
}

func render(_ pixels: Int) -> CGImage {
    let g = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    g.translateBy(x: CGFloat(pixels) / 2, y: CGFloat(pixels) / 2)
    g.scaleBy(x: scale, y: -scale)
    func circle(_ r: CGFloat) -> CGRect { CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r) }
    func shade(_ path: CGPath, _ colors: [CGColor], _ radius: CGFloat) {
        g.saveGState()
        g.addPath(path)
        g.clip()
        g.drawLinearGradient(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!,
                             start: CGPoint(x: -radius * 0.3, y: -radius),
                             end: CGPoint(x: radius * 0.3, y: radius),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        g.restoreGState()
    }

    // An 824-point body centred on a transparent 1024-point canvas.
    let body = CGMutablePath()
    body.move(to: CGPoint(x: -142, y: -412))
    for i in 0..<4 {
        let turn = CGAffineTransform(rotationAngle: .pi / 2 * CGFloat(i))
        body.addLine(to: CGPoint(x: 142, y: -412), transform: turn)
        body.addCurve(to: CGPoint(x: 358, y: -358), control1: CGPoint(x: 246, y: -412),
                      control2: CGPoint(x: 304, y: -412), transform: turn)
        body.addCurve(to: CGPoint(x: 412, y: -142), control1: CGPoint(x: 412, y: -304),
                      control2: CGPoint(x: 412, y: -246), transform: turn)
    }
    body.closeSubpath()
    g.saveGState()
    g.setShadow(offset: CGSize(width: 0, height: -11 * scale), blur: 22 * scale, color: ink(0x000000, 0.35))
    g.addPath(body)
    g.fillPath()
    g.restoreGState()
    shade(body, [ink(0x504f4a), ink(0x262724), ink(0x141513)], 412)
    if pixels >= 64 {
        shade(body.copy(strokingWithWidth: 4, lineCap: .round, lineJoin: .round, miterLimit: 1),
              [ink(0xffffff, 0.47), ink(0xffffff, 0.06), ink(0x000000, 0.4)], 412)
        shade(CGPath(ellipseIn: circle(356), transform: nil), [ink(0x10110f), ink(0x474742)], 356)
        shade(CGPath(ellipseIn: circle(350), transform: nil), [ink(0x20211f), ink(0x10100e)], 350)
    }

    // Keep the aperture and its copper centre legible at Finder list sizes.
    let mark = CGMutablePath()
    mark.addEllipse(in: circle(310))
    for i in 0..<6 {
        let turn = CGAffineTransform(rotationAngle: .pi / 3 * CGFloat(i))
        mark.move(to: CGPoint(x: -80, y: -80 * sqrt(3)), transform: turn)
        mark.addLine(to: CGPoint(x: 278, y: -80 * sqrt(3)), transform: turn)
    }
    let stroke = max(38, 0.94 / scale)
    let blades = mark.copy(strokingWithWidth: stroke, lineCap: .butt, lineJoin: .round, miterLimit: 1)
    shade(blades, [ink(0xfffdf5), ink(0xf6f4ef), ink(0xdedbd1)], 310)
    let centre: CGFloat = pixels <= 32 ? 94 : 80
    shade(CGPath(ellipseIn: circle(centre), transform: nil), [ink(0xffbd77), ink(0xff9955), ink(0xf47737)], centre)
    return g.makeImage()!
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for factor in 1...2 {
        let name = "icon_\(size)x\(size)\(factor == 2 ? "@2x" : "").png"
        let file = folder.appending(path: name)
        guard let output = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil)
        else { fatalError("Cannot create \(name)") }
        CGImageDestinationAddImage(output, render(size * factor), nil)
        guard CGImageDestinationFinalize(output) else { fatalError("Cannot write \(name)") }
    }
}
