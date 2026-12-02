import Foundation
import Darwin
import Security

public struct SpeedTestProbe: Identifiable, Sendable {
    public var id: String { node.id }
    public let node: SpeedTestNode
    public let latencyMilliseconds: Double?
    public let jitterMilliseconds: Double?
    public let addresses: [String]
    public let remoteAddress: String
    public let server: String
    public let payloadBytes: Int64
    public let error: String?
    public var available: Bool { error == nil && latencyMilliseconds != nil }
}

public struct SpeedTestMeasurement: Sendable {
    public let bytes: Int64
    public let sentBytes: Int64
    public let seconds: Double
    public var megabitsPerSecond: Double? { SpeedTestTools.megabitsPerSecond(bytes: bytes, seconds: seconds) }
}

public struct SpeedTestResult: Sendable {
    public let node: SpeedTestNode
    public let download: SpeedTestMeasurement
    public let upload: SpeedTestMeasurement?
    public let uploadNote: String
    public let payloadBytes: Int64
    public let finishedAt: Date
}

public enum SpeedTestEvent: Sendable {
    case probe(SpeedTestProbe, completed: Int, total: Int)
    case probeTraffic(Int64)
    case payloadTraffic(Int64)
    case phase(String)
    case transfer(upload: Bool, bytes: Int64, confirmedBytes: Int64, seconds: Double, progress: Double)
    case downloadFinished(SpeedTestMeasurement)
}

/// HTTPS application throughput to a selected public or user-managed endpoint.
/// URLSession discards download chunks after counting them. Only completed 2xx
/// upload requests contribute to the final upload rate.
public enum SpeedTestEngine {
    public static func probe(nodes: [SpeedTestNode], onEvent: @escaping @Sendable (SpeedTestEvent) -> Void) async throws -> [SpeedTestProbe] {
        guard !nodes.isEmpty else { throw ToolError.invalid("没有可用的候选节点。国内模式请先添加合法的国内自建测速接口。") }
        let client = SpeedHTTPClient()
        defer { client.close() }
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: SpeedTestProbe.self) { group in
                let limited = Array(nodes.prefix(12))
                var next = 0, probes: [SpeedTestProbe] = []
                for _ in 0..<min(3, limited.count) {
                    let node = limited[next]; next += 1
                    group.addTask { try await probeNode(node, client: client) }
                }
                while let probe = try await group.next() {
                    probes.append(probe)
                    onEvent(.probe(probe, completed: probes.count, total: limited.count))
                    onEvent(.probeTraffic(client.payloadBytes))
                    if next < limited.count {
                        let node = limited[next]; next += 1
                        group.addTask { try await probeNode(node, client: client) }
                    }
                }
                return probes.sorted { ($0.latencyMilliseconds ?? .infinity) < ($1.latencyMilliseconds ?? .infinity) }
            }
        } onCancel: { client.close() }
    }

    public static func run(node: SpeedTestNode, totalMiB: Int = 64, concurrency: Int = 2, onEvent: @escaping @Sendable (SpeedTestEvent) -> Void) async throws -> SpeedTestResult {
        guard [32, 64, 96].contains(totalMiB), (1...2).contains(concurrency) else { throw ToolError.invalid("测速目标数据量需为 32 / 64 / 96 MiB，并发数需为 1 或 2") }
        let client = SpeedHTTPClient { onEvent(.payloadTraffic($0)) }
        defer { client.close() }
        return try await withTaskCancellationHandler {
            // The main transfer payload is bounded below the target. Probe chunks,
            // server response bodies, protocol overhead and retransmits add traffic;
            // this is a target payload budget, not a wire-byte hard limit.
            let uploadBudget = node.uploadURL == nil ? 0 : totalMiB / 4 * 1_024 * 1_024
            let downloadBudget = (totalMiB - 2) * 1_024 * 1_024 - uploadBudget
            onEvent(.phase("下载测速"))
            let download = try await measure(node: node, upload: false, budget: downloadBudget, concurrency: concurrency, client: client, onEvent: onEvent)
            guard download.bytes > 0 else { throw ToolError.invalid("未收到有效下载数据，无法计算下载速度") }
            onEvent(.downloadFinished(download))
            try Task.checkCancellation()
            guard let uploadURL = node.uploadURL else {
                return SpeedTestResult(node: node, download: download, upload: nil, uploadNote: "节点未配置上传接口，仅测下载", payloadBytes: client.payloadBytes, finishedAt: Date())
            }
            onEvent(.phase("确认上传接口"))
            do {
                let validation = try await client.request(url: uploadURL, upload: randomData(count: 1_024), expectedDownloadBytes: nil, binary: false, responseLimit: 64 * 1_024, seconds: 5)
                guard validation.complete, validation.uploadedBytes == 1_024 else { throw ToolError.invalid("上传接口未完整接收并确认小包") }
            } catch is CancellationError { throw CancellationError() }
            catch {
                return SpeedTestResult(node: node, download: download, upload: nil, uploadNote: "上传不可用：\(error.localizedDescription)", payloadBytes: client.payloadBytes, finishedAt: Date())
            }
            onEvent(.phase("上传测速"))
            do {
                let upload = try await measure(node: node, upload: true, budget: uploadBudget - 1_024, concurrency: concurrency, client: client, onEvent: onEvent)
                let note = upload.bytes > 0 ? (upload.sentBytes > upload.bytes ? "部分数据未获服务器确认，未计入上传速度" : "仅计入服务器完整确认的上传请求") : "服务器未完整确认任何测速请求，无法计算上传速度"
                return SpeedTestResult(node: node, download: download, upload: upload.bytes > 0 ? upload : nil, uploadNote: note, payloadBytes: client.payloadBytes, finishedAt: Date())
            } catch is CancellationError { throw CancellationError() }
            catch {
                return SpeedTestResult(node: node, download: download, upload: nil, uploadNote: "上传失败：\(error.localizedDescription)", payloadBytes: client.payloadBytes, finishedAt: Date())
            }
        } onCancel: { client.close() }
    }

    private static func probeNode(_ node: SpeedTestNode, client: SpeedHTTPClient) async throws -> SpeedTestProbe {
        var addresses: [String] = [], payload: Int64 = 0, remote = "", server = ""
        do {
            // DNS has its own bounded asynchronous gate. URLSession can still use
            // the system proxy if direct name resolution is unavailable.
            do { addresses = try await SpeedDNSLookup.resolve(node.downloadURL.host ?? "") }
            catch is CancellationError { throw CancellationError() }
            catch { addresses = [] }
            var latencies: [Double] = []
            for _ in 0..<3 {
                try Task.checkCancellation()
                let outcome = try await client.request(url: node.latencyRequestURL(), upload: nil, expectedDownloadBytes: 0, binary: false, responseLimit: 4_096, seconds: 4)
                payload += outcome.receivedBytes
                guard outcome.complete else { throw ToolError.invalid("延迟接口未完整返回") }
                latencies.append(outcome.latencyMilliseconds)
                remote = outcome.remoteAddress; server = outcome.server
            }
            // Validate that the download endpoint serves binary data. LibreSpeed
            // has a minimum 1 MiB response; stop after its first 4 KiB chunk.
            let bytes = node.kind == .libreSpeed ? 1_024 * 1_024 : 1_024
            let outcome = try await client.request(url: node.downloadRequestURL(bytes: bytes), upload: nil, expectedDownloadBytes: node.kind == .libreSpeed ? nil : bytes, binary: true, responseLimit: node.kind == .libreSpeed ? 4_096 : bytes, seconds: 4, stopAtResponseLimit: node.kind == .libreSpeed)
            payload += outcome.receivedBytes
            guard outcome.receivedBytes > 0 else { throw ToolError.invalid("下载接口未返回有效数据") }
            if !outcome.remoteAddress.isEmpty { remote = outcome.remoteAddress }
            if !outcome.server.isEmpty { server = outcome.server }
            return SpeedTestProbe(node: node, latencyMilliseconds: SpeedTestTools.median(latencies), jitterMilliseconds: SpeedTestTools.jitter(latencies), addresses: addresses, remoteAddress: remote, server: server, payloadBytes: payload, error: nil)
        } catch is CancellationError { throw CancellationError() }
        catch {
            return SpeedTestProbe(node: node, latencyMilliseconds: nil, jitterMilliseconds: nil, addresses: addresses, remoteAddress: remote, server: server, payloadBytes: payload, error: error.localizedDescription)
        }
    }

    private static func measure(node: SpeedTestNode, upload: Bool, budget: Int, concurrency: Int, client: SpeedHTTPClient, onEvent: @escaping @Sendable (SpeedTestEvent) -> Void) async throws -> SpeedTestMeasurement {
        let counter = SpeedStageCounter(upload: upload, budget: budget, onEvent: onEvent)
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        let block = upload ? 1_024 * 1_024 : 4 * 1_024 * 1_024
        let uploadData = upload ? try randomData(count: block) : nil
        var remaining = budget
        while remaining > 0, ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            var sizes: [Int] = []
            for _ in 0..<concurrency where remaining > 0 {
                let size = min(block, remaining); sizes.append(size); remaining -= size
            }
            try await withThrowingTaskGroup(of: SpeedTransferOutcome.self) { group in
                for size in sizes {
                    let data = uploadData.map { size == $0.count ? $0 : Data($0.prefix(size)) }
                    let url: URL
                    if upload { url = node.uploadURL! } else { url = try node.downloadRequestURL(bytes: size) }
                    let seconds = max(0.01, deadline - ProcessInfo.processInfo.systemUptime)
                    group.addTask {
                        try await client.request(url: url, upload: data, expectedDownloadBytes: upload ? nil : size, binary: !upload, responseLimit: upload ? 64 * 1_024 : size, seconds: seconds) { received, sent in counter.add(received: received, sent: sent) }
                    }
                }
                while let outcome = try await group.next() {
                    if upload, outcome.complete { counter.confirm(outcome.uploadedBytes) }
                }
            }
        }
        try Task.checkCancellation()
        return counter.measurement()
    }

    private static func randomData(count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw ToolError.invalid("无法生成上传测速数据") }
        return data
    }
}

private final class SpeedStageCounter: @unchecked Sendable {
    private let lock = NSLock()
    private let start = ProcessInfo.processInfo.systemUptime
    private let upload: Bool
    private let budget: Int
    private let onEvent: @Sendable (SpeedTestEvent) -> Void
    private var received: Int64 = 0, sent: Int64 = 0, confirmed: Int64 = 0
    private var lastEvent: Double = 0
    init(upload: Bool, budget: Int, onEvent: @escaping @Sendable (SpeedTestEvent) -> Void) { self.upload = upload; self.budget = budget; self.onEvent = onEvent }
    func add(received: Int64, sent: Int64) {
        lock.lock(); self.received += received; self.sent += sent
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let bytes = upload ? self.sent : self.received, confirmed = confirmed
        let emit = elapsed - lastEvent >= 0.2
        if emit { lastEvent = elapsed }
        lock.unlock()
        if emit { onEvent(.transfer(upload: upload, bytes: bytes, confirmedBytes: confirmed, seconds: elapsed, progress: min(1, max(Double(bytes) / Double(budget), elapsed / 10)))) }
    }
    func confirm(_ bytes: Int64) { lock.lock(); confirmed += bytes; lock.unlock() }
    func measurement() -> SpeedTestMeasurement {
        lock.lock(); defer { lock.unlock() }
        return SpeedTestMeasurement(bytes: upload ? confirmed : received, sentBytes: upload ? sent : 0, seconds: max(0.001, ProcessInfo.processInfo.systemUptime - start))
    }
}

private struct SpeedTransferOutcome: Sendable {
    let receivedBytes: Int64, uploadedBytes: Int64
    let complete: Bool
    let latencyMilliseconds: Double
    let remoteAddress: String, server: String
}

private final class SpeedHTTPClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var operations: [Int: SpeedTransferOperation] = [:]
    private var closed = false
    private var countedPayload: Int64 = 0
    private var lastTrafficEvent = 0.0
    private let onTraffic: @Sendable (Int64) -> Void
    private var session: URLSession!
    var payloadBytes: Int64 { lock.lock(); defer { lock.unlock() }; return countedPayload }
    private func count(received: Int64, sent: Int64) {
        lock.lock(); countedPayload += received + sent
        let bytes = countedPayload, now = ProcessInfo.processInfo.systemUptime
        let emit = now - lastTrafficEvent >= 0.2
        if emit { lastTrafficEvent = now }
        lock.unlock()
        if emit { onTraffic(bytes) }
    }
    init(onTraffic: @escaping @Sendable (Int64) -> Void = { _ in }) {
        self.onTraffic = onTraffic
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil; configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.timeoutIntervalForRequest = 10; configuration.timeoutIntervalForResource = 12
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }
    func request(url: URL, upload: Data?, expectedDownloadBytes: Int?, binary: Bool, responseLimit: Int, seconds: Double, stopAtResponseLimit: Bool = false, progress: @escaping @Sendable (Int64, Int64) -> Void = { _, _ in }) async throws -> SpeedTransferOutcome {
        let operation = SpeedTransferOperation(uploadCount: upload?.count, expectedDownloadBytes: expectedDownloadBytes, binary: binary, responseLimit: responseLimit, stopAtLimit: stopAtResponseLimit) { [weak self] received, sent in
            self?.count(received: received, sent: sent); progress(received, sent)
        }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                operation.install(continuation)
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: max(1, seconds))
                request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                request.setValue("MComTool-SpeedTest", forHTTPHeaderField: "User-Agent")
                request.httpMethod = upload == nil ? "GET" : "POST"
                if upload != nil { request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type") }
                lock.lock()
                guard !closed else { lock.unlock(); operation.cancel(); return }
                let task: URLSessionTask
                if let upload { task = session.uploadTask(with: request, from: upload) }
                else { task = session.dataTask(with: request) }
                operations[task.taskIdentifier] = operation
                lock.unlock()
                operation.start(task: task, seconds: seconds)
            }
        } onCancel: { operation.cancel() }
    }
    func close() {
        lock.lock(); guard !closed else { lock.unlock(); return }; closed = true
        let active = Array(operations.values); operations.removeAll(); let session = session; lock.unlock()
        active.forEach { $0.cancel() }; session?.invalidateAndCancel()
    }
    private func operation(_ task: URLSessionTask) -> SpeedTransferOperation? { lock.lock(); defer { lock.unlock() }; return operations[task.taskIdentifier] }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        completionHandler(operation(dataTask)?.receive(response) == true ? .allow : .cancel)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { operation(dataTask)?.receive(data) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) { operation(task)?.sent(totalBytesSent) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) { operation(task)?.metrics(metrics) }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); let operation = operations.removeValue(forKey: task.taskIdentifier); lock.unlock()
        operation?.complete(error)
    }
}

private final class SpeedTransferOperation: @unchecked Sendable {
    private let lock = NSLock()
    private let uploadCount: Int?, expectedDownloadBytes: Int?, binary: Bool, responseLimit: Int, stopAtLimit: Bool
    private let progress: @Sendable (Int64, Int64) -> Void
    private let started = ProcessInfo.processInfo.systemUptime
    private var response: HTTPURLResponse?
    private var received: Int64 = 0, uploaded: Int64 = 0
    private var latency: Double = 0, remote = "", server = ""
    private var continuation: CheckedContinuation<SpeedTransferOutcome, Error>?
    private var result: Result<SpeedTransferOutcome, Error>?
    private var task: URLSessionTask?, timeout: DispatchWorkItem?
    init(uploadCount: Int?, expectedDownloadBytes: Int?, binary: Bool, responseLimit: Int, stopAtLimit: Bool, progress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.uploadCount = uploadCount; self.expectedDownloadBytes = expectedDownloadBytes; self.binary = binary; self.responseLimit = responseLimit; self.stopAtLimit = stopAtLimit; self.progress = progress
    }
    func install(_ continuation: CheckedContinuation<SpeedTransferOutcome, Error>) {
        lock.lock(); if let result { lock.unlock(); continuation.resume(with: result) }
        else { self.continuation = continuation; lock.unlock() }
    }
    func start(task: URLSessionTask, seconds: Double) {
        let timeout = DispatchWorkItem { [weak self] in self?.finishForLimit() }
        lock.lock(); guard result == nil else { lock.unlock(); task.cancel(); return }
        self.task = task; self.timeout = timeout; lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: timeout)
        task.resume()
    }
    func receive(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            finish(.failure(ToolError.invalid("测速接口返回 HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"))); return false
        }
        let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity"
        let mime = http.mimeType?.lowercased() ?? ""
        guard !binary || (encoding == "identity" && !mime.contains("text/") && !mime.contains("json") && !mime.contains("html")) else {
            finish(.failure(ToolError.invalid("下载接口返回了压缩内容或文本页面，不能作为有效测速数据"))); return false
        }
        lock.lock(); guard result == nil else { lock.unlock(); return false }
        self.response = http; latency = (ProcessInfo.processInfo.systemUptime - started) * 1_000
        server = http.value(forHTTPHeaderField: "CF-Ray") ?? ""; lock.unlock(); return true
    }
    func receive(_ data: Data) {
        lock.lock(); guard result == nil else { lock.unlock(); return }
        received += Int64(data.count); let exceeded = received >= responseLimit && stopAtLimit
        let invalid = received > responseLimit && !stopAtLimit; lock.unlock()
        progress(Int64(data.count), 0)
        if exceeded { finishForLimit() }
        else if invalid { finish(.failure(ToolError.invalid("测速接口响应超过约定大小，已停止请求"))) }
    }
    func sent(_ total: Int64) {
        lock.lock(); guard result == nil else { lock.unlock(); return }
        let delta = max(0, total - uploaded); uploaded = max(uploaded, total); lock.unlock(); progress(0, delta)
    }
    func metrics(_ metrics: URLSessionTaskMetrics) {
        guard let transaction = metrics.transactionMetrics.last else { return }
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        remote = transaction.remoteAddress ?? ""
        if let start = transaction.requestStartDate, let first = transaction.responseStartDate { latency = max(0, first.timeIntervalSince(start) * 1_000) }
        lock.unlock()
        // countOfRequestBodyBytesSent includes protocol framing; it must not be
        // treated as application bytes or used to fake a full upload confirmation.
    }
    func complete(_ error: Error?) {
        lock.lock(); let complete = error == nil && response != nil
        let validLength = expectedDownloadBytes.map { received == Int64($0) } ?? true
        let validUpload = uploadCount.map { uploaded == Int64($0) } ?? true
        let outcome = snapshot(complete: complete && validLength && validUpload); lock.unlock()
        if let error { finish(.failure(error)) }
        else if !validLength { finish(.failure(ToolError.invalid("下载接口返回的数据大小与 bytes / ckSize 约定不符"))) }
        else if !validUpload { finish(.failure(ToolError.invalid("上传接口提前响应，未确认完整请求"))) }
        else { finish(.success(outcome)) }
    }
    private func snapshot(complete: Bool) -> SpeedTransferOutcome {
        SpeedTransferOutcome(receivedBytes: received, uploadedBytes: uploaded, complete: complete, latencyMilliseconds: latency, remoteAddress: remote, server: server)
    }
    private func finishForLimit() {
        lock.lock()
        let outcome = snapshot(complete: false), allowed = uploadCount != nil || (response != nil && received > 0 && binary)
        lock.unlock()
        if allowed { finish(.success(outcome)) }
        else { finish(.failure(ToolError.invalid("节点请求超时或未返回有效数据"))) }
    }
    func cancel() { finish(.failure(CancellationError())) }
    private func finish(_ result: Result<SpeedTransferOutcome, Error>) {
        lock.lock(); guard self.result == nil else { lock.unlock(); return }; self.result = result
        let continuation = continuation, task = task, timeout = timeout
        self.continuation = nil; self.task = nil; self.timeout = nil; lock.unlock()
        timeout?.cancel(); task?.cancel(); continuation?.resume(with: result)
    }
}

private enum SpeedDNSLookup {
    static func resolve(_ host: String) async throws -> [String] {
        let gate = SpeedDNSGate()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                gate.install(continuation)
                DispatchQueue.global(qos: .userInitiated).async {
                    var hints = addrinfo(); hints.ai_family = AF_UNSPEC; hints.ai_socktype = SOCK_STREAM
                    var result: UnsafeMutablePointer<addrinfo>?
                    let code = getaddrinfo(host, nil, &hints, &result)
                    guard code == 0, let first = result else { gate.finish(.failure(ToolError.invalid("DNS 解析失败"))); return }
                    defer { freeaddrinfo(first) }
                    var addresses: [String] = [], cursor: UnsafeMutablePointer<addrinfo>? = first
                    while let current = cursor, addresses.count < 8 {
                        var value = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(current.pointee.ai_addr, current.pointee.ai_addrlen, &value, socklen_t(value.count), nil, 0, NI_NUMERICHOST) == 0 {
                            let text = String(cString: value); if !addresses.contains(text) { addresses.append(text) }
                        }
                        cursor = current.pointee.ai_next
                    }
                    gate.finish(.success(addresses))
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 3) { gate.finish(.failure(ToolError.invalid("DNS 解析超时"))) }
            }
        } onCancel: { gate.finish(.failure(CancellationError())) }
    }
}

private final class SpeedDNSGate: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<[String], Error>?
    private var continuation: CheckedContinuation<[String], Error>?
    func install(_ continuation: CheckedContinuation<[String], Error>) {
        lock.lock(); if let result { lock.unlock(); continuation.resume(with: result) }
        else { self.continuation = continuation; lock.unlock() }
    }
    func finish(_ result: Result<[String], Error>) {
        lock.lock(); guard self.result == nil else { lock.unlock(); return }; self.result = result
        let continuation = continuation; self.continuation = nil; lock.unlock(); continuation?.resume(with: result)
    }
}
