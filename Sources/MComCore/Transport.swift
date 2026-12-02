import Foundation
import Network
import Darwin

public enum ConnectionState: Equatable {
    case idle, connecting, connected, listening, failed(String)
    public var isActive: Bool { switch self { case .connected, .listening: return true; default: return false } }
    public var isBusy: Bool { isActive || self == .connecting }
    public var title: String {
        switch self { case .idle: return "未连接"; case .connecting: return "连接中"; case .connected: return "已连接"; case .listening: return "监听中"; case .failed: return "连接异常" }
    }
}

/// Public transport operations and callbacks run on the main queue.
public protocol Transport: AnyObject {
    var onState: ((ConnectionState) -> Void)? { get set }
    var onReceive: ((Data, String) -> Void)? { get set }
    var onSent: ((Data, String) -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    func send(_ data: Data, to peer: String?)
    func close()
}

public final class TCPTransport: Transport {
    public var onState: ((ConnectionState) -> Void)?
    public var onReceive: ((Data, String) -> Void)?
    public var onSent: ((Data, String) -> Void)?
    public var onError: ((String) -> Void)?
    public var onPeers: (([String]) -> Void)?
    private var connection: NWConnection?
    private var listener: NWListener?
    private var clients: [String: NWConnection] = [:]
    private var readyClients: Set<String> = []
    private var deadline: DispatchWorkItem?
    private var stopped = true

    public init() {}
    public func connect(host: String, port: UInt16, tls: Bool = false) {
        close(); stopped = false; onState?(.connecting)
        let params = tls ? NWParameters(tls: NWProtocolTLS.Options(), tcp: NWProtocolTCP.Options()) : .tcp
        let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: params)
        connection = conn
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self, let conn, self.connection === conn, !self.stopped else { return }
            switch state {
            case .ready: self.deadline?.cancel(); self.onState?(.connected); self.receive(conn, peer: "\(host):\(port)")
            case .failed(let error): self.fail(error.localizedDescription)
            case .waiting(let error): self.onError?("等待网络：\(error.localizedDescription)")
            case .cancelled: self.fail("连接已关闭")
            default: break
            }
        }
        conn.start(queue: .main)
        let timeout = DispatchWorkItem { [weak self] in guard let self, !self.stopped else { return }; self.fail("连接超时（10 秒）") }
        deadline = timeout; DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
    }

    public func listen(host: String, port: UInt16) {
        close(); stopped = false; onState?(.connecting)
        do {
            let params = NWParameters.tcp; params.allowLocalEndpointReuse = true
            let bindHost: NWEndpoint.Host
            if let address = IPv4Address(host) { bindHost = .ipv4(address) }
            else if let address = IPv6Address(host) { bindHost = .ipv6(address) }
            else { throw ToolError.invalid("监听地址必须是本机 IPv4 / IPv6 地址，例如 0.0.0.0 或 127.0.0.1") }
            params.requiredLocalEndpoint = .hostPort(host: bindHost, port: NWEndpoint.Port(rawValue: port)!)
            // The endpoint already supplies the port; passing on: again conflicts with it.
            let value = try NWListener(using: params)
            listener = value
            value.stateUpdateHandler = { [weak self] state in
                guard let self, !self.stopped else { return }
                switch state { case .ready: self.onState?(.listening); case .failed(let error): self.fail(error.localizedDescription); default: break }
            }
            value.newConnectionHandler = { [weak self] conn in
                guard let self, !self.stopped else { conn.cancel(); return }
                guard self.clients.count < 128 else { conn.cancel(); self.onError?("客户端数量已达到上限 128"); return }
                let peer = "\(conn.endpoint) · \(UUID().uuidString.prefix(4))"
                self.clients[peer] = conn
                conn.stateUpdateHandler = { [weak self, weak conn] state in
                    guard let self, let conn, self.clients[peer] === conn else { return }
                    switch state {
                    case .ready: self.readyClients.insert(peer); self.onPeers?(self.readyClients.sorted()); self.receive(conn, peer: peer)
                    case .failed, .cancelled: self.remove(peer)
                    default: break
                    }
                }
                conn.start(queue: .main)
            }
            value.start(queue: .main)
        } catch { fail(error.localizedDescription) }
    }

    public func send(_ data: Data, to peer: String? = nil) {
        if let connection { write(data, connection, peer: "\(connection.endpoint)"); return }
        let targets = peer == nil ? readyClients.sorted() : [peer!]
        guard !targets.isEmpty else { onError?("尚无已连接的 TCP 客户端"); return }
        for target in targets { if let conn = clients[target], readyClients.contains(target) { write(data, conn, peer: target) } else { onError?("客户端已断开：\(target)") } }
    }
    public func disconnectPeer(_ peer: String) { remove(peer) }
    private func write(_ data: Data, _ conn: NWConnection, peer: String) {
        conn.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, !self.stopped else { return }
            if let error { self.onError?(error.localizedDescription) } else { self.onSent?(data, peer) }
        })
    }
    private func receive(_ conn: NWConnection, peer: String) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak conn] data, _, complete, error in
            guard let self, let conn, !self.stopped else { return }
            if let data, !data.isEmpty { self.onReceive?(data, peer) }
            if let error {
                if self.connection === conn { self.fail(error.localizedDescription) } else { self.onError?("\(peer)：\(error.localizedDescription)"); self.remove(peer) }
            } else if complete {
                if self.connection === conn { self.fail("对端已关闭连接") } else { self.remove(peer) }
            } else { self.receive(conn, peer: peer) }
        }
    }
    private func remove(_ peer: String) { clients.removeValue(forKey: peer)?.cancel(); readyClients.remove(peer); onPeers?(readyClients.sorted()) }
    private func fail(_ message: String) { close(); onState?(.failed(message)) }
    /// Flush a final protocol packet before closing the underlying TCP connection.
    public func close(afterSending data: Data) {
        guard let conn = connection else { close(); return }
        connection = nil; conn.stateUpdateHandler = nil; close()
        conn.send(content: data, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { conn.cancel() }
    }
    public func close() {
        stopped = true; deadline?.cancel(); deadline = nil
        connection?.stateUpdateHandler = nil; connection?.cancel(); connection = nil
        listener?.cancel(); listener = nil
        clients.values.forEach { $0.cancel() }; clients.removeAll(); readyClients.removeAll(); onPeers?([]); onState?(.idle)
    }
    deinit { connection?.cancel(); listener?.cancel(); clients.values.forEach { $0.cancel() } }
}

public struct UDPConfiguration {
    public var localHost: String, localPort: UInt16, remoteHost: String, remotePort: UInt16
    public var broadcast: Bool
    public init(localHost: String, localPort: UInt16, remoteHost: String = "", remotePort: UInt16 = 0, broadcast: Bool = false) {
        self.localHost = localHost; self.localPort = localPort; self.remoteHost = remoteHost; self.remotePort = remotePort; self.broadcast = broadcast
    }
}

/// An unconnected UDP socket receives datagrams from any sender, not just the configured destination.
public final class UDPTransport: Transport {
    public var onState: ((ConnectionState) -> Void)?
    public var onReceive: ((Data, String) -> Void)?
    public var onSent: ((Data, String) -> Void)?
    public var onError: ((String) -> Void)?
    public var onBound: ((String) -> Void)?
    private let queue = DispatchQueue(label: "MComTool.udp")
    private let resolverQueue = DispatchQueue(label: "MComTool.udp.resolve", qos: .userInitiated, attributes: .concurrent)
    private var resolved: [String: (address: Data, expires: Date)] = [:]
    private var awaitingResolution: [String: [Data]] = [:]
    private var awaitingCount = 0
    private var socketToken: UUID?
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var defaultHost = ""
    private var defaultPort: UInt16 = 0
    private var family: Int32 = AF_INET
    private var generation = UUID()
    public init() {}

    public func open(_ config: UDPConfiguration) {
        onState?(.connecting)
        let token = UUID(); generation = token
        queue.async { [weak self] in
            guard let self else { return }; self.stopSocket()
            do {
                let family: Int32 = config.localHost.contains(":") ? AF_INET6 : AF_INET
                let local = try Self.resolve(config.localHost, config.localPort, family: family, numeric: true)
                let sock = Darwin.socket(family, SOCK_DGRAM, IPPROTO_UDP)
                guard sock >= 0 else { throw ToolError.invalid(Self.systemError()) }
                self.fd = sock
                var yes: Int32 = 1
                if config.broadcast { guard setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0 else { throw ToolError.invalid(Self.systemError()) } }
                let result = local.withUnsafeBytes { Darwin.bind(sock, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(local.count)) }
                guard result == 0 else { throw ToolError.invalid(Self.systemError()) }
                _ = fcntl(sock, F_SETFL, O_NONBLOCK)
                self.family = family; self.defaultHost = config.remoteHost; self.defaultPort = config.remotePort; self.socketToken = token
                var actual = sockaddr_storage(); var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
                _ = withUnsafeMutablePointer(to: &actual) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(sock, $0, &length) } }
                let name = Self.endpoint(actual, length)
                let read = DispatchSource.makeReadSource(fileDescriptor: sock, queue: self.queue)
                read.setEventHandler { [weak self] in self?.readDatagrams(token: token) }
                read.setCancelHandler { Darwin.close(sock) }; self.source = read; read.resume()
                self.deliver(token) { $0.onBound?(name); $0.onState?(.listening) }
            } catch { self.stopSocket(); self.deliver(token) { $0.onState?(.failed(error.localizedDescription)) } }
        }
    }
    public func send(_ data: Data, to peer: String? = nil) {
        if let peer {
            guard let separator = peer.lastIndex(of: ":"), let port = UInt16(peer[peer.index(after: separator)...]), port > 0 else { onError?("UDP 对端地址无效"); return }
            var host = String(peer[..<separator])
            if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
            send(data, host: host, port: port)
        } else { enqueue(data, host: nil, port: nil) }
    }
    public func send(_ data: Data, host: String, port: UInt16) {
        enqueue(data, host: host.trimmingCharacters(in: .whitespacesAndNewlines), port: port)
    }
    private func enqueue(_ data: Data, host: String?, port: UInt16?) {
        let token = generation
        queue.async { [weak self] in
            guard let self, self.socketToken == token else { return }
            guard self.fd >= 0 else { self.deliver(token) { $0.onError?("UDP 尚未打开") }; return }
            guard data.count <= 65507 else { self.deliver(token) { $0.onError?("UDP 数据报不能超过 65507 字节") }; return }
            do {
                let host = host ?? self.defaultHost, port = port ?? self.defaultPort
                guard !host.isEmpty, port > 0 else { throw ToolError.invalid("请在发送区填写 UDP 目标主机和端口（1…65535）") }
                let name = host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
                let key = "\(self.family)|\(host)|\(port)"
                if let cached = self.resolved[key], cached.expires > Date() { self.writeDatagram(data, destination: cached.address, name: name, token: token); return }
                // AI_NUMERICHOST never performs DNS; numeric targets remain responsive even during a slow lookup.
                if let numeric = try? Self.resolve(host, port, family: self.family, numeric: true) { self.writeDatagram(data, destination: numeric, name: name, token: token); return }
                guard self.awaitingCount < 128, self.awaitingResolution[key] != nil || self.awaitingResolution.count < 16 else { throw ToolError.invalid("UDP 地址解析等待队列已满，请降低发送频率或使用 IP 地址") }
                self.awaitingCount += 1
                if self.awaitingResolution[key] != nil { self.awaitingResolution[key]!.append(data); return }
                self.awaitingResolution[key] = [data]
                let family = self.family
                self.resolverQueue.async { [weak self] in
                    let result = Result { try Self.resolve(host, port, family: family) }
                    self?.queue.async { [weak self] in
                        guard let self, self.socketToken == token, let packets = self.awaitingResolution.removeValue(forKey: key) else { return }
                        self.awaitingCount -= packets.count
                        switch result {
                        case .success(let address):
                            if self.resolved.count >= 64, let oldest = self.resolved.min(by: { $0.value.expires < $1.value.expires })?.key { self.resolved.removeValue(forKey: oldest) }
                            self.resolved[key] = (address, Date().addingTimeInterval(30))
                            for packet in packets { self.writeDatagram(packet, destination: address, name: name, token: token) }
                        case .failure(let error): self.deliver(token) { $0.onError?(error.localizedDescription) }
                        }
                    }
                }
            } catch { self.deliver(token) { $0.onError?(error.localizedDescription) } }
        }
    }
    private func writeDatagram(_ data: Data, destination: Data, name: String, token: UUID) {
        guard fd >= 0, socketToken == token else { return }
        let written = destination.withUnsafeBytes { address in data.withUnsafeBytes { bytes in
            sendto(fd, bytes.baseAddress, data.count, 0, address.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(destination.count))
        } }
        if written == data.count { deliver(token) { $0.onSent?(data, name) } }
        else { let message = Self.systemError(); deliver(token) { $0.onError?(message) } }
    }
    private func readDatagrams(token: UUID) {
        guard fd >= 0 else { return }
        for _ in 0..<128 {
            var bytes = [UInt8](repeating: 0, count: 65536); var address = sockaddr_storage(); var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let count = withUnsafeMutablePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &bytes, bytes.count, 0, $0, &length) } }
            if count < 0 { if errno != EAGAIN && errno != EWOULDBLOCK { let message = Self.systemError(); deliver(token) { $0.onError?(message) } }; break }
            let data = Data(bytes.prefix(count)); let peer = Self.endpoint(address, length)
            deliver(token) { $0.onReceive?(data, peer) }
        }
    }
    private func deliver(_ token: UUID, _ action: @escaping (UDPTransport) -> Void) {
        DispatchQueue.main.async { [weak self] in guard let self, self.generation == token else { return }; action(self) }
    }
    public func close() { generation = UUID(); queue.async { [weak self] in self?.stopSocket() }; onState?(.idle) }
    private func stopSocket() { if let source { source.cancel(); self.source = nil } else if fd >= 0 { Darwin.close(fd) }; fd = -1; socketToken = nil; awaitingResolution.removeAll(); awaitingCount = 0; resolved.removeAll() }
    deinit { source?.cancel(); if source == nil && fd >= 0 { Darwin.close(fd) } }
    private static func resolve(_ host: String, _ port: UInt16, family: Int32, numeric: Bool = false) throws -> Data {
        var hints = addrinfo(); hints.ai_family = family; hints.ai_socktype = SOCK_DGRAM; hints.ai_protocol = IPPROTO_UDP; if numeric { hints.ai_flags = AI_NUMERICHOST }
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &result)
        guard status == 0, let result else { throw ToolError.invalid("地址解析失败：\(String(cString: gai_strerror(status)))") }
        defer { freeaddrinfo(result) }; return Data(bytes: result.pointee.ai_addr, count: Int(result.pointee.ai_addrlen))
    }
    private static func endpoint(_ value: sockaddr_storage, _ length: socklen_t) -> String {
        var value = value; var host = [CChar](repeating: 0, count: Int(NI_MAXHOST)); var service = [CChar](repeating: 0, count: Int(NI_MAXSERV))
        let status = withUnsafePointer(to: &value) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getnameinfo($0, length, &host, socklen_t(host.count), &service, socklen_t(service.count), NI_NUMERICHOST | NI_NUMERICSERV) } }
        let hostText = String(cString: host)
        return status == 0 ? "\(hostText.contains(":") ? "[\(hostText)]" : hostText):\(String(cString: service))" : "UDP"
    }
    private static func systemError() -> String { String(cString: strerror(errno)) }
}
