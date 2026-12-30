import AppKit

// 맥 앱과 아이폰 홈 화면의 아이콘을 그린다. 저장소 폴더에서 `swift icon/make.swift`

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

/// `inset` 은 둘레의 빈 자리. 맥 아이콘은 둥근 네모와 빈 자리를 직접 그리고, 아이폰은 꽉 찬 네모를 준다.
func icon(_ pixels: Int, inset: CGFloat, corner: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let side = CGFloat(pixels), box = NSRect(x: 0, y: 0, width: side, height: side).insetBy(dx: side * inset, dy: side * inset)
    let tile = NSBezierPath(roundedRect: box, xRadius: box.width * corner, yRadius: box.width * corner)
    NSGradient(starting: color(0x3A322A), ending: color(0x14110F))!.draw(in: tile, angle: -90)
    tile.addClip()

    let unit = box.width / 100
    let turn = NSAffineTransform()
    turn.translateX(by: side / 2, yBy: side / 2)
    turn.rotate(byDegrees: -18)
    turn.scale(by: unit)
    turn.concat()

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = color(0x000000, 0.55)
    shadow.shadowBlurRadius = 9 * unit
    shadow.shadowOffset = NSSize(width: 0, height: -4 * unit)
    shadow.set()
    color(0xF5EFE7).setFill()
    NSBezierPath(roundedRect: NSRect(x: -18, y: -35, width: 36, height: 70), xRadius: 13, yRadius: 13).fill()
    NSGraphicsContext.restoreGraphicsState()

    color(0xFFA133).setFill()
    NSBezierPath(ovalIn: NSRect(x: -12.5, y: 5, width: 25, height: 25)).fill()
    color(0x211402).setFill()
    let play = NSBezierPath()
    play.move(to: NSPoint(x: -3.8, y: 23.6))
    play.line(to: NSPoint(x: -3.8, y: 11.4))
    play.line(to: NSPoint(x: 6.6, y: 17.5))
    play.close()
    play.lineJoinStyle = .round
    play.lineWidth = 1.6
    color(0x211402).setStroke()
    play.fill()
    play.stroke()
    color(0x2E2823).setFill()
    for (x, y) in [(-8.0, -5.0), (8.0, -5.0), (-8.0, -19.0), (8.0, -19.0)] {
        NSBezierPath(ovalIn: NSRect(x: x - 4.4, y: y - 4.4, width: 8.8, height: 8.8)).fill()
    }
    return rep.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: "icon/AppIcon.iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try icon(size * scale, inset: 0.098, corner: 0.225).write(to: set.appendingPathComponent(name))
    }
}
try icon(512, inset: 0, corner: 0).write(to: URL(fileURLWithPath: "web/icon.png"))
