// Pixel geometry for imported layers (import/geometry.ts): tight alpha boxes, crops, straight-alpha bilinear resizing,
// affine baking, compositing, splitting pairs, lids from lashes, mouth frames. Every picture comes from the import's
// PixelBudget
import Foundation

/// JavaScript's Math.round into a byte (as a Uint8ClampedArray stores it)
@inline(__always) func u8(_ v: Double) -> UInt8 { UInt8(clamping: Int((v + 0.5).rounded(.down))) }

public struct AlphaMetrics { public var bbox: RectPx?; public var cx: Double, cy: Double; public var opaquePixels: Int }

/// the tight non-transparent box (padded) and the alpha-weighted centroid
public func measureAlpha(_ img: ImageRGBA, pad: Int = 2, alphaMin: UInt8 = 8) -> AlphaMetrics {
    let w = img.width, h = img.height
    var x0 = w, y0 = h, x1 = -1, y1 = -1
    var sumW = 0.0, sumX = 0.0, sumY = 0.0, count = 0
    img.data.withUnsafeBufferPointer { d in
        for y in 0..<h {
            var o = y * w * 4 + 3
            for x in 0..<w {
                let a = d[o]
                if a >= alphaMin {
                    if x < x0 { x0 = x }; if x > x1 { x1 = x }; if y < y0 { y0 = y }; if y > y1 { y1 = y }
                    let af = Double(a); sumW += af; sumX += Double(x) * af; sumY += Double(y) * af; count += 1
                }
                o += 4
            }
        }
    }
    if x1 < x0 || y1 < y0 { return AlphaMetrics(bbox: nil, cx: Double(w) / 2, cy: Double(h) / 2, opaquePixels: 0) }
    let px0 = max(0, x0 - pad), py0 = max(0, y0 - pad), px1 = min(w, x1 + 1 + pad), py1 = min(h, y1 + 1 + pad)
    return AlphaMetrics(bbox: RectPx(x: Double(px0), y: Double(py0), w: Double(px1 - px0), h: Double(py1 - py0)),
                        cx: sumW > 0 ? sumX / sumW : Double(x0 + x1) / 2, cy: sumW > 0 ? sumY / sumW : Double(y0 + y1) / 2, opaquePixels: count)
}

@inline(__always) private func jsRound(_ v: Double) -> Int { Int((v + 0.5).rounded(.down)) }

/// a sub-rectangle (what lies outside the picture transparent)
public func cropImage(_ img: ImageRGBA, _ r: RectPx, _ px: PixelBudget) throws -> ImageRGBA {
    let rx = jsRound(r.x), ry = jsRound(r.y), rw = max(1, jsRound(r.w)), rh = max(1, jsRound(r.h))
    var out = try px.rgba(.make, rw, rh)
    let sx0 = max(0, rx), sy0 = max(0, ry), sx1 = min(img.width, rx + rw), sy1 = min(img.height, ry + rh)
    if sx1 <= sx0 || sy1 <= sy0 { return out }
    let copy = (sx1 - sx0) * 4
    img.data.withUnsafeBufferPointer { s in
        out.data.withUnsafeMutableBufferPointer { d in
            for y in sy0..<sy1 {
                let so = (y * img.width + sx0) * 4, dof = ((y - ry) * rw + (sx0 - rx)) * 4
                (d.baseAddress! + dof).update(from: s.baseAddress! + so, count: copy)
            }
        }
    }
    return out
}

/// one bilinear tap with premultiplied weights (no dark fringes on soft edges) into d[o...o+3]
@inline(__always) private func bilinear(_ s: UnsafeBufferPointer<UInt8>, _ sw: Int, _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ wx: Double, _ wy: Double,
                                        _ d: UnsafeMutableBufferPointer<UInt8>, _ o: Int) {
    let i00 = (y0 * sw + x0) * 4, i10 = (y0 * sw + x1) * 4, i01 = (y1 * sw + x0) * 4, i11 = (y1 * sw + x1) * 4
    let w00 = (1 - wx) * (1 - wy), w10 = wx * (1 - wy), w01 = (1 - wx) * wy, w11 = wx * wy
    let a00 = Double(s[i00 + 3]), a10 = Double(s[i10 + 3]), a01 = Double(s[i01 + 3]), a11 = Double(s[i11 + 3])
    let a = a00 * w00 + a10 * w10 + a01 * w01 + a11 * w11
    if a > 0.5 {
        let inv = 1 / a
        for c in 0..<3 {
            d[o + c] = u8((Double(s[i00 + c]) * a00 * w00 + Double(s[i10 + c]) * a10 * w10 + Double(s[i01 + c]) * a01 * w01 + Double(s[i11 + c]) * a11 * w11) * inv)
        }
        d[o + 3] = u8(a)
    }
}

/// straight-alpha bilinear resize (premultiplied weights)
public func resizeImage(_ img: ImageRGBA, _ dstW: Double, _ dstH: Double, _ px: PixelBudget) throws -> ImageRGBA {
    let w = max(1, jsRound(dstW)), h = max(1, jsRound(dstH))
    if img.width == w && img.height == h { return img }
    var out = try px.rgba(.make, w, h)
    let sw = img.width, sh = img.height, sxs = Double(sw) / Double(w), sys = Double(sh) / Double(h)
    img.data.withUnsafeBufferPointer { s in
        out.data.withUnsafeMutableBufferPointer { d in
            for dy in 0..<h {
                let fy = (Double(dy) + 0.5) * sys - 0.5
                let y0 = max(0, min(sh - 1, Int(fy.rounded(.down)))), y1 = min(sh - 1, y0 + 1), wy = max(0, min(1, fy - Double(y0)))
                for dx in 0..<w {
                    let fx = (Double(dx) + 0.5) * sxs - 0.5
                    let x0 = max(0, min(sw - 1, Int(fx.rounded(.down)))), x1 = min(sw - 1, x0 + 1), wx = max(0, min(1, fx - Double(x0)))
                    bilinear(s, sw, x0, y0, x1, y1, wx, wy, d, (dy * w + dx) * 4)
                }
            }
        }
    }
    return out
}

/// an affine placement (canvas = pos + rot(r) * s * (src - anchor)) baked onto the canvas, tight-cropped
public func bakeAffinePlacement(_ img: ImageRGBA, _ af: AffinePlacement, _ cw: Double, _ ch: Double, _ px: PixelBudget) throws -> (image: ImageRGBA, rect: RectPx)? {
    let c = cos(af.rotation), s = sin(af.rotation), sc = af.scale
    if !(sc > 1e-4) { return nil }
    var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
    for (cx, cy) in [(0.0, 0.0), (Double(img.width), 0), (Double(img.width), Double(img.height)), (0, Double(img.height))] {
        let dx = (cx - af.anchor.x) * sc, dy = (cy - af.anchor.y) * sc
        let X = af.position.x + dx * c - dy * s, Y = af.position.y + dx * s + dy * c
        x0 = min(x0, X); x1 = max(x1, X); y0 = min(y0, Y); y1 = max(y1, Y)
    }
    let ix0 = max(0, Int(x0.rounded(.down))), iy0 = max(0, Int(y0.rounded(.down)))
    let ix1 = min(Int(cw), Int(x1.rounded(.up))), iy1 = min(Int(ch), Int(y1.rounded(.up)))
    let rw = ix1 - ix0, rh = iy1 - iy0
    if rw <= 0 || rh <= 0 { return nil }
    var out = try px.rgba(.make, rw, rh)
    let inv = 1 / sc, sw = img.width, sh = img.height
    img.data.withUnsafeBufferPointer { src in
        out.data.withUnsafeMutableBufferPointer { d in
            for dy in 0..<rh {
                let py = Double(iy0 + dy) + 0.5 - af.position.y
                for dx in 0..<rw {
                    let pxx = Double(ix0 + dx) + 0.5 - af.position.x
                    let sx = af.anchor.x + (pxx * c + py * s) * inv - 0.5, sy = af.anchor.y + (-pxx * s + py * c) * inv - 0.5
                    if sx < -0.5 || sy < -0.5 || sx >= Double(sw) - 0.5 || sy >= Double(sh) - 0.5 { continue }
                    let xA = max(0, min(sw - 1, Int(sx.rounded(.down)))), yA = max(0, min(sh - 1, Int(sy.rounded(.down))))
                    bilinear(src, sw, xA, yA, min(sw - 1, xA + 1), min(sh - 1, yA + 1), max(0, min(1, sx - Double(xA))), max(0, min(1, sy - Double(yA))), d, (dy * rw + dx) * 4)
                }
            }
        }
    }
    let m = measureAlpha(out, pad: 2)
    guard let bb = m.bbox else { return nil }
    return (try cropImage(out, bb, px), RectPx(x: Double(ix0) + bb.x, y: Double(iy0) + bb.y, w: bb.w, h: bb.h))
}

/// positioned pictures composited back to front over one target rectangle
public func compositeIntoRect(_ items: [(image: ImageRGBA, rect: RectPx, opacity: Double)], _ target: RectPx, _ px: PixelBudget) throws -> ImageRGBA {
    let tw = max(1, jsRound(target.w)), th = max(1, jsRound(target.h)), tx = jsRound(target.x), ty = jsRound(target.y)
    var dst = try px.rgba(.make, tw, th)
    dst.data.withUnsafeMutableBufferPointer { D in
        for item in items where item.opacity > 0 {
            let img = item.image, rx = jsRound(item.rect.x), ry = jsRound(item.rect.y), op = item.opacity
            let x0 = max(tx, rx), y0 = max(ty, ry), x1 = min(tx + tw, rx + img.width), y1 = min(ty + th, ry + img.height)
            if x1 <= x0 || y1 <= y0 { continue }
            img.data.withUnsafeBufferPointer { S in
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let si = ((y - ry) * img.width + (x - rx)) * 4
                        let sa = Double(S[si + 3]) / 255 * op
                        if sa <= 0 { continue }
                        let di = ((y - ty) * tw + (x - tx)) * 4
                        let da = Double(D[di + 3]) / 255, oa = sa + da * (1 - sa)
                        if oa > 1e-5 {
                            let inv = 1 / oa
                            for c in 0..<3 { D[di + c] = u8((Double(S[si + c]) * sa + Double(D[di + c]) * da * (1 - sa)) * inv) }
                            D[di + 3] = u8(oa * 255)
                        }
                    }
                }
            }
        }
    }
    return dst
}

/// a picture split at canvas x into tight-cropped halves
public func splitImageAtX(_ img: ImageRGBA, _ rect: RectPx, _ splitX: Double, _ px: PixelBudget) throws -> (left: (image: ImageRGBA, rect: RectPx)?, right: (image: ImageRGBA, rect: RectPx)?) {
    let local = max(0, min(img.width, jsRound(splitX - rect.x)))
    func half(_ a: Int, _ b: Int) throws -> (image: ImageRGBA, rect: RectPx)? {
        if b <= a { return nil }
        let sub = try cropImage(img, RectPx(x: Double(a), y: 0, w: Double(b - a), h: Double(img.height)), px)
        guard let bb = measureAlpha(sub, pad: 2).bbox else { return nil }
        return (try cropImage(sub, bb, px), RectPx(x: rect.x + Double(a) + bb.x, y: rect.y + bb.y, w: bb.w, h: bb.h))
    }
    return (try half(0, local), try half(local, img.width))
}

public final class NormalizedLayer {
    public var layer: RigIRLayer
    public var image: ImageRGBA
    public var rect: RectPx
    public var cx: Double, cy: Double
    public var opaquePixels: Int
    init(layer: RigIRLayer, image: ImageRGBA, rect: RectPx, cx: Double, cy: Double, opaquePixels: Int) {
        self.layer = layer; self.image = image; self.rect = rect; self.cx = cx; self.cy = cy; self.opaquePixels = opaquePixels
    }
}

private let maxRawBlobTexels = 16 * Limits.texels

/// every layer decoded, cropped, placed and measured into canvas-clamped tight pictures; a high-resolution package is
/// decoded smaller where the codec can, so it fits the budget
public func normalizeLayers(_ ir: RigIR, _ px: PixelBudget, cancelled: () -> Bool = { false }) throws -> (canvas: (Double, Double), layers: [NormalizedLayer], fixes: [String]) {
    var fixes = ir.fixes
    var cw = ir.canvas.0, ch = ir.canvas.1
    var croppedFull = 0
    func checkCanvas() throws {
        if cw > Limits.canvas || ch > Limits.canvas { throw importError(.tooLarge, "LivLiv import: the canvas is \(Int(cw)) × \(Int(ch)), larger than \(Int(Limits.canvas))") }
    }
    try checkCanvas()
    let ordered = ir.layers.enumerated().sorted { $0.element.zIndex != $1.element.zIndex ? $0.element.zIndex < $1.element.zIndex : $0.offset < $1.offset }.map(\.element)
    var workScale = 1.0
    var peeked: [ObjectIdentifier: (width: Int, height: Int)] = [:]
    var rawBlobPixels = 0
    for l in ordered where l.rgba == nil {
        if cancelled() { throw CancellationError() }
        guard let blob = l.blob else { continue }
        let s = try px.peekSize(blob, l.sourcePath ?? l.name)
        peeked[ObjectIdentifier(l)] = s
        rawBlobPixels += s.width * s.height
        if cw <= 0 || ch <= 0 { cw = Double(s.width); ch = Double(s.height); try checkCanvas() }
    }
    let avail = px.remaining(.decode)
    if rawBlobPixels > avail && rawBlobPixels <= maxRawBlobTexels {
        workScale = min(1, (Double(avail) * 0.78 / Double(rawBlobPixels)).squareRoot())
        let ow = cw, oh = ch
        if cw > 0 && ch > 0 { cw = max(1, Double(jsRound(cw * workScale))); ch = max(1, Double(jsRound(ch * workScale))) }
        scaleLandmarks(&ir.landmarks, workScale)
        fixes.append("Scaled high-res layers (\(Int(ow)) × \(Int(oh)) → \(Int(cw)) × \(Int(ch))) to fit browser pixel budget")
    }
    var out: [NormalizedLayer] = []
    for orig in ordered {
        if cancelled() { throw CancellationError() }
        let raw: ImageRGBA
        if let r = orig.rgba {
            raw = workScale < 1 ? try resizeImage(r, max(1, Double(jsRound(Double(r.width) * workScale))), max(1, Double(jsRound(Double(r.height) * workScale))), px) : r
        } else if let blob = orig.blob {
            let sz = peeked[ObjectIdentifier(orig)]
            let target = workScale < 1 && sz != nil ? (max(1, Double(jsRound(Double(sz!.width) * workScale))), max(1, Double(jsRound(Double(sz!.height) * workScale)))) : nil
            raw = try px.decode(blob, orig.sourcePath ?? orig.name, target: target.map { (width: $0.0, height: $0.1) })
        } else { continue }
        if cw <= 0 || ch <= 0 { cw = Double(raw.width); ch = Double(raw.height); try checkCanvas() }
        let layer = workScale < 1 ? scaledLayer(orig, workScale) : orig
        var img = raw
        var cropX = 0.0, cropY = 0.0
        if let crop = layer.crop {
            let norm = crop.unit == .norm
            let x0 = (norm ? crop.x0 * Double(img.width) : crop.x0).rounded(.down), y0 = (norm ? crop.y0 * Double(img.height) : crop.y0).rounded(.down)
            let x1 = (norm ? crop.x1 * Double(img.width) : crop.x1).rounded(.up), y1 = (norm ? crop.y1 * Double(img.height) : crop.y1).rounded(.up)
            img = try cropImage(img, RectPx(x: x0, y: y0, w: max(1, x1 - x0), h: max(1, y1 - y0)), px)
            cropX = x0; cropY = y0
        }
        var finalImg: ImageRGBA, finalRect: RectPx
        if let af = layer.affine {
            guard let baked = try bakeAffinePlacement(img, af, cw, ch, px) else { continue }
            finalImg = baked.image; finalRect = baked.rect
        } else {
            let isExact = abs(Double(img.width) - cw) <= 4 && abs(Double(img.height) - ch) <= 4
            let aspect = Double(img.width) / Double(max(1, img.height)), canvasRatio = cw / max(1, ch)
            let isScaledCanvas = layer.crop == nil && abs(aspect - canvasRatio) < 0.03
                && (layer.rect == nil || (layer.rect!.w > 0 && abs(Double(img.width) - layer.rect!.w) > max(8, layer.rect!.w * 0.15)))
            if layer.crop != nil {
                let sx = cw / Double(max(1, raw.width)), sy = ch / Double(max(1, raw.height))
                let scaled = abs(sx - 1) > 0.01 || abs(sy - 1) > 0.01 ? try resizeImage(img, Double(jsRound(Double(img.width) * sx)), Double(jsRound(Double(img.height) * sy)), px) : img
                guard let bb = measureAlpha(scaled, pad: 2).bbox else { continue }
                finalImg = try cropImage(scaled, bb, px)
                finalRect = RectPx(x: Double(jsRound(cropX * sx)) + bb.x, y: Double(jsRound(cropY * sy)) + bb.y, w: bb.w, h: bb.h)
            } else if layer.fullCanvas || isExact || layer.rect == nil || (isScaledCanvas && layer.rect!.w > 0 && Double(img.width) > layer.rect!.w * 1.15) {
                let work = Double(img.width) != cw || Double(img.height) != ch ? try resizeImage(img, cw, ch, px) : img
                guard let bb = measureAlpha(work, pad: 2).bbox else { continue }
                finalImg = try cropImage(work, bb, px); finalRect = bb
                croppedFull += 1
            } else if layer.rect!.w <= 0 || layer.rect!.h <= 0 {
                guard let bb = measureAlpha(img, pad: 2).bbox else { continue }
                finalImg = try cropImage(img, bb, px)
                finalRect = RectPx(x: Double(jsRound(layer.rect!.x)) + bb.x, y: Double(jsRound(layer.rect!.y)) + bb.y, w: bb.w, h: bb.h)
            } else {
                let r = layer.rect!, rw = max(1, jsRound(r.w)), rh = max(1, jsRound(r.h))
                let work = abs(img.width - rw) > 3 || abs(img.height - rh) > 3 ? try resizeImage(img, Double(rw), Double(rh), px) : img
                guard let bb = measureAlpha(work, pad: 2).bbox else { continue }
                finalImg = try cropImage(work, bb, px)
                finalRect = RectPx(x: Double(jsRound(r.x)) + bb.x, y: Double(jsRound(r.y)) + bb.y, w: bb.w, h: bb.h)
            }
        }
        let cx0 = max(0, jsRound(finalRect.x)), cy0 = max(0, jsRound(finalRect.y))
        let cx1 = min(Int(cw), jsRound(finalRect.x + finalRect.w)), cy1 = min(Int(ch), jsRound(finalRect.y + finalRect.h))
        if cx1 <= cx0 || cy1 <= cy0 { continue }
        if Double(cx0) != finalRect.x || Double(cy0) != finalRect.y || cx1 - cx0 != finalImg.width || cy1 - cy0 != finalImg.height {
            finalImg = try cropImage(finalImg, RectPx(x: Double(cx0 - jsRound(finalRect.x)), y: Double(cy0 - jsRound(finalRect.y)), w: Double(cx1 - cx0), h: Double(cy1 - cy0)), px)
            finalRect = RectPx(x: Double(cx0), y: Double(cy0), w: Double(cx1 - cx0), h: Double(cy1 - cy0))
        }
        if let op = layer.opacity, op < 0.995 && op > 0 {
            try px.charge(.make, finalImg.width * finalImg.height)
            finalImg.data.withUnsafeMutableBufferPointer { d in var i = 3; while i < d.count { d[i] = u8(Double(d[i]) * op); i += 4 } }
        }
        let m = measureAlpha(finalImg, pad: 0)
        if m.opaquePixels == 0 { continue }
        out.append(NormalizedLayer(layer: layer, image: finalImg, rect: finalRect, cx: finalRect.x + m.cx, cy: finalRect.y + m.cy, opaquePixels: m.opaquePixels))
    }
    if cw <= 0 || ch <= 0 { cw = 1024; ch = 1024 }
    if croppedFull > 0 { fixes.append("Tight-cropped \(croppedFull) full-canvas layers to opaque bounding boxes") }
    return ((cw, ch), out, fixes)
}

private func sp(_ p: PointPx, _ s: Double) -> PointPx { PointPx(x: p.x * s, y: p.y * s) }
private func sr(_ r: RectPx, _ s: Double) -> RectPx { RectPx(x: r.x * s, y: r.y * s, w: r.w * s, h: r.h * s) }
private func scaleLandmarks(_ lm: inout RigIRLandmarks, _ s: Double) {
    lm.headPivot = lm.headPivot.map { sp($0, s) }; lm.neckPivot = lm.neckPivot.map { sp($0, s) }; lm.headCenter = lm.headCenter.map { sp($0, s) }
    lm.faceRadius = lm.faceRadius.map { ($0.rx * s, $0.ry * s) }
    lm.faceBox = lm.faceBox.map { sr($0, s) }; lm.eyeL = lm.eyeL.map { sr($0, s) }; lm.eyeR = lm.eyeR.map { sr($0, s) }
    lm.browL = lm.browL.map { sr($0, s) }; lm.browR = lm.browR.map { sr($0, s) }; lm.mouth = lm.mouth.map { sr($0, s) }
    lm.cheekL = lm.cheekL.map { sp($0, s) }; lm.cheekR = lm.cheekR.map { sp($0, s) }; lm.earL = lm.earL.map { sp($0, s) }; lm.earR = lm.earR.map { sp($0, s) }
    lm.chest = lm.chest.map { ($0.cx * s, $0.cy * s, $0.rx * s, $0.ry * s) }
    lm.hairRootY = lm.hairRootY.map { $0 * s }; lm.hairBottomY = lm.hairBottomY.map { $0 * s }; lm.hipY = lm.hipY.map { $0 * s }
    lm.groundY = lm.groundY.map { $0 * s }; lm.eyeSplitX = lm.eyeSplitX.map { $0 * s }
}
/// a copy of a layer with its coordinates scaled (the original stays as the package gave it)
private func scaledLayer(_ l: RigIRLayer, _ s: Double) -> RigIRLayer {
    let c = RigIRLayer(id: l.id, name: l.name, role: l.role, zIndex: l.zIndex)
    c.sourceGroup = l.sourceGroup; c.sourcePath = l.sourcePath; c.blob = l.blob; c.rgba = l.rgba; c.fullCanvas = l.fullCanvas
    c.depthHint = l.depthHint; c.clipBy = l.clipBy; c.expression = l.expression; c.toggle = l.toggle; c.toggleGroup = l.toggleGroup
    c.toggleDefault = l.toggleDefault; c.visible = l.visible; c.opacity = l.opacity; c.blendMode = l.blendMode
    c.rect = l.rect.map { sr($0, s) }; c.pivot = l.pivot.map { sp($0, s) }
    c.crop = l.crop.map { $0.unit == .px ? SourceCrop(unit: .px, x0: $0.x0 * s, y0: $0.y0 * s, x1: $0.x1 * s, y1: $0.y1 * s) : $0 }
    c.affine = l.affine.map { AffinePlacement(scale: $0.scale, rotation: $0.rotation, anchor: sp($0.anchor, s), position: sp($0.position, s)) }
    c.swingHint = l.swingHint.map { ($0.root.map { sp($0, s) }, $0.tip.map { sp($0, s) }, $0.strength) }
    return c
}

// MARK: - Pairs, lids and mouths

/// where a layer holding a pair divides (canvas x): the middle of the widest empty band with a sixth of its alpha on
/// each side between lo and hi, else midX when each side of it holds a fifth; nil: it holds one thing
public func pairSplitX(_ img: ImageRGBA, _ rect: RectPx, _ lo: Double, _ hi: Double, _ midX: Double) -> Double? {
    let w = img.width, h = img.height
    var mass = [Double](repeating: 0, count: w)
    img.data.withUnsafeBufferPointer { d in
        for y in 0..<h { var o = y * w * 4 + 3; for x in 0..<w { if d[o] >= 24 { mass[x] += Double(d[o]) }; o += 4 } }
    }
    let total = mass.reduce(0, +)
    if total <= 0 { return nil }
    var best: (at: Double, width: Int)?
    var left = 0.0, x = 0
    while x < w {
        if mass[x] > 0 { left += mass[x]; x += 1; continue }
        var e = x
        while e < w && mass[e] == 0 { e += 1 }
        let at = rect.x + Double(x + e) / 2, share = left / total
        if x > 0 && e < w && share >= 1.0 / 6 && share <= 5.0 / 6 && at >= lo && at <= hi && (best == nil || e - x > best!.width) { best = (at, e - x) }
        x = e
    }
    if let best { return best.at }
    let mx = jsRound(midX - rect.x)
    if mx <= 0 || mx >= w { return nil }
    let share = mass[0..<mx].reduce(0, +) / total
    return share >= 0.2 && share <= 0.8 ? midX : nil
}

/// a smooth arc through points: a least-squares parabola, fitted again without the points far off it
func fitArc(_ pts: [(Double, Double)]) -> (Double) -> Double {
    func fit(_ p: [(Double, Double)]) -> (Double) -> Double {
        if p.count < 3 { let m = p.reduce(0) { $0 + $1.1 } / Double(max(1, p.count)); return { _ in m } }
        let x0 = p.reduce(0) { $0 + $1.0 } / Double(p.count)
        var s0 = 0.0, s1 = 0.0, s2 = 0.0, s3 = 0.0, s4 = 0.0, t0 = 0.0, t1 = 0.0, t2 = 0.0
        for (px, y) in p { let x = px - x0, x2 = x * x; s0 += 1; s1 += x; s2 += x2; s3 += x2 * x; s4 += x2 * x2; t0 += y; t1 += x * y; t2 += x2 * y }
        func det3(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double, _ g: Double, _ h: Double, _ i: Double) -> Double {
            a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
        }
        let D = det3(s4, s3, s2, s3, s2, s1, s2, s1, s0)
        if abs(D) < 1e-9 { let m = t0 / s0; return { _ in m } }
        let a = det3(t2, s3, s2, t1, s2, s1, t0, s1, s0) / D, b = det3(s4, t2, s2, s3, t1, s1, s2, t0, s0) / D, c = det3(s4, s3, t2, s3, s2, t1, s2, s1, t0) / D
        return { x in let u = x - x0; return a * u * u + b * u + c }
    }
    let first = fit(pts)
    let off = pts.map { abs($0.1 - first($0.0)) }.sorted()
    let cut = max(2, 2 * off[off.count / 2])
    let kept = pts.filter { abs($0.1 - first($0.0)) <= cut }
    return kept.count >= 3 ? fit(kept) : first
}

/// a closed eye made from an open eye's upper lash, laid down onto the line it closes to along a shallow arc
public func lidFromLashes(_ img: ImageRGBA, _ rect: RectPx, _ lineY: Double, _ px: PixelBudget) throws -> (image: ImageRGBA, rect: RectPx)? {
    let w = img.width, line = lineY - rect.y, rows = max(0, min(img.height, jsRound(line)))
    if rows < 3 { return nil }
    var pts: [(Double, Double)] = []
    for x in 0..<w { var y = rows - 1; while y >= 0 { if img.data[(y * w + x) * 4 + 3] >= 96 { pts.append((Double(x), Double(y))); break }; y -= 1 } }
    if Double(pts.count) < max(3, Double(w) / 5) { return nil }
    let edge = fitArc(pts)
    let xa = pts[0].0, xb = pts[pts.count - 1].0, half = max(1, (xb - xa) / 2), xm = (xa + xb) / 2, sag = 0.04 * (xb - xa)
    var shift: [Int] = []
    for x in 0..<w { let cx = min(xb, max(xa, Double(x))), u = (cx - xm) / half; shift.append(jsRound(line - 1 + sag * (1 - u * u) - edge(cx))) }
    let lo = shift.min()!, hi = rows + shift.max()!
    var out = try px.rgba(.make, w, hi - lo)
    for x in 0..<w {
        for y in 0..<rows {
            let s = (y * w + x) * 4
            if img.data[s + 3] == 0 { continue }
            let d = ((y + shift[x] - lo) * w + x) * 4
            for c in 0..<4 { out.data[d + c] = img.data[s + c] }
        }
    }
    guard let bb = measureAlpha(out, pad: 2).bbox else { return nil }
    return (try cropImage(out, bb, px), RectPx(x: rect.x + bb.x, y: rect.y + Double(lo) + bb.y, w: bb.w, h: bb.h))
}

/// an open mouth pressed toward its top edge, k of its height (a half-open frame)
public func squashTowardTop(_ img: ImageRGBA, _ k: Double, _ px: PixelBudget) throws -> ImageRGBA {
    let nh = max(2, jsRound(Double(img.height) * k))
    let small = try resizeImage(img, Double(img.width), Double(nh), px)
    var out = try px.rgba(.make, img.width, img.height)
    out.data.replaceSubrange(0..<(img.width * nh * 4), with: small.data[0..<(img.width * nh * 4)])
    return out
}

/// an open mouth closed: in each column only its upper edge, t px of it
public func upperLipLine(_ img: ImageRGBA, _ t: Int, _ px: PixelBudget) throws -> ImageRGBA {
    let w = img.width, h = img.height
    var out = try px.rgba(.make, w, h)
    for x in 0..<w {
        var first = -1, y = 0
        while y < h && first < 0 { if img.data[(y * w + x) * 4 + 3] >= 96 { first = y }; y += 1 }
        if first < 0 { continue }
        for yy in 0..<min(h, first + t) { let i = (yy * w + x) * 4; for c in 0..<4 { out.data[i + c] = img.data[i + c] } }
    }
    return out
}

/// a closed mouth opened: a rounded dark opening with the tongue low in it under the drawn line, which stays on top
public func openFromLine(_ img: ImageRGBA, _ h: Int, _ depth: Double, _ px: PixelBudget) throws -> ImageRGBA {
    let w = img.width, lh = img.height
    var pts: [(Double, Double)] = []
    for x in 0..<w { var y = lh - 1; while y >= 0 { if img.data[(y * w + x) * 4 + 3] >= 96 { pts.append((Double(x), Double(y))); break }; y -= 1 } }
    var out = try px.rgba(.make, w, h)
    if pts.count >= 3 {
        let edge = fitArc(pts)
        let xa = pts[0].0, xb = pts[pts.count - 1].0, xm = (xa + xb) / 2, half = max(1, (xb - xa) * 0.38)
        let IN = [96.0, 30, 44], TONGUE = [222.0, 122, 132], RIM = [70.0, 24, 34]
        var x = Int((xm - half).rounded(.up))
        while x <= Int((xm + half).rounded(.down)) {
            defer { x += 1 }
            if x < 0 || x >= w { continue }
            let u = (Double(x) - xm) / half, dep = depth * max(0, 1 - u * u).squareRoot()
            let y0 = max(0, jsRound(edge(Double(x))) - 1)
            var y = y0
            while y < min(h, y0 + Int(dep.rounded(.up)) + 1) {
                defer { y += 1 }
                let v = Double(y - y0) / max(1, dep), a = max(0, min(1, Double(y0) + dep - Double(y)))
                if a <= 0 { continue }
                let tg = max(0, min(1, (v - 0.5) / 0.25)) * max(0, min(1, (0.8 - abs(u)) / 0.2))
                let rim = max(0, min(1, 1.6 - (Double(y0) + dep - Double(y))))
                let o = (y * w + x) * 4
                for c in 0..<3 { out.data[o + c] = u8((IN[c] * (1 - tg) + TONGUE[c] * tg) * (1 - rim) + RIM[c] * rim) }
                out.data[o + 3] = u8(255 * a)
            }
        }
    }
    let W = Double(w), H = Double(h)
    return try compositeIntoRect([(out, RectPx(x: 0, y: 0, w: W, h: H), 1), (img, RectPx(x: 0, y: 0, w: W, h: Double(lh)), 1)], RectPx(x: 0, y: 0, w: W, h: H), px)
}

private func edgeClear(_ img: ImageRGBA, _ ring: Int) -> Bool {
    let w = img.width, h = img.height
    for y in 0..<h {
        let inner = y >= ring && y < h - ring
        var x = 0
        while x < w {
            if img.data[(y * w + x) * 4 + 3] != 0 { return false }
            x += inner && x == ring - 1 ? max(1, w - 2 * ring + 1) : 1
        }
    }
    return true
}

/// one layer's pictures (its frames share its box) with a clear 2 px ring round them, within the canvas
public func withClearRing(_ images: [ImageRGBA], _ rect: RectPx, _ cw: Double, _ ch: Double, _ px: PixelBudget) throws -> (images: [ImageRGBA], rect: RectPx) {
    if images.allSatisfy({ edgeClear($0, 2) }) { return (images, rect) }
    let x0 = max(0, rect.x - 2), y0 = max(0, rect.y - 2)
    let r = RectPx(x: x0, y: y0, w: min(cw, rect.x + rect.w + 2) - x0, h: min(ch, rect.y + rect.h + 2) - y0)
    return (try images.map { try cropImage($0, RectPx(x: r.x - rect.x, y: r.y - rect.y, w: r.w, h: r.h), px) }, r)
}
