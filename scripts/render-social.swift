import AppKit

let width = 1200
let height = 630
guard CommandLine.arguments.count == 2,
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
      ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { exit(1) }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
    NSColor(calibratedRed: red / 255, green: green / 255, blue: blue / 255, alpha: 1)
}

func box(_ rectangle: NSRect, radius: CGFloat, fill: NSColor) {
    fill.setFill()
    NSBezierPath(roundedRect: rectangle, xRadius: radius, yRadius: radius).fill()
}

func text(_ value: String, at point: NSPoint, size: CGFloat, weight: NSFont.Weight = .regular, tint: NSColor = color(35, 49, 72)) {
    (value as NSString).draw(at: point, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: tint])
}

color(244, 247, 252).setFill()
NSRect(x: 0, y: 0, width: width, height: height).fill()
box(NSRect(x: 66, y: 537, width: 39, height: 39), radius: 11, fill: color(50, 109, 232))
box(NSRect(x: 76, y: 547, width: 4, height: 17), radius: 2, fill: .white)
box(NSRect(x: 84, y: 544, width: 4, height: 24), radius: 2, fill: .white)
box(NSRect(x: 92, y: 547, width: 4, height: 19), radius: 2, fill: .white)
text("Threadboard", at: NSPoint(x: 119, y: 542), size: 24, weight: .semibold)
text("Your AI chats.", at: NSPoint(x: 65, y: 416), size: 62, weight: .semibold)
text("One clear board.", at: NSPoint(x: 65, y: 346), size: 62, weight: .semibold)
text("Codex + Claude Code, together on your Mac.", at: NSPoint(x: 69, y: 301), size: 19, tint: color(108, 123, 148))
box(NSRect(x: 69, y: 227, width: 238, height: 43), radius: 12, fill: color(42, 102, 227))
text("Free. Native. Open source.", at: NSPoint(x: 86, y: 238), size: 16, weight: .medium, tint: .white)
text("macOS 14+  ·  MIT license", at: NSPoint(x: 70, y: 186), size: 13, tint: color(142, 155, 176))

box(NSRect(x: 595, y: 118, width: 538, height: 350), radius: 19, fill: color(220, 230, 246))
box(NSRect(x: 589, y: 127, width: 538, height: 350), radius: 16, fill: .white)
box(NSRect(x: 599, y: 432, width: 518, height: 34), radius: 9, fill: color(244, 247, 252))
text("Threadboard", at: NSPoint(x: 612, y: 441), size: 12, weight: .semibold)
text("Fictional demo", at: NSPoint(x: 1000, y: 442), size: 9, tint: color(145, 156, 176))
let headings = ["In Progress", "In Review", "Done"]
let examples = [["Polish the", "command palette"], ["Review the", "API docs"], ["Tidy up", "release notes"]]
for (index, heading) in headings.enumerated() {
    let origin = CGFloat(603 + index * 171)
    box(NSRect(x: origin, y: 143, width: 160, height: 277), radius: 11, fill: color(240, 244, 250))
    text(heading, at: NSPoint(x: origin + 10, y: 395), size: 11, weight: .semibold, tint: color(95, 119, 156))
    box(NSRect(x: origin + 7, y: 250, width: 146, height: 129), radius: 10, fill: .white)
    text(index == 2 ? "Claude Code" : "Codex", at: NSPoint(x: origin + 18, y: 355), size: 9, tint: color(122, 131, 167))
    text(examples[index][0], at: NSPoint(x: origin + 18, y: 328), size: 13, weight: .medium)
    text(examples[index][1], at: NSPoint(x: origin + 18, y: 308), size: 13, weight: .medium)
    text("sample-app  ·  Just now", at: NSPoint(x: origin + 18, y: 268), size: 8, tint: color(151, 161, 179))
    box(NSRect(x: origin + 7, y: 170, width: 146, height: 68), radius: 9, fill: .white)
    text("A calmer workflow", at: NSPoint(x: origin + 18, y: 207), size: 10, weight: .medium)
    text("Example chat", at: NSPoint(x: origin + 18, y: 187), size: 8, tint: color(151, 161, 179))
}
text("Independent project. Example chats only.", at: NSPoint(x: 70, y: 55), size: 12, tint: color(152, 162, 180))
NSGraphicsContext.restoreGraphicsState()
guard let data = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
print("Rendered fictional Threadboard social artwork.")
