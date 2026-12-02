import SwiftUI
import MComCore

@MainActor
final class BonjourToolModel: ObservableObject {
    @Published var common = true
    @Published var type = "_http._tcp"
    @Published var domain = "local."
    @Published var filter = ""
    @Published var running = false
    @Published var services: [BonjourService] = []
    @Published var selection: String?
    @Published var status = "点击开始，查找局域网中的 Bonjour 服务。"
    @Published var error: String?
    private let discovery = BonjourDiscovery()
    init() {
        discovery.onServices = { [weak self] services in Task { @MainActor in self?.services = services } }
        discovery.onStatus = { [weak self] status in Task { @MainActor in self?.status = status } }
    }
    var selected: BonjourService? { services.first { $0.id == selection } }
    var visible: [BonjourService] { services.filter { filter.isEmpty || ($0.name + $0.type + $0.host + $0.addresses.joined()).localizedCaseInsensitiveContains(filter) } }
    func start() { do { try discovery.start(types: common ? BonjourTools.commonTypes : [type], domain: domain); error = nil; running = true; selection = nil } catch { self.error = error.localizedDescription } }
    func stop() { discovery.stop(); running = false }
    func export() { do { try FileActions.save(Data(services.map(\.report).joined(separator: "\n\n────────────\n\n").utf8), name: "bonjour-services.txt") } catch { self.error = error.localizedDescription } }
}

struct BonjourToolView: View {
    @ObservedObject var model: BonjourToolModel
    @EnvironmentObject private var store: AppStore
    var body: some View {
        BoundedToolWorkspace(minimumWorkspaceHeight: 230) {
            VStack(spacing: 14) {
                WorkspacePanel(padding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 16) {
                            Toggle("常见服务", isOn: $model.common).disabled(model.running)
                            TextField("_http._tcp", text: $model.type).textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced)).disabled(model.running || model.common)
                            TextField("local.", text: $model.domain).textFieldStyle(.roundedBorder).frame(width: 120).disabled(model.running)
                            if model.running { Button("重新发现") { model.start() }.help("首次授予本地网络访问权限后，可重新开始发现。") }
                            Button { model.running ? model.stop() : model.start() } label: { Label(model.running ? "停止" : "开始发现", systemImage: model.running ? "stop.fill" : "antenna.radiowaves.left.and.right") }.buttonStyle(.borderedProminent)
                        }
                        HStack { Text("HTTP / HTTPS、MQTT、SSH、工作站、打印机、AirPlay").font(.caption).foregroundStyle(.secondary); Spacer(); Text("\(model.services.count) 个服务").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    }
                }
                if let error = model.error { Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading) }
            }
        } workspace: {
            HSplitView {
                WorkspacePanel(padding: 0) {
                    VStack(spacing: 0) {
                        HStack { Image(systemName: "magnifyingglass").foregroundStyle(.secondary); TextField("筛选名称、类型或地址", text: $model.filter).textFieldStyle(.plain) }.padding(14)
                        Divider()
                        if model.services.isEmpty {
                            VStack(spacing: 12) { Image(systemName: "network").font(.system(size: 32)).foregroundStyle(.tertiary); Text(model.running ? "等待发现服务…" : "尚未开始发现").foregroundStyle(.secondary); Text("设备需发布 Bonjour 服务，并允许本地网络访问。").font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center); if model.running { Text("首次授权后，可点击“重新发现”刷新。").font(.caption).foregroundStyle(.secondary) } }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            List(selection: $model.selection) {
                                ForEach(model.visible) { service in
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack { Text(service.name).fontWeight(.medium).lineLimit(2); Spacer(); if service.resolving { ProgressView().controlSize(.mini) } }
                                        Text(service.type).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                        if !service.host.isEmpty { Text("\(service.host):\(service.port)").font(.caption.monospaced()).foregroundStyle(.tertiary).lineLimit(1) }
                                    }.padding(.vertical, 6).tag(service.id)
                                }
                            }.listStyle(.plain).frame(minHeight: 0, maxHeight: .infinity)
                        }
                    }
                }.frame(minWidth: 250, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                WorkspacePanel(padding: 0) {
                    VStack(spacing: 0) {
                        HStack { Text("服务详情").font(.headline); Spacer(); CopyFeedbackButton(text: model.selected?.report ?? "", iconOnly: true) }.padding(14)
                        Divider()
                        if let selected = model.selected {
                            CodeEditor(text: .constant(selected.report), editable: false)
                                .frame(minHeight: 0, maxHeight: .infinity)
                            Divider()
                            HStack {
                                Text("建立会话").font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                if selected.type.contains("._udp") { Button("UDP") { create(.udp, selected) } }
                                else {
                                    Button("TCP") { create(.tcp, selected) }
                                    if ["_mqtt._tcp", "_mqtts._tcp"].contains(selected.type.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()) { Button("MQTT") { create(.mqtt, selected) } }
                                }
                            }.padding(14).disabled(selected.host.isEmpty || selected.port == 0)
                        } else {
                            Text("选择左侧服务以查看主机、端口与 TXT 数据。").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }.frame(minWidth: 280, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            }.frame(minHeight: 0, maxHeight: .infinity)
        } footer: {
            HStack { if model.running { ProgressView().controlSize(.mini) }; Text(model.status).font(.caption).foregroundStyle(.secondary).lineLimit(2); Spacer(); Button("导出…", action: model.export).disabled(model.services.isEmpty) }
        }
    }
    private func create(_ kind: ProtocolKind, _ service: BonjourService) {
        let type = service.type.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        store.addBonjourSession(kind: kind, host: service.host, port: service.port, name: service.name, tls: type == "_mqtts._tcp" || type == "_https._tcp")
    }
}
