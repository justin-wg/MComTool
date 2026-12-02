import Foundation

public struct RGBA: Equatable, Sendable {
    public let r: Double, g: Double, b: Double, a: Double
    public init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    public var hex: String { String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())) + (a < 1 ? String(format: "%02X", Int((a * 255).rounded())) : "") }
    public var hsl: (Double, Double, Double) {
        let maximum = max(r, g, b), minimum = min(r, g, b), delta = maximum - minimum, lightness = (maximum + minimum) / 2
        if delta == 0 { return (0, 0, lightness) }
        var hue = maximum == r ? (g - b) / delta : (maximum == g ? (b - r) / delta + 2 : (r - g) / delta + 4)
        hue *= 60; if hue < 0 { hue += 360 }; return (hue, delta / (1 - abs(2 * lightness - 1)), lightness)
    }
    public static func hsl(_ h: Double, _ s: Double, _ l: Double) -> RGBA {
        let hue = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        let c = (1 - abs(2 * l - 1)) * s, x = c * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1)), m = l - c / 2
        let rgb: (Double, Double, Double)
        switch hue { case 0..<1: rgb = (c, x, 0); case 1..<2: rgb = (x, c, 0); case 2..<3: rgb = (0, c, x); case 3..<4: rgb = (0, x, c); case 4..<5: rgb = (x, 0, c); default: rgb = (c, 0, x) }
        return RGBA(r: rgb.0 + m, g: rgb.1 + m, b: rgb.2 + m)
    }
    public var luminance: Double { func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }; return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b) }
    public func contrast(with color: RGBA) -> Double { (max(luminance, color.luminance) + 0.05) / (min(luminance, color.luminance) + 0.05) }
    public var report: String { let (h, s, l) = hsl; return "HEX     \(hex)\nRGB     rgb(\(Int((r * 255).rounded())), \(Int((g * 255).rounded())), \(Int((b * 255).rounded())))\nRGBA    rgba(\(Int((r * 255).rounded())), \(Int((g * 255).rounded())), \(Int((b * 255).rounded())), \(String(format: "%.3f", a)))\nHSL     hsl(\(String(format: "%.1f", h)), \(String(format: "%.1f", s * 100))%, \(String(format: "%.1f", l * 100))%)\n亮度    \(String(format: "%.4f", luminance))" }
    public static func parse(_ input: String) throws -> RGBA {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines); if text.hasPrefix("#") { text.removeFirst() }
        guard [3, 4, 6, 8].contains(text.count), text.allSatisfy({ $0.isHexDigit }) else { throw ToolError.invalid("颜色格式为 #RGB、#RGBA、#RRGGBB 或 #RRGGBBAA") }
        if text.count <= 4 { text = text.map { "\($0)\($0)" }.joined() }; let bytes = try DataEncoding.hex.encode(text)
        return RGBA(r: Double(bytes[0]) / 255, g: Double(bytes[1]) / 255, b: Double(bytes[2]) / 255, a: bytes.count == 4 ? Double(bytes[3]) / 255 : 1)
    }
    public var palette: [(String, RGBA)] {
        let (h, s, l) = hsl
        return [("原色", self), ("互补", Self.hsl(h + 180, s, l)), ("相邻 +30°", Self.hsl(h + 30, s, l)), ("相邻 −30°", Self.hsl(h - 30, s, l)), ("三角 +120°", Self.hsl(h + 120, s, l)), ("三角 +240°", Self.hsl(h + 240, s, l))]
    }
}
