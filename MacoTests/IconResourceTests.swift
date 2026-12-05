import CoreGraphics
import ImageIO
import XCTest

final class IconResourceTests: XCTestCase {
    func testAppIconHasCenteredMacOSGrid() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "AppIcon", withExtension: "icns"))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let images = (0..<CGImageSourceGetCount(source)).compactMap {
            CGImageSourceCreateImageAtIndex(source, $0, nil)
        }
        let image = try XCTUnwrap(images.max { $0.width < $1.width })
        let width = image.width
        XCTAssertGreaterThanOrEqual(width, 128)
        XCTAssertEqual(image.height, width)
        var pixels = [UInt8](repeating: 0, count: width * image.height * 4)
        let bounds = try pixels.withUnsafeMutableBytes { buffer -> (Int, Int, Int, Int) in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
            var minX = width, minY = image.height, maxX = -1, maxY = -1
            for y in 0..<image.height {
                for x in 0..<width where buffer[(y * width + x) * 4 + 3] > 127 {
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
            return (minX, minY, maxX, maxY)
        }
        let tolerance = 2.0 / Double(width)
        XCTAssertEqual(Double(bounds.0) / Double(width), 100.0 / 1024.0, accuracy: tolerance)
        XCTAssertEqual(Double(bounds.1) / Double(width), 100.0 / 1024.0, accuracy: tolerance)
        XCTAssertEqual(Double(width - 1 - bounds.2) / Double(width), 100.0 / 1024.0, accuracy: tolerance)
        XCTAssertEqual(Double(width - 1 - bounds.3) / Double(width), 100.0 / 1024.0, accuracy: tolerance)
    }
}
