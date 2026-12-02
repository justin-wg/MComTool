import AppKit

let output = CommandLine.arguments[1]
let size = NSSize(width: 1024, height: 1024)
let image = NSImage(size: size)
image.lockFocus()
let rect = NSRect(x: 88, y: 88, width: 848, height: 848)
let outline = NSBezierPath(roundedRect: rect, xRadius: 190, yRadius: 190)
let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.22); shadow.shadowBlurRadius = 28; shadow.shadowOffset = NSSize(width: 0, height: -10); shadow.set()
NSGradient(colors: [NSColor(calibratedRed: 0.11, green: 0.18, blue: 0.38, alpha: 1), NSColor(calibratedRed: 0.12, green: 0.40, blue: 0.82, alpha: 1)])!.draw(in: outline, angle: 55)
NSShadow().set()
let window = NSBezierPath(roundedRect: NSRect(x: 225, y: 290, width: 574, height: 458), xRadius: 46, yRadius: 46)
NSColor.white.withAlphaComponent(0.10).setFill(); window.fill(); NSColor.white.withAlphaComponent(0.40).setStroke(); window.lineWidth = 9; window.stroke()
for index in 0..<3 { NSColor.white.withAlphaComponent(0.6).setFill(); NSBezierPath(ovalIn: NSRect(x: 268 + index * 36, y: 687, width: 15, height: 15)).fill() }
let line = NSBezierPath(); line.move(to: NSPoint(x: 281, y: 469)); line.line(to: NSPoint(x: 380, y: 469)); line.line(to: NSPoint(x: 419, y: 554)); line.line(to: NSPoint(x: 475, y: 390)); line.line(to: NSPoint(x: 525, y: 600)); line.line(to: NSPoint(x: 579, y: 469)); line.line(to: NSPoint(x: 743, y: 469)); line.lineWidth = 24; line.lineCapStyle = .round; line.lineJoinStyle = .round
NSColor(calibratedRed: 0.48, green: 0.93, blue: 0.94, alpha: 1).setStroke(); line.stroke()
image.unlockFocus()
let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
