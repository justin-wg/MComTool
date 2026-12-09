import SwiftUI
import Combine
import UniformTypeIdentifiers
import MComCore

@MainActor
final class AppStore: ObservableObject {
    @Published var sessions: [DebugSession] = []
    @Published var selection: Destination? = .home
    @Published var favorites: Set<DeveloperTool> = [] { didSet { UserDefaults.standard.set(favorites.map(\.rawValue), forKey: "favorites") } }
    @Published var search = ""
    @Published var notice: String?
    private var subscriptions: [UUID: AnyCancellable] = [:]
    private var toolModels: [DeveloperTool: ToolModel] = [:]
    lazy var propertyListTools = PropertyListToolModel()
    lazy var bundleTools = BundleToolModel()
    lazy var portTools = PortProcessToolModel()
    lazy var videoTools = MediaToolModel(video: true)
    lazy var audioTools = MediaToolModel(video: false)
    lazy var imageTools = ImageToolModel()
    lazy var qrCodeTools = QRCodeToolModel()
    lazy var fileHashTools = FileHashToolModel()
    lazy var hexFileTools = HexFileToolModel()
    lazy var bonjourTools = BonjourToolModel()
    lazy var objectGeneratorTools = ObjectGeneratorToolModel()
    lazy var batchFileTools = BatchFileToolModel()
    lazy var aesTools = AESAdvancedToolModel()
    lazy var speedTestTools = SpeedTestToolModel()
    lazy var documentConvertTools = DocumentConvertToolModel()
    var selectedSession: DebugSession? { if case .session(let id) = selection { return sessions.first { $0.id == id } }; return nil }
    init() {
        favorites = Set((UserDefaults.standard.stringArray(forKey: "favorites") ?? ["hash", "formatter", "date", "subnet"]).compactMap(DeveloperTool.init(rawValue:)))
        if let data = UserDefaults.standard.data(forKey: "sessions.v1"), let configs = try? JSONDecoder().decode([SessionConfiguration].self, from: data) {
            for config in configs { attach(DebugSession(config: config)) }
        } else {
            for kind in ProtocolKind.allCases { attach(DebugSession(config: SessionConfiguration(kind: kind))) }
        }
    }
    func add(_ kind: ProtocolKind) { let session = DebugSession(config: SessionConfiguration(kind: kind)); attach(session); selection = .session(session.id); persist() }
    func addBonjourSession(kind: ProtocolKind, host: String, port: UInt16, name: String, tls: Bool) {
        var config = SessionConfiguration(kind: kind, name: "\(name) · \(kind.rawValue)")
        config.host = host; config.port = String(port); config.tls = tls
        let session = DebugSession(config: config); attach(session); selection = .session(session.id); persist()
    }
    func duplicate(_ session: DebugSession) { var config = session.config; config.id = UUID(); config.name += " 副本"; let copy = DebugSession(config: config); attach(copy); selection = .session(copy.id); persist() }
    func remove(_ session: DebugSession) { session.disconnect(); subscriptions[session.id] = nil; sessions.removeAll { $0.id == session.id }; if selection == .session(session.id) { selection = .home }; persist() }
    func toggleFavorite(_ tool: DeveloperTool) { if favorites.contains(tool) { favorites.remove(tool) } else { favorites.insert(tool) } }
    func model(for tool: DeveloperTool) -> ToolModel { if let model = toolModels[tool] { return model }; let model = ToolModel(tool: tool); toolModels[tool] = model; return model }
    private func attach(_ session: DebugSession) {
        sessions.append(session)
        subscriptions[session.id] = session.$config.dropFirst().debounce(for: .milliseconds(400), scheduler: RunLoop.main).sink { [weak self] _ in self?.persist() }
    }
    func persist() { if let data = try? JSONEncoder().encode(sessions.map(\.config)) { UserDefaults.standard.set(data, forKey: "sessions.v1") } }
    func shutdown() { videoTools.cancel(); audioTools.cancel(); bonjourTools.stop(); qrCodeTools.cancelCapture(restoreWindow: false); batchFileTools.cancel(); aesTools.cancel(); speedTestTools.shutdown(); documentConvertTools.cancel(); persist(); sessions.forEach { $0.disconnect() } }
    func exportProfiles() { do { let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; try FileActions.save(try encoder.encode(sessions.map(\.config)), name: "MComTool-connections.json", type: .json) } catch { notice = error.localizedDescription } }
    func importProfiles() {
        do {
            guard let data = try FileActions.open(types: [.json]) else { return }
            let configurations = try JSONDecoder().decode([SessionConfiguration].self, from: data)
            guard configurations.count <= 100 else { throw ToolError.invalid("一次最多导入 100 个会话") }
            for var config in configurations { config.id = UUID(); attach(DebugSession(config: config)) }; persist(); notice = "已导入 \(configurations.count) 个连接配置"
        } catch { notice = error.localizedDescription }
    }
}

@MainActor
enum FileActions {
    static func open(types: [UTType] = [.data], limit: Int = 4 * 1024 * 1024) throws -> Data? {
        let panel = NSOpenPanel(); panel.allowedContentTypes = types; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= limit else { throw ToolError.invalid("文件超过 \(limit / 1024 / 1024) MB 上限") }; return try Data(contentsOf: url)
    }
    static func save(_ data: Data, name: String, type: UTType = .plainText) throws {
        let panel = NSSavePanel(); panel.nameFieldStringValue = name; panel.allowedContentTypes = [type]
        guard panel.runModal() == .OK, let url = panel.url else { return }; try data.write(to: url, options: .atomic)
    }
    static func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
}
