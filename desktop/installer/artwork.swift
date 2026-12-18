// Run from the repository root on macOS. Produces static installer resources only.
import AppKit

let directory = URL(fileURLWithPath: "desktop/installer", isDirectory: true)
let windowsIcon = NSImage(contentsOfFile: "desktop/icons/Origin-Windows.png")!
func color(_ hex: Int, _ alpha: Double = 1) -> NSColor {
    NSColor(srgbRed: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
            blue: Double(hex & 255) / 255, alpha: alpha)
}

func surface(_ width: Int, _ height: Int, _ scale: Int,
             draw: (NSRect) -> Void) -> NSBitmapImageRep {
    let output = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale,
            pixelsHigh: height * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: output)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    draw(NSRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.restoreGraphicsState()
    return output
}

func grooves(center: NSPoint, start: CGFloat, count: Int, spacing: CGFloat, ink: NSColor) {
    ink.setStroke()
    for i in 0..<count {
        let r = start + CGFloat(i) * spacing
        let circle = NSBezierPath(ovalIn: NSRect(x: center.x-r, y: center.y-r, width: 2*r, height: 2*r))
        circle.lineWidth = 0.7
        circle.stroke()
    }
}

// Finder supplies the live application and Applications alias, including localized labels.
for scale in 1...2 {
    let paper = surface(568, 316, scale) { rect in
        NSGradient(starting: color(0xfafafa), ending: color(0xebecef))!.draw(in: rect, angle: -90)
        for x in [-56.0, 624.0] {
            grooves(center: NSPoint(x: x, y: -56), start: 108, count: 15, spacing: 5, ink: color(0x292c36, 0.05))
        }
        let title = NSAttributedString(string: "Перетащите Origin в «Программы»", attributes: [
            .font: NSFont.systemFont(ofSize: 21, weight: .semibold), .foregroundColor: color(0x1d1e22)])
        title.draw(at: NSPoint(x: (rect.width-title.size().width)/2, y: 250))
        let button = NSRect(x: 255, y: 130, width: 58, height: 42)
        color(0xacba11).setFill()
        NSBezierPath(roundedRect: button.offsetBy(dx: 0, dy: -2), xRadius: 13, yRadius: 13).fill()
        NSGradient(starting: color(0xd8ff14), ending: color(0xf6ff06))!
            .draw(in: NSBezierPath(roundedRect: button, xRadius: 13, yRadius: 13), angle: -90)
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: 272, y: 151))
        arrow.line(to: NSPoint(x: 296, y: 151))
        arrow.move(to: NSPoint(x: 287, y: 160))
        arrow.line(to: NSPoint(x: 296, y: 151))
        arrow.line(to: NSPoint(x: 287, y: 142))
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.lineWidth = 3
        color(0x1b1b20).setStroke()
        arrow.stroke()
    }
    let file = scale == 1 ? "Finder.png" : "Finder@2x.png"
    try paper.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(file))
}

// Modern UI 2 expects a 24-bit BMP for the welcome and finish pages.
let width = 164, height = 314
let side = surface(width, height, 1) { rect in
    NSGradient(starting: color(0x101014), ending: color(0x23252b))!.draw(in: rect, angle: 65)
    grooves(center: NSPoint(x: 82, y: 157), start: 64, count: 26, spacing: 5, ink: color(0xd6e0e7,0.10))
    windowsIcon.draw(in: NSRect(x: 24, y: 99, width: 116, height: 116))
}
var bmp = Data([0x42, 0x4d])
func write(_ value: UInt32) {
    withUnsafeBytes(of: value.littleEndian) { bmp.append(contentsOf: $0) }
}
let bytes = UInt32(width * height * 3)
[54 + bytes, 0, 54, 40, UInt32(width), UInt32(height), 0x00180001, 0, bytes, 0, 0, 0, 0].forEach(write)
for y in (0..<height).reversed() {
    for x in 0..<width {
        let pixel = side.bitmapData! + y * side.bytesPerRow + x * 4
        bmp.append(contentsOf: [pixel[2], pixel[1], pixel[0]])
    }
}
try bmp.write(to: directory.appendingPathComponent("Wizard.bmp"))
