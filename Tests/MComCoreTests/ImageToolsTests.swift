import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import MComCore

final class ImageToolsTests: XCTestCase {
    private func image(width: Int = 80, height: Int = 40, transparent: Bool = false) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if !transparent { context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))) }
        return try XCTUnwrap(context.makeImage())
    }
    private func jpegFixture(orientation: Int = 1) throws -> Data {
        let result = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "MCom Camera"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 31.2, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 121.3, kCGImagePropertyGPSLongitudeRef: "E"]
        ]
        CGImageDestinationAddImage(destination, try image(), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination)); return result as Data
    }
    func testInspectAndConversionFormatsAndDimensions() throws {
        let png = try ImageTools.png(image())
        let original = try ImageTools.inspect(png)
        XCTAssertEqual(original.typeIdentifier, UTType.png.identifier)
        XCTAssertEqual(original.width, 80); XCTAssertEqual(original.height, 40); XCTAssertEqual(original.frameCount, 1)
        XCTAssertEqual(original.byteCount, png.count)
        let jpeg = try ImageTools.convert(png, format: .jpeg, maximumDimension: 50, quality: 0.8)
        let reduced = try ImageTools.inspect(jpeg)
        XCTAssertEqual(reduced.typeIdentifier, UTType.jpeg.identifier)
        XCTAssertEqual(reduced.width, 50); XCTAssertEqual(reduced.height, 25)
        let largeLimit = try ImageTools.thumbnail(png, maximumDimension: 200)
        XCTAssertEqual(largeLimit.width, 80); XCTAssertEqual(largeLimit.height, 40)
    }
    func testMetadataRemovalAndOrientationNormalization() throws {
        let fixture = try jpegFixture(orientation: 6)
        XCTAssertTrue(try ImageTools.inspect(fixture).metadata.contains("MCom Camera"))
        let preserved = try ImageTools.convert(fixture, format: .jpeg, maximumDimension: 100, removeMetadata: false)
        let preservedInfo = try ImageTools.inspect(preserved)
        XCTAssertTrue(preservedInfo.metadata.contains("MCom Camera"))
        XCTAssertTrue(preservedInfo.metadata.contains("Latitude"))
        XCTAssertEqual(preservedInfo.width, 40); XCTAssertEqual(preservedInfo.height, 80)
        let thumbnail = try ImageTools.thumbnail(preserved, maximumDimension: 100)
        XCTAssertEqual(thumbnail.width, 40); XCTAssertEqual(thumbnail.height, 80)
        let stripped = try ImageTools.convert(fixture, format: .jpeg, maximumDimension: 100, removeMetadata: true)
        let strippedInfo = try ImageTools.inspect(stripped)
        XCTAssertFalse(strippedInfo.metadata.contains("MCom Camera"))
        XCTAssertFalse(strippedInfo.metadata.contains("Latitude"))
    }
    func testJPEGCompositesTransparencyOverWhite() throws {
        let png = try ImageTools.png(image(transparent: true))
        let jpeg = try ImageTools.convert(png, format: .jpeg, maximumDimension: 80)
        let decoded = try ImageTools.thumbnail(jpeg, maximumDimension: 80)
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(decoded, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pointer = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertGreaterThan(pointer[0], 245); XCTAssertGreaterThan(pointer[1], 245); XCTAssertGreaterThan(pointer[2], 245)
    }
    func testQRCodeGenerationDetectionRoundTrip() throws {
        let text = "https://example.com/debug?port=502&mode=rtu"
        let qr = try ImageTools.qrCode(text, correctionLevel: "Q", scale: 8)
        XCTAssertEqual(qr.width, qr.height)
        XCTAssertEqual(qr.width % 8, 0)
        let png = try ImageTools.png(qr)
        XCTAssertEqual(try ImageTools.detectQRCodes(png), [text])
        XCTAssertEqual(try ImageTools.detectQRCodes(ImageTools.png(image())), [])
    }
    func testInvalidImageAndQRInputs() throws {
        XCTAssertThrowsError(try ImageTools.inspect(Data("not an image".utf8)))
        XCTAssertThrowsError(try ImageTools.thumbnail(ImageTools.png(image()), maximumDimension: 0))
        XCTAssertThrowsError(try ImageTools.convert(ImageTools.png(image()), format: .jpeg, quality: .nan))
        XCTAssertThrowsError(try ImageTools.qrCode(""))
        XCTAssertThrowsError(try ImageTools.qrCode("payload", correctionLevel: "invalid"))
        XCTAssertThrowsError(try ImageTools.qrCode(String(repeating: "x", count: 2001)))
    }
    func testAdditionalSystemFormatsRoundTrip() throws {
        let source = try ImageTools.png(image())
        for format in [ImageExportFormat.bmp, .tiff, .gif, .heic] where format.available {
            let converted = try ImageTools.convert(source, format: format, maximumDimension: 60)
            let info = try ImageTools.inspect(converted)
            XCTAssertEqual(info.typeIdentifier, format.typeIdentifier, format.rawValue)
            XCTAssertEqual(info.width, 60, format.rawValue); XCTAssertEqual(info.height, 30, format.rawValue)
        }
    }
    func testJPEGToICOProducesPNGDirectoryAndSquarePadding() throws {
        let jpeg = try jpegFixture()
        let ico = try ImageTools.convert(jpeg, format: .ico, maximumDimension: 1920)
        XCTAssertEqual(Array(ico.prefix(6)), [0, 0, 1, 0, 1, 0])
        XCTAssertEqual(ico[6], 80); XCTAssertEqual(ico[7], 80)
        XCTAssertEqual(Array(ico[22..<30]), [137, 80, 78, 71, 13, 10, 26, 10])
        let payload = ico.subdata(in: 22..<ico.count)
        let info = try ImageTools.inspect(payload)
        XCTAssertEqual(info.width, 80); XCTAssertEqual(info.height, 80)
        let buffer = try PixelColorBuffer(image: ImageTools.thumbnail(payload, maximumDimension: 80))
        XCTAssertEqual(try buffer.sample(x: 0, y: 0).color.a, 0)
        XCTAssertEqual(try buffer.sample(x: 40, y: 40).color.a, 1)
        // The user's JPG → ICO path also needs the Image I/O preview/inspection path to work.
        let decoded = try ImageTools.inspect(ico)
        XCTAssertEqual(decoded.width, 80); XCTAssertEqual(decoded.height, 80)
    }
    func testICO256DirectoryAndNoUpscaling() throws {
        let source = try ImageTools.png(image(width: 600, height: 300))
        let large = try ImageTools.convert(source, format: .ico, maximumDimension: 8192)
        XCTAssertEqual(large[6], 0); XCTAssertEqual(large[7], 0)
        XCTAssertEqual(try ImageTools.inspect(large).width, 256)
        let small = try ImageTools.convert(source, format: .ico, maximumDimension: 32)
        XCTAssertEqual(try ImageTools.inspect(small).width, 32)
        XCTAssertThrowsError(try ImageTools.convert(source, format: .ico, maximumDimension: 0))
    }
    func testBMPAndGIFCompositeTransparency() throws {
        let source = try ImageTools.png(image(transparent: true))
        for format in [ImageExportFormat.bmp, .gif] where format.available {
            let converted = try ImageTools.convert(source, format: format, maximumDimension: 80)
            let buffer = try PixelColorBuffer(image: ImageTools.thumbnail(converted, maximumDimension: 80))
            let sample = try buffer.sample(x: 40, y: 20).color
            XCTAssertEqual(sample.a, 1); XCTAssertGreaterThan(sample.r, 0.98); XCTAssertGreaterThan(sample.g, 0.98); XCTAssertGreaterThan(sample.b, 0.98)
        }
    }
}
