import AppKit
import MComCore

@MainActor
final class UpdateChecker: ObservableObject {
    static let automaticKey = "automaticallyCheckForUpdates"
    static var installedVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    @Published private(set) var checking = false
    private let lastCheckKey = "lastReleaseCheck"
    private var manualResultRequested = false

    func check(automatically: Bool = false) async {
        guard let installed = Self.installedVersion else {
            if !automatically { show(L10n.text("请从打包的 MComTool.app 中检查更新。")) }
            return
        }
        if automatically {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: Self.automaticKey) as? Bool ?? true else { return }
            if let last = defaults.object(forKey: lastCheckKey) as? Date,
               Date().timeIntervalSince(last) < 86400 { return }
        } else {
            manualResultRequested = true
        }
        guard !checking else { return }
        checking = true
        UserDefaults.standard.set(Date(), forKey: lastCheckKey)
        defer { checking = false; manualResultRequested = false }

        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        do {
            var request = URLRequest(url: GitHubRelease.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            let update = try release.update(for: installed, architecture: architecture)
            if let update {
                let alert = NSAlert()
                alert.messageText = String(format: L10n.text("MComTool %@ 可供下载"), update.version)
                alert.informativeText = String(format: L10n.text("当前版本为 %@。下载后请退出 MComTool，打开 DMG，将新版拖入“应用程序”并选择替换。"), installed)
                alert.addButton(withTitle: L10n.text("下载更新"))
                alert.addButton(withTitle: L10n.text("稍后"))
                if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(update.download) }
            } else if manualResultRequested {
                show(String(format: L10n.text("MComTool %@ 已是最新版本。"), installed))
            }
        } catch {
            guard manualResultRequested else { return }
            let message = error as? GitHubRelease.ReleaseError == .missingAsset
                ? "此版本缺少适用于当前架构的安装包。"
                : "暂时无法检查版本，请稍后重试或查看 GitHub Releases。"
            show(L10n.text(message), offerReleases: true)
        }
    }

    private func show(_ message: String, offerReleases: Bool = false) {
        let alert = NSAlert()
        alert.messageText = L10n.text("软件更新")
        alert.informativeText = message
        alert.addButton(withTitle: L10n.text("好"))
        if offerReleases { alert.addButton(withTitle: L10n.text("查看发布页")) }
        if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(GitHubRelease.latestPage) }
    }
}
