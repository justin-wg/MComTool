import SwiftUI
import MComCore

enum ProtocolKind: String, CaseIterable, Codable, Identifiable {
    case tcp = "TCP", udp = "UDP", serial = "串口", modbus = "Modbus RTU", mqtt = "MQTT"
    var id: String { rawValue }
    var icon: String { switch self { case .tcp: return "network"; case .udp: return "paperplane"; case .serial: return "cable.connector"; case .modbus: return "cpu"; case .mqtt: return "antenna.radiowaves.left.and.right" } }
    var color: Color { switch self { case .tcp: return .blue; case .udp: return .cyan; case .serial: return .orange; case .modbus: return .purple; case .mqtt: return .green } }
    var description: String { L10n.text(descriptionKey) }
    private var descriptionKey: String { switch self { case .tcp: return "客户端与多连接服务端"; case .udp: return "数据报、监听与广播"; case .serial: return "串口参数与原始字节收发"; case .modbus: return "RTU 主站、寄存器与线圈"; case .mqtt: return "主题订阅与 QoS 消息发布" } }
}

struct SavedCommand: Identifiable, Codable { var id = UUID(); var name: String; var text: String; var encoding: DataEncoding }
struct Subscription: Identifiable, Codable { var topic: String; var qos: UInt8; var id: String { topic } }
struct SessionConfiguration: Identifiable, Codable {
    var id = UUID(), name: String, kind: ProtocolKind
    var displayName: String {
        guard name == "\(kind.rawValue) 会话" else { return name }
        return String(format: L10n.text("%@ 会话"), L10n.text(kind.rawValue))
    }
    var host = "127.0.0.1", port = "9000", localHost = "0.0.0.0", localPort = "9001", server = false, tls = false, broadcast = false
    var serialPath = "", baud = "9600", dataBits = 8, stopBits = 1, parity = "None", flow = "None", dtr = true, rts = true
    var clientID = "mcom-\(UUID().uuidString.prefix(8))", username = "", keepAlive = "60", publishTopic = "mcom/test", subscribeTopic = "mcom/#", qos: UInt8 = 0, retain = false
    var willTopic = "", willPayload = "", willRetain = false, subscriptions: [Subscription] = []
    var sendText = "", sendEncoding: DataEncoding = .utf8, receiveEncoding: DataEncoding = .hex, ending: LineEnding = .none, escapes = false, appendCRC = false
    var interval = "1000", reconnect = false, echo = false, commands: [SavedCommand] = []
    var modbusUnit = "1", modbusFunction: ModbusFunction = .readHolding, modbusAddress = "0", modbusQuantity = "10", modbusValues = "", timeout = "1000"
    init(kind: ProtocolKind, name: String? = nil) {
        self.kind = kind; self.name = name ?? "\(kind.rawValue) 会话"
        if kind == .mqtt { port = "1883" }; if kind == .serial || kind == .modbus { serialPath = SerialTransport.ports().first ?? ""; receiveEncoding = .hex }
        if kind == .modbus { sendEncoding = .hex }
    }
}
enum LogDirection: String, CaseIterable { case rx = "RX", tx = "TX", info = "INFO", error = "ERR"
    var color: Color { switch self { case .rx: return .green; case .tx: return .blue; case .info: return .secondary; case .error: return .red } }
}
struct TrafficEntry: Identifiable {
    let id: UInt64, time: Date, direction: LogDirection, data: Data, detail: String
    let delta: TimeInterval
    static let clock: DateFormatter = { let formatter = DateFormatter(); formatter.dateFormat = "HH:mm:ss.SSS"; return formatter }()
    var timestamp: String { Self.clock.string(from: time) }
}
struct RegisterValue: Identifiable { let address: Int, value: UInt16; var id: Int { address } }

enum ToolCategory: String, CaseIterable, Identifiable {
    case crypto = "加密与编码", format = "数据格式", colors = "图像与设计", media = "音视频", time = "日期与时间", web = "Web 开发", network = "网络工具", text = "文本处理", hardware = "硬件辅助", files = "文件与数据", system = "系统与应用"
    var id: String { rawValue }
    var icon: String { switch self { case .crypto: return "lock.shield"; case .format: return "curlybraces"; case .colors: return "paintpalette"; case .media: return "film.stack"; case .time: return "clock"; case .web: return "globe"; case .network: return "network"; case .text: return "text.alignleft"; case .hardware: return "cpu"; case .files: return "doc.richtext"; case .system: return "macwindow" } }
    var color: Color { switch self { case .crypto: return .indigo; case .format: return .blue; case .colors: return .pink; case .media: return .indigo; case .time: return .orange; case .web: return .cyan; case .network: return .teal; case .text: return .purple; case .hardware: return .green; case .files: return .orange; case .system: return .mint } }
}
enum DeveloperTool: String, CaseIterable, Identifiable {
    case hash, aes, rsa, encoding, random, formatter, jsonPointer, color, date, duration, http, status, url, jwt, html, subnet, address, diff, statistics, lines, regex, checksum, number, uuid, plist, bundle, ports, image, qrCode, bonjour, fileHash, hexFile, objectGenerator, batchFiles, speedTest, documentConvert, video, audio
    var id: String { rawValue }
    var title: String { L10n.text(titleKey) }
    private var titleKey: String {
        switch self {
        case .video: return "视频处理"
        case .audio: return "音频处理"
        case .hash: return "哈希 / HMAC"; case .aes: return "AES 加解密"; case .rsa: return "RSA 密钥与签名"; case .encoding: return "编码转换"; case .random: return "随机数与密码"
        case .formatter: return "JSON / XML / TOML"; case .jsonPointer: return "JSON 路径提取"; case .color: return "颜色选择与配色"; case .date: return "日期与时间戳"; case .duration: return "时间差计算"
        case .http: return "HTTP 请求"; case .status: return "HTTP 状态码"; case .url: return "URL 解析与编码"; case .jwt: return "JWT 解码"; case .html: return "HTML 实体转换"
        case .subnet: return "IPv4 子网计算"; case .address: return "IP 地址转换"; case .diff: return "文本差异比较"; case .statistics: return "文本统计"; case .lines: return "文本与行处理"; case .regex: return "正则表达式"
        case .checksum: return "CRC / LRC 校验"; case .number: return "进制与字节序"; case .uuid: return "UUID 生成"
        case .plist: return "plist 转换"; case .bundle: return "应用包检查"; case .ports: return "端口与进程"
        case .image: return "图片处理"; case .qrCode: return "二维码"; case .bonjour: return "Bonjour 设备发现"
        case .fileHash: return "文件哈希与校验"; case .hexFile: return "文件 HEX 查看"
        case .objectGenerator: return "对象类生成"; case .batchFiles: return "批量文件处理"
        case .speedTest: return "网络测速"; case .documentConvert: return "文档转换"
        }
    }
    var category: ToolCategory {
        switch self {
        case .video, .audio: return .media
        case .hash, .aes, .rsa, .encoding, .random, .uuid: return .crypto
        case .formatter, .jsonPointer, .plist, .objectGenerator: return .format
        case .color, .image, .qrCode: return .colors
        case .date, .duration: return .time
        case .http, .status, .url, .jwt, .html: return .web
        case .subnet, .address, .bonjour, .speedTest: return .network
        case .diff, .statistics, .lines, .regex: return .text
        case .checksum, .number: return .hardware
        case .fileHash, .hexFile, .batchFiles, .documentConvert: return .files
        case .bundle, .ports: return .system
        }
    }
    var icon: String {
        switch self {
        case .video: return "film"
        case .audio: return "waveform"
        case .image: return "photo"
        case .qrCode: return "qrcode"
        case .bundle: return "shippingbox"
        case .ports: return "point.3.connected.trianglepath.dotted"
        case .bonjour: return "antenna.radiowaves.left.and.right"
        case .fileHash: return "doc.badge.gearshape"
        case .hexFile: return "number.square"
        case .objectGenerator: return "chevron.left.forwardslash.chevron.right"
        case .batchFiles: return "folder.badge.gearshape"
        case .speedTest: return "speedometer"
        case .documentConvert: return "doc.on.doc"
        default: return category.icon
        }
    }
    var description: String { L10n.text(descriptionKey) }
    private var descriptionKey: String {
        switch self {
        case .video: return "视频信息、裁切、Logo、音轨提取与替换、转码压缩"
        case .audio: return "音频信息、片段裁切、格式转换、采样率与声道"
        case .hash: return "MD5、SHA 系列与 HMAC · 本地计算"
        case .aes: return "GCM / CBC / ECB / CTR / CFB / OFB · 填充与 IV"
        case .rsa: return "生成 PEM 密钥、OAEP 加解密与 PSS 签名"
        case .encoding: return "UTF-8、HEX、ASCII、Base64 等互相转换"
        case .random: return "系统安全随机源 · 随机字节与密码"
        case .formatter: return "格式化、压缩、校验与跨格式转换"
        case .jsonPointer: return "使用 JSON Pointer 定位嵌套数据"
        case .color: return "实时屏幕测色、色值转换、配色与对比度"
        case .date: return "ISO 8601 / ISO 9075 / Unix / UTC"
        case .duration: return "跨时区时间点的间隔"
        case .http: return "发送 HTTP 请求，检查状态、响应头与数据"
        case .status: return "查询常用 HTTP 状态码及其含义"
        case .url: return "URL 结构、查询参数与百分号编码"
        case .jwt: return "解码 Header 和 Payload（不验证签名）"
        case .html: return "HTML 常用实体与数字实体转义"
        case .subnet: return "CIDR、掩码、网络地址与主机范围"
        case .address: return "IPv4 与十进制、十六进制地址互转"
        case .diff: return "并排对比、行号对齐与行内差异高亮"
        case .statistics: return "字符、字节、单词与行数"
        case .lines: return "去重、排序、去空行与大小写转换"
        case .regex: return "匹配、捕获组与替换 · ICU 正则"
        case .checksum: return "Modbus CRC-16、CRC-32、SUM、XOR、LRC"
        case .number: return "2 / 8 / 10 / 16 进制与大小端"
        case .uuid: return "批量生成 UUID v4"
        case .plist: return "XML / binary plist、JSON 转换与校验"
        case .bundle: return "Bundle 信息、架构、签名与权限声明"
        case .ports: return "TCP / UDP 端口占用、PID 与连接查询"
        case .image: return "PNG / JPEG / ICO 等格式转换、压缩与缩放"
        case .qrCode: return "生成二维码、导出 PNG、图片与框选截图识别"
        case .bonjour: return "发现局域网服务并建立通信会话"
        case .fileHash: return "批量 MD5 / SHA、流式计算与摘要校验"
        case .hexFile: return "分页查看原始字节、偏移跳转与导出"
        case .objectGenerator: return "JSON / XML / TOML 生成多语言对象模型"
        case .batchFiles: return "批量重命名、复制与移动 · 预览后执行"
        case .speedTest: return "自动探测可用节点、延迟、下载与上传速度"
        case .documentConvert: return "PDF、Word、图片与文本格式本地转换"
        }
    }
}
enum Destination: Hashable { case home, session(UUID), tool(DeveloperTool) }
