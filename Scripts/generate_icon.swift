import AppKit

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let center = CGPoint(x: 512, y: 512)

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    let rgb = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: space, components: rgb + [alpha])!
}

func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
}

func sparkle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    for index in 0..<4 {
        let transform = CGAffineTransform(translationX: x, y: y)
            .scaledBy(x: radius, y: radius * 1.16)
            .rotated(by: CGFloat(index) * .pi / 2)
        if index == 0 { path.move(to: CGPoint(x: 1, y: 0), transform: transform) }
        path.addCurve(to: CGPoint(x: 0, y: 1), control1: CGPoint(x: 0.24, y: 0.14),
                      control2: CGPoint(x: 0.14, y: 0.24), transform: transform)
    }
    path.closeSubpath()
    return path
}

func render(_ pixels: Int) throws -> Data {
    let canvas = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                           bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    canvas.scaleBy(x: scale, y: scale)

    func shade(_ path: CGPath, _ colors: [CGColor],
               from: CGPoint = CGPoint(x: 512, y: 924), to: CGPoint = CGPoint(x: 512, y: 100)) {
        canvas.saveGState()
        canvas.addPath(path)
        canvas.clip()
        canvas.drawLinearGradient(gradient(colors), start: from, end: to,
                                  options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        canvas.restoreGState()
    }

    let tile = CGMutablePath()
    tile.move(to: CGPoint(x: 100, y: 512))
    for index in 0..<4 {
        let rotation = CGAffineTransform(translationX: 512, y: 512)
            .rotated(by: CGFloat(index) * .pi / 2)
        tile.addLine(to: CGPoint(x: -412, y: -137), transform: rotation)
        tile.addCurve(to: CGPoint(x: -137, y: -412), control1: CGPoint(x: -412, y: -354),
                      control2: CGPoint(x: -354, y: -412), transform: rotation)
        tile.addLine(to: CGPoint(x: 0, y: -412), transform: rotation)
    }
    tile.closeSubpath()
    shade(tile, [color(0x1B2030), color(0x0D1019)])
    canvas.addPath(tile)
    canvas.clip()
    canvas.drawRadialGradient(gradient([color(0x657AFF, 0.23), color(0x657AFF, 0)]),
                              startCenter: center, startRadius: 0, endCenter: center, endRadius: 407, options: [])
    shade(tile.copy(strokingWithWidth: 3, lineCap: .round, lineJoin: .round, miterLimit: 1),
          [color(0xFFFFFF, 0.52), color(0xB2C4FF, 0.13)])

    let arc = CGMutablePath()
    arc.addArc(center: center, radius: 276, startAngle: -42 * .pi / 180,
               endAngle: 222 * .pi / 180, clockwise: false)
    let ring = arc.copy(strokingWithWidth: 76, lineCap: .round, lineJoin: .round, miterLimit: 1)
    shade(ring, [color(0xE2E8F0), color(0x38BDF8), color(0x818CF8), color(0xC084FC)],
          from: CGPoint(x: 332, y: 774), to: CGPoint(x: 720, y: 296))

    canvas.setFillColor(color(0xFFFFFF))
    for star in [sparkle(562, 474, 146), sparkle(406, 605, 65), sparkle(493, 674, 33)] {
        canvas.addPath(star)
        canvas.fillPath()
    }
    let bitmap = NSBitmapImageRep(cgImage: canvas.makeImage()!)
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    return png
}

let files = FileManager.default
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconset = files.temporaryDirectory.appendingPathComponent("\(UUID()).iconset")
try files.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? files.removeItem(at: iconset) }
for directory in ["Resources", "docs/images"] {
    try files.createDirectory(at: root.appendingPathComponent(directory), withIntermediateDirectories: true)
}
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let png = try render(size * scale)
        try png.write(to: iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
        if size == 512 && scale == 1 {
            try png.write(to: root.appendingPathComponent("docs/images/app-icon.png"))
        }
    }
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
if iconutil.terminationStatus != 0 { throw CocoaError(.fileWriteUnknown) }
