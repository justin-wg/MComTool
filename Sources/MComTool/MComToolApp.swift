import SwiftUI

@main
struct MComToolApp: App {
    @StateObject private var store = AppStore()
    @StateObject private var updater = UpdateChecker()
    @AppStorage("appearance") private var appearance = "system"
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(store)
                .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
                .frame(minWidth: 1060, minHeight: 720)
                .task { await updater.check(automatically: true) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in store.shutdown() }
        }
        .defaultSize(width: 1320, height: 880)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") { Task { await updater.check() } }
            }
            CommandGroup(after: .textEditing) {
                Button("搜索工具或会话") { NotificationCenter.default.post(name: .init("MComTool.focusSearch"), object: nil) }.keyboardShortcut("f")
            }
            CommandGroup(replacing: .newItem) {
                Menu("新建调试会话") { ForEach(ProtocolKind.allCases) { kind in Button(L10n.text(kind.rawValue)) { store.add(kind) } } }
                Button("回到工作台") { store.selection = .home }.keyboardShortcut("0")
            }
            CommandMenu("调试") {
                Button("连接 / 断开") { store.selectedSession?.toggleConnection() }.keyboardShortcut("k", modifiers: [.command])
                Button("发送数据") { store.selectedSession?.send() }.keyboardShortcut(.return, modifiers: [.command])
                Button("清空日志") { store.selectedSession?.clearLog() }.keyboardShortcut("l", modifiers: [.command])
                Button("导出日志…") { store.selectedSession?.exportLog() }.keyboardShortcut("e", modifiers: [.command, .shift])
            }
        }
        Settings { SettingsView().environmentObject(store) }
    }
}
