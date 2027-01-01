#if DEBUG && !DAYLINE_LOCAL && !targetEnvironment(simulator)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Synthetic, incompressible pixels keep CloudKit attachment samples distinct
/// between runs without accessing the photo library or bundled resources.
enum PersonalImageFixtures {
    private enum Failure: Error { case invalidIndex, encoding }

    static func make(id: UUID, index: Int) throws -> Data {
        guard index == 0 || index == 1 else { throw Failure.invalidIndex }
        let width = index == 0 ? 672 : 1568
        let height = width * 3 / 4
        var seed = withUnsafeBytes(of: id.uuid) { bytes in
            bytes.reduce(UInt64(index)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        }
        var pixels = Data(count: width * height)
        pixels.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            // SplitMix64 emits eight grayscale pixels per step.
            for offset in stride(from: 0, to: buffer.count, by: 8) {
                seed &+= 0x9e3779b97f4a7c15
                var x = seed
                x = (x ^ (x >> 30)) &* 0xbf58476d1ce4e5b9
                x = (x ^ (x >> 27)) &* 0x94d049bb133111eb
                buffer.storeBytes(of: (x ^ (x >> 31)).littleEndian, toByteOffset: offset, as: UInt64.self)
            }
        }
        let output = NSMutableData()
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure.encoding }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.encoding }
        return output as Data
    }
}
#endif
