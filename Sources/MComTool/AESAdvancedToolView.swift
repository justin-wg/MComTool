import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MComCore

enum AESAdvancedMode: String, CaseIterable, Identifiable, Sendable {
    case gcm = "GCM", cbc = "CBC", ecb = "ECB", ctr = "CTR", cfb = "CFB128", ofb = "OFB"
    var id: String { rawValue }
    var blockMode: AESBlockMode? { switch self { case .gcm: return nil; case .cbc: return .cbc; case .ecb: return .ecb; case .ctr: return .ctr; case .cfb: return .cfb; case .ofb: return .ofb } }
}

private struct AESAdvancedSnapshot: Equatable, Sendable {
    let input: String, key: String, iv: String, aad: String, originalLength: String
    let source: String, target: String, keyEncoding: String, ivEncoding: String, aadEncoding: String
    let mode: AESAdvancedMode, padding: AESBlockPadding, ctrWidth: AESCTRWidth
    let decrypt: Bool
}
private struct AESAdvancedResult: Sendable { let data: Data, text: String, iv: String, tag: String, metadata: String, notice: String?; let inputLength: Int }

private enum AESAdvancedWorker {
    static func run(_ snapshot: AESAdvancedSnapshot) throws -> AESAdvancedResult {
        try Task.checkCancellation()
        guard snapshot.input.utf8.count <= 64 * 1024 * 1024, snapshot.key.utf8.count <= 4096,
              snapshot.iv.utf8.count <= 4096, snapshot.aad.utf8.count <= 4 * 1024 * 1024 else { throw ToolError.invalid("AES 输入文本超过限制；数据最大 16 MiB，密钥及 IV 文本最大 4 KiB，AAD 文本最大 4 MiB") }
        let source = DataEncoding(rawValue: snapshot.source) ?? .hex, target = DataEncoding(rawValue: snapshot.target) ?? .hex
        let key = try (DataEncoding(rawValue: snapshot.keyEncoding) ?? .hex).encode(snapshot.key)
        let input = try source.encode(snapshot.input)
        let overhead = snapshot.decrypt ? (snapshot.mode == .gcm ? 28 : (snapshot.mode.blockMode?.usesPadding == true && [.pkcs7, .pkcs5].contains(snapshot.padding) ? 16 : 0)) : 0
        guard input.count <= AESBlockTools.inputLimit + overhead else { throw ToolError.invalid("AES 输入数据上限为 16 MiB（解密额外允许 nonce / tag 或填充开销）") }
        let output: Data, usedIV: String, tag: String
        if snapshot.mode == .gcm {
            if snapshot.decrypt { guard input.count >= 28 else { throw ToolError.invalid("GCM 合并输入至少需要 28 字节：12 字节 nonce + 密文 + 16 字节认证 tag") } }
            let aad = try (DataEncoding(rawValue: snapshot.aadEncoding) ?? .utf8).encode(snapshot.aad)
            guard aad.count <= 1024 * 1024 else { throw ToolError.invalid("GCM AAD 上限为 1 MiB") }
            do { output = try CryptoTools.aes(input, key: key, decrypt: snapshot.decrypt, aad: aad) }
            catch is CancellationError { throw CancellationError() }
            catch let error as ToolError { throw error }
            catch { throw ToolError.invalid(snapshot.decrypt ? "GCM 认证解密失败：请核对密钥、AAD，以及包含 nonce 和 tag 的完整密文" : "GCM 加密失败：\(error.localizedDescription)") }
            let combined = snapshot.decrypt ? input : output
            usedIV = Data(combined.prefix(12)).hexString; tag = Data(combined.suffix(16)).hexString
        } else {
            guard let mode = snapshot.mode.blockMode else { throw ToolError.invalid("AES 模式无效") }
            let iv = mode.usesIV ? try (DataEncoding(rawValue: snapshot.ivEncoding) ?? .hex).encode(snapshot.iv) : Data()
            let originalLength: Int?
            if snapshot.decrypt && snapshot.padding == .zero && !snapshot.originalLength.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let count = Int(snapshot.originalLength.trimmingCharacters(in: .whitespacesAndNewlines)), count >= 0 else { throw ToolError.invalid("原始字节长度需要是非负整数") }
                originalLength = count
            } else { originalLength = nil }
            output = try AESBlockTools.crypt(input, key: key, iv: iv, mode: mode, padding: mode.usesPadding ? snapshot.padding : .none,
                                             decrypt: snapshot.decrypt, ctrWidth: snapshot.ctrWidth, originalLength: originalLength)
            usedIV = iv.hexString; tag = ""
        }
        try Task.checkCancellation()
        let text = target.decode(output)
        var notice: String?
        if target == .utf8, String(data: output, encoding: .utf8) == nil { notice = "结果包含非 UTF-8 字节，文本显示会包含替换字符；使用 HEX / Base64 或导出原始数据可保留完整字节。" }
        if snapshot.decrypt && snapshot.padding == .zero && snapshot.originalLength.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && snapshot.mode != .gcm {
            notice = [notice, "未指定原始字节长度，已完整保留解密结果，包括末尾零字节。"].compactMap { $0 }.joined(separator: " ")
        }
        let metadata = "\(snapshot.mode.rawValue) · AES-\(key.count * 8) · \(input.count.formatted()) B → \(output.count.formatted()) B" + (snapshot.mode == .gcm && !snapshot.decrypt ? " · nonce 12 B + 密文 \(max(0, output.count - 28)) B + tag 16 B" : "")
        return AESAdvancedResult(data: output, text: text, iv: usedIV, tag: tag, metadata: metadata, notice: notice, inputLength: input.count)
    }
}

@MainActor
final class AESAdvancedToolModel: ObservableObject {
    @Published var mode: AESAdvancedMode = .gcm { didSet { if mode.blockMode?.usesPadding == false { padding = .none } } }
    @Published var padding: AESBlockPadding = .pkcs7
    @Published var ctrWidth: AESCTRWidth = .bits128
    @Published var operation = "加密"
    @Published var source: DataEncoding = .utf8
    @Published var target: DataEncoding = .base64
    @Published var keyEncoding: DataEncoding = .hex
    @Published var ivEncoding: DataEncoding = .hex
    @Published var aadEncoding: DataEncoding = .utf8
    @Published var keyBits = 256
    @Published var input = "Hello, MComTool!"
    @Published var key = ""
    @Published var iv = ""
    @Published var aad = ""
    @Published var originalLength = ""
    @Published var output = ""
    @Published var usedIV = ""
    @Published var authenticationTag = ""
    @Published var metadata = ""
    @Published var notice: String?
    @Published var error: String?
    @Published var busy = false
    private var outputData: Data?
    private var completedSnapshot: AESAdvancedSnapshot?
    private var completedInputLength = 0
    private var activeWorker: Task<AESAdvancedResult, Error>?
    private var activeImport: Task<Data, Error>?
    private var snapshot: AESAdvancedSnapshot {
        AESAdvancedSnapshot(input: input, key: key, iv: iv, aad: aad, originalLength: originalLength, source: source.rawValue, target: target.rawValue,
                            keyEncoding: keyEncoding.rawValue, ivEncoding: ivEncoding.rawValue, aadEncoding: aadEncoding.rawValue,
                            mode: mode, padding: padding, ctrWidth: ctrWidth, decrypt: operation == "解密")
    }
    var canSave: Bool { outputData != nil }
    var canUseForDecrypt: Bool { outputData != nil && completedSnapshot?.decrypt == false }
    var stale: Bool { completedSnapshot != nil && completedSnapshot != snapshot }

    func run() {
        guard !busy else { return }
        let input = snapshot; busy = true; error = nil; notice = nil
        let worker = Task.detached(priority: .userInitiated) { try AESAdvancedWorker.run(input) }
        activeWorker = worker
        Task {
            do {
                let result = try await worker.value
                outputData = result.data; output = result.text; usedIV = result.iv; authenticationTag = result.tag; metadata = result.metadata; notice = result.notice
                completedSnapshot = input; completedInputLength = result.inputLength
            } catch is CancellationError { notice = "AES 操作已取消" }
            catch { self.error = error.localizedDescription }
            activeWorker = nil; busy = false
        }
    }
    func randomKey() {
        guard !busy else { return }
        do { key = try CryptoTools.randomBytes(keyBits / 8).hexString; keyEncoding = .hex } catch { self.error = error.localizedDescription }
    }
    func randomIV() {
        guard !busy, mode.blockMode?.usesIV == true else { return }
        do { iv = try CryptoTools.randomBytes(16).hexString; ivEncoding = .hex } catch { self.error = error.localizedDescription }
    }
    func example() {
        guard !busy else { return }
        mode = .cbc; padding = .none; operation = "加密"; source = .hex; target = .hex; keyEncoding = .hex; ivEncoding = .hex
        key = "2b7e151628aed2a6abf7158809cf4f3c"; iv = "000102030405060708090a0b0c0d0e0f"; input = "6bc1bee22e409f96e93d7e117393172a"; aad = ""; originalLength = ""
        run()
    }
    func useResult() {
        guard let outputData, canUseForDecrypt, !busy else { return }
        if let completedSnapshot {
            mode = completedSnapshot.mode; padding = completedSnapshot.padding; ctrWidth = completedSnapshot.ctrWidth
            key = completedSnapshot.key; keyEncoding = DataEncoding(rawValue: completedSnapshot.keyEncoding) ?? .hex
            iv = completedSnapshot.iv; ivEncoding = DataEncoding(rawValue: completedSnapshot.ivEncoding) ?? .hex
            aad = completedSnapshot.aad; aadEncoding = DataEncoding(rawValue: completedSnapshot.aadEncoding) ?? .utf8
            if completedSnapshot.padding == .zero && !completedSnapshot.decrypt { originalLength = String(completedInputLength) }
        }
        input = outputData.hexString; source = .hex; target = .utf8; operation = "解密"
    }
    func open() {
        guard !busy else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.message = "导入原始数据（最大 16 MiB）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let preferred = source; busy = true; error = nil; notice = nil
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= AESBlockTools.inputLimit + 28 else { throw ToolError.invalid("导入文件超过 16 MiB 上限") }
            let data = try Data(contentsOf: url)
            try Task.checkCancellation()
            guard data.count <= AESBlockTools.inputLimit + 28 else { throw ToolError.invalid("导入文件超过 16 MiB 上限") }
            return data
        }
        activeImport = worker
        Task {
            do {
                let data = try await worker.value
                let text = preferred.decode(data)
                if (try? preferred.encode(text)) == data { input = text }
                else { source = .hex; input = data.hexString; notice = "文件字节无法由当前输入编码无损表示，已使用 HEX 导入。" }
            } catch is CancellationError { notice = "文件导入已取消" }
            catch { self.error = error.localizedDescription }
            activeImport = nil; busy = false
        }
    }
    func cancel() { activeWorker?.cancel(); activeImport?.cancel() }
    func saveRaw() { guard let outputData else { return }; do { try FileActions.save(outputData, name: "aes-result.bin", type: .data) } catch { self.error = error.localizedDescription } }
    func saveText() { guard canSave else { return }; do { try FileActions.save(Data(output.utf8), name: "aes-result.txt") } catch { self.error = error.localizedDescription } }
}

struct AESAdvancedToolView: View {
    @ObservedObject var model: AESAdvancedToolModel
    var body: some View {
        BoundedToolWorkspace(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                WorkspacePanel(padding: 14) {
                    VStack(alignment: .leading, spacing: 12) {
                        AESOptionsGrid(minimumWidth: 160) {
                            AESSetting("模式") { Picker("模式", selection: $model.mode) { ForEach(AESAdvancedMode.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden() }
                            AESSetting("操作") { Picker("操作", selection: $model.operation) { Text("加密").tag("加密"); Text("解密").tag("解密") }.labelsHidden() }
                            encoding("输入编码", $model.source); encoding("输出编码", $model.target)
                            if model.mode.blockMode?.usesPadding == true { AESSetting("填充") { Picker("填充", selection: $model.padding) { ForEach(AESBlockPadding.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden() } }
                            if model.mode == .ctr { AESSetting("计数器") { Picker("计数器", selection: $model.ctrWidth) { ForEach(AESCTRWidth.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden() } }
                        }
                        HStack(spacing: 10) {
                            Text("密钥").frame(width: 38, alignment: .leading)
                            Picker("密钥编码", selection: $model.keyEncoding) { ForEach(DataEncoding.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().frame(width: 110)
                            TextField("16 / 24 / 32 字节密钥", text: $model.key).textFieldStyle(.roundedBorder)
                            Picker("随机密钥位数", selection: $model.keyBits) { ForEach([128, 192, 256], id: \.self) { Text("\($0) 位").tag($0) } }.labelsHidden().frame(width: 92)
                            Button("随机密钥", action: model.randomKey)
                        }
                        if model.mode.blockMode?.usesIV == true {
                            HStack(spacing: 10) {
                                Text(model.mode == .ctr ? "计数块" : "IV").frame(width: 38, alignment: .leading)
                                Picker("IV 编码", selection: $model.ivEncoding) { ForEach(DataEncoding.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().frame(width: 110)
                                TextField("必须恰好 16 字节，单独保存和传递", text: $model.iv).textFieldStyle(.roundedBorder)
                                Button("随机 IV", action: model.randomIV)
                            }
                        }
                        if model.mode == .gcm {
                            HStack(spacing: 10) {
                                Text("AAD").frame(width: 38, alignment: .leading)
                                Picker("AAD 编码", selection: $model.aadEncoding) { ForEach(DataEncoding.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().frame(width: 110)
                                TextField("附加认证数据，可留空；解密必须保持一致", text: $model.aad).textFieldStyle(.roundedBorder)
                            }
                        }
                        if model.padding == .zero && model.operation == "解密" && model.mode.blockMode?.usesPadding == true {
                            HStack { Text("原始字节长度"); TextField("可选；留空保留全部末尾零字节", text: $model.originalLength).textFieldStyle(.roundedBorder).frame(maxWidth: 330) }
                        }
                        Text(instructions).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        HStack { Button("导入原始文件", action: model.open); Button("NIST 示例", action: model.example); Spacer(); if model.busy { ProgressView().controlSize(.small) }; Button(model.operation, action: model.run).buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command) }
                    }.disabled(model.busy)
                }
                if let error = model.error { SystemToolNotice(text: error, isError: true) { model.error = nil } }
                if let notice = model.notice { SystemToolNotice(text: notice) }
                if model.stale { SystemToolNotice(text: "当前结果来自上一次操作；输入或选项已更改，请重新执行以更新结果。") }
                if model.busy { HStack { Text("正在处理…").font(.caption).foregroundStyle(.secondary); Spacer(); Button("取消", action: model.cancel) } }
            }
        } workspace: {
            HSplitView {
                WorkspacePanel(padding: 0) {
                    VStack(spacing: 0) {
                        HStack { Text("输入").font(.headline); Spacer(); Text("\(model.source.rawValue)").font(.caption).foregroundStyle(.secondary); Button { model.input = "" } label: { Image(systemName: "trash") }.disabled(model.busy).help("清空输入") }.padding(12)
                        Divider(); CodeEditor(text: $model.input, editable: !model.busy).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(minWidth: 270, maxWidth: .infinity, maxHeight: .infinity)
                WorkspacePanel(padding: 0) {
                    VStack(spacing: 0) {
                        HStack {
                            Text("结果").font(.headline); Spacer(minLength: 8)
                            Button("作为解密输入", action: model.useResult).disabled(!model.canUseForDecrypt || model.busy)
                            CopyFeedbackButton(text: model.output, iconOnly: true)
                            Menu { Button("原始字节 .bin", action: model.saveRaw); Button("编码文本 .txt", action: model.saveText) } label: { Image(systemName: "square.and.arrow.up") }.menuStyle(.borderlessButton).fixedSize().disabled(!model.canSave || model.busy).help("导出结果")
                        }.padding(12)
                        Divider(); CodeEditor(text: Binding(get: { model.output }, set: { _ in }), editable: false).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 10) {
                if !model.usedIV.isEmpty {
                    HStack { Text(model.authenticationTag.isEmpty ? "使用的 IV / 计数块" : "GCM nonce").font(.caption); Text(model.usedIV).font(.system(.caption, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true); CopyFeedbackButton(text: model.usedIV, iconOnly: true); Spacer() }.foregroundStyle(.secondary)
                }
                if !model.authenticationTag.isEmpty { HStack { Text("GCM tag").font(.caption); Text(model.authenticationTag).font(.system(.caption, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true); CopyFeedbackButton(text: model.authenticationTag, iconOnly: true); Spacer() }.foregroundStyle(.secondary) }
                Text(model.metadata.isEmpty ? "本机系统加密库处理 · AES-128 / 192 / 256 · 数据上限 16 MiB" : model.metadata).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private var instructions: String {
        switch model.mode {
        case .gcm: return "GCM 加密自动生成 12 字节随机 nonce；结果为 nonce + 密文 + 16 字节认证 tag。解密直接输入完整结果，使用同一密钥和 AAD。"
        case .ecb: return "ECB 不使用 IV。PKCS7 自动按 16 字节块填充，AES 场景下 PKCS5 选项是兼容 PKCS7 的别名。NoPadding 要求长度按 16 字节对齐。" + zeroNote
        case .cbc: return "CBC 需要恰好 16 字节 IV，结果仅包含密文，IV 单独显示并需保存。PKCS7 按 16 字节填充；AES 场景下 PKCS5 是 PKCS7 兼容别名。NoPadding 要求块对齐。" + zeroNote
        case .ctr: return "CTR 不填充，可处理任意长度。初始计数块为 16 字节，选择全 128 位或低 32 位大端递增；低 32 位溢出回绕时前 12 字节保持不变。结果仅包含密文，计数块单独保存。"
        case .cfb: return "CFB128 使用 128 位反馈段和 16 字节 IV，无需填充，可处理任意长度。结果仅包含密文，IV 单独保存。"
        case .ofb: return "OFB 需要 16 字节 IV，无需填充，可处理任意长度。结果仅包含密文，IV 单独保存。"
        }
    }
    private var zeroNote: String { model.padding == .zero ? " ZeroPadding 仅补足不足一块的零；原始长度无法从末尾零推断，解密留空原长会保留全部字节，填写后才校验并移除填充。" : "" }
    private func encoding(_ title: String, _ binding: Binding<DataEncoding>) -> some View {
        AESSetting(title) { Picker(title, selection: binding) { ForEach(DataEncoding.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden() }
    }
}

private struct AESOptionsGrid: Layout {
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

private struct AESSetting<Content: View>: View {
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
