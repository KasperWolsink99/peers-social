import CoreImage
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

enum ImagePolicy {
    static let maximumBytes = 2 * 1024 * 1024
    static let invalidMessage = "The selected image could not be processed."
    static let previewMaxEdge: CGFloat = 2048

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

    /// Normalized crop rectangle in the oriented source image.
    struct Crop: Equatable {
        let left: CGFloat
        let top: CGFloat
        let width: CGFloat
        let height: CGFloat
    }

    struct InvalidImage: LocalizedError {
        var errorDescription: String? { ImagePolicy.invalidMessage }
    }

    struct Preview {
        let image: UIImage
        let sourceSize: CGSize
    }

    private static let cropContext = CIContext(options: [.cacheIntermediates: false])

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
            let rawOrientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
            orientation = (1...8).contains(rawOrientation) ? rawOrientation : 1
            pixelSize = CGSize(width: width, height: height)
        }

        /// Dimensions after applying EXIF orientation, used for cropping and previews.
        var size: CGSize {
            (5...8).contains(orientation) ? CGSize(width: pixelSize.height, height: pixelSize.width) : pixelSize
        }

        func matches(_ frame: Frame) -> Bool {
            pixelSize == frame.size && CGImageSourceGetType(source) as String? == UTType.jpeg.identifier
        }

        func canDecodePixels() -> Bool {
            let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
            return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) != nil
        }

        func decode(for frame: Frame, crop: Crop) throws -> CGImage {
            let cropWidth = size.width * crop.width
            let cropHeight = size.height * crop.height
            let needed = max(frame.size.width / cropWidth, frame.size.height / cropHeight)
            let budget = sqrt(8_000_000 / (size.width * size.height))
            let edge = ceil(max(size.width, size.height) * min(1, needed, budget))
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

        func preview(maxEdge: CGFloat) throws -> UIImage {
            let edge = max(1, Int(min(maxEdge, max(size.width, size.height))))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else { throw InvalidImage() }
            return UIImage(cgImage: image)
        }
    }

    static func defaultCrop(sourceSize: CGSize, frame: Frame) -> Crop {
        let fill = max(frame.size.width / sourceSize.width, frame.size.height / sourceSize.height)
        let width = frame.size.width / fill / sourceSize.width
        let height = frame.size.height / fill / sourceSize.height
        return Crop(left: (1 - width) / 2, top: (1 - height) / 2, width: width, height: height)
    }

    private static func validate(_ crop: Crop, sourceSize: CGSize, frame: Frame) throws {
        guard crop.left.isFinite, crop.top.isFinite, crop.width.isFinite, crop.height.isFinite,
              crop.width > 0, crop.height > 0 else { throw InvalidImage() }
        let epsilon: CGFloat = 0.0001
        guard crop.left >= -epsilon, crop.top >= -epsilon,
              crop.left + crop.width <= 1 + epsilon, crop.top + crop.height <= 1 + epsilon else {
            throw InvalidImage()
        }
        let cropWidth = crop.width * sourceSize.width
        let cropHeight = crop.height * sourceSize.height
        guard abs(cropWidth / cropHeight - frame.aspectRatio) <= frame.aspectRatio * 0.005 else {
            throw InvalidImage()
        }
    }

    private static func clamped(_ crop: Crop) -> Crop {
        let left = min(max(crop.left, 0), 1)
        let top = min(max(crop.top, 0), 1)
        return Crop(left: left, top: top,
                    width: min(crop.width, 1 - left),
                    height: min(crop.height, 1 - top))
    }

    static func preview(_ data: Data, maxEdge: CGFloat = previewMaxEdge) throws -> Preview {
        try autoreleasepool {
            let source = try Source(data)
            return Preview(image: try source.preview(maxEdge: maxEdge), sourceSize: source.size)
        }
    }

    static func prepare(_ data: Data, frame: Frame, crop: Crop) throws -> Data {
        try autoreleasepool {
            let source = try Source(data)
            try validate(crop, sourceSize: source.size, frame: frame)
            let safeCrop = clamped(crop)
            guard safeCrop.width > 0, safeCrop.height > 0 else { throw InvalidImage() }
            let cropped = try cropPixels(data, source: source, frame: frame, safeCrop: safeCrop)
            let image = UIImage(cgImage: cropped)

            let size = frame.size
            let scale = max(size.width / image.size.width, size.height / image.size.height)
            let width = image.size.width * scale
            let height = image.size.height * scale
            let drawRect = CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2,
                                  width: width, height: height)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            format.preferredRange = .standard
            let target = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                image.draw(in: drawRect)
            }
            return try encode(target)
        }
    }

    private static func cropPixels(_ data: Data, source: Source, frame: Frame, safeCrop: Crop) throws -> CGImage {
        let size = source.size
        let regionSize = CGSize(width: safeCrop.width * size.width, height: safeCrop.height * size.height)
        let budget = sqrt(8_000_000 / (size.width * size.height))
        // A whole-image thumbnail would discard detail needed by this crop.
        // Core Image uses a bottom-left origin and can render a lazy image by region.
        if budget < 1, regionSize.width * budget < frame.size.width,
           let image = CIImage(data: data, options: [.applyOrientationProperty: true]),
           image.extent.size == size {
            let rect = CGRect(x: image.extent.minX + safeCrop.left * size.width,
                              y: image.extent.maxY - safeCrop.top * size.height - regionSize.height,
                              width: regionSize.width, height: regionSize.height)
            let scale = min(1, frame.size.width / regionSize.width)
            let region = image.cropped(to: rect)
                .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            if let pixels = cropContext.createCGImage(region, from: region.extent) {
                return pixels
            }
        }

        let decoded = try source.decode(for: frame, crop: safeCrop)
        let pixelWidth = CGFloat(decoded.width)
        let pixelHeight = CGFloat(decoded.height)
        let left = min(max(Int((safeCrop.left * pixelWidth).rounded()), 0), decoded.width - 1)
        let top = min(max(Int((safeCrop.top * pixelHeight).rounded()), 0), decoded.height - 1)
        let right = min(max(Int(((safeCrop.left + safeCrop.width) * pixelWidth).rounded()), left + 1),
                        decoded.width)
        let bottom = min(max(Int(((safeCrop.top + safeCrop.height) * pixelHeight).rounded()), top + 1),
                         decoded.height)
        guard let region = decoded.cropping(to: CGRect(x: left, y: top,
                                                       width: right - left, height: bottom - top))
        else { throw InvalidImage() }
        return region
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

    static func requirePrepared(_ data: Data, frame: Frame) throws {
        guard accepts(data, frame: frame) else { throw InvalidImage() }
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
