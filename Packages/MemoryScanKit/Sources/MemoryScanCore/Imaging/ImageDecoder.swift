import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageFormat: String, Codable, Sendable, CaseIterable {
    case jpeg, png, heic, tiff, bmp, webp

    public var fileExtensions: Set<String> {
        switch self {
        case .jpeg: ["jpg", "jpeg", "jpe"]
        case .png: ["png"]
        case .heic: ["heic", "heif", "hif"]
        case .tiff: ["tif", "tiff"]
        case .bmp: ["bmp", "dib"]
        case .webp: ["webp"]
        }
    }

    /// Fragt das System, statt Unterstützung anzunehmen.
    public var isSupportedBySystem: Bool {
        let supported = CGImageSourceCopyTypeIdentifiers() as? [String] ?? []
        return fileExtensions.contains { UTType(filenameExtension: $0).map { supported.contains($0.identifier) } ?? false }
    }

    public static func format(forExtension fileExtension: String) -> ImageFormat? {
        let lowered = fileExtension.lowercased()
        return allCases.first { $0.fileExtensions.contains(lowered) }
    }
}

public enum ImageError: Error, Equatable, Sendable {
    case empty
    case notAnImage
    case truncated
    case tooLarge
    case decodingFailed
}

/// Dekodiertes Bild in BGRA, bereits aufrecht gedreht. Besitzt seinen Speicher und bleibt in einem Worker.
public final class PixelImage {
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    let storage: UnsafeMutableRawPointer

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        bytesPerRow = (width * 4 + 63) & ~63
        storage = UnsafeMutableRawPointer.allocate(byteCount: bytesPerRow * height, alignment: 64)
        storage.initializeMemory(as: UInt8.self, repeating: 0, count: bytesPerRow * height)
    }

    deinit { storage.deallocate() }

    var pixels: UnsafePointer<UInt8> { UnsafePointer(storage.assumingMemoryBound(to: UInt8.self)) }

    static func render(_ image: CGImage) throws(ImageError) -> PixelImage {
        guard image.width > 0, image.height > 0 else { throw .decodingFailed }
        let result = PixelImage(width: image.width, height: image.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: result.storage, width: result.width, height: result.height, bitsPerComponent: 8,
                bytesPerRow: result.bytesPerRow, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw .decodingFailed }
        let bounds = CGRect(x: 0, y: 0, width: result.width, height: result.height)
        context.interpolationQuality = .none
        // Transparente Bereiche werden weiß statt schwarz.
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(bounds)
        context.draw(image, in: bounds)
        return result
    }
}

public struct ImageMetadata: Sendable, Equatable {
    /// Maße des aufrecht gedrehten Originals.
    public var width: Int
    public var height: Int
    public var capturedAt: Date?
}

/// Liest Bilder über ImageIO. Eingabe sind Bytes, damit Prüfsumme und Analyse garantiert denselben Inhalt sehen.
public struct ImageDecoder {
    static let maximumPixels = 600_000_000
    private let source: CGImageSource
    private let index: Int
    private let properties: [CFString: Any]
    public let metadata: ImageMetadata

    public init(data: Data) throws(ImageError) {
        guard !data.isEmpty else { throw .empty }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source) as String?,
              UTType(type)?.conforms(to: .image) == true,
              CGImageSourceGetCount(source) > 0
        else { throw .notAnImage }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { throw .notAnImage }
        guard width.multipliedReportingOverflow(by: height).overflow == false,
              width * height <= Self.maximumPixels else { throw .tooLarge }
        if type == UTType.jpeg.identifier, !Self.jpegIsComplete(data) { throw .truncated }

        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let isRotated = (5...8).contains(orientation)
        self.source = source
        self.index = index
        self.properties = properties
        metadata = ImageMetadata(width: isRotated ? height : width, height: isRotated ? width : height,
                                 capturedAt: Self.captureDate(properties))
    }

    /// Dekodiert verkleinert und wendet dabei die EXIF-Ausrichtung an.
    public func cgImage(maximumSize: Int) throws(ImageError) -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceThumbnailMaxPixelSize: maximumSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            throw .decodingFailed
        }
        return image
    }

    public func decode(maximumSize: Int) throws(ImageError) -> PixelImage {
        try PixelImage.render(cgImage(maximumSize: maximumSize))
    }

    /// ImageIO füllt abgeschnittene JPEGs stillschweigend grau auf. Ein vollständiges JPEG enthält nach dem
    /// letzten Scan die Endemarke FF D9. Manche Kameras hängen danach noch Daten an, deshalb wird sie gesucht.
    static func jpegIsComplete(_ data: Data) -> Bool {
        data.range(of: Data([0xFF, 0xD9]), options: .backwards).map { end in
            guard let scan = data.range(of: Data([0xFF, 0xDA]), options: .backwards) else { return false }
            return end.lowerBound > scan.lowerBound
        } ?? false
    }

    private static func captureDate(_ properties: [CFString: Any]) -> Date? {
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let text = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
            ?? exif?[kCGImagePropertyExifDateTimeDigitized] as? String
        return text.flatMap(parseEXIFDate)
    }

    /// EXIF-Zeiten haben meist keine Zeitzone und gelten als Ortszeit.
    static func parseEXIFDate(_ text: String) -> Date? {
        let parts = text.split(whereSeparator: { ": -T".contains($0) }).prefix(6).compactMap { Int($0) }
        guard parts.count >= 3, (1826...2200).contains(parts[0]), (1...12).contains(parts[1]),
              (1...31).contains(parts[2]) else { return nil }
        var components = DateComponents()
        (components.year, components.month, components.day) = (parts[0], parts[1], parts[2])
        if parts.count == 6 { (components.hour, components.minute, components.second) = (parts[3], parts[4], parts[5]) }
        return Calendar(identifier: .gregorian).date(from: components)
    }
}
