import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

public struct MediaInfo {
    public let url: URL
    public let bytes: Int64
    public let duration: Double
    public let frameSize: CGSize
    public let fps: Float
    public let videoCodec: String
    public let videoBitrate: Int
    public let audioTracks: [String]
    public var hasVideo: Bool { frameSize.width > 0 }
}

public enum MediaFormat: String, CaseIterable {
    case mp4 = "MP4", mov = "MOV", aac = "M4A · AAC", alac = "M4A · ALAC"
    case wav = "WAV", aiff = "AIFF", mp3 = "MP3", flac = "FLAC", opus = "Opus"
    public var video: Bool { self == .mp4 || self == .mov }
    public var external: Bool { [.mp3, .flac, .opus].contains(self) }
    public var compressedAudio: Bool { video || [.aac, .mp3, .opus].contains(self) }
    public var suffix: String {
        switch self {
        case .aac, .alac: return "m4a"
        default: return rawValue.lowercased()
        }
    }
    var fileType: AVFileType {
        switch self {
        case .mp4: return .mp4
        case .mov: return .mov
        case .aac, .alac: return .m4a
        case .aiff: return .aiff
        default: return .wav
        }
    }
}

public struct MediaOptions {
    public enum Sound: String, CaseIterable { case original, mute, replace }
    public enum Corner: String, CaseIterable { case topLeft, topRight, bottomLeft, bottomRight }
    public var format: MediaFormat
    public var start = 0.0
    public var end: Double?
    public var track = 0
    public var sound: Sound = .original
    public var replacement: URL?
    public var audioKbps = 160
    public var availableAudioBitrates: [Int] {
        let monoAAC = mono && (format.video || format == .aac)
        return [64, 96, 128, 160, 192, 256, 320].filter { !monoAAC || $0 <= 256 }
    }
    public var sampleRate = 48000
    public var mono = false
    public var volume = 1.0
    public var hevc = false
    public var videoKbps = 3000
    public var maxEdge = 0
    public var maxFPS = 0
    public var logo: CGImage?
    public var corner: Corner = .topRight
    public var logoScale = 0.18
    public var opacity = 0.85
    public init(format: MediaFormat) { self.format = format }

    public func interval(duration: Double) throws -> CMTimeRange {
        let stop = end ?? duration
        guard start.isFinite, stop.isFinite, start >= 0, start < stop, stop <= duration + 0.0005 else {
            throw ToolError.invalid("请检查起止时间，结束时间须晚于开始时间且不超过文件时长。")
        }
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 60000),
                                end: CMTime(seconds: min(stop, duration), preferredTimescale: 60000))
        guard range.duration.seconds > 0 else { throw ToolError.invalid("所选片段太短。") }
        return range
    }

    public func renderSize(_ source: CGSize) -> CGSize {
        let factor = maxEdge > 0 ? min(1, CGFloat(maxEdge) / max(source.width, source.height)) : 1
        return CGSize(width: floor(source.width * factor / 2) * 2, height: floor(source.height * factor / 2) * 2)
    }

    // Coordinates are relative to the top left of the displayed image.
    public func logoRect(in size: CGSize) -> CGRect {
        guard let logo, size.width > 0, size.height > 0 else { return .zero }
        let margin = min(size.width, size.height) * 0.035
        let scale = min(size.width * logoScale / CGFloat(logo.width), (size.height - 2 * margin) / CGFloat(logo.height))
        let width = CGFloat(logo.width) * scale, height = CGFloat(logo.height) * scale
        let x = corner == .topLeft || corner == .bottomLeft ? margin : size.width - margin - width
        let y = corner == .topLeft || corner == .topRight ? margin : size.height - margin - height
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

public enum MediaTools {
    public static var ffmpeg: URL? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/local/bin/ffmpeg"]
            .first(where: FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
    }

    public static func seconds(_ text: String) throws -> Double {
        let fields = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(fields.count) else { throw ToolError.invalid("时间格式应为秒或 HH:MM:SS.sss") }
        var value = 0.0
        for (index, field) in fields.enumerated() {
            guard let part = Double(field), part.isFinite, part >= 0,
                  index == 0 || part < 60, index == fields.count - 1 || part.rounded() == part else {
                throw ToolError.invalid("时间格式应为秒或 HH:MM:SS.sss")
            }
            value = value * 60 + part
        }
        return value
    }

    public static func timecode(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e12 else { return "—" }
        let ms = Int((seconds * 1000).rounded())
        return String(format: "%02d:%02d:%02d.%03d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000)
    }

    private static func codec(_ description: CMFormatDescription) -> String {
        let id = CMFormatDescriptionGetMediaSubType(description)
        switch id {
        case kCMVideoCodecType_H264: return "H.264"
        case kCMVideoCodecType_HEVC: return "HEVC"
        case kAudioFormatMPEG4AAC: return "AAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatLinearPCM: return "PCM"
        default:
            var bytes = id.bigEndian
            return withUnsafeBytes(of: &bytes) { String(bytes: $0, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "—" }
        }
    }

    public static func inspect(_ url: URL) async throws -> MediaInfo {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ToolError.invalid("请选择本地音视频文件。")
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let length = try await asset.load(.duration).seconds
        guard length.isFinite, length > 0 else { throw ToolError.invalid("无法读取媒体时长。") }
        let video = try await asset.loadTracks(withMediaType: .video).first
        var frame = CGSize.zero, fps: Float = 0, bitrate = 0, name = ""
        if let video {
            let (size, transform, rate, speed, formats) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate, .estimatedDataRate, .formatDescriptions)
            frame = CGRect(origin: .zero, size: size).applying(transform).standardized.size
            fps = rate.isFinite ? rate : 0
            if speed.isFinite && speed > 0 && speed < 1e15 { bitrate = Int(speed / 1000) }
            name = formats.first.map(codec) ?? "—"
        }
        var audio = [String]()
        for track in try await asset.loadTracks(withMediaType: .audio) {
            let (formats, rate) = try await track.load(.formatDescriptions, .estimatedDataRate)
            guard let format = formats.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else {
                audio.append("—"); continue
            }
            let speed = rate.isFinite && rate > 0 ? String(format: " · %.0f kb/s", rate / 1000) : ""
            audio.append("\(codec(format)) · \(asbd.mSampleRate.formatted(.number.grouping(.never))) Hz · \(asbd.mChannelsPerFrame) ch" + speed)
        }
        guard video != nil || !audio.isEmpty else { throw ToolError.invalid("文件中没有可读取的音视频轨道。") }
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return MediaInfo(url: url, bytes: Int64(bytes), duration: length, frameSize: frame, fps: fps,
                         videoCodec: name, videoBitrate: bitrate, audioTracks: audio)
    }

    // Decode in small buffers so the overview has a fixed memory cost even for long files.
    public static func waveform(_ info: MediaInfo, track index: Int) async throws -> [Float] {
        let asset = AVURLAsset(url: info.url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard tracks.indices.contains(index) else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [tracks[index]], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: 1, AVSampleRateKey: 8000,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ])
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var peaks = [Float](repeating: 0, count: 360)
        let scale = Double(peaks.count) / info.duration
        while reader.status == .reading {
            try Task.checkCancellation()
            let more = autoreleasepool {
                guard let buffer = output.copyNextSampleBuffer(), let block = buffer.dataBuffer else { return false }
                let time = buffer.presentationTimeStamp.seconds
                guard time.isFinite else { return true }
                let bytes = CMBlockBufferGetDataLength(block)
                var samples = [Int16](repeating: 0, count: bytes / 2)
                guard bytes.isMultiple(of: 2), bytes > 0,
                      CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: &samples) == noErr else { return false }
                for (i, sample) in samples.enumerated() {
                    let bin = (time + Double(i) / 8000) * scale
                    if bin >= 0 && bin < Double(peaks.count) {
                        peaks[Int(bin)] = max(peaks[Int(bin)], Float(sample.magnitude))
                    }
                }
                return true
            }
            if !more { break }
        }
        guard reader.status == .completed, let maximum = peaks.max(), maximum > 0 else { return [] }
        return peaks.map { $0 / maximum }
    }

    public static func frame(at seconds: Double, in url: URL) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceAfter = .zero
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 60000)).image
    }
}
