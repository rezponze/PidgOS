// Builds Resources/AppIcon.icns from a (tiny, pixel-art) image, scaled with hard pixel edges.
// Usage: swift scripts/make-icon.swift ~/.purple/smileys/gsf/emot-smug.gif
import AppKit

let src = CommandLine.arguments.count > 1 ? CommandLine.arguments[1]
    : NSString("~/.purple/smileys/gsf/emot-smug.gif").expandingTildeInPath
guard let img = NSImage(contentsOfFile: src),
      let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { fatalError("cannot read \(src)") }

func render(_ size: Int) -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Fill ~85% of the canvas, using whole-pixel scaling when big enough to stay crisp.
    let target = Double(size) * 0.85
    var scale = target / Double(max(cg.width, cg.height))
    if scale >= 2 { scale = scale.rounded(.down) }
    let w = Double(cg.width) * scale, h = Double(cg.height) * scale
    ctx.interpolationQuality = scale >= 2 ? .none : .high
    ctx.draw(cg, in: CGRect(x: ((Double(size) - w) / 2).rounded(), y: ((Double(size) - h) / 2).rounded(), width: w, height: h))
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: dir)
try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: dir.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: dir.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
let out = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Resources/AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", dir.path, "-o", out.path]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "Wrote \(out.path)" : "iconutil failed")
