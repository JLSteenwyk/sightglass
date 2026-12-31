import AppKit

// Draws the app icon: the panel's tick gauge on a deep teal tile. Usage: icon <output.iconset folder>

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func draw() {
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186)
    NSGradient(starting: color(0x0A3C45), ending: color(0x12707A))!.draw(in: shape, angle: 90)

    // Seven ticks, four and a half of them lit: a little over half a tank.
    let count = 7, width = 62.0, gap = 30.0, height = 380.0, lit = 4.5
    let left = 512 - (Double(count) * width + Double(count - 1) * gap) / 2
    for i in 0..<count {
        let tick = NSRect(x: left + Double(i) * (width + gap), y: 512 - height / 2, width: width, height: height)
        let path = NSBezierPath(roundedRect: tick, xRadius: width / 2, yRadius: width / 2)
        color(0xFFFFFF, 0.2).setFill()
        path.fill()
        let share = min(1, max(0, lit - Double(i)))
        guard share > 0 else { continue }
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        color(0x6FF0DF).setFill()
        NSRect(x: tick.minX, y: tick.minY, width: width * share, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}

let folder = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current!.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
        draw()
        NSGraphicsContext.current!.flushGraphics()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(folder)/\(name)"))
    }
}
