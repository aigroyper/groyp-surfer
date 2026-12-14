import AppKit
import Foundation

// Drag-to-Applications picture for the Groyp Surfer disk image.
// 680×420 points, stored at 2x (144 dpi) so a retina Finder window stays sharp.
// Colors are the Groyper theme: deep green, with white type and marks.

let pointsW: CGFloat = 680
let pointsH: CGFloat = 420

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
  NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
          green: CGFloat((hex >> 8) & 0xff) / 255,
          blue: CGFloat(hex & 0xff) / 255,
          alpha: alpha)
}

let picture = NSImage(size: NSSize(width: pointsW, height: pointsH), flipped: true) { _ in
  let ctx = NSGraphicsContext.current!.cgContext

  rgb(0x071407).setFill()
  NSRect(x: 0, y: 0, width: pointsW, height: pointsH).fill()

  if let glow = CGGradient(
    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
    colors: [rgb(0x1A4A1C, 0.95).cgColor, rgb(0x0A1F0A, 0).cgColor] as CFArray,
    locations: [0, 1]
  ) {
    ctx.drawRadialGradient(
      glow,
      startCenter: CGPoint(x: 340, y: 230),
      startRadius: 0,
      endCenter: CGPoint(x: 340, y: 230),
      endRadius: 460,
      options: []
    )
  }

  func well(_ center: CGPoint) {
    let box = NSRect(x: center.x - 78, y: center.y - 78, width: 156, height: 156)
    let path = NSBezierPath(roundedRect: box, xRadius: 36, yRadius: 36)
    rgb(0x102810, 0.92).setFill()
    path.fill()
    rgb(0xFFFFFF).setStroke()
    path.lineWidth = 2.5
    path.stroke()
  }

  // Same points release.sh gives Finder for the icon centers.
  well(CGPoint(x: 176, y: 214))
  well(CGPoint(x: 504, y: 214))

  rgb(0xFFFFFF).setStroke()
  let shaft = NSBezierPath()
  shaft.lineWidth = 8
  shaft.lineCapStyle = .round
  shaft.move(to: CGPoint(x: 268, y: 214))
  shaft.line(to: CGPoint(x: 392, y: 214))
  shaft.stroke()
  let head = NSBezierPath()
  head.lineWidth = 8
  head.lineCapStyle = .round
  head.lineJoinStyle = .round
  head.move(to: CGPoint(x: 362, y: 192))
  head.line(to: CGPoint(x: 400, y: 214))
  head.line(to: CGPoint(x: 362, y: 236))
  head.stroke()

  func draw(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor,
            rect: NSRect) {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: size, weight: weight),
      .foregroundColor: color,
      .paragraphStyle: style,
    ]
    (text as NSString).draw(in: rect, withAttributes: attrs)
  }

  draw("Groyp Surfer", size: 34, weight: .bold, color: rgb(0xFFFFFF),
       rect: NSRect(x: 40, y: 28, width: 600, height: 42))
  draw("Drag to Applications", size: 16, weight: .medium, color: rgb(0xE8F5E9),
       rect: NSRect(x: 40, y: 70, width: 600, height: 22))
  draw("Free and open source", size: 12, weight: .regular, color: rgb(0x7FA882),
       rect: NSRect(x: 40, y: 378, width: 600, height: 18))
  return true
}

let pixelsW = Int(pointsW * 2)
let pixelsH = Int(pointsH * 2)
guard let rep = NSBitmapImageRep(
  bitmapDataPlanes: nil,
  pixelsWide: pixelsW,
  pixelsHigh: pixelsH,
  bitsPerSample: 8,
  samplesPerPixel: 4,
  hasAlpha: true,
  isPlanar: false,
  colorSpaceName: .deviceRGB,
  bytesPerRow: 0,
  bitsPerPixel: 0
) else {
  fputs("could not make a bitmap\n", stderr)
  exit(1)
}
rep.size = NSSize(width: pointsW, height: pointsH)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
picture.draw(in: NSRect(x: 0, y: 0, width: pointsW, height: pointsH))
NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
  fputs("could not encode png\n", stderr)
  exit(1)
}
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1
  ? CommandLine.arguments[1] : "dmg/background.png")
try FileManager.default.createDirectory(
  at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
try png.write(to: out)

let sips = Process()
sips.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
sips.arguments = ["-s", "dpiWidth", "144", "-s", "dpiHeight", "144", out.path]
try sips.run()
sips.waitUntilExit()
if sips.terminationStatus != 0 { exit(sips.terminationStatus) }
print(out.path)
