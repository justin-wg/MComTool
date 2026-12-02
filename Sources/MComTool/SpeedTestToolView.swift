import SwiftUI
import Network
import MComCore

@MainActor
final class SpeedTestToolModel: ObservableObject {
    @Published var region: SpeedTestRegion = .automatic
    @Published var totalMiB = 64
    @Published var concurrency = 2
    @Published var selectedNodeID = ""
    @Published var customNodes: [SpeedTestNode] = []
    @Published var customName = ""
    @Published var customDown = ""
    @Published var customUp = ""
    @Published var customPing = ""
    @Published var customDomestic = true
    @Published var customKind: SpeedTestEndpointKind = .bytes
    @Published private(set) var probes: [SpeedTestProbe] = []
    @Published private(set) var busy = false
    @Published private(set) var stage = "等待开始"
    @Published private(set) var progress = 0.0
    @Published private(set) var connection = "正在读取网络连接…"
    @Published private(set) var selectedNode: SpeedTestNode?
    @Published private(set) var download: SpeedTestMeasurement?
    @Published private(set) var upload: SpeedTestMeasurement?
    @Published private(set) var liveBytes: Int64 = 0
    @Published private(set) var confirmedBytes: Int64 = 0
    @Published private(set) var liveSeconds = 0.0
    @Published private(set) var uploading = false
    @Published private(set) var probeBytes: Int64 = 0
    @Published private(set) var payloadBytes: Int64 = 0
    @Published private(set) var uploadNote = ""
    @Published private(set) var finishedAt: Date?
    @Published var error: String?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private let pathMonitor = NWPathMonitor()

    init() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let interfaces = Array(Set(path.availableInterfaces.filter { path.usesInterfaceType($0.type) }.map { interface in
                let kind: String
                switch interface.type { case .wifi: kind = "Wi-Fi"; case .wiredEthernet: kind = "有线"; case .cellular: kind = "蜂窝"; case .loopback: kind = "回环"; default: kind = "其它" }
                return "\(kind) (\(interface.name))"
            })).sorted().joined(separator: "、")
            var description = path.status == .satisfied ? "已连接" : "网络未连接"
            if !interfaces.isEmpty { description += " · \(interfaces)" }
            if path.isExpensive { description += " · 计费网络" }
            if path.isConstrained { description += " · 低数据模式" }
            let value = description
            Task { @MainActor [weak self] in self?.connection = value }
        }
        pathMonitor.start(queue: DispatchQueue(label: "MComTool.SpeedTest.Connection"))
    }

    var selectedProbe: SpeedTestProbe? {
        if let selectedNode { return probes.first { $0.node.id == selectedNode.id } }
        return probes.first { $0.available && (selectedNodeID.isEmpty || $0.node.id == selectedNodeID) }
    }
    var availableProbes: [SpeedTestProbe] { probes.filter(\.available) }
    var report: String {
        guard let selectedNode else { return "" }
        var lines = ["节点：\(selectedNode.name)", "下载接口：\(selectedNode.downloadURL.absoluteString)", "网络：\(connection)"]
        if let probe = selectedProbe {
            if let latency = probe.latencyMilliseconds { lines.append(String(format: "HTTPS 延迟：%.2f ms", latency)) }
            if let jitter = probe.jitterMilliseconds { lines.append(String(format: "延迟抖动：%.2f ms", jitter)) }
            if !probe.remoteAddress.isEmpty { lines.append("连接地址：\(probe.remoteAddress)") }
            if !probe.server.isEmpty { lines.append("节点响应标识：\(probe.server)") }
        }
        if let download, let rate = download.megabitsPerSecond { lines.append(String(format: "下载：%.2f Mbps · %.2f MiB / %.2f s", rate, Double(download.bytes) / 1_048_576, download.seconds)) }
        if let upload, let rate = upload.megabitsPerSecond { lines.append(String(format: "上传：%.2f Mbps · 服务器确认 %.2f MiB / %.2f s", rate, Double(upload.bytes) / 1_048_576, upload.seconds)) }
        if !uploadNote.isEmpty { lines.append(uploadNote) }
        lines.append(String(format: "已统计有效负载：%.2f MiB（含节点探测）", Double(probeBytes + payloadBytes) / 1_048_576))
        lines.append("测速反映本机到该节点的 HTTPS 有效负载吞吐量；不代表 ISP 承诺带宽。")
        if let finishedAt { lines.append("时间：\(finishedAt.formatted(date: .numeric, time: .standard))") }
        return lines.joined(separator: "\n")
    }

    func addNode() {
        do {
            guard customNodes.count < 8 else { throw ToolError.invalid("最多添加 8 个自定义节点") }
            guard let down = URL(string: customDown.trimmingCharacters(in: .whitespacesAndNewlines)), !customDown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolError.invalid("请填写下载测速接口 URL") }
            func optionalURL(_ value: String) throws -> URL? {
                let input = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !input.isEmpty else { return nil }
                guard let url = URL(string: input) else { throw ToolError.invalid("接口 URL 无法解析") }
                return url
            }
            let node = try SpeedTestNode(name: customName, domestic: customDomestic, kind: customKind, downloadURL: down, uploadURL: optionalURL(customUp), latencyURL: optionalURL(customPing))
            customNodes.append(node); probes = []; selectedNodeID = ""; selectedNode = nil
            customName = ""; customDown = ""; customUp = ""; customPing = ""; error = nil
        } catch { self.error = error.localizedDescription }
    }
    func removeNode(_ node: SpeedTestNode) {
        guard !busy else { return }
        customNodes.removeAll { $0.id == node.id }; probes.removeAll { $0.id == node.id }
        if selectedNodeID == node.id { selectedNodeID = "" }
        if selectedNode?.id == node.id { selectedNode = nil }
    }
    func probe() { begin(performTransfer: false) }
    func start() { begin(performTransfer: true) }
    func cancel() { task?.cancel(); if busy { stage = "正在取消…" } }
    func shutdown() { cancel(); pathMonitor.cancel() }

    private func begin(performTransfer: Bool) {
        guard !busy else { return }
        let candidates = SpeedTestTools.candidates(region: region, customNodes: customNodes)
        guard !candidates.isEmpty else { error = "当前分类没有候选节点。国内模式请先添加国内自建测速接口；当前内置公开节点列表不含可核实的中国大陆节点。"; return }
        let token = UUID(); generation = token
        let requestedID = selectedNodeID, limit = totalMiB, parallel = concurrency
        busy = true; error = nil; probes = []; selectedNode = nil; probeBytes = 0
        stage = "DNS 与小请求节点探测"; progress = 0
        download = nil; upload = nil; finishedAt = nil; uploadNote = ""; payloadBytes = 0; liveBytes = 0; confirmedBytes = 0; liveSeconds = 0; uploading = false
        let update: @Sendable (SpeedTestEvent) -> Void = { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.busy else { return }
                self.apply(event)
            }
        }
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let results = try await SpeedTestEngine.probe(nodes: candidates, onEvent: update)
                try Task.checkCancellation()
                probes = results
                let usable = results.filter(\.available)
                guard let best = usable.first else { throw ToolError.invalid("当前网络没有可用的测速节点。请查看探测结果，改选范围或添加当前网络可达的合法自建节点。") }
                let chosen: SpeedTestProbe
                if requestedID.isEmpty { chosen = best }
                else {
                    guard let requested = usable.first(where: { $0.id == requestedID }) else { throw ToolError.invalid("指定节点在当前网络不可用。请选择“自动最优节点”或另一个可用节点。") }
                    chosen = requested
                }
                selectedNode = chosen.node
                if performTransfer {
                    let result = try await SpeedTestEngine.run(node: chosen.node, totalMiB: limit, concurrency: parallel, onEvent: update)
                    try Task.checkCancellation()
                    download = result.download; upload = result.upload; uploadNote = result.uploadNote
                    payloadBytes = result.payloadBytes; finishedAt = result.finishedAt
                    stage = "测速完成"; progress = 1
                } else { stage = "节点探测完成"; progress = 1 }
            } catch is CancellationError { stage = "已取消"; progress = 0 }
            catch { self.error = error.localizedDescription; stage = "未完成"; progress = 0 }
            if generation == token { busy = false; task = nil }
        }
    }
    private func apply(_ event: SpeedTestEvent) {
        switch event {
        case let .probe(probe, completed, total):
            probes.removeAll { $0.id == probe.id }; probes.append(probe)
            progress = Double(completed) / Double(max(1, total))
            stage = "节点探测 \(completed) / \(total)"
        case let .probeTraffic(bytes): probeBytes = max(probeBytes, bytes)
        case let .payloadTraffic(bytes): payloadBytes = max(payloadBytes, bytes)
        case let .phase(name): stage = name; progress = 0; liveBytes = 0; confirmedBytes = 0; liveSeconds = 0; uploading = name == "上传测速"
        case let .transfer(upload, bytes, confirmed, seconds, value):
            uploading = upload; liveBytes = bytes; confirmedBytes = confirmed; liveSeconds = seconds; progress = value
        case let .downloadFinished(measurement): download = measurement
        }
    }
}

struct SpeedTestToolView: View {
    @ObservedObject var model: SpeedTestToolModel
    @State private var showsCustom = false
    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                controls
                if let error = model.error { SystemToolNotice(text: error, isError: true) { model.error = nil } }
                metrics
                if model.busy || model.selectedNode != nil { status }
                nodes
                if showsCustom || model.region == .domestic || model.region == .custom { customConfiguration }
                explanation
            }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    }
    private var controls: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Picker("节点范围", selection: $model.region) { ForEach(SpeedTestRegion.allCases) { Text($0.rawValue).tag($0) } }.frame(maxWidth: .infinity)
                    Picker("目标数据量", selection: $model.totalMiB) { ForEach([32, 64, 96], id: \.self) { Text("\($0) MiB").tag($0) } }.frame(width: 180)
                    Picker("并发", selection: $model.concurrency) { Text("1").tag(1); Text("2").tag(2) }.frame(width: 100)
                }.disabled(model.busy)
                HStack(spacing: 10) {
                    Button(action: model.start) { Label("开始测速", systemImage: "speedometer") }.buttonStyle(.borderedProminent).disabled(model.busy)
                    Button("仅探测节点", action: model.probe).disabled(model.busy)
                    if model.busy { Button("取消", action: model.cancel) }
                    Spacer(minLength: 4)
                    Button { showsCustom.toggle() } label: { Label("自定义节点", systemImage: "server.rack") }.disabled(model.busy)
                }
                Text(model.connection).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text("点击开始后先探测节点，按当前可达性与 HTTPS 延迟选取；每个传输阶段最多 10 秒，达到主传输预算会提前结束。目标数据量不含协议开销，实际流量可能略高。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.onChange(of: model.region) { _ in model.selectedNodeID = "" }
    }
    private var metrics: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 14)], spacing: 14) {
            metric("HTTPS 延迟", value: model.selectedProbe?.latencyMilliseconds.map { String(format: "%.1f", $0) } ?? "—", unit: "ms", icon: "timer", detail: model.selectedProbe?.jitterMilliseconds.map { String(format: "抖动 %.1f ms · 3 次请求", $0) } ?? "请求发送至首字节")
            metric("下载", value: model.download?.megabitsPerSecond.map { String(format: "%.2f", $0) } ?? "—", unit: "Mbps", icon: "arrow.down.circle", detail: model.download.map { String(format: "%.2f MiB · %.2f 秒", Double($0.bytes) / 1_048_576, $0.seconds) } ?? "接收有效负载")
            metric("上传", value: model.upload?.megabitsPerSecond.map { String(format: "%.2f", $0) } ?? "—", unit: "Mbps", icon: "arrow.up.circle", detail: model.upload.map { String(format: "已确认 %.2f MiB", Double($0.bytes) / 1_048_576) } ?? "等待服务器完整确认")
        }
    }
    private func metric(_ title: String, value: String, unit: String, icon: String, detail: String) -> some View {
        WorkspacePanel(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: icon).font(.headline).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 6) { Text(value).font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit(); Text(unit).font(.caption).foregroundStyle(.secondary) }
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private var status: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(model.stage).font(.headline)
                    Spacer()
                    CopyFeedbackButton(text: model.report, title: "复制结果").disabled(model.busy || model.report.isEmpty)
                }
                if model.busy { ProgressView(value: model.progress) }
                if let node = model.selectedNode {
                    Text(node.name).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    Text(node.downloadURL.absoluteString).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    if let probe = model.selectedProbe {
                        if !probe.remoteAddress.isEmpty { Text("连接地址：\(probe.remoteAddress)").font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                        if !probe.server.isEmpty { Text("节点响应标识：\(probe.server)").font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    }
                }
                if model.busy, model.liveSeconds > 0 {
                    let rate = SpeedTestTools.megabitsPerSecond(bytes: model.liveBytes, seconds: model.liveSeconds)
                    Text(String(format: "%@ %.2f MiB · %.1f 秒%@", model.uploading ? "已发送" : "已接收", Double(model.liveBytes) / 1_048_576, model.liveSeconds, rate.map { String(format: " · 当前有效负载 %.2f Mbps", $0) } ?? "")).font(.caption.monospaced())
                    if model.uploading { Text(String(format: "服务器已确认 %.2f MiB；发送进度不代表服务器已接收。", Double(model.confirmedBytes) / 1_048_576)).font(.caption).foregroundStyle(.secondary) }
                }
                if !model.uploadNote.isEmpty { Text(model.uploadNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                Text(String(format: "节点探测有效负载 %.3f MiB · 测速有效负载 %.2f MiB", Double(model.probeBytes) / 1_048_576, Double(model.payloadBytes) / 1_048_576)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private var nodes: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("节点探测", systemImage: "network").font(.headline)
                    Spacer()
                    if !model.availableProbes.isEmpty {
                        Picker("使用", selection: $model.selectedNodeID) {
                            Text("自动最优节点").tag("")
                            ForEach(model.availableProbes) { Text($0.node.name).tag($0.id) }
                        }.frame(maxWidth: 310).disabled(model.busy)
                    }
                }
                if model.probes.isEmpty {
                    Text("尚未发出公网测试请求。点击“仅探测节点”可检查 DNS、HTTPS 可达性及低流量下载接口。").font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(model.probes) { probe in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: probe.available ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(probe.available ? Color.green : .orange)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(probe.node.name).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                                Text(probe.error ?? (probe.remoteAddress.isEmpty ? probe.addresses.joined(separator: "、") : probe.remoteAddress)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                            Spacer(minLength: 8)
                            if let latency = probe.latencyMilliseconds { Text(String(format: "%.1f ms", latency)).font(.caption.monospaced()) }
                        }
                        if probe.id != model.probes.last?.id { Divider() }
                    }
                }
            }
        }
    }
    private var customConfiguration: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 12) {
                Label("自定义测速接口", systemImage: "server.rack").font(.headline)
                HStack {
                    TextField("节点名称", text: $model.customName).textFieldStyle(.roundedBorder)
                    Picker("协议", selection: $model.customKind) { ForEach(SpeedTestEndpointKind.allCases) { Text($0.rawValue).tag($0) } }.frame(width: 200)
                    Toggle("国内", isOn: $model.customDomestic).toggleStyle(.checkbox)
                }
                labeledField("下载 GET", placeholder: "https://your-server/down", text: $model.customDown)
                labeledField("上传 POST", placeholder: "可留空；需完整接收随机二进制请求后返回 2xx", text: $model.customUp)
                if model.customKind == .libreSpeed { labeledField("延迟 GET", placeholder: "empty.php，可留空以使用上传 URL", text: $model.customPing) }
                HStack { Text("bytes 协议使用 ?bytes=N 生成指定字节，?bytes=0 返回空正文；LibreSpeed 使用 ckSize=N（每块 1 MiB）与 empty.php。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true); Spacer(minLength: 8); Button("添加节点", action: model.addNode) }
                Text("请填写自建或公开允许测速的接口；普通网站、CDN 静态文件与任意 POST 接口不能替代测速服务。HTTP 接口未加密，系统可能拒绝不安全连接。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(model.customNodes) { node in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(node.name) · \(node.domestic ? "国内" : "国际")").fixedSize(horizontal: false, vertical: true)
                            Text(node.downloadURL.absoluteString).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        Button { model.removeNode(node) } label: { Image(systemName: "trash") }.help("删除此自定义节点")
                    }
                }
            }.disabled(model.busy)
        }
    }
    private func labeledField(_ title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) { Text(title).font(.caption.weight(.medium)); TextField(placeholder, text: text).textFieldStyle(.roundedBorder) }
    }
    private var explanation: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 8) {
                Text("测量说明").font(.headline)
                Text("结果反映本机到所选节点的 HTTP(S) 应用吞吐量，受到 Wi-Fi、VPN / 代理、服务器容量和路由影响，不代表运营商承诺带宽。延迟为请求到首字节，包含服务器处理；不是 ICMP Ping。短测试达到主传输预算后提前结束，结果可能有抖动。").font(.caption).foregroundStyle(.secondary)
                Text("32 / 64 / 96 MiB 为目标有效负载预算，并非网卡流量硬上限。主下载与上传请求预留 2 MiB；节点探测首块、上传接口响应、取消前缓冲、TLS / HTTP 与重传会产生额外流量。界面统计已接收和已发送的应用数据。没有额外上传测速结果的请求；所选服务会按其隐私政策处理访问记录。国内模式当前需添加可用国内自建节点。").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    Link("Cloudflare 官方接口", destination: URL(string: "https://github.com/cloudflare/speedtest")!)
                    Link("LibreSpeed 官方节点列表", destination: URL(string: "https://librespeed.org/backend-servers/servers.php")!)
                    Link("Cloudflare 使用条款", destination: URL(string: "https://www.cloudflare.com/website-terms/")!)
                }.font(.caption)
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
}
