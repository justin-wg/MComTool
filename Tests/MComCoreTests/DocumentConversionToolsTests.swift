import XCTest
import AppKit
import PDFKit
import CoreGraphics
import CoreText
@testable import MComCore

final class DocumentConversionToolsTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MComTool-Doc-Test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private func file(_ data: Data, name: String, directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name); try data.write(to: url); return url
    }
    private func pdfFixture(text: Bool = true, pages: Int = 2) throws -> Data {
        let data = NSMutableData(); var rectangle = CGRect(x: 0, y: 0, width: 300, height: 200)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &rectangle, nil))
        for page in 1...pages {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [page == 1 ? 1 : 0, page == 2 ? 1 : 0, 0, 1])!)
            context.fill(rectangle)
            if text {
                let value = NSAttributedString(string: "Page \(page): conversion fixture", attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black])
                let setter = CTFramesetterCreateWithAttributedString(value as CFAttributedString)
                let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: rectangle.insetBy(dx: 20, dy: 20), transform: nil), nil)
                CTFrameDraw(frame, context)
            }
            context.endPDFPage()
        }
        context.closePDF(); return data as Data
    }
    private func pngFixture() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0.2, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        return try ImageTools.png(XCTUnwrap(context.makeImage()))
    }
    func testPageRangeBoundariesOrderAndDeduplication() throws {
        XCTAssertEqual(try DocumentConversionTools.selectedPages("", pageCount: 3), [1, 2, 3])
        XCTAssertEqual(try DocumentConversionTools.selectedPages("3, 1-2,2", pageCount: 4), [3, 1, 2])
        for invalid in ["0", "4", "2-1", "1,", "x", "1--2"] { XCTAssertThrowsError(try DocumentConversionTools.selectedPages(invalid, pageCount: 3), invalid) }
        XCTAssertThrowsError(try DocumentConversionTools.selectedPages("", pageCount: 201))
        XCTAssertEqual(try DocumentConversionTools.selectedPages("200-201", pageCount: 201), [200, 201])
        XCTAssertThrowsError(try DocumentConversionTools.selectedPages("1-201", pageCount: 201))
    }
    func testPDFPagesRenderToImagesWithSelectionAndColor() throws {
        let directory = try directory(), source = try file(pdfFixture(text: false), name: "source.pdf", directory: directory)
        var options = DocumentConversionOptions(operation: .pdfImages); options.pageRange = "2,1"; options.maximumDimension = 120
        let result = try DocumentConversionTools.convert(files: [source], options: options)
        XCTAssertEqual(result.files.count, 2)
        XCTAssertEqual(result.files[0].name, "source-page-0002.png")
        let info = try ImageTools.inspect(result.files[0].data)
        XCTAssertEqual(info.width, 120); XCTAssertEqual(info.height, 80)
        let sample = try PixelColorBuffer(image: ImageTools.thumbnail(result.files[0].data)).sample(x: 60, y: 40).color
        XCTAssertGreaterThan(sample.g, 0.99); XCTAssertLessThan(sample.r, 0.01)
        options.imageFormat = .jpeg
        XCTAssertEqual(try ImageTools.inspect(DocumentConversionTools.convert(files: [source], options: options).files[0].data).typeIdentifier, ImageExportFormat.jpeg.typeIdentifier)
    }
    func testRotatedPDFPageAspectRatio() throws {
        let document = try XCTUnwrap(PDFDocument(data: pdfFixture(pages: 1)))
        document.page(at: 0)?.rotation = 90
        let directory = try directory(), source = try file(XCTUnwrap(document.dataRepresentation()), name: "rotated.pdf", directory: directory)
        var options = DocumentConversionOptions(operation: .pdfImages); options.maximumDimension = 120
        let result = try DocumentConversionTools.convert(files: [source], options: options)
        let info = try ImageTools.inspect(result.files[0].data)
        XCTAssertEqual(info.width, 80); XCTAssertEqual(info.height, 120)
    }
    func testVisiblePDFAnnotationsAreRendered() throws {
        let document = try XCTUnwrap(PDFDocument(data: pdfFixture(text: false, pages: 1)))
        let annotation = PDFAnnotation(bounds: CGRect(x: 100, y: 50, width: 100, height: 100), forType: .square, withProperties: nil)
        annotation.color = .blue; annotation.interiorColor = .blue
        document.page(at: 0)?.addAnnotation(annotation)
        let directory = try directory(), source = try file(XCTUnwrap(document.dataRepresentation()), name: "annotation.pdf", directory: directory)
        var options = DocumentConversionOptions(operation: .pdfImages); options.maximumDimension = 300
        let output = try DocumentConversionTools.convert(files: [source], options: options).files[0]
        let sample = try PixelColorBuffer(image: ImageTools.thumbnail(output.data)).sample(x: 150, y: 100).color
        XCTAssertGreaterThan(sample.b, 0.95); XCTAssertLessThan(sample.r, 0.05)
    }
    func testImagesBecomeOrderedMultipagePDF() throws {
        let directory = try directory(), png = try pngFixture()
        let first = try file(png, name: "one.png", directory: directory), second = try file(png, name: "two.png", directory: directory)
        let result = try DocumentConversionTools.convert(files: [first, second], options: DocumentConversionOptions(operation: .imagesPDF))
        let document = try XCTUnwrap(PDFDocument(data: result.files[0].data))
        XCTAssertEqual(document.pageCount, 2)
        XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox).width ?? 0, 595.28, accuracy: 0.1)
        XCTAssertEqual(try Data(contentsOf: first), png)
    }
    func testPDFTextExtractionAndNoOCR() throws {
        let directory = try directory(), source = try file(pdfFixture(), name: "words.pdf", directory: directory)
        let result = try DocumentConversionTools.convert(files: [source], options: DocumentConversionOptions(operation: .pdfText))
        let text = String(decoding: result.files[0].data, as: UTF8.self)
        XCTAssertTrue(text.contains("Page 1")); XCTAssertTrue(text.contains("Page 2")); XCTAssertTrue(text.contains("\u{000C}"))
        let scanned = try file(pdfFixture(text: false), name: "scanned.pdf", directory: directory)
        XCTAssertThrowsError(try DocumentConversionTools.convert(files: [scanned], options: DocumentConversionOptions(operation: .pdfText)))
    }
    func testNativeTextToPDFAndWordRoundTrip() throws {
        let directory = try directory(), text = "Native document fixture\nUnicode: 中文 café\nSecond paragraph."
        let input = try file(Data(text.utf8), name: "notes.txt", directory: directory)
        let result = try DocumentConversionTools.convert(files: [input], options: DocumentConversionOptions(operation: .document))
        let document = try XCTUnwrap(PDFDocument(data: result.files[0].data))
        XCTAssertGreaterThan(document.pageCount, 0); XCTAssertTrue(document.string?.contains("Native document fixture") == true)
        var options = DocumentConversionOptions(operation: .document); options.outputFormat = .docx
        let word = try DocumentConversionTools.convert(files: [input], options: options).files[0]
        XCTAssertEqual(Array(word.data.prefix(2)), [0x50, 0x4B])
        let wordURL = try file(word.data, name: word.name, directory: directory)
        options.outputFormat = .txt
        let restored = try DocumentConversionTools.convert(files: [wordURL], options: options).files[0]
        XCTAssertTrue(String(decoding: restored.data, as: UTF8.self).contains("中文 café"))
    }
    func testRTFHTMLAndDOCNativeConversions() throws {
        let directory = try directory(), source = try file(Data("Document formats fixture".utf8), name: "source.txt", directory: directory)
        var options = DocumentConversionOptions(operation: .document)
        for format in [DocumentExportFormat.rtf, .html, .doc] {
            options.outputFormat = format
            let converted = try DocumentConversionTools.convert(files: [source], options: options).files[0]
            let saved = try file(converted.data, name: converted.name, directory: directory)
            options.outputFormat = .txt
            let plain = try DocumentConversionTools.convert(files: [saved], options: options).files[0]
            XCTAssertTrue(String(decoding: plain.data, as: UTF8.self).contains("Document formats fixture"), format.rawValue)
        }
    }
    func testCancellationPreservesInputs() throws {
        let directory = try directory(), source = try file(pdfFixture(), name: "source.pdf", directory: directory), original = try Data(contentsOf: source)
        var cancelled = false
        XCTAssertThrowsError(try DocumentConversionTools.convert(files: [source], options: DocumentConversionOptions(operation: .pdfImages), shouldCancel: { cancelled }, progress: { _, _ in cancelled = true })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertThrowsError(try DocumentConversionTools.convert(files: [source], options: DocumentConversionOptions(operation: .pdfText), shouldCancel: { true })) { XCTAssertTrue($0 is CancellationError) }
    }
    func testInvalidInputOptionsAndDirectory() throws {
        let directory = try directory(), invalid = try file(Data("not a PDF".utf8), name: "broken.pdf", directory: directory)
        XCTAssertThrowsError(try DocumentConversionTools.convert(files: [invalid], options: DocumentConversionOptions(operation: .pdfImages)))
        XCTAssertThrowsError(try DocumentConversionTools.convert(files: [directory], options: DocumentConversionOptions(operation: .document)))
        XCTAssertThrowsError(try DocumentConversionTools.convert(files: [], options: DocumentConversionOptions(operation: .document)))
        XCTAssertThrowsError(try DocumentConversionTools.convert(files: [invalid, invalid], options: DocumentConversionOptions(operation: .pdfText)))
        var options = DocumentConversionOptions(operation: .pdfImages); options.imageFormat = .ico
        XCTAssertThrowsError(try DocumentConversionTools.convert(files: [invalid], options: options))
    }
}
