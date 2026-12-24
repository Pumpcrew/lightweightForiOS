// The part-list manifests of other tools (import/parsers/*.ts): rig.json part lists, ...
import Foundation

func fnum(_ v: Any?) -> Double? { jnum(v) }
func fstr(_ v: Any?) -> String? { v as? String }
/// a non-empty trimmed string
func tstr(_ v: Any?) -> String? { (v as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } }
/// a non-empty string as it is
func nstr(_ v: Any?) -> String? { (v as? String).flatMap { $0.isEmpty ? nil : $0 } }

private func ptFrom(_ v: Any?, _ w: Double, _ h: Double) -> PointPx? {
    if let a = v as? [Any], a.count >= 2, let x = fnum(a[0]), let y = fnum(a[1]) {
        return abs(x) <= 2 && abs(y) <= 2 ? PointPx(x: x * w, y: y * h) : PointPx(x: x, y: y)
    }
    if let o = v as? JObj, let x = fnum(o["x"]), let y = fnum(o["y"]) {
        return abs(x) <= 2 && abs(y) <= 2 ? PointPx(x: x * w, y: y * h) : PointPx(x: x, y: y)
    }
    return nil
}
private func rectFrom(_ v: Any?, _ w: Double, _ h: Double) -> RectPx? {
    guard let o = v as? JObj, let x = fnum(o["x"]), let y = fnum(o["y"]), let rw = fnum(o["w"]), let rh = fnum(o["h"]) else { return nil }
    if abs(x) <= 2 && abs(y) <= 2 && abs(rw) <= 2 && abs(rh) <= 2 { return RectPx(x: (x - rw / 2) * w, y: (y - rh / 2) * h, w: rw * w, h: rh * h) }
    return RectPx(x: x, y: y, w: rw, h: rh)
}
private func boundsPxFrom(_ v: Any?, _ w: Double, _ h: Double) -> RectPx? {
    guard let o = v as? JObj, let x = fnum(o["x"]), let y = fnum(o["y"]), let rw = fnum(o["w"]), let rh = fnum(o["h"]), rw > 0, rh > 0 else { return nil }
    if rw <= 1.05 && rh <= 1.05 && x <= 1.05 && y <= 1.05 { return RectPx(x: x * w, y: y * h, w: rw * w, h: rh * h) }
    return RectPx(x: x, y: y, w: rw, h: rh)
}

/// a rig.json part list (canvasWidth / canvasHeight, or width / height with landmarks)
func parseLangCoreOrReturn7(_ raw: JObj, _ files: ImportFiles, _ baseDir: String, _ nameHint: String, _ kind: ExternalFormat) -> RigIR {
    let w = fnum(raw["canvasWidth"]) ?? fnum(raw["width"]) ?? 1024, h = fnum(raw["canvasHeight"]) ?? fnum(raw["height"]) ?? 1024
    let ir = RigIR(format: kind, sourceLabel: kind == .langcore ? "Part list (rig.json)" : "Part list with landmarks (rig.json)",
                   name: tstr(raw["modelName"]) ?? tstr(raw["name"]) ?? nameHint, canvas: (w.rounded(), h.rounded()), lrConvention: .character)
    ir.meta = ["generator": ["name": kind == .langcore ? "livliv-rig-json-import" : "livliv-rig-landmarks-import"]]
    let lm = raw["landmarks"] as? JObj ?? [:]
    var L = RigIRLandmarks()
    L.headPivot = ptFrom(raw["headPivot"] ?? lm["headPivot"], w, h)
    L.neckPivot = ptFrom(raw["neckPivot"] ?? lm["neckPivot"], w, h)
    L.headCenter = ptFrom(lm["headCenter"], w, h)
    if let fr = lm["faceRadius"] as? JObj, let rx = fnum(fr["rx"]), let ry = fnum(fr["ry"]) { L.faceRadius = (rx <= 1 ? rx * w : rx, ry <= 1 ? ry * h : ry) }
    func around(_ p: PointPx?, _ fw: Double, _ fh: Double) -> RectPx? { p.map { RectPx(x: $0.x - w * fw / 2, y: $0.y - h * fh / 2, w: w * fw, h: h * fh) } }
    let eyeA = rectFrom(lm["eyeR"] ?? lm["leftEye"], w, h) ?? around(ptFrom(raw["eyeRCenter"], w, h), 0.06, 0.03)
    let eyeB = rectFrom(lm["eyeL"] ?? lm["rightEye"], w, h) ?? around(ptFrom(raw["eyeLCenter"], w, h), 0.06, 0.03)
    if let a = eyeA, let b = eyeB { let ca = a.x + a.w / 2, cb = b.x + b.w / 2; L.eyeL = ca <= cb ? a : b; L.eyeR = ca <= cb ? b : a }
    else if let a = eyeA { L.eyeL = a } else if let b = eyeB { L.eyeR = b }
    if let m = rectFrom(lm["mouth"], w, h) ?? ptFrom(raw["mouthCenter"], w, h).map({ RectPx(x: $0.x - w * 0.03, y: $0.y - h * 0.01, w: w * 0.06, h: h * 0.02) }) { L.mouth = m }
    if let a = ptFrom(lm["browR"] ?? lm["leftBrow"], w, h), let b = ptFrom(lm["browL"] ?? lm["rightBrow"], w, h) {
        let bw = w * 0.06, bh = h * 0.016, l = a.x <= b.x ? a : b, r = a.x <= b.x ? b : a
        L.browL = RectPx(x: l.x - bw / 2, y: l.y - bh / 2, w: bw, h: bh); L.browR = RectPx(x: r.x - bw / 2, y: r.y - bh / 2, w: bw, h: bh)
    }
    if let a = ptFrom(lm["cheekR"] ?? lm["leftCheek"], w, h), let b = ptFrom(lm["cheekL"] ?? lm["rightCheek"], w, h) { L.cheekL = a.x <= b.x ? a : b; L.cheekR = a.x <= b.x ? b : a }
    if let a = ptFrom(lm["earR"], w, h), let b = ptFrom(lm["earL"], w, h) { L.earL = a.x <= b.x ? a : b; L.earR = a.x <= b.x ? b : a }
    if let br = ptFrom(lm["bangsRoot"], w, h) { L.hairRootY = br.y }
    if lm["bustCenter"] is JObj, let b = rectFrom(lm["bustCenter"], w, h) { L.chest = (b.x + b.w / 2, b.y + b.h / 2, b.w / 2, b.h / 2) }
    ir.landmarks = L
    for (i, item) in ((raw["parts"] as? [Any]) ?? []).enumerated() {
        guard let p = item as? JObj else { continue }
        let id = tstr(p["id"]) ?? "part_\(i)"
        let label = nstr(p["name"]) ?? nstr(p["nameZh"]) ?? id
        let ref = nstr(p["src"]) ?? nstr(p["imageUrl"]) ?? nstr(p["file"]) ?? "parts/\(id).png"
        guard let found = resolveAsset(files, ref, baseDir) else { ir.warnings.append("Missing part image for \"\(id)\" (\(ref))"); continue }
        let sourceGroup = p["group"] as? String
        let role = classifySemanticRole(id, label, p["role"] as? String ?? "", sourceGroup ?? "", .character)
        let pivot = ptFrom(p["pivot"], w, h), fullCanvas = jbool(p["fullCanvas"]) == true, physics = fnum(p["physicsWeight"])
        let l = RigIRLayer(id: id, name: label, role: role, zIndex: fnum(p["zIndex"]) ?? Double(i))
        l.sourceGroup = sourceGroup; l.sourcePath = found.path; l.blob = found.data
        l.rect = fullCanvas ? nil : boundsPxFrom(p["bounds"], w, h)
        l.fullCanvas = fullCanvas; l.pivot = pivot; l.depthHint = fnum(p["depth"]); l.clipBy = tstr(p["clipBy"])
        l.visible = jbool(p["visible"]) != false; l.opacity = fnum(p["opacity"]) ?? 1
        if isSwingingRole(role) || (physics != nil && physics! >= 0.45 && role != .front_hair && role != .back_hair) { l.swingHint = (pivot, nil, physics ?? 1) }
        ir.layers.append(l)
    }
    return ir
}

// MARK: - komarig / mixel / zero-sdk part rigs (parsers/komarig.ts)

private func ptNormOrPx(_ v: Any?, _ w: Double, _ h: Double) -> PointPx? {
    guard let o = v as? JObj, let x = fnum(o["x"]), let y = fnum(o["y"]) else { return nil }
    return abs(x) <= 2 && abs(y) <= 2 ? PointPx(x: x * w, y: y * h) : PointPx(x: x, y: y)
}
private func centerRect(_ v: Any?, _ w: Double, _ h: Double) -> RectPx? {
    guard let o = v as? JObj, let x = fnum(o["x"]), let y = fnum(o["y"]), let rw = fnum(o["w"]) else { return nil }
    let hv = fnum(o["h"]) ?? rw * 0.35
    let norm = abs(x) <= 2 && abs(y) <= 2 && abs(rw) <= 2 && abs(hv) <= 2
    let pw = norm ? rw * w : rw, ph = norm ? hv * h : hv, px = norm ? x * w : x, py = norm ? y * h : y
    return RectPx(x: px - pw / 2, y: py - ph / 2, w: pw, h: ph)
}
private func boundsRect(_ v: Any?, _ w: Double, _ h: Double) -> RectPx? {
    guard let o = v as? JObj, let x = fnum(o["x"]), let y = fnum(o["y"]), let rw = fnum(o["w"]), let rh = fnum(o["h"]), rw > 0, rh > 0 else { return nil }
    let norm = abs(x) <= 1.05 && abs(y) <= 1.05 && rw <= 1.05 && rh <= 1.05
    return norm ? RectPx(x: x * w, y: y * h, w: rw * w, h: rh * h) : RectPx(x: x, y: y, w: rw, h: rh)
}
private func cropRegionFrom(_ v: Any?) -> SourceCrop? {
    guard let o = v as? JObj else { return nil }
    let x0 = fnum(o["xMin"]) ?? 0, x1 = fnum(o["xMax"]) ?? 1, y0 = fnum(o["yMin"]) ?? 0, y1 = fnum(o["yMax"]) ?? 1
    if x0 <= 0 && y0 <= 0 && x1 >= 1 && y1 >= 1 { return nil }
    if x1 <= x0 || y1 <= y0 { return nil }
    return SourceCrop(unit: .norm, x0: x0, y0: y0, x1: x1, y1: y1)
}

/// a komarig/v1 (or its history backup), mixel.<kind>.rig.v1 or zero-sdk-<kind>-rig/v1 part rig
func parseKomaMixelOrZeroSdk(_ raw: JObj, _ files: ImportFiles, _ baseDir: String, _ nameHint: String, _ format: ExternalFormat, depth: Int = 0) throws -> RigIR {
    if raw["schema"] as? String == "komarig-history/v1", let models = raw["models"] as? [Any], let first = models.first as? JObj {
        var folder = first["folder"] as? String ?? ""
        if !folder.isEmpty && !folder.hasSuffix("/") { folder += "/" }
        if let sub = resolveAsset(files, "\(folder)rig.model.json", baseDir) {
            if sub.data.count > Limits.modelJson { throw importError(.tooLarge, "LivLiv import: \(sub.path) is larger than \(Limits.modelJson) bytes") }
            guard let subJson = (try? parseJSON(sub.data)) as? JObj else { throw importError(.invalid, "LivLiv import: \(sub.path) is not a part rig") }
            if subJson["schema"] as? String == "komarig-history/v1" || depth > 0 {
                throw importError(.invalid, "LivLiv import: a history backup points at another history backup")
            }
            try checkPartLists(subJson)
            return try parseKomaMixelOrZeroSdk(subJson, files, dirOf(sub.path), first["name"] as? String ?? nameHint, .komarig, depth: 1)
        }
    }
    let doc = raw["model"] as? JObj ?? raw
    let w = fnum(doc["width"]) ?? fnum(raw["width"]) ?? 1024, h = fnum(doc["height"]) ?? fnum(raw["height"]) ?? 1024
    let label = format == .komarig ? "Part rig (komarig/v1)" : format == .mixel ? "Part rig with wardrobe (rig.v1)" : "Part rig with crop regions (rig/v1)"
    let ir = RigIR(format: format, sourceLabel: label, name: tstr(doc["name"]) ?? tstr(raw["name"]) ?? nameHint, canvas: (w.rounded(), h.rounded()), lrConvention: .image)
    ir.meta = ["generator": ["name": raw["generator"] as? String ?? "\(format.rawValue)-import"]]
    let lm = doc["landmarks"] as? JObj ?? [:]
    var L = RigIRLandmarks()
    L.headPivot = ptNormOrPx(lm["headPivot"], w, h); L.headCenter = ptNormOrPx(lm["headCenter"], w, h)
    if let fr = lm["faceRadius"] as? JObj, let rx = fnum(fr["rx"]), let ry = fnum(fr["ry"]) { L.faceRadius = (rx <= 1 ? rx * w : rx, ry <= 1 ? ry * h : ry) }
    let eL = centerRect(lm["leftEye"], w, h), eR = centerRect(lm["rightEye"], w, h)
    if let a = eL, let b = eR { let cl = a.x + a.w / 2, cr = b.x + b.w / 2; L.eyeL = cl <= cr ? a : b; L.eyeR = cl <= cr ? b : a }
    else if let a = eL { L.eyeL = a } else if let b = eR { L.eyeR = b }
    L.mouth = centerRect(lm["mouth"], w, h); L.browL = centerRect(lm["leftBrow"], w, h); L.browR = centerRect(lm["rightBrow"], w, h)
    L.cheekL = ptNormOrPx(lm["leftCheek"], w, h); L.cheekR = ptNormOrPx(lm["rightCheek"], w, h)
    if let b = ptNormOrPx(lm["bangsRoot"], w, h) { L.hairRootY = b.y }
    if let b = centerRect(lm["bustCenter"], w, h) { L.chest = (b.x + b.w / 2, b.y + b.h / 2, b.w / 2, b.h / 2) }
    if let sx = fnum(doc["eyeSplitX"]) { L.eyeSplitX = sx <= 2 ? sx * w : sx }
    ir.landmarks = L
    var wardrobe: [String: (toggle: String, group: String?, on: Bool)] = [:]
    if let wd = (doc["wardrobe"] ?? raw["wardrobe"]) as? JObj {
        for s in (wd["slots"] as? [Any]) ?? [] {
            guard let so = s as? JObj else { continue }
            let gid = so["id"] as? String, def = so["defaultOptionId"] as? String
            for opt in (so["options"] as? [Any]) ?? [] {
                guard let oo = opt as? JObj else { continue }
                let optId = oo["id"] as? String ?? ""
                for pid in (oo["partIds"] as? [Any]) ?? [] {
                    if let pid = pid as? String, !optId.isEmpty {
                        wardrobe[pid] = ("\(gid.flatMap { $0.isEmpty ? nil : $0 } ?? "slot")_\(optId)", gid, def.map { optId == $0 } ?? true)
                    }
                }
            }
        }
    }
    let parts = (doc["parts"] as? [Any]) ?? (raw["parts"] as? [Any]) ?? []
    var roleToId: [String: String] = [:]
    for (i, item) in parts.enumerated() {
        guard let p = item as? JObj else { continue }
        let id = tstr(p["id"]) ?? "part_\(i)"
        if let r = p["role"] as? String, !r.isEmpty, roleToId[r] == nil { roleToId[r] = id }
    }
    for (i, item) in parts.enumerated() {
        guard let p = item as? JObj else { continue }
        let id = tstr(p["id"]) ?? "part_\(i)"
        let label = nstr(p["name"]) ?? id
        let ref = nstr(p["file"]) ?? nstr(p["imageUrl"]) ?? nstr(p["src"]) ?? "parts/\(id).png"
        guard let found = resolveAsset(files, ref, baseDir) else { ir.warnings.append("Missing part image for \"\(id)\" (\(ref))"); continue }
        let sourceGroup = (p["group"] as? String) ?? (p["physicsGroup"] as? String)
        let role = classifySemanticRole(id, label, p["role"] as? String ?? "", sourceGroup ?? "", .image)
        let crop = cropRegionFrom(p["cropRegion"]), pivot = ptNormOrPx(p["pivot"], w, h), physics = fnum(p["physicsWeight"])
        let l = RigIRLayer(id: id, name: label, role: role, zIndex: fnum(p["zIndex"]) ?? Double(i))
        l.sourceGroup = sourceGroup; l.sourcePath = found.path; l.blob = found.data
        l.rect = crop == nil ? boundsRect(p["bounds"], w, h) : nil
        l.crop = crop; l.pivot = pivot; l.depthHint = fnum(p["depth"])
        l.clipBy = (p["clipBy"] as? String) ?? (p["maskRole"] as? String).flatMap { roleToId[$0] }
        l.visible = jbool(p["visible"]) != false; l.opacity = fnum(p["opacity"]) ?? 1
        if let wi = wardrobe[id] { l.toggle = wi.toggle; l.toggleGroup = wi.group; l.toggleDefault = wi.on }
        if isSwingingRole(role) || (physics != nil && physics! >= 0.45 && role != .front_hair && role != .back_hair) { l.swingHint = (pivot, nil, physics ?? 1) }
        ir.layers.append(l)
    }
    return ir
}

// MARK: - parts@1, .mbtk, kirie-model (parsers/lobehub.ts)

private func rectObj(_ v: Any?) -> RectPx? {
    guard let o = v as? JObj, let x = fnum(o["x"]), let y = fnum(o["y"]), let w = fnum(o["w"]), let h = fnum(o["h"]), w > 0, h > 0 else { return nil }
    return RectPx(x: x, y: y, w: w, h: h)
}
private func rectArr(_ v: Any?) -> RectPx? {
    guard let a = v as? [Any], a.count >= 4, let x = fnum(a[0]), let y = fnum(a[1]), let w = fnum(a[2]), let h = fnum(a[3]), w > 0, h > 0 else { return nil }
    return RectPx(x: x, y: y, w: w, h: h)
}
private func pt(_ v: Any?) -> PointPx? {
    if let a = v as? [Any], a.count >= 2, let x = fnum(a[0]), let y = fnum(a[1]) { return PointPx(x: x, y: y) }
    if let o = v as? JObj, let x = fnum(o["x"]), let y = fnum(o["y"]) { return PointPx(x: x, y: y) }
    return nil
}

/// a <tool>/parts@1 manifest (cropped part PNGs placed at x, y)
func parseLobeHub(_ raw: JObj, _ files: ImportFiles, _ baseDir: String, _ nameHint: String) -> RigIR {
    let cv = raw["canvas"] as? JObj ?? [:]
    let w = fnum(cv["width"]) ?? 1024, h = fnum(cv["height"]) ?? 1024
    let ir = RigIR(format: .lobehub, sourceLabel: "Part manifest (parts@1)", name: tstr(raw["name"]) ?? nameHint, canvas: (w.rounded(), h.rounded()), lrConvention: .image)
    ir.meta = ["generator": ["name": "livliv-parts-manifest-import"]]
    let layout = raw["layout"] as? JObj ?? [:]
    ir.landmarks.faceBox = rectObj(layout["face"])
    let eL = rectObj(layout["eyeL"]), eR = rectObj(layout["eyeR"])
    if let a = eL, let b = eR { ir.landmarks.eyeL = a.x <= b.x ? a : b; ir.landmarks.eyeR = a.x <= b.x ? b : a }
    else if let a = eL { ir.landmarks.eyeL = a } else if let b = eR { ir.landmarks.eyeR = b }
    ir.landmarks.mouth = rectObj(layout["mouth"])
    if let ny = fnum(layout["neckY"]) { ir.landmarks.neckPivot = PointPx(x: fnum(layout["axisX"]) ?? w / 2, y: ny) }
    for (i, item) in ((raw["parts"] as? [Any]) ?? []).enumerated() {
        guard let p = item as? JObj else { continue }
        let id = tstr(p["id"]) ?? "part_\(i)", label = nstr(p["name"]) ?? nstr(p["nameZh"]) ?? id
        let ref = p["file"] as? String ?? "\(id).png"
        guard let found = resolveAsset(files, ref, baseDir) else { ir.warnings.append("Missing part image for \"\(id)\" (\(ref))"); continue }
        let g = p["group"] as? String
        let role = classifySemanticRole(id, label, "", g ?? "", .image)
        let pivot = pt(p["pivot"])
        let l = RigIRLayer(id: id, name: label, role: role, zIndex: fnum(p["z"]) ?? Double(i))
        l.sourceGroup = g; l.sourcePath = found.path; l.blob = found.data
        l.rect = RectPx(x: fnum(p["x"]) ?? 0, y: fnum(p["y"]) ?? 0, w: fnum(p["w"]) ?? 0, h: fnum(p["h"]) ?? 0)
        l.pivot = pivot
        if isSwingingRole(role) { l.swingHint = (pivot, nil, 1) }
        ir.layers.append(l)
    }
    return ir
}

/// an .mbtk package (format "mabataki")
func parseMabataki(_ raw: JObj, _ files: ImportFiles, _ baseDir: String, _ nameHint: String) -> RigIR {
    let w = fnum(raw["width"]) ?? 1024, h = fnum(raw["height"]) ?? 1024
    let ir = RigIR(format: .mabataki, sourceLabel: "Part package (.mbtk)", name: tstr(raw["name"]) ?? nameHint, canvas: (w.rounded(), h.rounded()), lrConvention: .image)
    ir.meta = ["generator": ["name": "livliv-mbtk-import"]]
    let images = raw["images"] as? JObj ?? [:], rig = raw["rig"] as? JObj ?? [:]
    ir.landmarks.neckPivot = pt(rig["neck"]); ir.landmarks.headCenter = pt(rig["faceCenter"])
    if let fr = pt(rig["faceRadius"]) { ir.landmarks.faceRadius = (fr.x, fr.y) }
    if let hip = pt(rig["hip"]) { ir.landmarks.hipY = hip.y }
    for (i, item) in ((raw["layers"] as? [Any]) ?? []).enumerated() {
        guard let l = item as? JObj else { continue }
        let id = l["id"] as? String ?? "layer_\(i)", label = l["name"] as? String ?? id
        let key = l["image"] as? String ?? id
        let ref = nstr(images[key]) ?? "images/\(key).png"
        guard let found = resolveAsset(files, ref, baseDir) else { ir.warnings.append("Missing part image for \"\(id)\" (\(ref))"); continue }
        let mb = l["role"] as? String ?? "", sideRaw = l["side"] as? String ?? "", side = sideRaw == "L" || sideRaw == "R" ? sideRaw.lowercased() : ""
        let mapped: String
        switch mb {
        case "eye": mapped = side.isEmpty ? "eye_both" : "eye_\(side)"
        case "eyeClosed": mapped = side.isEmpty ? "eye_closed_both" : "eye_\(side)_closed"
        case "eyeMask": mapped = side.isEmpty ? "eye_l_sclera" : "eye_\(side)_sclera"
        case "iris": mapped = side.isEmpty ? "eye_l_iris" : "eye_\(side)_iris"
        case "mouth": mapped = "mouth_closed"
        case "mouthHalf": mapped = "mouth_half"
        case "mouthOpen": mapped = "mouth_open"
        case "hairBack": mapped = "back_hair"
        case "hairFront": mapped = "front_hair"
        case "hairAcc": mapped = "headwear"
        case "expression": mapped = "expression"
        default: mapped = side.isEmpty ? mb : "\(mb)_\(side)"
        }
        let g = l["group"] as? String
        let role = classifySemanticRole(id, label, mapped, g ?? "", .image)
        let L = RigIRLayer(id: id, name: label, role: role, zIndex: Double(i))
        L.sourceGroup = g; L.sourcePath = found.path; L.blob = found.data; L.rect = rectObj(l["rect"])
        L.depthHint = fnum(l["depth"]); L.visible = jbool(l["visible"]) != false; L.opacity = fnum(l["opacity"]) ?? 1
        L.expression = l["expression"] as? String
        if let c = l["clump"] as? JObj { L.swingHint = (pt(c["root"]), pt(c["tip"]), 1) }
        else if let s = l["swing"] as? JObj { L.swingHint = (pt(s["root"]), nil, 1) }
        ir.layers.append(L)
    }
    return ir
}

/// a format "kirie-model" manifest
func parseKirie(_ raw: JObj, _ files: ImportFiles, _ baseDir: String, _ nameHint: String) -> RigIR {
    let cv = raw["canvas"] as? JObj ?? [:]
    let w = fnum(cv["width"]) ?? 1024, h = fnum(cv["height"]) ?? 1024
    let ir = RigIR(format: .kirie, sourceLabel: "Part manifest (kirie-model)", name: tstr(raw["name"]) ?? nameHint, canvas: (w.rounded(), h.rounded()), lrConvention: .character)
    ir.meta = ["generator": ["name": "livliv-kirie-model-import"]]
    let kp = raw["keypoints"] as? JObj ?? [:]
    ir.landmarks.headPivot = pt(kp["head_pivot"]); ir.landmarks.neckPivot = pt(kp["neck_base"])
    if let hb = raw["headBox"] as? [Any], hb.count == 4 {
        let v = hb.map { fnum($0) ?? 0 }
        if v[2] > v[0] && v[3] > v[1] { ir.landmarks.faceBox = RectPx(x: v[0], y: v[1], w: v[2] - v[0], h: v[3] - v[1]) }
    }
    if let a = pt(kp["eye_left_center"]), let b = pt(kp["eye_right_center"]) {
        let ew = w * 0.08, eh = h * 0.04, l = a.x <= b.x ? a : b, r = a.x <= b.x ? b : a
        ir.landmarks.eyeL = RectPx(x: l.x - ew / 2, y: l.y - eh / 2, w: ew, h: eh); ir.landmarks.eyeR = RectPx(x: r.x - ew / 2, y: r.y - eh / 2, w: ew, h: eh)
    }
    if let m = pt(kp["mouth_center"]) { ir.landmarks.mouth = RectPx(x: m.x - w * 0.04, y: m.y - h * 0.015, w: w * 0.08, h: h * 0.03) }
    if let c = pt(kp["chest_center"]) { ir.landmarks.chest = (c.x, c.y, w * 0.14, h * 0.07) }
    for (i, item) in ((raw["parts"] as? [Any]) ?? []).enumerated() {
        guard let p = item as? JObj else { continue }
        let id = p["id"] as? String ?? "part_\(i)", ref = p["file"] as? String ?? "parts/\(id).png"
        guard let found = resolveAsset(files, ref, baseDir) else { ir.warnings.append("Missing part \"\(id)\" (\(ref))"); continue }
        let g = p["group"] as? String
        let role = classifySemanticRole(id, id, "", g ?? "", .character)
        let L = RigIRLayer(id: id, name: id, role: role, zIndex: fnum(p["order"]) ?? Double(i))
        L.sourceGroup = g; L.sourcePath = found.path; L.blob = found.data; L.rect = rectArr(p["rect"]); L.depthHint = fnum(p["depth"])
        if isSwingingRole(role) { L.swingHint = (pt(kp["\(id)_root"]), nil, 1) }
        ir.layers.append(L)
    }
    return ir
}

// MARK: - rig_manifest.json, rig_config.json, model.js, project.json layer lists (parsers/fanhhh.ts)

private func arrPt(_ v: Any?, _ w: Double, _ h: Double) -> PointPx? {
    guard let a = v as? [Any], a.count >= 2, let x = fnum(a[0]), let y = fnum(a[1]) else { return nil }
    return abs(x) <= 2 && abs(y) <= 2 ? PointPx(x: x * w, y: y * h) : PointPx(x: x, y: y)
}
private func bboxNormToPx(_ v: Any?, _ w: Double, _ h: Double) -> RectPx? {
    guard let a = v as? [Any], a.count >= 4, let x0 = fnum(a[0]), let y0 = fnum(a[1]), let x1 = fnum(a[2]), let y1 = fnum(a[3]), x1 > x0, y1 > y0 else { return nil }
    return x1 <= 1.05 && y1 <= 1.05 ? RectPx(x: x0 * w, y: y0 * h, w: (x1 - x0) * w, h: (y1 - y0) * h) : RectPx(x: x0, y: y0, w: x1 - x0, h: y1 - y0)
}

/// a rig_manifest.json (and its transform-placed variant)
func parseFanhhh(_ raw: JObj, _ files: ImportFiles, _ baseDir: String, _ nameHint: String) -> RigIR {
    if let cs = raw["canvasSize"] as? JObj, let parts = raw["parts"] as? [Any] {
        let w = (fnum(cs["width"]) ?? 1024).rounded(), h = (fnum(cs["height"]) ?? 1024).rounded()
        let ir = RigIR(format: .fanhhh, sourceLabel: "Transform-placed part manifest (rig_manifest.json)", name: tstr(raw["name"]) ?? nameHint, canvas: (w, h), lrConvention: .image)
        ir.meta = ["generator": ["name": "livliv-transform-manifest-import"]]
        for (i, item) in parts.enumerated() {
            guard let p = item as? JObj else { continue }
            let id = p["id"] as? String ?? "part_\(i)", label = nstr(p["labelEn"]) ?? nstr(p["label"]) ?? id
            let ref = p["file"] as? String ?? "parts/\(id).png"
            guard let found = resolveAsset(files, ref, baseDir) else { ir.warnings.append("Missing part \"\(id)\" (\(ref))"); continue }
            let role = classifySemanticRole(id, label, p["role"] as? String ?? "", "", .image)
            let ns = p["naturalSize"] as? JObj ?? [:], piv = p["pivot"] as? JObj ?? [:]
            let nw = fnum(ns["width"]) ?? 0, nh = fnum(ns["height"]) ?? 0
            let L = RigIRLayer(id: id, name: label, role: role, zIndex: fnum(p["zIndex"]) ?? Double(i))
            L.sourcePath = found.path; L.blob = found.data
            if let x = fnum(p["x"]), let y = fnum(p["y"]), nw > 0, nh > 0 {
                L.affine = AffinePlacement(scale: fnum(p["scale"]) ?? 1, rotation: (fnum(p["rotation"]) ?? 0) * .pi / 180,
                                           anchor: PointPx(x: (fnum(piv["x"]) ?? 0.5) * nw, y: (fnum(piv["y"]) ?? 0.5) * nh), position: PointPx(x: x, y: y))
            }
            L.depthHint = fnum(p["parallax"]); L.visible = jbool(p["defaultVisible"]) != false
            if isSwingingRole(role) { L.swingHint = (nil, nil, 1) }
            ir.layers.append(L)
        }
        return ir
    }
    let w = (fnum(raw["canvasW"]) ?? 1024).rounded(), h = (fnum(raw["canvasH"]) ?? 1024).rounded()
    let ir = RigIR(format: .fanhhh, sourceLabel: "Part manifest with anchors (rig_manifest.json)", name: tstr(raw["name"]) ?? nameHint, canvas: (w, h), lrConvention: .image)
    ir.meta = ["generator": ["name": "livliv-rig-manifest-import"]]
    let A = raw["anchors"] as? JObj ?? [:]
    ir.landmarks.neckPivot = arrPt(A["neck"], w, h); ir.landmarks.headCenter = arrPt(A["headCenter"], w, h)
    let fr = arrPt(A["faceRadius"], w, h)
    if let fr { ir.landmarks.faceRadius = (fr.x, fr.y) }
    func pair(_ a: PointPx?, _ b: PointPx?, _ kw: Double, _ kh: Double) -> (RectPx, RectPx)? {
        guard let a, let b else { return nil }
        let ew = (fr?.x ?? w * 0.08) * kw, eh = (fr?.y ?? h * 0.06) * kh, l = a.x <= b.x ? a : b, r = a.x <= b.x ? b : a
        return (RectPx(x: l.x - ew / 2, y: l.y - eh / 2, w: ew, h: eh), RectPx(x: r.x - ew / 2, y: r.y - eh / 2, w: ew, h: eh))
    }
    if let e = pair(arrPt(A["eyeL"], w, h), arrPt(A["eyeR"], w, h), 0.65, 0.36) { ir.landmarks.eyeL = e.0; ir.landmarks.eyeR = e.1 }
    if let b = pair(arrPt(A["browL"], w, h), arrPt(A["browR"], w, h), 0.65, 0.2) { ir.landmarks.browL = b.0; ir.landmarks.browR = b.1 }
    if let m = arrPt(A["mouth"], w, h) {
        let mw = (fr?.x ?? w * 0.08) * 0.55, mh = (fr?.y ?? h * 0.06) * 0.25
        ir.landmarks.mouth = RectPx(x: m.x - mw / 2, y: m.y - mh / 2, w: mw, h: mh)
    }
    ir.landmarks.earL = arrPt(A["earL"], w, h); ir.landmarks.earR = arrPt(A["earR"], w, h)
    if let ws = arrPt(A["waist"], w, h) { ir.landmarks.hipY = ws.y }
    for (i, item) in ((raw["layers"] as? [Any]) ?? []).enumerated() {
        guard let l = item as? JObj else { continue }
        let id = l["id"] as? String ?? "layer_\(i)", label = l["label"] as? String ?? id, ref = l["file"] as? String ?? "\(id).png"
        guard let found = resolveAsset(files, ref, baseDir) else { ir.warnings.append("Missing layer \"\(id)\" (\(ref))"); continue }
        let role = classifySemanticRole(id, label, "", "", .image)
        let root: PointPx? = role == .tail ? arrPt(A["tailRoot"], w, h) : role == .ahoge ? arrPt(A["ahoge"], w, h)
            : role == .ear_l ? ir.landmarks.earL : role == .ear_r ? ir.landmarks.earR : nil
        let L = RigIRLayer(id: id, name: label, role: role, zIndex: Double(i))
        L.sourcePath = found.path; L.blob = found.data; L.rect = bboxNormToPx(l["bbox"], w, h); L.pivot = root
        if isSwingingRole(role) { L.swingHint = (root, nil, 1) }
        ir.layers.append(L)
    }
    return ir
}

/// a rig_config.json (layer ids with part PNGs in parts/)
func parseVitasid(_ raw: JObj, _ files: ImportFiles, _ baseDir: String, _ nameHint: String) -> RigIR {
    let w = (fnum(raw["width"]) ?? 832).rounded(), h = (fnum(raw["height"]) ?? 1248).rounded()
    let ir = RigIR(format: .vitasid, sourceLabel: "Part list (rig_config.json)", name: nameHint, canvas: (w, h), lrConvention: .image)
    ir.meta = ["generator": ["name": "livliv-rig-config-import"]]
    ir.landmarks.headPivot = arrPt(raw["headPivot"], w, h); ir.landmarks.neckPivot = arrPt(raw["neckBase"], w, h)
    func eyeFrom(_ v: Any?) -> RectPx? {
        guard let o = v as? JObj, let cx = fnum(o["cx"]), let cy = fnum(o["cy"]) else { return nil }
        let rx = fnum(o["rx"]) ?? 30, ry = fnum(o["ry"]) ?? 15
        return RectPx(x: cx - rx, y: cy - ry, w: rx * 2, h: ry * 2)
    }
    ir.landmarks.eyeL = eyeFrom(raw["eyeLeft"]); ir.landmarks.eyeR = eyeFrom(raw["eyeRight"]); ir.landmarks.mouth = eyeFrom(raw["mouth"])
    if let b = raw["browLeft"] as? JObj, let cx = fnum(b["cx"]), let cy = fnum(b["cy"]) { ir.landmarks.browL = RectPx(x: cx - 32, y: cy - 10, w: 64, h: 20) }
    if let b = raw["browRight"] as? JObj, let cx = fnum(b["cx"]), let cy = fnum(b["cy"]) { ir.landmarks.browR = RectPx(x: cx - 32, y: cy - 10, w: 64, h: 20) }
    if let bl = raw["bustLeft"] as? JObj, let br = raw["bustRight"] as? JObj, let lx = fnum(bl["cx"]), let rxv = fnum(br["cx"]), let cy = fnum(bl["cy"]) {
        let rx = abs(rxv - lx) * 0.75
        ir.landmarks.chest = ((lx + rxv) / 2, cy, rx, rx * 0.5)
    }
    var seen = Set<String>()
    for (i, entry) in ((raw["layers"] as? [Any]) ?? []).enumerated() {
        let id = entry as? String ?? ((entry as? JObj)?["id"] as? String) ?? "layer_\(i)"
        seen.insert(id)
        guard let found = resolveAsset(files, "parts/\(id).png", baseDir) ?? resolveAsset(files, "\(id).png", baseDir) ?? resolveAsset(files, "parts/\(id).webp", baseDir) else {
            ir.warnings.append("Missing layer \"\(id)\""); continue
        }
        let role = classifySemanticRole(id, id, "", "", .image)
        let pivot = role == .twintail_l ? arrPt(raw["braidLeftPivot"], w, h) : role == .twintail_r ? arrPt(raw["braidRightPivot"], w, h) : nil
        let L = RigIRLayer(id: id, name: id, role: role, zIndex: Double(i))
        L.sourcePath = found.path; L.blob = found.data; L.fullCanvas = true; L.pivot = pivot
        if isSwingingRole(role) { L.swingHint = (pivot, nil, 1) }
        ir.layers.append(L)
    }
    let eyeZ = ir.layers.first { $0.role == .eye_l_lashes || $0.role == .eye_l_sclera }?.zIndex ?? Double(ir.layers.count)
    for side in ["eye_closed_left", "eye_closed_right", "mouth_open"] where !seen.contains(side) {
        guard let found = resolveAsset(files, "parts/\(side).png", baseDir) ?? resolveAsset(files, "\(side).png", baseDir) else { continue }
        let L = RigIRLayer(id: side, name: side, role: classifySemanticRole(side, side, "", "", .image),
                           zIndex: side.hasPrefix("eye_") ? eyeZ + 0.5 : Double(ir.layers.count))
        L.sourcePath = found.path; L.blob = found.data; L.fullCanvas = true
        ir.layers.append(L)
    }
    return ir
}

/// `window.DEFAULT_MODEL = { ... };` from a model.js read as JSON, without running it
func extractJsObjectLiteral(_ src: String, marker: String = "DEFAULT_MODEL") -> JObj? {
    let s = Array(src.unicodeScalars)
    func index(of str: String, from: Int) -> Int? {
        let t = Array(str.unicodeScalars)
        var i = from
        while i + t.count <= s.count { if Array(s[i..<i + t.count]) == t { return i }; i += 1 }
        return nil
    }
    guard let idx = index(of: marker, from: 0), let eq = index(of: "=", from: idx), let start = index(of: "{", from: eq) else { return nil }
    var depth = 0, i = start, inStr: Unicode.Scalar? = nil, esc = false, end = -1
    while i < s.count {
        let ch = s[i], nxt: Unicode.Scalar? = i + 1 < s.count ? s[i + 1] : nil
        if let q = inStr {
            if esc { esc = false; i += 1; continue }
            if ch == "\\" { esc = true; i += 1; continue }
            if ch == q { inStr = nil }
            i += 1; continue
        }
        if ch == "/" && nxt == "/" { while i < s.count && s[i] != "\n" { i += 1 }; continue }
        if ch == "/" && nxt == "*" { i += 2; while i < s.count - 1 && !(s[i] == "*" && s[i + 1] == "/") { i += 1 }; i += 2; continue }
        if ch == "\"" || ch == "'" { inStr = ch; i += 1; continue }
        if ch == "{" { depth += 1 } else if ch == "}" { depth -= 1; if depth == 0 { end = i; break } }
        i += 1
    }
    if end < 0 { return nil }
    var out = String.UnicodeScalarView()
    inStr = nil; esc = false
    var p = start
    while p <= end {
        defer { p += 1 }
        let ch = s[p], nxt: Unicode.Scalar? = p + 1 < s.count ? s[p + 1] : nil
        if let q = inStr {
            if esc { out.append("\\"); out.append(ch); esc = false; continue }
            if ch == "\\" { esc = true; continue }
            if ch == q { out.append("\""); inStr = nil; continue }
            if ch == "\"" && q == "'" { out.append("\\"); out.append("\""); continue }
            out.append(ch); continue
        }
        if ch == "/" && nxt == "/" { while p <= end && s[p] != "\n" { p += 1 }; out.append("\n"); continue }
        if ch == "/" && nxt == "*" { p += 2; while p <= end - 1 && !(s[p] == "*" && s[p + 1] == "/") { p += 1 }; p += 1; continue }
        if ch == "'" || ch == "\"" { inStr = ch; out.append("\""); continue }
        out.append(ch)
    }
    let text = String(out)
    var json = re(#"([{,]\s*)([A-Za-z_$][A-Za-z0-9_$]*)\s*:"#).stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1\"$2\":")
    json = re(#",\s*([}\]])"#).stringByReplacingMatches(in: json, range: NSRange(json.startIndex..., in: json), withTemplate: "$1")
    return (try? parseJSON(Data(json.utf8))) as? JObj
}

/// a model.js descriptor (or its JSON) with crops and affine placement
func parseKumi(_ raw: JObj, _ files: ImportFiles, _ baseDir: String, _ nameHint: String) -> RigIR {
    let ref = raw["reference"] as? JObj ?? [:]
    let w = (fnum(ref["w"]) ?? 1086).rounded(), h = (fnum(ref["h"]) ?? 1448).rounded()
    let ir = RigIR(format: .kumi, sourceLabel: "Model descriptor (model.js)", name: nameHint, canvas: (w, h), lrConvention: .image)
    ir.meta = ["generator": ["name": "livliv-model-js-import"]]
    var xform: [String: AffinePlacement] = [:]
    func p2(_ v: Any?) -> PointPx? { guard let a = v as? [Any], a.count >= 2 else { return nil }; return PointPx(x: fnum(a[0]) ?? 0, y: fnum(a[1]) ?? 0) }
    for (i, item) in ((raw["layers"] as? [Any]) ?? []).enumerated() {
        guard let l = item as? JObj else { continue }
        let id = l["id"] as? String ?? "layer_\(i)", label = l["name"] as? String ?? id, src = l["src"] as? String ?? "\(id).png"
        guard let found = resolveAsset(files, src, baseDir) else { ir.warnings.append("Missing layer \"\(id)\" (\(src))"); continue }
        let bone = l["bone"] as? String ?? ""
        let role = classifySemanticRole(id, label, "", bone == "head" ? "head" : "body", .image)
        var crop: SourceCrop?
        if let c = l["crop"] as? [Any], c.count == 4 {
            let v = c.map { fnum($0) ?? 0 }
            if v[2] > v[0] && v[3] > v[1] { crop = SourceCrop(unit: .px, x0: v[0], y0: v[1], x1: v[2], y1: v[3]) }
        }
        let L = RigIRLayer(id: id, name: label, role: role, zIndex: Double(i))
        L.sourceGroup = bone.isEmpty ? nil : bone; L.sourcePath = found.path; L.blob = found.data; L.crop = crop
        let s = fnum(l["s"]) ?? 1, r = fnum(l["r"]) ?? 0
        if let a = p2(l["a"]), let p = p2(l["p"]) {
            L.affine = AffinePlacement(scale: s, rotation: r, anchor: crop.map { PointPx(x: a.x - $0.x0, y: a.y - $0.y0) } ?? a, position: p)
            xform[id] = AffinePlacement(scale: s, rotation: r, anchor: a, position: p)
        }
        if isSwingingRole(role) { L.swingHint = (nil, nil, 1) }
        ir.layers.append(L)
    }
    func mapPt(_ layer: String, _ v: Any?) -> PointPx? {
        guard let a = v as? [Any], a.count >= 2, let lx = fnum(a[0]), let ly = fnum(a[1]) else { return nil }
        guard let xf = xform[layer] else { return PointPx(x: lx, y: ly) }
        let dx = (lx - xf.anchor.x) * xf.scale, dy = (ly - xf.anchor.y) * xf.scale, c = cos(xf.rotation), s = sin(xf.rotation)
        return PointPx(x: xf.position.x + dx * c - dy * s, y: xf.position.y + dx * s + dy * c)
    }
    let rig = raw["rig"] as? JObj ?? [:]
    if let nk = rig["neck"] as? JObj { ir.landmarks.neckPivot = mapPt(nk["layer"] as? String ?? "head", nk["pt"]) }
    if let ws = rig["waist"] as? JObj, let wp = mapPt(ws["layer"] as? String ?? "legs", ws["pt"]) { ir.landmarks.hipY = wp.y }
    if let hd = rig["head"] as? JObj {
        let sc = xform["head"]?.scale ?? 1
        if let sp = hd["sphere"] as? JObj {
            ir.landmarks.headCenter = mapPt("head", sp["c"])
            if let r = sp["r"] as? [Any], r.count >= 2 { ir.landmarks.faceRadius = ((fnum(r[0]) ?? 120) * sc, (fnum(r[1]) ?? 140) * sc) }
        }
        func mapEye(_ v: Any?) -> RectPx? {
            guard let eo = v as? JObj, let c = mapPt("head", eo["c"]) else { return nil }
            var r = [40.0, 24]
            if let a = eo["r"] as? [Any], a.count >= 2 { r = [fnum(a[0]) ?? 40, fnum(a[1]) ?? 24] }
            return RectPx(x: c.x - r[0] * sc, y: c.y - r[1] * sc, w: r[0] * 2 * sc, h: r[1] * 2 * sc)
        }
        ir.landmarks.eyeL = mapEye(hd["eyeL"]); ir.landmarks.eyeR = mapEye(hd["eyeR"]); ir.landmarks.mouth = mapEye(hd["mouth"])
    }
    return ir
}

/// a project.json layer list (layers[] with image, bbox, pin)
func parseJeff(_ raw: JObj, _ files: ImportFiles, _ baseDir: String, _ nameHint: String) -> RigIR {
    let w = (fnum(raw["width"]) ?? 1344).rounded(), h = (fnum(raw["height"]) ?? 756).rounded()
    let ir = RigIR(format: .jeff, sourceLabel: "Layer list (project.json)", name: tstr(raw["name"]) ?? nameHint, canvas: (w, h), lrConvention: .image)
    ir.meta = ["generator": ["name": "livliv-project-json-import"]]
    for (i, item) in ((raw["layers"] as? [Any]) ?? []).enumerated() {
        guard let l = item as? JObj else { continue }
        let id = l["id"] as? String ?? "layer_\(i)", label = l["label"] as? String ?? id, ref = l["image"] as? String ?? "layers/\(id).png"
        guard let found = resolveAsset(files, ref, baseDir) else { ir.warnings.append("Missing layer \"\(id)\" (\(ref))"); continue }
        let role = classifySemanticRole(id, label, l["role"] as? String ?? "", "", .image)
        let pin = l["pin"] as? JObj
        let root = pin.flatMap { p in fnum(p["x0"]).flatMap { x in fnum(p["y0"]).map { PointPx(x: x * w, y: $0 * h) } } }
        let L = RigIRLayer(id: id, name: label, role: role, zIndex: Double(i))
        L.sourcePath = found.path; L.blob = found.data; L.rect = bboxNormToPx(l["bbox"], w, h); L.pivot = root
        L.depthHint = fnum(l["zDepth"]); L.visible = jbool(l["visible"]) != false; L.opacity = fnum(l["opacity"]) ?? 1
        L.blendMode = l["blendMode"] as? String
        if isSwingingRole(role) { L.swingHint = (root, nil, 1) }
        ir.layers.append(L)
    }
    return ir
}
