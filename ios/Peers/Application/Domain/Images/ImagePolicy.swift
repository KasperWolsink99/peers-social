import Foundation
import ImageIO
import UIKit

/// Image bytes are normalized before signing; synced bytes are only validated.
enum ImagePolicy {
    static let maximumBytes = 2 * 1024 * 1024
    static let invalidMessage = "Choose a supported image within the size and dimension limits."

    struct InvalidImage: LocalizedError {
        var errorDescription: String? { ImagePolicy.invalidMessage }
    }

    private static func source(_ data: Data, byteLimit: Int) throws -> (CGImageSource, Int, Int) {
        guard !data.isEmpty, data.count <= byteLimit,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 20_000, height <= 20_000,
              Int64(width) * Int64(height) <= 80_000_000 else { throw InvalidImage() }
        return (source, width, height)
    }

    private static func decode(_ source: CGImageSource, edge: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw InvalidImage() }
        return image
    }

    static func prepare(_ data: Data, edge: Int) throws -> Data {
        let (source, width, height) = try source(data, byteLimit: 12 * 1024 * 1024)
        let decoded = try decode(source, edge: edge)
        // Avoid increasing already small images or repeatedly encoding them.
        if max(width, height) <= edge && data.count <= 256 * 1024 { return data }
        guard let output = UIImage(cgImage: decoded).jpegData(compressionQuality: 0.8),
              output.count <= maximumBytes else { throw InvalidImage() }
        return output
    }

    static func accepts(_ data: Data, edge: Int) -> Bool {
        do {
            let (source, width, height) = try source(data, byteLimit: maximumBytes)
            guard max(width, height) <= edge else { return false }
            _ = try decode(source, edge: edge)
            return true
        } catch { return false }
    }
}
