// Disegna l'icona: swift Tools/MakeIcon.swift <cartella.iconset>  (poi iconutil -c icns)
import AppKit

let out = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
  let bg = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
  NSGradient(starting: NSColor(srgbRed: 0.10, green: 0.62, blue: 0.68, alpha: 1), ending: NSColor(srgbRed: 0.05, green: 0.28, blue: 0.50, alpha: 1))!.draw(in: bg, angle: -90)

  func bubble(_ r: NSRect, tail: [NSPoint], fill: NSColor, text: String, color: NSColor) {
    fill.setFill()
    NSBezierPath(roundedRect: r, xRadius: 80, yRadius: 80).fill()
    let p = NSBezierPath(); p.move(to: tail[0]); p.line(to: tail[1]); p.line(to: tail[2]); p.close(); p.fill()
    let s = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 270, weight: .bold), .foregroundColor: color])
    let z = s.size()
    s.draw(at: NSPoint(x: r.midX - z.width / 2, y: r.midY - z.height / 2))
  }
  let navy = NSColor(srgbRed: 0.05, green: 0.25, blue: 0.45, alpha: 1)
  bubble(NSRect(x: 190, y: 470, width: 390, height: 350), tail: [NSPoint(x: 250, y: 490), NSPoint(x: 250, y: 390), NSPoint(x: 360, y: 490)],
         fill: .white, text: "A", color: navy)
  bubble(NSRect(x: 445, y: 235, width: 390, height: 350), tail: [NSPoint(x: 775, y: 255), NSPoint(x: 775, y: 160), NSPoint(x: 665, y: 255)],
         fill: NSColor(srgbRed: 1, green: 0.80, blue: 0.30, alpha: 1), text: "文", color: navy)
  return rep.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] {
  try draw(s).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s).png"))
  try draw(s * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(s)x\(s)@2x.png"))
}
