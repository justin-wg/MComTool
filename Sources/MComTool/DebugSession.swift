import SwiftUI
import MComCore
import UniformTypeIdentifiers

@MainActor
final class DebugSession: ObservableObject, Identifiable {
    @Published var config: SessionConfiguration
    @Published var password = "" // Never included in profile storage or exports.
    @Published var state: ConnectionState = .idle
    @Published var logs: [TrafficEntry] = []
    @Published var txBytes: UInt64 = 0
    @Published var rxBytes: UInt64 = 0
    @Published var txCount: UInt64 = 0
    @Published var rxCount: UInt64 = 0
    @Published var peers: [String] = []
    @Published var selectedPeer: String = ""
    @Published var subscriptions: [Subscription] = []
    @Published var registers: [RegisterValue] = []
    @Published var autoSending = false
    @Published var error: String?
    @Published var reconnecting = false
    @Published var pendingModbus = false
    @Published var lastResponse = "尚无响应"
    @Published var boundAddress = ""
    nonisolated let id: UUID
    private var engine: Transport?
    private var epoch = UUID(), sequence: UInt64 = 0
    private var logBytes = 0, lastEvent: Date?
    private var repeatTimer: Timer?, reconnectTimer: Timer?, responseTimer: Timer?
    private var reconnectAttempts = 0
    private var decoder = ModbusResponseDecoder()
    private var request: ModbusRequest?, requestFrame: Data?, requestSent: Date?

    init(config: SessionConfiguration) { self.config = config; self.id = config.id }
    func toggleConnection() { if state.isBusy || reconnecting { disconnect() } else { connect() } }
    func connect() {
        disconnect(resetAttempts: false); epoch = UUID(); let token = epoch
        do {
            let transport: Transport
            switch config.kind {
            case .tcp: transport = TCPTransport()
            case .udp: transport = UDPTransport()
            case .serial, .modbus: transport = SerialTransport()
            case .mqtt: transport = MQTTClient()
            }
            engine = transport
            transport.onState = { [weak self] state in guard let self, self.epoch == token else { return }; self.handleState(state) }
            transport.onError = { [weak self] message in guard let self, self.epoch == token else { return }; if self.config.kind == .udp { self.stopAutoSend() }; self.report(message) }
            transport.onReceive = { [weak self] data, peer in guard let self, self.epoch == token else { return }; self.receive(data, peer: peer) }
            transport.onSent = { [weak self] data, peer in guard let self, self.epoch == token else { return }; self.sent(data, peer: peer) }
            switch config.kind {
            case .tcp:
                let tcp = transport as! TCPTransport
                tcp.onPeers = { [weak self] peers in guard let self, self.epoch == token else { return }; self.peers = peers; if !peers.contains(self.selectedPeer) { self.selectedPeer = "" } }
                if config.server { tcp.listen(host: try nonempty(config.localHost, "监听地址"), port: try port(config.localPort)) }
                else { tcp.connect(host: try nonempty(config.host, "远程主机"), port: try port(config.port), tls: config.tls) }
            case .udp:
                let udp = transport as! UDPTransport; udp.onBound = { [weak self] address in guard let self, self.epoch == token else { return }; self.boundAddress = address; self.add(.info, detail: "UDP 绑定 \(address)") }
                udp.open(UDPConfiguration(localHost: try nonempty(config.localHost, "本地地址"), localPort: try port(config.localPort, allowZero: true), broadcast: config.broadcast))
            case .serial, .modbus:
                guard let baud = Int(config.baud), (1...4_000_000).contains(baud) else { throw ToolError.invalid("波特率应为 1…4000000") }
                (transport as! SerialTransport).open(SerialConfiguration(path: try nonempty(config.serialPath, "串口设备"), baud: baud, dataBits: config.dataBits, stopBits: config.stopBits, parity: config.parity, flow: config.flow, dtr: config.dtr, rts: config.rts))
            case .mqtt:
                guard let keepAlive = UInt16(config.keepAlive) else { throw ToolError.invalid("保活秒数为 0…65535，0 表示关闭") }
                let mqtt = transport as! MQTTClient
                mqtt.onEvent = { [weak self] message in guard let self, self.epoch == token else { return }; self.add(.info, detail: message) }
                mqtt.onSubscription = { [weak self] topic, active, qos in
                    guard let self, self.epoch == token else { return }; self.subscriptions.removeAll { $0.topic == topic }
                    if active { self.subscriptions.append(Subscription(topic: topic, qos: qos)) }
                }
                try mqtt.connect(MQTTConfiguration(host: try nonempty(config.host, "Broker 主机"), port: try port(config.port), clientID: config.clientID, username: config.username, password: password, tls: config.tls, keepAlive: keepAlive, willTopic: config.willTopic, willPayload: Data(config.willPayload.utf8), willQoS: config.qos, willRetain: config.willRetain))
            }
        } catch { engine?.close(); engine = nil; state = .failed(error.localizedDescription); report(error.localizedDescription) }
    }
    private func handleState(_ new: ConnectionState) {
        state = new
        switch new {
        case .connected, .listening:
            reconnectAttempts = 0; reconnecting = false; add(.info, detail: "\(config.kind.rawValue) · \(new.title)")
            if let mqtt = engine as? MQTTClient { for subscription in config.subscriptions { do { try mqtt.subscribe(subscription.topic, qos: subscription.qos) } catch { report(error.localizedDescription) } } }
        case .failed(let message):
            stopAutoSend(); cancelRequest(); report(message)
            if config.reconnect && !(config.kind == .tcp && config.server) { scheduleReconnect() }
        default: break
        }
    }
    func disconnect(resetAttempts: Bool = true) {
        epoch = UUID(); stopAutoSend(); reconnectTimer?.invalidate(); reconnectTimer = nil; reconnecting = false; cancelRequest()
        engine?.close(); engine = nil; state = .idle; peers = []; subscriptions = []; boundAddress = ""
        if resetAttempts { reconnectAttempts = 0 }
    }
    private func scheduleReconnect() {
        reconnectAttempts += 1; let delay = min(30.0, pow(2, Double(min(reconnectAttempts - 1, 5)))); reconnecting = true
        add(.info, detail: "\(Int(delay)) 秒后尝试重新连接")
        reconnectTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in Task { @MainActor in self?.connect() } }
    }
    func send() {
        guard state.isActive else { report("请先连接或打开监听"); return }
        do {
            if config.kind == .modbus { try sendModbus(); return }
            var data = try config.sendEncoding.encode(config.sendText, escapes: config.escapes); data.append(config.ending.data(for: config.sendEncoding))
            if config.appendCRC { data = ModbusCRC.append(to: data) }
            guard data.count <= 4 * 1024 * 1024 else { throw ToolError.invalid("单次发送上限为 4 MB") }
            if let mqtt = engine as? MQTTClient { try mqtt.publish(data, topic: config.publishTopic, qos: config.qos, retain: config.retain) }
            else if let udp = engine as? UDPTransport { udp.send(data, host: try nonempty(config.host, "目标主机"), port: try port(config.port)) }
            else { guard !data.isEmpty || config.kind == .udp else { throw ToolError.invalid("发送内容为空") }; engine?.send(data, to: selectedPeer.isEmpty ? nil : selectedPeer) }
        } catch { report(error.localizedDescription); stopAutoSend() }
    }
    func startAutoSend() {
        guard state.isActive else { report("请先连接"); return }
        guard let interval = Double(config.interval), interval.isFinite, interval >= (config.kind == .modbus ? 100 : 20), interval <= 3_600_000 else { report("发送间隔为 \(config.kind == .modbus ? 100 : 20)…3600000 毫秒"); return }
        stopAutoSend(); autoSending = true; send()
        guard autoSending else { return }
        repeatTimer = Timer.scheduledTimer(withTimeInterval: interval / 1000, repeats: true) { [weak self] _ in Task { @MainActor in guard let self, !self.pendingModbus else { return }; self.send() } }
    }
    func stopAutoSend() { repeatTimer?.invalidate(); repeatTimer = nil; autoSending = false }
    private func sendModbus() throws {
        guard !pendingModbus else { throw ToolError.invalid("上一条 Modbus 请求仍在等待响应") }
        guard let unit = UInt8(config.modbusUnit), let address = parseWord(config.modbusAddress), let quantity = UInt16(config.modbusQuantity), let timeout = Double(config.timeout), timeout.isFinite, (50...60000).contains(timeout) else { throw ToolError.invalid("检查从站、地址、数量与超时（50…60000 毫秒）；地址可用 0x 十六进制") }
        let values = try config.modbusValues.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map { word -> UInt16 in guard let value = parseWord(String(word)) else { throw ToolError.invalid("写入值必须为 0…65535，支持 0x 十六进制") }; return value }
        let req = ModbusRequest(unit: unit, function: config.modbusFunction, address: address, quantity: quantity, values: values)
        let frame = try req.frame(); decoder.reset(); request = unit == 0 ? nil : req; requestFrame = unit == 0 ? nil : frame; pendingModbus = unit != 0; requestSent = nil
        engine?.send(frame, to: nil)
        if unit == 0 { add(.info, detail: "广播写入已发送，不等待响应") }
    }
    private func sent(_ data: Data, peer: String) {
        txBytes += UInt64(data.count); txCount += 1; add(.tx, data: data, detail: peer)
        if config.kind == .modbus && requestFrame == data && pendingModbus {
            requestSent = Date(); let timeout = (Double(config.timeout) ?? 1000) / 1000
            responseTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
                Task { @MainActor in guard let self, self.pendingModbus else { return }; self.lastResponse = "响应超时"; self.add(.error, detail: "Modbus 响应超时（\(self.config.timeout) ms）；检查地址、串口参数及接线"); self.cancelRequest() }
            }
        }
    }
    private func receive(_ data: Data, peer: String) {
        rxBytes += UInt64(data.count); rxCount += 1; add(.rx, data: data, detail: peer)
        if config.kind == .udp && !peers.contains(peer) { peers.append(peer); if peers.count > 128 { peers.removeFirst() } }
        if config.kind == .modbus {
            for frame in decoder.feed(data) {
                guard let req = request, frame[0] == req.unit, frame[1] & 0x7f == req.function.rawValue else { add(.info, detail: "忽略不匹配的 Modbus 响应：\(frame.hexString)"); continue }
                do {
                    let values = try req.parseResponse(frame)
                    registers = values.enumerated().map { RegisterValue(address: Int(req.address) + $0.offset, value: $0.element) }
                    let duration = requestSent.map { Date().timeIntervalSince($0) * 1000 } ?? 0
                    lastResponse = String(format: "CRC 正确 · %.1f ms · %d 项", duration, values.count); add(.info, detail: "Modbus \(req.function.title) · \(lastResponse)")
                } catch { lastResponse = error.localizedDescription; report(error.localizedDescription) }
                cancelRequest()
            }
        } else if config.echo && config.kind != .mqtt { engine?.send(data, to: config.kind == .udp || (config.kind == .tcp && config.server) ? peer : nil) }
    }
    func useUDPPeer(_ peer: String) {
        guard config.kind == .udp, let separator = peer.lastIndex(of: ":") else { return }
        var host = String(peer[..<separator]); if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        config.host = host; config.port = String(peer[peer.index(after: separator)...])
    }
    private func cancelRequest() { responseTimer?.invalidate(); responseTimer = nil; pendingModbus = false; request = nil; requestFrame = nil; requestSent = nil; decoder.reset() }
    func subscribe() {
        guard let mqtt = engine as? MQTTClient else { report("请先连接 MQTT"); return }
        do { try mqtt.subscribe(config.subscribeTopic, qos: config.qos); config.subscriptions.removeAll { $0.topic == config.subscribeTopic }; config.subscriptions.append(Subscription(topic: config.subscribeTopic, qos: config.qos)) } catch { report(error.localizedDescription) }
    }
    func unsubscribe(_ topic: String) { do { try (engine as? MQTTClient)?.unsubscribe(topic); config.subscriptions.removeAll { $0.topic == topic } } catch { report(error.localizedDescription) } }
    func disconnectPeer() { (engine as? TCPTransport)?.disconnectPeer(selectedPeer) }
    func setControlLines() { (engine as? SerialTransport)?.setLines(dtr: config.dtr, rts: config.rts) }
    func addCommand(_ name: String) { guard !config.sendText.isEmpty else { return }; config.commands.append(SavedCommand(name: name.isEmpty ? "指令 \(config.commands.count + 1)" : name, text: config.sendText, encoding: config.sendEncoding)) }
    func loadCommand(_ command: SavedCommand) { config.sendText = command.text; config.sendEncoding = command.encoding }
    func importSendFile() { do { if let data = try FileActions.open() { config.sendEncoding = .hex; config.sendText = data.hexString; config.ending = .none } } catch { report(error.localizedDescription) } }
    func clearLog() { logs.removeAll(); logBytes = 0; lastEvent = nil }
    func resetCounters() { txBytes = 0; rxBytes = 0; txCount = 0; rxCount = 0 }
    func add(_ direction: LogDirection, data: Data = Data(), detail: String) {
        sequence += 1; let now = Date()
        logs.append(TrafficEntry(id: sequence, time: now, direction: direction, data: data, detail: detail, delta: lastEvent.map { now.timeIntervalSince($0) } ?? 0)); lastEvent = now; logBytes += data.count
        var remove = 0
        while logs.count - remove > 5000 || logBytes > 32 * 1024 * 1024 { logBytes -= logs[remove].data.count; remove += 1 }
        if remove > 0 { logs.removeFirst(remove) }
    }
    func exportLog() {
        do {
            let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            func csv(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            let text = "timestamp,direction,bytes,peer_or_detail,hex,utf8\n" + logs.map { [iso.string(from: $0.time), $0.direction.rawValue, String($0.data.count), $0.detail, $0.data.hexString, DataEncoding.utf8.decode($0.data)].map(csv).joined(separator: ",") }.joined(separator: "\n")
            try FileActions.save(Data(text.utf8), name: "\(config.kind.rawValue)-\(Date().formatted(.iso8601).replacingOccurrences(of: ":", with: "-" )).csv", type: .commaSeparatedText)
        } catch { report(error.localizedDescription) }
    }
    func report(_ message: String) { error = message; add(.error, detail: message) }
    private func port(_ value: String, allowZero: Bool = false) throws -> UInt16 { guard let port = UInt16(value), port > 0 || allowZero else { throw ToolError.invalid("端口为 \(allowZero ? "0" : "1")…65535") }; return port }
    private func nonempty(_ value: String, _ label: String) throws -> String { let value = value.trimmingCharacters(in: .whitespacesAndNewlines); guard !value.isEmpty else { throw ToolError.invalid("\(label)不能为空") }; return value }
    private func parseWord(_ value: String) -> UInt16? { value.lowercased().hasPrefix("0x") ? UInt16(value.dropFirst(2), radix: 16) : UInt16(value) }
}
