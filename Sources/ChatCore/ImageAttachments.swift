import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct ImageAttachment: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var mediaType: String
    public var width: Int
    public var height: Int
    public var byteSize: Int

    public init(id: String, mediaType: String, width: Int, height: Int, byteSize: Int) {
        self.id = id
        self.mediaType = mediaType
        self.width = width
        self.height = height
        self.byteSize = byteSize
    }

    public var fileExtension: String {
        mediaType == "image/png" ? "png" : "jpg"
    }

    public var fileName: String {
        "\(id).\(fileExtension)"
    }
}

public struct DraftImageAttachment: Identifiable, Equatable, Sendable {
    public var id: String
    public var mediaType: String
    public var width: Int
    public var height: Int
    public var data: Data

    public var byteSize: Int { data.count }

    public var metadata: ImageAttachment {
        ImageAttachment(
            id: id,
            mediaType: mediaType,
            width: width,
            height: height,
            byteSize: data.count
        )
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        mediaType: String,
        width: Int,
        height: Int,
        data: Data
    ) {
        self.id = id
        self.mediaType = mediaType
        self.width = width
        self.height = height
        self.data = data
    }
}

public enum ImageAttachmentLimits {
    public static let maxAttachmentsPerMessage = 5
    public static let maxLongestEdge = 1536
    public static let maxEncodedByteSize = 5 * 1024 * 1024
    public static let maxReplayedEarlierImages = 3
    public static let maxCombinedReplayBytes = 10 * 1024 * 1024

    public static let supportedContentTypes: [UTType] = [
        .png,
        .jpeg,
        .webP,
        .gif,
        .tiff,
        .heic,
        .bmp,
    ]

    public static let supportedFileExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "tif", "tiff", "heic", "heif", "bmp",
    ]
}

public enum ImageAttachmentNormalizationError: Error, Equatable, Sendable {
    case unsupportedType
    case unreadableOrCorrupt
    case exceedsByteSizeLimit
}

public struct ImageAttachmentBatchResult: Equatable, Sendable {
    public var accepted: [DraftImageAttachment]
    public var skippedUnsupported: Int
    public var skippedCorrupt: Int
    public var skippedOversized: Int
    public var skippedOverLimit: Int

    public init(
        accepted: [DraftImageAttachment] = [],
        skippedUnsupported: Int = 0,
        skippedCorrupt: Int = 0,
        skippedOversized: Int = 0,
        skippedOverLimit: Int = 0
    ) {
        self.accepted = accepted
        self.skippedUnsupported = skippedUnsupported
        self.skippedCorrupt = skippedCorrupt
        self.skippedOversized = skippedOversized
        self.skippedOverLimit = skippedOverLimit
    }

    public var totalSkipped: Int {
        skippedUnsupported + skippedCorrupt + skippedOversized + skippedOverLimit
    }

    public var notice: String? {
        var parts = [String]()
        if skippedUnsupported > 0 {
            parts.append("\(skippedUnsupported) unsupported \(skippedUnsupported == 1 ? "file" : "files")")
        }
        if skippedCorrupt > 0 {
            parts.append("\(skippedCorrupt) unreadable \(skippedCorrupt == 1 ? "image" : "images")")
        }
        if skippedOversized > 0 {
            parts.append("\(skippedOversized) over 5 MB")
        }
        if skippedOverLimit > 0 {
            parts.append("\(skippedOverLimit) over max \(ImageAttachmentLimits.maxAttachmentsPerMessage) per message")
        }
        guard !parts.isEmpty else { return nil }
        return "Skipped \(parts.joined(separator: ", "))."
    }
}

public enum ImageAttachmentNormalizer {
    private static let supportedUTTypes: [UTType] = {
        var types = ImageAttachmentLimits.supportedContentTypes
        if let heif = UTType("public.heif") {
            types.append(heif)
        }
        return types
    }()

    public static func isSupportedContentType(_ type: UTType) -> Bool {
        supportedUTTypes.contains { type.conforms(to: $0) }
    }

    public static func isSupportedFileURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty {
            if ImageAttachmentLimits.supportedFileExtensions.contains(ext) {
                return true
            }
            if let utType = UTType(filenameExtension: ext) {
                return isSupportedContentType(utType)
            }
            return false
        }
        if let resourceValues = try? url.resourceValues(forKeys: [.contentTypeKey]),
           let contentType = resourceValues.contentType {
            return isSupportedContentType(contentType)
        }
        return false
    }

    public static func normalize(
        fileURL: URL,
        id: String = UUID().uuidString.lowercased(),
        maxLongestEdge: Int = ImageAttachmentLimits.maxLongestEdge,
        maxEncodedByteSize: Int = ImageAttachmentLimits.maxEncodedByteSize
    ) throws -> DraftImageAttachment {
        guard isSupportedFileURL(fileURL) else {
            throw ImageAttachmentNormalizationError.unsupportedType
        }
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            throw ImageAttachmentNormalizationError.unreadableOrCorrupt
        }
        return try normalize(
            data: data,
            id: id,
            maxLongestEdge: maxLongestEdge,
            maxEncodedByteSize: maxEncodedByteSize
        )
    }

    public static func normalize(
        data: Data,
        id: String = UUID().uuidString.lowercased(),
        maxLongestEdge: Int = ImageAttachmentLimits.maxLongestEdge,
        maxEncodedByteSize: Int = ImageAttachmentLimits.maxEncodedByteSize
    ) throws -> DraftImageAttachment {
        guard !data.isEmpty else {
            throw ImageAttachmentNormalizationError.unreadableOrCorrupt
        }
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            throw ImageAttachmentNormalizationError.unreadableOrCorrupt
        }
        if let typeIdentifier = CGImageSourceGetType(source) as String? {
            if let utType = UTType(typeIdentifier), !isSupportedContentType(utType) {
                throw ImageAttachmentNormalizationError.unsupportedType
            }
        }
        guard CGImageSourceGetCount(source) > 0 else {
            throw ImageAttachmentNormalizationError.unreadableOrCorrupt
        }

        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawWidth = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let rawHeight = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        let longestRaw = max(rawWidth, rawHeight)
        let targetMaxEdge = longestRaw > 0 ? min(longestRaw, maxLongestEdge) : maxLongestEdge

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: targetMaxEdge,
        ]
        guard let normalizedCGImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            throw ImageAttachmentNormalizationError.unreadableOrCorrupt
        }

        let transparent = hasTransparency(normalizedCGImage)
        let encoded = try encodeWithinCap(
            normalizedCGImage,
            transparent: transparent,
            maxEncodedByteSize: maxEncodedByteSize
        )

        return DraftImageAttachment(
            id: id,
            mediaType: encoded.mediaType,
            width: encoded.width,
            height: encoded.height,
            data: encoded.data
        )
    }

    public static func isSupportedImageData(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let typeIdentifier = CGImageSourceGetType(source) as String?,
              let utType = UTType(typeIdentifier) else {
            return false
        }
        return isSupportedContentType(utType)
    }

    public static func normalizeBatch(
        fileURLs: [URL],
        existingCount: Int = 0,
        maxAttachments: Int = ImageAttachmentLimits.maxAttachmentsPerMessage
    ) -> ImageAttachmentBatchResult {
        normalizeBatch(
            items: fileURLs,
            existingCount: existingCount,
            maxAttachments: maxAttachments,
            isSupported: isSupportedFileURL,
            normalizeItem: { try normalize(fileURL: $0) }
        )
    }

    public static func normalizeBatch(
        dataItems: [Data],
        existingCount: Int = 0,
        maxAttachments: Int = ImageAttachmentLimits.maxAttachmentsPerMessage
    ) -> ImageAttachmentBatchResult {
        normalizeBatch(
            items: dataItems,
            existingCount: existingCount,
            maxAttachments: maxAttachments,
            isSupported: isSupportedImageData,
            normalizeItem: { try normalize(data: $0) }
        )
    }

    private static func normalizeBatch<Item>(
        items: [Item],
        existingCount: Int,
        maxAttachments: Int,
        isSupported: (Item) -> Bool,
        normalizeItem: (Item) throws -> DraftImageAttachment
    ) -> ImageAttachmentBatchResult {
        var result = ImageAttachmentBatchResult()
        var remaining = max(0, maxAttachments - existingCount)

        for item in items {
            if remaining <= 0 {
                if !isSupported(item) {
                    result.skippedUnsupported += 1
                } else {
                    result.skippedOverLimit += 1
                }
                continue
            }
            do {
                let normalized = try normalizeItem(item)
                result.accepted.append(normalized)
                remaining -= 1
            } catch let error as ImageAttachmentNormalizationError {
                switch error {
                case .unsupportedType:
                    result.skippedUnsupported += 1
                case .unreadableOrCorrupt:
                    result.skippedCorrupt += 1
                case .exceedsByteSizeLimit:
                    result.skippedOversized += 1
                }
            } catch {
                result.skippedCorrupt += 1
            }
        }
        return result
    }

    private static func hasTransparency(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            break
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return false }
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            return true
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var idx = 3
        let count = pixels.count
        while idx < count {
            if pixels[idx] < 255 {
                return true
            }
            idx += 4
        }
        return false
    }

    private static func encodeImage(
        _ image: CGImage,
        type: UTType,
        jpegQuality: Double? = nil
    ) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            return nil
        }
        var properties: [CFString: Any] = [:]
        if let jpegQuality {
            properties[kCGImageDestinationLossyCompressionQuality] = jpegQuality
        }
        CGImageDestinationAddImage(destination, image, properties.isEmpty ? nil : properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return data as Data
    }

    private static func downscaleImage(_ image: CGImage, factor: Double) -> CGImage? {
        let newWidth = max(1, Int((Double(image.width) * factor).rounded()))
        let newHeight = max(1, Int((Double(image.height) * factor).rounded()))
        guard newWidth < image.width || newHeight < image.height else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let ctx = CGContext(
            data: nil,
            width: newWidth,
            height: newHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
        return ctx.makeImage()
    }

    private static func encodeWithinCap(
        _ initialImage: CGImage,
        transparent: Bool,
        maxEncodedByteSize: Int
    ) throws -> (data: Data, mediaType: String, width: Int, height: Int) {
        var current = initialImage
        if transparent {
            for attempt in 0..<5 {
                if let encoded = encodeImage(current, type: .png), encoded.count <= maxEncodedByteSize {
                    return (encoded, "image/png", current.width, current.height)
                }
                guard attempt < 4, max(current.width, current.height) > 256,
                      let smaller = downscaleImage(current, factor: 0.75) else {
                    break
                }
                current = smaller
            }
            throw ImageAttachmentNormalizationError.exceedsByteSizeLimit
        } else {
            let qualities: [Double] = [0.85, 0.72, 0.58, 0.45, 0.32]
            for attempt in 0..<4 {
                for quality in qualities {
                    if let encoded = encodeImage(current, type: .jpeg, jpegQuality: quality),
                       encoded.count <= maxEncodedByteSize {
                        return (encoded, "image/jpeg", current.width, current.height)
                    }
                }
                guard attempt < 3, max(current.width, current.height) > 256,
                      let smaller = downscaleImage(current, factor: 0.75) else {
                    break
                }
                current = smaller
            }
            throw ImageAttachmentNormalizationError.exceedsByteSizeLimit
        }
    }
}
