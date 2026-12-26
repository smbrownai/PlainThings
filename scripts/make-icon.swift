import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Run from the repository root. The Mac build supplies an iconset directory.
// Run "swift scripts/make-icon.swift --ipad" to refresh the Xcode catalog.
let source = URL(fileURLWithPath: "Resources/Warm Paper Icon with Teal Cursor.png")
guard CommandLine.arguments.count == 2,
      let file = CGImageSourceCreateWithURL(source as CFURL, nil),
      let artwork = CGImageSourceCreateImageAtIndex(file, 0, nil),
      artwork.width == artwork.height, artwork.width >= 1024 else {
    fatalError("Expected square app artwork of at least 1024 pixels at \(source.path) and an output directory or --ipad.")
}

func render(_ pixels: Int, mac: Bool, to url: URL) {
    let alpha: CGImageAlphaInfo = mac ? .premultipliedLast : .noneSkipLast
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: alpha.rawValue) else { fatalError("Cannot create icon context") }
    context.interpolationQuality = .high
    let scale = CGFloat(pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    var bounds = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    if mac {
        // Keep the existing Mac icon footprint. iPadOS supplies its own mask.
        bounds = bounds.insetBy(dx: 40, dy: 40)
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: 210, cornerHeight: 210, transform: nil))
        context.clip()
    }
    context.draw(artwork, in: bounds)
    guard let image = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { fatalError("Cannot create \(url.path)") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("Cannot save \(url.path)") }
}

if CommandLine.arguments[1] == "--ipad" {
    render(1024, mac: false, to: URL(fileURLWithPath: "iPad/App/Assets.xcassets/AppIcon.appiconset/Icon.png"))
} else {
    let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for size in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let suffix = scale == 2 ? "@2x" : ""
            render(size * scale, mac: true, to: directory.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
        }
    }
}
