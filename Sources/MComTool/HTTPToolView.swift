import SwiftUI
import MComCore

private struct HTTPResult { var response: HTTPURLResponse; var data: Data; var elapsed: Double }

private final class HTTPExecutor: NSObject, URLSessionDataDelegate {
    private var session: URLSession?, task: URLSessionDataTask?, response: HTTPURLResponse?, bytes = Data(), start = Date()
    private var completion: ((Result<HTTPResult, Error>) -> Void)?
    private let redirects: Bool, limit = 8 * 1024 * 1024
    init(redirects: Bool) { self.redirects = redirects }
    func execute(_ request: URLRequest, completion: @escaping (Result<HTTPResult, Error>) -> Void) {
        self.completion = completion; start = Date()
        let configuration = URLSessionConfiguration.ephemeral; configuration.httpShouldSetCookies = false; configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main); task = session?.dataTask(with: request); task?.resume()
    }
    func cancel() { task?.cancel() }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse else { completionHandler(.cancel); finish(.failure(ToolError.invalid("非 HTTP 响应"))); return }
        guard response.expectedContentLength <= limit else { completionHandler(.cancel); finish(.failure(ToolError.invalid("响应超过 8 MB 上限"))); return }; self.response = response; completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard bytes.count + data.count <= limit else { dataTask.cancel(); finish(.failure(ToolError.invalid("响应超过 8 MB 上限"))); return }; bytes.append(data)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) } else if let response { finish(.success(HTTPResult(response: response, data: bytes, elapsed: Date().timeIntervalSince(start)))) } else { finish(.failure(ToolError.invalid("未收到 HTTP 响应"))) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(redirects ? request : nil) }
    private func finish(_ result: Result<HTTPResult, Error>) { let callback = completion; completion = nil; session?.invalidateAndCancel(); session = nil; task = nil; callback?(result) }
}

@MainActor
private final class HTTPModel: ObservableObject {
    @Published var url = "http://127.0.0.1:8080"
    @Published var method = "GET"
    @Published var headers = "Accept: application/json"
    @Published var body = ""
    @Published var timeout = "15"
    @Published var followRedirects = true
    @Published var busy = false
    @Published var error: String?
    @Published var responseBody = ""
    @Published var responseHeaders = ""
    @Published var responseHex = ""
    @Published var status = ""
    @Published var elapsed = ""
    @Published var length = 0
    @Published var outputTab = "响应体"
    private var executor: HTTPExecutor?
    var output: String { outputTab == "响应头" ? responseHeaders : outputTab == "HEX" ? responseHex : responseBody }
    func request() throws -> URLRequest {
        guard let components = URLComponents(string: url), let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme), components.host != nil, let address = components.url else { throw ToolError.invalid("请输入有效的 http:// 或 https:// URL") }
        guard let timeout = Double(timeout), timeout.isFinite, (1...120).contains(timeout) else { throw ToolError.invalid("超时为 1…120 秒") }
        var request = URLRequest(url: address); request.httpMethod = method; request.timeoutInterval = timeout; request.cachePolicy = .reloadIgnoringLocalCacheData
        for line in headers.components(separatedBy: .newlines) where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let colon = line.firstIndex(of: ":") else { throw ToolError.invalid("每行请求头格式为 Name: Value") }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces), value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.range(of: "^[!#$%&'*+.^_`|~0-9A-Za-z-]+$", options: .regularExpression) != nil, !value.contains("\r") else { throw ToolError.invalid("请求头名称或内容无效") }
            request.setValue(value, forHTTPHeaderField: name)
        }
        if !body.isEmpty { request.httpBody = Data(body.utf8) }; return request
    }
    func send() {
        do {
            let request = try request(); error = nil; busy = true
            let client = HTTPExecutor(redirects: followRedirects); executor = client
            client.execute(request) { [weak self] result in
                guard let self else { return }; self.busy = false; self.executor = nil
                switch result {
                case .failure(let error): self.error = error.localizedDescription
                case .success(let value):
                    self.status = "\(value.response.statusCode) \(WebTools.statuses[value.response.statusCode]?.0 ?? HTTPURLResponse.localizedString(forStatusCode: value.response.statusCode))"
                    self.elapsed = String(format: "%.1f ms", value.elapsed * 1000); self.length = value.data.count; self.responseHex = value.data.hexString
                    self.responseHeaders = "\(value.response.url?.absoluteString ?? "")\n\(self.status)\n\n" + value.response.allHeaderFields.map { "\($0.key): \($0.value)" }.sorted().joined(separator: "\n")
                    if let text = String(data: value.data, encoding: .utf8) { self.responseBody = (try? FormatTools.convert(text, from: .json, to: .json)) ?? text } else { self.responseBody = "二进制响应，请切换 HEX 查看\n\n" + value.data.hexString }
                }
            }
        } catch { self.error = error.localizedDescription }
    }
    func cancel() { executor?.cancel() }
    func curl() {
        do { let request = try request(); func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }; var result = "curl -X \(method) \(quote(url))"; for (key, value) in (request.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) { result += " \\\n  -H \(quote("\(key): \(value)"))" }; if !body.isEmpty { result += " \\\n  --data-raw \(quote(body))" }; if followRedirects { result += " \\\n  --location" }; FileActions.copy(result) } catch { self.error = error.localizedDescription }
    }
}

struct HTTPToolView: View {
    @StateObject private var model = HTTPModel()
    @State private var inputTab = "请求头"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var statusColor: Color {
        guard let code = Int(model.status.prefix(3)) else { return .secondary }
        return code < 300 ? .green : code < 400 ? .blue : .orange
    }
    var body: some View {
        BoundedToolWorkspace(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                WorkspacePanel(padding: 14) {
                    VStack(spacing: 12) {
                        HStack(spacing: 10) {
                            Picker("方法", selection: $model.method) { ForEach(["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"], id: \.self) { Text($0).tag($0) } }.labelsHidden().frame(width: 100)
                            TextField("http://localhost:8080", text: $model.url).textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced)).onSubmit { if !model.busy { model.send() } }
                            Button { if model.busy { model.cancel() } else { model.send() } } label: { Label(model.busy ? "取消" : "发送", systemImage: model.busy ? "stop.fill" : "paperplane.fill").frame(minWidth: 60) }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                        }
                        HStack(spacing: 16) {
                            HStack(spacing: 6) { Text("超时").foregroundStyle(.secondary); TextField("15", text: $model.timeout).textFieldStyle(.roundedBorder).frame(width: 48); Text("秒").foregroundStyle(.secondary) }
                            Toggle("跟随重定向", isOn: $model.followRedirects)
                            Spacer()
                            Button("复制 cURL", action: model.curl)
                        }.font(.caption).controlSize(.small)
                    }
                }
                if let error = model.error { SystemToolNotice(text: error, isError: true) { model.error = nil }.transition(.opacity) }
            }
        } workspace: {
            HSplitView {
                VStack(spacing: 0) {
                    HStack {
                        Picker("请求内容", selection: $inputTab) { Text("请求头").tag("请求头"); Text("请求体").tag("请求体") }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 220)
                        Spacer(minLength: 8)
                        if inputTab == "请求体" { Button { importBody() } label: { Image(systemName: "square.and.arrow.down") }.help("导入 UTF-8 请求体") }
                    }.padding(12)
                    Divider()
                    CodeEditor(text: inputTab == "请求头" ? $model.headers : $model.body).frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    HStack {
                        Text(inputTab == "请求头" ? "每行 Name: Value" : "UTF-8 · 可发送 JSON、XML 或纯文本")
                        Spacer()
                        Text("\((inputTab == "请求头" ? model.headers : model.body).utf8.count.formatted()) B").monospacedDigit()
                    }.font(.caption2).foregroundStyle(.secondary).padding(10)
                }.frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .textBackgroundColor))
                VStack(spacing: 0) {
                    HStack {
                        Picker("响应内容", selection: $model.outputTab) { ForEach(["响应体", "响应头", "HEX"], id: \.self) { Text($0).tag($0) } }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 260)
                        Spacer(minLength: 8)
                        CopyFeedbackButton(text: model.output, iconOnly: true)
                        Button { saveResponse() } label: { Image(systemName: "square.and.arrow.up") }.disabled(model.output.isEmpty).help("导出当前响应")
                    }.padding(12)
                    Divider()
                    ZStack {
                        CodeEditor(text: Binding(get: { model.output }, set: { _ in }), editable: false).frame(maxWidth: .infinity, maxHeight: .infinity)
                        if model.status.isEmpty && !model.busy {
                            VStack(spacing: 10) { Image(systemName: "arrow.down.doc").font(.system(size: 28)).foregroundStyle(.tertiary); Text("响应将显示在这里").font(.callout).foregroundStyle(.secondary); Text("发送请求后，可查看正文、响应头或 HEX。").font(.caption).foregroundStyle(.tertiary) }.allowsHitTesting(false)
                        }
                    }
                    Divider()
                    HStack {
                        if model.busy { ProgressView().controlSize(.mini); Text("请求中…").foregroundStyle(.secondary) }
                        else if !model.status.isEmpty { Text(model.status).fontWeight(.medium).foregroundStyle(statusColor) }
                        else { Text("准备就绪").foregroundStyle(.secondary) }
                        Spacer()
                        if !model.status.isEmpty { Text("\(model.elapsed) · \(model.length.formatted()) B").monospacedDigit().foregroundStyle(.secondary) }
                    }.font(.caption2).padding(10)
                }.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .textBackgroundColor))
            }.overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor).opacity(0.5))).clipShape(RoundedRectangle(cornerRadius: 10))
        } footer: {
            EmptyView()
        }
            .background(Color(nsColor: .windowBackgroundColor))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: model.error != nil)
            .onDisappear { model.cancel() }
    }
    private func importBody() {
        do {
            if let data = try FileActions.open() {
                guard let text = String(data: data, encoding: .utf8) else { throw ToolError.invalid("请求体文件需要使用 UTF-8 编码") }
                model.body = text
            }
        } catch { model.error = error.localizedDescription }
    }
    private func saveResponse() { do { try FileActions.save(Data(model.output.utf8), name: "http-response.txt") } catch { model.error = error.localizedDescription } }
}
