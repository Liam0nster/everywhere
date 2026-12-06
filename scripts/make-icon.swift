// Draws the app icon and writes Resources/AppIcon.icns.
// Usage: swift scripts/make-icon.swift   (run from the repository root)
import AppKit

func draw(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: size / 1024, y: size / 1024)

    // Rounded-square body with a soft shadow, on the standard macOS icon grid.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(CGColor(red: 0.16, green: 0.22, blue: 0.62, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let colors = [CGColor(red: 0.36, green: 0.56, blue: 1.0, alpha: 1),
                  CGColor(red: 0.20, green: 0.24, blue: 0.78, alpha: 1)] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // A list of results.
    func rows(alpha: CGFloat) {
        let widths: [CGFloat] = [470, 560, 380, 520, 430]
        for (i, width) in widths.enumerated() {
            let y = 714 - CGFloat(i) * 112
            ctx.setFillColor(CGColor(gray: 1, alpha: alpha))
            ctx.addPath(CGPath(roundedRect: CGRect(x: 214, y: y, width: 44, height: 44),
                               cornerWidth: 12, cornerHeight: 12, transform: nil))
            ctx.addPath(CGPath(roundedRect: CGRect(x: 286, y: y, width: width, height: 44),
                               cornerWidth: 22, cornerHeight: 22, transform: nil))
            ctx.fillPath()
        }
    }
    rows(alpha: 0.30)

    // Magnifying glass: the rows under the lens are brighter.
    let center = CGPoint(x: 566, y: 442)
    let radius: CGFloat = 196
    let lens = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    ctx.saveGState()
    ctx.addEllipse(in: lens)
    ctx.clip()
    ctx.setFillColor(CGColor(red: 0.13, green: 0.17, blue: 0.56, alpha: 0.55))
    ctx.fill(lens)
    rows(alpha: 0.95)
    ctx.restoreGState()

    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: CGColor(gray: 0, alpha: 0.3))
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
    ctx.setLineCap(.round)
    ctx.setLineWidth(68)
    let d = (radius + 34) / 2.0.squareRoot()
    ctx.move(to: CGPoint(x: center.x + d, y: center.y - d))
    ctx.addLine(to: CGPoint(x: center.x + d + 118, y: center.y - d - 118))
    ctx.strokePath()
    ctx.setLineWidth(46)
    ctx.strokeEllipse(in: lens)
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let fm = FileManager.default
let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    let png = draw(size: CGFloat(points * scale)).representation(using: .png, properties: [:])!
    try png.write(to: iconset.appendingPathComponent(name))
}
try fm.createDirectory(atPath: "Resources", withIntermediateDirectories: true)
try draw(size: 1024).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "docs/icon.png"))

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try iconutil.run()
iconutil.waitUntilExit()
try? fm.removeItem(at: iconset)
exit(iconutil.terminationStatus)
