// Zeichnet das App-Icon: ein Papierabzug, das Gesicht mit dem Fettstift eingekreist.
// Aufruf: swift Scripts/make-icon.swift App/Resources/Assets.xcassets/AppIcon.appiconset
import AppKit

let folder = URL(filePath: CommandLine.arguments[1])
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: alpha)
}

func draw(_ pixels: Int) -> CGImage {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: Double(pixels) / 1024, y: Double(pixels) / 1024)
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0, 0.35))
    context.addPath(tile); context.setFillColor(color(0x1B2528)); context.fillPath()
    context.restoreGState()
    context.addPath(tile); context.clip()
    let background = CGGradient(colorsSpace: space, colors: [color(0x2C3B3F), color(0x141B1D)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(background, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    context.translateBy(x: 512, y: 512); context.rotate(by: 0.09)
    let print = CGRect(x: -268, y: -300, width: 536, height: 600)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: color(0, 0.5))
    context.setFillColor(color(0xF6F0E4)); context.fill(print)
    context.restoreGState()
    let photo = CGRect(x: -232, y: -210, width: 464, height: 474)
    context.saveGState()
    context.clip(to: photo)
    let paper = CGGradient(colorsSpace: space, colors: [color(0xE9C98F), color(0xC98F5B)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(paper, start: CGPoint(x: 0, y: photo.maxY), end: CGPoint(x: 0, y: photo.minY), options: [])
    context.setFillColor(color(0x5A3B2A))
    context.fillEllipse(in: CGRect(x: -168, y: -400, width: 336, height: 330))
    context.fillEllipse(in: CGRect(x: -92, y: -58, width: 184, height: 208))
    context.restoreGState()

    // Gleiche Form wie `MarkerLoop` in der App.
    let path = CGMutablePath()
    for step in 0...240 {
        let t = Double(step) / 240 * 1.12
        let angle = 2.2 - t * 2 * .pi
        let wobble = 1 + 0.035 * sin(angle * 2 - 0.6) + 0.07 * (t - 0.5)
        let point = CGPoint(x: 182 * wobble * cos(angle), y: 46 + 192 * wobble * sin(angle))
        if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    context.setShadow(offset: CGSize(width: 0, height: -4), blur: 10, color: color(0, 0.3))
    context.addPath(path); context.setStrokeColor(color(0x18B7A3)); context.setLineWidth(46); context.setLineCap(.round); context.setLineJoin(.round)
    context.strokePath()
    return context.makeImage()!
}

for pixels in [16, 32, 64, 256, 512, 1024, 128] {
    let data = NSBitmapImageRep(cgImage: draw(pixels)).representation(using: .png, properties: [:])!
    try data.write(to: folder.appending(path: "icon_\(pixels).png"))
}
