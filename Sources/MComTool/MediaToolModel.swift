import AVKit
import SwiftUI
import UniformTypeIdentifiers
import MComCore

@MainActor
final class MediaToolModel: ObservableObject {
    let video: Bool
    let player = AVPlayer()
    @Published private(set) var info: MediaInfo?
    @Published var options: MediaOptions
    @Published var start = ""
    @Published var end = ""
    @Published var bitrate = "3000"
    @Published var error: String?
    @Published var result: URL?
    @Published var busy = false
    @Published var progress: Double?
    private var task: Task<Void, Never>?

    init(video: Bool) {
        self.video = video
        options = MediaOptions(format: video ? .mp4 : .aac)
    }

    var clip: CMTimeRange? {
        guard let info else { return nil }
        return try? timeSelection().interval(duration: info.duration)
    }

    var canExport: Bool {
        guard let info, !busy, clip != nil else { return false }
        if !options.format.video { return !info.audioTracks.isEmpty && (!options.format.external || MediaTools.ffmpeg != nil) }
        if options.sound == .replace && options.replacement == nil { return false }
        return (64...100000).contains(Int(bitrate) ?? 0)
    }

    private func timeSelection() throws -> MediaOptions {
        var values = options
        values.start = start.isEmpty ? 0 : try MediaTools.seconds(start)
        values.end = end.isEmpty ? nil : try MediaTools.seconds(end)
        return values
    }

    private func settings() throws -> MediaOptions {
        var values = try timeSelection()
        if values.format.video {
            guard let kbps = Int(bitrate), (64...100000).contains(kbps) else { throw ToolError.invalid("视频码率范围为 64–100000 kb/s。") }
            values.videoKbps = kbps
        } else {
            values.sound = .original
            values.replacement = nil
        }
        return values
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = video ? [.movie] : [.audio, .movie]
        if panel.runModal() == .OK, let url = panel.url { load(url) }
    }

    func load(_ url: URL) {
        guard !busy else { return }
        player.pause()
        busy = true
        error = nil
        result = nil
        task = Task {
            defer { finish() }
            do {
                let item = try await MediaTools.inspect(url)
                try Task.checkCancellation()
                guard video ? item.hasVideo : !item.audioTracks.isEmpty else {
                    throw ToolError.invalid(L10n.text(video ? "请打开包含视频画面的文件。" : "文件中没有音轨。"))
                }
                info = item
                options = MediaOptions(format: video ? .mp4 : .aac)
                if item.audioTracks.isEmpty { options.sound = .mute }
                start = ""
                end = ""
                bitrate = String(item.videoBitrate > 0 ? min(8000, max(64, item.videoBitrate)) : 3000)
                player.replaceCurrentItem(with: AVPlayerItem(url: url))
            } catch { report(error) }
        }
    }

    func selectLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        error = nil
        task = Task {
            defer { finish() }
            do {
                let logo = try await Task.detached { try ImageTools.thumbnail(MediaFileDrop.read(url), maximumDimension: 2048) }.value
                try Task.checkCancellation()
                options.logo = logo
            } catch { report(error) }
        }
    }

    func selectReplacement() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        error = nil
        busy = true
        task = Task {
            defer { finish() }
            do {
                let item = try await MediaTools.inspect(url)
                try Task.checkCancellation()
                guard !item.audioTracks.isEmpty else { throw ToolError.invalid(L10n.text("文件中没有音轨。")) }
                options.replacement = url
            } catch { report(error) }
        }
    }

    func setMarker(starting: Bool) {
        guard let info else { return }
        let position = player.currentTime().seconds
        guard position.isFinite else { return }
        let marker = MediaTools.timecode(min(max(0, position), info.duration))
        if starting { start = marker } else { end = marker }
    }

    func export(frame: Bool = false) {
        guard !busy, let info else { return }
        let ext = frame ? "png" : options.format.suffix
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .data]
        panel.nameFieldStringValue = info.url.deletingPathExtension().lastPathComponent + (frame ? "-frame." : "-export.") + ext
        player.pause()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        error = nil
        result = nil
        busy = true
        let position = player.currentTime().seconds
        task = Task {
            defer { finish() }
            do {
                if frame {
                    let seconds = position.isFinite ? min(max(0, position), info.duration) : 0
                    let image = try await MediaTools.frame(at: seconds, in: info.url)
                    try Task.checkCancellation()
                    guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                        throw ToolError.invalid(L10n.text("无法生成截图。"))
                    }
                    try data.write(to: url, options: .atomic)
                } else {
                    progress = 0
                    let values = try settings()
                    try await MediaTools.export(info, options: values, to: url) { value in
                        Task { @MainActor in
                            if self.progress != nil { self.progress = value }
                        }
                    }
                }
                result = url
            } catch { report(error) }
        }
    }

    func cancel() {
        player.pause()
        task?.cancel()
    }

    private func finish() {
        progress = nil
        busy = false
        task = nil
    }

    private func report(_ error: Error) {
        if !Task.isCancelled { self.error = L10n.text(error.localizedDescription) }
    }
}
