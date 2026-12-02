import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MComCore

@MainActor
final class QRCodeToolModel: ObservableObject {
    @Published var mode = "生成"
    @Published var text = "https://example.com" { didSet { invalidateCode() } }
    @Published var correction = "M" { didSet { invalidateCode() } }
    @Published var pixelScale = 10 { didSet { invalidateCode() } }
    @Published var generatedImage: NSImage?
    @Published var generatedSize = ""
    @Published var scanImage: NSImage?
    @Published var scanName = ""
    @Published var results: [String] = []
    @Published var busy = false
    @Published private(set) var capturing = false
    @Published private(set) var captureCancelling = false
    @Published var hideAppOnCapture = true
    @Published var error: String?
    @Published var notice: String?
    private var generatedPNG: Data?
    private var job = UUID()
    private var captureWorker: Task<Void, Never>?
    private var hiddenForCapture = false
    private var restoreAfterCapture = true
    var canSave: Bool { generatedPNG != nil }
    deinit { captureWorker?.cancel() }

    func generate() {
        guard !busy else { return }
        let input = text, level = correction, scale = pixelScale, identifier = UUID(); job = identifier; busy = true; error = nil; notice = nil
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let image = try ImageTools.qrCode(input, correctionLevel: level, scale: scale)
                    return (image, try ImageTools.png(image))
                }.value
                guard job == identifier else { return }
                guard text == input, correction == level, pixelScale == scale else { busy = false; return }
                generatedImage = NSImage(cgImage: result.0, size: .zero); generatedPNG = result.1
                generatedSize = "\(result.0.width) × \(result.0.height) px"
            } catch { if job == identifier { self.error = error.localizedDescription } }
            if job == identifier { busy = false }
        }
    }

    func savePNG() {
        guard let generatedPNG else { return }
        do { try FileActions.save(generatedPNG, name: "qrcode.png", type: .png) } catch { self.error = error.localizedDescription }
    }

    func chooseImage() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.image]; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }; scan(url)
    }

    func scan(_ url: URL) {
        guard !busy else { return }
        let identifier = UUID(); job = identifier; busy = true; error = nil; notice = nil; mode = "识别"
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let data = try MediaFileDrop.read(url)
                    return (try ImageTools.thumbnail(data), try ImageTools.detectQRCodes(data))
                }.value
                guard job == identifier else { return }
                scanImage = NSImage(cgImage: result.0, size: .zero); scanName = url.lastPathComponent; results = result.1
                notice = results.isEmpty ? "图片中未检测到可解码的二维码" : "已识别 \(results.count) 个二维码"
            } catch { if job == identifier { self.error = error.localizedDescription } }
            if job == identifier { busy = false }
        }
    }

    func captureAndScan() {
        guard !busy else { return }
        let identifier = UUID(); job = identifier; busy = true; error = nil; mode = "识别"
        capturing = true; captureCancelling = false; restoreAfterCapture = true
        notice = "拖动框选屏幕中的二维码区域，按 Esc 取消"
        captureWorker = Task { [weak self] in
            do {
                let capture = try await QRScreenCapture.capture { [weak self] in
                    guard let self, !self.captureCancelling else { return }
                    if self.hideAppOnCapture { NSApp.hide(nil); self.hiddenForCapture = true }
                    // Let the compositor finish hiding the application before selection starts.
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
                switch capture {
                case .cancelled:
                    guard let self, self.job == identifier else { return }
                    self.notice = "截图已取消或未生成图片，保留原识别结果"
                case .image(let data):
                    let result = try await Task.detached(priority: .userInitiated) {
                        return (try ImageTools.thumbnail(data), try ImageTools.detectQRCodes(data))
                    }.value
                    try Task.checkCancellation()
                    guard let self, self.job == identifier else { return }
                    self.scanImage = NSImage(cgImage: result.0, size: .zero); self.scanName = "屏幕截图"; self.results = result.1
                    self.notice = self.results.isEmpty ? "框选区域中未检测到可解码的二维码" : "已从截图识别 \(self.results.count) 个二维码"
                }
            } catch is CancellationError {
                guard let self, self.job == identifier else { return }; self.notice = "已取消截图，保留原识别结果"
            } catch {
                guard let self, self.job == identifier else { return }; self.error = error.localizedDescription; self.notice = nil
            }
            guard let self, self.job == identifier else { return }
            self.restoreCaptureWindowIfNeeded()
            self.busy = false; self.capturing = false; self.captureCancelling = false; self.captureWorker = nil
        }
    }

    func cancelCapture(restoreWindow: Bool = true) {
        guard capturing else { return }
        captureCancelling = true; restoreAfterCapture = restoreWindow
        notice = "正在取消截图…"
        captureWorker?.cancel()
        if restoreWindow { restoreCaptureWindowIfNeeded() }
    }

    private func restoreCaptureWindowIfNeeded() {
        guard hiddenForCapture else { return }
        hiddenForCapture = false
        if restoreAfterCapture { NSApp.unhide(nil); NSApp.activate(ignoringOtherApps: true) }
    }

    private func invalidateCode() { generatedPNG = nil; generatedImage = nil; generatedSize = "" }
}

struct QRCodeToolView: View {
    @ObservedObject var model: QRCodeToolModel
    @State private var dropTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        BoundedToolWorkspace(minimumWorkspaceHeight: 260) {
            VStack(alignment: .leading, spacing: 14) {
                WorkspacePanel(padding: 12) {
                    HStack(spacing: 14) {
                        Picker("工作模式", selection: $model.mode) { Text("生成").tag("生成"); Text("识别").tag("识别") }.labelsHidden().pickerStyle(.segmented).frame(width: 180).disabled(model.capturing)
                        Text("输入文本生成 PNG，或导入图片 / 框选截图识别内容").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if model.busy { ProgressView().controlSize(.small) }
                    }
                }
                if let error = model.error { Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).transition(.opacity) }
                if let notice = model.notice { Label(notice, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).transition(.opacity) }
                if model.mode == "生成" { generationControls } else { recognitionControls }
            }
        } workspace: {
            if model.mode == "生成" { generation.transition(.opacity) } else { recognition.transition(.opacity) }
        } footer: {
            EmptyView()
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.mode)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.error != nil)
        .onAppear { if model.generatedImage == nil, model.mode == "生成" { model.generate() } }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTargeted) { providers in !model.busy && MediaFileDrop.accept(providers) { model.scan($0) } }
    }
    private var generationControls: some View {
        WorkspacePanel(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { generationSettings; Spacer(minLength: 8); generationActions }
                    VStack(alignment: .leading, spacing: 10) { generationSettings; generationActions }
                }
                Text("支持文本和 URL。内容越长、纠错等级越高，二维码越密集。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private var generationSettings: some View {
        HStack(spacing: 14) {
            Picker("纠错等级", selection: $model.correction) {
                Text("L · 7%").tag("L"); Text("M · 15%").tag("M"); Text("Q · 25%").tag("Q"); Text("H · 30%").tag("H")
            }.frame(width: 175)
            Picker("像素倍率", selection: $model.pixelScale) { ForEach([4, 6, 8, 10, 16, 24], id: \.self) { Text("\($0) px / 模块").tag($0) } }.frame(width: 190)
        }.disabled(model.busy)
    }
    private var generationActions: some View {
        HStack(spacing: 10) {
            Button { model.generate() } label: { Label("生成二维码", systemImage: "qrcode") }.buttonStyle(.borderedProminent).disabled(model.busy || model.text.isEmpty)
            CopyFeedbackButton(text: model.text, title: "复制内容", iconOnly: true)
        }
    }
    private var generation: some View {
        HSplitView {
            WorkspacePanel(padding: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack { Text("二维码内容").font(.headline); Spacer(); Text("\(model.text.utf8.count) / 2000 字节").font(.caption).foregroundStyle(.secondary) }
                    CodeEditor(text: $model.text, editable: !model.busy).frame(maxWidth: .infinity, maxHeight: .infinity)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }.frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
            WorkspacePanel(padding: 14) {
                VStack(spacing: 12) {
                    HStack { Text("预览").font(.headline); Spacer(); Text(model.generatedSize).font(.caption).foregroundStyle(.secondary) }
                    RoundedRectangle(cornerRadius: 10).fill(.white)
                        .overlay {
                            if let image = model.generatedImage {
                                GeometryReader { viewport in
                                    Image(nsImage: image).resizable().interpolation(.none).scaledToFit()
                                        .frame(width: max(0, viewport.size.width - 40), height: max(0, viewport.size.height - 40))
                                        .padding(20)
                                }
                            } else {
                                VStack(spacing: 10) { Image(systemName: "qrcode").font(.system(size: 46)); Text("点击生成以更新预览").font(.callout) }.foregroundStyle(.gray)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                    Text("PNG 使用整数像素缩放与白色静区，保持边缘清晰。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button { model.savePNG() } label: { Label("导出 PNG", systemImage: "square.and.arrow.down") }.disabled(!model.canSave || model.busy)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }.frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    private var recognitionControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Button { model.chooseImage() } label: { Label("导入图片", systemImage: "photo.badge.plus") }.disabled(model.busy)
                Button { model.captureAndScan() } label: { Label("截图识别", systemImage: "viewfinder") }.disabled(model.busy)
                if model.capturing { Button(model.captureCancelling ? "取消中…" : "取消截图") { model.cancelCapture() }.disabled(model.captureCancelling) }
                Spacer(minLength: 8)
                CopyFeedbackButton(text: model.results.joined(separator: "\n\n"), title: "复制全部")
            }
            Toggle("截图时隐藏本应用", isOn: $model.hideAppOnCapture).font(.caption).disabled(model.capturing)
            Text("图片可拖入，最多 50 MB；截图后拖动框选，Esc 取消。截图需要系统屏幕录制权限，临时图片仅用于本次识别，会自动删除。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    private var recognition: some View {
        HSplitView {
                WorkspacePanel(padding: 12) {
                    VStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor))
                            .overlay {
                                if let image = model.scanImage {
                                    GeometryReader { viewport in
                                        Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                                            .frame(width: max(0, viewport.size.width - 20), height: max(0, viewport.size.height - 20))
                                            .padding(10)
                                    }
                                } else {
                                    VStack(spacing: 12) { Image(systemName: "viewfinder").font(.system(size: 40)); Text("拖入图片，或点击“截图识别”框选二维码").font(.callout).multilineTextAlignment(.center) }.foregroundStyle(.secondary).padding()
                                }
                            }
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(dropTargeted ? Color.accentColor : .clear, lineWidth: 2))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                        if !model.scanName.isEmpty { Text(model.scanName).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }.frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                WorkspacePanel(padding: 12) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("识别结果 · \(model.results.count)").font(.headline)
                        if model.results.isEmpty { Text("导入图片或框选截图后，在这里显示全部可解码的二维码文本。识别结果可复制或重新生成二维码。").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
                        else {
                            ScrollView {
                                VStack(spacing: 12) {
                                    ForEach(Array(model.results.enumerated()), id: \.offset) { index, result in
                                        WorkspacePanel(padding: 12) {
                                            VStack(alignment: .leading, spacing: 12) {
                                                HStack { Text("二维码 \(index + 1)").font(.caption.weight(.semibold)).foregroundStyle(.secondary); Spacer(); CopyFeedbackButton(text: result, title: "复制内容", iconOnly: true) }
                                                Text(result).font(.system(.callout, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                                                Button("用于生成") { model.text = result; model.mode = "生成"; model.generate() }.disabled(model.busy)
                                            }
                                        }
                                    }
                                }
                            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }.frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
