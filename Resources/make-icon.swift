// Draws AppIcon.icns: swift Resources/make-icon.swift
import AppKit

func draw(_ size: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let scale = NSAffineTransform()
    scale.scale(by: size / 1024)
    scale.concat()

    // Everything below is drawn on a 412-point tile, y up.
    let tile = NSAffineTransform()
    tile.translateX(by: 100, yBy: 100)
    tile.scale(by: 2)
    tile.concat()

    let back = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 412, height: 412), xRadius: 93, yRadius: 93)
    NSGradient(starting: NSColor(srgbRed: 0.25, green: 0.56, blue: 1, alpha: 1), ending: NSColor(srgbRed: 0.06, green: 0.3, blue: 0.82, alpha: 1))!
        .draw(in: back, angle: -90)

    // A magnifying glass with a plus in it.
    let glass = NSBezierPath(ovalIn: NSRect(x: 92, y: 140, width: 180, height: 180))
    NSColor(white: 1, alpha: 0.12).setFill()
    glass.fill()
    glass.lineWidth = 26
    let plus = NSBezierPath()
    plus.move(to: NSPoint(x: 146, y: 230)); plus.line(to: NSPoint(x: 218, y: 230))
    plus.move(to: NSPoint(x: 182, y: 194)); plus.line(to: NSPoint(x: 182, y: 266))
    plus.lineWidth = 22
    let handle = NSBezierPath()
    handle.move(to: NSPoint(x: 252, y: 160)); handle.line(to: NSPoint(x: 316, y: 96))
    handle.lineWidth = 38
    NSColor.white.setStroke()
    for path in [glass, plus, handle] {
        path.lineCapStyle = .round
        path.stroke()
    }
    return rep.representation(using: .png, properties: [:])!
}
let here = URL(filePath: #filePath).deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appending(path: "AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try draw(CGFloat(points)).write(to: set.appending(path: "icon_\(points)x\(points).png"))
    try draw(CGFloat(points * 2)).write(to: set.appending(path: "icon_\(points)x\(points)@2x.png"))
}
let tool = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", here.appending(path: "AppIcon.icns").path])
tool.waitUntilExit()
exit(tool.terminationStatus)
