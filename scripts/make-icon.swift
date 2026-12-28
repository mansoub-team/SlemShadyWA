import AppKit
guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <output.iconset>\n".utf8))
    exit(2)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

guard let portrait = NSImage(contentsOfFile: "docs/screenshots/SlemShadyWA-icon.png") else { exit(1) }

func drawIcon() {
    let rect = NSRect(x: 100, y: 100, width: 824, height: 824)
    NSBezierPath(roundedRect: rect, xRadius: 182, yRadius: 182).addClip()
    NSGraphicsContext.current?.imageInterpolation = .high
    portrait.draw(in: rect)
}

func png(pixels: Int) -> Data? {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
        let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let scale = CGFloat(pixels) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
}

do {
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    for size in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
            guard let data = png(pixels: size * scale) else { exit(1) }
            try data.write(to: output.appendingPathComponent(name))
        }
    }
} catch {
    FileHandle.standardError.write(Data("icon: \(error.localizedDescription)\n".utf8))
    exit(1)
}
