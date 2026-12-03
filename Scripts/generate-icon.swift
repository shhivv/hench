// Regenerate with: swift Scripts/generate-icon.swift
//
// The Mac app's icon is the iPhone app's (Mobile/assets/images/icon.png, a full square that iOS masks), drawn the way
// macOS icons are: a rounded rectangle on the 1024-point grid, inset 100 points, with a soft shadow below it.
import AppKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let source = root.appendingPathComponent("Mobile/assets/images/icon.png")
guard let artwork = NSImage(contentsOf: source)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fatalError("No icon at \(source.path)")
}
let iconset = root.appendingPathComponent(".build/AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(_ pixels: Int) throws -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fatalError("No context") }
    let scale = CGFloat(pixels) / 1024
    context.interpolationQuality = .high
    context.scaleBy(x: scale, y: scale)

    let shape = CGRect(x: 100, y: 100, width: 824, height: 824)
    let outline = CGPath(roundedRect: shape, cornerWidth: 185.4, cornerHeight: 185.4, transform: nil)
    // The shadow, cast by the shape filled with the artwork's own background so its edge doesn't darken.
    let background = artwork.cropping(to: CGRect(x: 8, y: 8, width: 1, height: 1)).flatMap(color) ?? CGColor(gray: 0, alpha: 1)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 20 * scale, color: CGColor(gray: 0, alpha: 0.3))
    context.addPath(outline)
    context.setFillColor(background)
    context.fillPath()
    context.restoreGState()

    context.addPath(outline)
    context.clip()
    context.draw(artwork, in: shape)

    guard let image = context.makeImage(), let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        fatalError("No image")
    }
    return png
}

/// The colour of a one-pixel image.
func color(_ pixel: CGImage) -> CGColor? {
    var rgba = [UInt8](repeating: 0, count: 4)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let context = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return CGColor(colorSpace: space, components: rgba.map { CGFloat($0) / 255 })
}

for size in [16, 32, 128, 256, 512] {
    try render(size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
try render(512).write(to: root.appendingPathComponent("Resources/AppIcon.png"))
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try task.run()
task.waitUntilExit()
guard task.terminationStatus == 0 else { fatalError("Icon conversion failed") }
