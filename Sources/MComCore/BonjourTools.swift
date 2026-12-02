import Foundation
import Network
import Darwin
import dnssd

public struct BonjourService: Identifiable, Sendable {
    public var id: String { "\(name)|\(type)|\(domain)" }
    public let name: String
    public let type: String
    public let domain: String
    public var interfaceIndex: UInt32
    public var interfaces: [String]
    public var txt: [String: String]
    public var host = ""
    public var port: UInt16 = 0
    public var addresses: [String] = []
    public var resolving = true
    public var error: String?
    public var report: String {
        "名称       \(name)\n类型       \(type)\n域         \(domain)\n主机       \(host.isEmpty ? "解析中" : host)\n端口       \(port)\n地址       \(addresses.joined(separator: ", "))\n接口       \(interfaces.joined(separator: ", "))\n\nTXT\n" + txt.keys.sorted().map { "\($0)=\(txt[$0] ?? "")" }.joined(separator: "\n") + (error.map { "\n\n\($0)" } ?? "")
    }
}
public enum BonjourTools {
    public static let commonTypes = ["_http._tcp", "_https._tcp", "_mqtt._tcp", "_mqtts._tcp", "_ssh._tcp", "_workstation._tcp", "_ipp._tcp", "_airplay._tcp"]
    public static func validateType(_ input: String) throws -> String {
        var type = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if type.hasSuffix(".") { type.removeLast() }
        guard type.range(of: "^_[a-z0-9-]{1,15}\\._(tcp|udp)$", options: .regularExpression) != nil else { throw ToolError.invalid("服务类型格式为 _http._tcp 或 _example._udp，服务名长度为 1…15") }
        return type
    }
    public static func decodeTXT(_ data: Data) -> [String: String] {
        let bytes = [UInt8](data); var position = 0, output: [String: String] = [:]
        while position < bytes.count {
            let count = Int(bytes[position]); position += 1
            guard count <= bytes.count - position else { break }
            let entry = Data(bytes[position..<(position + count)]); position += count
            guard !entry.isEmpty else { continue }
            let equal = entry.firstIndex(of: 61)
            let key = equal.map { Data(entry[..<$0]) } ?? entry
            guard let name = String(data: key, encoding: .ascii), !name.isEmpty else { continue }
            let value = equal.map { Data(entry[entry.index(after: $0)...]) } ?? Data()
            output[name] = String(data: value, encoding: .utf8) ?? "HEX: \(value.hexString)"
        }
        return output
    }
}

/// NWBrowser discovers services; DNS-SD resolves endpoints without connecting to the service.
public final class BonjourDiscovery: @unchecked Sendable {
    public var onServices: (([BonjourService]) -> Void)?
    public var onStatus: ((String) -> Void)?
    private let queue = DispatchQueue(label: "MComTool.bonjour")
    private var browsers: [NWBrowser] = []
    private var services: [String: BonjourService] = [:]
    private var resolvers: [String: BonjourResolver] = [:]
    private var generation = UUID()
    public init() {}
    public func start(types: [String], domain: String = "local.") throws {
        let valid = try Array(Set(types.map(BonjourTools.validateType))).sorted()
        guard !valid.isEmpty, valid.count <= 16 else { throw ToolError.invalid("请选择 1…16 个服务类型") }
        let domain = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !domain.isEmpty, domain.utf8.count <= 253, !domain.contains(where: { $0.isWhitespace || $0.isNewline }) else { throw ToolError.invalid("请输入有效的 Bonjour 域，例如 local.") }
        queue.async { [self] in
            stopLocked(); let token = generation
            services.removeAll(); publish()
            for type in valid {
                let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: domain), using: .tcp)
                browser.stateUpdateHandler = { [weak self] state in
                    guard let self, self.generation == token else { return }
                    switch state {
                    case .ready: self.onStatus?("正在发现局域网服务")
                    case .waiting(let error): self.onStatus?("等待网络：\(error.localizedDescription)。请检查本地网络访问权限。")
                    case .failed(let error): self.onStatus?("发现失败：\(error.localizedDescription)")
                    default: break
                    }
                }
                browser.browseResultsChangedHandler = { [weak self] results, _ in
                    guard let self, self.generation == token else { return }
                    self.update(results, type: type, token: token)
                }
                browsers.append(browser); browser.start(queue: queue)
            }
            onStatus?("正在搜索 \(valid.count) 种服务；仅发现已发布 Bonjour 的设备。")
        }
    }
    public func stop() { queue.async { [self] in stopLocked(); onStatus?("已停止发现"); publish() } }
    private func stopLocked() {
        generation = UUID(); browsers.forEach { $0.cancel() }; browsers.removeAll()
        resolvers.values.forEach { $0.cancel() }; resolvers.removeAll()
        for id in services.keys { services[id]?.resolving = false }
    }
    private func publish() { onServices?(services.values.sorted { ($0.name, $0.type) < ($1.name, $1.type) }) }
    private func update(_ results: Set<NWBrowser.Result>, type: String, token: UUID) {
        var found: Set<String> = []
        for result in results {
            guard case .service(let name, let serviceType, let domain, let interface) = result.endpoint else { continue }
            var entry = BonjourService(name: name, type: serviceType, domain: domain, interfaceIndex: UInt32(interface?.index ?? result.interfaces.first?.index ?? 0), interfaces: result.interfaces.map(\.name).sorted(), txt: [:])
            if case .bonjour(let txt) = result.metadata { entry.txt = BonjourTools.decodeTXT(txt.data) }
            found.insert(entry.id)
            if var existing = services[entry.id] { existing.interfaces = entry.interfaces; existing.txt = entry.txt; services[entry.id] = existing }
            else if services.count < 512 {
                services[entry.id] = entry
                let id = entry.id
                let resolver = BonjourResolver(service: entry, queue: queue) { [weak self] host, port, addresses, txt, error in
                    guard let self, self.generation == token, var current = self.services[id] else { return }
                    current.host = host; current.port = port; current.addresses = addresses; current.txt = txt.isEmpty ? current.txt : txt
                    current.resolving = false; current.error = error; self.services[id] = current
                    self.resolvers[id] = nil; self.publish()
                }
                resolvers[id] = resolver; resolver.start()
            }
        }
        let stale = services.values.filter { $0.type.trimmingCharacters(in: CharacterSet(charactersIn: ".")) == type && !found.contains($0.id) }.map(\.id)
        for id in stale { resolvers[id]?.cancel(); resolvers[id] = nil; services[id] = nil }
        publish()
    }
    deinit {
        let activeBrowsers = browsers
        let activeResolvers = Array(resolvers.values)
        queue.async {
            activeBrowsers.forEach { $0.cancel() }
            activeResolvers.forEach { $0.cancel() }
        }
    }
}

private final class BonjourResolver {
    let service: BonjourService
    let queue: DispatchQueue
    var callback: ((String, UInt16, [String], [String: String], String?) -> Void)?
    var resolveRef: DNSServiceRef?, addressRef: DNSServiceRef?
    var timeout: DispatchWorkItem?, settle: DispatchWorkItem?
    var host = "", port: UInt16 = 0, addresses: Set<String> = [], txt: [String: String] = [:]
    var addressError: String?
    init(service: BonjourService, queue: DispatchQueue, callback: @escaping (String, UInt16, [String], [String: String], String?) -> Void) { self.service = service; self.queue = queue; self.callback = callback }
    func start() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let error = DNSServiceResolve(&resolveRef, 0, service.interfaceIndex, service.name, service.type, service.domain, { _, _, index, error, _, host, port, txtLength, txt, context in
            guard let context else { return }
            let object = Unmanaged<BonjourResolver>.fromOpaque(context).takeUnretainedValue()
            guard error == kDNSServiceErr_NoError, let host else { object.finishLater("服务解析失败（\(error)）"); return }
            object.host = String(cString: host); object.port = UInt16(bigEndian: port)
            if let txt { object.txt = BonjourTools.decodeTXT(Data(bytes: txt, count: Int(txtLength))) }
            object.resolveAddresses(index: index)
        }, context)
        guard error == kDNSServiceErr_NoError, let resolveRef else { finishLater("服务解析失败（\(error)）"); return }
        let scheduling = DNSServiceSetDispatchQueue(resolveRef, queue)
        guard scheduling == kDNSServiceErr_NoError else { finishLater("无法调度服务解析（\(scheduling)）"); return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.finish(error: self.host.isEmpty ? "服务解析超时" : self.addresses.isEmpty ? self.addressError ?? "主机已解析，但地址查询超时" : nil)
        }
        timeout = work; queue.asyncAfter(deadline: .now() + 8, execute: work)
    }
    private func resolveAddresses(index: UInt32) {
        guard addressRef == nil else { return }
        let error = DNSServiceGetAddrInfo(&addressRef, 0, index, UInt32(kDNSServiceProtocol_IPv4 | kDNSServiceProtocol_IPv6), host, { _, flags, _, error, _, address, _, context in
            guard let context else { return }
            let object = Unmanaged<BonjourResolver>.fromOpaque(context).takeUnretainedValue()
            if error == kDNSServiceErr_NoError, let address {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let length = socklen_t(address.pointee.sa_len)
                if getnameinfo(address, length, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let value = String(cString: buffer)
                    if flags & UInt32(kDNSServiceFlagsAdd) != 0 { object.addresses.insert(value) } else { object.addresses.remove(value) }
                } else { object.addressError = "无法转换解析到的网络地址" }
            } else if error != kDNSServiceErr_NoError {
                object.addressError = "主机已解析，但地址查询失败（\(error)）"
            }
            object.settle?.cancel()
            guard flags & UInt32(kDNSServiceFlagsMoreComing) == 0 else { return }
            let work = DispatchWorkItem { [weak object] in
                guard let object else { return }
                object.finish(error: object.addresses.isEmpty ? object.addressError ?? "主机已解析，但未返回可用地址" : nil)
            }
            object.settle = work; object.queue.asyncAfter(deadline: .now() + 0.35, execute: work)
        }, Unmanaged.passUnretained(self).toOpaque())
        guard error == kDNSServiceErr_NoError, let addressRef else { finishLater("主机已解析，但地址查询失败（\(error)）"); return }
        let scheduling = DNSServiceSetDispatchQueue(addressRef, queue)
        if scheduling != kDNSServiceErr_NoError { finishLater("无法调度地址查询（\(scheduling)）") }
    }
    private func finishLater(_ error: String?) { queue.async { [self] in finish(error: error) } }
    private func finish(error: String?) {
        guard let callback else { return }; self.callback = nil
        cancel(); callback(host, port, addresses.sorted(), txt, error)
    }
    func cancel() {
        callback = nil
        timeout?.cancel(); settle?.cancel(); timeout = nil; settle = nil
        if let resolveRef { DNSServiceRefDeallocate(resolveRef); self.resolveRef = nil }
        if let addressRef { DNSServiceRefDeallocate(addressRef); self.addressRef = nil }
    }
    deinit { cancel() }
}
