<p align="center"><img src="docs/app-icon.png" width="88" alt="MComTool 图标"></p>
<h1 align="center">MComTool</h1>
<p align="center">在一个 macOS 原生工作台里连接设备、收发报文、检查数据。</p>
<p align="center"><a href="README.md">English</a> · <strong>简体中文</strong></p>
<p align="center">
  <img alt="支持 macOS 13 及以上版本" src="https://img.shields.io/badge/macOS-13%2B-334155">
  <img alt="SwiftUI 与 AppKit" src="https://img.shields.io/badge/SwiftUI-AppKit-167589">
  <a href="LICENSE"><img alt="GPLv3 许可证" src="https://img.shields.io/badge/license-GPLv3-3465a4"></a>
</p>
<p align="center"><a href="https://github.com/justin-wg/MComTool/releases/latest">下载最新版</a> · <a href="#主要功能">主要功能</a> · <a href="#文本差异比较">文本差异比较</a> · <a href="#构建与运行">构建与运行</a> · <a href="docs/guide.zh-CN.md">详细手册</a></p>

![中文工作台中的五种协议入口、收藏工具和分类目录](docs/screenshots/zh-CN/workspace.png)

## 安装与更新

从 [GitHub Releases](https://github.com/justin-wg/MComTool/releases/latest) 下载 `MComTool-macOS-arm64.zip`（Apple Silicon，macOS 13 或以上），解压并将 MComTool 拖入“应用程序”。发布包使用本地签名，未经 Apple 公证。

从 1.3.3 起，应用启动时每天最多自动检查一次新的稳定版。也可以随时选择 **MComTool → 检查更新…**。发现新版后，点击 **下载更新**，退出应用，再用解压出的新版替换旧版。可在设置中关闭自动检查。

## 主要功能

- **五种协议，可同时调试。** 建立 TCP 客户端或多客户端服务端、收发 UDP 数据报和串口字节、轮询 Modbus RTU 寄存器，也可以通过 MQTT 3.1.1 订阅和发布消息。切换工具后，各会话继续通信。
- **边收发，边检查。** 以 HEX 或文本查看收发记录，保存常用指令，结束后导出会话日志。
- **36 个开发工具。** 格式化 JSON、XML 和 TOML，检查 HTTP 响应，校验文件哈希，识别二维码，计算子网，或从样本数据生成对象模型。常用工具可点亮右上角星标，固定到工作台。
- **按任务浏览。** 在工具目录中筛选网络、文本、文件等分类，或从侧栏按名称搜索。已有通信会话随时可以从侧栏切回。

## 文本差异比较

打开**文本差异比较**，直接点击**比较**即可试用内置示例。左右两栏对齐原文和新文本，红色标记删除，绿色标记新增，行内高亮指出修改的字符。使用上下箭头可跳转到下一处或上一处差异。

![中文文本差异比较窗口，展示设备配置中的删除、新增和行内修改](docs/screenshots/zh-CN/text-diff.png)

## 构建与运行

在 macOS 13 或更高版本上，安装含 Swift 5.9 或更高版本的 Xcode 工具链后运行以下命令。

```sh
git clone https://github.com/justin-wg/MComTool.git
cd MComTool
./scripts/build-app.sh
open dist/MComTool.app
```

脚本会按当前 Mac 的架构构建应用并在本地签名。运行 `./scripts/test.sh` 可执行核心功能和本机通信测试。

| 快捷键 | 操作 |
| --- | --- |
| ⌘F | 搜索工具和会话 |
| ⌘0 | 返回工作台 |
| ⌘K | 连接或断开当前会话 |
| ⌘Return | 运行当前工具或发送数据 |

工作台、工具目录和文本差异比较支持简体中文与英文，部分专用工具控件及诊断信息使用中文。打包后的应用启动时会读取 macOS 的应用首选语言。各协议的配置方法、文件限制及更多示例见[详细手册](docs/guide.zh-CN.md)。

### 发布后续版本

在 `Resources/Info.plist` 更新版本号和构建号，运行 `./scripts/test.sh`，然后在 Apple Silicon Mac 上执行 `./scripts/package-release.sh`。脚本会输出 ZIP 的 SHA-256 校验值。推送源码后，为该提交创建 GitHub Release，标签使用与应用版本一致的 `v主版本.次版本.修订号`。上传 `dist/MComTool-macOS-arm64.zip` 并发布为最新稳定版，应用内检查和说明页的下载入口就会跟随该版本。

## 许可证

MComTool 采用 GNU 通用公共许可证第 3 版。[阅读许可证全文](LICENSE)。
