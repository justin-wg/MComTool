import AVFoundation
import CoreImage

extension MediaTools {
    public static func export(_ info: MediaInfo, options: MediaOptions, to destination: URL,
                              progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let manager = FileManager.default
        let existed = manager.fileExists(atPath: destination.path)
        guard destination.isFileURL, destination.pathExtension.lowercased() == options.format.suffix else {
            throw ToolError.invalid("导出扩展名与所选格式不符。")
        }
        if existed {
            let output = try destination.resourceValues(forKeys: [.fileResourceIdentifierKey, .isRegularFileKey])
            guard output.isRegularFile == true, let id = output.fileResourceIdentifier else { throw ToolError.invalid("请选择普通文件。") }
            for source in [info.url, options.replacement].compactMap({ $0 }) {
                let input = try source.resourceValues(forKeys: [.fileResourceIdentifierKey])
                guard !id.isEqual(input.fileResourceIdentifier) else { throw ToolError.invalid("请另存为新文件，不能覆盖输入文件。") }
            }
        }
        let range = try options.interval(duration: info.duration)
        guard (64...100000).contains(options.videoKbps), (32...320).contains(options.audioKbps),
              [44100, 48000].contains(options.sampleRate), (0...1).contains(options.volume),
              (0...1).contains(options.opacity), (0.01...1).contains(options.logoScale) else {
            throw ToolError.invalid("导出参数超出范围。")
        }
        try Task.checkCancellation()
        let folder = destination.deletingLastPathComponent().appendingPathComponent(".mcomtool-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        let output = folder.appendingPathComponent("result.\(options.format.suffix)")
        let native = options.format.external ? folder.appendingPathComponent("intermediate.wav") : output
        let composition = AVMutableComposition()
        let source = AVURLAsset(url: info.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let reader = try AVAssetReader(asset: composition)
        let writer = try AVAssetWriter(outputURL: native, fileType: options.format.fileType)
        var channels = [MediaChannel]()
        if options.format.video {
            guard let video = try await source.loadTracks(withMediaType: .video).first else {
                throw ToolError.invalid("文件中没有视频轨道。")
            }
            let track = try await insert(video, range: range, into: composition)
            channels.append(try await videoChannel(track: track, original: video, info: info, duration: range.duration, options: options))
        }
        if !options.format.video || options.sound != .mute {
            let replace = options.format.video && options.sound == .replace
            let audioAsset: AVURLAsset
            if replace {
                guard let replacement = options.replacement else { throw ToolError.invalid("请选择替换音轨的文件。") }
                audioAsset = AVURLAsset(url: replacement)
            } else {
                audioAsset = source
            }
            let tracks = try await audioAsset.loadTracks(withMediaType: .audio)
            let index = replace ? 0 : options.track
            if tracks.indices.contains(index) {
                let clip = replace ? CMTimeRange(start: .zero, duration: range.duration) : range
                let track = try await insert(tracks[index], range: clip, into: composition)
                channels.append(audioChannel(track: track, options: options))
            } else if replace || !options.format.video || !tracks.isEmpty {
                throw ToolError.invalid("没有找到可用的音轨。")
            }
        }
        for channel in channels {
            guard reader.canAdd(channel.output), writer.canAdd(channel.input) else { throw ToolError.invalid("系统不支持所选编码组合。") }
            reader.add(channel.output)
            writer.add(channel.input)
        }
        try Task.checkCancellation()
        guard writer.startWriting() else { throw writer.error ?? ToolError.invalid("无法启动编码器。") }
        defer {
            if writer.status == .writing { writer.cancelWriting() }
            if reader.status == .reading { reader.cancelReading() }
        }
        guard reader.startReading() else { throw reader.error ?? ToolError.invalid("无法读取媒体。") }
        writer.startSession(atSourceTime: .zero)
        let total = range.duration.seconds
        let fraction = options.format.external ? 0.8 : 1.0
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, channel) in channels.enumerated() {
                group.addTask {
                    try await channel.copy(to: writer) { time in
                        if index == 0 { progress(min(0.99, time / total * fraction)) }
                    }
                }
            }
            while try await group.next() != nil {}
        }
        try Task.checkCancellation()
        if reader.status == .failed { throw reader.error ?? ToolError.invalid("读取媒体失败。") }
        writer.endSession(atSourceTime: range.duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? ToolError.invalid("媒体导出失败。") }
        if options.format.external {
            try await convertAudio(native, to: output, options: options)
        }
        try Task.checkCancellation()
        if existed {
            _ = try manager.replaceItemAt(destination, withItemAt: output)
        } else {
            try manager.moveItem(at: output, to: destination)
        }
        progress(1)
    }

    private static func insert(_ source: AVAssetTrack, range: CMTimeRange, into composition: AVMutableComposition) async throws -> AVMutableCompositionTrack {
        let available = try await source.load(.timeRange)
        let clip = CMTimeRangeGetIntersection(available, otherRange: range)
        guard clip.duration.seconds > 0, let track = composition.addMutableTrack(withMediaType: source.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ToolError.invalid("所选片段中没有可用的轨道数据。")
        }
        try track.insertTimeRange(clip, of: source, at: clip.start - range.start)
        return track
    }

    private static func videoChannel(track: AVAssetTrack, original: AVAssetTrack, info: MediaInfo,
                                     duration: CMTime, options: MediaOptions) async throws -> MediaChannel {
        let size = options.renderSize(info.frameSize)
        guard size.width >= 2, size.height >= 2, size.width <= 8192, size.height <= 8192 else {
            throw ToolError.invalid("请将导出尺寸调整到 2 到 8192 像素之间。")
        }
        let (sourceSize, rotation) = try await original.load(.naturalSize, .preferredTransform)
        let bounds = CGRect(origin: .zero, size: sourceSize).applying(rotation).standardized
        let origin = CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)
        let scale = CGAffineTransform(scaleX: size.width / bounds.width, y: size.height / bounds.height)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(rotation.concatenating(origin).concatenating(scale), at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        instruction.layerInstructions = [layer]
        let composition = AVMutableVideoComposition()
        composition.instructions = [instruction]
        composition.renderSize = size
        let fps = info.fps > 0 ? Double(info.fps) : 30
        let target = min(fps, options.maxFPS > 0 ? Double(options.maxFPS) : fps)
        composition.frameDuration = CMTime(seconds: 1 / max(1, min(target, 240)), preferredTimescale: 60000)
        let pixelOptions: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: pixelOptions)
        output.videoComposition = composition
        let codec: AVVideoCodecType = options.hevc ? .hevc : .h264
        let settings: [String: Any] = [
            AVVideoCodecKey: codec, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: options.videoKbps * 1000]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let overlay = options.logo.map { LogoRenderer(input: input, logo: $0, size: size, options: options) }
        return MediaChannel(output: output, input: input, overlay: overlay)
    }

    private static func audioChannel(track: AVAssetTrack, options: MediaOptions) -> MediaChannel {
        let channels = options.mono ? 1 : 2
        let rate = options.format == .opus ? 48000 : options.sampleRate
        let pcm: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: channels, AVSampleRateKey: rate,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: pcm)
        let gain = AVMutableAudioMixInputParameters(track: track)
        gain.setVolume(Float(options.volume), at: .zero)
        let mix = AVMutableAudioMix()
        mix.inputParameters = [gain]
        output.audioMix = mix
        var settings: [String: Any] = [AVNumberOfChannelsKey: channels, AVSampleRateKey: rate]
        switch options.format {
        case .alac:
            settings[AVFormatIDKey] = kAudioFormatAppleLossless
            settings[AVEncoderBitDepthHintKey] = 16
        case .aac, .mp4, .mov:
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = min(options.audioKbps, options.availableAudioBitrates.last ?? 256) * 1000
        default:
            settings = pcm
            settings[AVLinearPCMIsBigEndianKey] = options.format == .aiff
        }
        return MediaChannel(output: output, input: AVAssetWriterInput(mediaType: .audio, outputSettings: settings))
    }

    private static func convertAudio(_ input: URL, to output: URL, options: MediaOptions) async throws {
        guard let binary = ffmpeg else { throw ToolError.invalid("此格式需要安装 FFmpeg。") }
        let process = Process()
        process.executableURL = binary
        var args = ["-nostdin", "-v", "error", "-i", input.path, "-map", "0:a:0"]
        if options.format != .flac {
            args += ["-c:a", options.format == .mp3 ? "libmp3lame" : "libopus", "-b:a", "\(options.audioKbps)k"]
        }
        process.arguments = args + [output.path]
        process.standardError = FileHandle.nullDevice
        try process.run()
        do {
            while process.isRunning { try await Task.sleep(nanoseconds: 100_000_000) }
        } catch {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            throw error
        }
        guard process.terminationStatus == 0 else { throw ToolError.invalid("FFmpeg 转换失败，请检查编码器和磁盘空间。") }
    }
}

private struct MediaChannel {
    let output: AVAssetReaderOutput
    let input: AVAssetWriterInput
    var overlay: LogoRenderer?

    func copy(to writer: AVAssetWriter, progress: (Double) -> Void) async throws {
        defer { input.markAsFinished() }
        var lastReport = -1.0
        while true {
            try Task.checkCancellation()
            guard writer.status == .writing else { throw writer.error ?? ToolError.invalid("编码器已停止。") }
            guard input.isReadyForMoreMediaData else {
                try await Task.sleep(nanoseconds: 3_000_000)
                continue
            }
            let time: Double? = try autoreleasepool {
                guard let buffer = output.copyNextSampleBuffer() else { return nil }
                let written = overlay?.append(buffer) ?? input.append(buffer)
                guard written else { throw writer.error ?? ToolError.invalid("无法写入媒体数据。") }
                return buffer.presentationTimeStamp.seconds
            }
            guard let time else { break }
            if time - lastReport >= 0.2 { progress(time); lastReport = time }
        }
    }
}

private final class LogoRenderer {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let image: CIImage
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor

    init(input: AVAssetWriterInput, logo: CGImage, size: CGSize, options: MediaOptions) {
        let rect = options.logoRect(in: size)
        let alpha = CIVector(x: 0, y: 0, z: 0, w: options.opacity)
        image = CIImage(cgImage: logo)
            .transformed(by: CGAffineTransform(scaleX: rect.width / CGFloat(logo.width), y: rect.height / CGFloat(logo.height)))
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: size.height - rect.maxY))
            .applyingFilter("CIColorMatrix", parameters: ["inputAVector": alpha])
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
    }

    func append(_ buffer: CMSampleBuffer) -> Bool {
        guard let source = buffer.imageBuffer, let pool = adaptor.pixelBufferPool else { return false }
        var result: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &result) == kCVReturnSuccess, let result else { return false }
        context.render(image.composited(over: CIImage(cvPixelBuffer: source)), to: result)
        return adaptor.append(result, withPresentationTime: buffer.presentationTimeStamp)
    }
}
