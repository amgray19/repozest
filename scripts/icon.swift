import AppKit
// usage: swift icon.swift <out.iconset>
let out = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (pt, scale) in [16, 32, 128, 256, 512].flatMap({ [($0, 1), ($0, 2)] }) {
    let px = pt * scale, s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let tile = NSBezierPath(roundedRect: NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8), xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(starting: NSColor(red: 0.10, green: 0.45, blue: 0.50, alpha: 1), ending: NSColor(red: 0.05, green: 0.16, blue: 0.28, alpha: 1))!.draw(in: tile, angle: -90)
    // a branch: trunk, side branch, three commits
    NSColor.white.set()
    let line = NSBezierPath()
    line.lineWidth = s * 0.05
    line.move(to: NSPoint(x: s * 0.38, y: s * 0.28)); line.line(to: NSPoint(x: s * 0.38, y: s * 0.72))
    line.move(to: NSPoint(x: s * 0.38, y: s * 0.40))
    line.curve(to: NSPoint(x: s * 0.64, y: s * 0.62), controlPoint1: NSPoint(x: s * 0.38, y: s * 0.54), controlPoint2: NSPoint(x: s * 0.64, y: s * 0.46))
    line.stroke()
    for (x, y) in [(0.38, 0.28), (0.38, 0.72), (0.64, 0.64)] {
        NSBezierPath(ovalIn: NSRect(x: s * (x - 0.07), y: s * (y - 0.07), width: s * 0.14, height: s * 0.14)).fill()
    }
    let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name)"))
}
