// 生成 App 图标：swift Tools/make_icon.swift 输出路径
import AppKit
let size = 1024.0
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let grad = NSGradient(starting: NSColor(red: 0.10, green: 0.62, blue: 0.45, alpha: 1), ending: NSColor(red: 0.05, green: 0.36, blue: 0.42, alpha: 1))!
grad.draw(in: NSRect(x: 0, y: 0, width: size, height: size), angle: -60)
let style = NSMutableParagraphStyle(); style.alignment = .center
let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 560, weight: .heavy), .foregroundColor: NSColor.white, .paragraphStyle: style]
("汇" as NSString).draw(in: NSRect(x: 0, y: 150, width: size, height: 700), withAttributes: attrs)
let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 120, weight: .bold), .foregroundColor: NSColor.white.withAlphaComponent(0.85), .paragraphStyle: style]
("円 → 元" as NSString).draw(in: NSRect(x: 0, y: 70, width: size, height: 160), withAttributes: small)
img.unlockFocus()
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
img.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024))
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
