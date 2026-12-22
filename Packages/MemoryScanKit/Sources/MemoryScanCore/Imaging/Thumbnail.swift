import CoreGraphics
import Foundation
import ImageIO

public enum Thumbnail {
    /// Verkleinertes, aufrecht gedrehtes Bild. Liest nur so viel von der Datei wie nötig.
    public static func image(at url: URL, maximumSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), options as CFDictionary)
    }

    /// Quadratischer Ausschnitt um ein Gesicht. `box` ist auf 0…1 normiert.
    public static func face(in image: CGImage, box: CGRect, margin: Double = 0.45) -> CGImage? {
        let (width, height) = (Double(image.width), Double(image.height))
        let side = max(box.width * width, box.height * height) * (1 + 2 * margin)
        let square = CGRect(x: box.midX * width - side / 2, y: box.midY * height - side / 2, width: side, height: side)
        return image.cropping(to: square.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height)))
    }
}
