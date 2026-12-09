import SwiftUI
import MComCore

struct ToolView: View {
    let tool: DeveloperTool
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                ToolIconBadge(icon: tool.icon, color: tool.category.color, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tool.title).font(.title2.weight(.semibold))
                    Text(tool.description).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { store.toggleFavorite(tool) }
                } label: {
                    Image(systemName: store.favorites.contains(tool) ? "star.fill" : "star")
                        .foregroundStyle(store.favorites.contains(tool) ? Color.orange : .secondary)
                        .font(.system(size: 17))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(MotionButtonStyle(accent: .orange))
                .help(store.favorites.contains(tool) ? "取消收藏" : "收藏工具")
                .accessibilityLabel(store.favorites.contains(tool) ? "取消收藏工具" : "收藏工具")
            }.padding(.horizontal, 24).padding(.vertical, 20)
            Divider()
            ToolViewport { toolContent }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle(tool.title)
    }

    @ViewBuilder private var toolContent: some View {
            if tool == .color { ColorToolView() }
            else if tool == .aes { AESAdvancedToolView(model: store.aesTools) }
            else if tool == .http { HTTPToolView() }
            else if tool == .diff { DiffToolView(model: store.model(for: tool)) }
            else if tool == .plist { PropertyListToolView(model: store.propertyListTools) }
            else if tool == .bundle { BundleToolView(model: store.bundleTools) }
            else if tool == .ports { PortProcessToolView(model: store.portTools) }
            else if tool == .video { MediaToolView(model: store.videoTools) }
            else if tool == .audio { MediaToolView(model: store.audioTools) }
            else if tool == .image { ImageToolView(model: store.imageTools) }
            else if tool == .qrCode { QRCodeToolView(model: store.qrCodeTools) }
            else if tool == .bonjour { BonjourToolView(model: store.bonjourTools) }
            else if tool == .fileHash { FileHashToolView(model: store.fileHashTools) }
            else if tool == .hexFile { HexFileToolView(model: store.hexFileTools) }
            else if tool == .objectGenerator { ObjectGeneratorToolView(model: store.objectGeneratorTools) }
            else if tool == .batchFiles { BatchFileToolView(model: store.batchFileTools) }
            else if tool == .speedTest { SpeedTestToolView(model: store.speedTestTools) }
            else if tool == .documentConvert { DocumentConvertToolView(model: store.documentConvertTools) }
            else { WorkbenchView(model: store.model(for: tool)) }
    }
}

struct WorkbenchView: View {
    @StateObject var model: ToolModel
    @EnvironmentObject private var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var tool: DeveloperTool { model.tool }
    private var motion: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.18) }

    var body: some View {
        BoundedToolWorkspace(minimumWorkspaceHeight: tool == .rsa ? 360 : 200) {
            VStack(spacing: 14) {
                if hasOptions { configurationPanel }
                if isCompactInput { compactInputPanel }
                if let error = model.error { errorBanner(error) }
            }
        } workspace: {
            workspace.frame(maxWidth: .infinity, maxHeight: .infinity)
        } footer: {
            footer
        }
        .animation(motion, value: model.error != nil)
        .onChange(of: model.input) { value in
            if tool == .status { if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { model.flag = false }; model.output = WebTools.status(value, includeAll: model.flag) }
        }
        .onChange(of: model.operation) { operation in
            guard tool == .subnet else { return }
            if operation == "子网掩码" {
                if let subnet = try? NetworkTools.subnet(model.input.trimmingCharacters(in: .whitespacesAndNewlines)) { model.auxiliary = NetworkTools.ipString(subnet.mask); model.input = NetworkTools.ipString(subnet.address) }
            } else if !model.input.contains("/"), let prefix = try? NetworkTools.prefix(forMask: model.auxiliary) { model.input = model.input.trimmingCharacters(in: .whitespacesAndNewlines) + "/\(prefix)" }
        }
    }

    private var configurationPanel: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 14) {
                options
                if let hint {
                    Divider()
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .controlSize(.regular)
    }

    @ViewBuilder private var workspace: some View {
        if tool == .diff {
            VSplitView {
                HSplitView {
                    editorPanel(title: "原文本", text: $model.input)
                        .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                    editorPanel(title: "新文本", text: $model.secondary, secondary: true)
                        .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                }.frame(minHeight: 170, idealHeight: 330, maxHeight: .infinity)
                resultPanel.frame(minHeight: 120, idealHeight: 220, maxHeight: .infinity)
            }
        } else if tool == .rsa {
            HSplitView {
                VSplitView {
                    editorPanel(title: model.operation == "解密" ? "密文" : "正文", text: $model.input)
                        .frame(minHeight: 120, idealHeight: 240, maxHeight: .infinity)
                    rsaKeyPanel.frame(minHeight: 140, idealHeight: 290, maxHeight: .infinity)
                }.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                resultPanel.frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if isGenerator {
            resultPanel
        } else if isCompactInput {
            resultPanel
        } else {
            HSplitView {
                editorPanel(title: "输入", text: $model.input).frame(minWidth: 270, maxWidth: .infinity, maxHeight: .infinity)
                resultPanel.frame(minWidth: 270, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func editorPanel(title: String, text: Binding<String>, secondary: Bool = false) -> some View {
        WorkspacePanel(padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text(title).font(.headline)
                    Text("\(text.wrappedValue.utf8.count.formatted()) B")
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(.tertiary)
                    Spacer(minLength: 8)
                    if !secondary { Button("示例", action: model.example) }
                    Button { if secondary { importSecondary() } else { model.importInput() } } label: {
                        Image(systemName: "square.and.arrow.down")
                    }.help("导入\(title)文件")
                    Button { text.wrappedValue = "" } label: { Image(systemName: "trash") }.help("清空\(title)")
                }.controlSize(.small).padding(14)
                Divider()
                CodeEditor(text: text).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var rsaKeyPanel: some View {
        WorkspacePanel(padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Label("RSA 密钥", systemImage: "key").font(.headline)
                    Spacer(minLength: 4)
                    Menu("选择密钥") {
                        Button("使用已生成公钥") { model.secondary = model.publicPEM }.disabled(model.publicPEM.isEmpty)
                        Button("使用已生成私钥") { model.secondary = model.privatePEM }.disabled(model.privatePEM.isEmpty)
                        Divider()
                        Button("导入 PEM 文件…", action: importSecondary)
                    }.fixedSize()
                    CopyFeedbackButton(text: model.secondary, title: "复制密钥", iconOnly: true)
                    Button { model.secondary = "" } label: { Image(systemName: "trash") }.help("清空密钥")
                }.controlSize(.small).padding(14)
                Divider()
                CodeEditor(text: $model.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var resultPanel: some View {
        WorkspacePanel(padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text(tool == .diff ? "差异结果" : "结果").font(.headline)
                    if model.busy { ProgressView().controlSize(.small).transition(.opacity) }
                    Spacer(minLength: 8)
                    CopyFeedbackButton(text: model.output)
                    Button { model.saveOutput() } label: { Image(systemName: "square.and.arrow.up") }
                        .help("保存结果").disabled(model.output.isEmpty)
                }.controlSize(.small).padding(14)
                Divider()
                ZStack {
                    if model.output.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: isGenerator ? "sparkles" : tool == .diff ? "arrow.left.arrow.right" : "text.alignleft")
                                .font(.system(size: 28, weight: .light)).foregroundStyle(.tertiary)
                            Text(isGenerator ? "生成结果将在这里显示" : "结果将在这里显示").foregroundStyle(.secondary)
                            Text(isGenerator ? "设置参数后点击“生成”" : "准备好输入后按 ⌘ Return")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .textBackgroundColor))
                        .transition(.opacity)
                    } else {
                        CodeEditor(text: $model.output, editable: false).frame(maxWidth: .infinity, maxHeight: .infinity).transition(.opacity)
                    }
                }
                .animation(motion, value: model.output.isEmpty)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var compactInputPanel: some View {
        WorkspacePanel {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(tool == .duration ? "时间点" : "输入").font(.headline)
                    Spacer()
                    Button("示例", action: model.example)
                    Button { model.importInput() } label: { Image(systemName: "square.and.arrow.down") }.help("导入文件")
                    Button { model.input = ""; model.secondary = "" } label: { Image(systemName: "trash") }.help("清空输入")
                }.controlSize(.small)
                if tool == .duration {
                    ToolOptionsGrid(minimumWidth: 260, spacing: 18) {
                        ToolSetting("开始时间") { compactField("Unix 秒或 ISO 8601", text: $model.input) }
                        ToolSetting("结束时间") { compactField("Unix 秒或 ISO 8601", text: $model.secondary) }
                    }
                    Text("支持 Unix 秒或带时区的 ISO 8601 时间点。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if tool == .subnet {
                    Picker("输入方式", selection: $model.operation) { Text("CIDR 前缀").tag("CIDR"); Text("子网掩码").tag("子网掩码") }.pickerStyle(.segmented).frame(maxWidth: 300)
                    ToolOptionsGrid(minimumWidth: 230) {
                        ToolSetting(model.operation == "子网掩码" ? "IPv4 地址" : "IPv4 地址 / CIDR") { compactField(model.operation == "子网掩码" ? "192.168.1.10" : "192.168.1.10/24", text: $model.input) }
                        if model.operation == "子网掩码" { ToolSetting("子网掩码") { compactField("255.255.255.0", text: $model.auxiliary) } }
                    }
                    Text("掩码必须由连续的 1 和连续的 0 组成；/31 按点对点链路计算，/32 表示单个主机。").font(.caption).foregroundStyle(.secondary)
                } else {
                    ToolSetting(compactInputLabel) { compactField(compactPlaceholder, text: $model.input) }
                    if tool == .status { HStack { Text(model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (model.flag ? "当前显示全部状态码。" : "默认显示常用状态码，输入即可筛选全部状态码。") : "按状态码、英文名称或中文含义筛选。").font(.caption).foregroundStyle(.secondary); Spacer(); Button(model.flag ? "常用状态码" : "全部状态码") { model.flag.toggle(); model.input = ""; model.output = WebTools.status("", includeAll: model.flag) } } }
                }
            }
        }
    }

    private func compactField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .font(.system(.body, design: .monospaced)).textFieldStyle(.roundedBorder)
            .onSubmit(model.run)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(isGenerator ? "输出 \(model.output.utf8.count.formatted()) B" : "输入 \((model.input.utf8.count + model.secondary.utf8.count).formatted()) B · 输出 \(model.output.utf8.count.formatted()) B")
                .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            if tool == .formatter {
                Button("生成对象类") { store.objectGeneratorTools.input = model.input; store.objectGeneratorTools.sourceFormat = model.from; store.selection = .tool(.objectGenerator) }
            }
            if [.encoding, .formatter, .aes, .html, .url].contains(tool) {
                Button { model.input = model.output; if tool == .formatter { swap(&model.from, &model.to) }; if tool == .encoding { swap(&model.source, &model.target) } } label: {
                    Label("结果 → 输入", systemImage: "arrow.uturn.backward")
                }.disabled(model.output.isEmpty)
            }
            Button(action: model.run) {
                Label(model.busy ? "处理中…" : runTitle, systemImage: model.busy ? "hourglass" : isGenerator ? "sparkles" : "play.fill")
                    .frame(minWidth: 72)
            }
            .buttonStyle(.borderedProminent).disabled(model.busy)
            .keyboardShortcut(.return, modifiers: [.command])
            .animation(motion, value: model.busy)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
            Text(message).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button { withAnimation(motion) { model.error = nil } } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).help("关闭错误提示")
        }
        .padding(12).background(.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .transition(.opacity)
    }

    private func importSecondary() {
        do {
            if let data = try FileActions.open() {
                guard let text = String(data: data, encoding: .utf8) else { throw ToolError.invalid("文件不是 UTF-8 文本") }
                model.secondary = text
            }
        } catch { model.error = error.localizedDescription }
    }

    private var isGenerator: Bool { [.uuid, .random].contains(tool) }
    private var isCompactInput: Bool { [.date, .duration, .status, .subnet, .address, .number].contains(tool) }
    private var hasOptions: Bool { ![.duration, .status, .subnet, .address, .diff, .statistics, .jwt].contains(tool) }
    private var runTitle: String {
        if [.formatter, .encoding, .date, .address].contains(tool) { return "转换" }
        if tool == .status { return "查询" }
        if isGenerator { return "生成" }
        if tool == .diff { return "比较" }
        if [.hash, .checksum, .number, .duration, .subnet, .statistics].contains(tool) { return "计算" }
        return "运行"
    }
    private var compactInputLabel: String {
        switch tool {
        case .date: return "日期或时间戳"
        case .status: return "状态码或搜索词"
        case .subnet: return "IPv4 地址 / CIDR"
        case .address: return "IPv4、十进制或十六进制地址"
        case .number: return "数值"
        default: return "输入"
        }
    }
    private var compactPlaceholder: String {
        switch tool {
        case .date: return "now、1727928000、2026-10-03T08:00:00+08:00"
        case .status: return "例如 404、Not Found；留空显示常用"
        case .subnet: return "192.168.1.10/24"
        case .address: return "192.168.1.10、3232235786、0xC0A8010A"
        case .number: return "65535"
        default: return "输入内容"
        }
    }
    private var hint: String? {
        switch tool {
        case .hash: return "MD5 与 SHA-1 用于兼容校验；密码存储请使用专门的密码派生算法。哈希结果不是加密文本。"
        case .aes: return "GCM 输出结构：12 字节随机 nonce + 密文 + 16 字节认证 tag。解密时使用相同密钥和 AAD。"
        case .rsa: return "加解密：RSA-OAEP / SHA-256（2048 位密钥的明文上限为 190 字节）；签名：RSA-PSS / SHA-256。支持 PKCS#1、PKCS#8、SPKI 未加密 PEM。"
        case .formatter: return "TOML 支持常用表、标量、数组及内联表；数组表与多行字符串会明确报错。日期转为字符串。XML 属性映射为 @attributes、文本为 #text，重复元素映射为数组；跨格式转换不保留注释，XML 数值保持字符串。"
        case .jsonPointer: return "JSON Pointer：/users/0/name；键名中的 / 写作 ~1，~ 写作 ~0；留空提取完整文档。"
        case .date: return "无时区日期使用指定时区；ISO 9075 显示为 yyyy-MM-dd HH:mm:ss。输入 now 获取当前时间。"
        case .encoding: return "HEX / Base64 输入代表原始字节；UTF-8 和 ASCII 输入代表文本。无效 UTF-8 显示替换字符，原始字节请查看 HEX。"
        case .regex: return "ICU 正则表达式，捕获组编号从 $0 开始；替换模板支持 $1、$2。"
        default: return nil
        }
    }

    @ViewBuilder private var options: some View {
        switch tool {
        case .hash:
            ToolOptionsGrid(minimumWidth: 170) {
                ToolSetting("算法") { Picker("算法", selection: $model.algorithm) { ForEach(CryptoTools.hashAlgorithms, id: \.self) { Text($0).tag($0) } }.labelsHidden() }
                encodingPicker("输入编码", $model.source)
                binaryOutput
                if model.algorithm.hasPrefix("HMAC") { encodingPicker("密钥编码", $model.keyEncoding) }
            }
            if model.algorithm.hasPrefix("HMAC") { ToolSetting("HMAC 密钥") { TextField("输入密钥", text: $model.key).textFieldStyle(.roundedBorder) } }
        case .aes:
            ToolOptionsGrid(minimumWidth: 170) {
                operationPicker(["加密", "解密"])
                encodingPicker("输入编码", $model.source)
                encodingPicker("输出编码", $model.target)
                encodingPicker("密钥编码", $model.keyEncoding)
            }
            ToolSetting("AES 密钥") {
                HStack(spacing: 10) {
                    TextField("128 / 192 / 256 位密钥", text: $model.key).textFieldStyle(.roundedBorder)
                    Button("随机 256 位", action: model.randomKey).fixedSize()
                }
            }
            ToolSetting("AAD · 附加认证数据（可选）") { TextField("UTF-8 文本", text: $model.auxiliary).textFieldStyle(.roundedBorder) }
        case .rsa:
            ToolOptionsGrid(minimumWidth: 170) {
                operationPicker(["加密", "解密", "签名", "验签"])
                encodingPicker("输入编码", $model.source)
                encodingPicker("输出编码", $model.target)
                ToolSetting("密钥长度") {
                    HStack(spacing: 8) {
                        Picker("位数", selection: $model.count) { Text("2048 位").tag("2048"); Text("3072 位").tag("3072"); Text("4096 位").tag("4096") }.labelsHidden()
                        Button("生成", action: model.generateRSA).disabled(model.busy).fixedSize().help("生成 RSA 密钥对")
                    }
                }
            }.onAppear { if !["2048", "3072", "4096"].contains(model.count) { model.count = "2048" } }
            if model.operation == "验签" { ToolSetting("待验证签名 · Base64") { TextField("粘贴签名", text: $model.auxiliary).textFieldStyle(.roundedBorder) } }
        case .encoding:
            ToolOptionsGrid(minimumWidth: 170) {
                encodingPicker("输入编码", $model.source)
                encodingPicker("输出编码", $model.target)
            }
        case .random:
            ToolOptionsGrid(minimumWidth: 170) {
                operationPicker(["随机字节", "密码"])
                ToolSetting(model.operation == "密码" ? "密码长度 · 1…4096" : "字节数 · 1…4096") { TextField("32", text: $model.count).textFieldStyle(.roundedBorder) }
                if model.operation != "密码" { binaryOutput }
            }
            if model.operation == "密码" { ToolSetting("密码字符集") { TextField("至少 2 个不同字符", text: $model.auxiliary).textFieldStyle(.roundedBorder) } }
        case .formatter:
            ToolOptionsGrid(minimumWidth: 170) {
                ToolSetting("输入格式") { Picker("输入格式", selection: $model.from) { ForEach(DocumentFormat.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden() }
                ToolSetting("输出格式") { Picker("输出格式", selection: $model.to) { ForEach(DocumentFormat.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden() }
                ToolSetting("输出样式") { Toggle("压缩输出", isOn: $model.compact).disabled(model.to == .toml).frame(minHeight: 22, alignment: .leading) }
            }
        case .jsonPointer:
            ToolSetting("JSON Pointer") { TextField("/users/0/name", text: $model.auxiliary).textFieldStyle(.roundedBorder) }
        case .date:
            ToolOptionsGrid(minimumWidth: 170) {
                ToolSetting("时区") {
                    HStack(spacing: 6) {
                        TextField("Asia/Shanghai", text: $model.auxiliary).textFieldStyle(.roundedBorder)
                        Menu {
                            ForEach(["Asia/Shanghai", "UTC", "Asia/Tokyo", "America/New_York", "Europe/London"], id: \.self) { zone in Button(zone) { model.auxiliary = zone } }
                        } label: { Image(systemName: "globe") }.fixedSize().help("常用时区")
                    }
                }
                operationPicker(["自动", "秒", "毫秒"], title: "时间戳单位")
                ToolSetting("快捷输入") { Button("使用当前时间") { model.input = "now"; model.run() }.frame(maxWidth: .infinity, alignment: .leading) }
            }
        case .url: ToolOptionsGrid(minimumWidth: 170) { operationPicker(["解析", "编码", "解码"]) }
        case .html: ToolOptionsGrid(minimumWidth: 170) { operationPicker(["转义", "还原"]) }
        case .lines: ToolOptionsGrid(minimumWidth: 170) { operationPicker(["去重", "排序", "倒序", "去空行", "去首尾空格", "大写", "小写"]) }
        case .regex:
            ToolSetting("正则表达式") { TextField("输入 ICU 正则表达式", text: $model.auxiliary).textFieldStyle(.roundedBorder) }
            ToolOptionsGrid(minimumWidth: 170) {
                operationPicker(["匹配", "替换"])
                ToolSetting("匹配选项") { Toggle("忽略大小写", isOn: $model.flag).frame(minHeight: 22, alignment: .leading) }
            }
            if model.operation == "替换" { ToolSetting("替换为") { TextField("支持 $1、$2 捕获组", text: $model.secondary).textFieldStyle(.roundedBorder) } }
        case .checksum: ToolOptionsGrid(minimumWidth: 170) { encodingPicker("输入编码", $model.source) }
        case .number:
            ToolOptionsGrid(minimumWidth: 170) {
                ToolSetting("输入进制") { Picker("输入进制", selection: $model.radix) { Text("二进制").tag(2); Text("八进制").tag(8); Text("十进制").tag(10); Text("十六进制").tag(16) }.labelsHidden() }
            }
        case .uuid:
            ToolOptionsGrid(minimumWidth: 170) {
                ToolSetting("生成数量 · 1…1000") { TextField("5", text: $model.count).textFieldStyle(.roundedBorder) }
                ToolSetting("格式") { Toggle("大写字母", isOn: $model.flag).frame(minHeight: 22, alignment: .leading) }
            }
        default: EmptyView()
        }
    }

    private func operationPicker(_ values: [String], title: String = "操作") -> some View {
        ToolSetting(title) { Picker(title, selection: $model.operation) { ForEach(values, id: \.self) { Text($0).tag($0) } }.labelsHidden() }
    }
    private func encodingPicker(_ title: String, _ binding: Binding<DataEncoding>) -> some View {
        ToolSetting(title) { Picker(title, selection: binding) { ForEach(DataEncoding.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden() }
    }
    private var binaryOutput: some View {
        ToolSetting("输出编码") { Picker("输出编码", selection: $model.target) { Text("HEX").tag(DataEncoding.hex); Text("Base64").tag(DataEncoding.base64) }.labelsHidden() }
    }
}

// Each row shares the available width between its actual controls, including an incomplete final row.
private struct ToolOptionsGrid: Layout {
    var minimumWidth: CGFloat
    var spacing: CGFloat = 14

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

private struct ToolSetting<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
