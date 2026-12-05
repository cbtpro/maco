import AppKit
import Foundation

// Render the SVG into the macOS 1024-point icon grid. Its background
// occupies 96% of the SVG viewBox, so scale the whole artwork to place
// that background in the centered 824 × 824 icon body.
struct IconCatalog: Decodable {
    struct Entry: Decodable {
        let filename: String
        let size: String
        let scale: String
    }
    let images: [Entry]
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
let source = root.appendingPathComponent("design/maco.svg")
let destination = root.appendingPathComponent("Maco/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
let catalog = try JSONDecoder().decode(IconCatalog.self, from: Data(contentsOf: destination.appendingPathComponent("Contents.json")))
guard let image = NSImage(contentsOf: source) else {
    fatalError("Unable to load \(source.path)")
}

let artworkScale = 824.0 / (1024.0 * 0.96)
for entry in catalog.images {
    guard let pointSize = Int(entry.size.split(separator: "x").first ?? ""),
          let scale = Int(entry.scale.dropLast()), scale > 0 else {
        fatalError("Invalid icon size: \(entry.size) \(entry.scale)")
    }
    let pixels = pointSize * scale
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("Unable to create icon bitmap")
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.cgContext.clear(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    let side = CGFloat(pixels) * artworkScale
    let inset = (CGFloat(pixels) - side) / 2
    image.draw(in: NSRect(x: inset, y: inset, width: side, height: side),
               from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()

    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("Unable to encode \(entry.filename)")
    }
    try png.write(to: destination.appendingPathComponent(entry.filename), options: .atomic)
}
