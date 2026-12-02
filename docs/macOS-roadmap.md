# macOS 工具扩展建议

当前 1.3.2 版本共 36 个工具入口。plist / 应用包、端口与进程、图片 / 二维码、Bonjour、文件哈希及 HEX 查看已落地；另增加多语言对象类生成和批量文件处理。颜色支持数码测色计风格的实时小浮窗，移动鼠标显示色值，空格锁色 / 快捷复制 / 3 秒延迟取色；新增网络测速、图片格式扩展、文档转换与 AES 模式 / 填充选项；二维码支持框选截图识别，文本差异比较采用并排高亮。后续优先选择能与通信调试串联、能离线处理、范围容易控制的功能。

## 已实现

| 工具入口 | 分类 | 当前能力与边界 |
| --- | --- | --- |
| plist 转换 | 数据格式 | 导入 XML / binary plist，编辑 XML / JSON，校验并导出 XML、binary plist 或 JSON。Binary 导入以带类型 JSON 编辑；Data / Date 使用显式类型标签以保留类型与日期小数精度（XML 日期为秒精度），JSON null 会报错；文件导入上限 8 MB，转换后的可编辑文本上限 32 MB。[Foundation](https://developer.apple.com/documentation/foundation/propertylistserialization) |
| 应用包检查 | 系统与应用 | 查看 .app 的 Bundle ID、版本、主可执行文件架构、Info.plist、静态代码签名和 entitlements。使用 Security 检查本地代码签名；有效签名不代表通过 Gatekeeper 或已获 Apple 公证。[Security](https://developer.apple.com/documentation/security/signing-information-dictionary-keys) |
| 端口与进程 | 系统与应用 | 手动刷新本机 TCP / UDP 快照，查看监听或连接、PID、进程与地址，筛选、复制和导出 TSV。使用系统 lsof，只读查询；可见范围随当前用户权限变化，不结束进程或申请管理员权限。[lsof](https://github.com/lsof-org/lsof/blob/master/docs/index.md) |
| 图片处理 | 图像与设计 | 文件选择/拖入、预览、格式/尺寸/大小/元数据，最长边缩放、PNG / JPEG / BMP / TIFF / GIF / HEIC / ICO 导出、压缩质量、清除 EXIF/GPS、Base64 / Data URI。输入上限 50 MB / 1 亿像素，输出上限 3200 万像素；只处理第一帧，Base64 上限 10 MB。[Image I/O](https://developer.apple.com/documentation/imageio) |
| 二维码 | 图像与设计 | 文本或 URL 生成、L/M/Q/H 纠错等级、整数像素缩放、白色静区、PNG 导出；导入图片或框选截图识别所有可解码二维码、复制或重新生成。截图需要屏幕录制权限。内容上限 2000 个 UTF-8 字节，实际容量受纠错等级影响。[Core Image](https://developer.apple.com/documentation/coreimage/ciqrcodegenerator)、[Vision](https://developer.apple.com/documentation/vision/vndetectbarcodesrequest) |
| Bonjour 设备发现 | 网络工具 | 常见或自定义服务类型发现，查看主机、IPv4 / IPv6 地址、端口、接口、TXT；按服务类型创建 TCP / UDP 会话，MQTT 服务另可创建 MQTT 会话。首次授权后可“重新发现”。仅发现设备发布的 Bonjour 服务，不扫描任意 IP；受局域网、组播和本地网络权限影响，最多保留 512 个服务。[NWBrowser](https://developer.apple.com/documentation/network/nwbrowser)、[本地网络访问](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy) |
| 文件哈希与校验 | 文件与数据 | 多文件 MD5 / SHA-1/256/384/512、分块读取、进度、取消、期望摘要比较、CSV 清单；不把整个大文件载入内存，读取时检查文件变化。[CryptoKit 增量哈希](https://developer.apple.com/documentation/cryptokit/sha256/update(bufferpointer:)) |
| 文件 HEX 查看 | 文件与数据 | 只读分页，偏移 / HEX / ASCII，十进制或 0x 偏移跳转、字节选择、复制 HEX、导出当前页和原始区间。每页最多 128 行，每行 16 字节；单次原始区间导出最多 1 MiB。 |
| 对象类生成 | 数据格式 | JSON / XML / TOML 样本生成 Swift Codable、TypeScript、Kotlin、Java、C#、Go、Python 模型；支持嵌套结构、对象数组、缺失字段和可空类型。无法由样本推断的内容会附说明。 |
| 批量文件处理 | 文件与数据 | 重命名、复制、移动，前后缀、字面替换、基础名/序号，预览路径及冲突后执行；保留扩展名、已有目标不覆盖、取消和结果清单。每批最多 10,000 个普通文件，不递归目录或跟随符号链接。 |

| 屏幕测色 | 图像与设计 | 小浮窗、实时 sRGB 单像素 HEX / RGB、放大镜、空格锁色、⌘⇧C 锁色复制、3 秒取色、继续 / 复制 / 应用。使用 ScreenCaptureKit，不接管鼠标；需要屏幕录制权限。[数码测色计交互参考](https://support.apple.com/en-in/guide/digital-color-meter/welcome/mac) |
| 网络测速 | 网络工具 | DNS / HTTPS 可达性与延迟探测、低延迟节点选择、下载 / 上传、抖动、网络接口与实际数据量；支持自定义 bytes / LibreSpeed 服务。当前国内模式需用户添加国内节点。 |
| 文档转换 | 文件与数据 | PDF 页面转图片、图片合成 PDF、PDF 文字层提取；DOC / DOCX / RTF / TXT / HTML 互转及 A4 文字 PDF。离线使用 PDFKit / CoreText / textutil，复杂 Word 布局与扫描 PDF 的 OCR 不包含。 |

文本差异比较保留编辑输入，新增“高亮对比”：左右行号对齐、红色删除与绿色新增、行内变化高亮、同步纵向滚动、上一处/下一处差异、复制与文本导出。比较输入合计最多 2 MiB，单行最多 50,000 个 UTF-16 编码单元，每侧最多 2000 行且行数乘积不超过 100 万；长行或大量修改时行内高亮使用公共前后缀处理。

分类已调整为“网络工具”和“图像与设计”，新增“文件与数据”“系统与应用”，共十类；通信会话继续作为独立主入口。未实现的工具不放入侧栏。

## 下一步可考虑

| 优先级 | 功能 | 建议第一版范围 | 分类 / 实现参考 |
| --- | --- | --- | --- |
| 1 | 证书 / PEM 检查 | 导入证书查看主体、颁发者、SAN、有效期、指纹，PEM / DER 转换，辅助 TLS 调试 | 加密与编码；Security 原生解析，不扩为证书管理器。当前 RSA 工具支持密钥 PEM，应用包页显示签名证书主体，尚没有独立证书检查工具。[Apple 证书 API](https://developer.apple.com/documentation/security/getting-certificate-values) |
| 2 | CSV / NDJSON 日志浏览 | 导入通信 CSV / JSON 日志、分页表格、字段筛选、排序和时间字段解析 | 文件与数据；可与现有 CSV 日志、哈希清单导出衔接。现有格式化工具不提供 CSV / NDJSON 表格浏览。 |
| 3 | SQLite 只读查看 | 表和索引结构、分页数据、只读查询、结果导出 | 文件与数据；明确只读打开，控制查询耗时和结果容量，避免形成完整数据库 IDE。[SQLite 打开模式](https://sqlite.org/c3ref/open.html) |
| 4 | DNS / 本机网卡信息 | 主机名解析、IPv4 / IPv6 地址、本机接口、网关和 DNS 配置查看 | 网络工具；作为 Bonjour 的补充。当前 Bonjour 只解析已发现服务，尚没有通用 DNS 查询或完整本机网络信息面板。[Network](https://developer.apple.com/documentation/network) |
| 5 | 可选 ADB 面板 | 已授权设备列表、Logcat 筛选、端口转发、文件拉取 | 系统与应用；使用用户已有 Platform Tools，明确显示设备调试授权与依赖状态，不自动安装。[ADB 官方文档](https://developer.android.com/tools/adb) |

优先补证书检查和 CSV / NDJSON 浏览，能直接帮助 TLS 与通信日志排查；SQLite 和 ADB 可以作为后续独立工具。上述“下一步”内容均未实现。
