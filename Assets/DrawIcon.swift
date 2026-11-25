import AppKit

let size = 1024
let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
NSGraphicsContext.current?.imageInterpolation = .high

func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), xRadius: radius, yRadius: radius)
}

color(0x050D19, alpha: 0.26).setFill()
rounded(82, 68, 860, 860, 204).fill()
let tile = rounded(82, 88, 860, 860, 204)
NSGradient(colors: [color(0x0B132E), color(0x142E56), color(0x284C74)])?.draw(in: tile, angle: 59)
color(0xA1DAFF, alpha: 0.28).setStroke()
tile.lineWidth = 4
tile.stroke()

let safe = rounded(181, 217, 662, 607, 114)
NSGradient(starting: color(0x202C40), ending: color(0x788EA7))?.draw(in: safe, angle: 105)
color(0xD2E7F9, alpha: 0.65).setStroke()
safe.lineWidth = 5
safe.stroke()
let door = rounded(236, 267, 552, 505, 89)
NSGradient(starting: color(0x122235), ending: color(0x364C65))?.draw(in: door, angle: 90)
color(0x081321).setStroke()
door.lineWidth = 8
door.stroke()
for y in [365.0, 675.0] {
    color(0x9BAFC6).setFill()
    rounded(215, y, 46, 55, 14).fill()
}
let dial = rounded(355, 367, 314, 314, 157)
color(0x0C172A).setFill()
dial.fill()
color(0xA2BDD5).setStroke()
dial.lineWidth = 8
dial.stroke()
let parts: [(CGFloat, CGFloat, UInt32)] = [(512, 576, 0x59C7FB), (454, 476, 0xFF6267), (570, 476, 0x64E6AD)]
for (x, y, hex) in parts {
    let accent = rounded(x - 46, y - 46, 92, 92, 33)
    NSGradient(starting: color(hex, alpha: 0.7), ending: color(hex))?.draw(in: accent, angle: 64)
}
color(0xA2BDD5).setFill()
rounded(463, 309, 98, 12, 6).fill()

try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
