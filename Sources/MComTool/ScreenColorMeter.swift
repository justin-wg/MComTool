import AppKit
import SwiftUI
import ScreenCaptureKit
import CoreImage
import CoreMedia
import CoreVideo
import MComCore

@MainActor
final class ScreenColorMeterController: NSObject, ObservableObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var keyMonitor: Any?
    private let model = ScreenColorMeterModel()

    func open(apply: @escaping (RGBA) -> Void) {
        model.apply = apply
        if let panel { panel.makeKeyAndOrderFront(nil); return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 265),
                            styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "屏幕测色"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.contentViewController = NSHostingController(rootView: ScreenColorMeterView(model: model))
        panel.center()
        self.panel = panel; model.window = panel
        panel.makeKeyAndOrderFront(nil)
        installShortcuts()
        model.resume()
    }

    func close() {
        removeShortcuts()
        model.stop(); model.apply = nil
        panel?.close(); panel = nil
    }

    func windowWillClose(_ notification: Notification) {
        removeShortcuts()
        model.stop(); model.apply = nil; model.window = nil; panel = nil
    }

    private func installShortcuts() {
        removeShortcuts()
        // Hovering another app leaves this panel key. Only handle this panel's keys;
        // no global keyboard monitor, input grab, or accessibility permission is needed.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel?.isKeyWindow == true else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
            if event.keyCode == 49 && modifiers.isEmpty {
                if !event.isARepeat { self.model.toggle() }
                return nil
            }
            if event.charactersIgnoringModifiers?.lowercased() == "c", modifiers == [.command, .shift] {
                if !event.isARepeat { self.model.copyCurrent() }
                return nil
            }
            if event.keyCode == 53 && modifiers.isEmpty { self.close(); return nil }
            return event
        }
    }

    private func removeShortcuts() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

@MainActor
private final class ScreenColorMeterModel: ObservableObject {
    @Published var reading: PixelMeterReading?
    @Published var status = "移动鼠标查看颜色"
    @Published var running = false
    @Published var starting = false
    @Published var locking = false
    @Published var countdown: Int?
    @Published var error: String?
    weak var window: NSWindow?
    var apply: ((RGBA) -> Void)?
    private var timer: Timer?
    private var countdownTimer: Timer?
    private var countdownID = UUID()
    private var startup: Task<Void, Never>?
    private var source: ScreenMeterSource?
    private var displayID: CGDirectDisplayID?
    private var configuredSize: CGSize?
    private var generation = UUID()
    private var sampling = false

    func resume() {
        stop()
        running = true; error = nil; status = "正在启动测色…"
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        if let screen = screenAtPointer() ?? NSScreen.main { begin(screen) }
        else { fail("当前没有可用显示器") }
    }

    func stop() {
        generation = UUID()
        cancelCountdown()
        timer?.invalidate(); timer = nil
        startup?.cancel(); startup = nil
        source?.stop(); source = nil
        displayID = nil; configuredSize = nil; sampling = false; starting = false; locking = false; running = false
        status = reading == nil ? "移动鼠标查看颜色" : "已锁定，可复制或使用色值"
    }

    func toggle() {
        guard !locking else { return }
        if running { if starting || reading == nil { stop() } else { lockCurrent() } }
        else { resume() }
    }
    func use() { if let reading { apply?(reading.color) } }

    func copyCurrent() {
        if running { lockCurrent(copy: true) }
        else if let reading { FileActions.copy(reading.color.hex) }
    }

    func captureAfterDelay() {
        guard !locking else { return }
        if !running { resume() }
        cancelCountdown(); countdown = 3
        let token = countdownID
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.countdownID == token, let remaining = self.countdown, self.running else { return }
                if remaining > 1 { self.countdown = remaining - 1 }
                else { self.cancelCountdown(); self.lockCurrent() }
            }
        }
        countdownTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func cancelCountdown() { countdownID = UUID(); countdownTimer?.invalidate(); countdownTimer = nil; countdown = nil }

    /// Capture the pointer position at the key press / deadline, then stop sampling.
    /// Moving back to the controls cannot replace this final reading.
    private func lockCurrent(copy: Bool = false) {
        guard running, !locking else { return }
        cancelCountdown()
        let point = NSEvent.mouseLocation
        if window?.frame.contains(point) == true, reading != nil {
            stop()
            if copy, let reading { FileActions.copy(reading.color.hex) }
            return
        }
        guard !starting, let source, let screen = screenAtPointer(), screen.displayID == displayID,
              screen.convertRectToBacking(screen.frame).size == configuredSize, let size = source.frameSize,
              let pixel = PixelColorTools.screenPixel(at: point, frame: screen.frame, width: size.width, height: size.height) else {
            status = "画面正在准备，请稍候再锁定"
            error = "画面尚未就绪，请稍候按空格重试，或重新点击「3秒取色」。"
            return
        }
        generation = UUID(); let token = generation
        error = nil; locking = true; status = "正在锁定颜色…"
        source.sample(pixel) { [weak self] result in
            Task { @MainActor in
                guard let self, self.generation == token, self.running, self.locking else { return }
                switch result {
                case .success(let value):
                    self.reading = value; self.stop()
                    if copy { FileActions.copy(value.color.hex); self.status = "已锁定并复制 HEX" }
                case .failure(let issue): self.fail(issue.localizedDescription)
                }
            }
        }
    }

    private func screenAtPointer() -> NSScreen? {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(point) }
    }

    private func tick() {
        guard running, !locking else { return }
        let point = NSEvent.mouseLocation
        if window?.frame.contains(point) == true {
            if !starting { status = "色值已保留，可复制或使用" }
            return
        }
        guard let screen = screenAtPointer(), let id = screen.displayID else { return }
        let backingSize = screen.convertRectToBacking(screen.frame).size
        if displayID != id || configuredSize != backingSize { if !starting { begin(screen) }; return }
        guard !starting, !sampling, let source else { return }
        if let issue = source.failure { fail("屏幕测色中断：\(issue.localizedDescription)"); return }
        guard let size = source.frameSize,
              let pixel = PixelColorTools.screenPixel(at: point, frame: screen.frame, width: size.width, height: size.height) else { return }
        sampling = true
        let token = generation, screenName = screen.localizedName
        source.sample(pixel) { [weak self] result in
            Task { @MainActor in
                guard let self, self.generation == token, self.running else { return }
                self.sampling = false
                // A mouse move into the panel must preserve the last visible color.
                guard self.window?.frame.contains(NSEvent.mouseLocation) != true else { return }
                switch result {
                case .success(let value):
                    self.reading = value
                    self.status = "\(screenName) · X \(value.pixel.x) · Y \(value.pixel.y)"
                case .failure(let issue): self.fail(issue.localizedDescription)
                }
            }
        }
    }

    private func begin(_ screen: NSScreen) {
        guard let id = screen.displayID else { fail("无法读取显示器信息"); return }
        let size = screen.convertRectToBacking(screen.frame).size
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        guard width > 0, height > 0, width <= 16_384, height <= 16_384, width <= 32_000_000 / height else {
            fail("当前显示器超过测色限额（3200 万像素、单边 16384 像素）"); return
        }
        startup?.cancel(); source?.stop(); source = nil
        generation = UUID(); sampling = false; displayID = id
        configuredSize = size
        starting = true; status = "正在连接显示器…"
        let token = generation, windowNumber = window?.windowNumber
        let next = ScreenMeterSource()
        source = next
        startup = Task { [weak self] in
            do {
                let allowed = try await ScreenCaptureRequest.run(seconds: 60, timeoutMessage: "屏幕录制权限确认超时，请完成系统提示后重试。") {
                    CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
                }
                try Task.checkCancellation()
                guard allowed else {
                    throw ToolError.invalid("请在系统设置 → 隐私与安全性 → 屏幕录制中允许 MComTool，再重新尝试。系统若提示重启，请重启应用。")
                }
                let shareable = try await ScreenCaptureRequest.run(seconds: 15, timeoutMessage: "读取显示器超时，请重试。") {
                    return try await SCShareableContent.current
                }
                try Task.checkCancellation()
                try await ScreenCaptureRequest.run(seconds: 15, timeoutMessage: "启动屏幕测色超时，请重试。", onStop: { next.stop() }) {
                    try await next.start(content: shareable, displayID: id, width: width, height: height, excludingWindow: windowNumber)
                }
                guard let self, self.generation == token, self.running, !Task.isCancelled else { next.stop(); return }
                self.starting = false; self.startup = nil
                self.status = "悬停目标后按空格锁定颜色"
            } catch {
                next.stop()
                guard let self, self.generation == token, self.running else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    private func fail(_ message: String) { stop(); error = message; status = "测色已停止，点击继续重试" }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }
}

/// Retains one native surface and crops only the loupe. No cursor grab or global event monitor.
private final class ScreenMeterSource: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "MComTool.screen-meter", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var stream: SCStream?
    private var buffer: CVPixelBuffer?
    private var stopped = false
    private var issue: Error?
    var failure: Error? { lock.lock(); defer { lock.unlock() }; return issue }
    var frameSize: (width: Int, height: Int)? {
        lock.lock(); defer { lock.unlock() }
        return buffer.map { (CVPixelBufferGetWidth($0), CVPixelBufferGetHeight($0)) }
    }

    func start(content: SCShareableContent, displayID: CGDirectDisplayID, width: Int, height: Int, excludingWindow: Int?) async throws {
        try Task.checkCancellation()
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw ToolError.invalid("显示器已断开，请重新开始测色") }
        let excluded = content.windows.filter { Int($0.windowID) == excludingWindow }
        let configuration = SCStreamConfiguration()
        configuration.width = width; configuration.height = height
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = false; configuration.capturesAudio = false
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 10)
        configuration.queueDepth = 3
        if #available(macOS 14.0, *) { configuration.captureResolution = .best }
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: excluded), configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try install(stream)
        do {
            try await stream.startCapture()
            try Task.checkCancellation()
            if isStopped { throw CancellationError() }
        } catch {
            // A timed-out start may complete after stop() cleared our stored stream.
            stopNativeStream(stream)
            stop(); throw error
        }
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    private func stopNativeStream(_ stream: SCStream) { stream.stopCapture { _ in } }
    private func install(_ stream: SCStream) throws {
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { throw CancellationError() }
        self.stream = stream
    }

    func stop() {
        lock.lock(); stopped = true; buffer = nil; let stream = stream; self.stream = nil; lock.unlock()
        if let stream { stopNativeStream(stream) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock(); buffer = nil; if !stopped { issue = error }; lock.unlock()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int,
              let frameStatus = SCFrameStatus(rawValue: status) else { return }
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { return }
        if frameStatus == .complete { buffer = CMSampleBufferGetImageBuffer(sampleBuffer) }
        else if frameStatus != .idle { buffer = nil }
    }

    func sample(_ pixel: PixelCoordinate, completion: @escaping (Result<PixelMeterReading, Error>) -> Void) {
        // Retain the current frame at the request, so a queued crop cannot sample
        // a later frame after the user has pressed the lock shortcut.
        lock.lock(); let current = stopped ? nil : buffer; lock.unlock()
        guard let current else { completion(.failure(ToolError.invalid("暂无可用屏幕画面，请重新开始测色"))); return }
        queue.async { [self] in
            do { completion(.success(try PixelColorTools.meterReading(buffer: current, at: pixel, context: context))) }
            catch { completion(.failure(error)) }
        }
    }
}

private struct ScreenColorMeterView: View {
    @ObservedObject var model: ScreenColorMeterModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 18) {
                loupe.frame(width: 112, height: 112)
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Circle().fill(swatch).frame(width: 16, height: 16); Text("sRGB · 单像素").font(.caption).foregroundStyle(.secondary) }
                    Text(model.reading?.color.hex ?? "#------").font(.system(size: 26, weight: .medium, design: .monospaced)).textSelection(.enabled)
                    Text(rgb).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error = model.error { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button(model.running ? "锁定" : "继续", action: model.toggle).disabled(model.locking)
                Button(model.countdown.map { "\($0)秒后锁定" } ?? "3秒取色", action: model.captureAfterDelay)
                    .monospacedDigit().disabled(model.locking)
                if model.starting || model.locking { ProgressView().controlSize(.small) }
                Spacer()
                Button("复制 HEX", action: model.copyCurrent).disabled(model.reading == nil || model.locking)
                Button("使用颜色", action: model.use).buttonStyle(.borderedProminent).disabled(model.reading == nil || model.locking)
            }
            Text("测色窗口保持激活时，悬停目标按空格锁色；⌘⇧C 直接锁色并复制。也可点「3秒取色」后移到目标。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(16).frame(width: 420).fixedSize(horizontal: false, vertical: true)
    }
    private var swatch: Color { let value = model.reading?.color; return Color(.sRGB, red: value?.r ?? 0, green: value?.g ?? 0, blue: value?.b ?? 0) }
    private var rgb: String {
        guard let color = model.reading?.color else { return "R —   G —   B —" }
        return "R \(Int((color.r * 255).rounded()))  G \(Int((color.g * 255).rounded()))  B \(Int((color.b * 255).rounded()))"
    }
    private var loupe: some View {
        GeometryReader { proxy in
            if let reading = model.reading {
                Image(decorative: reading.image, scale: 1).resizable().interpolation(.none)
                let cellWidth = proxy.size.width / CGFloat(reading.image.width), cellHeight = proxy.size.height / CGFloat(reading.image.height)
                Rectangle().stroke(.white, lineWidth: 3).overlay(Rectangle().stroke(.black, lineWidth: 1))
                    .frame(width: cellWidth, height: cellHeight)
                    .offset(x: CGFloat(reading.anchor.x) * cellWidth, y: CGFloat(reading.anchor.y) * cellHeight)
            } else {
                RoundedRectangle(cornerRadius: 8).fill(.secondary.opacity(0.08))
                    .overlay(Image(systemName: "eyedropper").font(.largeTitle).foregroundStyle(.secondary))
            }
        }.clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary.opacity(0.2)))
    }
}
