import AVKit
import SwiftUI
import UniformTypeIdentifiers
import MComCore

struct MediaToolView: View {
    @ObservedObject var model: MediaToolModel
    @State private var dropTargeted = false
    @State private var panel = 0
    @State private var peaks = [Float]()
    private var options: MediaOptions { model.options }

    var body: some View {
        Group {
            if let info = model.info {
                BoundedToolWorkspace(minimumWorkspaceHeight: 420) {
                    HStack(spacing: 10) {
                        Image(systemName: model.video ? "film" : "waveform").foregroundStyle(Color.accentColor)
                        Text(info.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle).help(info.url.path)
                        Text(ByteCountFormatter.string(fromByteCount: info.bytes, countStyle: .file)).foregroundStyle(.secondary)
                        Spacer()
                        if model.video { Button("截取当前帧") { model.export(frame: true) } }
                        Button("更换文件…", action: model.choose)
                    }.disabled(model.busy)
                } workspace: {
                    HStack(alignment: .top, spacing: 14) {
                        VStack(spacing: 12) {
                            preview(info)
                            trim(info)
                        }
                        inspector(info).frame(width: 304)
                    }
                    .disabled(model.busy)
                } footer: {
                    footer
                }
            } else {
                VStack(spacing: 16) {
                    Spacer()
                    ToolIconBadge(icon: model.video ? "film" : "waveform", color: .indigo, size: 64)
                    Text(model.video ? L10n.text("拖入视频文件") : L10n.text("拖入音频或视频文件")).font(.title2.weight(.semibold))
                    Text(model.video ? "MP4 · MOV · M4V" : "MP3 · M4A · WAV · AIFF · MP4 · MOV")
                        .font(.callout).foregroundStyle(.secondary)
                    if model.busy { ProgressView().controlSize(.small) }
                    else { Button("选择文件…", action: model.choose).buttonStyle(.borderedProminent).controlSize(.large) }
                    if let error = model.error { SystemToolNotice(text: error, isError: true).frame(maxWidth: 460) }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [6, 5])))
                .padding(20)
            }
        }
        .contentShape(Rectangle())
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTargeted) { providers in
            guard !model.busy else { return false }
            return MediaFileDrop.accept(providers, receive: model.load)
        }
        .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, lineWidth: 2).padding(8).allowsHitTesting(false) } }
        .onChange(of: model.info?.url) { _ in panel = 0 }
        .onChange(of: options.availableAudioBitrates) { rates in
            if let maximum = rates.last, options.audioKbps > maximum { model.options.audioKbps = maximum }
        }
        .onDisappear { model.player.pause() }
    }

    private func preview(_ info: MediaInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.video {
                MediaPlayerView(player: model.player)
                    .overlay {
                        if let logo = options.logo, options.format.video {
                            GeometryReader { proxy in
                                let video = AVMakeRect(aspectRatio: info.frameSize, insideRect: CGRect(origin: .zero, size: proxy.size))
                                let rect = options.logoRect(in: video.size)
                                Image(decorative: logo, scale: 1).resizable()
                                    .frame(width: rect.width, height: rect.height)
                                    .opacity(options.opacity)
                                    .position(x: video.minX + rect.midX, y: video.minY + rect.midY)
                            }.allowsHitTesting(false)
                        }
                    }
                    .frame(minHeight: 130, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                HStack {
                    Text("\(Int(info.frameSize.width)) × \(Int(info.frameSize.height))")
                    Text(MediaTools.timecode(info.duration))
                    Text(info.videoCodec)
                    Text(String(format: "%.2f fps", info.fps))
                    if info.videoBitrate > 0 { Text("\(info.videoBitrate) kb/s") }
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                WorkspacePanel {
                    VStack(alignment: .leading, spacing: 14) {
                        Label("文件信息", systemImage: "waveform").font(.headline)
                        Divider()
                        LabeledContent("时长", value: MediaTools.timecode(info.duration))
                        LabeledContent("容器", value: info.url.pathExtension.uppercased())
                        LabeledContent("平均码率", value: String(format: "%.0f kb/s", Double(info.bytes) * 0.008 / info.duration))
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(info.audioTracks.indices, id: \.self) { index in
                                    Text("#\(index + 1)  " + info.audioTracks[index]).font(.callout.monospacedDigit()).textSelection(.enabled)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        waveform(info)
                        MediaPlayerView(player: model.player).frame(height: 70).clipShape(RoundedRectangle(cornerRadius: 8))
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            if model.video {
                Text(info.audioTracks.indices.contains(options.track) ? info.audioTracks[options.track] : L10n.text("无音轨"))
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func waveform(_ info: MediaInfo) -> some View {
        let selection = model.clip
        GeometryReader { geometry in
            Canvas { context, size in
                guard !peaks.isEmpty else { return }
                let width = size.width / CGFloat(peaks.count)
                for (i, peak) in peaks.enumerated() {
                    let time = Double(i) * info.duration / Double(peaks.count)
                    let selected = selection.map { $0.start.seconds <= time && time < $0.end.seconds } ?? false
                    let height = max(1, CGFloat(peak) * size.height)
                    let bar = CGRect(x: CGFloat(i) * width, y: (size.height - height) / 2, width: max(1, width * 0.76), height: height)
                    context.fill(Path(bar), with: .color(selected ? .accentColor : .secondary.opacity(0.45)))
                }
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { event in
                let width = geometry.size.width
                guard width > 0 else { return }
                model.player.seek(to: CMTime(seconds: info.duration * event.location.x / width, preferredTimescale: 60000))
            })
        }
        .frame(height: peaks.isEmpty ? 0 : 64)
        .task(id: WaveformSource(url: info.url, track: options.track)) {
            peaks = []
            let values = try? await MediaTools.waveform(info, track: options.track)
            if !Task.isCancelled { peaks = values ?? [] }
        }
    }

    private struct WaveformSource: Equatable { let url: URL; let track: Int }

    private func trim(_ info: MediaInfo) -> some View {
        WorkspacePanel(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("裁切片段", systemImage: "scissors").font(.headline)
                    Spacer()
                    if let clip = model.clip { Text(MediaTools.timecode(clip.duration.seconds)).monospacedDigit().foregroundStyle(.secondary) }
                    Button("重置") { model.start = ""; model.end = "" }.controlSize(.small)
                }
                GeometryReader { proxy in
                    Capsule().fill(Color.secondary.opacity(0.15))
                    if let clip = model.clip {
                        Capsule().fill(Color.accentColor)
                            .frame(width: proxy.size.width * clip.duration.seconds / info.duration)
                            .offset(x: proxy.size.width * clip.start.seconds / info.duration)
                    }
                }.frame(height: 5)
                HStack(spacing: 14) {
                    marker("开始", text: $model.start, placeholder: MediaTools.timecode(0), starting: true)
                    marker("结束", text: $model.end, placeholder: MediaTools.timecode(info.duration), starting: false)
                }
                if model.clip == nil { Text("请检查起止时间和文件时长。").font(.caption).foregroundStyle(.red) }
                else { Text("输入秒数或时分秒，或用定位按钮标记播放位置。").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func marker(_ label: LocalizedStringKey, text: Binding<String>, placeholder: String, starting: Bool) -> some View {
        HStack(spacing: 5) {
            Text(label).font(.caption)
            TextField(placeholder, text: text).textFieldStyle(.roundedBorder).font(.system(.callout, design: .monospaced))
            Button { model.setMarker(starting: starting) } label: { Image(systemName: "scope") }.help("使用当前播放位置")
        }
    }

    private func inspector(_ info: MediaInfo) -> some View {
        WorkspacePanel(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                if model.video {
                    Picker("导出内容", selection: Binding(get: { options.format.video }, set: { video in
                        model.options.format = video ? .mp4 : .aac
                        panel = 0
                    })) {
                        Text("视频").tag(true)
                        Text("提取音轨").tag(false).disabled(info.audioTracks.isEmpty)
                    }.pickerStyle(.segmented).labelsHidden()
                    if options.format.video {
                        Picker("编辑", selection: $panel) {
                            Text("画面").tag(0)
                            Text("音轨").tag(1)
                            Text("Logo").tag(2)
                        }.pickerStyle(.segmented).labelsHidden()
                    }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if options.format.video && panel == 0 { videoSettings(info) }
                        else if options.format.video && panel == 2 { logoSettings }
                        else { audioSettings(info) }
                    }.padding(2).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private func videoSettings(_ info: MediaInfo) -> some View {
        Picker("格式", selection: $model.options.format) {
            Text("MP4").tag(MediaFormat.mp4)
            Text("MOV").tag(MediaFormat.mov)
        }
        Picker("视频编码", selection: $model.options.hevc) {
            Text("H.264").tag(false)
            Text("HEVC / H.265").tag(true)
        }
        Picker("最长边", selection: $model.options.maxEdge) {
            Text("原始尺寸").tag(0)
            ForEach([3840, 2560, 1920, 1280, 854, 640], id: \.self) { Text("\($0) px").tag($0) }
        }
        Picker("帧率上限", selection: $model.options.maxFPS) {
            Text("跟随源文件").tag(0)
            ForEach([60, 30, 25, 24, 15], id: \.self) { Text("\($0) fps").tag($0) }
        }
        Divider()
        Text("目标视频码率").font(.headline)
        HStack {
            TextField("64–100000", text: $model.bitrate).textFieldStyle(.roundedBorder)
            Text("kb/s").foregroundStyle(.secondary)
        }
        HStack {
            ForEach([0.75, 0.5, 0.25], id: \.self) { fraction in
                Button("\(Int(fraction * 100))%") {
                    model.bitrate = String(max(64, min(100000, Int(Double(info.videoBitrate) * fraction))))
                }.disabled(info.videoBitrate == 0)
            }
            Text("原码率").font(.caption).foregroundStyle(.secondary)
        }
        if !(64...100000).contains(Int(model.bitrate) ?? 0) { Text("视频码率范围为 64–100000 kb/s。").font(.caption).foregroundStyle(.red) }
        let size = options.renderSize(info.frameSize)
        LabeledContent("输出尺寸", value: "\(Int(size.width)) × \(Int(size.height))").font(.callout)
        if let clip = model.clip, let bitrate = Int(model.bitrate), (64...100000).contains(bitrate) {
            let rate = bitrate + (options.sound == .mute ? 0 : options.audioKbps)
            let bytes = Double(rate) * 125 * clip.duration.seconds
            if bytes < Double(Int64.max) {
                LabeledContent("预估大小", value: ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)).font(.callout)
            }
        }
    }

    @ViewBuilder private func audioSettings(_ info: MediaInfo) -> some View {
        if options.format.video {
            Picker("音轨处理", selection: $model.options.sound) {
                if !info.audioTracks.isEmpty { Text("保留原声").tag(MediaOptions.Sound.original) }
                Text("移除音轨").tag(MediaOptions.Sound.mute)
                Text("替换音轨").tag(MediaOptions.Sound.replace)
            }
            if options.sound == .replace {
                Button("选择替换文件…", action: model.selectReplacement)
                if let file = options.replacement { Text(file.lastPathComponent).lineLimit(2).font(.caption).textSelection(.enabled) }
                Text("从片段开头使用替换文件的第一条音轨。超出部分裁掉，不足部分静音。").font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Picker("输出格式", selection: $model.options.format) {
                ForEach(MediaFormat.allCases.filter { !$0.video }, id: \.self) { format in
                    Text(format.rawValue).tag(format)
                }
            }
            if options.format.external {
                Text(MediaTools.ffmpeg == nil ? L10n.text("此格式需要安装 FFmpeg。") : L10n.text("使用本机 FFmpeg 编码。"))
                    .font(.caption).foregroundStyle(MediaTools.ffmpeg == nil ? Color.orange : Color.secondary)
            }
        }
        if !options.format.video || options.sound != .mute {
            if info.audioTracks.count > 1 && (!options.format.video || options.sound == .original) {
                Picker("源音轨", selection: $model.options.track) {
                    ForEach(info.audioTracks.indices, id: \.self) { index in Text("#\(index + 1)  " + info.audioTracks[index]).tag(index) }
                }
            }
            if options.format.compressedAudio {
                Picker("音频码率", selection: $model.options.audioKbps) {
                    ForEach(options.availableAudioBitrates, id: \.self) { Text("\($0) kb/s").tag($0) }
                }
            }
            if options.format != .opus {
                Picker("采样率", selection: $model.options.sampleRate) { Text("44.1 kHz").tag(44100); Text("48 kHz").tag(48000) }
            }
            Picker("声道", selection: $model.options.mono) { Text("立体声").tag(false); Text("单声道").tag(true) }
            Divider()
            percent("音量", value: $model.options.volume, range: 0...1)
        }
    }

    @ViewBuilder private var logoSettings: some View {
        if let logo = options.logo {
            Image(decorative: logo, scale: 1).resizable().scaledToFit().frame(maxWidth: .infinity).frame(height: 68)
            HStack {
                Button("更换 Logo…", action: model.selectLogo)
                Button("移除") { model.options.logo = nil }
            }
            Picker("位置", selection: $model.options.corner) {
                Text("左上").tag(MediaOptions.Corner.topLeft)
                Text("右上").tag(MediaOptions.Corner.topRight)
                Text("左下").tag(MediaOptions.Corner.bottomLeft)
                Text("右下").tag(MediaOptions.Corner.bottomRight)
            }
            percent("宽度占比", value: $model.options.logoScale, range: 0.03...0.65)
            percent("不透明度", value: $model.options.opacity, range: 0.05...1)
        } else {
            Button("添加 Logo…", action: model.selectLogo)
            Text("支持透明 PNG。预览中可查看位置、大小和透明度。").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func percent(_ label: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(label, value: "\(Int((value.wrappedValue * 100).rounded()))%")
            Slider(value: value, in: range, step: 0.01)
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            if let error = model.error { SystemToolNotice(text: error, isError: true) { model.error = nil } }
            HStack {
                if model.busy {
                    if let value = model.progress {
                        ProgressView(value: value)
                        Text("\(Int(value * 100))%").monospacedDigit()
                    } else { ProgressView().controlSize(.small) }
                    Button("取消", action: model.cancel)
                } else {
                    if let result = model.result {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([result]) } label: { Label(result.lastPathComponent, systemImage: "folder").lineLimit(1) }
                        .help("在访达中显示")
                    } else {
                        Text("预览播放源文件，导出时应用所选设置。").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { model.export() } label: { Label(L10n.text("导出") + " " + options.format.rawValue, systemImage: "square.and.arrow.up") }
                        .buttonStyle(.borderedProminent).disabled(!model.canExport).keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
    }
}

private struct MediaPlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AVPlayerView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 300, height: 180))
    }
}
