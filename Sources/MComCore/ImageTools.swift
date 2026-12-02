import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

public enum ImageExportFormat: String, CaseIterable, Sendable {
    case png = "PNG", jpeg = "JPEG", bmp = "BMP", tiff = "TIFF", gif = "GIF", heic = "HEIC", ico = "ICO"
    public var typeIdentifier: String {
        switch self {
        case .png: return UTType.png.identifier
        case .jpeg: return UTType.jpeg.identifier
        case .bmp: return "com.microsoft.bmp"
        case .tiff: return UTType.tiff.identifier
        case .gif: return UTType.gif.identifier
        case .heic: return UTType.heic.identifier
        case .ico: return "com.microsoft.ico"
        }
    }
    public var fileExtension: String { self == .jpeg ? "jpg" : rawValue.lowercased() }
    public var mimeType: String { UTType(typeIdentifier)?.preferredMIMEType ?? (self == .ico ? "image/vnd.microsoft.icon" : "application/octet-stream") }
    public var available: Bool { self == .ico || ((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []).contains(typeIdentifier) }
    public var supportsQuality: Bool { self == .jpeg || self == .heic }
    public var supportsMetadata: Bool { self == .png || self == .jpeg || self == .tiff || self == .heic }
    public var explanation: String {
        switch self {
        case .ico: return "ICO：单尺寸 PNG 图标，最长边最多 256 px；保持比例并补透明边至方形，不放大原图。"
        case .gif: return "GIF：仅转换第一帧，最多 256 色；透明区域以白色填充，不保留动画与拍摄元数据。"
        case .bmp: return "BMP：不透明位图，透明区域以白色填充；不保留拍摄元数据。"
        case .jpeg: return "JPEG：有损压缩，透明区域以白色填充。"
        case .heic: return "HEIC：有损压缩，透明区域以白色填充；取决于本机系统编码器支持。"
        case .png, .tiff: return "保留透明度；只导出第一帧，最长边限制不会放大原图。"
        }
    }
}

public struct ImageInformation: Sendable {
    public let typeIdentifier: String
    public let width: Int
    public let height: Int
    public let frameCount: Int
    public let byteCount: Int
    public let metadata: String
    public var format: String { UTType(typeIdentifier)?.preferredFilenameExtension?.uppercased() ?? typeIdentifier }
    public var mimeType: String { UTType(typeIdentifier)?.preferredMIMEType ?? "application/octet-stream" }
}

public enum ImageTools {
    public static let maximumFileBytes = 50 * 1024 * 1024
    public static let maximumInputPixels = 100_000_000

    private static func source(_ data: Data) throws -> CGImageSource {
        guard !data.isEmpty, data.count <= maximumFileBytes else { throw ToolError.invalid("图片为空或超过 50 MB 上限") }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight as String] as? NSNumber,
              width.intValue > 0, height.intValue > 0 else { throw ToolError.invalid("无法读取图片，支持 Image I/O 可识别的位图格式") }
        guard width.doubleValue * height.doubleValue <= Double(maximumInputPixels) else { throw ToolError.invalid("图片超过 1 亿像素上限，请先缩小图片") }
        return source
    }

    public static func inspect(_ data: Data) throws -> ImageInformation {
        let source = try source(data)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        let width = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? 0
        let json = try JSONSerialization.data(withJSONObject: jsonSafe(properties), options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed])
        return ImageInformation(typeIdentifier: CGImageSourceGetType(source) as String? ?? "public.image", width: width, height: height, frameCount: CGImageSourceGetCount(source), byteCount: data.count, metadata: String(decoding: json, as: UTF8.self))
    }

    private static func jsonSafe(_ value: Any) -> Any {
        if let values = value as? [String: Any] { return values.mapValues(jsonSafe) }
        if let values = value as? [Any] { return values.map(jsonSafe) }
        if let data = value as? Data { return "<\(data.count) bytes>" }
        if value is String || value is NSNumber || value is NSNull { return value }
        return String(describing: value)
    }

    public static func thumbnail(_ data: Data, maximumDimension: Int = 1600) throws -> CGImage {
        guard (1...8192).contains(maximumDimension) else { throw ToolError.invalid("最长边必须为 1…8192 像素") }
        let source = try source(data)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
        let width = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? maximumDimension
        let height = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? maximumDimension
        let ratio = min(1.0, Double(maximumDimension) / Double(max(width, height)))
        guard Double(width) * Double(height) * ratio * ratio <= 32_000_000 else { throw ToolError.invalid("导出位图超过 3200 万像素，请减小最长边") }
        // Always downsample while decoding; do not allocate a full-resolution bitmap first.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: min(maximumDimension, max(width, height)), kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw ToolError.invalid("图片解码失败") }
        return image
    }

    public static func convert(_ data: Data, format: ImageExportFormat, maximumDimension: Int = 1920, quality: Double = 0.9, removeMetadata: Bool = true) throws -> Data {
        guard quality.isFinite, (0...1).contains(quality) else { throw ToolError.invalid("压缩质量必须为 0…1") }
        guard (1...8192).contains(maximumDimension) else { throw ToolError.invalid("最长边必须为 1…8192 像素") }
        guard format.available else { throw ToolError.invalid("此 macOS 没有 \(format.rawValue) 编码器，请选择其他输出格式") }
        var image = try thumbnail(data, maximumDimension: format == .ico ? min(256, maximumDimension) : maximumDimension)
        if [.jpeg, .bmp, .gif, .heic].contains(format) {
            // Formats with inconsistent alpha support use an explicit white background.
            guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ToolError.invalid("无法创建不透明位图") }
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
            guard let flattened = context.makeImage() else { throw ToolError.invalid("透明通道合成失败") }; image = flattened
        }
        if format == .ico { return try icon(image) }
        var properties = [String: Any]()
        if !removeMetadata, format.supportsMetadata {
            let source = try source(data)
            properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
            // The decoded bitmap has already been rotated. Prevent a second rotation on export.
            properties[kCGImagePropertyOrientation as String] = 1
            properties[kCGImagePropertyPixelWidth as String] = image.width
            properties[kCGImagePropertyPixelHeight as String] = image.height
            if var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] { tiff[kCGImagePropertyTIFFOrientation as String] = 1; properties[kCGImagePropertyTIFFDictionary as String] = tiff }
            if var exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] { exif[kCGImagePropertyExifPixelXDimension as String] = image.width; exif[kCGImagePropertyExifPixelYDimension as String] = image.height; properties[kCGImagePropertyExifDictionary as String] = exif }
        }
        if format.supportsQuality { properties[kCGImageDestinationLossyCompressionQuality as String] = quality }
        return try encode(image, typeIdentifier: format.typeIdentifier, properties: properties)
    }

    public static func png(_ image: CGImage) throws -> Data { try encode(image, typeIdentifier: UTType.png.identifier, properties: [:]) }

    /// ICO stores a conventional directory entry followed by an actual PNG payload. Image I/O
    /// can decode this even on systems whose Image I/O destinations do not include ICO.
    private static func icon(_ image: CGImage) throws -> Data {
        let side = max(image.width, image.height)
        guard (1...256).contains(side), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ToolError.invalid("无法创建 ICO 位图") }
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))
        context.draw(image, in: CGRect(x: (side - image.width) / 2, y: (side - image.height) / 2, width: image.width, height: image.height))
        guard let square = context.makeImage() else { throw ToolError.invalid("无法生成 ICO 图像") }
        let payload = try png(square)
        var result = Data()
        func little(_ value: UInt32, bytes: Int) { for index in 0..<bytes { result.append(UInt8(truncatingIfNeeded: value >> (index * 8))) } }
        little(0, bytes: 2); little(1, bytes: 2); little(1, bytes: 2)
        result.append(side == 256 ? 0 : UInt8(side)); result.append(side == 256 ? 0 : UInt8(side))
        result.append(contentsOf: [0, 0]); little(1, bytes: 2); little(32, bytes: 2)
        little(UInt32(payload.count), bytes: 4); little(22, bytes: 4)
        result.append(payload); return result
    }

    private static func encode(_ image: CGImage, typeIdentifier: String, properties: [String: Any]) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, typeIdentifier as CFString, 1, nil) else { throw ToolError.invalid("无法创建图片编码器") }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ToolError.invalid("图片导出失败") }
        return output as Data
    }

    public static func qrCode(_ text: String, correctionLevel: String = "M", scale: Int = 10) throws -> CGImage {
        guard !text.isEmpty else { throw ToolError.invalid("请输入二维码内容") }
        guard text.utf8.count <= 2000 else { throw ToolError.invalid("二维码内容最多 2000 个 UTF-8 字节") }
        guard ["L", "M", "Q", "H"].contains(correctionLevel), (2...32).contains(scale) else { throw ToolError.invalid("二维码纠错等级或缩放参数无效") }
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { throw ToolError.invalid("系统二维码生成器不可用") }
        filter.setValue(Data(text.utf8), forKey: "inputMessage"); filter.setValue(correctionLevel, forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage, let raw = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: output.extent.integral) else { throw ToolError.invalid("内容超过当前纠错等级的二维码容量") }
        // Four white modules on each side are a quiet zone; scale only by whole pixels.
        let width = (raw.width + 8) * scale, height = (raw.height + 8) * scale
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw ToolError.invalid("无法创建二维码位图") }
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        context.interpolationQuality = .none; context.setShouldAntialias(false)
        context.draw(raw, in: CGRect(x: CGFloat(4 * scale), y: CGFloat(4 * scale), width: CGFloat(raw.width * scale), height: CGFloat(raw.height * scale)))
        guard let image = context.makeImage() else { throw ToolError.invalid("二维码生成失败") }; return image
    }

    public static func detectQRCodes(_ data: Data) throws -> [String] {
        // The thumbnail path applies EXIF orientation and bounds memory before Vision runs.
        let image = try thumbnail(data, maximumDimension: 4096)
        let request = VNDetectBarcodesRequest(); request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }
}
