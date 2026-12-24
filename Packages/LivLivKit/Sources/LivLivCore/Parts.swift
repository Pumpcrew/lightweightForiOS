// Soft parts (runtime/parts.ts, model.json rig.parts, format 4.3): regions of the picture that move on their own, added
// after a character is built and changing no image. A part is a field of weights over the model's lattice, a way the
// weights move what lies in it, and the drivers that push it. Three kinds: an upright animal ear (a spring about its
// root, thrown by the head, twitching now and then), a cheek a pointer presses and pulls, and a soft mass (one or two
// lobes moving whole as the body moves). Kinds this player does not know are skipped; a part that is not valid is dropped.
import Foundation

// MARK: - Definitions

public struct PartCut: Sendable { public var axisX: Bool; public var from: Double; public var to: Double }
public struct PartPin: Sendable { public var line: [(Double, Double)]; public var near: Double; public var far: Double }
public struct PartMask: Sendable { public var x0, y0, step: Double; public var w, h: Int; public var data: [UInt8] }
/// the shared building blocks as the player plays them
public struct PartShared: Sendable {
    public var cuts: [PartCut] = [], pins: [PartPin] = []
    public var mask: PartMask?
    public var avoid: [String] = []
}
public struct EarPart: Sendable {
    public var id: String
    public var spine: [(Double, Double)]
    public var width: (Double, Double)
    public var feather, bend, hz, damp, drive, maxAngle, hang, twitch: Double
    public var twitchEvery: (Double, Double)
    public var shared: PartShared
}
public struct CheekPart: Sendable {
    public var id: String
    public var center: (Double, Double), radius: (Double, Double)
    public var core, hz, damp, inward, press, squish, reach: Double
    public var shared: PartShared
}
public struct MassLobe: Sendable { public var center: (Double, Double); public var radius: (Double, Double) }
public struct MassPart: Sendable {
    public var id: String
    public var lobes: [MassLobe]
    public var band: (Double, Double, Double)
    public var hz, damp, swing, squash, drive, side, lag: Double
    public var pairHz, pairGain: Double
    public var head: (Double, Double, Double)
    public var breath, talk, max: Double
    public var shared: PartShared
}
public enum Part: Sendable {
    case ear(EarPart), cheek(CheekPart), mass(MassPart)
    public var id: String { switch self { case .ear(let e): return e.id; case .cheek(let c): return c.id; case .mass(let m): return m.id } }
    public var kind: String { switch self { case .ear: return "ear"; case .cheek: return "cheek"; case .mass: return "mass" } }
    public var shared: PartShared { switch self { case .ear(let e): return e.shared; case .cheek(let c): return c.shared; case .mass(let m): return m.shared } }
}

enum PartK {
    // [default, lo, hi]
    static let ear: [(String, Double, Double, Double)] = [("feather", 0.35, 0, 2), ("bend", 1, 0.05, 1), ("hz", 5, 0.5, 20), ("damp", 0.5, 0, 2),
                                                          ("drive", 4, 0, 20), ("max_angle", 12, 0, 45), ("hang", 0, 0, 1), ("twitch", 7, 0, 30)]
    static let earEvery = (5.0, 10.0), everyRange = (1.0, 120.0)
    static let cheek: [(String, Double, Double, Double)] = [("core", 0.4, 0.05, 0.95), ("hz", 5, 0.5, 20), ("damp", 0.3, 0.05, 2), ("inward", 0.4, 0, 1),
                                                            ("press", 0.45, 0, 1), ("squish", 0.5, 0, 1)]
    static let cheekReach = 0.16
    static let mass: [(String, Double, Double, Double)] = [("hz", 2, 0.5, 6), ("damp", 0.3, 0.05, 1.5), ("swing", 0.12, 0, 0.5), ("squash", 0.15, 0, 0.5),
                                                           ("drive", 0.5, 0, 3), ("side", 1, 0, 1.5), ("lag", 0.05, 0, 0.3)]
    static let massBand = (1.2, 0.9, 0.9), bandRange = (0.2, 3.0)
    static let pairHz = (0.92, 0.7, 1.0), pairGain = (0.9, 0.5, 1.0)
    static let scaledHead = 1.0 / 50, scaledBreath = 1.0 / 50, scaledTalk = 1.0 / 2
    static let shared = ["kind", "id", "needs", "cuts", "pins", "mask", "avoid"]
    static func fields(_ kind: String) -> Set<String> {
        switch kind {
        case "ear": return Set(shared + ["spine", "width", "twitch_every"] + ear.map { $0.0 })
        case "cheek": return Set(shared + ["center", "radius", "reach"] + cheek.map { $0.0 })
        default: return Set(shared + ["lobes", "band", "pair", "head", "breath", "talk", "max"] + mass.map { $0.0 })
        }
    }
    static let twitchPush = 0.07, twitchBoth = 0.35, twitchLag = 0.06, twitchLagSpread = 0.03, twitchFirst = 2.0, twitchFirstSpread = 4.0
    static let pulses = 4, restAngle = 1e-5, restSpeed = 1e-4
    static let restPx = 1e-4, restPxSpeed = 1e-3
    static let holdHz = 9.0, holdDamp = 0.85, pressInHz = 14.0, pressInDamp = 0.9, minPress = 0.09, dragSlop = 4.0, take = 0.15
    static let dentR = 0.4, dentMax = 0.9, foldShare = 0.65, bendMax = 0.95, holdLost = 10.0
    static let reactIn = 0.12, reactOut = 0.2, reactPokeFrom = 3, reactManyFrom = 6, reactHoldAfter = 0.8, reactGap = 2.0, reactPoolMax = 64
    static let reactSeed: UInt32 = 0x51ed2701
    static let capWays = 32
}

private func clampD(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)) }
private func pointOf(_ q: JSONValue) -> (Double, Double)? { guard let a = q.numbers, a.count == 2 else { return nil }; return (a[0], a[1]) }
private let idRE = try! NSRegularExpression(pattern: "^[A-Za-z][A-Za-z0-9_]{0,63}$")

/// the soft parts of a model this player plays: rig.parts read as untrusted input. Never throws
public func readParts(_ model: ModelDef, warn: (String) -> Void = { _ in }) -> [Part] {
    guard let raw = model.rig.parts, !raw.isNull else { return [] }
    guard let list = raw.array, list.count <= Limits.parts else { warn("rig.parts is not a list of at most \(Limits.parts): none of it is played"); return [] }
    let W = model.canvas.w, H = model.canvas.h, side = max(W, H)
    func inside(_ q: (Double, Double)) -> Bool { q.0 >= -W && q.0 <= 2 * W && q.1 >= -H && q.1 <= 2 * H }
    var parts: [Part] = [], ids = Set<String>(), count: [String: Int] = [:]
    let most = ["ear": Limits.ears, "cheek": Limits.cheeks, "mass": Limits.masses]
    var maskBytes = 0
    for e in list {
        guard let d = e.object else { warn("a part is not an object"); continue }
        guard let kind = d["kind"]?.string, kind == "ear" || kind == "cheek" || kind == "mass" else { continue }
        let rawId = d["id"]?.string
        let id: String? = rawId.flatMap { s in idRE.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil && !ids.contains(s) ? s : nil }
        let name = id ?? rawId.map { String($0.prefix(64)) } ?? "(no id)"
        func bad(_ why: String) { warn("part \(name) is not played: \(why)") }
        if let n = d["needs"], !n.isNull {
            guard let na = n.array, na.count <= Limits.needs, na.allSatisfy({ $0.string != nil }) else { bad("its needs is not a list of at most \(Limits.needs) names"); continue }
            let known = PartK.fields(kind)
            if na.contains(where: { !known.contains($0.string!) }) { continue }
        }
        guard let id else { bad("its id is missing, not an id, or used twice"); continue }
        func num(_ k: String, _ def: Double, _ lo: Double, _ hi: Double) -> Double?? {
            let v = d[k] ?? .null
            if v.isNull { return .some(def) }
            if let x = v.number { return .some(clampD(x, lo, hi)) }
            bad("its \(k) is not a number"); return .none
        }
        func nums(_ table: [(String, Double, Double, Double)]) -> [String: Double]? {
            var out: [String: Double] = [:]
            for (k, def, lo, hi) in table { guard let v = num(k, def, lo, hi), let vv = v else { return nil }; out[k] = vv }
            return out
        }
        guard let shared = readShared(d, inside, bad) else { continue }
        var part: Part?
        switch kind {
        case "ear":
            guard let s = d["spine"]?.array, s.count >= 2, s.count <= Limits.partPoints, let spine = Optional(s.compactMap(pointOf)), spine.count == s.count else { bad("its spine is not 2 to \(Limits.partPoints) points"); continue }
            if !spine.allSatisfy(inside) { bad("its spine leaves the canvas"); continue }
            var len = 0.0
            for i in 1..<spine.count { len += hypot(spine[i].0 - spine[i - 1].0, spine[i].1 - spine[i - 1].1) }
            if !(len >= 4) { bad("its spine is shorter than 4 px"); continue }
            guard let wd = pointOf(d["width"] ?? .null), wd.0 > 0, wd.1 > 0 else { bad("its width is not two numbers above 0"); continue }
            guard let n = nums(PartK.ear) else { continue }
            var every = PartK.earEvery
            if let ev = d["twitch_every"], !ev.isNull {
                guard let p = pointOf(ev) else { bad("its twitch_every is not two numbers"); continue }
                let a = clampD(p.0, PartK.everyRange.0, PartK.everyRange.1)
                every = (a, clampD(p.1, a, PartK.everyRange.1))
            }
            part = .ear(EarPart(id: id, spine: spine, width: (min(wd.0, side), min(wd.1, side)), feather: n["feather"]!, bend: n["bend"]!, hz: n["hz"]!,
                                damp: n["damp"]!, drive: n["drive"]!, maxAngle: n["max_angle"]!, hang: n["hang"]!, twitch: n["twitch"]!, twitchEvery: every, shared: shared))
        case "cheek":
            guard let c = pointOf(d["center"] ?? .null), inside(c) else { bad("its center is not a point on the canvas"); continue }
            guard let r = pointOf(d["radius"] ?? .null), r.0 > 0, r.1 > 0 else { bad("its radius is not two numbers above 0"); continue }
            let radius = (clampD(r.0, 1, side), clampD(r.1, 1, side))
            guard let n = nums(PartK.cheek) else { continue }
            var reach = PartK.cheekReach * radius.0
            if let rv = d["reach"], !rv.isNull { guard let x = rv.number, x > 0 else { bad("its reach is not a number above 0"); continue }; reach = min(x, side) }
            part = .cheek(CheekPart(id: id, center: c, radius: radius, core: n["core"]!, hz: n["hz"]!, damp: n["damp"]!, inward: n["inward"]!,
                                    press: n["press"]!, squish: n["squish"]!, reach: reach, shared: shared))
        default:
            guard let L = d["lobes"]?.array, L.count >= 1, L.count <= Limits.lobes else { bad("its lobes are not 1 to \(Limits.lobes)"); continue }
            var lobes: [MassLobe] = []
            var ok = true
            for l in L {
                guard let c = pointOf(l["center"]), inside(c), let r = pointOf(l["radius"]), r.0 > 0, r.1 > 0 else { ok = false; break }
                lobes.append(MassLobe(center: c, radius: (clampD(r.0, 1, side), clampD(r.1, 1, side))))
            }
            if !ok { bad("a lobe is not a center on the canvas and a radius above 0"); continue }
            lobes.sort { $0.center.0 < $1.center.0 }
            guard let mx = d["max"]?.number, mx > 0 else { bad("its max is not a number above 0"); continue }
            guard let n = nums(PartK.mass) else { continue }
            func scaled(_ k: Double, _ v: JSONValue?) -> Double?? { guard let v, !v.isNull else { return .some(0) }; if let x = v.number { return .some(clampD(x, 0, k * side)) }; return .none }
            guard let br = scaled(PartK.scaledBreath, d["breath"]), let brv = br, let tk = scaled(PartK.scaledTalk, d["talk"]), let tkv = tk else { bad("its breath or talk is not a number"); continue }
            var head = (0.0, 0.0, 0.0)
            if let hv = d["head"], !hv.isNull {
                guard let a = hv.numbers, a.count == 3 else { bad("its head is not three numbers"); continue }
                let m = PartK.scaledHead * side
                head = (clampD(a[0], 0, m), clampD(a[1], 0, m), clampD(a[2], 0, m))
            }
            var band = PartK.massBand
            if let bv = d["band"], !bv.isNull {
                guard let a = bv.numbers, a.count == 3 else { bad("its band is not three numbers"); continue }
                band = (clampD(a[0], PartK.bandRange.0, PartK.bandRange.1), clampD(a[1], PartK.bandRange.0, PartK.bandRange.1), clampD(a[2], PartK.bandRange.0, PartK.bandRange.1))
            }
            var pHz = PartK.pairHz.0, pGain = PartK.pairGain.0
            if let p = d["pair"], !p.isNull {
                guard let po = p.object, (po["hz"].map { $0.isNull || $0.number != nil } ?? true), (po["gain"].map { $0.isNull || $0.number != nil } ?? true) else { bad("its pair is not an object of numbers"); continue }
                if let h = po["hz"]?.number { pHz = clampD(h, PartK.pairHz.1, PartK.pairHz.2) }
                if let g = po["gain"]?.number { pGain = clampD(g, PartK.pairGain.1, PartK.pairGain.2) }
            }
            part = .mass(MassPart(id: id, lobes: lobes, band: band, hz: n["hz"]!, damp: n["damp"]!, swing: n["swing"]!, squash: n["squash"]!,
                                  drive: n["drive"]!, side: n["side"]!, lag: n["lag"]!, pairHz: pHz, pairGain: pGain, head: head,
                                  breath: brv, talk: tkv, max: min(mx, side), shared: shared))
        }
        guard let p = part else { continue }
        if (count[kind] ?? 0) >= most[kind]! { bad("a model has at most \(most[kind]!) of kind \(kind)"); continue }
        let bytes = maskBytes + (shared.mask?.data.count ?? 0)
        if bytes > Limits.maskBytes { bad("the masks come to more than \(Limits.maskBytes) bytes"); continue }
        maskBytes = bytes
        count[kind, default: 0] += 1
        ids.insert(id)
        parts.append(p)
    }
    return parts
}

private func readShared(_ d: [String: JSONValue], _ inside: ((Double, Double)) -> Bool, _ bad: (String) -> Void) -> PartShared? {
    var out = PartShared()
    if let c = d["cuts"], !c.isNull {
        guard let a = c.array, a.count <= Limits.cuts else { bad("its cuts are not a list of at most \(Limits.cuts)"); return nil }
        for o in a {
            guard let ax = o["axis"].string, ax == "x" || ax == "y", let f = o["from"].number, let t = o["to"].number, f != t else { bad("a cut is not an axis and two different numbers"); return nil }
            out.cuts.append(PartCut(axisX: ax == "x", from: f, to: t))
        }
    }
    if let p = d["pins"], !p.isNull {
        guard let a = p.array, a.count <= Limits.pins else { bad("its pins are not a list of at most \(Limits.pins)"); return nil }
        for o in a {
            guard let la = o["line"].array, la.count >= 2, la.count <= Limits.partPoints else { bad("a pin's line is not 2 to \(Limits.partPoints) points on the canvas"); return nil }
            let line = la.compactMap(pointOf)
            if line.count != la.count || !line.allSatisfy(inside) { bad("a pin's line is not 2 to \(Limits.partPoints) points on the canvas"); return nil }
            guard let near = o["near"].number, let far = o["far"].number, near >= 0, far > near else { bad("a pin's near and far are not 0 <= near < far"); return nil }
            out.pins.append(PartPin(line: line, near: near, far: far))
        }
    }
    if let m = d["mask"], !m.isNull {
        guard m.object != nil, let o = pointOf(m["origin"]), inside(o), let st = m["step"].number, let sz = pointOf(m["size"]) else { bad("its mask is not an origin, a step and a size"); return nil }
        let (w, h) = sz
        guard w == w.rounded(), h == h.rounded(), w >= 1, h >= 1, w * h <= Double(Limits.maskCells) else { bad("its mask's size is not whole numbers of at most \(Limits.maskCells) points"); return nil }
        let n = Int(w) * Int(h)
        guard let s = m["data"].string, s.count == 4 * ((n + 2) / 3), s.range(of: "^[A-Za-z0-9+/]*={0,2}$", options: .regularExpression) != nil,
              let bytes = Data(base64Encoded: s), bytes.count == n else { bad("its mask's data is not base64 of its size"); return nil }
        out.mask = PartMask(x0: o.0, y0: o.1, step: clampD(st, 2, 64), w: Int(w), h: Int(h), data: [UInt8](bytes))
    }
    if let a = d["avoid"], !a.isNull {
        let groups = Set(LayerGroup.allNames)
        guard let l = a.array, l.count <= groups.count, l.allSatisfy({ $0.string.map { groups.contains($0) } ?? false }) else { bad("its avoid is not a list of layer groups"); return nil }
        var seen = Set<String>()
        out.avoid = l.compactMap { $0.string }.filter { seen.insert($0).inserted }
    }
    return out
}

// MARK: - The field

/// where a part acts: its weight (0..1) at a place at rest, and a box outside which it is 0
final class SoftField {
    let box: (Double, Double, Double, Double)
    let cost: Int
    let at: (Double, Double) -> Double
    let env: ((Double, Double) -> Double)?
    init(box: (Double, Double, Double, Double), cost: Int, at: @escaping (Double, Double) -> Double, env: ((Double, Double) -> Double)? = nil) {
        self.box = box; self.cost = cost; self.at = at; self.env = env
    }
}

@inline(__always) private func psmooth(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
    if !(e1 > e0) { return x < e0 ? 0 : 1 }
    let t = min(1, max(0, (x - e0) / (e1 - e0)))
    return t * t * (3 - 2 * t)
}
private func lineDist(_ x: Double, _ y: Double, _ line: [(Double, Double)]) -> Double {
    var best = Double.infinity
    for i in 1..<line.count {
        let ax = line[i - 1].0, ay = line[i - 1].1, vx = line[i].0 - ax, vy = line[i].1 - ay, L2 = vx * vx + vy * vy
        let t = L2 > 0 ? min(1, max(0, ((x - ax) * vx + (y - ay) * vy) / L2)) : 0
        best = min(best, hypot(x - ax - t * vx, y - ay - t * vy))
    }
    return best
}
func maskAt(_ m: PartMask, _ x: Double, _ y: Double) -> Double {
    let fx = min(Double(m.w - 1), max(0, (x - m.x0) / m.step)), fy = min(Double(m.h - 1), max(0, (y - m.y0) / m.step))
    let i = min(max(0, m.w - 2), Int(fx)), j = min(max(0, m.h - 2), Int(fy))
    let u = m.w > 1 ? fx - Double(i) : 0, v = m.h > 1 ? fy - Double(j) : 0, i2 = min(m.w - 1, i + 1), j2 = min(m.h - 1, j + 1)
    let a = Double(m.data[j * m.w + i]), b = Double(m.data[j * m.w + i2]), c = Double(m.data[j2 * m.w + i]), e = Double(m.data[j2 * m.w + i2])
    return ((a * (1 - u) + b * u) * (1 - v) + (c * (1 - u) + e * u) * v) / 255
}
func sharedAt(_ s: PartShared, _ x: Double, _ y: Double) -> Double {
    var w = 1.0
    for c in s.cuts {
        let v = c.axisX ? x : y
        w *= c.from < c.to ? psmooth(c.from, c.to, v) : 1 - psmooth(c.to, c.from, v)
        if w <= 0 { return 0 }
    }
    for p in s.pins { w *= psmooth(p.near, p.far, lineDist(x, y, p.line)); if w <= 0 { return 0 } }
    if let m = s.mask { w *= maskAt(m, x, y) }
    return w
}
private func pinCost(_ s: PartShared) -> Int { s.pins.reduce(0) { $0 + $1.line.count - 1 } }
private func plain(_ s: PartShared) -> Bool { s.cuts.isEmpty && s.pins.isEmpty && s.mask == nil }

func spineField(_ e: EarPart) -> SoftField {
    let s = e.spine, n = s.count - 1
    var ax = [Double](repeating: 0, count: n), ay = ax, vx = ax, vy = ax, L2 = ax, L = ax
    var len = 0.0, x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
    for i in 0..<n {
        ax[i] = s[i].0; ay[i] = s[i].1; vx[i] = s[i + 1].0 - ax[i]; vy[i] = s[i + 1].1 - ay[i]
        L2[i] = vx[i] * vx[i] + vy[i] * vy[i]; L[i] = L2[i].squareRoot(); len += L[i]
    }
    for (x, y) in s { x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x); y1 = max(y1, y) }
    let fe = e.feather * e.width.0, pad = max(e.width.0, e.width.1) + fe + 1
    let bare = plain(e.shared), sh = e.shared
    return SoftField(box: (x0 - pad, y0 - pad, x1 + pad, y1 + pad), cost: n + pinCost(e.shared)) { x, y in
        var bd = Double.infinity, bs = 0.0, acc = 0.0
        for i in 0..<n {
            if L2[i] > 0 {
                let t = min(1, max(0, ((x - ax[i]) * vx[i] + (y - ay[i]) * vy[i]) / L2[i]))
                let dx = x - ax[i] - t * vx[i], dy = y - ay[i] - t * vy[i], d = (dx * dx + dy * dy).squareRoot()
                if d < bd { bd = d; bs = acc + t * L[i] }
            }
            acc += L[i]
        }
        let u = bs / len
        let hw = e.width.0 + (e.width.1 - e.width.0) * u
        let w = psmooth(0, e.bend, u) * (1 - psmooth(hw, hw + fe, bd))
        return bare || w <= 0 ? w : w * sharedAt(sh, x, y)
    }
}
func cheekEnv(_ c: CheekPart, _ x: Double, _ y: Double) -> Double {
    let qx = (x - c.center.0) / c.radius.0, qy = (y - c.center.1) / c.radius.1
    let q = (qx * qx + qy * qy).squareRoot()
    if q >= 1 { return 0 }
    let w = 1 - psmooth(0.8, 1, q)
    return w > 0 ? w * sharedAt(c.shared, x, y) : 0
}
func cheekField(_ c: CheekPart) -> SoftField {
    let (cx, cy) = c.center, (rx, ry) = c.radius
    return SoftField(box: (cx - rx, cy - ry, cx + rx, cy + ry), cost: 1 + pinCost(c.shared), at: { x, y in
        let qx = (x - cx) / rx, qy = (y - cy) / ry, q = (qx * qx + qy * qy).squareRoot()
        if q >= 1 { return 0 }
        let w = 1 - psmooth(c.core, 1, q)
        return w > 0 ? w * sharedAt(c.shared, x, y) : 0
    }, env: { x, y in cheekEnv(c, x, y) })
}
/// a lobe's weight at (x, y), and where the point lies in the lobe's frame
@inline(__always) func lobeAt(_ l: MassLobe, _ band: (Double, Double, Double), _ x: Double, _ y: Double) -> (Double, Double, Double) {
    let ux = (x - l.center.0) / l.radius.0, uy = (y - l.center.1) / l.radius.1, d = (ux * ux + uy * uy).squareRoot()
    if d <= 1 { return (1, ux, uy) }
    let v = uy < 0 ? band.0 : band.2, b = band.1 + (v - band.1) * (uy * uy) / (d * d)
    return (1 - psmooth(1, 1 + b, d), ux, uy)
}
func massField(_ m: MassPart) -> SoftField {
    var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
    let reach = 1 + max(m.band.0, m.band.1, m.band.2)
    for l in m.lobes {
        x0 = min(x0, l.center.0 - l.radius.0 * reach); x1 = max(x1, l.center.0 + l.radius.0 * reach)
        y0 = min(y0, l.center.1 - l.radius.1 * reach); y1 = max(y1, l.center.1 + l.radius.1 * reach)
    }
    return SoftField(box: (x0, y0, x1, y1), cost: m.lobes.count + pinCost(m.shared)) { x, y in
        var rest = 1.0
        for l in m.lobes { rest *= 1 - lobeAt(l, m.band, x, y).0 }
        let w = 1 - rest
        return w > 0 ? w * sharedAt(m.shared, x, y) : 0
    }
}
func fieldOf(_ p: Part) -> SoftField {
    switch p { case .ear(let e): return spineField(e); case .cheek(let c): return cheekField(c); case .mass(let m): return massField(m) }
}
/// where a layer's mesh can have vertices: its box out to the lattice points round it
@inline(__always) func latticeBox(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ cell: Double) -> (Double, Double, Double, Double) {
    ((x / cell).rounded(.down) * cell, (y / cell).rounded(.down) * cell, ((x + w) / cell).rounded(.up) * cell, ((y + h) / cell).rounded(.up) * cell)
}
/// the parts, in order, whose fields a load can weigh within the limits
func withinBudget(_ parts: [(Part, SoftField)], _ boxes: [LayerDef], _ cell: Double, warn: (String) -> Void = { _ in }) -> [(Part, SoftField)] {
    var vertices = 0, work = 0
    var kept: [(Part, SoftField)] = []
    for (p, f) in parts {
        let (bx0, by0, bx1, by1) = f.box
        var v = 0
        for b in boxes {
            let (lx0, ly0, lx1, ly1) = latticeBox(b.x, b.y, b.w, b.h, cell)
            let x0 = max(bx0, lx0), y0 = max(by0, ly0), x1 = min(bx1, lx1), y1 = min(by1, ly1)
            if x1 < x0 || y1 < y0 { continue }
            v += (Int((x1 / cell).rounded(.down)) - Int((x0 / cell).rounded(.up)) + 1) * (Int((y1 / cell).rounded(.down)) - Int((y0 / cell).rounded(.up)) + 1)
        }
        if vertices + v > Limits.partVertices || work + v * (f.cost + 1) > Limits.partWork { warn("part \(p.id) is not played: its field would cover more than this player weighs"); continue }
        vertices += v; work += v * (f.cost + 1)
        kept.append((p, f))
    }
    return kept
}

// MARK: - Motion and drivers

/// what a part's spring reads each physics sub-step
struct SoftInput { var dt: Double; var time: Double; var gain: Double; var root: (Double, Double); var roll: Double; var mouth: Double?; var breath: Double? }

struct Hold { var on = false, at = (0.0, 0.0), drag = (0.0, 0.0), moved = false, t0 = -Double.infinity, up = -Double.infinity, cancel = false, last = -Double.infinity }
struct TouchTimes: Equatable { var down = -Double.infinity, up = -Double.infinity, cancel = false }

/// a part as it plays: an ear turns about its root by its spring's angle, a cheek or a mass shifts by its springs' offsets
final class SoftRun {
    let part: Part
    let field: SoftField
    let isEar: Bool
    // follow
    var p = (0.0, 0.0), v = (0.0, 0.0), a = (0.0, 0.0), started = false
    // ear
    var root = (0.0, 0.0), ax = (0.0, 1.0), reach = 1.0, out = 1.0, theta = 0.0, omega = 0.0
    var pulses: [(t0: Double, k: Double)] = []
    var unit = 0.0
    // cheek / mass
    var anchor = (0.0, 0.0), lobes = 1
    var x = [Double](repeating: 0, count: 4), u = [Double](repeating: 0, count: 4), shown = [Double](repeating: 0, count: 4)
    var mouth = 0.0
    var hold = Hold()
    var press = 0.0, pv = 0.0, pressAt = (0.0, 0.0), dir = (0.0, 0.0), cap = Double.infinity
    var caps: [Double]?
    var dentNorm = 1.0

    init(_ part: Part, _ field: SoftField) {
        self.part = part; self.field = field
        if case .ear = part { isEar = true } else { isEar = false }
    }
    var ear: EarPart? { if case .ear(let e) = part { return e }; return nil }
    var cheek: CheekPart? { if case .cheek(let c) = part { return c }; return nil }
    var mass: MassPart? { if case .mass(let m) = part { return m }; return nil }
}

/// the push strength that peaks a spring of hz, damp at 1 rad
func pulseUnit(_ hz: Double, _ damp: Double) -> Double {
    let w = 2 * Double.pi * hz, z = damp, h = 1.0 / 960
    var th = 0.0, om = 0.0, peak = 0.0, t = 0.0
    while t < 0.6 {
        let f = t < PartK.twitchPush ? pow(sin((Double.pi * t) / PartK.twitchPush), 2) : 0
        om += (-w * w * th - 2 * z * w * om + f) * h; th += om * h
        peak = max(peak, th)
        t += h
    }
    return peak > 0 ? 1 / peak : 0
}

private func earInertia(_ R: SoftRun, _ k: SoftInput) -> Double {
    let c = cos(k.roll), s = sin(k.roll)
    let ex = R.ax.0 * c - R.ax.1 * s, ey = R.ax.0 * s + R.ax.1 * c
    let across = -(R.a.0 * -ey + R.a.1 * ex) / R.reach
    return R.ear!.drive * k.gain * across
}

/// a seeded generator of numbers in [0, 1) (mulberry32)
final class Mulberry {
    private var a: UInt32
    init(_ seed: UInt32) { a = seed }
    func next() -> Double {
        a = a &+ 0x6d2b79f5
        var t = a
        t = (t ^ (t >> 15)) &* (t | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return Double(t ^ (t >> 14)) / 4294967296
    }
}

/// the twitches of one character's ears: one rhythm for all of them
final class Twitches {
    var next: Double
    var pending: [(t: Double, R: SoftRun, deg: Double)] = []
    private let random: () -> Double
    init(_ random: @escaping () -> Double, _ now: Double) {
        self.random = random
        next = now + PartK.twitchFirst + random() * PartK.twitchFirstSpread
    }
    func frame(_ turns: [SoftRun], _ time: Double, _ gain: Double) {
        if gain <= 0 { pending = [] }
        if time < next { return }
        let tw = turns.filter { ($0.ear?.twitch ?? 0) > 0 }
        if gain > 0 && !tw.isEmpty {
            let both = random() < PartK.twitchBoth, first = Int((random() * Double(tw.count)).rounded(.down))
            for (k, R) in tw.enumerated() {
                if !both && k != first { continue }
                let deg = R.ear!.twitch * (0.8 + 0.4 * random()) * gain
                let t = time + (both && k != first ? PartK.twitchLag + PartK.twitchLagSpread * random() : 0)
                pending.append((t, R, deg))
            }
        }
        let ev = (tw.first ?? turns.first)?.ear?.twitchEvery ?? PartK.earEvery
        next = time + ev.0 + random() * (ev.1 - ev.0)
    }
    func force(_ R: SoftRun, _ k: SoftInput) -> Double {
        if !pending.isEmpty {
            for i in pending.indices where pending[i].R === R && pending[i].t <= k.time {
                R.pulses.append((pending[i].t, R.out * R.unit * (pending[i].deg * Double.pi) / 180)); pending[i].t = .infinity
            }
            if R.pulses.count > PartK.pulses { R.pulses.removeFirst(R.pulses.count - PartK.pulses) }
        }
        var push = 0.0
        for q in R.pulses { let u = k.time - q.t0; if u > 0 && u < PartK.twitchPush { push += q.k * pow(sin((Double.pi * u) / PartK.twitchPush), 2) } }
        if let f = R.pulses.first, k.time - f.t0 > PartK.twitchPush { R.pulses = R.pulses.filter { k.time - $0.t0 <= PartK.twitchPush } }
        return push
    }
    func settle() { if !pending.isEmpty { pending = pending.filter { $0.t != .infinity } } }
}

@inline(__always) private func softLimit(_ v: Double, _ m: Double) -> Double { m * tanh(v / m) }

private func freeHold() -> Hold { Hold() }

/// a drag as the cheek follows it: softly capped at `reach`, and toward the face's middle at `inward` of that
func dragCap(_ dx: Double, _ dy: Double, _ dir: (Double, Double), _ reach: Double, _ inward: Double) -> (Double, Double) {
    let k = max(1e-3, inward), a = dx * dir.0 + dy * dir.1, tx = dx - a * dir.0, ty = dy - a * dir.1, ia = a > 0 ? a / k : a
    let L = (ia * ia + tx * tx + ty * ty).squareRoot()
    if !(L > 1e-6) || !(reach > 0) { return (0, 0) }
    let c = (reach * tanh(L / reach)) / L, ca = ia * c * (a > 0 ? k : 1)
    return (ca * dir.0 + tx * c, ca * dir.1 + ty * c)
}

private let capCos = (0..<PartK.capWays).map { cos((2 * Double.pi * Double($0)) / Double(PartK.capWays)) }
private let capSin = (0..<PartK.capWays).map { sin((2 * Double.pi * Double($0)) / Double(PartK.capWays)) }

func meshSlope(_ rest: [Float], _ tri: [UInt32], _ w: [Double]) -> Double {
    var g = 0.0
    var t = 0
    while t + 2 < tri.count {
        let a = Int(tri[t]), b = Int(tri[t + 1]), c = Int(tri[t + 2]); t += 3
        let wa = w[a], wb = w[b], wc = w[c]
        if wa == wb && wb == wc { continue }
        let ax = Double(rest[2 * a]), ay = Double(rest[2 * a + 1])
        let ux = Double(rest[2 * b]) - ax, uy = Double(rest[2 * b + 1]) - ay, vx = Double(rest[2 * c]) - ax, vy = Double(rest[2 * c + 1]) - ay
        let det = ux * vy - uy * vx
        if !(abs(det) > 1e-9) { continue }
        let db = wb - wa, dc = wc - wa, gx = (db * vy - dc * uy) / det, gy = (dc * ux - db * vx) / det
        g = max(g, (gx * gx + gy * gy).squareRoot())
    }
    return g
}
@inline(__always) func foldCap(_ slope: Double) -> Double { slope > 0 ? PartK.foldShare / slope : .infinity }

func pullSlopes(_ rest: [Float], _ tri: [UInt32], _ w: [Double], _ out: inout [Double]) {
    var t = 0
    while t + 2 < tri.count {
        let a = Int(tri[t]), b = Int(tri[t + 1]), c = Int(tri[t + 2]); t += 3
        let wa = w[a], wb = w[b], wc = w[c]
        if wa == wb && wb == wc { continue }
        let ax = Double(rest[2 * a]), ay = Double(rest[2 * a + 1])
        let ux = Double(rest[2 * b]) - ax, uy = Double(rest[2 * b + 1]) - ay, vx = Double(rest[2 * c]) - ax, vy = Double(rest[2 * c + 1]) - ay
        let det = ux * vy - uy * vx
        if !(abs(det) > 1e-9) { continue }
        let db = wb - wa, dc = wc - wa, gx = (db * vy - dc * uy) / det, gy = (dc * ux - db * vx) / det
        for k in 0..<PartK.capWays { let s = -(gx * capCos[k] + gy * capSin[k]); if s > out[k] { out[k] = s } }
    }
}
func capAlong(_ R: SoftRun, _ dx: Double, _ dy: Double) -> Double {
    guard let caps = R.caps, dx * dx + dy * dy > 1e-12 else { return R.cap }
    let ang = atan2(dy, dx) / (2 * Double.pi)
    let a = ((ang.truncatingRemainder(dividingBy: 1)) + 1).truncatingRemainder(dividingBy: 1) * Double(PartK.capWays)
    let i0 = Int(a) % PartK.capWays, i1 = (i0 + 1) % PartK.capWays
    return max(R.cap, min(caps[i0], caps[i1]))
}
func dentNormOf(_ rest: [Float], _ tri: [UInt32], _ env: [Double], _ at: (Double, Double), _ rp: Double) -> Double {
    let n = rest.count / 2, r2 = rp * rp
    var dx = [Double](repeating: 0, count: n), dy = dx
    for i in 0..<n where env[i] > 0 {
        let qx = Double(rest[2 * i]) - at.0, qy = Double(rest[2 * i + 1]) - at.1, g = env[i] * exp(-(qx * qx + qy * qy) / r2)
        dx[i] = -g * qx; dy[i] = -g * qy
    }
    var most = 0.0, t = 0
    while t + 2 < tri.count {
        let a = Int(tri[t]), b = Int(tri[t + 1]), c = Int(tri[t + 2]); t += 3
        if env[a] == 0 && env[b] == 0 && env[c] == 0 { continue }
        let ax = Double(rest[2 * a]), ay = Double(rest[2 * a + 1])
        let ux = Double(rest[2 * b]) - ax, uy = Double(rest[2 * b + 1]) - ay, vx = Double(rest[2 * c]) - ax, vy = Double(rest[2 * c + 1]) - ay
        let det = ux * vy - uy * vx
        if !(abs(det) > 1e-9) { continue }
        func gx(_ f: [Double]) -> Double { ((f[b] - f[a]) * vy - (f[c] - f[a]) * uy) / det }
        func gy(_ f: [Double]) -> Double { ((f[c] - f[a]) * ux - (f[b] - f[a]) * vx) / det }
        let m00 = gx(dx), m01 = gy(dx), m10 = gx(dy), m11 = gy(dy)
        let T = m00 * m00 + m01 * m01 + m10 * m10 + m11 * m11, D = m00 * m11 - m01 * m10
        most = max(most, ((T + max(0, T * T - 4 * D * D).squareRoot()) / 2).squareRoot())
    }
    return most
}

// MARK: - The touch reaction

private let shyLabels: Set<String> = ["shy", "\u{5bb3}\u{7f9e}", "\u{7167}\u{308c}"]
private func isShyLabel(_ v: String?) -> Bool { v.map { shyLabels.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) } ?? false }

/// the expression a touch reaction shows: the one with id `name`; for "shy", one labelled as the standard shy one
public func reactionExpression(_ E: [ExpressionDef], _ name: String) -> String? {
    if E.contains(where: { $0.id == name }) { return name }
    if name != "shy" { return nil }
    return E.first { isShyLabel($0.label) || ($0.labels ?? [:]).values.contains(where: isShyLabel) }?.id
}

/// what a cheek held shows (Puppet.touchReaction)
public struct TouchReaction: Sendable, Equatable {
    public var expression: String
    public var weight: Double
    public var tap: Double
    public var expressions: [String]?
    public var poke: (String, Int?)?
    public var many: (String, Int?)?
    public var hold: (String, Double?)?
    public var gap: Double?
    public init(expression: String = "shy", weight: Double = 1, tap: Double = 1.2, expressions: [String]? = nil,
                poke: (String, Int?)? = nil, many: (String, Int?)? = nil, hold: (String, Double?)? = nil, gap: Double? = nil) {
        self.expression = expression; self.weight = weight; self.tap = tap; self.expressions = expressions
        self.poke = poke; self.many = many; self.hold = hold; self.gap = gap
    }
    public static func == (a: TouchReaction, b: TouchReaction) -> Bool {
        a.expression == b.expression && a.weight == b.weight && a.tap == b.tap && a.expressions == b.expressions && a.gap == b.gap
            && a.poke?.0 == b.poke?.0 && a.poke?.1 == b.poke?.1 && a.many?.0 == b.many?.0 && a.many?.1 == b.many?.1
            && a.hold?.0 == b.hold?.0 && a.hold?.1 == b.hold?.1
    }
}

struct ReactionIds {
    var tap: String?
    var pool: [String]
    var poke: (id: String, from: Int)?
    var many: (id: String, from: Int)?
    var hold: (id: String, after: Double)?
    var gap: Double
}
func reactionIds(_ E: [ExpressionDef], _ r: TouchReaction?) -> ReactionIds? {
    guard let r else { return nil }
    func has(_ v: String) -> Bool { !v.isEmpty && E.contains { $0.id == v } }
    func count(_ v: Int?, _ d: Int) -> Int { if let v, v >= 1 { return v }; return d }
    var seen = Set<String>()
    let pool = (r.expressions ?? []).prefix(PartK.reactPoolMax).compactMap { $0.isEmpty ? nil : reactionExpression(E, $0) }.filter { seen.insert($0).inserted }
    return ReactionIds(tap: r.expression.isEmpty ? nil : reactionExpression(E, r.expression), pool: pool,
                       poke: r.poke.flatMap { has($0.0) ? ($0.0, count($0.1, PartK.reactPokeFrom)) : nil },
                       many: r.many.flatMap { has($0.0) ? ($0.0, count($0.1, PartK.reactManyFrom)) : nil },
                       hold: r.hold.flatMap { has($0.0) ? ($0.0, ($0.1.map { $0.isFinite && $0 > 0 ? $0 : nil } ?? nil) ?? PartK.reactHoldAfter) : nil },
                       gap: r.gap.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? PartK.reactGap)
}
func reactionOn(_ time: Double, _ t: TouchTimes, _ held: Bool, _ weight: Double?, _ tap: Double, _ other: Bool) -> Double {
    guard let wv = weight else { return 0 }
    let w = wv.isFinite ? min(1, max(0, wv)) : 0
    return !other && (held || (t.up >= t.down && !t.cancel && time - t.up < (tap.isFinite ? tap : 0))) ? w : 0
}
func reactionGoesOn(_ t: TouchTimes, _ time: Double, _ gap: Double) -> Bool { !t.cancel && t.up >= t.down && time - t.up <= gap }
func reactionRun(_ n: Int, _ t: TouchTimes, _ time: Double, _ gap: Double) -> Int { reactionGoesOn(t, time, gap) ? n + 1 : 1 }
func reactionPick(_ ids: ReactionIds, _ n: Int, _ t: TouchTimes, _ held: Bool, _ time: Double, _ drawn: String? = nil) -> String? {
    if let h = ids.hold, !t.cancel, (held ? time - t.down : t.up - t.down) >= h.after { return h.id }
    if let m = ids.many, n >= m.from { return m.id }
    if let p = ids.poke, n >= p.from { return p.id }
    return drawn ?? ids.tap
}
func reactionDraw(_ pool: [String], _ last: String?, _ random: () -> Double) -> String {
    let from = pool.count > 1 && last != nil && pool.contains(last!) ? pool.filter { $0 != last } : pool
    return from[min(from.count - 1, Int((random() * Double(from.count)).rounded(.down)))]
}
struct ReactFace: Equatable { var id: String; var shown: Double; var going: Bool }
func stepReactions(_ faces: [ReactFace], _ id: String?, _ on: Double, _ dt: Double) -> [ReactFace] {
    if !(dt > 0) { return faces }
    let pick = id != nil && on > 0 ? id : nil
    var list = faces
    if let pick, list.last?.id != pick {
        let k = list.firstIndex { $0.id == pick }
        let shown = k.map { list[$0].shown } ?? 0
        if let k { list.remove(at: k) }
        list.append(ReactFace(id: pick, shown: shown, going: false))
    }
    let topIndex = pick != nil ? list.count - 1 : -1
    let top = topIndex >= 0 ? list[topIndex] : nil
    let now = top.map { on > $0.shown ? min(on, $0.shown + dt / PartK.reactIn) : max(on, $0.shown - dt / PartK.reactOut) } ?? 0
    let full = top == nil || now >= on
    var out: [ReactFace] = []
    for (i, f) in list.enumerated() {
        if i == topIndex { out.append(ReactFace(id: f.id, shown: now, going: false)); continue }
        let going = f.going || full
        let shown = going ? max(0, f.shown - dt / PartK.reactOut) : f.shown
        if shown > 0 { out.append(ReactFace(id: f.id, shown: shown, going: going)) }
    }
    return out
}

private func substeps(_ w: Double, _ z: Double, _ dt: Double) -> Int {
    let a = w * w * dt * dt, b = 2 * z * w * dt
    var n = 1
    while a / Double(n * n) + (2 * b) / Double(n) > 1 && n < 32 { n += 1 }
    return n
}

/// a model's soft parts in motion: each part's spring, stepped with the physics, and the twitches they share
final class SoftRig {
    let runs: [SoftRun]
    let turns: [SoftRun]
    let shifts: [SoftRun]
    let hasCheeks: Bool
    let twitches: Twitches
    var touchT = TouchTimes()

    init(_ parts: [Part], headCx: Double, now: Double, random: @escaping () -> Double, fields: [SoftField]? = nil, midX: Double? = nil) {
        twitches = Twitches(random, now)
        let mid = midX ?? headCx
        runs = parts.enumerated().map { i, def in
            let R = SoftRun(def, fields?[i] ?? fieldOf(def))
            switch def {
            case .ear(let e):
                let r = e.spine[0], t = e.spine[e.spine.count - 1]
                let reach = hypot(t.0 - r.0, t.1 - r.1) == 0 ? 1 : hypot(t.0 - r.0, t.1 - r.1)
                R.root = r; R.ax = ((t.0 - r.0) / reach, (t.1 - r.1) / reach); R.reach = reach
                let o = -R.ax.1 * (t.0 - headCx)
                R.out = o > 0 ? 1 : o < 0 ? -1 : 1
                R.unit = pulseUnit(e.hz, e.damp)
            case .cheek(let c):
                R.anchor = c.center; R.lobes = 1
                let s = mid - c.center.0
                R.dir = (s > 0 ? 1 : s < 0 ? -1 : 0, 0)
                R.pressAt = c.center
            case .mass(let m):
                R.lobes = m.lobes.count
                R.anchor = (m.lobes.reduce(0) { $0 + $1.center.0 } / Double(R.lobes), m.lobes.reduce(0) { $0 + $1.center.1 } / Double(R.lobes))
                R.pressAt = R.anchor
            }
            return R
        }
        turns = runs.filter { $0.isEar }
        shifts = runs.filter { !$0.isEar }
        hasCheeks = shifts.contains { $0.cheek != nil }
    }

    func frame(_ time: Double, _ gain: Double) { if !turns.isEmpty { twitches.frame(turns, time, gain) } }

    private func follow(_ R: SoftRun, _ wx: Double, _ wy: Double, _ dt: Double) {
        let inv = 1 / max(dt, 1e-4)
        if !R.started { R.p = (wx, wy); R.v = (0, 0); R.a = (0, 0); R.started = true }
        let ks = min(1, dt * 25)
        let vx = R.v.0 + ((wx - R.p.0) * inv - R.v.0) * ks, vy = R.v.1 + ((wy - R.p.1) * inv - R.v.1) * ks
        R.a.0 += ((vx - R.v.0) * inv - R.a.0) * ks; R.a.1 += ((vy - R.v.1) * inv - R.a.1) * ks
        R.p = (wx, wy); R.v = (vx, vy)
    }

    func step(_ R: SoftRun, _ k: SoftInput) {
        if !(k.gain > 0) { rest(R); return }
        if !k.root.0.isFinite || !k.root.1.isFinite { rest(R); return }
        let D = R.ear!, dt = k.dt
        if !(dt > 0) { return }
        follow(R, k.root.0, k.root.1, dt)
        let w = 2 * Double.pi * D.hz, z = D.damp
        let rst = -min(1, D.hang * k.gain) * k.roll
        let f0 = earInertia(R, k), f1 = twitches.force(R, k)
        let n = substeps(w, z, dt), h = dt / Double(n)
        for _ in 0..<n {
            let alpha = -w * w * (R.theta - rst) - 2 * z * w * R.omega + f0 + f1
            R.omega += alpha * h; R.theta += R.omega * h
        }
        let m = (D.maxAngle * Double.pi) / 180
        if R.theta > m + rst { R.theta = m + rst; R.omega = min(0, R.omega) }
        if R.theta < -m + rst { R.theta = -m + rst; R.omega = max(0, R.omega) }
        if !R.theta.isFinite || !R.omega.isFinite || !(R.a.0 + R.a.1 + R.v.0 + R.v.1).isFinite { rest(R) }
        else if abs(rst) < PartK.restAngle && abs(R.theta) < PartK.restAngle && abs(R.omega) < PartK.restSpeed && R.pulses.isEmpty { R.theta = 0; R.omega = 0 }
    }

    func stepShift(_ R: SoftRun, _ k: SoftInput) {
        if !(k.gain > 0) { restShift(R); return }
        let dt = k.dt, (wx, wy) = k.root
        if !(dt > 0) || !wx.isFinite || !wy.isFinite { return }
        if let D = R.cheek {
            if R.hold.on && k.time - R.hold.last > PartK.holdLost { touchUp(k.time, cancel: true) }
            let h = R.hold, held = h.on || (k.time - h.t0 < PartK.minPress && h.up >= h.t0 && !h.cancel), pressT: Double = held && !h.moved ? 1 : 0
            if !held && R.x.allSatisfy({ $0 == 0 }) && R.u.allSatisfy({ $0 == 0 }) && R.press == 0 && R.pv == 0 { show(R, k.gain); return }
            let cap = h.on && h.moved ? capAlong(R, h.drag.0, h.drag.1) : R.cap
            let reach = min(k.gain * D.reach, cap), n = R.dir
            let (dx, dy) = h.on && h.moved ? dragCap(h.drag.0, h.drag.1, n, reach, D.inward) : (0, 0)
            let sq = pressT * D.squish * min(k.gain * D.reach, R.cap)
            let tx = dx + sq * n.0, ty = dy + sq * n.1
            spring(R, 0, 2 * Double.pi * (held ? PartK.holdHz : D.hz), held ? PartK.holdDamp : D.damp, 0, 0, tx, ty, dt)
            let wp = 2 * Double.pi * (pressT > 0 ? PartK.pressInHz : D.hz * 1.3), zp = pressT > 0 ? PartK.pressInDamp : D.damp
            let m = substeps(wp, zp, dt), hp = dt / Double(m)
            for _ in 0..<m { R.pv += (-wp * wp * (R.press - pressT) - 2 * zp * wp * R.pv) * hp; R.press += R.pv * hp }
            if !held && R.x.allSatisfy({ abs($0) < PartK.restPx }) && R.u.allSatisfy({ abs($0) < PartK.restPxSpeed }) && abs(R.press) < 1e-5 && abs(R.pv) < 1e-4 {
                R.x = [0, 0, 0, 0]; R.u = [0, 0, 0, 0]; R.press = 0; R.pv = 0
            }
        } else if let D = R.mass {
            let mouth = k.mouth.map { $0.isFinite ? min(1, max(0, $0)) : 0 } ?? 0
            if !R.started { R.mouth = mouth }
            follow(R, wx, wy, dt)
            let g = k.gain, w = 2 * Double.pi * D.hz, w2 = w * w, lm = 0.5 * D.max, inv = 1 / max(dt, 1e-4)
            let dm = max(0, mouth - R.mouth) * inv; R.mouth = mouth
            let fx = g * (-D.drive * D.side * R.a.0 - w2 * softLimit(D.lag * R.v.0, lm))
            let fy = g * (-D.drive * R.a.1 - w2 * softLimit(D.lag * R.v.1, lm) + D.talk * dm)
            let by = -g * D.breath * (k.breath.map { $0.isFinite ? $0 : 0 } ?? 0)
            spring(R, 0, w, D.damp, fx, fy, 0, by, dt)
            if R.lobes > 1 { spring(R, 1, w * D.pairHz, D.damp, fx, fy, 0, by, dt) }
            if by == 0 && R.x.allSatisfy({ abs($0) < PartK.restPx }) && R.u.allSatisfy({ abs($0) < PartK.restPxSpeed }) { R.x = [0, 0, 0, 0]; R.u = [0, 0, 0, 0] }
        }
        if !R.x.allSatisfy({ $0.isFinite }) || !R.u.allSatisfy({ $0.isFinite }) || !(R.a.0 + R.a.1 + R.v.0 + R.v.1 + R.press + R.pv).isFinite { restShift(R); return }
        show(R, k.gain)
    }

    private func spring(_ R: SoftRun, _ j: Int, _ w: Double, _ z: Double, _ fx: Double, _ fy: Double, _ tx: Double, _ ty: Double, _ dt: Double) {
        let n = substeps(w, z, dt), h = dt / Double(n), i = 2 * j, w2 = w * w, c = 2 * z * w
        for _ in 0..<n {
            R.u[i] += (-w2 * (R.x[i] - tx) - c * R.u[i] + fx) * h
            R.u[i + 1] += (-w2 * (R.x[i + 1] - ty) - c * R.u[i + 1] + fy) * h
            R.x[i] += R.u[i] * h; R.x[i + 1] += R.u[i + 1] * h
        }
    }

    func show(_ R: SoftRun, _ cheekGain: Double = 1) {
        let X = R.x
        if let D = R.mass {
            R.shown[0] = softLimit(X[0], D.max); R.shown[1] = softLimit(X[1], D.max)
            if R.lobes > 1 { R.shown[2] = softLimit(D.pairGain * X[2], D.max); R.shown[3] = softLimit(D.pairGain * X[3], D.max) }
        } else if let C = R.cheek {
            let cap = capAlong(R, X[0], X[1])
            let L = (X[0] * X[0] + X[1] * X[1]).squareRoot(), k = L > cap ? cap / L : 1
            R.shown[0] = X[0] * k; R.shown[1] = X[1] * k; R.shown[3] = 0
            let room = max(0, PartK.bendMax - (cap < .infinity ? (PartK.foldShare * L * k) / cap : 0)) / max(1e-6, R.dentNorm), most = min(PartK.dentMax, room)
            R.shown[2] = R.press == 0 ? 0 : max(-most, min(most, R.press * C.press * cheekGain))
        }
    }

    func settle() { twitches.settle() }
    var still: Bool { turns.allSatisfy { $0.theta == 0 } && shifts.allSatisfy { $0.shown.allSatisfy { $0 == 0 } } }
    var held: SoftRun? { shifts.first { $0.hold.on } }

    func touchDown(_ R: SoftRun, at: (Double, Double), rest: (Double, Double), time: Double) {
        if held != nil { touchUp(time, cancel: true) }
        R.hold = Hold(on: true, at: at, drag: (0, 0), moved: false, t0: time, up: -.infinity, cancel: false, last: time)
        R.pressAt = rest; R.dentNorm = 1
        touchT = TouchTimes(down: time, up: -.infinity, cancel: false)
    }
    func touchMove(_ dx: Double, _ dy: Double, time: Double? = nil) {
        guard let R = held, dx.isFinite, dy.isFinite else { return }
        R.hold.drag = (dx, dy); R.hold.last = time ?? R.hold.last
        if !R.hold.moved && hypot(dx, dy) > PartK.dragSlop { R.hold.moved = true }
    }
    func touchUp(_ time: Double, cancel: Bool = false) {
        guard let R = held else { return }
        R.hold.on = false; R.hold.up = time; R.hold.cancel = cancel
        touchT.up = time; touchT.cancel = cancel
    }
    private func rest(_ R: SoftRun) { R.theta = 0; R.omega = 0; R.started = false; R.pulses = [] }
    private func restShift(_ R: SoftRun) {
        R.x = [0, 0, 0, 0]; R.u = [0, 0, 0, 0]; R.shown = [0, 0, 0, 0]; R.started = false; R.mouth = 0; R.press = 0; R.pv = 0
        if R.hold.on { touchT.up = -.infinity; touchT.cancel = true }
        R.hold = freeHold()
    }
    func reset() {
        for R in turns { rest(R) }
        for R in shifts { restShift(R) }
        twitches.pending = []; touchT = TouchTimes()
    }
    func carry(_ b: SoftRig, now: Double? = nil, cheekGain: Double = 1) {
        var old: [String: SoftRun] = [:]
        for R in b.runs { old[R.part.id] = R }
        for R in runs {
            guard let o = old[R.part.id], o.part.kind == R.part.kind else { continue }
            if R.isEar {
                R.theta = o.theta; R.omega = o.omega; R.pulses = o.pulses
                if o.root == R.root { R.p = o.p; R.v = o.v; R.a = o.a; R.started = o.started }
            } else if R.lobes == o.lobes {
                R.x = o.x; R.u = o.u; R.mouth = o.mouth; R.press = o.press; R.pv = o.pv; R.pressAt = o.pressAt; R.dentNorm = o.dentNorm
                show(R, cheekGain)
                if o.anchor == R.anchor { R.p = o.p; R.v = o.v; R.a = o.a; R.started = o.started }
            }
        }
        twitches.next = b.twitches.next
        touchT = b.held != nil ? TouchTimes(down: b.touchT.down, up: now ?? b.touchT.down, cancel: false) : b.touchT
        var byId: [String: SoftRun] = [:]
        for R in turns { byId[R.part.id] = R }
        twitches.pending = b.twitches.pending.compactMap { q in byId[q.R.part.id].flatMap { q.t != .infinity ? (q.t, $0, q.deg) : nil } }
    }
}

// MARK: - The vertices

/// what a vertex at rest at (x, y), of weight w in R's field, keeps for moveVertices: 3 numbers (ear), 4 (cheek), 6 (mass)
func vertexData(_ R: SoftRun, _ x: Double, _ y: Double, _ w: Double, _ out: inout [Float]) {
    switch R.part {
    case .ear: out += [Float(w), Float(x - R.root.0), Float(y - R.root.1)]
    case .cheek(let D): out += [Float(w), Float(cheekEnv(D, x, y)), Float(x), Float(y)]
    case .mass(let D):
        let (a, ua, va) = lobeAt(D.lobes[0], D.band, x, y)
        var b = 0.0, ub = 0.0, vb = 0.0
        if D.lobes.count > 1 { (b, ub, vb) = lobeAt(D.lobes[1], D.band, x, y) }
        let n = a + b
        if !(n > 1e-6) { out += [0, 0, 1, 1, 0, 0]; return }
        func sw(_ v: Double) -> Double { 1 + D.swing * clampD(v, -1, 1.5) }
        out += [Float((a / n) * w), Float((b / n) * w), Float(sw(va)), Float(sw(vb)), Float(clampD(ua, -1.5, 1.5)), Float(clampD(ub, -1.5, 1.5))]
    }
}

/// move a layer's vertices in R's field by R's motion this frame, added to `out` (and `outB`); rc, rs the head's roll
func moveVertices(_ R: SoftRun, _ idx: [Int32], _ d: [Float], _ out: inout [Float], _ outB: inout [Float]?, _ rc: Double, _ rs: Double) {
    switch R.part {
    case .ear:
        if R.theta == 0 { return }
        for k in 0..<idx.count {
            let a = R.theta * Double(d[3 * k])
            if a == 0 { continue }
            let v = Int(idx[k]), c = cos(a) - 1, s = sin(a), qx = Double(d[3 * k + 1]), qy = Double(d[3 * k + 2])
            let dx = c * qx - s * qy, dy = s * qx + c * qy
            let ox = Float(dx * rc - dy * rs), oy = Float(dx * rs + dy * rc)
            out[2 * v] += ox; out[2 * v + 1] += oy
            if outB != nil { outB![2 * v] += ox; outB![2 * v + 1] += oy }
        }
    case .cheek(let D):
        let S = R.shown
        if S[0] == 0 && S[1] == 0 && S[2] == 0 && S[3] == 0 { return }
        let dent = S[2], rp = PartK.dentR * min(D.radius.0, D.radius.1), px = R.pressAt.0, py = R.pressAt.1
        for k in 0..<idx.count {
            let j = 4 * k, w = Double(d[j])
            var ux = S[0] * w, uy = S[1] * w
            if dent != 0 {
                let qx = Double(d[j + 2]) - px, qy = Double(d[j + 3]) - py, g = exp(-(qx * qx + qy * qy) / (rp * rp)) * Double(d[j + 1]) * dent
                ux -= g * qx; uy -= g * qy
            }
            if ux == 0 && uy == 0 { continue }
            let v = Int(idx[k]), ox = Float(ux * rc - uy * rs), oy = Float(ux * rs + uy * rc)
            out[2 * v] += ox; out[2 * v + 1] += oy
            if outB != nil { outB![2 * v] += ox; outB![2 * v + 1] += oy }
        }
    case .mass(let D):
        let S = R.shown
        if S[0] == 0 && S[1] == 0 && S[2] == 0 && S[3] == 0 { return }
        let X = S[0], Y = S[1], two = R.lobes > 1, X2 = two ? S[2] : X, Y2 = two ? S[3] : Y, sq = D.squash
        for k in 0..<idx.count {
            let j = 6 * k, ka = Double(d[j]), kb = Double(d[j + 1]), pa = Double(d[j + 2]), pb = Double(d[j + 3])
            let ox = ka * (X * pa - sq * Y * Double(d[j + 4])) + kb * (X2 * pb - sq * Y2 * Double(d[j + 5])), oy = ka * Y * pa + kb * Y2 * pb
            let v = Int(idx[k])
            out[2 * v] += Float(ox); out[2 * v + 1] += Float(oy)
            if outB != nil { outB![2 * v] += Float(ox); outB![2 * v + 1] += Float(oy) }
        }
    }
}
