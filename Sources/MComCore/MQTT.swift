import Foundation

public struct MQTTPacket: Equatable {
    public let header: UInt8, body: Data
    public var type: UInt8 { header >> 4 }
    public init(header: UInt8, body: Data) { self.header = header; self.body = body }
    public var wire: Data {
        var result = Data([header]); var length = body.count
        repeat { var byte = UInt8(length % 128); length /= 128; if length > 0 { byte |= 0x80 }; result.append(byte) } while length > 0
        result.append(body); return result
    }
}

public struct MQTTDecoder {
    private var buffer = Data()
    public init() {}
    public mutating func feed(_ data: Data) throws -> [MQTTPacket] {
        buffer.append(data); var result: [MQTTPacket] = []
        guard buffer.count <= 16 * 1024 * 1024 + 5 else { throw ToolError.invalid("MQTT 接收缓冲超过 16 MB") }
        while buffer.count >= 2 {
            var length = 0, multiplier = 1, cursor = 1; var done = false
            while cursor < buffer.count && cursor <= 4 {
                let byte = buffer[cursor]; length += Int(byte & 127) * multiplier; cursor += 1
                if byte & 128 == 0 { done = true; break }; multiplier *= 128
            }
            if !done { if cursor > 4 { throw ToolError.invalid("MQTT Remaining Length 格式错误") }; break }
            guard length <= 16 * 1024 * 1024 else { throw ToolError.invalid("MQTT 单包超过 16 MB 上限") }
            guard buffer.count >= cursor + length else { break }
            let header = buffer[0], type = header >> 4
            guard (1...14).contains(type), type == 3 ? ((header >> 1) & 3) != 3 : (header & 15) == ([6, 8, 10].contains(type) ? 2 : 0) else { throw ToolError.invalid("MQTT 控制包标志错误") }
            result.append(MQTTPacket(header: header, body: Data(buffer[cursor..<(cursor + length)])))
            buffer = Data(buffer.dropFirst(cursor + length))
        }
        return result
    }
}

public struct MQTTConfiguration {
    public var host: String, port: UInt16, clientID: String, username: String, password: String
    public var tls: Bool, keepAlive: UInt16, willTopic: String, willPayload: Data, willQoS: UInt8, willRetain: Bool
    public init(host: String, port: UInt16 = 1883, clientID: String, username: String = "", password: String = "", tls: Bool = false, keepAlive: UInt16 = 60, willTopic: String = "", willPayload: Data = Data(), willQoS: UInt8 = 0, willRetain: Bool = false) {
        self.host = host; self.port = port; self.clientID = clientID; self.username = username; self.password = password
        self.tls = tls; self.keepAlive = keepAlive; self.willTopic = willTopic; self.willPayload = willPayload; self.willQoS = willQoS; self.willRetain = willRetain
    }
    public func connectPacket() throws -> MQTTPacket {
        guard !clientID.isEmpty, willQoS <= 2 else { throw ToolError.invalid("MQTT Client ID 不能为空，QoS 为 0、1 或 2") }
        if !password.isEmpty && username.isEmpty { throw ToolError.invalid("使用密码时请填写用户名") }
        var flags: UInt8 = 2 // A fresh, clean session; reconnect restores UI subscriptions.
        if !username.isEmpty { flags |= 0x80 }; if !password.isEmpty { flags |= 0x40 }
        if !willTopic.isEmpty { try MQTTClient.validateTopic(willTopic, filter: false); flags |= 4 | (willQoS << 3) | (willRetain ? 32 : 0) }
        var body = Data([0, 4, 77, 81, 84, 84, 4, flags]); body.appendBE(keepAlive); body.append(try MQTTClient.string(clientID))
        if !willTopic.isEmpty { body.append(try MQTTClient.string(willTopic)); guard willPayload.count <= 65535 else { throw ToolError.invalid("遗嘱消息过长") }; body.appendBE(UInt16(willPayload.count)); body.append(willPayload) }
        if !username.isEmpty { body.append(try MQTTClient.string(username)) }; if !password.isEmpty { body.append(try MQTTClient.string(password)) }
        return MQTTPacket(header: 0x10, body: body)
    }
}

public final class MQTTClient: Transport {
    public var onState: ((ConnectionState) -> Void)?
    public var onReceive: ((Data, String) -> Void)?
    public var onSent: ((Data, String) -> Void)?
    public var onError: ((String) -> Void)?
    public var onEvent: ((String) -> Void)?
    public var onSubscription: ((String, Bool, UInt8) -> Void)?
    public var isConnected = false
    private let tcp = TCPTransport()
    private var decoder = MQTTDecoder()
    private var sequence: UInt16 = 0
    private var pending: [UInt16: (type: UInt8, topic: String, qos: UInt8)] = [:]
    private var incomingQoS2: [UInt16: (Data, String)] = [:]
    private var outbound: [Data: [(Data, String)]] = [:]
    private var timer: Timer?
    private var connackDeadline: Date?
    private var pingDeadline: Date?
    private var lastSent = Date()
    private var keepAlive: UInt16 = 60
    private var stopped = true
    public init() {}

    public func connect(_ config: MQTTConfiguration) throws {
        let packet = try config.connectPacket(); close(); stopped = false; keepAlive = config.keepAlive
        tcp.onState = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .connected: self.connackDeadline = Date().addingTimeInterval(10); self.write(packet)
            case .failed(let message): self.fail(message)
            case .connecting: self.onState?(.connecting)
            default: break
            }
        }
        tcp.onReceive = { [weak self] data, _ in
            guard let self, !self.stopped else { return }
            do { for packet in try self.decoder.feed(data) { try self.handle(packet) } } catch { self.fail(error.localizedDescription) }
        }
        tcp.onError = { [weak self] message in self?.onError?(message) }
        tcp.onSent = { [weak self] wire, _ in
            guard let self, !self.stopped else { return }
            if var queue = self.outbound[wire], !queue.isEmpty {
                let message = queue.removeFirst(); self.outbound[wire] = queue.isEmpty ? nil : queue; self.onSent?(message.0, message.1)
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        tcp.connect(host: config.host, port: config.port, tls: config.tls)
    }
    public func publish(_ data: Data, topic: String, qos: UInt8 = 0, retain: Bool = false) throws {
        guard isConnected else { throw ToolError.invalid("MQTT 尚未完成连接") }; try Self.validateTopic(topic, filter: false)
        guard qos <= 2, data.count <= 16 * 1024 * 1024 - 65540 else { throw ToolError.invalid("MQTT QoS 或消息长度不正确") }
        var body = try Self.string(topic)
        if qos > 0 { let id = try nextID(); body.appendBE(id); pending[id] = (qos == 1 ? 4 : 5, topic, qos) }
        body.append(data); let packet = MQTTPacket(header: 0x30 | qos << 1 | (retain ? 1 : 0), body: body)
        outbound[packet.wire, default: []].append((data, "\(topic) · QoS \(qos)\(retain ? " · retained" : "")")); write(packet)
    }
    public func subscribe(_ topic: String, qos: UInt8 = 0) throws {
        guard isConnected, qos <= 2 else { throw ToolError.invalid("MQTT 未连接或 QoS 不正确") }; try Self.validateTopic(topic, filter: true)
        let id = try nextID(); var body = Data(); body.appendBE(id); body.append(try Self.string(topic)); body.append(qos)
        pending[id] = (9, topic, qos); write(MQTTPacket(header: 0x82, body: body))
    }
    public func unsubscribe(_ topic: String) throws {
        guard isConnected else { throw ToolError.invalid("MQTT 未连接") }; try Self.validateTopic(topic, filter: true)
        let id = try nextID(); var body = Data(); body.appendBE(id); body.append(try Self.string(topic)); pending[id] = (11, topic, 0); write(MQTTPacket(header: 0xa2, body: body))
    }
    public func send(_ data: Data, to peer: String?) { do { try publish(data, topic: peer ?? "") } catch { onError?(error.localizedDescription) } }
    private func nextID() throws -> UInt16 {
        for _ in 0..<65535 { sequence = sequence == 65535 ? 1 : sequence + 1; if pending[sequence] == nil { return sequence } }
        throw ToolError.invalid("MQTT 未确认消息过多，请等待 ACK")
    }
    private func write(_ packet: MQTTPacket) { lastSent = Date(); tcp.send(packet.wire) }
    private func ack(_ header: UInt8, _ id: UInt16) { var body = Data(); body.appendBE(id); write(MQTTPacket(header: header, body: body)) }
    private func handle(_ packet: MQTTPacket) throws {
        let body = packet.body
        if !isConnected && packet.type != 2 { throw ToolError.invalid("CONNACK 之前收到非预期消息") }
        switch packet.type {
        case 2:
            guard !isConnected, body.count == 2, body[0] == 0 else { throw ToolError.invalid("MQTT CONNACK 格式错误") }
            guard body[1] == 0 else { throw ToolError.invalid("Broker 拒绝连接：\([1: "协议版本错误", 2: "Client ID 被拒绝", 3: "服务不可用", 4: "用户名或密码错误", 5: "未授权"][Int(body[1])] ?? "未知状态")") }
            connackDeadline = nil; isConnected = true; onEvent?("CONNACK · MQTT 3.1.1 会话建立"); onState?(.connected)
        case 3:
            guard body.count >= 2 else { throw ToolError.invalid("MQTT PUBLISH 缺少主题") }
            let length = Int(body.uint16BE(at: 0)); let qos = (packet.header >> 1) & 3
            guard length > 0, body.count >= 2 + length + (qos > 0 ? 2 : 0), let topic = String(data: body[2..<(2 + length)], encoding: .utf8) else { throw ToolError.invalid("MQTT PUBLISH 长度错误") }
            try Self.validateTopic(topic, filter: false)
            let id: UInt16 = qos > 0 ? body.uint16BE(at: 2 + length) : 0
            guard qos == 0 || id != 0 else { throw ToolError.invalid("MQTT Packet ID 不能为 0") }
            let payload = Data(body.dropFirst(2 + length + (qos > 0 ? 2 : 0)))
            let detail = "\(topic) · QoS \(qos)\(packet.header & 1 == 1 ? " · retained" : "")"
            if qos == 2 {
                guard incomingQoS2.count < 4096 || incomingQoS2[id] != nil else { throw ToolError.invalid("MQTT QoS 2 未完成消息过多") }
                if incomingQoS2[id] == nil { incomingQoS2[id] = (payload, detail) }; ack(0x50, id)
            } else { onReceive?(payload, detail); if qos == 1 { ack(0x40, id) } }
        case 4, 5, 7, 9, 11:
            guard body.count >= 2 else { throw ToolError.invalid("MQTT ACK 长度错误") }; let id = body.uint16BE(at: 0)
            guard let request = pending[id], request.type == packet.type else { onEvent?("忽略非预期 ACK #\(id)"); return }
            if packet.type == 9 {
                guard body.count == 3, [0, 1, 2, 128].contains(body[2]) else { throw ToolError.invalid("SUBACK 格式错误") }
                onSubscription?(request.topic, body[2] != 128, body[2]); if body[2] == 128 { onError?("Broker 拒绝订阅：\(request.topic)") }
            } else { guard body.count == 2 else { throw ToolError.invalid("MQTT ACK 长度错误") } }
            if packet.type == 5 { pending[id] = (7, request.topic, request.qos); ack(0x62, id) }
            else { pending[id] = nil; if packet.type == 11 { onSubscription?(request.topic, false, 0) } }
            onEvent?("\([4: "PUBACK", 5: "PUBREC", 7: "PUBCOMP", 9: "SUBACK", 11: "UNSUBACK"][Int(packet.type)] ?? "ACK") #\(id) · \(request.topic)")
        case 6:
            guard body.count == 2, body.uint16BE(at: 0) > 0 else { throw ToolError.invalid("PUBREL 格式错误") }; let id = body.uint16BE(at: 0)
            if let message = incomingQoS2.removeValue(forKey: id) { onReceive?(message.0, message.1) }; ack(0x70, id)
        case 13: guard body.isEmpty else { throw ToolError.invalid("PINGRESP 格式错误") }; pingDeadline = nil
        default: throw ToolError.invalid("Broker 发来非预期 MQTT 包 \(packet.type)")
        }
    }
    private func tick() {
        let now = Date()
        if let deadline = connackDeadline, now > deadline { fail("MQTT CONNACK 超时"); return }
        if let deadline = pingDeadline, now > deadline { fail("MQTT 心跳超时"); return }
        if isConnected && keepAlive > 0 && pingDeadline == nil && now.timeIntervalSince(lastSent) >= Double(keepAlive) / 2 {
            write(MQTTPacket(header: 0xc0, body: Data())); pingDeadline = now.addingTimeInterval(Double(keepAlive))
        }
    }
    public func close() {
        let graceful = isConnected
        stopped = true; isConnected = false; timer?.invalidate(); timer = nil
        if graceful { tcp.close(afterSending: MQTTPacket(header: 0xe0, body: Data()).wire) } else { tcp.close() }; decoder = MQTTDecoder()
        pending.removeAll(); incomingQoS2.removeAll(); outbound.removeAll(); connackDeadline = nil; pingDeadline = nil; onState?(.idle)
    }
    private func fail(_ message: String) { close(); onState?(.failed(message)) }
    public static func string(_ value: String) throws -> Data {
        let bytes = Data(value.utf8); guard bytes.count <= 65535, !value.unicodeScalars.contains(where: { $0.value == 0 || (0xd800...0xdfff).contains($0.value) }) else { throw ToolError.invalid("MQTT 字符串包含非法字符或超过 65535 字节") }
        var result = Data(); result.appendBE(UInt16(bytes.count)); result.append(bytes); return result
    }
    public static func validateTopic(_ topic: String, filter: Bool) throws {
        guard !topic.isEmpty else { throw ToolError.invalid("MQTT 主题不能为空") }; _ = try string(topic)
        if !filter { guard !topic.contains("#"), !topic.contains("+") else { throw ToolError.invalid("发布主题不能含有通配符") } }
        else {
            let levels = topic.components(separatedBy: "/")
            for (index, level) in levels.enumerated() {
                guard (!level.contains("+") || level == "+"), (!level.contains("#") || (level == "#" && index == levels.count - 1)) else { throw ToolError.invalid("通配符 + 必须独占一级，# 必须是最后一级") }
            }
        }
    }
    deinit { timer?.invalidate() }
}
