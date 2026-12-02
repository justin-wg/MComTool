import Foundation
import Darwin

public enum BatchFileAction: String, CaseIterable, Identifiable, Sendable {
    case rename = "重命名", copy = "复制", move = "移动"
    public var id: String { rawValue }
}

public struct BatchFileNaming: Equatable, Sendable {
    public var prefix: String, suffix: String, find: String, replacement: String, baseName: String, separator: String
    public var numbered: Bool, sequenceStart: UInt64, sequenceWidth: Int
    public init(prefix: String = "", suffix: String = "", find: String = "", replacement: String = "", baseName: String = "", separator: String = "_",
                numbered: Bool = false, sequenceStart: UInt64 = 1, sequenceWidth: Int = 3) {
        self.prefix = prefix; self.suffix = suffix; self.find = find; self.replacement = replacement
        self.baseName = baseName; self.separator = separator; self.numbered = numbered; self.sequenceStart = sequenceStart; self.sequenceWidth = sequenceWidth
    }
}

public enum BatchFilePreviewStatus: Equatable, Sendable {
    case ready, unchanged, blocked(String)
    public var message: String { switch self { case .ready: return "可执行"; case .unchanged: return "名称未变化，跳过"; case .blocked(let reason): return reason } }
}

public struct BatchFilePlanEntry: Identifiable, Sendable {
    public let id: UUID
    public let source: URL
    public let destination: URL?
    public var status: BatchFilePreviewStatus
    public var byteCount: UInt64 { snapshot?.size ?? 0 }
    fileprivate let snapshot: BatchFileSnapshot?
}

public struct BatchFilePlan: Sendable {
    public let action: BatchFileAction
    public let entries: [BatchFilePlanEntry]
    public var readyCount: Int { entries.filter { $0.status == .ready }.count }
    public var blockedCount: Int { entries.filter { if case .blocked = $0.status { return true }; return false }.count }
}

public struct BatchFileResult: Identifiable, Sendable {
    public enum Status: Equatable, Sendable { case completed, skipped, failed, cancelled, copiedOnly }
    public let id: UUID
    public let source: URL
    public let destination: URL?
    public let status: Status
    public let message: String
}

public struct BatchFileProgress: Sendable {
    public let id: UUID
    public let index: Int
    public let completedBytes: UInt64
    public let totalBytes: UInt64
}

public enum BatchFileError: LocalizedError, Equatable {
    case invalid(String), changed, cancelled
    public var errorDescription: String? {
        switch self { case .invalid(let message): return message; case .changed: return "源文件自预览后发生变化，请重新预览。"; case .cancelled: return "已取消" }
    }
}

public enum BatchFileTools {
    public static func preview(files: [URL], action: BatchFileAction, naming: BatchFileNaming = BatchFileNaming(), directory: URL? = nil, shouldCancel: () -> Bool = { false }) throws -> BatchFilePlan {
        guard files.count <= 10_000 else { throw BatchFileError.invalid("每批最多处理 10,000 个文件。") }
        guard (1...12).contains(naming.sequenceWidth) else { throw BatchFileError.invalid("序号宽度应为 1…12。") }
        var targetDirectory: URL?
        if action != .rename {
            guard let directory else { throw BatchFileError.invalid("请先选择目标目录。") }
            targetDirectory = directory.resolvingSymlinksInPath().standardizedFileURL
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: targetDirectory!.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw BatchFileError.invalid("目标目录不存在。") }
        }
        var entries: [BatchFilePlanEntry] = []
        for (index, original) in files.enumerated() {
            if shouldCancel() { throw BatchFileError.cancelled }
            let source = original.standardizedFileURL
            var destination: URL?, snapshot: BatchFileSnapshot?
            var status: BatchFilePreviewStatus = .ready
            do {
                snapshot = try BatchFileSnapshot(url: source)
                let filename = try transformedName(source: source, index: index, naming: naming)
                let parent = targetDirectory ?? source.deletingLastPathComponent().resolvingSymlinksInPath()
                destination = parent.appendingPathComponent(filename)
                if try pathKey(source) == pathKey(destination!) { status = .unchanged }
                else if try itemExists(destination!) { status = .blocked("目标已存在") }
            } catch { status = .blocked(error.localizedDescription) }
            entries.append(BatchFilePlanEntry(id: UUID(), source: source, destination: destination, status: status, snapshot: snapshot))
        }
        let sourceKeys = Set(try files.map(pathKey))
        var targets: [String: [Int]] = [:]
        var sources: [String: [Int]] = [:]
        for index in entries.indices {
            sources[try pathKey(entries[index].source), default: []].append(index)
            guard let target = entries[index].destination else { continue }
            let key = try pathKey(target)
            targets[key, default: []].append(index)
            if entries[index].status != .unchanged, sourceKeys.contains(key) { entries[index].status = .blocked("目标与源文件列表重叠，请分批处理") }
        }
        for indexes in targets.values where indexes.count > 1 { for index in indexes { entries[index].status = .blocked("多个文件生成相同目标名称") } }
        for indexes in sources.values where indexes.count > 1 { for index in indexes { entries[index].status = .blocked("源文件重复") } }
        return BatchFilePlan(action: action, entries: entries)
    }

    public static func execute(_ plan: BatchFilePlan, shouldCancel: () -> Bool = { false },
                               progress: @escaping (BatchFileProgress) -> Void = { _ in },
                               completed: (BatchFileResult) -> Void = { _ in }) throws -> [BatchFileResult] {
        guard plan.blockedCount == 0 else { throw BatchFileError.invalid("预览中存在冲突，请先调整规则或文件列表。") }
        // Revalidate the complete plan before changing any file.
        for entry in plan.entries where entry.status == .ready {
            if shouldCancel() { throw BatchFileError.cancelled }
            guard let snapshot = entry.snapshot, let target = entry.destination else { throw BatchFileError.invalid("预览无效，请重新预览。") }
            try snapshot.verify(entry.source)
            guard try !itemExists(target), try pathKey(entry.source) != pathKey(target) else { throw BatchFileError.invalid("目标已存在或路径未变化，请重新预览。") }
        }
        var results: [BatchFileResult] = []
        for (index, entry) in plan.entries.enumerated() {
            let result: BatchFileResult
            if shouldCancel() { result = outcome(entry, .cancelled, "已取消，文件未处理") }
            else if entry.status == .unchanged { result = outcome(entry, .skipped, "路径未变化，已跳过") }
            else {
                do {
                    guard let snapshot = entry.snapshot, let target = entry.destination else { throw BatchFileError.invalid("预览无效") }
                    try snapshot.verify(entry.source)
                    guard try !itemExists(target) else { throw BatchFileError.invalid("目标已存在，未覆盖") }
                    progress(BatchFileProgress(id: entry.id, index: index, completedBytes: 0, totalBytes: snapshot.size))
                    let report: (UInt64) -> Void = { count in progress(BatchFileProgress(id: entry.id, index: index, completedBytes: count, totalBytes: snapshot.size)) }
                    switch plan.action {
                    case .rename:
                        try exclusiveRename(entry.source, target); report(snapshot.size)
                        result = outcome(entry, .completed, "已重命名")
                    case .copy:
                        try copy(source: entry.source, target: target, snapshot: snapshot, shouldCancel: shouldCancel, progress: report)
                        result = outcome(entry, .completed, "已复制")
                    case .move:
                        do {
                            try exclusiveRename(entry.source, target); report(snapshot.size)
                            result = outcome(entry, .completed, "已移动")
                        } catch let error as POSIXError where error.code == .EXDEV {
                            try copy(source: entry.source, target: target, snapshot: snapshot, shouldCancel: shouldCancel, progress: report)
                            do {
                                if shouldCancel() { throw BatchFileError.cancelled }
                                try snapshot.verify(entry.source)
                                guard entry.source.path.withCString({ Darwin.unlink($0) }) == 0 else { throw posixError() }
                                result = outcome(entry, .completed, "已跨卷移动")
                            } catch { result = outcome(entry, .copiedOnly, "目标已复制；源文件未删除：\(error.localizedDescription)") }
                        }
                    }
                } catch {
                    result = outcome(entry, error as? BatchFileError == .cancelled ? .cancelled : .failed, error.localizedDescription)
                }
            }
            results.append(result); completed(result)
        }
        return results
    }

    public static func manifest(action: BatchFileAction, results: [BatchFileResult]) -> String {
        "action,source,destination,status\n" + results.map {
            [action.rawValue, $0.source.path, $0.destination?.path ?? "", $0.message].map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",")
        }.joined(separator: "\n")
    }

    private static func transformedName(source: URL, index: Int, naming: BatchFileNaming) throws -> String {
        let ext = source.pathExtension
        var stem = naming.baseName.isEmpty ? source.deletingPathExtension().lastPathComponent : naming.baseName
        if !naming.find.isEmpty { stem = stem.replacingOccurrences(of: naming.find, with: naming.replacement) }
        if naming.numbered {
            let (value, overflow) = naming.sequenceStart.addingReportingOverflow(UInt64(index))
            guard !overflow else { throw BatchFileError.invalid("序号超出范围") }
            let number = String(value); stem += naming.separator + String(repeating: "0", count: max(0, naming.sequenceWidth - number.count)) + number
        }
        let name = naming.prefix + stem + naming.suffix + (ext.isEmpty ? "" : "." + ext)
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 255,
              !name.contains("/"), !name.contains(":"), !name.contains("\0") else { throw BatchFileError.invalid("目标文件名无效，不能包含路径分隔符且长度不能超过 255 字节") }
        return name
    }
    private static func pathKey(_ url: URL) throws -> String {
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let sensitive = (try? parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) ?? false
        let path = parent.appendingPathComponent(url.lastPathComponent).path.precomposedStringWithCanonicalMapping
        return sensitive ? path : path.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    private static func itemExists(_ url: URL) throws -> Bool {
        var info = stat()
        if url.path.withCString({ Darwin.lstat($0, &info) }) == 0 { return true }
        if errno == ENOENT { return false }; throw posixError()
    }
    private static func exclusiveRename(_ source: URL, _ target: URL) throws {
        let result = source.path.withCString { src in target.path.withCString { dst in Darwin.renamex_np(src, dst, UInt32(RENAME_EXCL)) } }
        guard result == 0 else { throw posixError() }
    }
    private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    private static func outcome(_ entry: BatchFilePlanEntry, _ status: BatchFileResult.Status, _ message: String) -> BatchFileResult {
        BatchFileResult(id: entry.id, source: entry.source, destination: entry.destination, status: status, message: message)
    }
    private static func copy(source: URL, target: URL, snapshot: BatchFileSnapshot, shouldCancel: () -> Bool, progress: (UInt64) -> Void) throws {
        let sourceFD = source.path.withCString { Darwin.open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK) }
        guard sourceFD >= 0 else { throw posixError() }
        let input = FileHandle(fileDescriptor: sourceFD, closeOnDealloc: true)
        defer { try? input.close() }
        guard try BatchFileSnapshot(descriptor: sourceFD) == snapshot else { throw BatchFileError.changed }
        let temp = target.deletingLastPathComponent().appendingPathComponent(".mcomtool-copy-\(UUID().uuidString).tmp")
        let targetFD = temp.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600) }
        guard targetFD >= 0 else { throw posixError() }
        let output = FileHandle(fileDescriptor: targetFD, closeOnDealloc: true)
        let temporaryIdentity = try BatchFileSnapshot(descriptor: targetFD)
        var committed = false
        defer {
            try? output.close()
            if !committed, let current = try? BatchFileSnapshot(url: temp), current.sameFile(as: temporaryIdentity) { _ = temp.path.withCString { Darwin.unlink($0) } }
        }
        var count: UInt64 = 0
        while true {
            if shouldCancel() { throw BatchFileError.cancelled }
            guard let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty else { break }
            guard UInt64(chunk.count) <= snapshot.size - min(count, snapshot.size) else { throw BatchFileError.changed }
            try output.write(contentsOf: chunk); count += UInt64(chunk.count); progress(count)
        }
        guard count == snapshot.size else { throw BatchFileError.changed }
        if shouldCancel() { throw BatchFileError.cancelled }
        // Preserve permissions, timestamps, ACLs, resource forks and extended attributes.
        guard Darwin.fcopyfile(sourceFD, targetFD, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else { throw posixError() }
        guard Darwin.fsync(targetFD) == 0 else { throw posixError() }
        guard try BatchFileSnapshot(descriptor: sourceFD) == snapshot else { throw BatchFileError.changed }
        try snapshot.verify(source)
        if shouldCancel() { throw BatchFileError.cancelled }
        try exclusiveRename(temp, target); committed = true
    }
}

fileprivate struct BatchFileSnapshot: Equatable, Sendable {
    let device: dev_t, inode: ino_t, size: UInt64
    let modifiedSeconds: Int, modifiedNanoseconds: Int, changedSeconds: Int, changedNanoseconds: Int
    init(url: URL) throws {
        var info = stat()
        guard url.path.withCString({ Darwin.lstat($0, &info) }) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try self.init(info: info)
    }
    init(descriptor: Int32) throws {
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try self.init(info: info)
    }
    private init(info: stat) throws {
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_size >= 0 else { throw BatchFileError.invalid("仅支持普通文件，不处理目录、符号链接或设备文件") }
        device = info.st_dev; inode = info.st_ino; size = UInt64(info.st_size)
        modifiedSeconds = info.st_mtimespec.tv_sec; modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec; changedNanoseconds = info.st_ctimespec.tv_nsec
    }
    func verify(_ url: URL) throws { guard try Self(url: url) == self else { throw BatchFileError.changed } }
    func sameFile(as other: Self) -> Bool { device == other.device && inode == other.inode }
}
