import XCTest
import Network
@testable import MComCore

/// All traffic stays on loopback. No public speed-test service is contacted.
final class SpeedTestEngineTests: XCTestCase {
    func testProbeAndRunMeasureReceivedBytesAndAcknowledgedUploads() async throws {
        let server = try LoopbackSpeedServer()
        let base = try await server.start()
        defer { server.stop() }
        let node = try SpeedTestNode(name: "Loopback", downloadURL: base.appendingPathComponent("down"), uploadURL: base.appendingPathComponent("up"))
        let probes = try await SpeedTestEngine.probe(nodes: [node]) { _ in }
        XCTAssertEqual(probes.count, 1)
        XCTAssertTrue(probes[0].available)
        XCTAssertNotNil(probes[0].latencyMilliseconds)
        XCTAssertEqual(probes[0].payloadBytes, 1_024)
        let result = try await SpeedTestEngine.run(node: node, totalMiB: 32, concurrency: 2) { _ in }
        let upload = try XCTUnwrap(result.upload)
        XCTAssertEqual(result.download.bytes, 22 * 1_024 * 1_024)
        XCTAssertEqual(upload.bytes, 8 * 1_024 * 1_024 - 1_024)
        XCTAssertEqual(upload.sentBytes, upload.bytes)
        XCTAssertEqual(server.receivedPostBytes, 8 * 1_024 * 1_024)
        XCTAssertEqual(result.payloadBytes, 30 * 1_024 * 1_024)
        XCTAssertGreaterThan(try XCTUnwrap(result.download.megabitsPerSecond), 0)
        XCTAssertGreaterThan(try XCTUnwrap(upload.megabitsPerSecond), 0)
    }

    func testHTMLAndIncorrectSizedDownloadAreUnavailable() async throws {
        let server = try LoopbackSpeedServer()
        let base = try await server.start()
        defer { server.stop() }
        let nodes = try ["html", "short"].map { path in
            try SpeedTestNode(name: path, downloadURL: base.appendingPathComponent(path), latencyURL: base.appendingPathComponent("down"))
        }
        let probes = try await SpeedTestEngine.probe(nodes: nodes) { _ in }
        XCTAssertEqual(probes.count, 2)
        XCTAssertTrue(probes.allSatisfy { !$0.available })
        XCTAssertTrue(try XCTUnwrap(probes.first { $0.node.name == "html" }?.error).contains("文本"))
        XCTAssertTrue(try XCTUnwrap(probes.first { $0.node.name == "short" }?.error).contains("大小"))
    }

    func testRejectedPOSTDoesNotProduceAnUploadMeasurement() async throws {
        let server = try LoopbackSpeedServer()
        let base = try await server.start()
        defer { server.stop() }
        let node = try SpeedTestNode(name: "Reject upload", downloadURL: base.appendingPathComponent("down"), uploadURL: base.appendingPathComponent("reject-up"))
        let result = try await SpeedTestEngine.run(node: node, totalMiB: 32) { _ in }
        XCTAssertGreaterThan(result.download.bytes, 0)
        XCTAssertNil(result.upload)
        XCTAssertTrue(result.uploadNote.contains("405"))
        XCTAssertEqual(server.receivedPostBytes, 1_024)
    }

    func testCancelPendingProbeReturnsPromptly() async throws {
        let server = try LoopbackSpeedServer()
        let base = try await server.start()
        defer { server.stop() }
        let received = expectation(description: "Server received slow latency request")
        server.onSlowRequest = { received.fulfill() }
        let node = try SpeedTestNode(name: "Slow probe", downloadURL: base.appendingPathComponent("down"), latencyURL: base.appendingPathComponent("slow"))
        let task = Task { try await SpeedTestEngine.probe(nodes: [node]) { _ in } }
        await fulfillment(of: [received], timeout: 3)
        let started = ProcessInfo.processInfo.systemUptime
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected CancellationError") }
        catch is CancellationError { }
        catch { XCTFail("Unexpected cancellation error: \(error)") }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 1.5)
    }

    func testCancelWhileServerHasNotConfirmedUpload() async throws {
        let server = try LoopbackSpeedServer()
        let base = try await server.start()
        defer { server.stop() }
        let received = expectation(description: "Server received upload validation body")
        server.onSlowRequest = { received.fulfill() }
        let node = try SpeedTestNode(name: "Slow upload", downloadURL: base.appendingPathComponent("down"), uploadURL: base.appendingPathComponent("slow-up"))
        let task = Task { try await SpeedTestEngine.run(node: node, totalMiB: 32) { _ in } }
        await fulfillment(of: [received], timeout: 5)
        let started = ProcessInfo.processInfo.systemUptime
        task.cancel()
        do { _ = try await task.value; XCTFail("Unconfirmed upload must not finish successfully") }
        catch is CancellationError { }
        catch { XCTFail("Unexpected cancellation error: \(error)") }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 1.5)
        XCTAssertEqual(server.receivedPostBytes, 1_024)
    }
}

private final class LoopbackSpeedServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "MComTool.Tests.SpeedHTTP")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var postBytes: Int64 = 0
    private var slowCallback: (@Sendable () -> Void)?
    var onSlowRequest: (@Sendable () -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return slowCallback }
        set { lock.lock(); slowCallback = newValue; lock.unlock() }
    }
    var receivedPostBytes: Int64 { lock.lock(); defer { lock.unlock() }; return postBytes }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }
    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let gate = ListenerStartGate(continuation)
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let port = listener.port, let url = URL(string: "http://127.0.0.1:\(port.rawValue)") { gate.finish(.success(url)) }
                    else { gate.finish(.failure(ToolError.invalid("Loopback listener has no port"))) }
                case .failed(let error): gate.finish(.failure(error))
                case .cancelled: gate.finish(.failure(CancellationError()))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                lock.lock(); connections.append(connection); lock.unlock()
                connection.start(queue: queue)
                receive(connection, buffer: Data())
            }
            listener.start(queue: queue)
        }
    }
    func stop() {
        listener.cancel()
        lock.lock(); let connections = connections; self.connections.removeAll(); slowCallback = nil; lock.unlock()
        connections.forEach { $0.cancel() }
    }
    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1_024) { [weak self] data, _, complete, error in
            guard let self else { connection.cancel(); return }
            var bytes = buffer
            if let data { bytes.append(data) }
            if let boundary = bytes.range(of: Data("\r\n\r\n".utf8)), let headers = String(data: bytes[..<boundary.lowerBound], encoding: .utf8) {
                let lines = headers.components(separatedBy: "\r\n")
                let length = lines.first { $0.lowercased().hasPrefix("content-length:") }.flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
                guard length <= 2 * 1_024 * 1_024 else { connection.cancel(); return }
                if bytes.count >= boundary.upperBound + length {
                    respond(connection, requestLine: lines.first ?? "", bodyBytes: length)
                    return
                }
            }
            if complete || error != nil { connection.cancel() }
            else if bytes.count <= 2 * 1_024 * 1_024 + 16_384 { receive(connection, buffer: bytes) }
            else { connection.cancel() }
        }
    }
    private func respond(_ connection: NWConnection, requestLine: String, bodyBytes: Int) {
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2, let components = URLComponents(string: "http://localhost\(parts[1])") else { connection.cancel(); return }
        let path = components.path, post = parts[0] == "POST"
        if post { lock.lock(); postBytes += Int64(bodyBytes); lock.unlock() }
        let requested = components.queryItems?.first { $0.name == "bytes" }.flatMap(\.value).flatMap(Int.init) ?? 0
        guard (0...8 * 1_024 * 1_024).contains(requested) else { connection.cancel(); return }
        if path == "/slow" || path == "/slow-up" {
            lock.lock(); let callback = slowCallback; slowCallback = nil; lock.unlock()
            callback?()
            queue.asyncAfter(deadline: .now() + 15) { [weak connection] in
                guard let connection else { return }
                self.send(connection, status: 200, body: Data(), mime: "application/octet-stream")
            }
        } else if path == "/reject-up" {
            send(connection, status: 405, body: Data(), mime: "application/octet-stream")
        } else if path == "/html" {
            send(connection, status: 200, body: Data("<html>not a speed endpoint</html>".utf8), mime: "text/html")
        } else if path == "/short" {
            send(connection, status: 200, body: Data(repeating: 0x5A, count: max(0, requested - 1)), mime: "application/octet-stream")
        } else {
            send(connection, status: 200, body: Data(repeating: 0x5A, count: post ? 0 : requested), mime: "application/octet-stream")
        }
    }
    private func send(_ connection: NWConnection, status: Int, body: Data, mime: String) {
        var response = Data("HTTP/1.1 \(status) Test\r\nContent-Type: \(mime)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}

private final class ListenerStartGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    init(_ continuation: CheckedContinuation<URL, Error>) { self.continuation = continuation }
    func finish(_ result: Result<URL, Error>) {
        lock.lock(); let continuation = continuation; self.continuation = nil; lock.unlock(); continuation?.resume(with: result)
    }
}
