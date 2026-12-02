import Foundation
import CoreGraphics
import ImageIO
import CoreImage
import CoreVideo

public struct PixelCoordinate: Equatable, Hashable, Sendable {
    public let x: Int
    public let y: Int
    public init(x: Int, y: Int) { self.x = x; self.y = y }
}

public struct PixelColorSample: Equatable, Sendable {
    public let x: Int
    public let y: Int
    public let color: RGBA
    public var coordinate: PixelCoordinate { PixelCoordinate(x: x, y: y) }
}

public struct PixelMeterReading {
    public let color: RGBA
    public let image: CGImage
    public let pixel: PixelCoordinate
    public let anchor: PixelCoordinate
}

/// An immutable, original-resolution sRGB buffer. Construct this on a background worker once,
/// then sample in O(1). Stored bytes are straight (not premultiplied) RGBA8, row zero at the top.
/// Wide-gamut / HDR colors are converted and clipped to SDR sRGB. CGImage has no EXIF orientation:
/// callers must supply an already oriented raster. Transparent pixels have zero RGB components.
public struct PixelColorBuffer: Sendable {
    public static let maximumDimension = 16_384
    public static let maximumPixelCount = 32 * 1024 * 1024
    public let width: Int
    public let height: Int
    private let bytes: Data

    public init(image: CGImage, maxPixelCount: Int = PixelColorBuffer.maximumPixelCount) throws {
        try Task.checkCancellation()
        let width = image.width, height = image.height
        guard maxPixelCount > 0, maxPixelCount <= Self.maximumPixelCount else { throw ToolError.invalid("像素预算需要在 1 到 33,554,432 之间") }
        guard width > 0, height > 0,
              width <= Self.maximumDimension, height <= Self.maximumDimension,
              width * height <= maxPixelCount else { throw ToolError.invalid("取色图像上限为 16,384 像素 / 边及 32 Mi 像素，请缩小截图范围") }
        guard !image.isMask else { throw ToolError.invalid("图像蒙版没有可采样的 RGB 颜色") }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw ToolError.invalid("无法创建 sRGB 色彩空间") }
        let rowBytes = width * 4
        var storage = Data(count: rowBytes * height)
        try storage.withUnsafeMutableBytes { raw in
            guard let address = raw.baseAddress,
                  let context = CGContext(data: address, width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes, space: space,
                                          bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw ToolError.invalid("无法创建取色位图")
            }
            context.interpolationQuality = .none
            context.setRenderingIntent(.relativeColorimetric)
            context.setBlendMode(.copy)
            // Equal-sized CGImage -> bitmap copies preserve top-first raster scanlines. Quartz's
            // y-up drawing coordinates do not require a CTM flip here; flipping would invert rows.
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            context.flush()
            try Task.checkCancellation()
            let rgba = raw.bindMemory(to: UInt8.self)
            // CGContext requires premultiplied alpha. Normalize once into straight RGBA8 so every
            // later sample uses the same independent RGBA values, without redrawing the image.
            for offset in stride(from: 0, to: rgba.count, by: 4) {
                if offset.isMultiple(of: 65_536) { try Task.checkCancellation() }
                let alpha = Int(rgba[offset + 3])
                if alpha == 0 {
                    rgba[offset] = 0; rgba[offset + 1] = 0; rgba[offset + 2] = 0
                } else if alpha < 255 {
                    for channel in 0..<3 { rgba[offset + channel] = UInt8(min(255, (Int(rgba[offset + channel]) * 255 + alpha / 2) / alpha)) }
                }
            }
        }
        try Task.checkCancellation()
        self.width = width; self.height = height; bytes = storage
    }

    /// x/y are integer pixel coordinates from the original raster's top-left corner.
    public func sample(x: Int, y: Int) throws -> PixelColorSample {
        guard x >= 0, y >= 0, x < width, y < height else { throw ToolError.invalid("像素坐标超出图像范围") }
        let offset = (y * width + x) * 4
        let color = RGBA(r: Double(bytes[offset]) / 255, g: Double(bytes[offset + 1]) / 255, b: Double(bytes[offset + 2]) / 255, a: Double(bytes[offset + 3]) / 255)
        return PixelColorSample(x: x, y: y, color: color)
    }

    public func sample(at coordinate: PixelCoordinate) throws -> PixelColorSample { try sample(x: coordinate.x, y: coordinate.y) }
}

public enum PixelColorTools {
    /// AppKit mouse coordinates are y-up display points; captured raster coordinates are y-down.
    public static func screenPixel(at point: CGPoint, frame: CGRect, width: Int, height: Int) -> PixelCoordinate? {
        guard validDimensions(width, height), frame.size.width > 0, frame.size.height > 0,
              point.x.isFinite, point.y.isFinite, frame.minX.isFinite, frame.minY.isFinite, frame.maxX.isFinite, frame.maxY.isFinite,
              frame.contains(point) else { return nil }
        let x = min(width - 1, Int(floor((point.x - frame.minX) / frame.width * CGFloat(width))))
        let y = min(height - 1, Int(floor((frame.maxY - point.y) / frame.height * CGFloat(height))))
        return PixelCoordinate(x: x, y: y)
    }

    /// Crops only a small loupe from an sRGB screen buffer, avoiding a full-frame RGB copy.
    public static func meterReading(buffer: CVPixelBuffer, at pixel: PixelCoordinate, context: CIContext, diameter: Int = 15) throws -> PixelMeterReading {
        try Task.checkCancellation()
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0, width <= PixelColorBuffer.maximumDimension, height <= PixelColorBuffer.maximumDimension,
              width <= 32_000_000 / height, pixel.x >= 0, pixel.y >= 0, pixel.x < width, pixel.y < height,
              (1...63).contains(diameter) else { throw ToolError.invalid("测色像素或屏幕尺寸无效") }
        let left = max(0, pixel.x - diameter / 2), top = max(0, pixel.y - diameter / 2)
        let right = min(width, pixel.x + diameter / 2 + 1), bottom = min(height, pixel.y + diameter / 2 + 1)
        let rect = CGRect(x: left, y: height - bottom, width: right - left, height: bottom - top)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let source = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: srgb])
        guard let image = context.createCGImage(source.cropped(to: rect), from: rect, format: .RGBA8, colorSpace: srgb) else { throw ToolError.invalid("无法读取屏幕像素") }
        let anchor = PixelCoordinate(x: pixel.x - left, y: pixel.y - top)
        let color = try PixelColorBuffer(image: image).sample(at: anchor).color
        return PixelMeterReading(color: color, image: image, pixel: pixel, anchor: anchor)
    }

    /// Decodes the full raster with EXIF orientation applied. Requesting the original longest
    /// edge prevents shrinking while avoiding substitution of an embedded thumbnail.
    public static func orientedImage(from data: Data, maxPixelCount: Int = PixelColorBuffer.maximumPixelCount) throws -> CGImage {
        try Task.checkCancellation()
        guard !data.isEmpty, data.count <= 50 * 1024 * 1024 else { throw ToolError.invalid("取色图片为空或超过 50 MB") }
        guard maxPixelCount > 0, maxPixelCount <= PixelColorBuffer.maximumPixelCount else { throw ToolError.invalid("取色图片像素预算无效") }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let rawWidth = properties[kCGImagePropertyPixelWidth as String] as? NSNumber,
              let rawHeight = properties[kCGImagePropertyPixelHeight as String] as? NSNumber else { throw ToolError.invalid("无法读取取色图片") }
        let width = rawWidth.intValue, height = rawHeight.intValue
        guard width > 0, height > 0, width <= PixelColorBuffer.maximumDimension, height <= PixelColorBuffer.maximumDimension,
              width <= maxPixelCount / height else { throw ToolError.invalid("取色图片超过像素限额，请导入局部截图") }
        let orientation = (properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        guard (1...8).contains(orientation) else { throw ToolError.invalid("图片方向标记无效") }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                                       kCGImageSourceShouldCacheImmediately: true]
        try Task.checkCancellation()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw ToolError.invalid("取色图片解码失败") }
        try Task.checkCancellation()
        let rotated = (5...8).contains(orientation)
        guard image.width == (rotated ? height : width), image.height == (rotated ? width : height) else {
            throw ToolError.invalid("系统解码后的图片尺寸与原图不一致，无法精确取色")
        }
        return image
    }

    /// Both bounds and returned rectangle use the view's top-left coordinate system. The fit uses
    /// the CGImage's pixel dimensions directly, so Retina scale and odd raster sizes need no rounding.
    public static func aspectFitRect(in bounds: CGRect, imageWidth: Int, imageHeight: Int) -> CGRect? {
        guard validDimensions(imageWidth, imageHeight),
              bounds.origin.x.isFinite, bounds.origin.y.isFinite,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.maxX.isFinite, bounds.maxY.isFinite,
              bounds.size.width > 0, bounds.size.height > 0 else { return nil }
        let scale = min(bounds.width / CGFloat(imageWidth), bounds.height / CGFloat(imageHeight))
        guard scale.isFinite, scale > 0 else { return nil }
        let width = CGFloat(imageWidth) * scale, height = CGFloat(imageHeight) * scale
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let rectangle = CGRect(x: bounds.minX + (bounds.width - width) / 2,
                               y: bounds.minY + (bounds.height - height) / 2,
                               width: width, height: height)
        guard rectangle.minX.isFinite, rectangle.minY.isFinite, rectangle.maxX.isFinite, rectangle.maxY.isFinite else { return nil }
        return rectangle
    }

    /// The visible raster covers a half-open rectangle: left/top included, right/bottom excluded.
    /// Letterbox margins and non-finite input return nil instead of clamping to a nearby edge.
    public static func aspectFitPixel(at point: CGPoint, in bounds: CGRect, imageWidth: Int, imageHeight: Int) -> PixelCoordinate? {
        guard point.x.isFinite, point.y.isFinite,
              let fitted = aspectFitRect(in: bounds, imageWidth: imageWidth, imageHeight: imageHeight),
              point.x >= fitted.minX, point.y >= fitted.minY,
              point.x < fitted.maxX, point.y < fitted.maxY else { return nil }
        let x = Int(floor((point.x - fitted.minX) / fitted.width * CGFloat(imageWidth)))
        let y = Int(floor((point.y - fitted.minY) / fitted.height * CGFloat(imageHeight)))
        // Floating-point rounding just inside maxX/maxY can produce width/height; retain the last
        // valid pixel only after the strict rectangle check above has established an interior hit.
        return PixelCoordinate(x: min(imageWidth - 1, max(0, x)), y: min(imageHeight - 1, max(0, y)))
    }

    private static func validDimensions(_ width: Int, _ height: Int) -> Bool {
        width > 0 && height > 0 && width <= PixelColorBuffer.maximumDimension && height <= PixelColorBuffer.maximumDimension
    }
}
