// RigIR -> a LivLiv 4.3 model (import/compile.ts): left and right told by geometry, whites / iris / highlights / lashes,
// one mouth with viseme frames, brows merged over the bangs, standard expressions, toggles, swinging chains and soft
// cheeks / ears; validated by readModel before it is handed back
import Foundation

private let stdLabels: [String: [String: String]] = [
    "smile": ["en": "Smile", "zh": "笑", "zh-Hant": "笑", "ja": "笑顔"],
    "laugh": ["en": "Laughing", "zh": "大笑", "zh-Hant": "大笑", "ja": "大笑い"],
    "shy": ["en": "Shy", "zh": "害羞", "zh-Hant": "害羞", "ja": "照れ"],
    "starry_eyes": ["en": "Starry eyes", "zh": "星星眼", "zh-Hant": "星星眼", "ja": "きらきら目"],
    "puffed": ["en": "Puffed cheeks", "zh": "鼓脸", "zh-Hant": "鼓臉", "ja": "ふくれっ面"],
]
private let toggleLabels: [String: [String: String]] = [
    "glasses": ["en": "Glasses", "zh": "眼镜", "zh-Hant": "眼鏡", "ja": "メガネ"],
    "headwear": ["en": "Headwear", "zh": "头饰", "zh-Hant": "頭飾", "ja": "頭飾り"],
]

@inline(__always) private func R(_ v: Double) -> Int { Int((v + 0.5).rounded(.down)) }

private func unionRect(_ rects: [RectPx]) -> RectPx {
    var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
    for r in rects { x0 = min(x0, r.x); y0 = min(y0, r.y); x1 = max(x1, r.x + r.w); y1 = max(y1, r.y + r.h) }
    let fx = x0.rounded(.down), fy = y0.rounded(.down)
    return RectPx(x: fx, y: fy, w: max(1, x1.rounded(.up) - fx), h: max(1, y1.rounded(.up) - fy))
}

private func sanitizeId(_ raw: String, _ used: inout Set<String>, _ fallback: String = "layer") -> String {
    var id = String(replace("^_+", replace("[^A-Za-z0-9_]+", raw, "_"), "", once: true).prefix(56))
    if !test("^[A-Za-z]", id) { id = "\(fallback)_\(id.isEmpty ? "0" : id)" }
    var out = id, n = 2
    while used.contains(out) { out = "\(id.prefix(52))_\(n)"; n += 1 }
    used.insert(out)
    return out
}

private func clampBox(_ r: RectPx, _ cw: Double, _ ch: Double) -> RectPx {
    let x = max(0, min(Int(cw) - 1, R(r.x))), y = max(0, min(Int(ch) - 1, R(r.y)))
    let x1 = max(x + 1, min(Int(cw), R(r.x + r.w))), y1 = max(y + 1, min(Int(ch), R(r.y + r.h)))
    return RectPx(x: Double(x), y: Double(y), w: Double(x1 - x), h: Double(y1 - y))
}

private func compressVertically(_ img: ImageRGBA, _ factor: Double, _ px: PixelBudget) throws -> ImageRGBA {
    let nh = max(2, R(Double(img.height) * factor))
    let scaled = try resizeImage(img, Double(img.width), Double(nh), px)
    var out = try px.rgba(.make, img.width, img.height)
    let yOff = (img.height - nh) / 2
    out.data.replaceSubrange((yOff * img.width * 4)..<((yOff * img.width * 4) + scaled.data.count), with: scaled.data)
    return out
}

private func derived(_ n: NormalizedLayer, id: String, role: SemanticRole, image: ImageRGBA, rect: RectPx) -> NormalizedLayer {
    NormalizedLayer(layer: n.layer.clone(id: id, role: role), image: image, rect: rect, cx: rect.x + rect.w / 2, cy: rect.y + rect.h / 2, opaquePixels: n.opaquePixels)
}

/// a parsed RigIR compiled into a validated LivLiv 4.3 package
public func compileRigIR(_ ir: RigIR, _ options: ImportOptions, _ px: PixelBudget, cancelled: () -> Bool = { false }) throws -> ImportedModel {
    var diagnostics = ir.warnings.map { ImportDiagnostic(level: .warn, code: "parser-warning", message: $0) }
    let norm = try normalizeLayers(ir, px, cancelled: cancelled)
    let cw = norm.canvas.0, ch = norm.canvas.1
    var fixes = norm.fixes
    if norm.layers.isEmpty { throw importError(.invalid, "LivLiv import: no visible non-empty image layers found in \(ir.sourceLabel)") }
    let keepHidden: Set<SemanticRole> = [.eye_l_closed, .eye_r_closed, .eye_closed_both, .eye_l_smile, .eye_r_smile, .eye_l_starry, .eye_r_starry,
                                         .mouth_open, .mouth_half, .mouth_round, .mouth_wide, .mouth_smile, .mouth_pout, .mouth_cavity, .mouth_tongue,
                                         .mouth_teeth, .mouth_lip, .blush, .expression_overlay]
    var work = norm.layers.filter { n in
        if n.layer.role == .background && !options.includeBackground { return false }
        if n.layer.visible == false && !keepHidden.contains(n.layer.role) && n.layer.toggle == nil { return false }
        return true
    }
    if work.isEmpty { work = norm.layers }
    let faceLayer = work.first { $0.layer.role == .face }
    let lm = ir.landmarks
    let initialHeadCx: Double = lm.eyeSplitX ?? lm.headCenter?.x
        ?? (lm.eyeL != nil && lm.eyeR != nil ? (lm.eyeL!.x + lm.eyeL!.w / 2 + lm.eyeR!.x + lm.eyeR!.w / 2) / 2 : nil)
        ?? lm.faceBox.map { $0.x + $0.w / 2 } ?? faceLayer?.cx ?? cw / 2

    // A0: a layer holding a pair, with no layer for the other side, split where its halves part
    do {
        var pair: [SemanticRole: (SemanticRole, SemanticRole)] = [.brows: (.brow_l, .brow_r)]
        for (l, r) in [(SemanticRole.eye_l, SemanticRole.eye_r), (.eye_l_sclera, .eye_r_sclera), (.eye_l_iris, .eye_r_iris), (.eye_l_shine, .eye_r_shine),
                       (.eye_l_lashes, .eye_r_lashes), (.eye_l_crease, .eye_r_crease), (.eye_l_smile, .eye_r_smile), (.eye_l_starry, .eye_r_starry),
                       (.brow_l, .brow_r), (.ear_l, .ear_r)] { pair[l] = (l, r); pair[r] = (l, r) }
        func has(_ r: SemanticRole) -> Bool { work.contains { $0.layer.role == r } }
        let fw = faceLayer?.rect
        let lo = fw.map { $0.x + $0.w * 0.25 } ?? initialHeadCx - cw * 0.12, hi = fw.map { $0.x + $0.w * 0.75 } ?? initialHeadCx + cw * 0.12
        var out: [NormalizedLayer] = []
        for n in work {
            guard let p = pair[n.layer.role] else { out.append(n); continue }
            let other = n.layer.role == .brows ? has(.brow_l) || has(.brow_r) : has(n.layer.role == p.0 ? p.1 : p.0)
            let wide = n.rect.w >= (fw.map { $0.w * 0.4 } ?? cw * 0.08)
            guard !other, let at = pairSplitX(n.image, n.rect, lo, hi, wide ? initialHeadCx : -1) else { out.append(n); continue }
            let s = try splitImageAtX(n.image, n.rect, at, px)
            if let l = s.left { out.append(derived(n, id: "\(n.layer.id)_L", role: p.0, image: l.image, rect: l.rect)) }
            if let r = s.right { out.append(derived(n, id: "\(n.layer.id)_R", role: p.1, image: r.image, rect: r.rect)) }
            fixes.append("Split \"\(n.layer.name)\" into its image-left and image-right halves at x \(R(at))")
        }
        work = out
    }
    // A: left and right by where they are (image-left must have cx < head cx)
    var flipped = 0
    for (rl, rr) in [(SemanticRole.eye_l, SemanticRole.eye_r), (.eye_l_sclera, .eye_r_sclera), (.eye_l_iris, .eye_r_iris), (.eye_l_shine, .eye_r_shine),
                     (.eye_l_lashes, .eye_r_lashes), (.eye_l_crease, .eye_r_crease), (.eye_l_closed, .eye_r_closed), (.eye_l_smile, .eye_r_smile),
                     (.eye_l_starry, .eye_r_starry), (.brow_l, .brow_r), (.twintail_l, .twintail_r), (.side_hair_l, .side_hair_r),
                     (.ear_l, .ear_r), (.arm_l, .arm_r), (.wing_l, .wing_r)] {
        let ls = work.filter { $0.layer.role == rl }, rs = work.filter { $0.layer.role == rr }
        if !ls.isEmpty && !rs.isEmpty {
            let avgL = ls.reduce(0) { $0 + $1.cx } / Double(ls.count), avgR = rs.reduce(0) { $0 + $1.cx } / Double(rs.count)
            if avgL > avgR + 4 {
                for n in ls { n.layer.role = rr }
                for n in rs { n.layer.role = rl }
                flipped += ls.count + rs.count
            }
        } else if ls.count == 1 && rs.isEmpty && ls[0].cx > initialHeadCx + cw * 0.04 { ls[0].layer.role = rr; flipped += 1 }
        else if rs.count == 1 && ls.isEmpty && rs[0].cx < initialHeadCx - cw * 0.04 { rs[0].layer.role = rl; flipped += 1 }
    }
    if flipped > 0 { fixes.append("Aligned \(flipped) L/R layers to LivLiv image-space coordinates by pixel centroid") }
    // B: combined eyes / closed eyes split at the head's middle
    do {
        var out: [NormalizedLayer] = []
        let sepLid = work.contains { $0.layer.role == .eye_l_closed || $0.layer.role == .eye_r_closed }
        let sepEye = work.contains { [.eye_l, .eye_r, .eye_l_sclera, .eye_r_sclera].contains($0.layer.role) }
        for n in work {
            let both: (SemanticRole, SemanticRole, String)? = n.layer.role == .eye_closed_both && !sepLid && n.rect.w > cw * 0.06
                ? (.eye_l_closed, .eye_r_closed, "Split combined closed-eye layer \"\(n.layer.id)\" into lid_L and lid_R")
                : n.layer.role == .eye_both && !sepEye && n.rect.w > cw * 0.06 ? (.eye_l, .eye_r, "Split combined eyes layer \"\(n.layer.id)\" into eye_L and eye_R") : nil
            guard let both else { out.append(n); continue }
            let s = try splitImageAtX(n.image, n.rect, initialHeadCx, px)
            if let l = s.left { out.append(derived(n, id: "\(n.layer.id)_L", role: both.0, image: l.image, rect: l.rect)) }
            if let r = s.right { out.append(derived(n, id: "\(n.layer.id)_R", role: both.1, image: r.image, rect: r.rect)) }
            fixes.append(both.2)
        }
        work = out
    }
    // B2: each eye's parts in the order the player draws them: whites, iris, highlights, lashes
    for side in ["l", "r"] {
        func rank(_ r: SemanticRole) -> Int? {
            switch r.rawValue {
            case "eye_\(side)", "eye_\(side)_sclera": return 0
            case "eye_\(side)_iris": return 1
            case "eye_\(side)_shine": return 2
            case "eye_\(side)_lashes", "eye_\(side)_crease": return 3
            default: return nil
            }
        }
        let at = work.indices.filter { rank(work[$0].layer.role) != nil }
        let parts = at.map { work[$0] }
        let sorted = parts.enumerated().sorted { rank($0.element.layer.role)! != rank($1.element.layer.role)! ? rank($0.element.layer.role)! < rank($1.element.layer.role)! : $0.offset < $1.offset }.map(\.element)
        if zip(sorted, parts).contains(where: { $0 !== $1 }) {
            for (k, i) in at.enumerated() { work[i] = sorted[k] }
            fixes.append("Drew the \(side == "l" ? "image-left" : "image-right") eye's whites, iris and lashes in that order")
        }
    }
    // C: anchors from the landmarks and the layers' boxes
    let all = unionRect(work.map(\.rect))
    let topY = all.y, bottomY = all.y + all.h
    let eyeLParts = work.filter { [.eye_l, .eye_l_sclera, .eye_l_lashes].contains($0.layer.role) }
    let eyeRParts = work.filter { [.eye_r, .eye_r_sclera, .eye_r_lashes].contains($0.layer.role) }
    let eyeLBox = eyeLParts.isEmpty ? lm.eyeL : unionRect(eyeLParts.map(\.rect))
    let eyeRBox = eyeRParts.isEmpty ? lm.eyeR : unionRect(eyeRParts.map(\.rect))
    // a package with no closed eyes closes each on its upper lash line
    var madeLids: [NormalizedLayer] = []
    for (side, lash, lid, box) in [("L", SemanticRole.eye_l_lashes, SemanticRole.eye_l_closed, eyeLBox), ("R", .eye_r_lashes, .eye_r_closed, eyeRBox)] {
        let lashes = work.filter { $0.layer.role == lash }
        guard let box, !lashes.isEmpty, !work.contains(where: { $0.layer.role == lid }) else { continue }
        let n = lashes.reduce(lashes[0]) { $1.opaquePixels > $0.opaquePixels ? $1 : $0 }
        guard let made = try lidFromLashes(n.image, n.rect, box.y + box.h * 0.58, px) else { continue }
        let m = derived(n, id: "\(n.layer.id)_lid", role: lid, image: made.image, rect: made.rect)
        madeLids.append(m)
        work.insert(m, at: work.firstIndex { $0 === n }!)
        fixes.append("Made the \(side == "L" ? "image-left" : "image-right") closed eye from its upper lash line (no closed-eye layer)")
    }
    let mouthParts = work.filter { isMouthRole($0.layer.role) }
    var mouthBox: RectPx? = mouthParts.isEmpty ? lm.mouth : clampBox(unionRect(mouthParts.map(\.rect)), cw, ch)
    let faceRect: RectPx = {
        if let f = faceLayer { return f.rect }
        if let f = lm.faceBox { return f }
        if let c = lm.headCenter, let r = lm.faceRadius { return RectPx(x: c.x - r.rx, y: c.y - r.ry, w: r.rx * 2, h: r.ry * 2) }
        if let l = eyeLBox, let r = eyeRBox {
            let ex0 = min(l.x, r.x), ex1 = max(l.x + l.w, r.x + r.w), ey = (l.y + l.h / 2 + r.y + r.h / 2) / 2
            let fw = (ex1 - ex0) * 1.45, fh = fw * 1.1
            return RectPx(x: (ex0 + ex1) / 2 - fw / 2, y: ey - fh * 0.48, w: fw, h: fh)
        }
        return RectPx(x: cw * 0.34, y: ch * 0.14, w: cw * 0.32, h: ch * 0.24)
    }()
    let headCx = lm.headCenter?.x ?? (eyeLBox != nil && eyeRBox != nil ? (eyeLBox!.x + eyeLBox!.w / 2 + eyeRBox!.x + eyeRBox!.w / 2) / 2 : faceRect.x + faceRect.w / 2)
    let headCy = lm.headCenter?.y ?? faceRect.y + faceRect.h * 0.48
    let headRx = max(16, lm.faceRadius?.rx ?? faceRect.w * 0.56), headRy = max(16, lm.faceRadius?.ry ?? faceRect.h * 0.56)
    let neckY = R(lm.neckPivot?.y ?? lm.headPivot?.y ?? min(ch - 8, faceRect.y + faceRect.h * 0.96))
    let frontHair = work.filter { $0.layer.role == .front_hair }
    let hairRootY = R(lm.hairRootY ?? (frontHair.isEmpty ? max(0, headCy - headRy * 1.05) : unionRect(frontHair.map(\.rect)).y))
    var eyeBoxes: [[Int]] = []
    for b in [eyeLBox, eyeRBox] { if let b { eyeBoxes.append([R(b.x), R(b.y), R(b.x + b.w), R(b.y + b.h)]) } }
    // brows: brow_l + brow_r (or one brows layer) merged into one "brows" layer over the bangs
    let browLayers = work.filter { [.brows, .brow_l, .brow_r].contains($0.layer.role) }
    let browL = work.first { $0.layer.role == .brow_l }, browR = work.first { $0.layer.role == .brow_r }
    let bL = browL?.rect ?? lm.browL, bR = browR?.rect ?? lm.browR
    let browBoxes: [[Int]?]? = bL != nil || bR != nil
        ? [bL.map { [R($0.x), R($0.y), R($0.x + $0.w), R($0.y + $0.h)] }, bR.map { [R($0.x), R($0.y), R($0.x + $0.w), R($0.y + $0.h)] }] : nil
    let browLines: [JObj?]? = browBoxes != nil && eyeBoxes.count >= 2 ? browBoxes!.enumerated().map { i, bb in
        guard let bb, i < eyeBoxes.count else { return nil }
        let eb = eyeBoxes[i], xm = R(Double(bb[0] + bb[2]) / 2), bot = bb[3], lid = max(bot + 4, eb[1])
        return ["x": [bb[0], xm, bb[2]], "bottom": [bot, bot, bot], "lid": [lid, lid, lid]]
    } : nil
    // expressions and toggles
    var exprIds: [String] = []
    func addExpr(_ id: String) { if !exprIds.contains(id) { exprIds.append(id) } }
    func hasRole(_ rs: SemanticRole...) -> Bool { work.contains { rs.contains($0.layer.role) } }
    let hasSmileEye = hasRole(.eye_l_smile, .eye_r_smile), hasStarryEye = hasRole(.eye_l_starry, .eye_r_starry)
    let hasBlush = hasRole(.blush)
    if hasRole(.mouth_smile) || hasBlush { addExpr("smile") }
    if hasSmileEye { addExpr("laugh") }
    if hasBlush { addExpr("shy") }
    if hasStarryEye { addExpr("starry_eyes") }
    if hasRole(.mouth_pout) { addExpr("puffed") }
    func exprId(_ e: String) -> String { let c = replace("[^a-z0-9_]", e.lowercased(), "_"); return stdLabels[c] != nil ? c : "x_\(c)" }
    for n in work where n.layer.role == .expression_overlay { if let e = n.layer.expression { addExpr(exprId(e)) } }

    var files: [String: Data] = [:]
    var usedIds = Set<String>(), usedTex = Set<String>()
    func putTex(_ stem: String, _ img: ImageRGBA) throws -> String {
        var base = String(replace("^_+", replace("[^A-Za-z0-9_]+", stem, "_"), "", once: true).prefix(48))
        if base.isEmpty { base = "tex" }
        if !test("^[A-Za-z0-9_]", base) { base = "t_\(base)" }
        var name = base, k = 2
        while usedTex.contains(name) { name = "\(base)_\(k)"; k += 1 }
        usedTex.insert(name)
        let rel = "textures/\(name).png"
        files[rel] = try px.encode(img)
        return rel
    }

    // the mouth: closed / half / open (+ round, wide) frames, from whatever the package draws
    struct Mouth { var rect: RectPx; var tex: String; var frames: [String]; var visemes: [String]; var pivot: [Int]; var smileTex: String?; var poutTex: String? }
    var mouth: Mouth?
    var mouthPivotY: Int?
    if !mouthParts.isEmpty, var box = mouthBox {
        func find(_ r: SemanticRole) -> NormalizedLayer? { mouthParts.first { $0.layer.role == r } }
        let mClosed = find(.mouth_closed), mHalf = find(.mouth_half), mOpen = find(.mouth_open), mRound = find(.mouth_round)
        let mWide = find(.mouth_wide), mSmile = find(.mouth_smile), mPout = find(.mouth_pout)
        let comp = [SemanticRole.mouth_cavity, .mouth_tongue, .mouth_teeth, .mouth_lip].compactMap { find($0) }
        func fit(_ n: NormalizedLayer) throws -> ImageRGBA { try compositeIntoRect([(n.image, n.rect, 1)], box, px) }
        let compOpen = comp.isEmpty ? nil : try compositeIntoRect(comp.map { ($0.image, $0.rect, 1) }, box, px)
        var closedImg = try mClosed.map(fit) ?? mSmile.map(fit) ?? compOpen.map { try compressVertically($0, 0.25, px) } ?? fit(mouthParts[0])
        var openImg = try mOpen.map(fit) ?? compOpen ?? mRound.map(fit) ?? mWide.map(fit) ?? closedImg
        var halfImg = try mHalf.map(fit) ?? (mOpen != nil || compOpen != nil ? compressVertically(openImg, 0.58, px) : closedImg)
        var halfSame = mHalf == nil && mOpen == nil && compOpen == nil, openSame = mOpen == nil && compOpen == nil && mRound == nil && mWide == nil
        if mouthParts.count == 1, let mc = mClosed {
            let r = mc.rect
            if r.h >= 0.4 * r.w && Double(mc.opaquePixels) >= 0.4 * r.w * r.h {
                openImg = closedImg; openSame = false
                halfImg = try squashTowardTop(openImg, 0.55, px); halfSame = false
                closedImg = try upperLipLine(openImg, max(2, R(r.h * 0.12)), px)
                fixes.append("Made the closed and half-open mouth from the one open mouth drawn")
            } else {
                let depth = max(4, R(r.w * 0.34))
                box = clampBox(RectPx(x: box.x, y: box.y, w: box.w, h: box.h + Double(depth) + 2), cw, ch)
                mouthBox = box
                mouthPivotY = R(r.y + r.h / 2)
                closedImg = try fit(mc)
                openImg = try openFromLine(closedImg, Int(box.h), Double(depth), px); openSame = false
                halfImg = try openFromLine(closedImg, Int(box.h), Double(max(3, R(Double(depth) * 0.5))), px); halfSame = false
                fixes.append("Made the open and half-open mouth below the one shut mouth drawn")
            }
        }
        let extra = try [mRound, mWide, mSmile, mPout].map { try $0.map(fit) }
        var allImgs = [closedImg]
        if !halfSame { allImgs.append(halfImg) }
        if !openSame { allImgs.append(openImg) }
        allImgs += extra.compactMap { $0 }
        let rung = try withClearRing(allImgs, box, cw, ch, px)
        var i = 0
        func next() -> ImageRGBA { defer { i += 1 }; return rung.images[i] }
        let rClosed = next(), rHalf = halfSame ? nil : next(), rOpen = openSame ? nil : next()
        let ex = extra.map { $0 == nil ? nil : next() }
        let closedPath = try putTex("mouth_closed", rClosed)
        let halfPath = try rHalf.map { try putTex("mouth_half", $0) } ?? closedPath
        let openPath = try rOpen.map { try putTex("mouth_open", $0) } ?? closedPath
        var frames = [closedPath, halfPath, openPath], visemes = ["closed", "half", "open"]
        if let rd = ex[0] { frames.append(try putTex("mouth_round", rd)); visemes.append("round") }
        if let wd = ex[1] { frames.append(try putTex("mouth_wide", wd)); visemes.append("wide") }
        let smileTex = try ex[2].map { try putTex("mouth_smile", $0) }, poutTex = try ex[3].map { try putTex("mouth_pout", $0) }
        mouth = Mouth(rect: rung.rect, tex: closedPath, frames: frames, visemes: visemes,
                      pivot: [R(box.x + box.w / 2), mouthPivotY ?? R(box.y + box.h * 0.25)], smileTex: smileTex, poutTex: poutTex)
        if compOpen != nil && mOpen == nil { fixes.append("Composited \(comp.count) sub-mouth layers into viseme frames") }
    }
    // the brows merged
    var brows: (rect: RectPx, tex: String)?
    if !browLayers.isEmpty {
        let b = clampBox(unionRect(browLayers.map(\.rect)), cw, ch)
        let rung = try withClearRing([try compositeIntoRect(browLayers.map { ($0.image, $0.rect, 1) }, b, px)], b, cw, ch, px)
        brows = (rung.rect, try putTex("brows", rung.images[0]))
    }
    func scleraFirst(_ s: String) -> NormalizedLayer? {
        work.first { $0.layer.role.rawValue == "eye_\(s)_sclera" } ?? work.first { $0.layer.role.rawValue == "eye_\(s)" }
    }
    let primaryL = scleraFirst("l"), primaryR = scleraFirst("r")
    let hasIrisL = hasRole(.eye_l_iris), hasIrisR = hasRole(.eye_r_iris)
    var eyeClip: [String: String] = [:]
    if primaryL != nil { eyeClip["L"] = "eye_L" }
    if primaryR != nil { eyeClip["R"] = "eye_R" }
    // toggles and chains
    var toggles: [JObj] = [], toggleIds: [String] = []
    func ensureToggle(_ id: String, _ group: String?, _ on: Bool) -> String {
        var tid = String(replace("[^A-Za-z0-9_-]", id, "_").prefix(60)); if tid.isEmpty { tid = "slot" }
        if !toggleIds.contains(tid) {
            toggleIds.append(tid)
            var t: JObj = ["id": tid, "default": on, "label": toggleLabels[tid] ?? ["en": tid]]
            if let g = group { t["group"] = String(replace("[^A-Za-z0-9_-]", g, "_").prefix(60)) }
            toggles.append(t)
        }
        return tid
    }
    var chains: [JObj] = []
    func makeChain(_ id: String, _ rect: RectPx, _ root: PointPx?, _ strength: Double) -> String {
        let rx = R(root?.x ?? rect.x + rect.w / 2), ry = R(root?.y ?? rect.y + rect.h * 0.1)
        let ty = R(rect.y + rect.h * 0.94), tx = R(rect.x + rect.w / 2)
        let pts = [[rx, ry], [R(Double(rx) + Double(tx - rx) * 0.35), R(Double(ry) + Double(ty - ry) * 0.35)],
                   [R(Double(rx) + Double(tx - rx) * 0.7), R(Double(ry) + Double(ty - ry) * 0.7)], [tx, max(ry + 8, ty)]]
        let span = max(24, hypot(Double(tx - rx), Double(ty - ry)))
        let cid = String("ch_\(id)".prefix(48))
        chains.append(["id": cid, "points": pts, "k": [36, 16], "damp": 0.28, "drive": min(1.5, 0.75 * strength), "hang": 0.35,
                       "wind": 0.85 * strength, "freq": 1.4 + Double(chains.count % 5) * 0.22, "limit": min(rect.w * 0.8 + 40, span * 0.38),
                       "sigma": max(24, max(rect.w, rect.h) * 0.55), "reach": 1.25])
        return cid
    }
    var outLayers: [JObj] = []
    var mappedRoles: [String: String] = [:], unmapped: [String] = []
    var faceEmitted = false, mouthEmitted = false
    func eyePivot(_ side: String, _ rect: RectPx) -> [Int] {
        let box = (side == "L" ? eyeLBox : eyeRBox) ?? rect
        return [R(box.x + box.w / 2), R(box.y + box.h * 0.58)]
    }
    func gazeRange(_ side: String) -> [Int] {
        let eb = side == "L" ? eyeLBox : eyeRBox
        return [max(3, R((eb?.w ?? headRx * 0.42) * 0.16)), max(2, R((eb?.h ?? headRy * 0.26) * 0.15))]
    }
    func rect(_ e: inout JObj, _ r: RectPx) { e["x"] = r.x; e["y"] = r.y; e["w"] = r.w; e["h"] = r.h }
    let lidLayers = work.filter { $0.layer.role == .eye_l_closed || $0.layer.role == .eye_r_closed }
    var emittedLids: [NormalizedLayer] = []
    func emitLid(_ n: NormalizedLayer) throws {
        if emittedLids.contains(where: { $0 === n }) { return }
        emittedLids.append(n)
        let side = n.layer.role == .eye_l_closed ? "L" : "R"
        let id = sanitizeId("lid_\(side)", &usedIds)
        let rung = try withClearRing([n.image], n.rect, cw, ch, px)
        var e: JObj = ["id": id, "texture": try putTex(id, rung.images[0]), "group": "head", "depth": 0.12, "role": "lid_\(side)"]
        rect(&e, rung.rect)
        if hasSmileEye { e["hide"] = ["laugh": 1] }
        outLayers.append(e)
        if !madeLids.contains(where: { $0 === n }) { mappedRoles[n.layer.id] = "lid_\(side)" }
    }
    for n in work {
        if cancelled() { throw CancellationError() }
        let r = n.layer.role
        if [.brows, .brow_l, .brow_r].contains(r) { continue }
        if isMouthRole(r) {
            if !mouthEmitted, let m = mouth {
                mouthEmitted = true
                let id = sanitizeId("mouth", &usedIds)
                var e: JObj = ["id": id, "texture": m.tex, "frames": m.frames, "visemes": m.visemes, "group": "head", "depth": 0.14, "role": "mouth", "pivot": m.pivot]
                rect(&e, m.rect)
                var hide: [String: Int] = [:]
                if m.smileTex != nil { hide["smile"] = 1 }
                if m.poutTex != nil { hide["puffed"] = 1 }
                if !hide.isEmpty { e["hide"] = hide }
                outLayers.append(e)
                for (tex, name, ex) in [(m.smileTex, "expr_smile_mouth", "smile"), (m.poutTex, "expr_puffed_mouth", "puffed")] {
                    guard let tex else { continue }
                    var x: JObj = ["id": sanitizeId(name, &usedIds), "texture": tex, "group": "head", "depth": 0.14, "show": [ex: 1]]
                    rect(&x, m.rect)
                    outLayers.append(x)
                }
            }
            mappedRoles[n.layer.id] = "mouth"
            continue
        }
        if r == .eye_l_closed || r == .eye_r_closed { try emitLid(n); continue }
        if n === primaryL { for l in lidLayers where l.layer.role == .eye_l_closed { try emitLid(l) } }
        else if n === primaryR { for l in lidLayers where l.layer.role == .eye_r_closed { try emitLid(l) } }
        let gd = groupAndDepthFor(r, n.layer.sourceGroup)
        let depth = n.layer.depthHint.map { max(-0.8, min(0.8, $0)) } ?? gd.depth
        let id: String
        if r == .face && !faceEmitted { faceEmitted = true; id = sanitizeId("face", &usedIds) }
        else if n === primaryL { id = sanitizeId("eye_L", &usedIds); eyeClip["L"] = id }
        else if n === primaryR { id = sanitizeId("eye_R", &usedIds); eyeClip["R"] = id }
        else { id = sanitizeId(n.layer.id, &usedIds) }
        let rung = try withClearRing([n.image], n.rect, cw, ch, px)
        let tex = try putTex(id, rung.images[0])
        var e: JObj = ["id": id, "texture": tex, "group": gd.group.rawValue, "depth": depth]
        rect(&e, rung.rect)
        func eyeHides() -> [String: Int] { var h: [String: Int] = [:]; if hasSmileEye { h["laugh"] = 1 }; if hasStarryEye { h["starry_eyes"] = 1 }; return h }
        switch r {
        case .eye_l, .eye_l_sclera, .eye_l_lashes, .eye_l_crease, .eye_r, .eye_r_sclera, .eye_r_lashes, .eye_r_crease:
            let side = r.rawValue.hasPrefix("eye_l") ? "L" : "R", primary = side == "L" ? primaryL : primaryR
            e["role"] = "eye_\(side)"; e["pivot"] = eyePivot(side, n.rect)
            if n === primary && (side == "L" ? hasIrisL : hasIrisR) { e["mask"] = tex }
            if hasSmileEye { e["hide"] = ["laugh": 1] }
            mappedRoles[n.layer.id] = n === primary ? "eye_\(side) (sclera/mask)" : "eye_\(side) (lashes)"
        case .eye_l_iris, .eye_r_iris:
            let side = r == .eye_l_iris ? "L" : "R"
            e["role"] = "iris_\(side)"
            if let c = eyeClip[side] { e["clip"] = c }
            e["range"] = gazeRange(side); e["pivot"] = eyePivot(side, n.rect)
            let h = eyeHides(); if !h.isEmpty { e["hide"] = h }
            mappedRoles[n.layer.id] = "iris_\(side)"
        case .eye_l_shine, .eye_r_shine:
            let side = r == .eye_l_shine ? "L" : "R"
            e["role"] = "shine_\(side)"
            if let c = eyeClip[side] { e["clip"] = c }
            let rg = gazeRange(side); e["range"] = [R(Double(rg[0]) * 1.12), R(Double(rg[1]) * 1.12)]; e["pivot"] = eyePivot(side, n.rect)
            let h = eyeHides(); if !h.isEmpty { e["hide"] = h }
            mappedRoles[n.layer.id] = "shine_\(side)"
        case .eye_l_smile, .eye_r_smile: e["show"] = ["laugh": 1]; mappedRoles[n.layer.id] = "expr:laugh"
        case .eye_l_starry, .eye_r_starry: e["show"] = ["starry_eyes": 1]; mappedRoles[n.layer.id] = "expr:starry_eyes"
        case .blush:
            e["role"] = "blush"
            var b: [String: Double] = ["shy": 1]
            if exprIds.contains("smile") { b["smile"] = 0.35 }
            if exprIds.contains("laugh") { b["laugh"] = 0.45 }
            e["blush"] = b; mappedRoles[n.layer.id] = "blush"
        case .neck_shadow: e["role"] = "neck_shadow"; mappedRoles[n.layer.id] = "neck_shadow"
        case .glasses, .headwear:
            if r == .glasses { e["role"] = "glasses" }
            if options.enableToggles {
                e["toggle"] = ensureToggle(n.layer.toggle ?? r.rawValue, n.layer.toggleGroup, n.layer.toggleDefault ?? true)
                e["show"] = [toggleSentinel: 1]
            }
            mappedRoles[n.layer.id] = r.rawValue
        case .skirt: e["role"] = "skirt"; mappedRoles[n.layer.id] = "skirt"
        case .expression_overlay where n.layer.expression != nil:
            let eid = exprId(n.layer.expression!)
            e["role"] = "expr"; e["expression"] = eid; mappedRoles[n.layer.id] = "expr:\(eid)"
        default:
            if let t = n.layer.toggle, options.enableToggles {
                e["toggle"] = ensureToggle(t, n.layer.toggleGroup, n.layer.toggleDefault ?? true)
                e["show"] = [toggleSentinel: 1]
            }
            if r == .unknown { unmapped.append(n.layer.id) } else { mappedRoles[n.layer.id] = "\(gd.group.rawValue):\(r.rawValue)" }
        }
        if options.enableChains && (n.layer.swingHint != nil || isSwingingRole(r)) && n.rect.h >= 16 && chains.count < 24 {
            e["bones"] = [makeChain(id, n.rect, n.layer.swingHint?.root ?? n.layer.pivot, n.layer.swingHint?.strength ?? 1)]
        }
        outLayers.append(e)
    }
    for l in lidLayers { try emitLid(l) }
    if let b = brows {
        var e: JObj = ["id": sanitizeId("brows", &usedIds), "texture": b.tex, "group": "head", "depth": 0.16]
        rect(&e, b.rect)
        outLayers.append(e)
        for bl in browLayers { mappedRoles[bl.layer.id] = "brows" }
    }
    // soft parts: pinchable cheeks, and upright ears where ear layers sit high on the head
    var softParts: [JObj] = []
    if options.enableSoftParts && faceRect.w >= 40 && faceRect.h >= 40 {
        let eyeBottom = eyeBoxes.isEmpty ? headCy + headRy * 0.05 : Double(eyeBoxes.map { $0[3] }.max()!)
        let cheekY = R(max(eyeBottom + headRy * 0.18, headCy + headRy * 0.28))
        let crx = max(12, R(headRx * 0.28)), cry = max(10, R(headRy * 0.22))
        let cL = lm.cheekL ?? PointPx(x: Double(R(headCx - headRx * 0.56)), y: Double(cheekY))
        let cR = lm.cheekR ?? PointPx(x: Double(R(headCx + headRx * 0.56)), y: Double(cheekY))
        let cutTop = R(eyeBottom + 2), cutBot = R(eyeBottom + max(8, Double(cry) * 0.6))
        for (cid, c) in [("cheek_L", cL), ("cheek_R", cR)] {
            softParts.append(["kind": "cheek", "id": cid, "center": [R(c.x), R(c.y)], "radius": [crx, cry], "cuts": [["axis": "y", "from": cutTop, "to": cutBot]]])
        }
        for (erole, eid) in [(SemanticRole.ear_l, "ear_L"), (.ear_r, "ear_R")] {
            guard let el = work.first(where: { $0.layer.role == erole }), el.rect.y < headCy - headRy * 0.35, el.rect.h >= 16 else { continue }
            let l = erole == .ear_l
            let rootX = R(el.rect.x + el.rect.w * (l ? 0.75 : 0.25)), rootY = R(el.rect.y + el.rect.h * 0.85)
            let tipX = R(el.rect.x + el.rect.w * (l ? 0.25 : 0.75)), tipY = R(el.rect.y + el.rect.h * 0.12)
            if hypot(Double(tipX - rootX), Double(tipY - rootY)) >= 8 {
                softParts.append(["kind": "ear", "id": eid, "spine": [[rootX, rootY], [tipX, tipY]],
                                  "width": [max(8, R(el.rect.w * 0.45)), max(6, R(el.rect.w * 0.3))]])
            }
        }
    }
    let expressions: [JObj] = exprIds.enumerated().map { i, id in
        var e: JObj = ["id": id, "label": stdLabels[id] ?? ["en": replace("^x_", id, "", once: true)]]
        if i < 9 { e["hotkey"] = String(i + 1) }
        return e
    }
    var meta: JObj = ["generator": (ir.meta?["generator"] as? JObj) ?? ["name": "livliv-import-\(ir.format.rawValue)"],
                      "created": ISO8601DateFormatter().string(from: Date()), "watermark": ["kind": "none"]]
    if let a = ir.meta?["author"] { meta["author"] = a }
    if let l = ir.meta?["license"] { meta["license"] = l }
    var anchors: JObj = ["head": ["cx": R(headCx), "cy": R(headCy), "rx": R(headRx), "ry": R(headRy)],
                         "face": [R(faceRect.x), R(faceRect.y), R(faceRect.x + faceRect.w), R(faceRect.y + faceRect.h)],
                         "neck_y": neckY, "top_y": R(topY), "bottom_y": R(bottomY), "hair_root_y": hairRootY]
    if !eyeBoxes.isEmpty { anchors["eyes"] = eyeBoxes }
    if let b = browBoxes { anchors["brows"] = b.map { $0 as Any? ?? NSNull() } }
    if let bl = browLines, bl.contains(where: { $0 != nil }) { anchors["brow_lines"] = bl.map { $0 as Any? ?? NSNull() } }
    if let mb = mouthBox {
        anchors["jaw"] = ["top": R(mb.y), "chin": R(min(Double(neckY), faceRect.y + faceRect.h)), "half": max(2, R(faceRect.h * 0.012)),
                          "open": max(4, R(faceRect.h * 0.025)), "round": max(3, R(faceRect.h * 0.018)), "wide": max(2, R(faceRect.h * 0.01))]
    }
    if let c = lm.chest { anchors["chest"] = ["cx": R(c.cx), "cy": R(c.cy), "rx": R(c.rx), "ry": R(c.ry)] }
    var rig: JObj = [:]
    if !chains.isEmpty { rig["chains"] = chains }
    if !softParts.isEmpty { rig["parts"] = softParts }
    var tuning: JObj = [:]
    if options.enableEffects {
        tuning = ["shading": 0.7, "bangs_shadow": 0.65, "relief": 0.7, "lash_bounce": 0.7, "eye_jelly": 0.7, "eye_shine": 1, "hair_wave": 0.75, "talk_coupling": 0.7]
        if !softParts.isEmpty { tuning["parts"] = 1 }
    }
    var safeName = String((options.name ?? ir.name).trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
    if safeName.isEmpty { safeName = "Imported Character" }
    var model: JObj = ["format": "livliv-model", "version": 4, "name": safeName, "meta": meta, "canvas": [Int(cw), Int(ch)],
                       "profile": ["id": "anime_half", "facing": "front", "glasses": hasRole(.glasses)], "anchors": anchors,
                       "expressions": expressions, "layers": outLayers, "x-source": ["format": ir.format.rawValue, "label": ir.sourceLabel]]
    if !toggles.isEmpty { model["requires"] = ["toggles"]; model["toggles"] = toggles }
    if !rig.isEmpty { model["rig"] = rig }
    if !tuning.isEmpty { model["tuning"] = tuning }
    if brows != nil { model["brow_style"] = ["over_bangs_alpha": 0.72] }
    let json = try JSONSerialization.data(withJSONObject: model, options: [.prettyPrinted, .sortedKeys])
    // validated by the player's own reader before it is handed back
    let def = try readModel(try parseJSON(json), lang: "en")
    files["model.json"] = json
    var score = 40
    if faceEmitted { score += 15 }
    if eyeClip["L"] != nil && eyeClip["R"] != nil && primaryL != nil && primaryR != nil { score += 15 }
    if hasIrisL && hasIrisR { score += 8 }
    if lidLayers.count >= 2 { score += madeLids.isEmpty ? 8 : 4 }
    if mouth != nil { score += 8 }
    if brows != nil { score += 3 }
    if !frontHair.isEmpty { score += 3 }
    if !unmapped.isEmpty { score = max(20, score - min(15, unmapped.count * 2)) }
    if !faceEmitted { diagnostics.append(ImportDiagnostic(level: .warn, code: "no-face", message: "No dedicated face/head_base layer detected; head turns use inferred face box")) }
    if !madeLids.isEmpty { diagnostics.append(ImportDiagnostic(level: .info, code: "made-lids", message: "No closed-eye layers: the eyes close on their upper lash lines")) }
    if primaryL == nil && primaryR == nil { diagnostics.append(ImportDiagnostic(level: .info, code: "no-split-eyes", message: "Eyes are baked into face/head layer; blink will be subtle")) }
    let report = ImportReport(format: ir.format, sourceLabel: ir.sourceLabel, name: safeName, canvas: (Int(cw), Int(ch)), inputLayers: ir.layers.count,
                              outputLayers: outLayers.count, mappedRoles: mappedRoles, unmappedLayers: unmapped, fixesApplied: fixes,
                              diagnostics: diagnostics, score: min(100, max(0, score)))
    return ImportedModel(format: ir.format, modelJson: json, model: def, files: files, report: report)
}
