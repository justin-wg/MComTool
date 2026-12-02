import XCTest
import Foundation
@testable import MComCore

final class BatchFileToolsTests: XCTestCase {
    private func withDirectories(_ work: (URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MComTool-batch-tests-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true), target = root.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try work(source, target)
    }
    @discardableResult
    private func file(_ directory: URL, _ name: String, _ data: Data = Data("fixture".utf8)) throws -> URL {
        let url = directory.appendingPathComponent(name); try data.write(to: url); return url
    }

    func testPreviewNamingRulesPreserveExtensionAndSequenceOrder() throws {
        try withDirectories { source, target in
            let first = try file(source, "old_sensor.log"), second = try file(source, "old_device.txt")
            let rules = BatchFileNaming(prefix: "pre_", suffix: "_end", find: "old", replacement: "new", separator: "-", numbered: true, sequenceStart: 7, sequenceWidth: 3)
            let plan = try BatchFileTools.preview(files: [first, second], action: .copy, naming: rules, directory: target)
            XCTAssertEqual(plan.readyCount, 2)
            XCTAssertEqual(plan.entries.map { $0.destination?.lastPathComponent }, ["pre_new_sensor-007_end.log", "pre_new_device-008_end.txt"])
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
            let renamed = try BatchFileTools.preview(files: [first], action: .rename, naming: BatchFileNaming(baseName: "report", numbered: true))
            XCTAssertEqual(renamed.entries[0].destination?.lastPathComponent, "report_001.log")
        }
    }

    func testCopyPreservesContentPermissionsAndModificationDate() throws {
        try withDirectories { source, target in
            let data = Data((0..<16387).map { UInt8($0 % 251) }), original = try file(source, "sample.bin", data)
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            try FileManager.default.setAttributes([.posixPermissions: 0o640, .modificationDate: date], ofItemAtPath: original.path)
            let plan = try BatchFileTools.preview(files: [original], action: .copy, directory: target)
            var progress: [UInt64] = []
            let results = try BatchFileTools.execute(plan, progress: { progress.append($0.completedBytes) })
            XCTAssertEqual(results[0].status, .completed)
            let destination = target.appendingPathComponent("sample.bin")
            XCTAssertEqual(try Data(contentsOf: destination), data); XCTAssertEqual(try Data(contentsOf: original), data)
            let attrs = try FileManager.default.attributesOfItem(atPath: destination.path)
            XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o640)
            XCTAssertEqual((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0, date.timeIntervalSince1970, accuracy: 0.001)
            XCTAssertEqual(progress.first, 0); XCTAssertEqual(progress.last, UInt64(data.count))
        }
    }

    func testRenameMoveAndUnchangedPaths() throws {
        try withDirectories { source, target in
            let original = try file(source, "sample.bin")
            let noChange = try BatchFileTools.preview(files: [original], action: .rename)
            XCTAssertEqual(noChange.entries[0].status, .unchanged)
            XCTAssertEqual(try BatchFileTools.execute(noChange)[0].status, .skipped)
            let plan = try BatchFileTools.preview(files: [original], action: .rename, naming: BatchFileNaming(prefix: "new_"))
            XCTAssertEqual(try BatchFileTools.execute(plan)[0].status, .completed)
            let renamed = source.appendingPathComponent("new_sample.bin")
            XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
            let move = try BatchFileTools.preview(files: [renamed], action: .move, directory: target)
            XCTAssertEqual(try BatchFileTools.execute(move)[0].status, .completed)
            XCTAssertFalse(FileManager.default.fileExists(atPath: renamed.path))
            XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("new_sample.bin")), Data("fixture".utf8))
        }
    }

    func testExistingDuplicateAndOverlappingDestinationsBlockExecution() throws {
        try withDirectories { source, target in
            let a = try file(source, "a.txt", Data("A".utf8)), b = try file(source, "b.txt", Data("B".utf8))
            let occupied = try file(target, "a.txt", Data("KEEP".utf8))
            let conflict = try BatchFileTools.preview(files: [a], action: .copy, directory: target)
            XCTAssertEqual(conflict.blockedCount, 1); XCTAssertThrowsError(try BatchFileTools.execute(conflict))
            XCTAssertEqual(try Data(contentsOf: occupied), Data("KEEP".utf8))
            let duplicate = try BatchFileTools.preview(files: [a, b], action: .copy, naming: BatchFileNaming(baseName: "same"), directory: target)
            XCTAssertEqual(duplicate.blockedCount, 2); XCTAssertThrowsError(try BatchFileTools.execute(duplicate))
            let overlap = try BatchFileTools.preview(files: [a, b], action: .rename, naming: BatchFileNaming(find: "a", replacement: "b"))
            XCTAssertEqual(overlap.blockedCount, 2); XCTAssertThrowsError(try BatchFileTools.execute(overlap))
            XCTAssertEqual(try Data(contentsOf: a), Data("A".utf8)); XCTAssertEqual(try Data(contentsOf: b), Data("B".utf8))
        }
    }

    func testExecutionRevalidatesWholePlanBeforeAnyChange() throws {
        try withDirectories { source, target in
            let a = try file(source, "a.bin"), b = try file(source, "b.bin")
            let plan = try BatchFileTools.preview(files: [a, b], action: .copy, directory: target)
            _ = try file(target, "b.bin", Data("LATER".utf8))
            XCTAssertThrowsError(try BatchFileTools.execute(plan))
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("a.bin").path))
            XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("b.bin")), Data("LATER".utf8))
        }
        try withDirectories { source, target in
            let a = try file(source, "a.bin")
            let plan = try BatchFileTools.preview(files: [a], action: .copy, directory: target)
            try Data("CHANGED".utf8).write(to: a, options: .atomic)
            XCTAssertThrowsError(try BatchFileTools.execute(plan)) { XCTAssertEqual($0 as? BatchFileError, .changed) }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
        }
    }

    func testDestinationRaceNeverOverwritesAndCleansTemporaryCopy() throws {
        try withDirectories { source, target in
            let original = try file(source, "large.bin", Data(repeating: 7, count: 2 * 1024 * 1024))
            let plan = try BatchFileTools.preview(files: [original], action: .copy, directory: target)
            let destination = target.appendingPathComponent("large.bin"); var created = false; var writeError: Error?
            let result = try BatchFileTools.execute(plan, progress: { update in
                if update.completedBytes > 0 && !created {
                    created = true
                    do { try Data("LATER".utf8).write(to: destination) } catch { writeError = error }
                }
            })
            XCTAssertNil(writeError); XCTAssertEqual(result[0].status, .failed)
            XCTAssertEqual(try Data(contentsOf: destination), Data("LATER".utf8))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), ["large.bin"])
        }
    }

    func testCancellationDiscardsUncommittedCopyAndLeavesSources() throws {
        try withDirectories { source, target in
            let a = try file(source, "large.bin", Data(repeating: 7, count: 3 * 1024 * 1024)), b = try file(source, "next.bin")
            let plan = try BatchFileTools.preview(files: [a, b], action: .copy, directory: target)
            var shouldCancel = false
            let results = try BatchFileTools.execute(plan, shouldCancel: { shouldCancel }, progress: { if $0.completedBytes >= 1024 * 1024 { shouldCancel = true } })
            XCTAssertEqual(results.map(\.status), [.cancelled, .cancelled])
            XCTAssertTrue(FileManager.default.fileExists(atPath: a.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
        }
    }

    func testCancellationKeepsAlreadyCompletedRename() throws {
        try withDirectories { source, _ in
            let a = try file(source, "a.bin"), b = try file(source, "b.bin")
            let plan = try BatchFileTools.preview(files: [a, b], action: .rename, naming: BatchFileNaming(prefix: "new_"))
            var shouldCancel = false
            let result = try BatchFileTools.execute(plan, shouldCancel: { shouldCancel }, completed: { if $0.status == .completed { shouldCancel = true } })
            XCTAssertEqual(result.map(\.status), [.completed, .cancelled])
            XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("new_a.bin").path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: b.path)); XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
        }
    }

    func testDirectoriesSymlinksInvalidNamesAndSequenceOverflowAreRejected() throws {
        try withDirectories { source, target in
            let original = try file(source, "a.txt")
            let symlink = source.appendingPathComponent("link.txt")
            try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: original)
            XCTAssertEqual(try BatchFileTools.preview(files: [source, symlink], action: .copy, directory: target).blockedCount, 2)
            XCTAssertEqual(try BatchFileTools.preview(files: [original], action: .rename, naming: BatchFileNaming(prefix: "../")).blockedCount, 1)
            let second = try file(source, "b.txt")
            let rules = BatchFileNaming(numbered: true, sequenceStart: UInt64.max)
            XCTAssertEqual(try BatchFileTools.preview(files: [original, second], action: .rename, naming: rules).blockedCount, 1)
            XCTAssertThrowsError(try BatchFileTools.preview(files: [original], action: .copy))
            XCTAssertThrowsError(try BatchFileTools.preview(files: [original], action: .rename, shouldCancel: { true })) { XCTAssertEqual($0 as? BatchFileError, .cancelled) }
        }
    }

    func testCSVQuotesPathsAndKeepsResultStatus() throws {
        try withDirectories { source, target in
            let original = try file(source, "quote\"d,file.bin")
            let plan = try BatchFileTools.preview(files: [original], action: .copy, directory: target)
            let result = try BatchFileTools.execute(plan)
            let manifest = BatchFileTools.manifest(action: .copy, results: result)
            XCTAssertTrue(manifest.hasPrefix("action,source,destination,status\n"))
            XCTAssertTrue(manifest.contains("quote\"\"d,file.bin")); XCTAssertTrue(manifest.contains("已复制"))
        }
    }
}
