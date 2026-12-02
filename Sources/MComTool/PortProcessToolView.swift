import SwiftUI
import MComCore

@MainActor
final class PortProcessToolModel: ObservableObject {
    @Published var entries: [NetworkProcessEntry] = []
    @Published var search = ""
    @Published var protocolFilter = "全部"
    @Published var stateFilter = "全部"
    @Published var busy = false
    @Published var hasLoaded = false
    @Published var warnings = ""
    @Published var error: String?
    @Published var refreshedAt: Date?
    var filtered: [NetworkProcessEntry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.filter { row in
            (protocolFilter == "全部" || row.protocolName == protocolFilter) &&
            (stateFilter == "全部" || (stateFilter == "监听" ? row.state == "LISTEN" : !row.remoteAddress.isEmpty)) &&
            (query.isEmpty || [row.command, String(row.pid), row.user, row.localAddress, row.remoteAddress, row.state, row.protocolName].contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }
    var output: String { SystemInspectionTools.networkTSV(filtered) }
    func refresh() {
        guard !busy else { return }; busy = true; error = nil
        Task {
            do {
                let snapshot = try await Task.detached(priority: .userInitiated) { try SystemInspectionTools.networkSnapshot() }.value
                entries = snapshot.entries; warnings = snapshot.warnings; refreshedAt = snapshot.date; hasLoaded = true
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    func save() { do { try FileActions.save(Data(output.utf8), name: "network-processes.tsv") } catch { self.error = error.localizedDescription } }
}

struct PortProcessToolView: View {
    @ObservedObject var model: PortProcessToolModel
    @State private var selection = Set<String>()
    var body: some View {
        BoundedToolWorkspace(padding: 18, minimumWorkspaceHeight: 230) {
            VStack(spacing: 14) {
                WorkspacePanel(padding: 14) {
                    HStack(spacing: 12) {
                        TextField("搜索端口、PID、进程或地址", text: $model.search).textFieldStyle(.roundedBorder).frame(minWidth: 190)
                        Picker("协议", selection: $model.protocolFilter) { ForEach(["全部", "TCP", "UDP"], id: \.self) { Text($0).tag($0) } }.frame(width: 125)
                        Picker("状态", selection: $model.stateFilter) { ForEach(["全部", "监听", "连接"], id: \.self) { Text($0).tag($0) } }.frame(width: 125)
                        if model.busy { ProgressView().controlSize(.small) }
                        Button(action: model.refresh) { Label("刷新", systemImage: "arrow.clockwise") }.buttonStyle(.borderedProminent).disabled(model.busy).keyboardShortcut("r", modifiers: .command)
                    }
                }
                if let error = model.error { SystemToolNotice(text: error, isError: true) { model.error = nil } }
                if !model.warnings.isEmpty { SystemToolNotice(text: model.warnings) }
            }
        } workspace: {
            WorkspacePanel(padding: 0) {
                VStack(spacing: 0) {
                    HStack {
                        Text("网络端口").font(.headline)
                        Text("\(model.filtered.count) / \(model.entries.count) 条").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        CopyFeedbackButton(text: model.entries.isEmpty ? "" : model.output, title: "复制列表")
                        Button(action: model.save) { Image(systemName: "square.and.arrow.up") }.disabled(model.entries.isEmpty).help("导出当前筛选结果为 TSV")
                    }.padding(12)
                    Divider()
                    ZStack {
                        GeometryReader { tableViewport in
                            Table(model.filtered, selection: $selection) {
                                TableColumn("协议", value: \.protocolName).width(min: 42, ideal: 46, max: 55)
                                TableColumn("端口", value: \.localPort).width(min: 45, ideal: 60, max: 75)
                                TableColumn("PID") { Text(String($0.pid)).monospacedDigit() }.width(min: 45, ideal: 65, max: 85)
                                TableColumn("进程", value: \.command).width(min: 80, ideal: 120, max: 200)
                                TableColumn("本机地址", value: \.localAddress).width(min: 100, ideal: 150)
                                TableColumn("远端地址", value: \.remoteAddress).width(min: 100, ideal: 150)
                                TableColumn("状态", value: \.state).width(min: 85, ideal: 105, max: 140)
                            }.contextMenu {
                                Button("复制选中条目") { FileActions.copy(SystemInspectionTools.networkTSV(model.filtered.filter { selection.contains($0.id) })) }.disabled(selection.isEmpty)
                            }
                            .frame(width: tableViewport.size.width, height: tableViewport.size.height)
                        }
                        if model.filtered.isEmpty && !model.busy {
                            VStack(spacing: 10) { Image(systemName: "network").font(.system(size: 30)); Text(model.entries.isEmpty ? "没有可见的 TCP / UDP 端口" : "没有匹配的端口"); Text(model.entries.isEmpty ? "刷新后会显示当前权限可见的监听与连接。" : "调整搜索条件或筛选器。").font(.caption) }.foregroundStyle(.secondary).allowsHitTesting(false)
                        }
                    }.frame(minHeight: 0, maxHeight: .infinity)
                    Divider()
                    HStack { Text("只读快照 · lsof · 无需 sudo"); Spacer(); if let date = model.refreshedAt { Text("刷新于 \(date.formatted(date: .omitted, time: .standard))") } }.font(.caption2).foregroundStyle(.secondary).padding(10)
                }
            }.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        } footer: {
            Text("macOS 权限与系统保护可能隐藏部分其他用户或系统进程；空列表不表示所有端口均空闲。UDP 的本机绑定端口没有 TCP LISTEN 状态，可通过 UDP 筛选查看。").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }.task { if !model.hasLoaded { model.refresh() } }
    }
}
