// Layered Adobe PSD v1 (raw and PackBits RLE, 8 / 16 bit RGB, UTF-16 layer names, folder groups), project ZIPs
// (project.json + parts/) and loose folders of part PNGs (import/parsers/psd.ts). The PSD is read in place (a
// memory-mapped file: nothing of it is copied but the one layer being decoded) and a 4K / 8K one is scaled down row by row
private func num(_ v: Any?) -> Double? { jnum(v).flatMap { $0.isFinite ? $0 : nil } }

import Foundation

private func decodeUtf16BE(_ b: UnsafeBufferPointer<UInt8>) -> String {
    var units: [UInt16] = []
    var i = 0
    while i + 1 < b.count { let c = UInt16(b[i]) << 8 | UInt16(b[i + 1]); if c == 0 { break }; units.append(c); i += 2 }
    return String(decoding: units, as: UTF16.self)
}

/// PackBits from src[srcOff..<srcEnd] into dst[dstOff..<dstOff + dstLen]; where src stopped
@discardableResult
private func decodePackBits(_ src: UnsafeBufferPointer<UInt8>, _ srcOff: Int, _ srcEnd: Int, _ dst: UnsafeMutablePointer<UInt8>, _ dstOff: Int, _ dstLen: Int) -> Int {
    var sp = srcOff, dp = dstOff
    let dpEnd = dstOff + dstLen
    while sp < srcEnd && dp < dpEnd {
        let n = Int(src[sp]); sp += 1
        if n < 128 {
            let count = min(n + 1, dpEnd - dp, srcEnd - sp)
            for _ in 0..<max(0, count) { dst[dp] = src[sp]; dp += 1; sp += 1 }
        } else if n > 128 {
            let count = min(257 - n, dpEnd - dp)
            let val: UInt8 = sp < srcEnd ? src[sp] : 0
            if sp < srcEnd { sp += 1 }
            for _ in 0..<max(0, count) { dst[dp] = val; dp += 1 }
        }
    }
    return sp
}

private struct PsdLayerMeta {
    var top, left, bottom, right: Int
    var channels: [(id: Int, dataLen: Int)]
    var blend: String
    var opacity: Double
    var visible: Bool
    var name: String
    var sectionType: Int?
}

private enum PSDLimits {
    static let maxBytes = 1024 << 20
    static let maxCanvas = 16384
    static let maxLayerSide = 30000
    static let workMaxSide = 2048
    static let maxRawTexels = 16 * Limits.texels
}

/// a byte reader over the file, big-endian, that refuses to read past its end
private struct PsdCursor {
    let b: UnsafeBufferPointer<UInt8>
    var pos = 0
    mutating func ensure(_ n: Int) throws { if pos < 0 || pos + n > b.count { throw importError(.invalid, "LivLiv: PSD is truncated") } }
    mutating func u8() throws -> Int { try ensure(1); defer { pos += 1 }; return Int(b[pos]) }
    mutating func u16() throws -> Int { try ensure(2); defer { pos += 2 }; return Int(b[pos]) << 8 | Int(b[pos + 1]) }
    mutating func i16() throws -> Int { Int(Int16(bitPattern: UInt16(try u16()))) }
    mutating func u32() throws -> Int { try ensure(4); defer { pos += 4 }; return Int(b[pos]) << 24 | Int(b[pos + 1]) << 16 | Int(b[pos + 2]) << 8 | Int(b[pos + 3]) }
    mutating func i32() throws -> Int { Int(Int32(bitPattern: UInt32(try u32()))) }
    mutating func tag() throws -> String { try ensure(4); defer { pos += 4 }; return String(bytes: b[pos..<pos + 4], encoding: .isoLatin1) ?? "" }
}

/// one channel (raw or PackBits, 8 or 16 bit) at its own size
private func decodeChannel(_ b: UnsafeBufferPointer<UInt8>, _ off: Int, _ end: Int, _ lw: Int, _ lh: Int, _ bpc: Int) -> [UInt8]? {
    let comp = Int(b[off]) << 8 | Int(b[off + 1])
    if comp != 0 && comp != 1 { return nil }
    var plane = [UInt8](repeating: 0, count: lw * lh)
    plane.withUnsafeMutableBufferPointer { P in
        let p = P.baseAddress!
        if comp == 0 {
            let dataOff = off + 2
            if bpc == 1 { let n = max(0, min(lw * lh, end - dataOff)); for i in 0..<n { p[i] = b[dataOff + i] } }
            else { var q = 0; while q < lw * lh && dataOff + q * 2 < end { p[q] = b[dataOff + q * 2]; q += 1 } }
            return
        }
        let counts = off + 2
        var rowOff = counts + lh * 2
        var tmp = [UInt8](repeating: 0, count: bpc == 2 ? lw * 2 : 0)
        var y = 0
        while y < lh && rowOff < end {
            let rLen = Int(b[counts + y * 2]) << 8 | Int(b[counts + y * 2 + 1])
            let rowEnd = min(end, rowOff + rLen)
            if bpc == 1 { decodePackBits(b, rowOff, rowEnd, p, y * lw, lw) }
            else {
                _ = tmp.withUnsafeMutableBufferPointer { T in decodePackBits(b, rowOff, rowEnd, T.baseAddress!, 0, lw * 2) }
                for x in 0..<lw { p[y * lw + x] = tmp[x * 2] }
            }
            rowOff = rowEnd; y += 1
        }
    }
    return plane
}

/// a layer too large for the working size, box-filtered with premultiplied alpha one source row at a time
private func decodeLayerDownsampled(_ b: UnsafeBufferPointer<UInt8>, _ ch: [Int: (off: Int, end: Int, comp: Int)], _ lw: Int, _ lh: Int,
                                    _ dw: Int, _ dh: Int, _ bpc: Int, _ dst: inout [UInt8]) {
    struct Row { var off: Int, end: Int, comp: Int, counts: Int, rowOff: Int; var raw: [UInt8], buf: [UInt8] }
    func mk(_ i: (off: Int, end: Int, comp: Int)) -> Row {
        Row(off: i.off, end: i.end, comp: i.comp, counts: i.off + 2, rowOff: i.comp == 1 ? i.off + 2 + lh * 2 : i.off + 2,
            raw: [UInt8](repeating: 0, count: lw * bpc), buf: [UInt8](repeating: 0, count: lw))
    }
    func read(_ st: inout Row, _ y: Int) {
        for i in st.raw.indices { st.raw[i] = 0 }
        if st.comp == 0 {
            if st.rowOff < st.end { let n = min(st.end, st.rowOff + lw * bpc) - st.rowOff; for i in 0..<n { st.raw[i] = b[st.rowOff + i] } }
            st.rowOff += lw * bpc
        } else if st.rowOff < st.end && st.counts + y * 2 + 2 <= st.end {
            let rLen = Int(b[st.counts + y * 2]) << 8 | Int(b[st.counts + y * 2 + 1])
            let rowEnd = min(st.end, st.rowOff + rLen)
            let ro = st.rowOff
            _ = st.raw.withUnsafeMutableBufferPointer { R in decodePackBits(b, ro, rowEnd, R.baseAddress!, 0, lw * bpc) }
            st.rowOff = rowEnd
        }
        if bpc == 1 { st.buf = st.raw } else { for x in 0..<lw { st.buf[x] = st.raw[x * 2] } }
    }
    var rs = mk(ch[0]!), gs = mk(ch[1]!), bs = mk(ch[2]!)
    var asr = ch[-1].map(mk)
    var sumR = [Double](repeating: 0, count: dw), sumG = sumR, sumB = sumR
    var sumA = [UInt32](repeating: 0, count: dw), cnts = sumA
    let colMap = (0..<lw).map { min(dw - 1, ($0 * dw) / lw) }
    func flush(_ dy: Int) {
        for i in 0..<dw {
            let c = cnts[i], sa = sumA[i], k = (dy * dw + i) * 4
            if c > 0 && sa > 0 {
                dst[k] = UInt8(min(255, (sumR[i] / Double(sa)).rounded()))
                dst[k + 1] = UInt8(min(255, (sumG[i] / Double(sa)).rounded()))
                dst[k + 2] = UInt8(min(255, (sumB[i] / Double(sa)).rounded()))
                dst[k + 3] = UInt8(min(255, (Double(sa) / Double(c)).rounded()))
            }
            sumR[i] = 0; sumG[i] = 0; sumB[i] = 0; sumA[i] = 0; cnts[i] = 0
        }
    }
    var rowDy = -1
    for y in 0..<lh {
        read(&rs, y); read(&gs, y); read(&bs, y)
        if asr != nil { read(&asr!, y) }
        let dy = min(dh - 1, (y * dh) / lh)
        if dy != rowDy { if rowDy >= 0 { flush(rowDy) }; rowDy = dy }
        for x in 0..<lw {
            let idx = colMap[x], a = asr.map { Double($0.buf[x]) } ?? 255
            sumR[idx] += Double(rs.buf[x]) * a; sumG[idx] += Double(gs.buf[x]) * a; sumB[idx] += Double(bs.buf[x]) * a
            sumA[idx] += UInt32(a); cnts[idx] += 1
        }
    }
    if rowDy >= 0 { flush(rowDy) }
}

/// an Adobe PSD v1 as RigIR: each image layer with its folder path, blend, opacity and visibility, the whole scaled
/// down when it is larger than the working size (2048 a side) or the pixel budget
public func parsePsd(_ data: Data, nameHint: String, px: PixelBudget, cancelled: () -> Bool = { false }) throws -> RigIR {
    if data.count > PSDLimits.maxBytes { throw importError(.tooLarge, "LivLiv import: .psd file is larger than \(PSDLimits.maxBytes) bytes") }
    if data.count < 26 { throw importError(.notAModel, "LivLiv: not a valid Adobe PSD file (missing 8BPS header)") }
    return try data.withUnsafeBytes { raw -> RigIR in
        let b = raw.bindMemory(to: UInt8.self)
        var cur = PsdCursor(b: b)
        if try cur.u32() != 0x38425053 { throw importError(.notAModel, "LivLiv: not a valid Adobe PSD file (missing 8BPS header)") }
        let version = try cur.u16()
        if version != 1 { throw importError(.invalid, "LivLiv: PSD version \(version) is not supported (only PSD v1)") }
        cur.pos = 14
        let height = try cur.u32(), width = try cur.u32(), depth = try cur.u16(), colorMode = try cur.u16()
        if width < 1 || height < 1 || width > PSDLimits.maxCanvas || height > PSDLimits.maxCanvas {
            throw importError(.tooLarge, "LivLiv: PSD canvas \(width)x\(height) is out of range")
        }
        if depth != 8 && depth != 16 { throw importError(.invalid, "LivLiv: PSD bit depth \(depth) is not supported (8 or 16 bit RGB expected)") }
        if colorMode != 3 { throw importError(.invalid, "LivLiv: PSD color mode \(colorMode) is not supported (RGB mode 3 expected)") }
        cur.pos += try cur.u32()
        if cur.pos + 4 > b.count { throw importError(.invalid, "LivLiv: PSD is truncated (image resources)") }
        cur.pos += try cur.u32()
        if cur.pos + 4 > b.count { throw importError(.invalid, "LivLiv: PSD is truncated (layer info)") }
        let layerMaskLen = try cur.u32(), layerMaskEnd = cur.pos + layerMaskLen
        if layerMaskLen == 0 || layerMaskEnd > b.count { throw importError(.invalid, "LivLiv: PSD has no layer records") }
        let layerInfoLen = try cur.u32()
        if layerInfoLen == 0 || cur.pos + layerInfoLen > layerMaskEnd { throw importError(.invalid, "LivLiv: PSD layer info section is empty or truncated") }
        let layerCount = abs(try cur.i16())
        if layerCount == 0 { throw importError(.invalid, "LivLiv: PSD contains 0 layers") }
        if layerCount > Limits.layers { throw importError(.tooLarge, "LivLiv: PSD has \(layerCount) layers, more than \(Limits.layers)") }

        var metas: [PsdLayerMeta] = []
        for i in 0..<layerCount {
            if cur.pos + 18 > layerMaskEnd { throw importError(.invalid, "LivLiv: PSD layer header is truncated") }
            let top = try cur.i32(), left = try cur.i32(), bottom = try cur.i32(), right = try cur.i32()
            let numCh = try cur.u16()
            var channels: [(Int, Int)] = []
            for _ in 0..<numCh { let id = try cur.i16(); channels.append((id, try cur.u32())) }
            if try cur.tag() != "8BIM" { throw importError(.invalid, "LivLiv: PSD layer \(i) missing 8BIM signature") }
            let blend = try cur.tag()
            let opacity = Double(try cur.u8()) / 255
            _ = try cur.u8()
            let flags = try cur.u8()
            _ = try cur.u8()
            let extraLen = try cur.u32(), extraEnd = cur.pos + extraLen
            if extraEnd > layerMaskEnd { throw importError(.invalid, "LivLiv: PSD layer \(i) extra data truncated") }
            cur.pos += try cur.u32()
            cur.pos += try cur.u32()
            let nameLen = try cur.u8()
            try cur.ensure(nameLen)
            var name = String(bytes: b[cur.pos..<cur.pos + nameLen], encoding: .isoLatin1) ?? ""
            cur.pos += nameLen + (4 - ((nameLen + 1) % 4)) % 4
            var sectionType: Int?
            while cur.pos + 12 <= extraEnd {
                let sig = try cur.tag()
                if sig != "8BIM" && sig != "8B64" { break }
                let key = try cur.tag(), len = try cur.u32(), start = cur.pos, blockEnd = min(extraEnd, cur.pos + len)
                if key == "luni" && len >= 4 {
                    let chars = min(255, try cur.u32())
                    if start + 4 + chars * 2 <= blockEnd { try cur.ensure(chars * 2); name = decodeUtf16BE(UnsafeBufferPointer(rebasing: b[cur.pos..<cur.pos + chars * 2])) }
                } else if (key == "lsct" || key == "lsdk") && len >= 4 { sectionType = try cur.u32() }
                cur.pos = start + len + (len % 2)
            }
            cur.pos = extraEnd
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            metas.append(PsdLayerMeta(top: top, left: left, bottom: bottom, right: right, channels: channels.map { (id: $0.0, dataLen: $0.1) },
                                      blend: blend, opacity: opacity, visible: flags & 2 == 0, name: trimmed.isEmpty ? "layer_\(i)" : trimmed,
                                      sectionType: sectionType))
        }
        // folders: PSD stores bottom to top; walking top to bottom, a type 1 / 2 marker opens a folder, type 3 closes it
        var groupNames = [String](repeating: "", count: layerCount)
        var stack: [String] = []
        for i in stride(from: layerCount - 1, through: 0, by: -1) {
            let m = metas[i]
            if m.sectionType == 1 || m.sectionType == 2 { stack.append(m.name) }
            else if m.sectionType == 3 { _ = stack.popLast() }
            else { groupNames[i] = stack.joined(separator: "/") }
        }
        var rawTexels = 0
        for m in metas where m.sectionType == nil {
            let lw = max(0, m.right - m.left), lh = max(0, m.bottom - m.top)
            if lw > PSDLimits.maxLayerSide || lh > PSDLimits.maxLayerSide {
                throw importError(.tooLarge, "LivLiv: PSD layer \"\(m.name)\" is \(lw) × \(lh), past what a PSD can hold")
            }
            rawTexels += lw * lh
        }
        if rawTexels > PSDLimits.maxRawTexels { throw importError(.tooLarge, "LivLiv: PSD layers exceed maximum pixel budget") }
        var ds = 1.0
        if max(width, height) > PSDLimits.workMaxSide || rawTexels > Limits.texels {
            ds = min(1, Double(PSDLimits.workMaxSide) / Double(max(width, height)), (Double(Limits.texels) * 0.75 / Double(max(1, rawTexels))).squareRoot())
        }
        let outW = max(1, Int((Double(width) * ds).rounded())), outH = max(1, Int((Double(height) * ds).rounded()))
        let ir = RigIR(format: .psd, sourceLabel: "Layered Adobe PSD", name: nameHint, canvas: (Double(outW), Double(outH)))
        ir.meta = ["generator": ["name": "livliv-psd-import"]]
        if ds < 1 { ir.fixes.append("Downscaled \(width) × \(height) PSD to \(outW) × \(outH) for browser playback") }
        var total = 0, off = cur.pos
        let bpc = depth / 8
        for i in 0..<layerCount {
            if cancelled() { throw CancellationError() }
            let m = metas[i]
            let lw = max(0, m.right - m.left), lh = max(0, m.bottom - m.top)
            let chStart = off, chEnd = off + m.channels.reduce(0) { $0 + $1.dataLen }
            if chEnd > b.count { ir.warnings.append("PSD layer \"\(m.name)\" channel data truncated"); break }
            if m.sectionType != nil || lw == 0 || lh == 0 { off = chEnd; continue }
            func r(_ v: Int) -> Int { Int((Double(v) * ds).rounded()) }
            let dLeft = ds < 1 ? r(m.left) : m.left, dTop = ds < 1 ? r(m.top) : m.top
            let dw = ds < 1 ? max(1, r(m.right) - dLeft) : lw, dh = ds < 1 ? max(1, r(m.bottom) - dTop) : lh
            total += dw * dh
            if total > Limits.texels { throw importError(.tooLarge, "LivLiv: PSD layers exceed maximum pixel budget") }
            var rgba = try px.rgba(.decode, dw, dh)
            var chOff: [Int: (off: Int, end: Int, comp: Int)] = [:]
            var p = chStart
            for c in m.channels {
                let e = p + c.dataLen
                if c.dataLen >= 2 && [-1, 0, 1, 2].contains(c.id) && chOff[c.id] == nil {
                    let comp = Int(b[p]) << 8 | Int(b[p + 1])
                    if comp == 0 || comp == 1 { chOff[c.id] = (p, e, comp) }
                    else { ir.warnings.append("PSD layer \"\(m.name)\" uses unsupported compression \(comp); skipped") }
                }
                p = e
            }
            off = chEnd
            guard let c0 = chOff[0], let c1 = chOff[1], let c2 = chOff[2] else { continue }
            if dw == lw && dh == lh {
                guard let R = decodeChannel(b, c0.off, c0.end, lw, lh, bpc), let G = decodeChannel(b, c1.off, c1.end, lw, lh, bpc),
                      let B = decodeChannel(b, c2.off, c2.end, lw, lh, bpc) else { continue }
                let A = chOff[-1].flatMap { decodeChannel(b, $0.off, $0.end, lw, lh, bpc) }
                rgba.data.withUnsafeMutableBufferPointer { D in
                    for q in 0..<(dw * dh) { let k = q * 4; D[k] = R[q]; D[k + 1] = G[q]; D[k + 2] = B[q]; D[k + 3] = A?[q] ?? 255 }
                }
            } else {
                decodeLayerDownsampled(b, chOff, lw, lh, dw, dh, bpc, &rgba.data)
            }
            let folder = groupNames[i]
            let sourceGroup: String? = test("(?i)hair|髪|发", folder) ? "hair" : test("(?i)face|head|顔|脸|目|口|眉", folder) ? "head"
                : test("(?i)body|cloth|体|衣", folder) ? "body" : folder.isEmpty && test(#"(?i)^ear|[\s_-]ear|耳"#, m.name) ? "head" : nil
            let role = classifySemanticRole(m.name, "\(folder) \(m.name)", "", sourceGroup ?? "", test("[左右]", m.name) ? .character : .image)
            let L = RigIRLayer(id: "psd_\(i)", name: m.name, role: role, zIndex: Double(i))
            L.sourceGroup = sourceGroup
            L.rgba = rgba
            L.rect = RectPx(x: Double(dLeft), y: Double(dTop), w: Double(dw), h: Double(dh))
            L.visible = m.visible
            L.opacity = m.opacity
            L.blendMode = ["norm": "normal", "mul": "multiply", "scrn": "screen", "lddg": "add"][m.blend.trimmingCharacters(in: .whitespaces)] ?? "normal"
            if isSwingingRole(role) { L.swingHint = (nil, nil, 1) }
            ir.layers.append(L)
        }
        return ir
    }
}

/// a project ZIP (project.json + parts/*.png)
func parseSayakaProject(_ raw: JObj, _ files: ImportFiles, _ baseDir: String, _ nameHint: String) -> RigIR {
    let w = (num(raw["width"]) ?? 1024).rounded(), h = (num(raw["height"]) ?? 1024).rounded()
    let pn = (raw["project_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let ir = RigIR(format: .sayaka, sourceLabel: "Project ZIP (project.json + parts/)", name: pn.isEmpty ? nameHint : pn, canvas: (w, h))
    ir.meta = ["generator": ["name": "livliv-project-zip-import"]]
    let ordered = Array(((raw["layers"] as? [Any]) ?? []).reversed())
    for (i, item) in ordered.enumerated() {
        guard let l = item as? JObj else { continue }
        if jbool(l["visible"]) == false || jbool(l["hidden"]) == true { continue }
        let id = l["id"] as? String ?? "sayaka_\(i)"
        let label = (l["name_jp"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
        guard let found = resolveAsset(files, "parts/\(id).png", baseDir) ?? resolveAsset(files, "raw/\(id).png", baseDir)
                ?? resolveAsset(files, "\(id).png", baseDir) else { continue }
        let role = classifySemanticRole(id, label, "", "", test("[左右]", label) ? .character : .image)
        let ox = num(l["offset_x"]) ?? 0, oy = num(l["offset_y"]) ?? 0, scale = num(l["scale"]) ?? 1
        let L = RigIRLayer(id: id, name: label, role: role, zIndex: Double(i))
        L.sourcePath = found.path; L.blob = found.data; L.fullCanvas = true
        if ox != 0 || oy != 0 || abs(scale - 1) > 1e-4 {
            L.affine = AffinePlacement(scale: scale, rotation: 0, anchor: PointPx(x: w / 2, y: h / 2), position: PointPx(x: w / 2 + ox, y: h / 2 + oy))
        }
        L.opacity = num(l["opacity"]) ?? 1
        L.blendMode = l["blend_mode"] as? String ?? "normal"
        if isSwingingRole(role) { L.swingHint = (nil, nil, 1) }
        ir.layers.append(L)
    }
    return ir
}

/// a folder of RGBA part pictures (with a layers.json / parts.json when it has one)
func parseLooseFolder(_ files: ImportFiles, _ baseDir: String, _ nameHint: String, _ optionalJson: JObj? = nil) -> RigIR {
    if let o = optionalJson, let listed = (o["layers"] as? [Any]) ?? (o["parts"] as? [Any]), !listed.isEmpty {
        let w = (num(o["width"]) ?? num(o["canvasWidth"]) ?? 0).rounded(), h = (num(o["height"]) ?? num(o["canvasHeight"]) ?? 0).rounded()
        let ir = RigIR(format: .loose, sourceLabel: "Generic Layered Rig Folder", name: nameHint, canvas: (w, h))
        ir.meta = ["generator": ["name": "livliv-generic-import"]]
        for (i, item) in listed.enumerated() {
            guard let e = item as? JObj else { continue }
            func s(_ k: String) -> String? { (e[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            let id = e["id"] as? String ?? "layer_\(i)"
            let label = s("name") ?? s("label") ?? id
            let ref = s("file") ?? s("src") ?? s("image") ?? "\(id).png"
            guard let found = resolveAsset(files, ref, baseDir) else { continue }
            let role = classifySemanticRole(id, label, e["role"] as? String ?? "", e["group"] as? String ?? "", .image)
            let L = RigIRLayer(id: id, name: label, role: role, zIndex: num(e["zIndex"]) ?? num(e["z"]) ?? defaultZOrder[role] ?? Double(i))
            L.sourceGroup = e["group"] as? String
            L.sourcePath = found.path; L.blob = found.data
            L.visible = jbool(e["visible"]) != false
            L.opacity = num(e["opacity"]) ?? 1
            if isSwingingRole(role) { L.swingHint = (nil, nil, 1) }
            ir.layers.append(L)
        }
        if !ir.layers.isEmpty { return ir }
    }
    let ir = RigIR(format: .loose, sourceLabel: "Loose RGBA Parts Folder", name: nameHint, canvas: (0, 0))
    ir.meta = ["generator": ["name": "livliv-loose-import"]]
    let skip = "(?i)^(?:full|source|original|master|master_front|composite|preview|thumb|thumbnail|cover|avatar|all|input|reference|ref|sheet)"
    let imgs = files.entries.filter { isImageFile($0.0) && !test("(?i)(?:^|/)(?:thumbs|raw|reference|docs)/", $0.0) }
        .filter { !test(skip, replace(#"\.[^.]+$"#, baseOf($0.0), "", once: true)) }
        .sorted { $0.0.localizedCompare($1.0) == .orderedAscending }
    for (i, (path, data)) in imgs.enumerated() {
        let stem = replace(#"\.[^.]+$"#, baseOf(path), "", once: true)
        let role = classifySemanticRole(stem, stem, "", "", .image)
        let z: Double
        if let g = exec(#"^(\d+)[a-z]?[_\-\s.]"#, stem), let n = g[1].flatMap(Double.init) { z = n * 10 + Double(i) * 0.01 }
        else { z = (defaultZOrder[role] ?? 50) * 10 + Double(i) * 0.01 }
        let L = RigIRLayer(id: stem, name: stem, role: role, zIndex: z)
        L.sourcePath = path; L.blob = data; L.fullCanvas = true
        if isSwingingRole(role) { L.swingHint = (nil, nil, 1) }
        ir.layers.append(L)
    }
    return ir
}
