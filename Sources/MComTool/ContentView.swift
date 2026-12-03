import SwiftUI
import MComCore

struct ContentView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedCategories: Set<ToolCategory> = []
    @State private var collapsedSearchCategories: Set<ToolCategory> = []
    @FocusState private var searchFocused: Bool
    private var matchingTools: [DeveloperTool] { DeveloperTool.allCases.filter(matches) }
    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    ToolIconBadge(icon: "waveform.path.ecg.rectangle", size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("MComTool").font(.system(size: 17, weight: .semibold))
                        Text("开发者工具箱").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }.padding(.horizontal, 16).padding(.vertical, 14)
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索工具或会话", text: $store.search).textFieldStyle(.plain).focused($searchFocused)
                        .onSubmit { if let tool = matchingTools.first { store.selection = .tool(tool) } }
                    if store.search.isEmpty && !searchFocused {
                        Text("⌘F").font(.caption.monospaced()).foregroundStyle(.secondary)
                    } else if !store.search.isEmpty {
                        Button { store.search = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).accessibilityLabel("清除搜索")
                    }
                }.font(.callout).padding(8).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7)).padding(.horizontal, 12).padding(.bottom, 8)
                List(selection: $store.selection) {
                    NavigationLink(value: Destination.home) { Label("工作台", systemImage: "square.grid.2x2") }
                    Section("通信会话") {
                        ForEach(store.sessions.filter { store.search.isEmpty || $0.config.displayName.localizedCaseInsensitiveContains(store.search) || L10n.text($0.config.kind.rawValue).localizedCaseInsensitiveContains(store.search) }) { session in
                            NavigationLink(value: Destination.session(session.id)) { SessionLabel(session: session) }
                                .contextMenu {
                                    Button("复制会话") { store.duplicate(session) }
                                    Button("删除会话", role: .destructive) { store.remove(session) }
                                }
                        }
                        Menu { ForEach(ProtocolKind.allCases) { kind in Button { store.add(kind) } label: { Label(L10n.text(kind.rawValue), systemImage: kind.icon) } } } label: { Label("新建会话", systemImage: "plus.circle") }.menuStyle(.borderlessButton)
                    }
                    if !store.favorites.isEmpty {
                        Section("收藏") { ForEach(matchingTools.filter { store.favorites.contains($0) }) { tool in toolLink(tool) } }
                    }
                    Section("开发工具") {
                        ForEach(ToolCategory.allCases) { category in
                            let tools = matchingTools.filter { $0.category == category }
                            if !tools.isEmpty {
                                DisclosureGroup(isExpanded: categoryBinding(category)) {
                                    ForEach(tools) { tool in toolLink(tool) }
                                } label: {
                                    HStack(spacing: 8) { Image(systemName: category.icon).foregroundStyle(category.color).frame(width: 18); Text(L10n.text(category.rawValue)); Spacer(); Text(String(tools.count)).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary) }
                                        .contentShape(Rectangle())
                                        .onTapGesture { withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { let expanded = categoryBinding(category); expanded.wrappedValue.toggle() } }
                                        .accessibilityAddTraits(.isButton)
                                }
                            }
                        }
                    }
                    if !store.search.isEmpty && matchingTools.isEmpty { Text("没有匹配的工具").font(.caption).foregroundStyle(.secondary) }
                }.listStyle(.sidebar)
                    // Rebuild filtered native rows so a reused cell cannot
                    // retain the label drawn for a previous search result.
                    .id(store.search)
                Divider()
                HStack {
                    Text("\(ProtocolKind.allCases.count) 种协议 · \(DeveloperTool.allCases.count) 个工具").font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Menu { Button("导入连接配置…", action: store.importProfiles); Button("导出连接配置…", action: store.exportProfiles) } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                }.padding(.horizontal, 14).padding(.vertical, 12)
            }.navigationSplitViewColumnWidth(min: 225, ideal: 244, max: 300)
        } detail: {
            ToolViewport {
                detail.transition(.opacity)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: store.selection)
        }
        .onChange(of: store.selection) { destination in if case .tool(let tool) = destination { expandedCategories.insert(tool.category) } }
        .onChange(of: store.search) { _ in collapsedSearchCategories.removeAll() }
        .onReceive(NotificationCenter.default.publisher(for: .init("MComTool.focusSearch"))) { _ in searchFocused = true }
        .alert("MComTool", isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } })) { Button("好") { store.notice = nil } } message: { Text(store.notice ?? "") }
    }
    @ViewBuilder private var detail: some View {
        switch store.selection ?? .home {
        case .home: HomeView()
        case .session(let id): if let session = store.sessions.first(where: { $0.id == id }) { SessionView(session: session).id(id) } else { HomeView() }
        case .tool(let tool): ToolView(tool: tool).id(tool)
        }
    }
    private func categoryBinding(_ category: ToolCategory) -> Binding<Bool> {
        Binding(get: { store.search.isEmpty ? expandedCategories.contains(category) : !collapsedSearchCategories.contains(category) }, set: { value in
            if !store.search.isEmpty { if value { collapsedSearchCategories.remove(category) } else { collapsedSearchCategories.insert(category) } }
            else if value { expandedCategories.insert(category) } else { expandedCategories.remove(category) }
        })
    }
    private func matches(_ tool: DeveloperTool) -> Bool { store.search.isEmpty || tool.title.localizedCaseInsensitiveContains(store.search) || tool.description.localizedCaseInsensitiveContains(store.search) || L10n.text(tool.category.rawValue).localizedCaseInsensitiveContains(store.search) }
    private func toolLink(_ tool: DeveloperTool) -> some View { NavigationLink(value: Destination.tool(tool)) { Text(tool.title).font(.callout) }.contextMenu { Button(L10n.text(store.favorites.contains(tool) ? "取消收藏" : "加入收藏")) { store.toggleFavorite(tool) } } }
}

struct SessionLabel: View {
    @ObservedObject var session: DebugSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: session.config.kind.icon).foregroundStyle(session.config.kind.color).frame(width: 18)
            Text(session.config.displayName).lineLimit(1)
            Spacer()
            if session.state.isActive { Circle().fill(.green).frame(width: 6, height: 6).accessibilityLabel("已连接") }
            else if session.state == .connecting { ProgressView().controlSize(.mini) }
        }.animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: session.state)
    }
}

struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    @State private var categoryFilter: ToolCategory?
    private let favoriteColumns = [GridItem(.adaptive(minimum: 175), spacing: 10)]
    private let catalogColumns = [GridItem(.adaptive(minimum: 280), spacing: 20, alignment: .topLeading)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                protocolLauncher
                if !store.favorites.isEmpty { favorites }
                catalog
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { shortcuts }
                    VStack(alignment: .leading, spacing: 6) { shortcuts }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 1240, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("工作台")
    }

    private var protocolLauncher: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("通信调试").font(.system(size: 27, weight: .semibold))
                    Text("选择协议打开会话，可同时连接多台设备。")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.78))
                }
                Spacer(minLength: 0)
                Menu {
                    ForEach(ProtocolKind.allCases) { kind in
                        Button { store.add(kind) } label: { Label(L10n.text(kind.rawValue), systemImage: kind.icon) }
                    }
                } label: {
                    Label("新建会话", systemImage: "plus")
                }
                .fixedSize()
                .controlSize(.large)
                .environment(\.colorScheme, .dark)
            }
            HStack(alignment: .top, spacing: 8) {
                ForEach(ProtocolKind.allCases) { kind in
                    Button {
                        if let session = store.sessions.first(where: { $0.config.kind == kind }) {
                            store.selection = .session(session.id)
                        } else {
                            store.add(kind)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Image(systemName: kind.icon)
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(kind.color)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.58))
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.text(kind.rawValue)).font(.headline)
                                Text(kind.description)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.8))
                                    .lineLimit(2, reservesSpace: true)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(.white.opacity(0.085), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.13)))
                        .contentShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(MotionButtonStyle(accent: .white))
                    .help(kind.description)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .background(
            LinearGradient(colors: [
                Color(red: 0.105, green: 0.155, blue: 0.235),
                Color(red: 0.12, green: 0.245, blue: 0.295)
            ], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 16)
        )
    }

    private var favorites: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("收藏工具").font(.title3.weight(.semibold))
            LazyVGrid(columns: favoriteColumns, spacing: 8) {
                ForEach(DeveloperTool.allCases.filter { store.favorites.contains($0) }) { tool in
                    Button { store.selection = .tool(tool) } label: {
                        WorkspacePanel(padding: 10) {
                            HStack(spacing: 8) {
                                ToolIconBadge(icon: tool.icon, color: tool.category.color, size: 28)
                                Text(tool.title).font(.callout.weight(.medium)).lineLimit(2)
                                Spacer(minLength: 0)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .buttonStyle(MotionButtonStyle(accent: tool.category.color))
                    .help(tool.description)
                }
            }
        }
    }

    private var catalog: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("工具目录").font(.title3.weight(.semibold))
                Spacer()
                Picker("筛选分类", selection: $categoryFilter) {
                    Text("全部分类").tag(nil as ToolCategory?)
                    ForEach(ToolCategory.allCases) { category in
                        Text(L10n.text(category.rawValue)).tag(Optional(category))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            ForEach(ToolCategory.allCases.filter { categoryFilter == nil || $0 == categoryFilter }) { category in
                let tools = DeveloperTool.allCases.filter { $0.category == category }
                WorkspacePanel(padding: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: category.icon)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(category.color)
                            Text(L10n.text(category.rawValue)).font(.headline)
                            Text(String(tools.count)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Divider()
                        LazyVGrid(columns: catalogColumns, alignment: .leading, spacing: 4) {
                            ForEach(tools) { tool in
                                Button { store.selection = .tool(tool) } label: {
                                    HStack(alignment: .center, spacing: 8) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(tool.title).font(.callout.weight(.medium))
                                            Text(tool.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                        }
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(MotionButtonStyle(accent: category.color))
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder private var shortcuts: some View {
        Text("⌘F 搜索")
        Text("⌘K 连接 / 断开")
        Text("⌘↵ 运行 / 发送")
        Text("⌘0 工作台")
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage(UpdateChecker.automaticKey) private var automaticUpdates = true
    var body: some View {
        Form {
            Picker("外观", selection: $appearance) { Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark") }
            Section("连接配置") { HStack { Button("导入…", action: store.importProfiles); Button("导出…", action: store.exportProfiles) }; Text("连接参数和快捷指令自动保存。MQTT 密码仅用于本次运行，不写入配置。").font(.caption).foregroundStyle(.secondary) }
            Toggle("启动时自动检查更新", isOn: $automaticUpdates)
            Section("关于") { Text("MComTool \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")").font(.headline); Text("macOS 原生通信调试与开发工具箱"); Text("SwiftUI · Apple Network · CryptoKit").font(.caption).foregroundStyle(.secondary) }
        }.formStyle(.grouped).padding(20).frame(width: 520, height: 400)
    }
}
