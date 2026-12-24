// The pose and face a character takes (runtime/params.ts): what the drivers, the idle motion and the bodies that are not
// a puppet (a PNGTuber, a VRM) work with.
import Foundation

public enum ParamKey: String, CaseIterable, Sendable {
    case angleX, angleY, angleZ, eyeLOpen, eyeROpen, eyeBallX, eyeBallY, browLY, browRY
    case mouthOpen, smile, vowel, bodyX, bodyZ, breath

    public var range: ClosedRange<Double> {
        switch self {
        case .angleX, .angleY, .angleZ: return -30...30
        case .eyeLOpen, .eyeROpen, .mouthOpen, .smile, .breath: return 0...1
        case .eyeBallX, .eyeBallY, .browLY, .browRY, .vowel: return -1...1
        case .bodyX, .bodyZ: return -10...10
        }
    }
}

public struct Params: Equatable, Sendable {
    public var angleX = 0.0, angleY = 0.0, angleZ = 0.0
    public var eyeLOpen = 1.0, eyeROpen = 1.0, eyeBallX = 0.0, eyeBallY = 0.0
    public var browLY = 0.0, browRY = 0.0
    public var mouthOpen = 0.0, smile = 0.0
    /// the voice's vowel: -1 round (o, u) .. +1 wide (i, e), 0 neither
    public var vowel = 0.0
    public var bodyX = 0.0, bodyZ = 0.0, breath = 0.0

    public init() {}

    public subscript(_ k: ParamKey) -> Double {
        get {
            switch k {
            case .angleX: return angleX
            case .angleY: return angleY
            case .angleZ: return angleZ
            case .eyeLOpen: return eyeLOpen
            case .eyeROpen: return eyeROpen
            case .eyeBallX: return eyeBallX
            case .eyeBallY: return eyeBallY
            case .browLY: return browLY
            case .browRY: return browRY
            case .mouthOpen: return mouthOpen
            case .smile: return smile
            case .vowel: return vowel
            case .bodyX: return bodyX
            case .bodyZ: return bodyZ
            case .breath: return breath
            }
        }
        set {
            switch k {
            case .angleX: angleX = newValue
            case .angleY: angleY = newValue
            case .angleZ: angleZ = newValue
            case .eyeLOpen: eyeLOpen = newValue
            case .eyeROpen: eyeROpen = newValue
            case .eyeBallX: eyeBallX = newValue
            case .eyeBallY: eyeBallY = newValue
            case .browLY: browLY = newValue
            case .browRY: browRY = newValue
            case .mouthOpen: mouthOpen = newValue
            case .smile: smile = newValue
            case .vowel: vowel = newValue
            case .bodyX: bodyX = newValue
            case .bodyZ: bodyZ = newValue
            case .breath: breath = newValue
            }
        }
    }
}

/// A partial set of params: offsets a driver or an action adds, or a pose to ease toward
public typealias ParamOffsets = [ParamKey: Double]

@inline(__always) public func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = min(1, max(0, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
}

@inline(__always) public func clamp(_ v: Double, _ a: Double, _ b: Double) -> Double { min(b, max(a, v)) }

/// One Euro filter (Casiez, Roussel, Vogel, CHI 2012): smooths hard while the signal holds still and less as it moves
public final class OneEuro {
    public var minCutoff: Double
    public var beta: Double
    private var x: Double?
    private var dx = 0.0
    public init(minCutoff: Double, beta: Double) { self.minCutoff = minCutoff; self.beta = beta }
    public func reset() { x = nil; dx = 0 }
    public func filter(_ v: Double, _ dt: Double) -> Double {
        guard let x0 = x, dt > 0 else { x = v; return v }
        func alpha(_ cutoff: Double) -> Double { let r = 2 * Double.pi * cutoff * dt; return r / (r + 1) }
        dx += ((v - x0) / dt - dx) * alpha(1)
        let nx = x0 + (v - x0) * alpha(minCutoff + beta * abs(dx))
        x = nx
        return nx
    }
}

/// A small deterministic random source (the idle motion's), so tests can seed it
public struct SplitMix: RandomNumberGenerator {
    private var state: UInt64
    public init(seed: UInt64 = UInt64.random(in: 0...UInt64.max)) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    public mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

// MARK: - Expression patches, the smile's eyes, blinks (params.ts)

/// how opaque a 2D expression patch is drawn at its weight: hidden up to 0.3, whole from 0.7
@inline(__always) public func patchAlpha(_ w: Double) -> Double { smooth(0.3, 0.7, w) }

/// The smile patch's own eyes switch around each eye instead of fading where a smile stays between hidden and whole
/// (0.7.4): once the smile shown passes `on` they come in, once it drops to `off` they go, each in `fade` s
public enum SmileEyes {
    public static let on = 0.52, off = 0.48, fade = 0.06, margin = 0.08, soft = 1.3
}

/// the smile eyes' switch, a frame on: how far they are in (0..1) and whether they are going in, at the smile shown `w`
public func stepSmileEyes(_ e: Double, _ on: Bool, _ w: Double, _ dt: Double) -> (Double, Bool) {
    let now = w >= SmileEyes.on ? true : w <= SmileEyes.off ? false : on
    let k = max(0, dt) / SmileEyes.fade
    return (now ? min(1, e + k) : max(0, e - k), now)
}

/// how opaque the smile patch's eyes are drawn this frame, from `prev` last frame (params.ts smileEyesShown)
public func smileEyesShown(_ prev: Double, _ e: Double, _ w: Double, _ goal: Double, _ dt: Double, _ before: Double? = nil) -> Double {
    let a = patchAlpha(w)
    let want = goal >= 0.7 ? max(a, prev) : goal <= 0.3 ? min(a, prev) : smooth(0, 1, e)
    let k = (1.5 * max(0, dt)) / SmileEyes.fade + abs(a - patchAlpha(before ?? w))
    return min(prev + k, max(prev - k, want))
}

/// the smile patch's eyes' opacity, held to the rest of the patch where that is hidden or whole
@inline(__always) public func smileEyesAlpha(_ e: Double, _ a: Double) -> Double { a >= 1 ? 1 : a <= 0 ? 0 : e }

/// the open eye's opacity at eye-open `open`: with the blink hand-over whole until a thin slit, without it a slow fade
@inline(__always) public func eyeFade(_ open: Double, _ handover: Bool) -> Double { handover ? smooth(0.03, 0.06, open) : smooth(0.02, 0.2, open) }

/// how long a blink holds the eyes shut with the hand-over (s)
public let blinkHold = 0.035
/// a blink's eye-open value `t` s after it began: shut in 75 ms, held shut for `hold` s, open again in 120 ms
public func blinkOpen(_ t: Double, hold: Double = 0) -> Double {
    let b = t / 0.075, h = hold / 0.075
    return max(0, min(1, b < 1 ? 1 - b : b < 1 + h ? 0 : b < 2.6 + h ? (b - 1 - h) / 1.6 : 1))
}
/// profile.eyelids "open_shut": each eye drawn shut below this openness, else wide open
public let openShutBelow = 0.3
/// whether a blink that began `t` s ago is over
@inline(__always) public func blinkOver(_ t: Double, hold: Double = 0) -> Bool { t / 0.075 >= 2.6 + hold / 0.075 }

// MARK: - Feel settings (params.ts Tuning)

/// user-facing "feel" settings; 1 = default. The effects (lashBounce ... eyeShine) are off unless set
public struct Tuning: Sendable, Equatable {
    public var turn = 1.0, nod = 1.0, hair = 1.0, blink = 1.0, expr = 1.0, mouth = 1.0, breath = 1.0
    public var hairFront: Double?, hairBack: Double?
    public var gaze = 1.0
    public var fringe: Double?
    public var hairSway: Double?, hairRest: Double?
    public var parts: Double?, partsEar: Double?, partsCheek: Double?, partsMass: Double?
    public var lashBounce: Double?, shading: Double?, bangsShadow: Double?, relief: Double?, fullBodyWave: Double?
    public var hairWave: Double?, talkCoupling: Double?, eyeJelly: Double?, eyeShine: Double?
    public init() {}

    /// every feel setting's name this player knows
    public static let keys: [String] = ["turn", "nod", "hair", "hairFront", "hairBack", "hairSway", "hairRest", "blink", "expr", "mouth",
                                        "breath", "gaze", "fringe", "parts", "partsEar", "partsCheek", "partsMass", "lashBounce", "shading",
                                        "bangsShadow", "relief", "fullBodyWave", "hairWave", "talkCoupling", "eyeJelly", "eyeShine"]
    /// the effects, each off unless set (the feel sheet lists them apart)
    public static let effectKeys: [String] = ["lashBounce", "shading", "bangsShadow", "relief", "fullBodyWave", "hairWave", "talkCoupling", "eyeJelly", "eyeShine"]

    public subscript(_ k: String) -> Double? {
        get {
            switch k {
            case "turn": return turn
            case "nod": return nod
            case "hair": return hair
            case "blink": return blink
            case "expr": return expr
            case "mouth": return mouth
            case "breath": return breath
            case "gaze": return gaze
            case "hairFront": return hairFront
            case "hairBack": return hairBack
            case "fringe": return fringe
            case "hairSway": return hairSway
            case "hairRest": return hairRest
            case "parts": return parts
            case "partsEar": return partsEar
            case "partsCheek": return partsCheek
            case "partsMass": return partsMass
            case "lashBounce": return lashBounce
            case "shading": return shading
            case "bangsShadow": return bangsShadow
            case "relief": return relief
            case "fullBodyWave": return fullBodyWave
            case "hairWave": return hairWave
            case "talkCoupling": return talkCoupling
            case "eyeJelly": return eyeJelly
            case "eyeShine": return eyeShine
            default: return nil
            }
        }
        set {
            switch k {
            case "turn": turn = newValue ?? 1
            case "nod": nod = newValue ?? 1
            case "hair": hair = newValue ?? 1
            case "blink": blink = newValue ?? 1
            case "expr": expr = newValue ?? 1
            case "mouth": mouth = newValue ?? 1
            case "breath": breath = newValue ?? 1
            case "gaze": gaze = newValue ?? 1
            case "hairFront": hairFront = newValue
            case "hairBack": hairBack = newValue
            case "fringe": fringe = newValue
            case "hairSway": hairSway = newValue
            case "hairRest": hairRest = newValue
            case "parts": parts = newValue
            case "partsEar": partsEar = newValue
            case "partsCheek": partsCheek = newValue
            case "partsMass": partsMass = newValue
            case "lashBounce": lashBounce = newValue
            case "shading": shading = newValue
            case "bangsShadow": bangsShadow = newValue
            case "relief": relief = newValue
            case "fullBodyWave": fullBodyWave = newValue
            case "hairWave": hairWave = newValue
            case "talkCoupling": talkCoupling = newValue
            case "eyeJelly": eyeJelly = newValue
            case "eyeShine": eyeShine = newValue
            default: break
            }
        }
    }

    /// a model's own feel settings as this player plays them: only the keys it knows and finite values from 0 up
    public static func own(_ raw: [String: Double]?) -> Tuning {
        var t = Tuning()
        guard let raw else { return t }
        for k in keys { if let v = raw[k], v.isFinite, v >= 0 { t[k] = v } }
        return t
    }
    /// the settings that are set, by name (a recorded pose, the settings sheet)
    public var values: [String: Double] {
        var out: [String: Double] = [:]
        for k in Tuning.keys { if let v = self[k] { out[k] = v } }
        return out
    }
}

// MARK: - Soft parts' strengths (parts-gain.ts)

public let partsGainMax = 2.0
/// tuning.parts as the player reads it: 0 (off) to partsGainMax, anything not a number from 0 up the default 1
@inline(__always) public func partsGain(_ v: Double?) -> Double { if let v, v.isFinite, v >= 0 { return min(v, partsGainMax) }; return 1 }
public struct PartsGains: Sendable, Equatable { public var ear: Double, cheek: Double, mass: Double }
public func partsGains(_ t: Tuning) -> PartsGains {
    let all = partsGain(t.parts)
    func of(_ v: Double?) -> Double { min(partsGainMax, all * partsGain(v)) }
    return PartsGains(ear: of(t.partsEar), cheek: of(t.partsCheek), mass: of(t.partsMass))
}
@inline(__always) public func partsOn(_ g: PartsGains) -> Bool { g.ear > 0 || g.cheek > 0 || g.mass > 0 }

// MARK: - Keyframed tracks (keys.ts)

/// a keyframed track [(seconds, value)]: cubic through the keys, flat at the first and last
public typealias Track = [(Double, Double)]
public func sampleTrack(_ k: Track, _ t: Double) -> Double {
    if t <= k[0].0 { return k[0].1 }
    let n = k.count - 1
    if t >= k[n].0 { return k[n].1 }
    var i = 0
    while t > k[i + 1].0 { i += 1 }
    func slope(_ j: Int) -> Double {
        if j <= 0 || j >= n { return 0 }
        let dv: Double = k[j + 1].1 - k[j - 1].1, dt: Double = k[j + 1].0 - k[j - 1].0
        return dv / dt
    }
    let h: Double = k[i + 1].0 - k[i].0
    let u: Double = (t - k[i].0) / h
    let u2 = u * u, u3 = u2 * u
    let h00: Double = 2 * u3 - 3 * u2 + 1, h10: Double = u3 - 2 * u2 + u, h01: Double = -2 * u3 + 3 * u2, h11: Double = u3 - u2
    let a: Double = h00 * k[i].1 + h10 * slope(i) * h
    let b: Double = h01 * k[i + 1].1 + h11 * slope(i + 1) * h
    return a + b
}

// MARK: - Fringe and hair rest (model.ts)

/// tuning.fringe's floor for the bangs' depth it can reach
public let fringeMax = 0.3
/// what tuning.fringe at `k` does to a layer of depth `d`: a factor on its depth, 1 at k = 1 exactly
public func fringeScale(_ d: Double, _ k: Double?) -> Double {
    let f = k.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 1
    if f == 1 || !(d > 0) { return 1 }
    return min(max(d, fringeMax), d * f) / d
}
/// how far tuning.fringe can go on a character whose bangs have depth `d` (2 at most; 0 with no depth to scale)
public func fringeTop(_ d: Double) -> Double { d > 0 ? min(2, max(d, fringeMax) / d) : 0 }
/// long hair lying on the body: the share of the head's motion it gives up there (tuning.hairRest, 1 by default)
public func hairRestOf(_ t: Tuning) -> Double { if let v = t.hairRest, v.isFinite, v >= 0 { return min(v, 1) }; return 1 }
