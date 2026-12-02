import SwiftUI
import AppKit
import MComCore

struct ColorToolView: View {
    @State private var color = Color(red: 37.0 / 255, green: 99.0 / 255, blue: 235.0 / 255)
    @State private var background: Color = .white
    @State private var hex = "#2563EB"
    @State private var error: String?
    @StateObject private var meter = ScreenColorMeterController()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private func rgba(_ color: Color) -> RGBA { let value = NSColor(color).usingColorSpace(.sRGB) ?? .blue; return RGBA(r: value.redComponent, g: value.greenComponent, b: value.blueComponent, a: value.alphaComponent) }
    private var value: RGBA { rgba(color) }
    private var contrast: Double {
        let fg = value, bg = rgba(background)
        let opaque = RGBA(r: bg.r * bg.a + 1 - bg.a, g: bg.g * bg.a + 1 - bg.a, b: bg.b * bg.a + 1 - bg.a)
        let composite = RGBA(r: fg.r * fg.a + opaque.r * (1 - fg.a), g: fg.g * fg.a + opaque.g * (1 - fg.a), b: fg.b * fg.a + opaque.b * (1 - fg.a))
        return composite.contrast(with: opaque)
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                WorkspacePanel {
                    VStack(alignment: .leading, spacing: 10) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 14) { colorControls; Spacer(minLength: 16); CopyFeedbackButton(text: value.hex, title: "复制 HEX") }
                            VStack(alignment: .leading, spacing: 12) { colorControls; CopyFeedbackButton(text: value.hex, title: "复制 HEX") }
                        }
                        Text("屏幕测色：悬停目标后按空格锁定颜色，再移回复制或使用；也可点「3秒取色」后移到目标。首次需屏幕录制权限。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let error { Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).transition(.opacity) }
                WorkspacePanel {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 24) { swatch.frame(width: 200, height: 195); componentValues.frame(minWidth: 380) }
                        VStack(spacing: 18) { swatch.frame(height: 150); componentValues }
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack { Text("配色方案").font(.title3.weight(.semibold)); Spacer(); Text("点击复制色值").font(.caption).foregroundStyle(.secondary) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 12)], spacing: 12) {
                        ForEach(value.palette, id: \.0) { name, item in
                            WorkspacePanel(padding: 12) {
                                VStack(alignment: .leading, spacing: 10) {
                                    RoundedRectangle(cornerRadius: 7).fill(Color(red: item.r, green: item.g, blue: item.b)).frame(height: 68)
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 4) { Text(name).font(.caption).foregroundStyle(.secondary); Text(item.hex).font(.system(.callout, design: .monospaced)).textSelection(.enabled) }
                                        Spacer(minLength: 0)
                                        CopyFeedbackButton(text: item.hex, title: "复制色值", iconOnly: true).buttonStyle(.borderless)
                                    }
                                }
                            }
                        }
                    }
                }
                WorkspacePanel {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack { Text("文字与背景对比度").font(.title3.weight(.semibold)); Spacer(); ColorPicker("背景色", selection: $background).fixedSize() }
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 24) { contrastPreview.frame(minWidth: 250); contrastResult.frame(minWidth: 220) }
                            VStack(alignment: .leading, spacing: 18) { contrastPreview; contrastResult }
                        }
                    }
                }
            }.padding(20).frame(maxWidth: 1120).frame(maxWidth: .infinity)
        }
        .onChange(of: color) { _ in hex = value.hex; error = nil }
        .onDisappear { meter.close() }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: error != nil)
    }
    private var colorControls: some View {
        HStack(spacing: 12) {
            ColorPicker("选择颜色", selection: $color, supportsOpacity: true).fixedSize()
            TextField("#RRGGBB", text: $hex).textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced)).frame(width: 130).onSubmit { applyHex() }
            Button("应用", action: applyHex)
            Button {
                meter.open { selected in
                    color = Color(.sRGB, red: selected.r, green: selected.g, blue: selected.b, opacity: selected.a)
                    hex = selected.hex; error = nil
                }
            } label: { Label("屏幕测色", systemImage: "eyedropper") }
        }
    }
    private var swatch: some View {
        ZStack {
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
                let cell: CGFloat = 12
                for row in 0..<Int(ceil(size.height / cell)) {
                    for column in 0..<Int(ceil(size.width / cell)) where (row + column).isMultiple(of: 2) {
                        context.fill(Path(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell)), with: .color(.gray.opacity(0.2)))
                    }
                }
            }
            color
            VStack { Spacer(); Text(value.hex).font(.system(.title3, design: .monospaced)).padding(.horizontal, 12).padding(.vertical, 6).background(.black.opacity(0.6), in: Capsule()).foregroundStyle(.white).padding(14) }
        }.clipShape(RoundedRectangle(cornerRadius: 10))
    }
    private var componentValues: some View {
        VStack(spacing: 0) {
            ForEach(Array(value.report.components(separatedBy: "\n").enumerated()), id: \.offset) { index, line in
                let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                HStack(spacing: 12) {
                    Text(String(parts.first ?? "")).font(.caption.weight(.medium)).foregroundStyle(.secondary).frame(width: 42, alignment: .leading)
                    Text(parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : "").font(.system(.callout, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    if parts.count > 1 { CopyFeedbackButton(text: String(parts[1]).trimmingCharacters(in: .whitespaces), title: "复制色值", iconOnly: true).buttonStyle(.borderless) }
                }.padding(.vertical, 10)
                if index < 4 { Divider() }
            }
        }
    }
    private var contrastPreview: some View {
        VStack(alignment: .leading, spacing: 10) { Text("Aa · 你好").font(.system(size: 32, weight: .semibold)); Text("The quick brown fox jumps over the lazy dog.").font(.body) }
            .foregroundStyle(color).padding(22).frame(maxWidth: .infinity, minHeight: 140, alignment: .leading).background(background, in: RoundedRectangle(cornerRadius: 10))
    }
    private var contrastResult: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(format: "%.2f : 1", contrast)).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
            Label(contrast >= 4.5 ? "普通文字 AA 通过" : "普通文字 AA 未通过", systemImage: contrast >= 4.5 ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(contrast >= 4.5 ? .green : .orange)
            Text("AA 普通 ≥ 4.5 · 大字 ≥ 3\nAAA 普通 ≥ 7 · 大字 ≥ 4.5").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func applyHex() { do { let item = try RGBA.parse(hex); color = Color(.sRGB, red: item.r, green: item.g, blue: item.b, opacity: item.a); error = nil } catch { self.error = error.localizedDescription } }
}
