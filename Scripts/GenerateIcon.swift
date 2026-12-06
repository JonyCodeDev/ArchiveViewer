// Development-only AppKit drawing. No runtime dependency or downloaded artwork.
import AppKit
let output = CommandLine.arguments[1]
let sizes = [16, 32, 64, 128, 256, 512, 1024]
for size in sizes {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    guard let context = NSGraphicsContext.current?.cgContext else { fatalError("No drawing context") }
    context.scaleBy(x: CGFloat(size)/1024, y: CGFloat(size)/1024)
    let background = NSBezierPath(roundedRect: NSRect(x: 56, y: 56, width: 912, height: 912), xRadius: 210, yRadius: 210)
    NSGradient(starting: NSColor(calibratedRed: 0.12, green: 0.60, blue: 0.82, alpha: 1), ending: NSColor(calibratedRed: 0.08, green: 0.26, blue: 0.59, alpha: 1))?.draw(in: background, angle: -70)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.20); shadow.shadowBlurRadius = 26; shadow.shadowOffset = NSSize(width: 0, height: -14); shadow.set()
    let paper = NSBezierPath(roundedRect: NSRect(x: 263, y: 220, width: 498, height: 594), xRadius: 55, yRadius: 55)
    NSColor(calibratedWhite: 0.99, alpha: 1).setFill(); paper.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSColor(calibratedRed: 0.83, green: 0.89, blue: 0.96, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 467, y: 330, width: 90, height: 484), xRadius: 10, yRadius: 10).fill()
    for i in 0..<8 {
        NSColor(calibratedRed: 0.20, green: 0.43, blue: 0.66, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: i % 2 == 0 ? 471 : 511, y: 758 - i*49, width: 41, height: 30), xRadius: 5, yRadius: 5).fill()
    }
    let pull = NSBezierPath(roundedRect: NSRect(x: 456, y: 294, width: 112, height: 138), xRadius: 26, yRadius: 26)
    NSColor(calibratedRed: 0.15, green: 0.35, blue: 0.60, alpha: 1).setFill(); pull.fill()
    NSColor.white.setFill(); NSBezierPath(roundedRect: NSRect(x: 489, y: 317, width: 46, height: 59), xRadius: 14, yRadius: 14).fill()
    image.unlockFocus()
    guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("Cannot encode icon") }
    try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("icon_\(size).png"))
}
