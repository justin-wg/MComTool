import SwiftUI
import MComCore

struct SessionView: View {
    @ObservedObject var session: DebugSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var parametersExpanded = true
    @State private var advanced = false
    @State private var inspector = false

    private var motion: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.18) }
    private var locked: Bool { session.state.isBusy || session.reconnecting }

    var body: some View {
        BoundedToolWorkspace(padding: 0, spacing: 0, minimumWorkspaceHeight: inspector ? 480 : 360) {
            VStack(spacing: 0) {
                sessionHeader
                connectionPanel.padding(.horizontal, 18).padding(.bottom, 14)
                Divider()
            }
        } workspace: {
            HSplitView {
                VSplitView {
                    TrafficView(session: session, inspector: $inspector).frame(minHeight: inspector ? 260 : 160, maxHeight: .infinity)
                    ScrollView {
                        if session.config.kind == .modbus {
                            ModbusComposer(session: session)
                        } else {
                            SendComposer(session: session)
                        }
                    }
                    .frame(minHeight: 180, idealHeight: session.config.kind == .modbus ? 310 : 255, maxHeight: 440)
                    .background(Color(nsColor: .controlBackgroundColor))
                }
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                if session.config.kind == .mqtt {
                    MQTTPanel(session: session).frame(minWidth: 220, idealWidth: 245, maxWidth: 310, maxHeight: .infinity)
                }
            }
        } footer: {
            VStack(spacing: 0) {
                Divider()
                statusBar
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle(session.config.displayName)
        .alert("操作提示", isPresented: Binding(get: { session.error != nil }, set: { if !$0 { session.error = nil } })) {
            Button("好") { session.error = nil }
        } message: { Text(session.error ?? "") }
    }

    private var sessionHeader: some View {
        HStack(spacing: 12) {
            Image(systemName: session.config.kind.icon)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(session.config.kind.color)
                .frame(width: 42, height: 42)
                .background(session.config.kind.color.opacity(0.09), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 4) {
                TextField("会话名称", text: $session.config.name)
                    .textFieldStyle(.plain).font(.system(size: 21, weight: .semibold))
                Text(session.config.kind.description).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                Circle().fill(session.state.isActive ? Color.green : session.state == .connecting ? .orange : .secondary)
                    .frame(width: 7, height: 7)
                Text(session.reconnecting ? "等待重连" : session.state.title).font(.caption.weight(.medium))
            }
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background(Color.secondary.opacity(0.08), in: Capsule())
            .animation(motion, value: session.state.title)
            .animation(motion, value: session.reconnecting)
            Button(action: session.toggleConnection) {
                Label(locked ? "断开" : "连接", systemImage: locked ? "stop.fill" : "bolt.fill")
                    .frame(minWidth: 56)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .tint(locked ? .secondary : .accentColor)
        }.padding(.horizontal, 20).padding(.vertical, 16)
    }

    private var connectionPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(motion) { parametersExpanded.toggle() }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(parametersExpanded ? 90 : 0))
                        Text("连接配置").font(.subheadline.weight(.semibold))
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(parametersExpanded ? "收起连接配置" : "展开连接配置")
                if !parametersExpanded {
                    Text(configurationSummary).font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if session.config.kind != .serial && session.config.kind != .modbus {
                    Button { advanced.toggle() } label: {
                        Label("更多选项", systemImage: "slider.horizontal.3").font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .popover(isPresented: $advanced, arrowEdge: .bottom) { advancedOptions }
                }
            }
            if parametersExpanded {
                if session.config.kind == .serial || session.config.kind == .modbus {
                    SerialSettings(session: session)
                } else {
                    networkSettings
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary.opacity(0.14)))
        .animation(motion, value: parametersExpanded)
    }

    private var networkSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            SessionParameterGrid(minimumWidth: 150) {
                if session.config.kind == .tcp {
                    field("连接模式") {
                        Picker("连接模式", selection: $session.config.server) {
                            Text("客户端").tag(false); Text("服务端").tag(true)
                        }.labelsHidden()
                    }
                }
                if session.config.kind == .tcp && session.config.server {
                    labeledField("监听地址", value: $session.config.localHost)
                    labeledField("监听端口", value: $session.config.localPort)
                } else if session.config.kind != .udp {
                    labeledField(session.config.kind == .mqtt ? "Broker 主机" : "目标主机", value: $session.config.host)
                    labeledField("目标端口", value: $session.config.port)
                }
                if session.config.kind == .udp {
                    labeledField("本地地址", value: $session.config.localHost)
                    labeledField("本地端口", value: $session.config.localPort)
                } else if !session.config.server {
                    field("传输安全") { Toggle("启用 TLS", isOn: $session.config.tls).frame(height: 22, alignment: .leading) }
                }
            }.disabled(locked)
            if session.config.kind == .tcp && session.config.server {
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { peerControls; Toggle("自动回显", isOn: $session.config.echo) }
                    VStack(alignment: .leading, spacing: 8) { peerControls; Toggle("自动回显", isOn: $session.config.echo) }
                }.font(.caption)
            }
            if session.config.kind == .udp && !session.boundAddress.isEmpty {
                Label("已绑定 \(session.boundAddress)", systemImage: "network")
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
    }

    private var peerControls: some View {
        HStack(spacing: 10) {
            Picker("发送目标", selection: $session.selectedPeer) {
                Text("全部客户端（\(session.peers.count)）").tag("")
                ForEach(session.peers, id: \.self) { Text($0).tag($0) }
            }.frame(maxWidth: .infinity)
            Button("断开此客户端", action: session.disconnectPeer).disabled(session.selectedPeer.isEmpty)
        }
    }

    private var advancedOptions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("\(session.config.kind.rawValue) 连接选项").font(.headline)
                    Spacer()
                    Button { advanced = false } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                }
                if session.config.kind == .mqtt {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("身份与认证").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 12) {
                            labeledField("Client ID", value: $session.config.clientID)
                            labeledField("保活时间 / 秒", value: $session.config.keepAlive)
                            labeledField("用户名", value: $session.config.username)
                            field("密码（仅本次运行）") { SecureField("可选", text: $session.password).textFieldStyle(.roundedBorder) }
                        }
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        Text("遗嘱消息").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        labeledField("遗嘱主题（可选）", value: $session.config.willTopic)
                        labeledField("遗嘱内容 / UTF-8", value: $session.config.willPayload)
                        Toggle("保留遗嘱消息", isOn: $session.config.willRetain)
                    }
                    Divider()
                }
                Toggle("断线自动重连", isOn: $session.config.reconnect).disabled(session.config.server)
                if session.config.kind == .udp {
                    Toggle("允许广播", isOn: $session.config.broadcast)
                    Toggle("自动回显给发送方", isOn: $session.config.echo)
                    Text("本地端口设为 0 时，由系统自动分配可用端口。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(20).disabled(locked)
        }.frame(width: 440, height: session.config.kind == .mqtt ? 450 : 200)
    }

    private var configurationSummary: String {
        switch session.config.kind {
        case .serial, .modbus:
            return "\(session.config.serialPath.isEmpty ? "未选择设备" : session.config.serialPath) · \(session.config.baud) baud"
        case .tcp where session.config.server:
            return "监听 \(session.config.localHost):\(session.config.localPort)"
        case .udp:
            return "绑定 \(session.config.localHost):\(session.config.localPort)"
        default:
            return "\(session.config.host):\(session.config.port)"
        }
    }

    private var statusBar: some View {
        HStack(spacing: 18) {
            Label("TX \(session.txBytes.formatted()) B / \(session.txCount.formatted()) 次", systemImage: "arrow.up")
                .foregroundStyle(.blue)
            Label("RX \(session.rxBytes.formatted()) B / \(session.rxCount.formatted()) 次", systemImage: "arrow.down")
                .foregroundStyle(.green)
            if session.pendingModbus {
                ProgressView().controlSize(.mini)
                Text("等待响应…").foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("重置计数", action: session.resetCounters).buttonStyle(.borderless)
        }
        .font(.system(.caption, design: .monospaced)).monospacedDigit()
        .padding(.horizontal, 20).padding(.vertical, 10)
    }
}

// Balance the last row and use all available width instead of reserving empty columns.
private struct SessionParameterGrid: Layout {
    var minimumWidth: CGFloat
    var spacing: CGFloat = 12

    private struct Row {
        var start: Int
        var count: Int
        var cellWidth: CGFloat
        var height: CGFloat
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let idealWidth = minimumWidth * CGFloat(subviews.count) + spacing * CGFloat(subviews.count - 1)
        let width = max(0, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth)
        let rows = measure(subviews, width: width)
        return CGSize(width: width, height: rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(rows.count - 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        var y = bounds.minY
        for row in measure(subviews, width: bounds.width) {
            for index in row.start..<(row.start + row.count) {
                let x = bounds.minX + CGFloat(index - row.start) * (row.cellWidth + spacing)
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                     proposal: ProposedViewSize(width: row.cellWidth, height: row.height))
            }
            y += row.height + spacing
        }
    }

    private func measure(_ subviews: Subviews, width: CGFloat) -> [Row] {
        let maximumColumns = min(subviews.count, max(1, Int((width + spacing) / (minimumWidth + spacing))))
        let rowCount = (subviews.count + maximumColumns - 1) / maximumColumns
        let baseCount = subviews.count / rowCount
        let extraCount = subviews.count % rowCount
        var rows: [Row] = []
        var start = 0
        for rowIndex in 0..<rowCount {
            let count = baseCount + (rowIndex < extraCount ? 1 : 0)
            let cellWidth = max(0, (width - CGFloat(count - 1) * spacing) / CGFloat(count))
            let height = (start..<(start + count)).reduce(CGFloat.zero) { result, index in
                max(result, subviews[index].sizeThatFits(ProposedViewSize(width: cellWidth, height: nil)).height)
            }
            rows.append(Row(start: start, count: count, cellWidth: cellWidth, height: height))
            start += count
        }
        return rows
    }
}


func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        content().frame(maxWidth: .infinity, alignment: .leading)
    }.frame(maxWidth: .infinity, alignment: .leading)
}

func labeledField(_ title: String, value: Binding<String>) -> some View {
    field(title) { TextField(title, text: value).textFieldStyle(.roundedBorder) }
}

struct SerialSettings: View {
    @ObservedObject var session: DebugSession
    @State private var ports = SerialTransport.ports()
    @State private var advanced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 14) {
                field("串口设备") {
                    HStack(spacing: 6) {
                        TextField("/dev/cu.usbserial…", text: $session.config.serialPath).textFieldStyle(.roundedBorder)
                        Menu {
                            if ports.isEmpty { Text("未找到串口设备") }
                            ForEach(ports, id: \.self) { port in Button(port) { session.config.serialPath = port } }
                            Divider()
                            Button("刷新设备列表") { ports = SerialTransport.ports() }
                        } label: { Image(systemName: "chevron.down") }
                        .fixedSize().menuStyle(.borderlessButton).help("选择或刷新串口设备")
                    }
                }.disabled(session.state.isBusy || session.reconnecting)
                Button { advanced.toggle() } label: { Label("流控与控制线", systemImage: "slider.horizontal.3").font(.caption) }
                    .buttonStyle(.borderless).padding(.bottom, 3)
                    .popover(isPresented: $advanced, arrowEdge: .bottom) { serialOptions }
            }
            SessionParameterGrid(minimumWidth: 135) {
                field("波特率") {
                    HStack(spacing: 6) {
                        TextField("9600", text: $session.config.baud).textFieldStyle(.roundedBorder)
                        Menu {
                            ForEach([1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200, 230400, 460800, 921600], id: \.self) { rate in
                                Button(String(rate)) { session.config.baud = String(rate) }
                            }
                        } label: { Image(systemName: "chevron.down") }.fixedSize().menuStyle(.borderlessButton)
                    }
                }
                field("数据位") {
                    Picker("数据位", selection: $session.config.dataBits) { ForEach(5...8, id: \.self) { Text(String($0)).tag($0) } }.labelsHidden()
                }
                field("校验") {
                    Picker("校验", selection: $session.config.parity) { Text("无").tag("None"); Text("偶").tag("Even"); Text("奇").tag("Odd") }.labelsHidden()
                }
                field("停止位") {
                    Picker("停止位", selection: $session.config.stopBits) { Text("1").tag(1); Text("2").tag(2) }.labelsHidden()
                }
            }.disabled(session.state.isBusy || session.reconnecting)
        }
    }

    private var serialOptions: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack { Text("流控与控制线").font(.headline); Spacer(); Button { advanced = false } label: { Image(systemName: "xmark") }.buttonStyle(.borderless) }
            field("流控方式") {
                Picker("流控方式", selection: $session.config.flow) {
                    Text("无").tag("None"); Text("RTS/CTS").tag("RTS/CTS"); Text("XON/XOFF").tag("XON/XOFF")
                }.labelsHidden()
            }.disabled(session.state.isBusy || session.reconnecting)
            HStack(spacing: 28) {
                Toggle("DTR", isOn: $session.config.dtr).onChange(of: session.config.dtr) { _ in session.setControlLines() }
                Toggle("RTS", isOn: $session.config.rts).onChange(of: session.config.rts) { _ in session.setControlLines() }
            }
            Divider()
            Toggle("断线自动重连", isOn: $session.config.reconnect)
            if session.config.kind == .serial { Toggle("自动回显", isOn: $session.config.echo) }
        }.padding(20).frame(width: 320)
    }
}

struct TrafficView: View {
    @ObservedObject var session: DebugSession
    @Binding var inspector: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var direction = "ALL"
    @State private var showTime = true
    @State private var relativeTime = false
    @State private var autoScroll = true
    @State private var paused = false
    @State private var snapshot: [TrafficEntry] = []
    @State private var selected: UInt64?
    private var motion: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.18) }

    var visible: [TrafficEntry] {
        (paused ? snapshot : session.logs).filter { entry in
            (direction == "ALL" || entry.direction.rawValue == direction) &&
            (search.isEmpty || entry.detail.localizedCaseInsensitiveContains(search) || session.config.receiveEncoding.decode(entry.data).localizedCaseInsensitiveContains(search) || entry.data.hexString.localizedCaseInsensitiveContains(search))
        }
    }
    var selectedEntry: TrafficEntry? { (paused ? snapshot : session.logs).first { $0.id == selected } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("收发记录", systemImage: "waveform.path").font(.headline)
                Spacer(minLength: 6)
                Picker("方向", selection: $direction) {
                    Text("全部").tag("ALL"); ForEach(LogDirection.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
                }.labelsHidden().frame(width: 80).help("筛选收发方向与事件")
                Picker("显示编码", selection: $session.config.receiveEncoding) {
                    ForEach(DataEncoding.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 92).help("显示编码")
                Button {
                    paused.toggle()
                    snapshot = paused ? session.logs : []
                } label: { Image(systemName: paused ? "play.fill" : "pause.fill") }
                .buttonStyle(.borderless).help(paused ? "继续显示" : "暂停显示，接收仍继续")
                Menu {
                    Toggle("显示时间", isOn: $showTime)
                    Toggle("显示事件间隔", isOn: $relativeTime)
                    Toggle("自动滚动", isOn: $autoScroll)
                    Button(inspector ? "关闭数据检查器" : "打开数据检查器") { withAnimation(motion) { inspector.toggle() } }
                    Divider()
                    Button("导出 CSV 日志…", action: session.exportLog)
                    Button("清空日志") { session.clearLog(); snapshot = [] }
                } label: { Image(systemName: "ellipsis") }.fixedSize().menuStyle(.borderlessButton)
            }.padding(.horizontal, 16).padding(.top, 13).padding(.bottom, 10)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("筛选内容、HEX 或对端地址", text: $search).textFieldStyle(.plain)
                Text(paused ? "已暂停" : "\(session.logs.count) 条").font(.caption).monospacedDigit()
                    .foregroundStyle(paused ? Color.orange : .secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            .padding(.horizontal, 16).padding(.bottom, 11)
            Divider()
            if session.logs.isEmpty && !paused {
                VStack(spacing: 10) {
                    Image(systemName: "waveform.path").font(.system(size: 30)).foregroundStyle(.tertiary)
                    Text("等待通信数据").font(.headline).foregroundStyle(.secondary)
                    Text("连接后发送数据，收发内容会按时间记录在这里。")
                        .font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
                }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visible.isEmpty {
                VStack(spacing: 7) {
                    Image(systemName: "line.3.horizontal.decrease.circle").font(.title2).foregroundStyle(.tertiary)
                    Text("没有符合筛选条件的记录").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                logList
            }
            if inspector {
                Divider()
                dataInspector
            }
        }.frame(minHeight: inspector ? 260 : 160).background(Color(nsColor: .textBackgroundColor))
        .animation(motion, value: inspector)
    }

    private var logList: some View {
        ScrollViewReader { proxy in
            List(selection: $selected) {
                ForEach(visible) { entry in
                    HStack(alignment: .top, spacing: 10) {
                        if showTime {
                            Text(relativeTime ? String(format: "+%.1f ms", entry.delta * 1000) : entry.timestamp)
                                .foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
                        }
                        Text(entry.direction.rawValue).fontWeight(.semibold).foregroundStyle(entry.direction.color)
                            .frame(width: 34, alignment: .leading)
                        VStack(alignment: .leading, spacing: 4) {
                            if entry.direction == .rx || entry.direction == .tx {
                                Text(entry.data.isEmpty ? "⟨空消息⟩" : String(session.config.receiveEncoding.decode(entry.data).prefix(2048)))
                                    .lineLimit(4).textSelection(.enabled)
                                Text("\(entry.data.count) B · \(entry.detail)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            } else {
                                Text(entry.detail).foregroundStyle(entry.direction == .error ? Color.red : .secondary)
                                    .lineLimit(3).textSelection(.enabled)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.system(size: 12, design: .monospaced)).padding(.vertical, 5).tag(entry.id).id(entry.id)
                    .contextMenu {
                        if session.config.kind == .udp && (entry.direction == .rx || entry.direction == .tx) { Button("设为 UDP 发送目标") { session.useUDPPeer(entry.detail) } }
                        Button("复制 HEX") { FileActions.copy(entry.data.hexString) }
                        Button("复制 UTF-8") { FileActions.copy(DataEncoding.utf8.decode(entry.data)) }
                        Button("查看数据") { selected = entry.id; withAnimation(motion) { inspector = true } }
                        Button("保存原始数据…") {
                            do { try FileActions.save(entry.data, name: "packet.bin", type: .data) }
                            catch { session.report(error.localizedDescription) }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .transaction { $0.animation = nil }
            .onChange(of: session.logs.last?.id) { id in
                if autoScroll && !paused, let id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    private var dataInspector: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("数据检查器", systemImage: "viewfinder").font(.caption.weight(.semibold))
                Spacer()
                Button { withAnimation(motion) { inspector = false } } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
            }
            if let entry = selectedEntry {
                Text("\(entry.timestamp) · \(entry.data.count) 字节 · \(entry.detail)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("HEX   \(entry.data.hexString)")
                        Text("ASCII \(DataEncoding.ascii.decode(entry.data))")
                        Text("UTF-8 \(DataEncoding.utf8.decode(entry.data))")
                    }.font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 80)
            } else {
                Text("选择一条记录，同时查看 HEX、ASCII 和 UTF-8。").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(14).background(Color.secondary.opacity(0.04))
    }
}

struct SendComposer: View {
    @ObservedObject var session: DebugSession
    @State private var savingCommand = false
    @State private var commandName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { composerTitle; Spacer(minLength: 8); encodingControls; commandMenu }
                VStack(alignment: .leading, spacing: 10) {
                    HStack { composerTitle; Spacer(); commandMenu }
                    encodingControls
                }
            }
            if session.config.kind == .udp {
                HStack(alignment: .bottom, spacing: 12) {
                    labeledField("目标主机", value: $session.config.host)
                    labeledField("目标端口", value: $session.config.port).frame(width: 110)
                    Menu {
                        if session.peers.isEmpty { Text("尚未收到客户端数据") }
                        ForEach(session.peers.reversed(), id: \.self) { peer in Button(peer) { session.useUDPPeer(peer) } }
                    } label: { Label("最近对端", systemImage: "clock.arrow.circlepath") }.fixedSize().padding(.bottom, 3)
                }
                Text("发送目标可随时切换，本地绑定端口保持不变；可接收任意客户端的数据。").font(.caption).foregroundStyle(.secondary)
            }
            if session.config.kind == .mqtt {
                HStack(alignment: .bottom, spacing: 12) {
                    labeledField("发布主题", value: $session.config.publishTopic)
                    field("QoS") {
                        Picker("QoS", selection: $session.config.qos) {
                            ForEach(UInt8(0)...UInt8(2), id: \.self) { Text(String($0)).tag($0) }
                        }.labelsHidden()
                    }.frame(width: 65)
                    Toggle("Retain", isOn: $session.config.retain).padding(.bottom, 3)
                }
            }
            CodeEditor(text: $session.config.sendText)
                .frame(height: 104)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.17)))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { payloadOptions; Spacer(minLength: 8); autoSendControls(session); sendButton }
                VStack(alignment: .leading, spacing: 10) {
                    payloadOptions
                    HStack(spacing: 12) { autoSendControls(session); Spacer(); sendButton }
                }
            }.font(.caption)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $savingCommand) {
            VStack(alignment: .leading, spacing: 16) {
                Text("保存快捷指令").font(.headline)
                TextField("指令名称", text: $commandName).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { savingCommand = false }
                    Button("保存") { session.addCommand(commandName); commandName = ""; savingCommand = false }.buttonStyle(.borderedProminent)
                }
            }.padding(24).frame(width: 360)
        }
    }

    private var composerTitle: some View {
        Label(session.config.kind == .mqtt ? "发布消息" : "发送数据", systemImage: "paperplane").font(.headline).fixedSize()
    }
    private var encodingControls: some View {
        HStack(spacing: 8) {
            Picker("发送编码", selection: $session.config.sendEncoding) {
                ForEach(DataEncoding.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width: 100).help("发送编码")
            Picker("行尾", selection: $session.config.ending) {
                ForEach(LineEnding.allCases) { Text($0 == .none ? "无行尾" : $0.rawValue).tag($0) }
            }.labelsHidden().frame(width: 92).help("追加行尾")
        }
    }
    private var commandMenu: some View {
        Menu {
            Button("保存当前指令…") { savingCommand = true }
            Button("导入文件…", action: session.importSendFile)
            Divider()
            ForEach(session.config.commands) { command in
                Button("\(command.name) · \(command.encoding.rawValue)") { session.loadCommand(command) }
            }
            if !session.config.commands.isEmpty {
                Divider()
                Button("删除全部快捷指令", role: .destructive) { session.config.commands = [] }
            }
        } label: { Label("快捷指令", systemImage: "bolt.horizontal") }.fixedSize()
    }
    private var payloadOptions: some View {
        HStack(spacing: 12) {
            Toggle("转义序列", isOn: $session.config.escapes).fixedSize()
                .help("解析 \\r、\\n、\\t、\\0 和 \\\\；HEX / Base64 不受影响")
            if session.config.kind != .mqtt {
                Toggle("追加 CRC16", isOn: $session.config.appendCRC).fixedSize()
            }
        }
    }
    private var sendButton: some View {
        Button(action: session.send) {
            Label(session.config.kind == .mqtt ? "发布" : "发送", systemImage: "paperplane.fill").frame(minWidth: 48)
        }.buttonStyle(.borderedProminent).disabled(!session.state.isActive).fixedSize()
    }
}

@MainActor func autoSendControls(_ session: DebugSession) -> some View {
    HStack(spacing: 5) {
        TextField("1000", text: Binding(get: { session.config.interval }, set: { session.config.interval = $0 }))
            .textFieldStyle(.roundedBorder).frame(width: 64).disabled(session.autoSending).help("定时发送间隔，毫秒")
        Text("ms").foregroundStyle(.secondary)
        Button(session.autoSending ? "停止定时" : "定时发送") {
            if session.autoSending { session.stopAutoSend() } else { session.startAutoSend() }
        }.disabled(!session.state.isActive)
    }.fixedSize()
}

struct MQTTPanel: View {
    @ObservedObject var session: DebugSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("主题订阅", systemImage: "antenna.radiowaves.left.and.right").font(.headline)
                Spacer()
                Text("\(session.subscriptions.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 3).background(Color.secondary.opacity(0.08), in: Capsule())
            }.padding(16)
            VStack(alignment: .leading, spacing: 12) {
                TextField("主题，支持 + 和 #", text: $session.config.subscribeTopic).textFieldStyle(.roundedBorder)
                HStack(spacing: 10) {
                    Picker("QoS", selection: $session.config.qos) {
                        ForEach(UInt8(0)...UInt8(2), id: \.self) { Text(String($0)).tag($0) }
                    }.frame(maxWidth: 110)
                    Spacer(minLength: 0)
                    Button("订阅", action: session.subscribe).buttonStyle(.bordered).disabled(!session.state.isActive)
                }
            }.padding(.horizontal, 16).padding(.bottom, 16)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if session.subscriptions.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("暂无已确认订阅").font(.caption.weight(.medium))
                            Text("连接 Broker 后订阅主题，消息会显示在收发记录中。")
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 8)
                    }
                    ForEach(session.subscriptions) { subscription in
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(subscription.topic).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text("QoS \(subscription.qos)").font(.caption2).foregroundStyle(.secondary)
                            }
                            Button { session.unsubscribe(subscription.topic) } label: { Image(systemName: "xmark.circle") }
                                .buttonStyle(.borderless).help("取消订阅")
                        }.padding(11).background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }
                }.padding(16)
            }
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                Text("MQTT 3.1.1 · QoS 0 / 1 / 2").font(.caption.weight(.medium))
                Text("重连后自动恢复已保存的订阅。").font(.caption).foregroundStyle(.secondary)
            }.padding(16)
        }.background(Color(nsColor: .controlBackgroundColor))
    }
}

struct ModbusComposer: View {
    @ObservedObject var session: DebugSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var valueFormat = "UInt16"
    @State private var byteOrder = "ABCD"
    private var motion: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.18) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Label("Modbus RTU 主站", systemImage: "cpu").font(.headline)
                Spacer()
                Text(session.lastResponse).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(session.lastResponse)
            }
            SessionParameterGrid(minimumWidth: 155) {
                labeledField("从站地址", value: $session.config.modbusUnit)
                field("功能码") {
                    Picker("功能码", selection: $session.config.modbusFunction) {
                        ForEach(ModbusFunction.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden()
                }
                labeledField("起始地址（从 0 开始）", value: $session.config.modbusAddress)
                labeledField("数量", value: $session.config.modbusQuantity)
                    .disabled(session.config.modbusFunction == .writeCoil || session.config.modbusFunction == .writeRegister)
                labeledField("响应超时 / ms", value: $session.config.timeout)
            }.disabled(session.pendingModbus || session.autoSending)
            if !session.config.modbusFunction.isRead {
                labeledField("写入值（空格或逗号分隔；线圈为 0/1，寄存器支持 0xHEX）", value: $session.config.modbusValues)
                    .disabled(session.pendingModbus || session.autoSending)
            }
            HStack(spacing: 12) {
                autoSendControls(session)
                Spacer(minLength: 8)
                Button(action: session.send) {
                    Label(session.config.modbusFunction.isRead ? "读取" : "写入", systemImage: "paperplane.fill").frame(minWidth: 48)
                }.buttonStyle(.borderedProminent).disabled(!session.state.isActive || session.pendingModbus || session.autoSending)
            }.font(.caption)
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { resultTitle; Spacer(); displayControls }
                VStack(alignment: .leading, spacing: 10) { resultTitle; displayControls }
            }
            if !session.registers.isEmpty {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: valueFormat == "Float32" ? 118 : 98), spacing: 8)], spacing: 8) {
                        ForEach(session.registers) { register in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(String(format: "0x%04X", register.address)).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
                                Text(display(register)).font(.system(size: 13, weight: .medium, design: .monospaced))
                                    .textSelection(.enabled).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                            .background(Color.secondary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }.padding(1)
                }.frame(height: 136).transaction { $0.animation = nil }
            } else {
                Text("响应自动校验 CRC；读数会显示在这里。数量遵循 Modbus 协议上限。")
                    .font(.caption).foregroundStyle(.secondary).padding(.vertical, 6)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .animation(motion, value: session.config.modbusFunction.isRead)
        .animation(motion, value: valueFormat == "Float32")
    }

    private var resultTitle: some View {
        HStack(spacing: 8) {
            Text("响应数据").font(.subheadline.weight(.semibold))
            if !session.registers.isEmpty {
                Text("\(session.registers.count) 项").font(.caption).foregroundStyle(.secondary)
            }
        }.fixedSize()
    }
    private var displayControls: some View {
        HStack(spacing: 10) {
            Picker("格式", selection: $valueFormat) {
                ForEach(["UInt16", "Int16", "HEX", "Float32"], id: \.self) { Text($0).tag($0) }
            }.frame(width: 130)
            if valueFormat == "Float32" {
                Picker("字节序", selection: $byteOrder) {
                    ForEach(["ABCD", "CDAB", "BADC", "DCBA"], id: \.self) { Text($0).tag($0) }
                }.frame(width: 135)
            }
        }.font(.caption)
    }
    private func display(_ register: RegisterValue) -> String {
        if valueFormat == "Int16" { return String(Int16(bitPattern: register.value)) }
        if valueFormat == "HEX" { return String(format: "%04X", register.value) }
        if valueFormat == "Float32" {
            guard let index = session.registers.firstIndex(where: { $0.id == register.id }), index % 2 == 0, index + 1 < session.registers.count else { return "—" }
            let next = session.registers[index + 1].value
            let bytes: [UInt8] = [UInt8(register.value >> 8), UInt8(register.value & 255), UInt8(next >> 8), UInt8(next & 255)]
            let order = byteOrder == "CDAB" ? [2, 3, 0, 1] : byteOrder == "BADC" ? [1, 0, 3, 2] : byteOrder == "DCBA" ? [3, 2, 1, 0] : [0, 1, 2, 3]
            let bits = order.reduce(UInt32(0)) { $0 << 8 | UInt32(bytes[$1]) }
            return String(format: "%.6g", Float(bitPattern: bits))
        }
        return String(register.value)
    }
}
