// The importer on Linux: packages built here with stored PNGs (pngEncode) and stored ZIPs (packLivLiv)
import Foundation
import XCTest
@testable import LivLivCore

/// reads back pngEncode's own stored-deflate PNGs (all a test needs without a platform codec)
struct StoredPNGCodec: ImageCodec {
    func decode(_ data: Data) throws -> ImageRGBA {
        guard let img = decodeStoredPNG(data) else { throw importError(.invalid, "test codec: not a stored PNG") }
        return img
    }
    func encodePNG(_ image: ImageRGBA) throws -> Data { pngEncode(image) }
}

func decodeStoredPNG(_ d: Data) -> ImageRGBA? {
    let b = [UInt8](d)
    guard b.count > 33, b[1] == 0x50 else { return nil }
    func be32(_ o: Int) -> Int { Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3]) }
    let w = be32(16), h = be32(20)
    var o = 8, idat: [UInt8] = []
    while o + 8 <= b.count {
        let len = be32(o), type = String(bytes: b[(o + 4)..<(o + 8)], encoding: .ascii)
        if type == "IDAT" { idat += b[(o + 8)..<(o + 8 + len)] }
        o += 12 + len
    }
    var p = 2, raw: [UInt8] = []
    while p < idat.count {
        let final = idat[p] & 1, btype = idat[p] >> 1 & 3
        guard btype == 0 else { return nil }
        let len = Int(idat[p + 1]) | Int(idat[p + 2]) << 8
        raw += idat[(p + 5)..<(p + 5 + len)]; p += 5 + len
        if final == 1 { break }
    }
    guard raw.count >= (w * 4 + 1) * h else { return nil }
    var out = [UInt8](repeating: 0, count: w * h * 4)
    for y in 0..<h { guard raw[y * (w * 4 + 1)] == 0 else { return nil }; for x in 0..<(w * 4) { out[y * w * 4 + x] = raw[y * (w * 4 + 1) + 1 + x] } }
    return ImageRGBA(width: w, height: h, data: out)
}


private func png(_ w: Int, _ h: Int, _ rects: [(Int, Int, Int, Int, [UInt8])]) -> Data {
    var img = ImageRGBA(width: w, height: h)
    for (x0, y0, rw, rh, c) in rects {
        for y in max(0, y0)..<min(h, y0 + rh) { for x in max(0, x0)..<min(w, x0 + rw) { for k in 0..<4 { img.data[(y * w + x) * 4 + k] = c[k] } } }
    }
    return pngEncode(img)
}

/// a stored ZIP whose central directory may claim more than an entry holds
private func storedZip(_ entries: [(String, Data, Int?)]) -> Data {
    var out = Data(), cd = Data()
    func le16(_ v: Int, _ d: inout Data) { d.append(UInt8(v & 0xff)); d.append(UInt8(v >> 8 & 0xff)) }
    func le32(_ v: Int, _ d: inout Data) { for s in [0, 8, 16, 24] { d.append(UInt8(v >> s & 0xff)) } }
    for (name, data, usize) in entries {
        let nb = Data(name.utf8), off = out.count
        le32(0x04034b50, &out); le16(0, &out); le16(0x800, &out); le16(0, &out); le32(0, &out); le32(0, &out)
        le32(data.count, &out); le32(usize ?? data.count, &out); le16(nb.count, &out); le16(0, &out); out += nb; out += data
        le32(0x02014b50, &cd); le16(0, &cd); le16(0, &cd); le16(0x800, &cd); le16(0, &cd); le32(0, &cd); le32(0, &cd)
        le32(data.count, &cd); le32(usize ?? data.count, &cd); le16(nb.count, &cd); for _ in 0..<4 { le16(0, &cd) }; le32(0, &cd); le32(off, &cd); cd += nb
    }
    let start = out.count
    out += cd
    le32(0x06054b50, &out); le16(0, &out); le16(0, &out); le16(entries.count, &out); le16(entries.count, &out); le32(cd.count, &out); le32(start, &out); le16(0, &out)
    return out
}

final class ImportTests: XCTestCase {
    private func project(_ layers: [[String: Any]]) -> Data {
        try! JSONSerialization.data(withJSONObject: ["project_id": "big", "project_name": "Big", "width": 256, "height": 256, "layers": layers])
    }

    func testStudioZipReadsOnlyItsParts() throws {
        let zip = storedZip([
            ("project.json", project([["id": "face", "name_jp": "顔", "visible": true], ["id": "body", "name_jp": "体", "visible": true]]), nil),
            ("parts/face.png", png(256, 256, [(60, 40, 136, 140, [255, 220, 200, 255])]), nil),
            ("parts/body.png", png(256, 256, [(70, 150, 116, 100, [200, 180, 170, 255])]), nil),
            ("raw/face.png", Data(count: 4), 300 << 20),
            ("head_refs/sheet.png", Data(count: 4), 200 << 20),
        ])
        let files = try importFiles(data: zip, fileName: "big.zip")
        XCTAssertNil(files["raw/face.png"])
        let res = try importModel(files, codec: StoredPNGCodec())
        XCTAssertEqual(res.format, .sayaka)
        XCTAssertTrue(res.model.layers.contains { $0.id == "face" })
        // a compiled package packs and plays back as a native one
        let packed = packLivLiv(res.files)
        let back = try importModel(importFiles(data: packed, fileName: "x.livliv"), codec: StoredPNGCodec())
        XCTAssertEqual(back.format, .livliv)
        XCTAssertEqual(back.model.layers.count, res.model.layers.count)
        XCTAssertNotNil(back.files["model.json"])
        XCTAssertNoThrow(try readModel(parseJSON(back.files["model.json"]!)))
    }

    func testOversizedZipChosenFilesShareOneLimit() throws {
        let filler = { (n: Int) in try! JSONSerialization.data(withJSONObject: ["pad": String(repeating: "x", count: n)]) }
        let layers = (0..<4).map { ["id": "p\($0)", "visible": true] as [String: Any] }
        var entries: [(String, Data, Int?)] = [("project.json", try JSONSerialization.data(withJSONObject: ["project_id": "p", "width": 64, "height": 64, "layers": layers]), nil)]
        entries += (0..<8).map { ("notes/n\($0).json", filler(80 * 1024), nil) }
        entries += (0..<4).map { ("parts/p\($0).png", Data(count: 100 * 1024), nil) }
        entries.append(("raw/big.png", Data(count: 4), 4 << 20))
        XCTAssertThrowsError(try unzipForImport(storedZip(entries), limit: 1 << 20)) { XCTAssertEqual(($0 as? LivLivError)?.code, .tooLarge) }
    }

    func testHistoryBackupLimits() throws {
        let big = Data("[".utf8) + Data(repeating: 0x20, count: Limits.modelJson) + Data("]".utf8)
        let head = try JSONSerialization.data(withJSONObject: ["schema": "komarig-history/v1", "models": [["folder": "a"]]])
        XCTAssertThrowsError(try importModel(ImportFiles([("rig.model.json", head), ("a/rig.model.json", big)]), codec: StoredPNGCodec())) {
            XCTAssertTrue("\($0)".contains("larger than \(Limits.modelJson) bytes"))
        }
        XCTAssertThrowsError(try importModel(ImportFiles([("rig.model.json", try JSONSerialization.data(withJSONObject: ["schema": "komarig-history/v1", "models": [["folder": ""]]]))]),
                                             codec: StoredPNGCodec())) { XCTAssertTrue("\($0)".contains("history backup")) }
    }

    func testModelJsDescriptor() {
        let js = "// x\nwindow.DEFAULT_MODEL = { reference: { w: 10, h: 20 }, layers: [ { id: 'a', src: \"a.png\", }, ], /* c */ };"
        let o = extractJsObjectLiteral(js)
        XCTAssertEqual(jnum((o?["reference"] as? JObj)?["h"]), 20)
        XCTAssertEqual(((o?["layers"] as? [Any])?.first as? JObj)?["src"] as? String, "a.png")
    }
}
