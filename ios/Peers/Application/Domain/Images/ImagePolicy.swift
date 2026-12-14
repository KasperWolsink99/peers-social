import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

enum ImagePolicy {
    static let maximumBytes = 2 * 1024 * 1024
    static let invalidMessage = "The selected image could not be processed."

    enum Frame {
        case post, profile

        var aspectRatio: CGFloat { size.width / size.height }

        var size: CGSize {
            switch self {
            case .post: return CGSize(width: 1200, height: 1500)
            case .profile: return CGSize(width: 512, height: 512)
            }
        }
    }

    struct InvalidImage: LocalizedError {
        var errorDescription: String? { ImagePolicy.invalidMessage }
    }

    private struct Source {
        let source: CGImageSource
        let pixelSize: CGSize
        let orientation: Int

        init(_ data: Data) throws {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0 else { throw InvalidImage() }
            self.source = source
            orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
            pixelSize = CGSize(width: width, height: height)
        }

        func matches(_ frame: Frame) -> Bool {
            pixelSize == frame.size && CGImageSourceGetType(source) as String? == UTType.jpeg.identifier
        }

        func canDecodePixels() -> Bool {
            let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
            return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) != nil
        }

        func decode(for frame: Frame) throws -> CGImage {
            let size = (5...8).contains(orientation)
                ? CGSize(width: pixelSize.height, height: pixelSize.width) : pixelSize
            let fill = max(frame.size.width / size.width, frame.size.height / size.height)
            let budget = sqrt(8_000_000 / (size.width * size.height))
            let edge = ceil(max(size.width, size.height) * min(1, fill, budget))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, Int(edge)),
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else { throw InvalidImage() }
            return image
        }
    }

    static func prepare(_ data: Data, frame: Frame) throws -> Data {
        try autoreleasepool {
            let source = try Source(data)
            let image = UIImage(cgImage: try source.decode(for: frame))
            // Picker previews are already encoded. Sign exactly the bytes the user saw.
            if data.count <= maximumBytes && source.matches(frame) && (0...1).contains(source.orientation) { return data }

            let size = frame.size
            let scale = max(size.width / image.size.width, size.height / image.size.height)
            let width = image.size.width * scale
            let height = image.size.height * scale
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            format.preferredRange = .standard
            let target = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                image.draw(in: CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2,
                                      width: width, height: height))
            }
            return try encode(target)
        }
    }

    private static func encode(_ image: UIImage) throws -> Data {
        var best: Data?
        var low = 0
        var high = 95
        var quality = high
        while low <= high {
            guard let output = image.jpegData(compressionQuality: CGFloat(quality) / 100)
            else { throw InvalidImage() }
            if output.count <= maximumBytes {
                best = output
                low = quality + 1
            } else {
                high = quality - 1
            }
            quality = (low + high) / 2
        }
        guard let best else { throw InvalidImage() }
        return best
    }

    static func accepts(_ data: Data, frame: Frame) -> Bool {
        guard data.count <= maximumBytes, let source = try? Source(data), source.matches(frame) else { return false }
        // Signed images use their stored pixel layout, regardless of EXIF.
        return source.canDecodePixels()
    }

    static func storedImage(_ data: Data) -> UIImage? {
        guard let pixels = UIImage(data: data)?.cgImage else { return nil }
        return UIImage(cgImage: pixels)
    }
}
