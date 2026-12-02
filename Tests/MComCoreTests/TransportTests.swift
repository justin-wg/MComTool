import XCTest
import Darwin
@testable import MComCore

final class TransportTests: XCTestCase {
    private func freePort() throws -> UInt16 {
        let sock = socket(AF_INET, SOCK_STREAM, 0); guard sock >= 0 else { throw ToolError.invalid("测试 socket 创建失败") }; defer { Darwin.close(sock) }
        var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET); address.sin_addr.s_addr = inet_addr("127.0.0.1"); address.sin_port = 0
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(sock, $0, size) } }
        guard bound == 0 else { throw ToolError.invalid("测试端口绑定失败") }
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(sock, $0, &size) } }; return UInt16(bigEndian: address.sin_port)
    }
    func testTCPMultiClientEchoAndLargeBinaryPayload() throws {
        let port = try freePort(); let server = TCPTransport(), a = TCPTransport(), b = TCPTransport()
        let first = expectation(description: "128 KB TCP echo"), second = expectation(description: "second client echo")
        let payload = Data((0..<131072).map { UInt8($0 % 256) }); var received = Data(), receivedB = Data()
        var began = false, maximumPeers = 0
        server.onPeers = { maximumPeers = max(maximumPeers, $0.count) }
        server.onState = { state in if case .failed(let message) = state { XCTFail("TCP listener: \(message)") }; if state == .listening && !began { began = true; a.connect(host: "127.0.0.1", port: port); b.connect(host: "127.0.0.1", port: port) } }
        server.onReceive = { data, peer in server.send(data, to: peer) }
        a.onState = { if case .failed(let message) = $0 { XCTFail("TCP client A: \(message)") }; if $0 == .connected { a.send(payload) } }
        b.onState = { if case .failed(let message) = $0 { XCTFail("TCP client B: \(message)") }; if $0 == .connected { b.send(Data("client-b".utf8)) } }
        a.onReceive = { data, _ in received.append(data); if received.count == payload.count { XCTAssertEqual(received, payload); first.fulfill() } }
        b.onReceive = { data, _ in receivedB.append(data); if receivedB.count == 8 { XCTAssertEqual(receivedB, Data("client-b".utf8)); second.fulfill() } }
        server.listen(host: "127.0.0.1", port: port)
        wait(for: [first, second], timeout: 8)
        XCTAssertEqual(maximumPeers, 2)
        a.close(); b.close(); server.close()
    }
    func testUDPDatagramsIncludingEmptyAndArbitrarySender() throws {
        let aPort = try freePort(), bPort = try freePort(), cPort = try freePort()
        let a = UDPTransport(), b = UDPTransport(), c = UDPTransport()
        let received = expectation(description: "three UDP datagrams"); received.expectedFulfillmentCount = 3
        var kinds = Set<String>(); var ready = Set<String>()
        func start(_ name: String) {
            ready.insert(name); if ready.count == 3 { b.send(Data("from-b".utf8)); b.send(Data()); c.send(Data("from-c".utf8)) }
        }
        a.onState = { if $0 == .listening { start("a") } }; b.onState = { if $0 == .listening { start("b") } }; c.onState = { if $0 == .listening { start("c") } }
        a.onReceive = { data, peer in XCTAssertTrue(peer.hasPrefix("127.0.0.1:")); kinds.insert(String(decoding: data, as: UTF8.self)); received.fulfill() }
        a.open(UDPConfiguration(localHost: "127.0.0.1", localPort: aPort, remoteHost: "127.0.0.1", remotePort: bPort))
        b.open(UDPConfiguration(localHost: "127.0.0.1", localPort: bPort, remoteHost: "127.0.0.1", remotePort: aPort))
        c.open(UDPConfiguration(localHost: "127.0.0.1", localPort: cPort, remoteHost: "127.0.0.1", remotePort: aPort))
        wait(for: [received], timeout: 8); XCTAssertEqual(kinds, ["from-b", "from-c", ""])
        a.close(); b.close(); c.close()
    }
    func testSerialPseudoTerminalFullDuplexAndPartialWrites() throws {
        var master: Int32 = -1, slave: Int32 = -1; var name = [CChar](repeating: 0, count: 1024)
        guard openpty(&master, &slave, &name, nil, nil) == 0 else { throw XCTSkip("当前环境不能创建伪终端") }
        defer { Darwin.close(master); Darwin.close(slave) }
        let path = String(cString: name); _ = fcntl(master, F_SETFL, O_NONBLOCK)
        let serial = SerialTransport(); let rx = expectation(description: "serial receive"), tx = expectation(description: "serial 128KB complete write")
        let payload = Data((0..<131072).map { UInt8($0 % 256) }); var collected = Data()
        let read = DispatchSource.makeReadSource(fileDescriptor: master, queue: .main)
        read.setEventHandler {
            var bytes = [UInt8](repeating: 0, count: 65536)
            while true { let count = Darwin.read(master, &bytes, bytes.count); if count <= 0 { break }; collected.append(contentsOf: bytes.prefix(count)) }
            if collected.count == payload.count { XCTAssertEqual(collected, payload); tx.fulfill(); let incoming = Data([0, 1, 0xff, 65]); _ = incoming.withUnsafeBytes { Darwin.write(master, $0.baseAddress, incoming.count) } }
        }; read.resume()
        serial.onReceive = { data, _ in XCTAssertEqual(data, Data([0, 1, 0xff, 65])); rx.fulfill() }
        serial.onState = { state in if state == .connected { serial.send(payload) }; if case .failed(let message) = state { XCTFail(message) } }
        serial.open(SerialConfiguration(path: path, baud: 9600))
        wait(for: [tx, rx], timeout: 8); serial.close(); read.cancel()
    }
    func testUDPLocalOnlyBindingSendsToMultiplePeersWithoutRebinding() throws {
        let a = UDPTransport(), b = UDPTransport(), c = UDPTransport()
        defer { a.close(); b.close(); c.close() }
        let replies = expectation(description: "responses from two UDP destinations")
        replies.expectedFulfillmentCount = 2
        var endpoints: [String: String] = [:], values = Set<String>(), sources = Set<String>()
        func bound(_ name: String, _ endpoint: String) {
            endpoints[name] = endpoint
            guard endpoints.count == 3 else { return }
            let bPort = UInt16(endpoints["b"]!.split(separator: ":").last!)!
            let cPort = UInt16(endpoints["c"]!.split(separator: ":").last!)!
            a.send(Data("first".utf8), host: "localhost", port: bPort)
            a.send(Data("second".utf8), host: "127.0.0.1", port: cPort)
        }
        a.onBound = { bound("a", $0) }; b.onBound = { bound("b", $0) }; c.onBound = { bound("c", $0) }
        for transport in [a, b, c] { transport.onError = { XCTFail($0) }; transport.onState = { if case .failed(let message) = $0 { XCTFail(message) } } }
        b.onReceive = { data, peer in sources.insert(peer); b.send(data, to: peer) }
        c.onReceive = { data, peer in sources.insert(peer); c.send(data, to: peer) }
        a.onReceive = { data, _ in values.insert(String(decoding: data, as: UTF8.self)); replies.fulfill() }
        a.open(UDPConfiguration(localHost: "127.0.0.1", localPort: 0))
        b.open(UDPConfiguration(localHost: "127.0.0.1", localPort: 0))
        c.open(UDPConfiguration(localHost: "127.0.0.1", localPort: 0))
        wait(for: [replies], timeout: 8)
        XCTAssertEqual(values, ["first", "second"])
        XCTAssertEqual(sources, [endpoints["a"]!])
    }
    func testUDPIPv6PeerReplyIncludingEmptyDatagram() {
        let a = UDPTransport(), b = UDPTransport()
        defer { a.close(); b.close() }
        let reply = expectation(description: "IPv6 reply to actual sender")
        var endpoints: [String: String] = [:]
        func bound(_ name: String, _ address: String) {
            endpoints[name] = address
            if endpoints.count == 2 { a.send(Data(), host: "::1", port: UInt16(endpoints["b"]!.split(separator: ":").last!)!) }
        }
        a.onBound = { bound("a", $0) }; b.onBound = { bound("b", $0) }
        for transport in [a, b] { transport.onError = { XCTFail($0) }; transport.onState = { if case .failed(let message) = $0 { XCTFail(message) } } }
        b.onReceive = { data, peer in XCTAssertEqual(peer, endpoints["a"]); b.send(data, to: peer) }
        a.onReceive = { data, peer in XCTAssertTrue(data.isEmpty); XCTAssertEqual(peer, endpoints["b"]); reply.fulfill() }
        a.open(UDPConfiguration(localHost: "::1", localPort: 0)); b.open(UDPConfiguration(localHost: "::1", localPort: 0))
        wait(for: [reply], timeout: 8)
    }
    func testMQTTQoS1QoS2SubscriptionAndKeepAlive() throws {
        let port = try freePort(), broker = TCPTransport(), client = MQTTClient()
        let outbound = expectation(description: "QoS1 and QoS2 acknowledged"); outbound.expectedFulfillmentCount = 2
        let inbound = expectation(description: "QoS2 delivered exactly once"), heartbeat = expectation(description: "MQTT keepalive")
        var decoder = MQTTDecoder(), began = false, receivedCount = 0
        func packet(_ header: UInt8, _ body: Data, _ peer: String) { broker.send(MQTTPacket(header: header, body: body).wire, to: peer) }
        func ack(_ header: UInt8, _ id: UInt16, _ peer: String) { var body = Data(); body.appendBE(id); packet(header, body, peer) }
        broker.onState = { state in if case .failed(let message) = state { XCTFail("MQTT listener: \(message)") }; if state == .listening && !began { began = true; do { try client.connect(MQTTConfiguration(host: "127.0.0.1", port: port, clientID: "integration", keepAlive: 2)) } catch { XCTFail(error.localizedDescription) } } }
        broker.onReceive = { bytes, peer in
            do { for message in try decoder.feed(bytes) {
                switch message.type {
                case 1: packet(0x20, Data([0, 0]), peer)
                case 8: var body = Data(); body.appendBE(message.body.uint16BE(at: 0)); body.append(2); packet(0x90, body, peer)
                case 3:
                    let topicLength = Int(message.body.uint16BE(at: 0)), id = message.body.uint16BE(at: 2 + Int(message.body.uint16BE(at: 0)))
                    XCTAssertEqual(Data(message.body.dropFirst(topicLength + 4)), Data("outbound".utf8)); ack((message.header >> 1) & 3 == 1 ? 0x40 : 0x50, id, peer)
                case 6:
                    ack(0x70, message.body.uint16BE(at: 0), peer)
                    var body = try MQTTClient.string("test/inbound"); body.appendBE(77); body.append(Data("incoming".utf8))
                    packet(0x34, body, peer); packet(0x3c, body, peer)
                case 5: ack(0x62, 77, peer)
                case 12: packet(0xd0, Data(), peer); heartbeat.fulfill()
                default: break
                }
            } } catch { XCTFail(error.localizedDescription) }
        }
        client.onState = { if $0 == .connected { do { try client.subscribe("test/#", qos: 2) } catch { XCTFail(error.localizedDescription) } } }
        client.onSubscription = { _, active, _ in if active { do { try client.publish(Data("outbound".utf8), topic: "test/out", qos: 1); try client.publish(Data("outbound".utf8), topic: "test/out", qos: 2) } catch { XCTFail(error.localizedDescription) } } }
        client.onEvent = { event in if event.hasPrefix("PUBACK") || event.hasPrefix("PUBCOMP") { outbound.fulfill() } }
        client.onReceive = { bytes, topic in receivedCount += 1; XCTAssertEqual(bytes, Data("incoming".utf8)); XCTAssertTrue(topic.hasPrefix("test/inbound")); inbound.fulfill() }
        client.onError = { XCTFail($0) }
        broker.listen(host: "127.0.0.1", port: port); wait(for: [outbound, inbound, heartbeat], timeout: 8)
        XCTAssertEqual(receivedCount, 1); client.close(); broker.close()
    }
}
