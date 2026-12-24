// A .k2d layer bundle (K2D1: a JSON manifest, then the layers' pictures), with its mesh-deformed mouth rasterized
// into five viseme frames (import/parsers/k2d.ts)
import Foundation

private func evalCurve(_ k: [Double], _ v: [Double], _ x: Double) -> Double {
    if k.isEmpty || v.isEmpty { return 1 }
    if x <= k[0] { return v[0] }
    let last = min(k.count, v.count) - 1
    if x >= k[last] { return v[last] }
    for i in 0..<last where x <= k[i + 1] {
        let span = k[i + 1] - k[i], t = span > 1e-9 ? (x - k[i]) / span : 0
        return v[i] + (v[i + 1] - v[i]) * t
    }
    return v[last]
}
private func evalColorCurve(_ k: [Double], _ v: [[Double]], _ x: Double) -> [Double] {
    if k.isEmpty || v.isEmpty { return [1, 1, 1] }
    func c(_ a: [Double]) -> [Double] { [a.count > 0 ? a[0] : 1, a.count > 1 ? a[1] : 1, a.count > 2 ? a[2] : 1] }
    if x <= k[0] { return c(v[0]) }
    let last = min(k.count, v.count) - 1
    if x >= k[last] { return c(v[last]) }
    for i in 0..<last where x <= k[i + 1] {
        let span = k[i + 1] - k[i], t = span > 1e-9 ? (x - k[i]) / span : 0
        let a = c(v[i]), b = c(v[i + 1])
        return (0..<3).map { a[$0] + (b[$0] - a[$0]) * t }
    }
    return c(v[last])
}

private struct MouthMesh {
    var id: String, tex: String, nv: Int
    var rest: [Float], uv: [Float], idx: [UInt16]
    var opacity: Double
    var opCh: (k: [Double], v: [Double])?
    var mulCh: (k: [Double], v: [[Double]])?
    var mul: [Double]?
    var axes: [(p: String, k: [Double])]
    var cells: [String: [Int16]]
}

private func le<T: FixedWidthInteger>(_ d: Data, _ t: T.Type) -> [T] {
    let n = d.count / MemoryLayout<T>.size
    var out = [T](repeating: 0, count: n)
    _ = out.withUnsafeMutableBytes { d.copyBytes(to: $0, count: n * MemoryLayout<T>.size) }
    return out.map { T(littleEndian: $0) }
}
private func floats(_ d: Data) -> [Float] { le(d, UInt32.self).map { Float(bitPattern: $0) } }
private func b64(_ s: Any?) -> Data? { (s as? String).flatMap { Data(base64Encoded: $0) } }
private func nums(_ v: Any?) -> [Double] { (v as? [Any] ?? []).map { jnum($0) ?? .nan } }

private func parseMouth(_ raw: Any?) -> (qScale: Double, meshes: [MouthMesh])? {
    guard let o = raw as? JObj, let list = o["meshes"] as? [Any], !list.isEmpty else { return nil }
    let q = jnum(o["qScale"]) ?? 0.05
    var meshes: [MouthMesh] = []
    for item in list {
        guard let m = item as? JObj, let tex = m["tex"] as? String, let restB = b64(m["rest"]), let uvB = b64(m["uv"]), let idxB = b64(m["idx"]) else { continue }
        let rest = floats(restB), uv = floats(uvB), idx = le(idxB, UInt16.self)
        let nv = min(Int(jnum(m["nv"]) ?? Double(rest.count / 2)), rest.count / 2, uv.count / 2)
        if nv < 3 || idx.count < 3 { continue }
        var axes: [(String, [Double])] = [], cells: [String: [Int16]] = [:]
        if let g = m["grid"] as? JObj {
            for a in (g["axes"] as? [Any]) ?? [] { if let a = a as? JObj, let p = a["p"] as? String, a["k"] is [Any] { axes.append((p, nums(a["k"]))) } }
            for c in (g["cells"] as? [Any]) ?? [] {
                if let c = c as? JObj, let key = c["c"] as? [Any], let d = b64(c["d"]) {
                    cells[key.map { jnum($0).map { String(Int($0)) } ?? "\($0)" }.joined(separator: ",")] = le(d, Int16.self)
                }
            }
        }
        let op = (m["opCh"] as? JObj).flatMap { o in o["k"] is [Any] && o["v"] is [Any] ? (nums(o["k"]), nums(o["v"])) : nil }
        let mul = (m["mulCh"] as? JObj).flatMap { o in o["k"] is [Any] && o["v"] is [Any] ? (nums(o["k"]), (o["v"] as! [Any]).map(nums)) : nil }
        meshes.append(MouthMesh(id: m["id"] as? String ?? tex, tex: tex, nv: nv, rest: rest, uv: uv, idx: idx, opacity: jnum(m["opacity"]) ?? 1,
                                opCh: op, mulCh: mul, mul: m["mul"] is [Any] ? nums(m["mul"]) : nil, axes: axes, cells: cells))
    }
    return meshes.isEmpty ? nil : (q, meshes)
}

private func deformed(_ m: MouthMesh, _ q: Double, _ openY: Double, _ form: Double) -> [Float] {
    var out = m.rest
    if m.axes.isEmpty || m.cells.isEmpty { return out }
    func bracket(_ k: [Double], _ v: Double) -> (Int, Int, Double) {
        if v <= k[0] { return (0, 0, 0) }
        let last = k.count - 1
        if v >= k[last] { return (last, last, 0) }
        for i in 0..<last where v <= k[i + 1] { let s = k[i + 1] - k[i]; return (i, i + 1, s > 1e-9 ? (v - k[i]) / s : 0) }
        return (last, last, 0)
    }
    func val(_ p: String) -> Double { p == "ParamMouthOpenY" ? openY : p == "ParamMouthForm" ? form : 0 }
    func at(_ c: [Int16]?, _ k: Int) -> Double? { c.flatMap { k < $0.count ? Double($0[k]) : nil } }
    if m.axes.count == 1 {
        let (i0, i1, t) = bracket(m.axes[0].k, val(m.axes[0].p))
        let d0 = m.cells["\(i0)"], d1 = m.cells["\(i1)"]
        for k in out.indices { let a = at(d0, k) ?? 0, b = at(d1, k) ?? a; out[k] += Float((a * (1 - t) + b * t) * q) }
    } else {
        let (i0, i1, tx) = bracket(m.axes[0].k, val(m.axes[0].p)), (j0, j1, ty) = bracket(m.axes[1].k, val(m.axes[1].p))
        let c00 = m.cells["\(i0),\(j0)"], c10 = m.cells["\(i1),\(j0)"], c01 = m.cells["\(i0),\(j1)"], c11 = m.cells["\(i1),\(j1)"]
        let w00 = (1 - tx) * (1 - ty), w10 = tx * (1 - ty), w01 = (1 - tx) * ty, w11 = tx * ty
        for k in out.indices {
            out[k] += Float(((at(c00, k) ?? 0) * w00 + (at(c10, k) ?? 0) * w10 + (at(c01, k) ?? 0) * w01 + (at(c11, k) ?? 0) * w11) * q)
        }
    }
    return out
}

private func rasterize(_ dst: inout ImageRGBA, _ offX: Double, _ offY: Double, _ v: [Float], _ uv: [Float], _ idx: [UInt16], _ tex: ImageRGBA,
                       _ alphaScale: Double, _ tint: [Double], _ px: PixelBudget) throws {
    if alphaScale <= 1e-3 { return }
    let tw = tex.width, th = tex.height, dw = dst.width, dh = dst.height
    var t = 0
    while t + 2 < idx.count {
        let i0 = Int(idx[t]), i1 = Int(idx[t + 1]), i2 = Int(idx[t + 2]); t += 3
        guard max(i0, i1, i2) * 2 + 1 < min(v.count, uv.count) else { continue }
        let x0 = Double(v[i0 * 2]) - offX, y0 = Double(v[i0 * 2 + 1]) - offY, x1 = Double(v[i1 * 2]) - offX, y1 = Double(v[i1 * 2 + 1]) - offY
        let x2 = Double(v[i2 * 2]) - offX, y2 = Double(v[i2 * 2 + 1]) - offY
        let area = (x1 - x0) * (y2 - y0) - (y1 - y0) * (x2 - x0)
        if abs(area) < 1e-5 { continue }
        let invA = 1 / area
        let minX = max(0, Int(min(x0, x1, x2).rounded(.down))), maxX = min(dw - 1, Int(max(x0, x1, x2).rounded(.up)))
        let minY = max(0, Int(min(y0, y1, y2).rounded(.down))), maxY = min(dh - 1, Int(max(y0, y1, y2).rounded(.up)))
        if maxX >= minX && maxY >= minY { try px.charge(.draw, (maxX - minX + 1) * (maxY - minY + 1)) } else { continue }
        let u0 = Double(uv[i0 * 2]), v0 = Double(uv[i0 * 2 + 1]), u1 = Double(uv[i1 * 2]), v1 = Double(uv[i1 * 2 + 1]), u2 = Double(uv[i2 * 2]), v2 = Double(uv[i2 * 2 + 1])
        let tri = Tri(x0: x0, y0: y0, x1: x1, y1: y1, x2: x2, y2: y2, invA: invA, u0: u0, v0: v0, u1: u1, v1: v1, u2: u2, v2: v2)
        tex.data.withUnsafeBufferPointer { td in
            dst.data.withUnsafeMutableBufferPointer { D in
                fillTri(tri, minX, maxX, minY, maxY, td, tw, th, D, dw, alphaScale, tint)
            }
        }
    }
}

private struct Tri { var x0, y0, x1, y1, x2, y2, invA, u0, v0, u1, v1, u2, v2: Double }

private func fillTri(_ T: Tri, _ minX: Int, _ maxX: Int, _ minY: Int, _ maxY: Int, _ td: UnsafeBufferPointer<UInt8>, _ tw: Int, _ th: Int,
                     _ D: UnsafeMutableBufferPointer<UInt8>, _ dw: Int, _ alphaScale: Double, _ tint: [Double]) {
    let x0 = T.x0, y0 = T.y0, x1 = T.x1, y1 = T.y1, x2 = T.x2, y2 = T.y2, invA = T.invA
    for py in minY...maxY {
        let cy = Double(py) + 0.5
        for pxx in minX...maxX {
            let cx = Double(pxx) + 0.5
            let w0: Double = ((x1 - cx) * (y2 - cy) - (y1 - cy) * (x2 - cx)) * invA
            let w1: Double = ((x2 - cx) * (y0 - cy) - (y2 - cy) * (x0 - cx)) * invA
            let w2: Double = 1 - w0 - w1
            if w0 < -1e-4 || w1 < -1e-4 || w2 < -1e-4 { continue }
            let uu: Double = T.u0 * w0 + T.u1 * w1 + T.u2 * w2
            let vv: Double = T.v0 * w0 + T.v1 * w1 + T.v2 * w2
            let fx = uu * Double(tw - 1), fy = vv * Double(th - 1)
            let sx0 = max(0, min(tw - 1, Int(fx.rounded(.down)))), sy0 = max(0, min(th - 1, Int(fy.rounded(.down))))
            let sx1 = min(tw - 1, sx0 + 1), sy1 = min(th - 1, sy0 + 1)
            let tx: Double = max(0, min(1, fx - Double(sx0))), ty: Double = max(0, min(1, fy - Double(sy0)))
            let o00 = (sy0 * tw + sx0) * 4, o10 = (sy0 * tw + sx1) * 4, o01 = (sy1 * tw + sx0) * 4, o11 = (sy1 * tw + sx1) * 4
            let a00 = Double(td[o00 + 3]), a10 = Double(td[o10 + 3]), a01 = Double(td[o01 + 3]), a11 = Double(td[o11 + 3])
            let top: Double = a00 * (1 - tx) + a10 * tx, bot: Double = a01 * (1 - tx) + a11 * tx
            let a: Double = (top * (1 - ty) + bot * ty) / 255
            let sa = a * alphaScale
            if sa <= 1e-3 { continue }
            let k = (py * dw + pxx) * 4
            let da = Double(D[k + 3]) / 255, oa = sa + da * (1 - sa)
            if oa <= 1e-5 { continue }
            for c in 0..<3 {
                let p00 = Double(td[o00 + c]) * a00 / 255, p10 = Double(td[o10 + c]) * a10 / 255
                let p01 = Double(td[o01 + c]) * a01 / 255, p11 = Double(td[o11 + c]) * a11 / 255
                let pt: Double = p00 * (1 - tx) + p10 * tx, pb: Double = p01 * (1 - tx) + p11 * tx
                let pm: Double = pt * (1 - ty) + pb * ty
                let sc: Double = min(255, (a > 1e-4 ? pm / a : 0) * tint[c])
                D[k + c] = u8((sc * sa + Double(D[k + c]) * da * (1 - sa)) / oa)
            }
            D[k + 3] = u8(oa * 255)
        }
    }
}

private func curveEyeRect(_ c: Any?) -> RectPx? {
    guard let o = c as? JObj, let xa = jnum(o["xa"]), let xb = jnum(o["xb"]) else { return nil }
    let U = nums(o["U"]), L = nums(o["L"])
    if U.isEmpty || L.isEmpty { return nil }
    let y0 = U.min()!, y1 = L.max()!
    return RectPx(x: min(xa, xb), y: y0, w: max(4, abs(xb - xa)), h: max(4, y1 - y0))
}

/// a .k2d (K2D1) bundle
func parseK2d(_ bytes: Data, nameHint: String, px: PixelBudget) throws -> RigIR {
    if bytes.count > Zip.maxBytes { throw importError(.tooLarge, "LivLiv import: .k2d file is larger than \(Zip.maxBytes) bytes") }
    let b = [UInt8](bytes.prefix(8))
    if bytes.count < 12 || b[0] != 0x4b || b[1] != 0x32 || b[2] != 0x44 || b[3] != 0x31 { throw importError(.notAModel, "LivLiv: not a valid K2D1 bundle") }
    let jsonLen = Int(b[4]) | Int(b[5]) << 8 | Int(b[6]) << 16 | Int(b[7]) << 24
    if jsonLen == 0 || jsonLen > Limits.modelJson || 8 + jsonLen > bytes.count { throw importError(.invalid, "LivLiv: K2D1 manifest length is out of range") }
    let s0 = bytes.startIndex
    guard let raw = (try? parseJSON(bytes.subdata(in: (s0 + 8)..<(s0 + 8 + jsonLen)))) as? JObj else { throw importError(.invalid, "LivLiv: K2D1 manifest is not JSON") }
    let base = 8 + jsonLen
    let size = raw["size"] as? [Any] ?? [2048, 2048]
    let w = max(16, (jnum(size.first) ?? 2048).rounded()), h = max(16, (jnum(size.count > 1 ? size[1] : nil) ?? 2048).rounded())
    let ir = RigIR(format: .k2d, sourceLabel: "Layer bundle (.k2d K2D1)", name: tstr(raw["name"]) ?? nameHint, canvas: (w, h), lrConvention: .character)
    ir.meta = ["generator": ["name": "livliv-k2d-import"]]
    let face = raw["face"] as? JObj ?? [:]
    let cx = jnum(face["cx"]), cy = jnum(face["cy"])
    if let cx, let cy {
        ir.landmarks.headCenter = PointPx(x: cx, y: cy)
        if let rx = jnum(face["rx"]), let ry = jnum(face["ry"]) { ir.landmarks.faceRadius = (rx, ry) }
    }
    if let ny = jnum(face["neckY"]) ?? jnum(raw["neckY"]) { ir.landmarks.neckPivot = PointPx(x: cx ?? w / 2, y: ny) }
    if let wy = jnum(raw["waistY"]) { ir.landmarks.hipY = wy }
    if let curves = raw["curves"] as? JObj {
        let er = curveEyeRect(curves["eyeR"]), el = curveEyeRect(curves["eyeL"])
        if let er, let el { let cr = er.x + er.w / 2, cl = el.x + el.w / 2; ir.landmarks.eyeL = cr <= cl ? er : el; ir.landmarks.eyeR = cr <= cl ? el : er }
        else if let er { ir.landmarks.eyeL = er } else if let el { ir.landmarks.eyeR = el }
        if let cm = curves["mouth"] as? JObj, let xa = jnum(cm["xa"]), let xb = jnum(cm["xb"]) {
            let my = nums(cm["Y"])
            if !my.isEmpty {
                let y0 = my.min()!, y1 = my.max()!, mw = max(8, abs(xb - xa)), mh = max(12, y1 - y0 + mw * 0.25)
                ir.landmarks.mouth = RectPx(x: min(xa, xb), y: (y0 + y1) / 2 - mh / 2, w: mw, h: mh)
            }
        }
    }
    let mouth = parseMouth(raw["p2lMouth"])
    let mouthTex = Set(mouth?.meshes.map(\.tex) ?? [])
    var mouthBlobs: [String: Data] = [:]
    var mouthZ = 40.0
    let rawLayers = raw["layers"] as? [Any] ?? []
    if rawLayers.count > Limits.layers { throw importError(.tooLarge, "LivLiv: K2D has \(rawLayers.count) layers, more than \(Limits.layers)") }
    for (i, item) in rawLayers.enumerated() {
        guard let l = item as? JObj else { continue }
        let lname = tstr(l["name"]) ?? "k2d_layer_\(i)"
        let path = l["path"] as? String ?? ""
        guard let off = jnum(l["off"]).map(Int.init), let len = jnum(l["len"]).map(Int.init), off >= 0, len > 0, base + off + len <= bytes.count else {
            ir.warnings.append("K2D layer \"\(lname)\" has invalid byte slice"); continue
        }
        let mime = nstr(l["mime"]) ?? "image/webp"
        let blob = bytes.subdata(in: (s0 + base + off)..<(s0 + base + off + len))
        if mouthTex.contains(lname) || test("(?i)口P2L", lname) || test("(?i)口P2L", path) { mouthBlobs[lname] = blob; mouthZ = Double(i); continue }
        var group: String?
        if test("(?i)後ろ髪|back.?hair", path) { group = "hair_back" }
        else if test("(?i)前髪|front.?hair|bang", path) { group = "hair_front" }
        else if test("(?i)髪|hair", path) { group = "hair" }
        else if test("(?i)頭|顔|目|瞳|口|眉|耳|ピン留め|face|head", path) { group = "head" }
        else if test("(?i)体|上半身|下半身|下装|腕|body", path) { group = "body" }
        var role = classifySemanticRole(lname, lname, "", group ?? "", .character)
        if [.unknown, .body, .accessory].contains(role) && test("(?i)ピン留め|頭飾|髪飾", path) { role = .headwear }
        else if role == .unknown && test("(?i)下装|スカート", path) { role = .skirt }
        else if role == .unknown && test("(?i)上半身|体", path) { role = .body }
        let lw = jnum(l["w"]) ?? 0, lh = jnum(l["h"]) ?? 0
        let L = RigIRLayer(id: "k2d_\(i)", name: lname, role: role, zIndex: Double(i))
        L.sourceGroup = group; L.sourcePath = "\(lname).\(mime.contains("png") ? "png" : "webp")"; L.blob = blob
        L.rect = lw > 0 && lh > 0 ? RectPx(x: jnum(l["x"]) ?? 0, y: jnum(l["y"]) ?? 0, w: lw, h: lh) : nil
        L.visible = !(jbool(l["hidden"]) == true || jbool(l["visible"]) == false)
        L.opacity = jnum(l["opacity"]) ?? 1; L.blendMode = l["blend"] as? String
        if isSwingingRole(role) { L.swingHint = (nil, nil, 1) }
        ir.layers.append(L)
    }
    if let mouth, !mouthBlobs.isEmpty {
        do {
            var tex: [String: ImageRGBA] = [:]
            for (n, d) in mouthBlobs where mouthTex.contains(n) { tex[n] = try px.decode(d, n) }
            let poses: [(SemanticRole, String, Double, Double)] = [(.mouth_closed, "k2d_mouth_closed", 0, 0), (.mouth_half, "k2d_mouth_half", 0.42, 0),
                                                                    (.mouth_open, "k2d_mouth_open", 1, 0), (.mouth_round, "k2d_mouth_round", 0.62, -1),
                                                                    (.mouth_wide, "k2d_mouth_wide", 0.62, 1)]
            var bx0 = w, by0 = h, bx1 = 0.0, by1 = 0.0
            let byPose = poses.map { p in mouth.meshes.map { m -> [Float] in
                let v = deformed(m, mouth.qScale, p.2, p.3)
                var k = 0
                while k + 1 < v.count { bx0 = min(bx0, Double(v[k])); bx1 = max(bx1, Double(v[k])); by0 = min(by0, Double(v[k + 1])); by1 = max(by1, Double(v[k + 1])); k += 2 }
                return v
            } }
            let pad = 4.0
            let rx0 = max(0, bx0.rounded(.down) - pad), ry0 = max(0, by0.rounded(.down) - pad)
            let rx1 = min(w, bx1.rounded(.up) + pad), ry1 = min(h, by1.rounded(.up) + pad)
            let rw = Int(rx1 - rx0), rh = Int(ry1 - ry0)
            if rw >= 4 && rh >= 4 && rw <= 512 && rh <= 512 {
                for (pi, pose) in poses.enumerated() {
                    var buf = try px.rgba(.make, rw, rh)
                    for (mi, m) in mouth.meshes.enumerated() {
                        guard let t = tex[m.tex] else { continue }
                        var alpha = m.opacity
                        if let o = m.opCh { alpha *= evalCurve(o.k, o.v, pose.2) }
                        var tint: [Double] = [1, 1, 1]
                        if let mm = m.mul { for c in 0..<min(3, mm.count) where mm[c].isFinite { tint[c] = mm[c] } }
                        if let mc = m.mulCh { let tc = evalColorCurve(mc.k, mc.v, pose.2); tint = (0..<3).map { tint[$0] * tc[$0] } }
                        try rasterize(&buf, rx0, ry0, byPose[pi][mi], m.uv, m.idx, t, alpha, tint, px)
                    }
                    let L = RigIRLayer(id: pose.1, name: pose.1, role: pose.0, zIndex: mouthZ + Double(pi) * 0.01)
                    L.sourceGroup = "head"; L.rgba = buf; L.rect = RectPx(x: rx0, y: ry0, w: Double(rw), h: Double(rh)); L.visible = true; L.opacity = 1
                    ir.layers.append(L)
                }
            }
        } catch {
            ir.warnings.append("Could not rasterize K2D P2L mouth meshes: \(error)")
        }
    }
    return ir
}
