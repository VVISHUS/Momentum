// Renders the app icon to a 1024×1024 PNG. Usage: swift make_icon.swift out.png
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// Rounded-square background with a diagonal gradient.
let inset: CGFloat = 100
let rect = NSRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let bg = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(calibratedRed: 0.36, green: 0.30, blue: 0.95, alpha: 1),
           ending: NSColor(calibratedRed: 0.10, green: 0.62, blue: 0.90, alpha: 1))!
    .draw(in: bg, angle: -45)

// Three task lines with check circles.
NSColor.white.setStroke()
NSColor.white.setFill()
for (i, y) in [640.0, 500.0, 360.0].enumerated() {
    let circle = NSBezierPath(ovalIn: NSRect(x: 260, y: y - 40, width: 80, height: 80))
    circle.lineWidth = 18
    if i < 2 {
        circle.fill()
        let check = NSBezierPath()
        check.move(to: NSPoint(x: 280, y: y))
        check.line(to: NSPoint(x: 297, y: y - 18))
        check.line(to: NSPoint(x: 322, y: y + 18))
        check.lineWidth = 14
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        NSColor(calibratedRed: 0.25, green: 0.42, blue: 0.93, alpha: 1).setStroke()
        check.stroke()
        NSColor.white.setStroke()
    } else {
        circle.stroke()
    }
    let bar = NSBezierPath(roundedRect: NSRect(x: 390, y: y - 22, width: i == 2 ? 260 : 380, height: 44),
                           xRadius: 22, yRadius: 22)
    NSColor.white.withAlphaComponent(i < 2 ? 0.95 : 0.7).setFill()
    bar.fill()
    NSColor.white.setFill()
}

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
