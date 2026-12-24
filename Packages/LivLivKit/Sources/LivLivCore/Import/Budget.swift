// What one import may spend (import/budget.ts): pixels decoded, made and tested, each held to its limit
import Foundation

public enum PixelAccount: Sendable { case decode, make, draw }

public final class PixelBudget {
    public let codec: ImageCodec
    private var limit: [PixelAccount: Int]
    private var spent: [PixelAccount: Int] = [.decode: 0, .make: 0, .draw: 0]

    public init(_ codec: ImageCodec, limits: [PixelAccount: Int] = [:]) {
        self.codec = codec
        var l: [PixelAccount: Int] = [.decode: 4 * Limits.texels, .make: Limits.texels, .draw: 1 << 26]
        for (k, v) in limits { l[k] = v }
        limit = l
    }

    private func spentText(_ a: PixelAccount, _ lim: Int) -> String {
        switch a {
        case .decode: return "the package's images decode to more than \(lim) pixels"
        case .make: return "the layers make more than \(lim) pixels"
        case .draw: return "the mouth meshes take more than \(lim == 1 << 26 ? "2^26" : String(lim)) pixel tests"
        }
    }

    /// spend `n` from an account, or throw too-large and spend nothing
    public func charge(_ a: PixelAccount, _ n: Int) throws {
        let next = spent[a]! + n
        if n < 0 || next > limit[a]! { throw importError(.tooLarge, "LivLiv import: \(spentText(a, limit[a]!))") }
        spent[a] = next
    }

    /// a new transparent w x h picture, charged first
    public func rgba(_ a: PixelAccount, _ w: Int, _ h: Int) throws -> ImageRGBA {
        try charge(a, w * h)
        return ImageRGBA(width: w, height: h)
    }

    public func remaining(_ a: PixelAccount) -> Int { max(0, limit[a]! - spent[a]!) }

    /// an image's size from its header, held to Limits.texture a side
    public func peekSize(_ data: Data, _ name: String = "an image") throws -> (width: Int, height: Int) {
        guard let s = imageSize(data) else { throw importError(.invalid, "LivLiv import: \(name) is not a PNG, JPEG or WebP image") }
        if s.width > Limits.texture || s.height > Limits.texture {
            throw importError(.tooLarge, "LivLiv import: \(name) is \(s.width) × \(s.height), larger than \(Limits.texture) on a side")
        }
        return s
    }

    /// decodes one of the package's images, its size charged first; to `target` when smaller and the codec can
    public func decode(_ data: Data, _ name: String = "an image", target: (width: Double, height: Double)? = nil) throws -> ImageRGBA {
        let size = try peekSize(data, name)
        if let t = target, Int(t.width) < size.width || Int(t.height) < size.height {
            let tw = max(1, min(size.width, Int(t.width.rounded()))), th = max(1, min(size.height, Int(t.height.rounded())))
            try charge(.decode, tw * th)
            if let img = try codec.decode(data, width: tw, height: th) {
                let more = img.width * img.height - tw * th
                if more > 0 { try charge(.decode, more) }
                return img
            }
            try charge(.decode, max(0, size.width * size.height - tw * th))
        } else {
            try charge(.decode, size.width * size.height)
        }
        let img = try codec.decode(data)
        let more = img.width * img.height - size.width * size.height
        if more > 0 { try charge(.decode, more) }
        return img
    }

    /// encodes a picture the importer made as PNG, its canvas charged first
    public func encode(_ img: ImageRGBA) throws -> Data {
        try charge(.make, img.width * img.height)
        return try codec.encodePNG(img)
    }
}

/// an image's size from the first bytes of its file: PNG (IHDR), WebP (VP8, VP8L, VP8X) or JPEG (the first frame)
public func imageSize(_ d: Data) -> (width: Int, height: Int)? {
    let b = [UInt8](d.prefix(1 << 20))
    func tag(_ o: Int) -> String { o + 4 <= b.count ? String(bytes: b[o..<o + 4], encoding: .isoLatin1) ?? "" : "" }
    func be16(_ o: Int) -> Int { Int(b[o]) << 8 | Int(b[o + 1]) }
    func le16(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 }
    func le24(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 }
    if b.count >= 24 && b[0] == 0x89 && tag(1) == "PNG\r" && tag(12) == "IHDR" {
        return (be16(16) * 65536 + be16(18), be16(20) * 65536 + be16(22))
    }
    if b.count >= 30 && tag(0) == "RIFF" && tag(8) == "WEBP" {
        switch tag(12) {
        case "VP8 ": return (le16(26) & 0x3fff, le16(28) & 0x3fff)
        case "VP8L":
            let v = UInt32(b[21]) | UInt32(b[22]) << 8 | UInt32(b[23]) << 16 | UInt32(b[24]) << 24
            return (Int(v & 0x3fff) + 1, Int((v >> 14) & 0x3fff) + 1)
        case "VP8X": return (le24(24) + 1, le24(27) + 1)
        default: return nil
        }
    }
    if b.count >= 2 && b[0] == 0xff && b[1] == 0xd8 {
        var o = 2
        while o + 9 <= b.count {
            if b[o] != 0xff { return nil }
            let m = b[o + 1]
            if m == 0xff { o += 1; continue }
            if m >= 0xc0 && m <= 0xcf && m != 0xc4 && m != 0xc8 && m != 0xcc { return (be16(o + 7), be16(o + 5)) }
            if m == 0x01 || (m >= 0xd0 && m <= 0xd8) { o += 2; continue }
            o += 2 + be16(o + 2)
        }
    }
    return nil
}

/// a plain PNG writer (stored deflate blocks): what the importer encodes with where no platform codec is given. It
/// reads nothing: a package's own pictures need LivLivKit's ImageIO codec
public struct PlainPNGCodec: ImageCodec {
    public init() {}
    public func decode(_ data: Data) throws -> ImageRGBA {
        throw importError(.missingFeature, "LivLiv import: no picture decoder on this platform")
    }
    public func encodePNG(_ img: ImageRGBA) throws -> Data { pngEncode(img) }
}

private let crcTable: [UInt32] = (0..<256).map { n in
    var c = UInt32(n)
    for _ in 0..<8 { c = c & 1 != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1 }
    return c
}
private func crc32(_ bytes: [UInt8], _ start: UInt32 = 0xffffffff) -> UInt32 {
    var c = start
    for b in bytes { c = crcTable[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8) }
    return c
}

/// RGBA8 as a PNG (color type 6, filter 0, uncompressed deflate)
public func pngEncode(_ img: ImageRGBA) -> Data {
    var raw = [UInt8](); raw.reserveCapacity((img.width * 4 + 1) * img.height)
    for y in 0..<img.height { raw.append(0); raw.append(contentsOf: img.data[(y * img.width * 4)..<((y + 1) * img.width * 4)]) }
    var z: [UInt8] = [0x78, 0x01]
    var i = 0
    repeat {
        let n = min(65535, raw.count - i), last: UInt8 = i + n >= raw.count ? 1 : 0
        z.append(last); z.append(UInt8(n & 0xff)); z.append(UInt8(n >> 8)); z.append(UInt8(~n & 0xff)); z.append(UInt8((~n >> 8) & 0xff))
        z.append(contentsOf: raw[i..<(i + n)]); i += n
    } while i < raw.count
    var a: UInt32 = 1, b2: UInt32 = 0
    for v in raw { a = (a + UInt32(v)) % 65521; b2 = (b2 + a) % 65521 }
    let adler = b2 << 16 | a
    z.append(contentsOf: [UInt8(adler >> 24), UInt8((adler >> 16) & 0xff), UInt8((adler >> 8) & 0xff), UInt8(adler & 0xff)])
    var out: [UInt8] = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
    func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)] }
    func chunk(_ type: String, _ body: [UInt8]) {
        let t = Array(type.utf8)
        out += be32(UInt32(body.count)) + t + body
        out += be32(~crc32(t + body))
    }
    chunk("IHDR", be32(UInt32(img.width)) + be32(UInt32(img.height)) + [8, 6, 0, 0, 0])
    chunk("IDAT", z)
    chunk("IEND", [])
    return Data(out)
}
