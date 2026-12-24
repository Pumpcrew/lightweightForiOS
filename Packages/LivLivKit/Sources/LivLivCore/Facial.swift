// Optional facial feel helpers (runtime/facial.ts, format 4.3): brow transparency and 3-point curve shaping, and the
// eyelash's bounce at the end of a blink. Pure arithmetic: nothing moves when they are off or at rest.
import Foundation

/// optional brow drawing (format 4.3): the neutral brows' opacity over the bangs (0..1) and a signed bend at their
/// inner end, middle and outer end (-1..1, only on models with brow_lines)
public struct BrowStyle: Sendable, Equatable {
    public var overBangsAlpha: Double?
    public var curve: (Double, Double, Double)?
    public init(overBangsAlpha: Double? = nil, curve: (Double, Double, Double)? = nil) { self.overBangsAlpha = overBangsAlpha; self.curve = curve }
    public static func == (a: BrowStyle, b: BrowStyle) -> Bool {
        a.overBangsAlpha == b.overBangsAlpha && a.curve?.0 == b.curve?.0 && a.curve?.1 == b.curve?.1 && a.curve?.2 == b.curve?.2
    }
}

/// the style as drawn, nil when it changes nothing (opacity 1, no bend)
public func sanitizeBrowStyle(_ s: BrowStyle?) -> BrowStyle? {
    guard let s else { return nil }
    var out = BrowStyle()
    if let a0 = s.overBangsAlpha, a0.isFinite { let a = min(1, max(0, a0)); if a < 1 { out.overBangsAlpha = a } }
    if let c = s.curve, c.0.isFinite, c.1.isFinite, c.2.isFinite {
        let cc = (min(1, max(-1, c.0)), min(1, max(-1, c.1)), min(1, max(-1, c.2)))
        if cc.0 != 0 || cc.1 != 0 || cc.2 != 0 { out.curve = cc }
    }
    return out.overBangsAlpha != nil || out.curve != nil ? out : nil
}

/// 3-point quadratic Lagrange shaping along the brow, u from 0 (inner) to 1 (outer)
@inline(__always) public func browCurveDelta(_ u: Double, _ curve: (Double, Double, Double), _ liftUp: Double, _ liftDown: Double) -> Double {
    let c = curve.0 * (1 - u) * (1 - 2 * u) + curve.1 * 4 * u * (1 - u) + curve.2 * u * (2 * u - 1)
    return c > 0 ? min(1, c) * liftUp : max(-1, c) * liftDown
}

/// the eyelashes' damped overshoot at the end of a blink (0 at rest, and when off)
public final class LashSpring {
    public var l = 0.0, lv = 0.0, prevL = 1.0, shutL = false
    public var r = 0.0, rv = 0.0, prevR = 1.0, shutR = false
    public init() {}

    public func reset(_ openL: Double = 1, _ openR: Double = 1) {
        l = 0; lv = 0; prevL = openL; shutL = false
        r = 0; rv = 0; prevR = openR; shutR = false
    }
    public func carry(_ p: LashSpring) {
        l = p.l; lv = p.lv; prevL = p.prevL; shutL = p.shutL
        r = p.r; rv = p.rv; prevR = p.prevR; shutR = p.shutR
    }
    /// a quick opening after a shut eye kicks the spring, once a frame
    public func trigger(_ dt: Double, _ openL: Double, _ openR: Double, _ active: Bool, _ gain: Double, _ physicsScale: Double) {
        if !active || gain <= 0 {
            l = 0; lv = 0; r = 0; rv = 0
            prevL = openL; prevR = openR; shutL = false; shutR = false
            return
        }
        if !(dt > 0) { prevL = openL; prevR = openR; return }
        let inv = 1 / max(dt, 1e-4)
        func kick(_ open: Double, _ prev: Double, _ shut: Bool) -> (Double, Bool) {
            var s = shut
            if open < 0.35 { s = true }
            let dOpen = (open - prev) * inv
            if s && open >= 0.85 && prev < 0.85 && dOpen > 1.2 {
                return (min(1, max(0.45, dOpen / 8.5)) * 3.4 * gain * physicsScale, false)
            }
            if open >= 0.95 { s = false }
            return (0, s)
        }
        let (kl, sl) = kick(openL, prevL, shutL), (kr, sr) = kick(openR, prevR, shutR)
        lv += kl; shutL = sl; prevL = openL
        rv += kr; shutR = sr; prevR = openR
    }
    /// the oscillator, a sub-step on
    public func step(_ dt: Double) {
        if !(dt > 0) || (l == 0 && lv == 0 && r == 0 && rv == 0) { return }
        let w = 2 * Double.pi * 8.5, w2 = w * w, c = 2 * 0.42 * w
        func adv(_ x: Double, _ v: Double) -> (Double, Double) {
            if x == 0 && v == 0 { return (0, 0) }
            let nv = v + (-w2 * x - c * v) * dt
            let nx = max(-0.04, min(0.07, x + nv * dt))
            if abs(nx) < 1e-4 && abs(nv) < 1e-3 { return (0, 0) }
            return (nx, nv)
        }
        (l, lv) = adv(l, lv)
        (r, rv) = adv(r, rv)
    }
}
