// Іконка мови вводу в стилі системної «УК»: літери в заокругленій рамці.
// Шаблонна (TISIconIsTemplate у Info.plist): macOS сам фарбує її під світлий чи темний бар.
import AppKit
func rep(_ scale: CGFloat) -> NSBitmapImageRep {
    let w = 22 * scale, h = 16 * scale
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w), pixelsHigh: Int(h), bitsPerSample: 8,
                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    r.size = NSSize(width: 22, height: 16)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    NSColor.black.setStroke()
    let box = NSBezierPath(roundedRect: NSRect(x: 1, y: 1.5, width: 20, height: 13), xRadius: 3.5, yRadius: 3.5)
    box.lineWidth = 1.2; box.stroke()
    let s = NSAttributedString(string: "Аa", attributes: [.font: NSFont.systemFont(ofSize: 9.5, weight: .semibold), .foregroundColor: NSColor.black])
    let sz = s.size(); s.draw(at: NSPoint(x: (22 - sz.width) / 2, y: (16 - sz.height) / 2 + 0.3))
    NSGraphicsContext.restoreGraphicsState()
    return r
}
let img = NSImage(size: NSSize(width: 22, height: 16))
img.addRepresentation(rep(1)); img.addRepresentation(rep(2))
try! img.tiffRepresentation!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
if CommandLine.arguments.count > 2 { try! rep(8).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2])) }
