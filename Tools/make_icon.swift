import AppKit

let size = NSSize(width: 1024, height: 1024)
let image = NSImage(size: size)
image.lockFocus()

let gradient = NSGradient(colors: [
    NSColor(red: 0.10, green: 0.35, blue: 0.95, alpha: 1),
    NSColor(red: 0.45, green: 0.20, blue: 0.90, alpha: 1),
])!
gradient.draw(in: NSRect(origin: .zero, size: size), angle: -45)

let text = "译" as NSString
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 560, weight: .bold),
    .foregroundColor: NSColor.white,
]
let textSize = text.size(withAttributes: attrs)
text.draw(
    at: NSPoint(x: (size.width - textSize.width) / 2,
                y: (size.height - textSize.height) / 2),
    withAttributes: attrs
)
image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    fatalError("icon render failed")
}
let out = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "icon-1024.png"
try png.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
