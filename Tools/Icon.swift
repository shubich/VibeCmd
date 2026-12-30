import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func color(_ rgb: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}

func tile(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat,
          _ colors: [Int], angle: CGFloat = -70) {
    let path = NSBezierPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                            xRadius: radius, yRadius: radius)
    NSGradient(colors: colors.map(color))!.draw(in: path, angle: angle)
    NSColor.white.withAlphaComponent(0.25).setStroke()
    path.lineWidth = 4
    path.stroke()
}

func draw() {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
    shadow.shadowBlurRadius = 28
    shadow.shadowOffset = NSSize(width: 0, height: -16)
    shadow.set()
    color(0x17154a).setFill()
    NSBezierPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), xRadius: 184, yRadius: 184).fill()
    NSGraphicsContext.restoreGraphicsState()
    tile(100, 100, 824, 824, 184, [0x4241a2, 0x16183e, 0x100d26])
    tile(194, 537, 254, 218, 55, [0xc1fff7, 0x23d5dc])
    tile(194, 288, 636, 412, 62, [0xb8f8ff, 0x8d87ff], angle: 0)
    tile(178, 265, 318, 383, 56, [0x62ffe6, 0x00bada, 0x0874ee])
    tile(528, 265, 318, 383, 56, [0xb2aaff, 0x8060ff, 0x5330da])
    for side: CGFloat in [-1, 1] {
        let path = NSBezierPath()
        path.move(to: CGPoint(x: 512 + side * 202, y: 534))
        path.line(to: CGPoint(x: 512 + side * 124, y: 456))
        path.line(to: CGPoint(x: 512 + side * 202, y: 378))
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.lineWidth = 43
        NSColor.white.setStroke()
        path.stroke()
    }
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let factor = CGFloat(pixels) / 1024
        NSGraphicsContext.current!.cgContext.scaleBy(x: factor, y: factor)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}
