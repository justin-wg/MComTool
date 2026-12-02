import XCTest
import CoreGraphics
import ImageIO
import CoreImage
import CoreVideo
@testable import MComCore

final class PixelColorToolsTests: XCTestCase {
    private func screenBuffer(width: Int = 7, height: Int = 5) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true]
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &result), kCVReturnSuccess)
        let buffer = try XCTUnwrap(result)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * rowBytes + x * 4, color = fixtureColor(x: x % 7, y: y % 5)
                base[offset] = UInt8((color.b * 255).rounded())
                base[offset + 1] = UInt8((color.g * 255).rounded())
                base[offset + 2] = UInt8((color.r * 255).rounded())
                base[offset + 3] = 255
            }
        }
        return buffer
    }
    private func fixtureColor(x: Int, y: Int) -> RGBA {
        // Every row and column differ, so a vertical flip, offset or edge clamp cannot pass by symmetry.
        RGBA(r: Double(30 + x * 29) / 255, g: Double(20 + y * 47) / 255, b: Double(15 + x * 13 + y * 21) / 255)
    }
    private func meterContext() throws -> CIContext {
        let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        return CIContext(options: [.useSoftwareRenderer: true, .workingColorSpace: srgb, .outputColorSpace: srgb])
    }
    private func image(width: Int, height: Int, rgba: [UInt8], space: CGColorSpace? = nil, bitmapInfo: UInt32? = nil) throws -> CGImage {
        let provider = try XCTUnwrap(CGDataProvider(data: Data(rgba) as CFData))
        return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                    space: space ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo ?? (CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.last.rawValue)),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .relativeColorimetric))
    }

    func testOriginalOddRasterDimensionsAndTopLeftRowsArePreserved() throws {
        // Provider bytes use top-first scanlines, with intentionally asymmetric corners.
        let colors: [[UInt8]] = [[255, 0, 0, 255], [0, 255, 0, 255], [255, 255, 0, 255],
                               [0, 255, 255, 255], [255, 0, 255, 255], [0, 0, 255, 255]]
        let buffer = try PixelColorBuffer(image: image(width: 3, height: 2, rgba: colors.flatMap { $0 }))
        XCTAssertEqual(buffer.width, 3); XCTAssertEqual(buffer.height, 2)
        for y in 0..<2 {
            for x in 0..<3 {
                let sample = try buffer.sample(x: x, y: y), expected = colors[y * 3 + x]
                XCTAssertEqual(sample.coordinate, PixelCoordinate(x: x, y: y))
                XCTAssertEqual(sample.color, RGBA(r: Double(expected[0]) / 255, g: Double(expected[1]) / 255, b: Double(expected[2]) / 255))
            }
        }
        XCTAssertEqual(try buffer.sample(x: 0, y: 0).color.hex, "#FF0000")
        XCTAssertEqual(try buffer.sample(x: 2, y: 1).color.hex, "#0000FF")
        for _ in 0..<100 { XCTAssertEqual(try buffer.sample(at: PixelCoordinate(x: 1, y: 1)).color.hex, "#FF00FF") }
    }

    func testScreenPixelFlipsAppKitYUpIntoRasterYDown() {
        let frame = CGRect(x: 100, y: 200, width: 80, height: 40)
        XCTAssertEqual(PixelColorTools.screenPixel(at: CGPoint(x: 100, y: 239.75), frame: frame, width: 160, height: 80), PixelCoordinate(x: 0, y: 0))
        XCTAssertEqual(PixelColorTools.screenPixel(at: CGPoint(x: 140, y: 220), frame: frame, width: 160, height: 80), PixelCoordinate(x: 80, y: 40))
        XCTAssertEqual(PixelColorTools.screenPixel(at: CGPoint(x: 179.75, y: 200.25), frame: frame, width: 160, height: 80), PixelCoordinate(x: 159, y: 79))
        // AppKit's half-open display rectangle includes its bottom edge, which maps to the last row.
        XCTAssertEqual(PixelColorTools.screenPixel(at: CGPoint(x: 100, y: 200), frame: frame, width: 160, height: 80), PixelCoordinate(x: 0, y: 79))
    }

    func testScreenPixelSupportsNegativeDisplayOriginsAndRetinaOddSizes() {
        let frame = CGRect(x: -200, y: -80, width: 76.5, height: 38.5)
        XCTAssertEqual(PixelColorTools.screenPixel(at: CGPoint(x: -199.25, y: -42.25), frame: frame, width: 153, height: 77), PixelCoordinate(x: 1, y: 1))
        XCTAssertEqual(PixelColorTools.screenPixel(at: CGPoint(x: -123.75, y: -79.75), frame: frame, width: 153, height: 77), PixelCoordinate(x: 152, y: 76))
        XCTAssertEqual(PixelColorTools.screenPixel(at: CGPoint(x: frame.minX, y: frame.maxY.nextDown), frame: frame, width: 153, height: 77), PixelCoordinate(x: 0, y: 0))
        let asymmetricScale = CGRect(x: -300, y: 50, width: 100, height: 50)
        XCTAssertEqual(PixelColorTools.screenPixel(at: CGPoint(x: -250, y: 75), frame: asymmetricScale, width: 203, height: 101), PixelCoordinate(x: 101, y: 50))
    }

    func testScreenPixelRejectsOutsideEdgesAndInvalidGeometry() {
        let frame = CGRect(x: -100, y: -50, width: 100, height: 50)
        for point in [CGPoint(x: -100.01, y: -25), CGPoint(x: 0, y: -25), CGPoint(x: -50, y: 0), CGPoint(x: -50, y: -50.01), CGPoint(x: CGFloat.nan, y: -25), CGPoint(x: -50, y: CGFloat.infinity)] {
            XCTAssertNil(PixelColorTools.screenPixel(at: point, frame: frame, width: 200, height: 100))
        }
        for dimensions in [(0, 10), (10, 0), (-1, 10), (Int.max, 10)] { XCTAssertNil(PixelColorTools.screenPixel(at: CGPoint(x: -50, y: -25), frame: frame, width: dimensions.0, height: dimensions.1)) }
        for invalid in [CGRect.zero, CGRect(x: 0, y: 0, width: -1, height: 10), CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 10), CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10)] {
            XCTAssertNil(PixelColorTools.screenPixel(at: CGPoint(x: 1, y: 1), frame: invalid, width: 20, height: 20))
        }
    }

    func testMeterReadingCropsAsymmetricBGRAWithCorrectTopRowAndCenterAnchor() throws {
        let buffer = try screenBuffer(), context = try meterContext()
        let reading = try PixelColorTools.meterReading(buffer: buffer, at: PixelCoordinate(x: 3, y: 2), context: context, diameter: 3)
        XCTAssertEqual(reading.pixel, PixelCoordinate(x: 3, y: 2))
        XCTAssertEqual(reading.anchor, PixelCoordinate(x: 1, y: 1))
        XCTAssertEqual(reading.image.width, 3); XCTAssertEqual(reading.image.height, 3)
        XCTAssertEqual(reading.color.hex, fixtureColor(x: 3, y: 2).hex)
        let crop = try PixelColorBuffer(image: reading.image)
        for y in 0..<3 {
            for x in 0..<3 { XCTAssertEqual(try crop.sample(x: x, y: y).color.hex, fixtureColor(x: x + 2, y: y + 1).hex) }
        }
    }

    func testMeterReadingEdgeAnchorsAndOnePixelDiameter() throws {
        let buffer = try screenBuffer(), context = try meterContext()
        let cases: [(PixelCoordinate, PixelCoordinate, PixelCoordinate)] = [
            (PixelCoordinate(x: 0, y: 0), PixelCoordinate(x: 0, y: 0), PixelCoordinate(x: 0, y: 0)),
            (PixelCoordinate(x: 6, y: 0), PixelCoordinate(x: 1, y: 0), PixelCoordinate(x: 5, y: 0)),
            (PixelCoordinate(x: 0, y: 4), PixelCoordinate(x: 0, y: 1), PixelCoordinate(x: 0, y: 3)),
            (PixelCoordinate(x: 6, y: 4), PixelCoordinate(x: 1, y: 1), PixelCoordinate(x: 5, y: 3))
        ]
        for (pixel, anchor, origin) in cases {
            let reading = try PixelColorTools.meterReading(buffer: buffer, at: pixel, context: context, diameter: 3)
            XCTAssertEqual(reading.anchor, anchor)
            XCTAssertEqual(reading.image.width, 2); XCTAssertEqual(reading.image.height, 2)
            XCTAssertEqual(reading.color.hex, fixtureColor(x: pixel.x, y: pixel.y).hex)
            let crop = try PixelColorBuffer(image: reading.image)
            for y in 0..<2 { for x in 0..<2 { XCTAssertEqual(try crop.sample(x: x, y: y).color.hex, fixtureColor(x: origin.x + x, y: origin.y + y).hex) } }
        }
        for y in 0..<5 {
            for x in 0..<7 {
                let reading = try PixelColorTools.meterReading(buffer: buffer, at: PixelCoordinate(x: x, y: y), context: context, diameter: 1)
                XCTAssertEqual(reading.image.width, 1); XCTAssertEqual(reading.image.height, 1)
                XCTAssertEqual(reading.anchor, PixelCoordinate(x: 0, y: 0))
                XCTAssertEqual(reading.color.hex, fixtureColor(x: x, y: y).hex)
            }
        }
    }

    func testMeterReadingClampsLoupeToRasterAndRejectsInvalidParameters() throws {
        let buffer = try screenBuffer(), context = try meterContext()
        let reading = try PixelColorTools.meterReading(buffer: buffer, at: PixelCoordinate(x: 5, y: 3), context: context, diameter: 63)
        XCTAssertEqual(reading.image.width, 7); XCTAssertEqual(reading.image.height, 5)
        XCTAssertEqual(reading.anchor, PixelCoordinate(x: 5, y: 3))
        XCTAssertEqual(reading.color.hex, fixtureColor(x: 5, y: 3).hex)
        for diameter in [-1, 0, 64, Int.max] { XCTAssertThrowsError(try PixelColorTools.meterReading(buffer: buffer, at: PixelCoordinate(x: 3, y: 2), context: context, diameter: diameter)) }
        for pixel in [PixelCoordinate(x: -1, y: 0), PixelCoordinate(x: 0, y: -1), PixelCoordinate(x: 7, y: 0), PixelCoordinate(x: 0, y: 5), PixelCoordinate(x: Int.max, y: Int.max)] {
            XCTAssertThrowsError(try PixelColorTools.meterReading(buffer: buffer, at: pixel, context: context))
        }
        let wide = try screenBuffer(width: PixelColorBuffer.maximumDimension + 1, height: 1)
        XCTAssertThrowsError(try PixelColorTools.meterReading(buffer: wide, at: PixelCoordinate(x: 0, y: 0), context: context))
    }

    func testCanceledMeterReadingStopsBeforeRendering() async throws {
        let buffer = try screenBuffer(), context = try meterContext()
        let task = Task.detached { () throws -> PixelMeterReading in
            withUnsafeCurrentTask { $0?.cancel() }
            return try PixelColorTools.meterReading(buffer: buffer, at: PixelCoordinate(x: 1, y: 1), context: context)
        }
        do { _ = try await task.value; XCTFail("Canceled sampling should throw") } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testPremultipliedConversionReturnsStraightRGBAndOriginalAlpha() throws {
        let buffer = try PixelColorBuffer(image: image(width: 2, height: 1, rgba: [200, 100, 50, 128, 230, 40, 180, 0]))
        let visible = try buffer.sample(x: 0, y: 0).color
        XCTAssertEqual(visible.r, 200.0 / 255, accuracy: 1.1 / 255)
        XCTAssertEqual(visible.g, 100.0 / 255, accuracy: 1.1 / 255)
        XCTAssertEqual(visible.b, 50.0 / 255, accuracy: 1.1 / 255)
        XCTAssertEqual(visible.a, 128.0 / 255, accuracy: 0.001)
        XCTAssertEqual(try buffer.sample(x: 1, y: 0).color, RGBA(r: 0, g: 0, b: 0, a: 0))
    }

    func testBGRAPremultipliedSourceIsConvertedToRGBA() throws {
        let buffer = try PixelColorBuffer(image: image(width: 1, height: 1, rgba: [7, 21, 231, 255],
                                                     bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue))
        XCTAssertEqual(try buffer.sample(x: 0, y: 0).color, RGBA(r: 231.0 / 255, g: 21.0 / 255, b: 7.0 / 255))
    }

    func testDisplayP3ConvertsIntoSRGBInsteadOfReinterpretingBytes() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)), srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let input = [179, 51, 51, 255].map(UInt8.init)
        let source = try XCTUnwrap(CGColor(colorSpace: p3, components: [179.0 / 255, 51.0 / 255, 51.0 / 255, 1]))
        let converted = try XCTUnwrap(source.converted(to: srgb, intent: .relativeColorimetric, options: nil))
        let components = try XCTUnwrap(converted.components)
        let buffer = try PixelColorBuffer(image: image(width: 1, height: 1, rgba: input, space: p3))
        let actual = try buffer.sample(x: 0, y: 0).color
        XCTAssertEqual(actual.r, Double(components[0]), accuracy: 2.1 / 255)
        XCTAssertEqual(actual.g, Double(components[1]), accuracy: 2.1 / 255)
        XCTAssertEqual(actual.b, Double(components[2]), accuracy: 2.1 / 255)
        XCTAssertGreaterThan(actual.r, 179.0 / 255 + 0.02)
        XCTAssertEqual(actual.a, 1)
    }

    func testGrayscaleSourceIsExpandedToEqualRGBChannels() throws {
        let provider = try XCTUnwrap(CGDataProvider(data: Data([UInt8(128)]) as CFData))
        let gray = try XCTUnwrap(CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 1,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                        provider: provider, decode: nil, shouldInterpolate: false, intent: .relativeColorimetric))
        let color = try PixelColorBuffer(image: gray).sample(x: 0, y: 0).color
        XCTAssertEqual(color.r, color.g); XCTAssertEqual(color.g, color.b); XCTAssertEqual(color.a, 1)
        XCTAssertGreaterThan(color.r, 0.1); XCTAssertLessThan(color.r, 0.9)
    }

    func testSamplingAndImageBudgetsRejectInvalidInputs() throws {
        let source = try image(width: 2, height: 2, rgba: Array(repeating: UInt8(255), count: 16))
        let buffer = try PixelColorBuffer(image: source)
        for coordinate in [PixelCoordinate(x: -1, y: 0), PixelCoordinate(x: 0, y: -1), PixelCoordinate(x: 2, y: 0), PixelCoordinate(x: 0, y: 2), PixelCoordinate(x: Int.max, y: Int.max)] {
            XCTAssertThrowsError(try buffer.sample(at: coordinate))
        }
        XCTAssertThrowsError(try PixelColorBuffer(image: source, maxPixelCount: 3))
        XCTAssertNoThrow(try PixelColorBuffer(image: source, maxPixelCount: 4))
        XCTAssertThrowsError(try PixelColorBuffer(image: source, maxPixelCount: 0))
        XCTAssertThrowsError(try PixelColorBuffer(image: source, maxPixelCount: PixelColorBuffer.maximumPixelCount + 1))
        let oversized = try image(width: PixelColorBuffer.maximumDimension + 1, height: 1, rgba: Array(repeating: UInt8(255), count: (PixelColorBuffer.maximumDimension + 1) * 4))
        XCTAssertThrowsError(try PixelColorBuffer(image: oversized))
    }

    func testImageMasksAreRejected() throws {
        let provider = try XCTUnwrap(CGDataProvider(data: Data([UInt8(0), 255, 128, 64]) as CFData))
        let mask = try XCTUnwrap(CGImage(maskWidth: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 2, provider: provider, decode: nil, shouldInterpolate: false))
        XCTAssertThrowsError(try PixelColorBuffer(image: mask))
    }

    func testAspectFitVerticalLetterboxAndNonzeroOrigin() throws {
        let bounds = CGRect(x: 10, y: 20, width: 120, height: 120)
        let rectangle = try XCTUnwrap(PixelColorTools.aspectFitRect(in: bounds, imageWidth: 3, imageHeight: 2))
        XCTAssertEqual(rectangle, CGRect(x: 10, y: 40, width: 120, height: 80))
        XCTAssertEqual(PixelColorTools.aspectFitPixel(at: CGPoint(x: 10, y: 40), in: bounds, imageWidth: 3, imageHeight: 2), PixelCoordinate(x: 0, y: 0))
        XCTAssertEqual(PixelColorTools.aspectFitPixel(at: CGPoint(x: 69.9, y: 79.9), in: bounds, imageWidth: 3, imageHeight: 2), PixelCoordinate(x: 1, y: 0))
        XCTAssertEqual(PixelColorTools.aspectFitPixel(at: CGPoint(x: 69.9, y: 80.1), in: bounds, imageWidth: 3, imageHeight: 2), PixelCoordinate(x: 1, y: 1))
        XCTAssertNil(PixelColorTools.aspectFitPixel(at: CGPoint(x: 30, y: 39.99), in: bounds, imageWidth: 3, imageHeight: 2))
        XCTAssertNil(PixelColorTools.aspectFitPixel(at: CGPoint(x: 30, y: 120), in: bounds, imageWidth: 3, imageHeight: 2))
    }

    func testAspectFitHorizontalLetterboxAndHalfOpenBoundaries() throws {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
        let rectangle = try XCTUnwrap(PixelColorTools.aspectFitRect(in: bounds, imageWidth: 2, imageHeight: 4))
        XCTAssertEqual(rectangle, CGRect(x: 25, y: 0, width: 50, height: 100))
        XCTAssertNil(PixelColorTools.aspectFitPixel(at: CGPoint(x: 24.99, y: 50), in: bounds, imageWidth: 2, imageHeight: 4))
        XCTAssertNil(PixelColorTools.aspectFitPixel(at: CGPoint(x: 75, y: 50), in: bounds, imageWidth: 2, imageHeight: 4))
        XCTAssertNil(PixelColorTools.aspectFitPixel(at: CGPoint(x: 25, y: 100), in: bounds, imageWidth: 2, imageHeight: 4))
        XCTAssertEqual(PixelColorTools.aspectFitPixel(at: CGPoint(x: 25, y: 0), in: bounds, imageWidth: 2, imageHeight: 4), PixelCoordinate(x: 0, y: 0))
        XCTAssertEqual(PixelColorTools.aspectFitPixel(at: CGPoint(x: rectangle.maxX.nextDown, y: rectangle.maxY.nextDown), in: bounds, imageWidth: 2, imageHeight: 4), PixelCoordinate(x: 1, y: 3))
    }

    func testRetinaAndOddImageDimensionsDoNotRoundTheFit() throws {
        let bounds = CGRect(x: 0, y: 0, width: 76.5, height: 38.5)
        XCTAssertEqual(PixelColorTools.aspectFitRect(in: bounds, imageWidth: 153, imageHeight: 77), bounds)
        XCTAssertEqual(PixelColorTools.aspectFitPixel(at: CGPoint(x: 0.75, y: 0.75), in: bounds, imageWidth: 153, imageHeight: 77), PixelCoordinate(x: 1, y: 1))
        XCTAssertEqual(PixelColorTools.aspectFitPixel(at: CGPoint(x: 76.25, y: 38.25), in: bounds, imageWidth: 153, imageHeight: 77), PixelCoordinate(x: 152, y: 76))
        let oddBounds = CGRect(x: 7, y: 11, width: 100, height: 80)
        let fitted = try XCTUnwrap(PixelColorTools.aspectFitRect(in: oddBounds, imageWidth: 7, imageHeight: 3))
        for y in 0..<3 {
            for x in 0..<7 {
                let point = CGPoint(x: fitted.minX + (CGFloat(x) + 0.5) / 7 * fitted.width, y: fitted.minY + (CGFloat(y) + 0.5) / 3 * fitted.height)
                XCTAssertEqual(PixelColorTools.aspectFitPixel(at: point, in: oddBounds, imageWidth: 7, imageHeight: 3), PixelCoordinate(x: x, y: y))
            }
        }
    }

    func testInvalidGeometryFailsWithoutClampingOrIntegerOverflow() {
        let valid = CGRect(x: 0, y: 0, width: 100, height: 100)
        for size in [(0, 1), (1, 0), (-1, 1), (Int.max, 2)] { XCTAssertNil(PixelColorTools.aspectFitRect(in: valid, imageWidth: size.0, imageHeight: size.1)) }
        for bounds in [CGRect.zero, CGRect(x: 0, y: 0, width: -1, height: 100), CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100), CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 100)] {
            XCTAssertNil(PixelColorTools.aspectFitRect(in: bounds, imageWidth: 2, imageHeight: 2))
        }
        for point in [CGPoint(x: -0.001, y: 50), CGPoint(x: 101, y: 50), CGPoint(x: 50, y: CGFloat.nan), CGPoint(x: CGFloat.infinity, y: 50)] {
            XCTAssertNil(PixelColorTools.aspectFitPixel(at: point, in: valid, imageWidth: 2, imageHeight: 2))
        }
    }

    func testCancelledWorkerRejectsPixelConversionBeforeAllocation() async throws {
        let source = try image(width: 1, height: 1, rgba: [255, 0, 0, 255])
        let cancelled = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try PixelColorBuffer(image: source); return false }
            catch is CancellationError { return true }
            catch { return false }
        }.value
        XCTAssertTrue(cancelled)
    }

    func testImportPreservesLongerThan8192RasterAndColoredEdges() throws {
        let width = 8193
        var rgba = [UInt8](repeating: 255, count: width * 2 * 4)
        rgba.replaceSubrange((width - 1) * 4..<width * 4, with: [255, 0, 0, 255])
        rgba.replaceSubrange(width * 4..<width * 4 + 4, with: [0, 0, 255, 255])
        let decoded = try PixelColorTools.orientedImage(from: ImageTools.png(image(width: width, height: 2, rgba: rgba)))
        XCTAssertEqual(decoded.width, width); XCTAssertEqual(decoded.height, 2)
        let buffer = try PixelColorBuffer(image: decoded)
        XCTAssertEqual(try buffer.sample(x: width - 1, y: 0).color.hex, "#FF0000")
        XCTAssertEqual(try buffer.sample(x: 0, y: 1).color.hex, "#0000FF")
        XCTAssertEqual(try buffer.sample(x: width - 2, y: 0).color.hex, "#FFFFFF")
    }

    func testImportAppliesEXIFOrientationAtFullResolution() throws {
        let source = try image(width: 2, height: 3, rgba: [255, 0, 0, 255, 0, 255, 0, 255,
                                                        0, 0, 255, 255, 255, 255, 0, 255,
                                                        255, 0, 255, 255, 0, 255, 255, 255])
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.tiff" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, source, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let decoded = try PixelColorTools.orientedImage(from: data as Data)
        XCTAssertEqual(decoded.width, 3); XCTAssertEqual(decoded.height, 2)
        let buffer = try PixelColorBuffer(image: decoded)
        XCTAssertEqual(try buffer.sample(x: 0, y: 0).color.hex, "#FF00FF")
        XCTAssertEqual(try buffer.sample(x: 2, y: 1).color.hex, "#00FF00")
    }

    func testImportRejectsInvalidAndOversizedRastersBeforeSampling() throws {
        let data = try ImageTools.png(image(width: 2, height: 2, rgba: Array(repeating: 255, count: 16)))
        XCTAssertThrowsError(try PixelColorTools.orientedImage(from: data, maxPixelCount: 3))
        XCTAssertNoThrow(try PixelColorTools.orientedImage(from: data, maxPixelCount: 4))
        XCTAssertThrowsError(try PixelColorTools.orientedImage(from: Data()))
        XCTAssertThrowsError(try PixelColorTools.orientedImage(from: Data("not an image".utf8)))
        let width = PixelColorBuffer.maximumDimension + 1
        let oversized = try ImageTools.png(image(width: width, height: 1, rgba: Array(repeating: 255, count: width * 4)))
        XCTAssertThrowsError(try PixelColorTools.orientedImage(from: oversized))
    }
}
