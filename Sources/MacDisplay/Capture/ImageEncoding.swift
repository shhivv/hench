import CoreGraphics
import Foundation
import HostKit
import ImageIO
import UniformTypeIdentifiers

/// Image conversions capture needs: PNG for callers, grayscale bytes for settle probes.
enum ImageEncoding {
    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw HostError(.internalError, "Could not create a PNG encoder")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw HostError(.internalError, "Could not encode the window image as PNG") }
        return data as Data
    }

    /// The image drawn into a `width`×`height` 8-bit grayscale buffer, cheaply (low interpolation, as arc-cua).
    static func grayscale(_ image: CGImage, width: Int, height: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }

    /// The image's pixels in 8-bit grayscale at full size, for checking an image is not blank.
    static func luminance(_ image: CGImage) -> [UInt8] {
        grayscale(image, width: image.width, height: image.height)
    }
}
