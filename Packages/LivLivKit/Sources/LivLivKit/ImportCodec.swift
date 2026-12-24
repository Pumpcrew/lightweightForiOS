#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO
import LivLivCore

/// The importer's pictures through ImageIO: PNG, JPEG, WebP and the rest read as straight RGBA (as a browser's
/// getImageData gives them), large ones decoded straight to a smaller size, and the pictures it makes written as PNG
public struct ImageIOCodec: ImageCodec {
    public init() {}

    public func decode(_ data: Data) throws -> ImageRGBA {
        let img = try ImageDecoder.decode(data, name: "a part picture").straight()
        return ImageRGBA(width: img.width, height: img.height, data: img.pixels)
    }

    /// a thumbnail at the size the package is scaled to: the full picture is never held (a 4K part sheet stays small)
    public func decode(_ data: Data, width: Int, height: Int) throws -> ImageRGBA? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: false,
                                     kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: max(width, height)]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = try ImageDecoder.render(thumb, name: "a part picture").straight()
        return ImageRGBA(width: img.width, height: img.height, data: img.pixels)
    }

    public func encodePNG(_ image: ImageRGBA) throws -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(image.data) as CFData),
              let cg = CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: image.width * 4,
                               space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw LivLivError(.invalid, "LivLiv import: a picture could not be encoded")
        }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out as CFMutableData, "public.png" as CFString, 1, nil) else {
            throw LivLivError(.invalid, "LivLiv import: PNG encoding is not available")
        }
        CGImageDestinationAddImage(dst, cg, nil)
        guard CGImageDestinationFinalize(dst) else { throw LivLivError(.invalid, "LivLiv import: a picture could not be encoded") }
        return out as Data
    }
}
#endif
