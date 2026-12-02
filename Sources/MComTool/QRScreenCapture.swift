import Foundation
import CoreGraphics
import Darwin
import MComCore

enum QRScreenCaptureResult: Sendable {
    case image(Data)
    case cancelled
}

/// The system selection interface writes to a private PNG that is deleted before returning.
enum QRScreenCapture {
    static func capture(beforeSelection: @escaping @MainActor @Sendable () async -> Void) async throws -> QRScreenCaptureResult {
        let control = CaptureProcessControl()
        return try await withTaskCancellationHandler {
            let allowed = try await Task.detached(priority: .userInitiated) {
                try control.checkCancellation()
                return CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
            }.value
            try control.checkCancellation()
            guard allowed else { throw ToolError.invalid("未获得屏幕录制权限。请在系统设置 → 隐私与安全性 → 屏幕录制（或屏幕与系统音频录制）中允许 MComTool，再重新尝试；系统若提示重启，请重启应用。") }
            await beforeSelection()
            return try await Task.detached(priority: .userInitiated) {
                try control.checkCancellation()
                return try runCapture(control)
            }.value
        } onCancel: {
            control.cancel()
        }
    }

    private static func runCapture(_ control: CaptureProcessControl) throws -> QRScreenCaptureResult {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("MComTool-QR-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: directory) }
        let screenshot = directory.appendingPathComponent("selection.png")
        let errorURL = directory.appendingPathComponent("capture-error.txt")
        guard manager.createFile(atPath: errorURL.path, contents: Data(), attributes: [.posixPermissions: 0o600]) else { throw ToolError.invalid("无法创建截图临时文件") }
        let errorHandle = try FileHandle(forWritingTo: errorURL)
        defer { try? errorHandle.close() }
        let process = Process(), done = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -s restricts the interaction to a dragged rectangle; -r omits screen DPI metadata.
        process.arguments = ["-i", "-s", "-r", "-x", "-t", "png", screenshot.path]
        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice; process.standardError = errorHandle
        process.terminationHandler = { _ in done.signal() }
        try control.launch(process)
        let deadline = Date().addingTimeInterval(180)
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            if control.isCancelled {
                stop(process, done: done)
                throw CancellationError()
            }
            if Date() >= deadline {
                stop(process, done: done)
                throw ToolError.invalid("截图选择已超时，请重新点击“截图识别”并框选二维码区域。")
            }
        }
        try control.checkCancellation()
        guard manager.fileExists(atPath: screenshot.path) else {
            var errorData = Data()
            if let readHandle = try? FileHandle(forReadingFrom: errorURL) { errorData = (try? readHandle.read(upToCount: 8192)) ?? Data(); try? readHandle.close() }
            let diagnostic = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if diagnostic.localizedCaseInsensitiveContains("cancel") { return .cancelled }
            if !diagnostic.isEmpty {
                throw ToolError.invalid("系统未生成截图：\(diagnostic)\n请确认已允许屏幕录制，然后重新尝试。")
            }
            guard [0, 1].contains(process.terminationStatus) else { throw ToolError.invalid("系统未生成截图（退出码 \(process.terminationStatus)），请重新尝试。") }
            // Escape (and Control-to-clipboard) can end the interface without producing a file.
            return .cancelled
        }
        guard process.terminationStatus == 0 else { throw ToolError.invalid("截图失败（系统退出码 \(process.terminationStatus)），请重新尝试。") }
        let size = try screenshot.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= ImageTools.maximumFileBytes else { throw ToolError.invalid("截图为空或超过 50 MB，请框选更小的区域") }
        let data = try Data(contentsOf: screenshot)
        guard data.count <= ImageTools.maximumFileBytes else { throw ToolError.invalid("截图超过 50 MB，请框选更小的区域") }
        return .image(data)
    }

    private static func stop(_ process: Process, done: DispatchSemaphore) {
        if process.isRunning { process.terminate() }
        if done.wait(timeout: .now() + 2) == .timedOut, process.isRunning {
            // Only terminate the child created for this individual screenshot.
            kill(process.processIdentifier, SIGKILL)
            _ = done.wait(timeout: .now() + 2)
        }
    }
}

private final class CaptureProcessControl: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func checkCancellation() throws { if isCancelled { throw CancellationError() } }
    func launch(_ process: Process) throws {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { throw CancellationError() }
        try process.run(); self.process = process
    }
    func cancel() {
        lock.lock(); cancelled = true; let active = process; lock.unlock()
        if let active, active.isRunning { active.terminate() }
    }
}
