// The long hair's swing below the shoulders (runtime/sway.ts), and what it is read from at load: where the body covers
// the picture, which hair hangs from the head.
import Foundation

public enum SwayK {
    public static let top = 0.5, curve = 1.3, freq = 1.1, damp = 0.2, drive = 1.0, limit = 0.35, body = 0.75, bodyBlur = 0.25, bridge = 0.12
}
struct SwayState { var x = 0.0, vx = 0.0, px = 0.0, pvx = 0.0, ax = 0.0, started = false }
/// a coverage map of the canvas: cells `g` model px wide, w x h of them, values 0-1
struct CoverField { var g: Double; var w: Int; var h: Int; var a: [Float] }
/// lattice cells of the hair that hangs from the head, w x h from lattice cell (ox, oy), 1 = hangs
struct Hang { var ox: Int, oy: Int, w: Int, h: Int; var r: [UInt8] }

/// one step of the swing: the pivot's x this step, the strength (0 holds it at 0), the face width (its limit)
func stepSway(_ sw: inout SwayState, _ px: Double, _ dt: Double, _ strength: Double, _ fw: Double) {
    if !px.isFinite || !dt.isFinite || !strength.isFinite || !fw.isFinite { return }
    if ![sw.x, sw.vx, sw.px, sw.pvx, sw.ax].allSatisfy({ $0.isFinite }) { sw = SwayState() }
    let inv = 1 / max(dt, 1e-4), ks = min(1, dt * 25)
    if !sw.started { sw.px = px; sw.pvx = 0; sw.ax = 0; sw.started = true }
    let vx = sw.pvx + ((px - sw.px) * inv - sw.pvx) * ks
    sw.ax += ((vx - sw.pvx) * inv - sw.ax) * ks
    sw.px = px; sw.pvx = vx
    if strength == 0 && abs(sw.x) < 1e-3 && abs(sw.vx) < 1e-2 { sw.x = 0; sw.vx = 0; return }
    let w = 2 * Double.pi * SwayK.freq, a = -w * w * sw.x - 2 * SwayK.damp * w * sw.vx - SwayK.drive * strength * sw.ax
    sw.vx += a * dt; sw.x += sw.vx * dt
    let lim = SwayK.limit * fw * max(1, strength)
    if abs(sw.x) > lim { sw.x = (sw.x > 0 ? 1 : -1) * lim; sw.vx = 0 }
}

/// how much of the swing a hair vertex at height y takes: none at `top` and above, all of it `len` below; none in the
/// bangs (f); less over the body (cover)
@inline(__always) func swayWeight(_ y: Double, _ top: Double, _ len: Double, _ f: Double, _ cover: Double) -> Double {
    (1 - f) * pow(smooth(0, 1, (y - top) / max(1, len)), SwayK.curve) * (1 - SwayK.body * cover)
}

/// which of the hair layers' lattice cells hang from the head: flood-filled from those above the neck across small gaps
func hangingCells(_ cells: [UInt8], _ w: Int, _ h: Int, _ seed: Int, _ bridge: Double) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: w * h), stack: [Int] = []
    let b = max(0, Int(bridge.rounded(.down)))
    let a = widen(cells, w, h, b, 1, w), d = widen(a, h, w, b, w, 1)
    let n0 = min(h, max(0, seed)) * w
    for i in 0..<max(0, n0) where cells[i] != 0 { out[i] = 1; stack.append(i) }
    while let i = stack.popLast() {
        let x = i % w, y = (i - x) / w
        for j in [x > 0 ? i - 1 : -1, x < w - 1 ? i + 1 : -1, y > 0 ? i - w : -1, y < h - 1 ? i + w : -1] where j >= 0 && d[j] != 0 && out[j] == 0 {
            out[j] = 1; stack.append(j)
        }
    }
    return out
}

private func widen(_ src: [UInt8], _ len: Int, _ n: Int, _ b: Int, _ step: Int, _ across: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: src.count)
    for l in 0..<n {
        let o = l * across
        var count = 0
        if len > 0 { for k in 0...min(len - 1, b) { count += Int(src[o + k * step]) } }
        for k in 0..<len {
            if count != 0 { out[o + k * step] = 1 }
            let add = k + b + 1, drop = k - b
            if add < len { count += Int(src[o + add * step]) }
            if drop >= 0 { count -= Int(src[o + drop * step]) }
        }
    }
    return out
}

/// whether the lattice point (gx, gy) borders a cell of the hair that hangs from the head; all of it does without a map
func hangsAt(_ H: Hang?, _ gx: Int, _ gy: Int) -> Bool {
    guard let H else { return true }
    for dy in -1...0 { for dx in -1...0 {
        let x = gx + dx - H.ox, y = gy + dy - H.oy
        if x >= 0 && y >= 0 && x < H.w && y < H.h && H.r[y * H.w + x] != 0 { return true }
    } }
    return false
}

/// a box blur of radius r cells, rows then columns, twice
func blurField(_ a: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
    var cur = a
    for _ in 0..<2 {
        var b = [Float](repeating: 0, count: cur.count), c = [Float](repeating: 0, count: cur.count)
        for y in 0..<h { for x in 0..<w {
            var s: Float = 0, n: Float = 0
            for k in max(0, x - r)...min(w - 1, x + r) { s += cur[y * w + k]; n += 1 }
            b[y * w + x] = s / n
        } }
        for x in 0..<w { for y in 0..<h {
            var s: Float = 0, n: Float = 0
            for k in max(0, y - r)...min(h - 1, y + r) { s += b[k * w + x]; n += 1 }
            c[y * w + x] = s / n
        } }
        cur = c
    }
    return cur
}

/// the field at model point (x, y), bilinear; 0 without one
@inline(__always) func fieldAt(_ F: CoverField?, _ x: Double, _ y: Double) -> Double {
    guard let F else { return 0 }
    let fx = min(Double(F.w - 1), max(0, x / F.g - 0.5)), fy = min(Double(F.h - 1), max(0, y / F.g - 0.5))
    let x0 = Int(fx), y0 = Int(fy), x1 = min(F.w - 1, x0 + 1), y1 = min(F.h - 1, y0 + 1), u = fx - Double(x0), v = fy - Double(y0)
    func at(_ xx: Int, _ yy: Int) -> Double { Double(F.a[yy * F.w + xx]) }
    return (at(x0, y0) * (1 - u) + at(x1, y0) * u) * (1 - v) + (at(x0, y1) * (1 - u) + at(x1, y1) * u) * v
}

/// the body's coverage, coarse (a sixteenth of the face wide) and blurred: from its texture's alpha (area-averaged into
/// the grid, as a canvas drawing it scaled down does)
func bodyCoverOf(_ img: RGBAImage, _ L: LayerDef, _ canvas: (w: Double, h: Double), _ fw: Double) -> CoverField {
    let g = max(4, fw / 16), w = Int(ceil(canvas.w / g)), h = Int(ceil(canvas.h / g))
    var a = [Float](repeating: 0, count: w * h), wsum = [Float](repeating: 0, count: w * h)
    if img.width > 0 && img.height > 0 {
        let kx = L.w / Double(img.width), ky = L.h / Double(img.height)
        for py in 0..<img.height {
            let y = (L.y + (Double(py) + 0.5) * ky) / g
            let gy = Int(y.rounded(.down)); if gy < 0 || gy >= h { continue }
            for px in 0..<img.width {
                let x = (L.x + (Double(px) + 0.5) * kx) / g
                let gx = Int(x.rounded(.down)); if gx < 0 || gx >= w { continue }
                a[gy * w + gx] += Float(img.pixels[4 * (py * img.width + px) + 3]) / 255
                wsum[gy * w + gx] += 1
            }
        }
        // a grid cell takes the share of it the picture covers: the texels summed over the cell's area in texels
        let cellTexels = Float((g / kx) * (g / ky))
        for i in 0..<a.count where wsum[i] > 0 { a[i] = min(1, a[i] / max(cellTexels, wsum[i])) }
    }
    return CoverField(g: g, w: w, h: h, a: blurField(a, w, h, max(1, Int((SwayK.bodyBlur * fw / g).rounded(.toNearestOrAwayFromZero)))))
}

/// the hair layers' cells joined on the lattice, and which hang from the head
func hairHangOf(_ model: ModelDef, _ imgs: [LayerImages?], _ fw: Double) -> Hang? {
    let cell = latticeOf(model)
    let hair = model.layers.enumerated().filter { i, L in L.group.rawValue.hasPrefix("hair") && L.rigid == nil && imgs[i] != nil }
    if hair.isEmpty { return nil }
    let box = hair.map { _, L in [Int((L.x / cell).rounded(.down)), Int((L.y / cell).rounded(.down)), Int(((L.x + L.w) / cell).rounded(.up)), Int(((L.y + L.h) / cell).rounded(.up))] }
    let ox = box.map { $0[0] }.min()!, oy = box.map { $0[1] }.min()!
    let w = box.map { $0[2] }.max()! - ox, h = box.map { $0[3] }.max()! - oy
    var cells = [UInt8](repeating: 0, count: w * h)
    for (k, (i, L)) in hair.enumerated() {
        let b = box[k], cols = b[2] - b[0], rows = b[3] - b[1]
        let im = imgs[i]!
        let occ = alphaGrid([im.main] + im.frames, cols: cols, rows: rows, ox: (L.x - Double(b[0]) * cell) / cell, oy: (L.y - Double(b[1]) * cell) / cell, w: L.w / cell, h: L.h / cell)
        for r in 0..<rows { for c in 0..<cols where occ[r * cols + c] != 0 { cells[(b[1] - oy + r) * w + b[0] - ox + c] = 1 } }
    }
    let face = min(max(0, fw), model.canvas.w)
    let r = hangingCells(cells, w, h, Int((model.anchors.neckY / cell).rounded(.down)) - oy, min(64, max(1, (SwayK.bridge * face / cell).rounded(.toNearestOrAwayFromZero))))
    return Hang(ox: ox, oy: oy, w: w, h: h, r: r)
}
