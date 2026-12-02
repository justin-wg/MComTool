import Foundation
import AppKit
import CoreGraphics
import CoreText
import PDFKit
import Darwin

public enum DocumentConversionOperation: String, CaseIterable, Identifiable, Sendable {
    case pdfImages = "PDF → 图片", imagesPDF = "图片 → PDF", pdfText = "PDF → 文本", document = "文档格式转换"
    public var id: String { rawValue }
    public var explanation: String {
        switch self {
        case .pdfImages: return "将指定 PDF 页面渲染为 PNG 或 JPEG，每页一个文件。支持页面范围；最多 200 页，单页最长边 8192 px。"
        case .imagesPDF: return "按文件列表顺序生成多页 PDF，每张图片一页，保持比例居中放入 A4 页面；透明部分为白色。可添加 PNG、JPEG、HEIC、TIFF、GIF、BMP、ICO 等图片，只使用第一帧。"
        case .pdfText: return "提取 PDF 已有文字层，按页面分隔输出 UTF-8 TXT。扫描图片没有文字层时无法提取；不提供 OCR，也不会重建 Word 原版布局。"
        case .document: return "DOC / DOCX / RTF / TXT / HTML 可互转，或生成 PDF。原生转换保留系统识别的文字与基本样式；PDF 使用 A4 文字重新排版，复杂表格、页眉页脚、嵌入图片和精确 Word 分页不保留。HTML 不加载外部资源。"
        }
    }
}

public enum DocumentExportFormat: String, CaseIterable, Identifiable, Sendable {
    case pdf = "PDF", txt = "TXT", rtf = "RTF", html = "HTML", doc = "DOC", docx = "DOCX"
    public var id: String { rawValue }
    public var fileExtension: String { rawValue.lowercased() }
    public var typeIdentifier: String {
        switch self {
        case .pdf: return "com.adobe.pdf"
        case .txt: return "public.plain-text"
        case .rtf: return "public.rtf"
        case .html: return "public.html"
        case .doc: return "com.microsoft.word.doc"
        case .docx: return "org.openxmlformats.wordprocessingml.document"
        }
    }
}

public struct DocumentConversionOptions: Sendable {
    public var operation: DocumentConversionOperation
    public var outputFormat: DocumentExportFormat = .pdf
    public var imageFormat: ImageExportFormat = .png
    public var pageRange = ""
    public var maximumDimension = 1920
    public init(operation: DocumentConversionOperation) { self.operation = operation }
}

public struct ConvertedDocumentFile: Sendable, Identifiable {
    public let id = UUID()
    public let name: String
    public let data: Data
    public let typeIdentifier: String
}

public struct DocumentConversionResult: Sendable {
    public let files: [ConvertedDocumentFile]
    public let summary: String
    public let textPreview: String?
    public var byteCount: Int { files.reduce(0) { $0 + $1.data.count } }
}

/// Synchronous, bounded workers. Call on a background task; input files are never modified.
/// All temporary files live in a private directory and are removed on every exit path.
public enum DocumentConversionTools {
    public static let maximumInputBytes = 50 * 1024 * 1024
    public static let maximumOutputBytes = 128 * 1024 * 1024
    public static let maximumPages = 200
    public static let maximumTextCharacters = 2_000_000

    public static func convert(
        files: [URL], options: DocumentConversionOptions,
        shouldCancel: () -> Bool = { false }, progress: (Int, Int) -> Void = { _, _ in }
    ) throws -> DocumentConversionResult {
        try checkCancellation(shouldCancel)
        guard !files.isEmpty else { throw ToolError.invalid("请先选择文件") }
        guard files.count <= maximumPages else { throw ToolError.invalid("最多添加 200 个文件") }
        if options.operation == .pdfImages || options.operation == .imagesPDF {
            guard (1...8192).contains(options.maximumDimension) else { throw ToolError.invalid("最长边必须为 1…8192 像素") }
        }
        if options.operation != .imagesPDF, files.count != 1 { throw ToolError.invalid("当前操作一次只能处理一个文件") }
        let stem = files[0].deletingPathExtension().lastPathComponent
        switch options.operation {
        case .pdfImages:
            guard [.png, .jpeg].contains(options.imageFormat) else { throw ToolError.invalid("PDF 页面图片仅支持 PNG / JPEG") }
            let data = try read(files[0]); try checkCancellation(shouldCancel)
            let document = try pdf(data)
            let pages = try selectedPages(options.pageRange, pageCount: document.pageCount)
            var output: [ConvertedDocumentFile] = [], total = 0
            for (index, number) in pages.enumerated() {
                try checkCancellation(shouldCancel)
                guard let page = document.page(at: number - 1) else { throw ToolError.invalid("PDF 第 \(number) 页无法读取") }
                let image = try render(page, maximumDimension: options.maximumDimension)
                let png = try ImageTools.png(image)
                let rendered = options.imageFormat == .png ? png : try ImageTools.convert(png, format: .jpeg, maximumDimension: options.maximumDimension)
                try checkCancellation(shouldCancel)
                total += rendered.count; try checkOutput(total)
                output.append(ConvertedDocumentFile(name: "\(stem)-page-\(String(format: "%04d", number)).\(options.imageFormat.fileExtension)", data: rendered, typeIdentifier: options.imageFormat.typeIdentifier))
                progress(index + 1, pages.count)
            }
            return DocumentConversionResult(files: output, summary: "已渲染 \(output.count) 页 PDF；每页独立保存", textPreview: nil)
        case .imagesPDF:
            let output = try imagePDF(files, maximumDimension: options.maximumDimension, shouldCancel: shouldCancel, progress: progress)
            return DocumentConversionResult(files: [ConvertedDocumentFile(name: "\(stem)-images.pdf", data: output, typeIdentifier: DocumentExportFormat.pdf.typeIdentifier)], summary: "已生成 \(files.count) 页 PDF，文件列表顺序即页面顺序", textPreview: nil)
        case .pdfText:
            let document = try pdf(read(files[0]))
            let pages = try selectedPages(options.pageRange, pageCount: document.pageCount)
            var extracted = "", hasText = false
            for (index, number) in pages.enumerated() {
                try checkCancellation(shouldCancel)
                let text = document.page(at: number - 1)?.string ?? ""
                hasText = hasText || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let separator = index > 0 ? "\n\n\u{000C}\n\n" : ""
                guard text.utf16.count + separator.utf16.count <= maximumTextCharacters - extracted.utf16.count else { throw ToolError.invalid("提取文本超过 200 万字符，请缩小页面范围") }
                extracted += separator
                extracted += text
                progress(index + 1, pages.count)
            }
            guard hasText else { throw ToolError.invalid("所选页面没有可提取的文字层，可能是扫描图片；此工具不执行 OCR") }
            let output = Data(extracted.utf8); try checkOutput(output.count)
            return DocumentConversionResult(files: [ConvertedDocumentFile(name: "\(stem)-text.txt", data: output, typeIdentifier: DocumentExportFormat.txt.typeIdentifier)], summary: "已提取 \(pages.count) 页文字，页面之间使用换页符分隔", textPreview: String(extracted.prefix(20_000)))
        case .document:
            let ext = files[0].pathExtension.lowercased()
            guard ["doc", "docx", "rtf", "txt", "html", "htm"].contains(ext) else { throw ToolError.invalid("文档转换支持 DOC / DOCX / RTF / TXT / HTML；PDF 请使用对应页面或文字提取功能") }
            let data = try read(files[0]); try checkCancellation(shouldCancel)
            let output: Data
            var preview: String?
            if options.outputFormat == .pdf {
                let rtf = try textutil(data, inputExtension: ext, outputExtension: "rtf", shouldCancel: shouldCancel)
                guard let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil) else { throw ToolError.invalid("系统未能读取转换后的富文本") }
                guard attributed.length <= maximumTextCharacters else { throw ToolError.invalid("文档超过 200 万字符，请拆分后转换") }
                preview = String(attributed.string.prefix(20_000))
                output = try textPDF(attributed, shouldCancel: shouldCancel, progress: progress)
            } else {
                output = try textutil(data, inputExtension: ext, outputExtension: options.outputFormat.fileExtension, shouldCancel: shouldCancel)
                if options.outputFormat == .txt { preview = String(decoding: output.prefix(80_000), as: UTF8.self) }
                progress(1, 1)
            }
            try checkOutput(output.count); try checkCancellation(shouldCancel)
            let note = options.outputFormat == .pdf ? "已生成 PDF（A4 基本文字排版；复杂布局与嵌入图片不保留）" : "已完成系统原生文档转换；复杂布局可能变化"
            return DocumentConversionResult(files: [ConvertedDocumentFile(name: "\(stem)-converted.\(options.outputFormat.fileExtension)", data: output, typeIdentifier: options.outputFormat.typeIdentifier)], summary: note, textPreview: preview)
        }
    }

    /// One-based page selection. Repeats are removed; requested order is retained.
    public static func selectedPages(_ text: String, pageCount: Int) throws -> [Int] {
        guard pageCount > 0 else { throw ToolError.invalid("PDF 没有页面") }
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty {
            guard pageCount <= maximumPages else { throw ToolError.invalid("PDF 超过 200 页，请指定不超过 200 页的范围") }
            return Array(1...pageCount)
        }
        guard normalized.utf8.count <= 4096 else { throw ToolError.invalid("页面范围过长") }
        var result: [Int] = [], seen: Set<Int> = []
        for item in normalized.split(separator: ",", omittingEmptySubsequences: false) {
            let component = item.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = component.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard (1...2).contains(parts.count), let first = Int(parts[0]), first >= 1, first <= pageCount else { throw ToolError.invalid("页面范围无效：\(component)，页码为 1…\(pageCount)") }
            let last: Int
            if parts.count == 2 {
                guard let end = Int(parts[1]), end >= first, end <= pageCount else { throw ToolError.invalid("页面范围无效：\(component)") }; last = end
            } else { last = first }
            guard last - first < maximumPages else { throw ToolError.invalid("一次最多转换 200 页") }
            for page in first...last where seen.insert(page).inserted {
                result.append(page)
                guard result.count <= maximumPages else { throw ToolError.invalid("一次最多转换 200 页") }
            }
        }
        return result
    }

    private static func checkCancellation(_ shouldCancel: () -> Bool) throws { if shouldCancel() { throw CancellationError() } }
    private static func checkOutput(_ count: Int) throws { guard count <= maximumOutputBytes else { throw ToolError.invalid("转换结果超过 128 MB，请缩小页面范围或图片尺寸") } }

    private static func read(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw ToolError.invalid("请选择本地文件") }
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw ToolError.invalid("请选择普通文件，不支持文件夹") }
        guard let size = values.fileSize, size > 0, size <= maximumInputBytes else { throw ToolError.invalid("输入文件为空或超过 50 MB") }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard !data.isEmpty, data.count <= maximumInputBytes else { throw ToolError.invalid("输入文件为空或超过 50 MB") }
        return data
    }

    private static func pdf(_ data: Data) throws -> PDFDocument {
        guard let document = PDFDocument(data: data) else { throw ToolError.invalid("无法读取 PDF 文件") }
        guard !document.isLocked else { throw ToolError.invalid("PDF 已加密，请先使用其他工具解锁") }
        guard document.pageCount > 0 else { throw ToolError.invalid("PDF 没有页面") }
        return document
    }

    private static func render(_ page: PDFPage, maximumDimension: Int) throws -> CGImage {
        guard page.pageRef != nil else { throw ToolError.invalid("PDF 页面没有可绘制内容") }
        let bounds = page.bounds(for: .cropBox)
        let rotated = abs(page.rotation) % 180 == 90
        let originalWidth = rotated ? bounds.height : bounds.width, originalHeight = rotated ? bounds.width : bounds.height
        guard originalWidth.isFinite, originalHeight.isFinite, originalWidth > 0, originalHeight > 0 else { throw ToolError.invalid("PDF 页面尺寸无效") }
        let ratio = CGFloat(maximumDimension) / max(originalWidth, originalHeight)
        let width = max(1, Int((originalWidth * ratio).rounded())), height = max(1, Int((originalHeight * ratio).rounded()))
        guard width * height <= 32_000_000 else { throw ToolError.invalid("单页位图超过 3200 万像素，请降低最长边") }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ToolError.invalid("无法创建 PDF 页面位图") }
        let rectangle = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(rectangle)
        // PDFKit applies the page's rotation/crop origin itself and also draws visible annotations
        // and form appearances. A raw drawPDFPage would omit those parts of the displayed page.
        context.scaleBy(x: CGFloat(width) / originalWidth, y: CGFloat(height) / originalHeight)
        page.draw(with: .cropBox, to: context)
        guard let image = context.makeImage() else { throw ToolError.invalid("PDF 页面渲染失败") }
        return image
    }

    private static let a4 = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)

    private static func imagePDF(_ files: [URL], maximumDimension: Int, shouldCancel: () -> Bool, progress: (Int, Int) -> Void) throws -> Data {
        let output = NSMutableData()
        var mediaBox = a4
        guard let consumer = CGDataConsumer(data: output as CFMutableData), let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { throw ToolError.invalid("无法创建 PDF") }
        var closed = false
        defer { if !closed { context.closePDF() } }
        var inputBytes = 0
        for (index, file) in files.enumerated() {
            try checkCancellation(shouldCancel)
            let data = try read(file); inputBytes += data.count
            guard inputBytes <= maximumOutputBytes else { throw ToolError.invalid("图片总输入超过 128 MB，请减少文件数量") }
            let image = try ImageTools.thumbnail(data, maximumDimension: maximumDimension)
            try checkCancellation(shouldCancel)
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(a4)
            let inset = a4.insetBy(dx: 36, dy: 36)
            let ratio = min(inset.width / CGFloat(image.width), inset.height / CGFloat(image.height))
            let width = CGFloat(image.width) * ratio, height = CGFloat(image.height) * ratio
            context.draw(image, in: CGRect(x: inset.midX - width / 2, y: inset.midY - height / 2, width: width, height: height))
            context.endPDFPage(); try checkOutput(output.length)
            progress(index + 1, files.count)
        }
        context.closePDF(); closed = true; try checkOutput(output.length)
        return output as Data
    }

    private static func textPDF(_ attributed: NSAttributedString, shouldCancel: () -> Bool, progress: (Int, Int) -> Void) throws -> Data {
        // Core Text handles recognized font/color/paragraph styles, but not Word's page layout
        // or NSTextAttachment images. Exclude attachment markers rather than draw tofu glyphs.
        let text = NSMutableAttributedString(attributedString: attributed)
        var attachmentRanges: [NSRange] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in if value != nil { attachmentRanges.append(range) } }
        for range in attachmentRanges.reversed() { text.deleteCharacters(in: range) }
        if text.length == 0 { text.append(NSAttributedString(string: " ")) }
        let framesetter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
        let path = CGPath(rect: a4.insetBy(dx: 40, dy: 40), transform: nil)
        let output = NSMutableData(); var box = a4
        guard let consumer = CGDataConsumer(data: output as CFMutableData), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw ToolError.invalid("无法创建文档 PDF") }
        var closed = false
        defer { if !closed { context.closePDF() } }
        var offset = 0, pages = 0
        while offset < text.length {
            try checkCancellation(shouldCancel)
            guard pages < maximumPages else { throw ToolError.invalid("重新排版超过 200 页，请拆分文档") }
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else { throw ToolError.invalid("无法排版当前位置的文字；字体或段落可能超过页面尺寸") }
            context.beginPDFPage(nil); context.textMatrix = .identity
            CTFrameDraw(frame, context); context.endPDFPage()
            offset += visible.length; pages += 1
            try checkOutput(output.length); progress(offset, text.length)
        }
        context.closePDF(); closed = true; try checkOutput(output.length)
        return output as Data
    }

    private static func textutil(_ data: Data, inputExtension: String, outputExtension: String, shouldCancel: () -> Bool) throws -> Data {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("MComTool-Document-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: directory) }
        let input = directory.appendingPathComponent("input.\(inputExtension)")
        let output = directory.appendingPathComponent("output.\(outputExtension)")
        let diagnostic = directory.appendingPathComponent("diagnostic.txt")
        try data.write(to: input, options: .withoutOverwriting)
        guard manager.createFile(atPath: diagnostic.path, contents: Data(), attributes: [.posixPermissions: 0o600]) else { throw ToolError.invalid("无法创建文档转换临时文件") }
        let handle = try FileHandle(forWritingTo: diagnostic); defer { try? handle.close() }
        let process = Process(), done = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        process.arguments = ["-convert", outputExtension, "-output", output.path, "-encoding", "UTF-8", "-noload", "-nostore", "-timeout", "5", "--", input.path]
        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice; process.standardError = handle
        process.terminationHandler = { _ in done.signal() }
        try checkCancellation(shouldCancel); try process.run()
        let deadline = ProcessInfo.processInfo.systemUptime + 45
        while done.wait(timeout: .now() + 0.05) == .timedOut {
            let cancelled = shouldCancel(), timedOut = ProcessInfo.processInfo.systemUptime >= deadline
            if cancelled || timedOut {
                if process.isRunning { process.terminate() }
                if done.wait(timeout: .now() + 1) == .timedOut, process.isRunning { kill(process.processIdentifier, SIGKILL); _ = done.wait(timeout: .now() + 1) }
                if cancelled { throw CancellationError() }
                throw ToolError.invalid("系统文档转换超过 45 秒，请简化或拆分文档")
            }
            let size = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > maximumOutputBytes {
                if process.isRunning { process.terminate() }
                if done.wait(timeout: .now() + 1) == .timedOut, process.isRunning { kill(process.processIdentifier, SIGKILL); _ = done.wait(timeout: .now() + 1) }
                throw ToolError.invalid("文档转换结果超过 128 MB")
            }
        }
        try checkCancellation(shouldCancel)
        guard process.terminationStatus == 0, manager.fileExists(atPath: output.path) else {
            let reader = try? FileHandle(forReadingFrom: diagnostic)
            let message = String(decoding: (try? reader?.read(upToCount: 8192)) ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            try? reader?.close()
            throw ToolError.invalid("系统文档转换失败\(message.isEmpty ? "" : "：" + message)")
        }
        let size = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        try checkOutput(size)
        let result = try Data(contentsOf: output, options: .mappedIfSafe); try checkOutput(result.count)
        return result
    }
}
