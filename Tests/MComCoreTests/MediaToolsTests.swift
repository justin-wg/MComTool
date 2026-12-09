import XCTest
import AVFoundation
@testable import MComCore

final class MediaToolsTests: XCTestCase {
    func testTimeFieldsAndTrimValidation() throws {
        XCTAssertEqual(try MediaTools.seconds("01:02:03.125"), 3723.125)
        XCTAssertEqual(try MediaTools.seconds("1:02.5"), 62.5)
        XCTAssertEqual(try MediaTools.seconds(" 75.25 "), 75.25)
        XCTAssertEqual(MediaTools.timecode(3599.9998), "01:00:00.000")
        for invalid in ["", "1::2", "-2", "00:60", "1:60:00", "nan", "Inf", "0.5:30"] {
            XCTAssertThrowsError(try MediaTools.seconds(invalid))
        }
        var options = MediaOptions(format: .mp4)
        options.start = 0.2
        options.end = 0.1
        XCTAssertThrowsError(try options.interval(duration: 1))
        options.end = 1.01
        XCTAssertThrowsError(try options.interval(duration: 1))
        options.end = nil
        XCTAssertEqual(try options.interval(duration: 1).duration.seconds, 0.8, accuracy: 0.0001)
    }

    func testMonoAACBitrateLimits() {
        var options = MediaOptions(format: .aac)
        XCTAssertEqual(options.availableAudioBitrates.last, 320)
        options.mono = true
        XCTAssertEqual(options.availableAudioBitrates.last, 256)
        options.format = .mp4
        XCTAssertEqual(options.availableAudioBitrates.last, 256)
        options.format = .mp3
        XCTAssertEqual(options.availableAudioBitrates.last, 320)
    }

    func testAspectFitAndLogoGeometry() throws {
        var options = MediaOptions(format: .mp4)
        options.maxEdge = 1280
        XCTAssertEqual(options.renderSize(CGSize(width: 1080, height: 1920)), CGSize(width: 720, height: 1280))
        XCTAssertEqual(options.renderSize(CGSize(width: 321, height: 181)), CGSize(width: 320, height: 180))
        let context = try XCTUnwrap(CGContext(data: nil, width: 10, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        options.logo = try XCTUnwrap(context.makeImage())
        let bounds = CGRect(x: 0, y: 0, width: 640, height: 360)
        for corner in MediaOptions.Corner.allCases {
            options.corner = corner
            let rect = options.logoRect(in: bounds.size)
            XCTAssertTrue(bounds.contains(rect))
            XCTAssertEqual(rect.width / rect.height, 0.05, accuracy: 0.001)
            XCTAssertEqual(rect.midX < bounds.midX, corner == .topLeft || corner == .bottomLeft)
        }
    }

    func testLocalAudioExportAndInputProtection() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("silence.wav")
        try makeSilence(source)
        let original = try Data(contentsOf: source)
        let info = try await MediaTools.inspect(source)
        XCTAssertFalse(info.hasVideo)
        XCTAssertEqual(info.audioTracks.count, 1)
        var options = MediaOptions(format: .wav)
        options.mono = true
        options.start = 0.25
        options.end = 0.75
        do {
            try await MediaTools.export(info, options: options, to: source)
            XCTFail("Overwriting the input must be rejected")
        } catch is ToolError {}
        XCTAssertEqual(try Data(contentsOf: source), original)
        let output = dir.appendingPathComponent("clip.wav")
        try await MediaTools.export(info, options: options, to: output)
        let clip = try await MediaTools.inspect(output)
        XCTAssertEqual(clip.duration, 0.5, accuracy: 0.01)
        XCTAssertTrue(clip.audioTracks[0].contains("48000 Hz · 1 ch"))
        let previous = try Data(contentsOf: output)
        options.track = 4
        do {
            try await MediaTools.export(info, options: options, to: output)
            XCTFail("Missing source track must be rejected")
        } catch is ToolError {}
        XCTAssertEqual(try Data(contentsOf: output), previous)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 2)
    }

    private func makeSilence(_ url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData)
        samples[0].initialize(repeating: 0, count: 44100)
        try file.write(from: buffer)
    }
}
