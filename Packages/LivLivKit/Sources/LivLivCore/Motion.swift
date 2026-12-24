// Talking without a camera (runtime/talk.ts) and one-shot actions (runtime/actions.ts).
import Foundation

/// the voice also moves the head, brows and eyes, the way people move while they speak
public final class TalkMotion {
    public var amount = 1.0
    public var bounce = false
    /// the character stands on a ground line (a full-body model): it dips on a syllable instead of sitting lower
    public var grounded = false
    public private(set) var pauseBlink = false
    public private(set) var act = 0.0
    public private(set) var hop = 0.0
    private var armed = true, valley = 0.0, peak = 0.0, quiet = 10.0, sinceNod = 10.0, sinceBrow = 10.0
    private var nod = (x: 0.0, v: 0.0), lift = (x: 0.0, v: 0.0)
    private var browAge = 10.0
    private var dir = (x: 0.0, y: 0.0), aim = (x: 0.0, y: 0.0)
    private var phase: [Double]
    private var t = 0.0
    private var rng: SplitMix
    private static let rise = 0.25, onset = 0.35, fall = 0.15, quietLevel = 0.2

    public init(seed: UInt64 = UInt64.random(in: 0...UInt64.max)) {
        rng = SplitMix(seed: seed)
        phase = [rng.unit() * 9, rng.unit() * 9, rng.unit() * 9]
    }

    private static func step(_ s: inout (x: Double, v: Double), _ k: Double, _ c: Double, _ dt: Double) {
        s.v += (-k * s.x - c * s.v) * dt; s.x += s.v * dt
    }

    /// level: the mouth openness the voice drives (0..1), once per frame. Returns offsets to add to the idle pose
    public func update(_ level: Double, _ dt: Double, _ P: Params) -> ParamOffsets {
        t += dt; quiet += dt; sinceNod += dt; sinceBrow += dt
        pauseBlink = false
        let was = act
        if level > Self.quietLevel { quiet = 0 }
        act += ((quiet < 0.35 ? 1 : 0) - act) * min(1, dt * (quiet < 0.35 ? 6 : 1.2))
        if was > 0.6 && act <= 0.6 && quiet > 0.4 { pauseBlink = true }
        if !armed {
            peak = max(peak, level)
            if level < peak - Self.fall { armed = true; valley = level }
        } else {
            valley = min(valley, level)
            if level - valley > Self.rise && level > Self.onset {
                armed = false; peak = level
                let phrase = act < 0.3
                if phrase { aim = ((rng.unit() * 2 - 1) * 5, (rng.unit() - 0.3) * 2.5) }
                if sinceNod > 0.35 && (phrase || rng.unit() < 0.35) {
                    nod.v -= (phrase ? 70 : 35 + rng.unit() * 30) * amount; sinceNod = 0
                }
                if sinceBrow > 1.2 && rng.unit() < (phrase ? 0.5 : 0.18) { browAge = 0; sinceBrow = 0 }
                if bounce { lift.v += (0.3 + rng.unit() * 0.12) * amount }
            }
        }
        let n = max(1, Int((dt / (1.0 / 120)).rounded(.up)))
        for _ in 0..<n { Self.step(&nod, 150, 15, dt / Double(n)); Self.step(&lift, 230, 19, dt / Double(n)) }
        browAge += dt
        let a = act * amount, ph = phase
        let talking = quiet < 0.35, back = min(1, dt * (talking ? 3 : 0.45))
        dir.x += ((talking ? aim.x : 0) - dir.x) * back
        dir.y += ((talking ? aim.y : 0) - dir.y) * back
        let driftX = (sin(t * 0.9 + ph[0]) * 0.6 + sin(t * 1.7 + ph[1]) * 0.4) * 3.5 * a
        let driftZ = (sin(t * 0.7 + ph[2]) * 0.6 + sin(t * 1.3 + ph[0]) * 0.4) * 2.5 * a
        var o: ParamOffsets = [:]
        o[.angleX] = dir.x * amount + driftX
        o[.angleY] = nod.x + dir.y * amount
        o[.angleZ] = driftZ
        o[.bodyX] = o[.angleX]! * 0.15
        let brow = smooth(0, 0.12, browAge) * (1 - smooth(0.3, 0.65, browAge)) * 0.55 * amount
        o[.browLY] = brow; o[.browRY] = brow
        o[.eyeBallX] = -P.eyeBallX * 0.7 * act
        o[.eyeBallY] = -P.eyeBallY * 0.7 * act
        let cap = 0.02 * amount
        let up = min(cap, max(0, lift.x))
        hop = bounce ? (grounded ? -up : up - cap) : 0
        return o
    }

    public func reset() {
        act = 0; hop = 0; armed = true; valley = 0; peak = 0; quiet = 10; browAge = 10
        nod = (0, 0); lift = (0, 0); dir = (0, 0); aim = (0, 0)
    }
}

public enum ActionID: String, CaseIterable, Sendable {
    case nod, shake, tilt, hop, shy
    // the keyed moves (actions.ts KEYED), by the emotion they were made for:
    // happy: perk, lean, wink; shy: fidget, turnAway; surprised: startle, gasp, blinks; sad: droop, downcast;
    // angry: huff, glare; thinking: ponder, skeptical; proud / amused: smug; impact: flinch;
    // any: bounce, tremble, sigh, bow, laugh, lookAway, approach, stepBack, squint, closeEyes
    case perk, lean, fidget, turnAway, startle, blinks, droop, downcast, huff, glare, ponder, bounce, tremble, sigh, bow, laugh, lookAway, approach, stepBack, squint, closeEyes, wink, smug, skeptical, gasp, flinch
    /// the five curves of before (the buttons the app always had)
    public static let curves: [ActionID] = [.nod, .shake, .tilt, .hop, .shy]
    public var isKeyed: Bool { !Self.curves.contains(self) }
}

/// a keyed move: tracks of offsets that start and end at 0 (keys.ts). Angles in degrees; brow adds to both brows,
/// browL / browR to one (swapped on side -1); eye adds to both eyes' opening (-1 shuts them), eyeL / eyeR to one;
/// mouthOpen / vowel play only when the character is not talking; y moves the picture (share of its height, up; on the
/// ground only its dips), s scales it (added to 1). wholeEye: its eye track is blinks, which a weaker strength never
/// makes half-shut. usesFace: ducks the 2D overlay expression patches so the move's live eyes and mouth show
public struct Keyed: Sendable {
    public var dur: Double
    public var wholeEye = false
    public var usesFace = false
    public var tracks: [String: Track]
}

/// a shiver: keys every half period, alternating, `amp` once in (0.15 s) until it lets go over the last 0.4 s
func shiver(_ dur: Double, _ hz: Double, _ amp: Double, _ phase: Double = 0) -> Track {
    var k: Track = [(0, 0)]
    let half = 0.5 / hz
    var i = 0, t = half * (0.5 + phase)
    func fixed(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
    while t < dur - 0.1 {
        k.append((fixed(t), fixed(amp * (i % 2 != 0 ? -1 : 1) * min(1, t / 0.15, (dur - t) / 0.4))))
        t += half; i += 1
    }
    k.append((dur, 0))
    return k
}

public let keyedMoves: [ActionID: Keyed] = [
        .perk: Keyed(dur: 1.0, tracks: [
            "y": [(0, 0), (0.12, -0.006), (0.3, 0.01), (0.48, 0), (0.6, -0.004), (0.76, 0.006), (0.95, 0)],
            "angleY": [(0, 0), (0.14, -2), (0.32, 5), (0.5, 1), (0.64, -1), (0.8, 3), (1.0, 0)],
            "angleZ": [(0, 0), (0.3, 4), (0.75, 3), (1.0, 0)]]),
        .lean: Keyed(dur: 2.2, tracks: [
            "angleZ": [(0, 0), (0.45, 10), (1.6, 9), (2.2, 0)],
            "angleY": [(0, 0), (0.45, -4), (1.6, -3), (2.2, 0)],
            "angleX": [(0, 0), (0.45, 4), (1.6, 3), (2.2, 0)],
            "bodyZ": [(0, 0), (0.6, 2.5), (1.6, 2), (2.2, 0)],
            "eyeBallX": [(0, 0), (0.45, -0.2), (1.6, -0.15), (2.2, 0)]]),
        .fidget: Keyed(dur: 2.6, tracks: [
            "angleZ": [(0, 0), (0.5, -5), (1.0, 4), (1.5, -4), (2.0, 2), (2.6, 0)],
            "angleY": [(0, 0), (0.4, -7), (2.0, -6), (2.6, 0)],
            "eyeBallY": [(0, 0), (0.2, -0.6), (2.0, -0.5), (2.4, 0)],
            "eyeBallX": [(0, 0), (0.2, 0.3), (1.2, -0.3), (2.0, 0.2), (2.4, 0)],
            "bodyZ": [(0, 0), (0.6, -1.5), (1.1, 1.5), (1.6, -1.2), (2.1, 0.6), (2.6, 0)]]),
        .turnAway: Keyed(dur: 2.8, tracks: [
            "angleX": [(0, 0), (0.4, 13), (1.9, 11.5), (2.6, 0)],
            "angleY": [(0, 0), (0.4, -5), (1.9, -4), (2.6, 0)],
            "angleZ": [(0, 0), (0.45, -5), (1.9, -4), (2.6, 0)],
            "bodyX": [(0, 0), (0.7, 2), (2.0, 1.5), (2.8, 0)],
            "eyeBallX": [(0, 0), (0.15, 0.6), (1.6, 0.55), (1.9, -0.3), (2.3, -0.2), (2.7, 0)],
            "eyeBallY": [(0, 0), (0.15, -0.3), (1.6, -0.3), (2.0, 0)]]),
        .startle: Keyed(dur: 1.5, tracks: [
            "angleY": [(0, 0), (0.12, 8), (0.6, 6), (1.3, 0)],
            "angleZ": [(0, 0), (0.15, -3), (0.8, -2), (1.4, 0)],
            "brow": [(0, 0), (0.1, 0.8), (0.8, 0.6), (1.4, 0)],
            "y": [(0, 0), (0.1, 0.006), (0.5, 0.004), (1.0, 0)]]),
        .blinks: Keyed(dur: 1.2, wholeEye: true, tracks: [
            "eye": [(0, 0), (0.07, -1), (0.16, 0), (0.28, 0), (0.35, -1), (0.44, 0)],
            "y": [(0, 0), (0.5, 0), (0.62, -0.008), (0.8, 0.01), (1.0, 0)],
            "angleY": [(0, 0), (0.5, 0), (0.8, 4), (1.1, 0)],
            "brow": [(0, 0), (0.1, 0.4), (0.9, 0.3), (1.2, 0)]]),
        .droop: Keyed(dur: 3.2, tracks: [
            "angleY": [(0, 0), (1.0, -10), (2.4, -9), (3.2, 0)],
            "angleZ": [(0, 0), (1.0, 3), (2.4, 3), (3.2, 0)],
            "eyeBallY": [(0, 0), (0.6, -0.5), (2.4, -0.45), (3.0, 0)],
            "eye": [(0, 0), (0.8, -0.2), (2.4, -0.2), (3.0, 0)],
            "brow": [(0, 0), (0.8, 0.25), (2.4, 0.2), (3.2, 0)],
            "breath": [(0, 0), (0.8, 0.35), (2.2, -0.35), (3.2, 0)]]),
        .downcast: Keyed(dur: 2.6, tracks: [
            "eyeBallX": [(0, 0), (0.25, 0.6), (2.0, 0.55), (2.4, 0)],
            "eyeBallY": [(0, 0), (0.25, -0.7), (2.0, -0.65), (2.4, 0)],
            "angleX": [(0, 0), (0.6, 7), (2.0, 6), (2.6, 0)],
            "angleY": [(0, 0), (0.6, -6), (2.0, -5), (2.6, 0)],
            "angleZ": [(0, 0), (0.7, -3), (2.0, -2), (2.6, 0)],
            "eye": [(0, 0), (0.3, -0.15), (2.0, -0.15), (2.4, 0)]]),
        .huff: Keyed(dur: 2.2, tracks: [
            "angleX": [(0, 0), (0.22, -12.5), (1.3, -11.5), (1.9, 0)],
            "angleY": [(0, 0), (0.22, 4), (1.3, 3), (1.9, 0)],
            "angleZ": [(0, 0), (0.25, 4), (1.3, 3), (1.9, 0)],
            "bodyX": [(0, 0), (0.5, -2), (1.4, -1.5), (2.2, 0)],
            "eyeBallX": [(0, 0), (0.12, -0.6), (1.0, -0.55), (1.25, 0.3), (1.6, 0.2), (2.0, 0)],
            "eye": [(0, 0), (0.15, -0.3), (1.3, -0.25), (1.8, 0)]]),
        .glare: Keyed(dur: 2.0, tracks: [
            "angleY": [(0, 0), (0.3, -6), (1.5, -5), (2.0, 0)],
            "eyeBallY": [(0, 0), (0.2, 0.35), (1.5, 0.3), (1.9, 0)],
            "brow": [(0, 0), (0.25, -0.5), (1.5, -0.45), (2.0, 0)],
            "eye": [(0, 0), (0.25, -0.2), (1.5, -0.2), (1.9, 0)],
            "angleZ": [(0, 0), (0.3, 2), (1.5, 2), (2.0, 0)]]),
        .ponder: Keyed(dur: 2.4, tracks: [
            "eyeBallX": [(0, 0), (0.25, -0.55), (1.7, -0.5), (2.0, 0)],
            "eyeBallY": [(0, 0), (0.25, 0.55), (1.7, 0.5), (2.0, 0)],
            "angleX": [(0, 0), (0.6, -7), (1.7, -6), (2.3, 0)],
            "angleY": [(0, 0), (0.6, 5), (1.7, 4), (2.3, 0)],
            "angleZ": [(0, 0), (0.7, 6), (1.7, 5), (2.4, 0)],
            "brow": [(0, 0), (0.5, 0.3), (1.7, 0.25), (2.3, 0)]]),
        .bounce: Keyed(dur: 0.9, tracks: [
            "y": [(0, 0), (0.1, -0.01), (0.3, 0.026), (0.5, 0), (0.58, -0.006), (0.72, 0)],
            "angleY": [(0, 0), (0.1, -2), (0.3, 5), (0.55, -1), (0.85, 0)],
            "angleZ": [(0, 0), (0.3, 3), (0.85, 0)]]),
        .tremble: Keyed(dur: 1.6, tracks: [
            "angleZ": shiver(1.6, 9, 2),
            "bodyX": shiver(1.6, 9, 1.2, 0.5),
            "angleX": shiver(1.6, 7, 1.5, 0.25),
            "angleY": [(0, 0), (0.2, -3), (1.2, -3), (1.6, 0)],
            "brow": [(0, 0), (0.2, 0.35), (1.2, 0.3), (1.6, 0)]]),
        .sigh: Keyed(dur: 2.6, tracks: [
            "breath": [(0, 0), (0.6, 0.6), (1.0, 0.6), (2.2, -0.5), (2.6, 0)],
            "angleY": [(0, 0), (0.6, 3), (1.0, 3), (1.9, -7), (2.6, 0)],
            "eye": [(0, 0), (1.0, 0), (1.5, -0.45), (2.2, -0.4), (2.6, 0)],
            "brow": [(0, 0), (1.2, 0.3), (2.2, 0.25), (2.6, 0)],
            "angleZ": [(0, 0), (1.6, 3), (2.6, 0)],
            "y": [(0, 0), (0.6, 0.003), (1.9, -0.006), (2.6, 0)]]),
        .bow: Keyed(dur: 2.0, wholeEye: true, tracks: [
            "angleY": [(0, 0), (0.4, -13), (0.55, -14), (1.0, -14), (1.15, -13), (1.6, 0)],
            "y": [(0, 0), (0.45, -0.012), (1.1, -0.012), (1.6, 0)],
            "eye": [(0, 0), (0.35, -1), (1.2, -1), (1.5, 0)]]),
        .laugh: Keyed(dur: 1.8, tracks: [
            "angleY": [(0, 0), (0.2, 6), (0.35, 3), (0.5, 6), (0.65, 3), (0.8, 5), (0.95, 2), (1.4, 1), (1.8, 0)],
            "y": [(0, 0), (0.2, 0.006), (0.35, -0.003), (0.5, 0.006), (0.65, -0.003), (0.8, 0.004), (1.0, 0)],
            "eye": [(0, 0), (0.15, -0.55), (1.3, -0.5), (1.7, 0)],
            "angleZ": [(0, 0), (0.3, 5), (1.3, 4), (1.8, 0)],
            "bodyZ": [(0, 0), (0.3, 1.5), (1.3, 1), (1.8, 0)],
            "brow": [(0, 0), (0.2, 0.2), (1.3, 0.15), (1.8, 0)]]),
        .lookAway: Keyed(dur: 2.4, tracks: [
            "eyeBallX": [(0, 0), (0.15, 0.6), (1.8, 0.58), (2.2, 0)],
            "eyeBallY": [(0, 0), (0.15, -0.15), (1.8, -0.1), (2.2, 0)],
            "angleX": [(0, 0), (0.5, 7), (1.8, 6), (2.4, 0)],
            "angleZ": [(0, 0), (0.5, -2), (1.8, -2), (2.4, 0)]]),
        .approach: Keyed(dur: 2.4, tracks: [
            "s": [(0, 0), (0.5, 0.05), (1.7, 0.048), (2.4, 0)],
            "angleY": [(0, 0), (0.5, -3), (1.7, -2), (2.4, 0)],
            "angleZ": [(0, 0), (0.6, 3), (1.7, 2), (2.4, 0)],
            "brow": [(0, 0), (0.5, 0.2), (1.7, 0.15), (2.4, 0)]]),
        .stepBack: Keyed(dur: 2.4, tracks: [
            "s": [(0, 0), (0.35, -0.05), (1.7, -0.045), (2.4, 0)],
            "angleY": [(0, 0), (0.3, 5), (1.7, 4), (2.4, 0)],
            "angleZ": [(0, 0), (0.4, -3), (1.7, -2), (2.4, 0)],
            "brow": [(0, 0), (0.25, 0.5), (1.7, 0.4), (2.4, 0)]]),
        .squint: Keyed(dur: 2.2, tracks: [
            "eye": [(0, 0), (0.3, -0.5), (1.7, -0.5), (2.2, 0)],
            "brow": [(0, 0), (0.3, -0.4), (1.7, -0.35), (2.2, 0)],
            "angleY": [(0, 0), (0.4, -3), (1.7, -3), (2.2, 0)],
            "angleZ": [(0, 0), (0.4, 3), (1.7, 3), (2.2, 0)]]),
        .closeEyes: Keyed(dur: 2.4, wholeEye: true, tracks: [
            "eye": [(0, 0), (0.25, -1), (1.8, -1), (2.1, 0)],
            "angleY": [(0, 0), (0.4, -4), (1.8, -3), (2.4, 0)],
            "angleZ": [(0, 0), (0.5, 4), (1.8, 3), (2.4, 0)],
            "breath": [(0, 0), (0.6, 0.4), (1.8, -0.3), (2.4, 0)]]),
        .wink: Keyed(dur: 1.05, wholeEye: true, usesFace: true, tracks: [
            "eyeL": [(0, 0), (0.075, -1), (0.58, -1), (0.68, 0)],
            "browL": [(0, 0), (0.12, -0.22), (0.58, -0.2), (0.85, 0)],
            "browR": [(0, 0), (0.14, 0.35), (0.6, 0.32), (0.9, 0)],
            "angleZ": [(0, 0), (0.22, 8), (0.65, 7), (1.05, 0)],
            "angleX": [(0, 0), (0.22, 4), (0.65, 3.5), (1.05, 0)],
            "angleY": [(0, 0), (0.2, 3), (0.65, 2.5), (1.05, 0)],
            "bodyZ": [(0, 0), (0.28, 1.8), (0.68, 1.5), (1.05, 0)]]),
        .smug: Keyed(dur: 2.0, usesFace: true, tracks: [
            "eyeL": [(0, 0), (0.22, -0.34), (1.55, -0.32), (2.0, 0)],
            "eyeR": [(0, 0), (0.22, -0.22), (1.55, -0.2), (2.0, 0)],
            "browL": [(0, 0), (0.2, -0.22), (1.55, -0.18), (2.0, 0)],
            "browR": [(0, 0), (0.2, 0.55), (1.55, 0.48), (2.0, 0)],
            "angleY": [(0, 0), (0.28, 5), (1.5, 4), (2.0, 0)],
            "angleZ": [(0, 0), (0.32, -5), (1.5, -4), (2.0, 0)],
            "angleX": [(0, 0), (0.3, 5), (1.5, 4), (2.0, 0)],
            "eyeBallX": [(0, 0), (0.2, -0.28), (1.5, -0.22), (1.9, 0)]]),
        .skeptical: Keyed(dur: 2.0, usesFace: true, tracks: [
            "eyeL": [(0, 0), (0.22, -0.4), (1.55, -0.38), (2.0, 0)],
            "eyeR": [(0, 0), (0.22, -0.14), (1.55, -0.12), (2.0, 0)],
            "browL": [(0, 0), (0.2, -0.45), (1.55, -0.4), (2.0, 0)],
            "browR": [(0, 0), (0.2, 0.48), (1.55, 0.42), (2.0, 0)],
            "angleZ": [(0, 0), (0.3, 6), (1.5, 5), (2.0, 0)],
            "angleX": [(0, 0), (0.3, -5), (1.5, -4), (2.0, 0)],
            "eyeBallX": [(0, 0), (0.18, 0.45), (1.55, 0.4), (1.9, 0)]]),
        .gasp: Keyed(dur: 1.35, usesFace: true, tracks: [
            "brow": [(0, 0), (0.09, 0.85), (0.75, 0.7), (1.3, 0)],
            "mouthOpen": [(0, 0), (0.09, 0.42), (0.65, 0.34), (1.15, 0)],
            "vowel": [(0, 0), (0.08, -0.85), (0.75, -0.8), (1.2, 0)],
            "angleY": [(0, 0), (0.1, 7), (0.6, 5), (1.3, 0)],
            "angleZ": [(0, 0), (0.12, -3.5), (0.65, -2.5), (1.3, 0)],
            "y": [(0, 0), (0.09, 0.008), (0.45, 0.004), (0.95, 0)]]),
        .flinch: Keyed(dur: 0.95, wholeEye: true, usesFace: true, tracks: [
            "eye": [(0, 0), (0.05, -1), (0.36, -1), (0.46, 0)],
            "brow": [(0, 0), (0.06, -0.55), (0.38, -0.45), (0.75, 0)],
            "mouthOpen": [(0, 0), (0.06, 0.28), (0.36, 0.22), (0.65, 0)],
            "vowel": [(0, 0), (0.06, -0.75), (0.4, -0.65), (0.7, 0)],
            "angleY": [(0, 0), (0.07, -9), (0.3, -7), (0.72, 2), (0.95, 0)],
            "angleZ": [(0, 0), (0.08, 9), (0.35, 7), (0.9, 0)],
            "bodyZ": [(0, 0), (0.1, 2.5), (0.38, 1.8), (0.92, 0)],
            "y": [(0, 0), (0.08, -0.022), (0.34, -0.014), (0.8, 0)]]),
]

/// the idle's gaze limit: an ellipse through 0.78 aside and 0.55 up / down, past which the lids cut the iris
private let gazeCap = (x: 0.78, y: 0.55)

/// add a keyed move's gaze (ax, ay) to where the eyes look in P, as far as the idle's ellipse, or as far as they already
/// look when that is further. Only the move's share is cut, so with none P is unchanged
public func addGaze(_ P: inout Params, _ ax: Double, _ ay: Double) {
    if ax == 0 && ay == 0 { return }
    let cx = gazeCap.x, cy = gazeCap.y, bx = P.eyeBallX, by = P.eyeBallY
    let L2 = max(1, (bx / cx) * (bx / cx) + (by / cy) * (by / cy))
    func e2(_ s: Double) -> Double { let u = (bx + s * ax) / cx, v = (by + s * ay) / cy; return u * u + v * v }
    var s = 1.0
    if e2(1) > L2 {
        let A = (ax / cx) * (ax / cx) + (ay / cy) * (ay / cy), B = 2 * ((bx * ax) / (cx * cx) + (by * ay) / (cy * cy)), C = e2(0) - L2
        s = max(0, min(1, (-B + max(0, B * B - 4 * A * C).squareRoot()) / (2 * A)))
    }
    P.eyeBallX = max(-1, min(1, bx + s * ax)); P.eyeBallY = max(-1, min(1, by + s * ay))
}

/// short moves on top of whatever drives the character, each a curve or keyed tracks of parameter offsets that fades in
/// and out (runtime/actions.ts). The five curves are tuned so each reads as its button says:
///  - nod: the head dips down twice (22° then 10°: the original's 11° moved the face ~6 px, hard to see)
///  - shake: the head turns side to side (21°) while the torso stays put
///  - tilt: the head tilts on the neck while the torso stays put
///  - hop: a crouch, then up; a half-body character (cut off at the bottom edge, which must never lift into view) springs
///    toward the viewer instead (a quick swell of its size), so the jump shows; a full-body one lands with a dip
///  - shy: looks down and away, with the model's own shy face where it has one
/// The rig turns and leans the torso with the head (rig.body.yaw / roll); for a LivLiv model the shares come in
/// bodyYawShare / bodyRollShare and the moves that are the head's alone cancel them
public final class ActionPlayer {
    private var playing: [(id: ActionID, t: Double, out: Double, strength: Double, side: Double)] = []
    public var away = false
    /// the share of the head's turn (angleX) and tilt (angleZ) the torso follows: rig.body.yaw / roll x tuning.turn
    public var bodyYawShare = 0.0
    public var bodyRollShare = 0.0
    /// the picture is cut off at its bottom edge (half-body): it cannot move up
    public var halfBody = false
    /// the character stands on a ground line (a full-body model): the hop lands with a dip, a keyed move only dips
    public var grounded = false
    /// the character is talking this frame: a move's mouthOpen / vowel give way to the lip sync until a moment of quiet
    public var speaking = false
    private var quiet = 1.0
    public private(set) var awayW = 0.0
    /// how strongly a live-face move (wink, flinch, gasp, smug, skeptical) ducks the 2D overlay expressions (0..1)
    public private(set) var faceW = 0.0
    /// the picture's vertical move (share of its height, up) and scale
    public private(set) var y = 0.0
    public private(set) var s = 1.0
    /// the keyed moves' gaze this frame, a share of update()'s eyeBallX / eyeBallY (addGaze keeps it in the idle's ellipse)
    public private(set) var gaze = (x: 0.0, y: 0.0)
    /// expressions an action shows while it plays (by standard expression id)
    public private(set) var expr: [String: Double] = [:]
    /// random sides for the keyed moves (a seed makes them repeatable)
    private var rng: SplitMix

    private static func dur(_ id: ActionID) -> Double {
        switch id {
        case .nod: return 1.0; case .shake: return 1.05; case .tilt: return 1.8; case .hop: return 0.65; case .shy: return 2.4
        default: return keyedMoves[id]?.dur ?? 1
        }
    }
    private static func envelope(_ t: Double, _ d: Double) -> Double { smooth(0, 0.18, t) * (1 - smooth(d - 0.22, d, t)) }

    private func curve(_ id: ActionID, _ t: Double) -> (ParamOffsets, Double, Double, [String: Double]) {
        let d = Self.dur(id), e = Self.envelope(t, d)
        var o: ParamOffsets = [:]
        var y = 0.0, sc = 1.0
        var ex: [String: Double] = [:]
        switch id {
        case .nod:
            // down (angleY < 0), back, a smaller second dip
            o[.angleY] = -(t < 0.45 ? 22 * sin(.pi * t / 0.45) : 10 * sin(.pi * min(t - 0.45, 0.42) / 0.42)) * e
            o[.eyeBallY] = -0.15 * e
        case .shake:
            o[.angleX] = 21 * sin(2 * .pi * t / 0.5) * e
            o[.bodyX] = -o[.angleX]! * bodyYawShare
        case .tilt:
            o[.angleZ] = 11 * e; o[.angleX] = 3 * e; o[.angleY] = 2 * e
        case .hop:
            if halfBody {
                y = t < 0.2 ? -0.02 * sin(.pi * t / 0.2) : 0
                sc = t > 0.15 && t < 0.6 ? 1 + 0.045 * sin(.pi * (t - 0.15) / 0.45) : 1
            } else {
                y = t < 0.2 ? -0.025 * sin(.pi * t / 0.2) : t < 0.6 ? 0.04 * sin(.pi * (t - 0.2) / 0.4)
                    : grounded ? -0.012 * sin(.pi * min(t - 0.6, 0.05) / 0.05) : 0
            }
            o[.angleY] = t > 0.2 && t < 0.6 ? 5 * sin(.pi * (t - 0.2) / 0.4) * e : 0
        case .shy:
            o[.angleY] = -12 * e; o[.angleX] = 9 * e; o[.angleZ] = -4 * e; o[.eyeBallX] = 0.7 * e; o[.eyeBallY] = -0.5 * e
            ex["shy"] = e
        default: break
        }
        // the head's tilt is the head's: the torso does not lean with it
        if let z = o[.angleZ], bodyRollShare != 0 { o[.bodyZ, default: 0] -= z * bodyRollShare }
        return (o, y, sc, ex)
    }

    private static let mirrored: Set<String> = ["angleX", "angleZ", "bodyX", "bodyZ", "eyeBallX"]

    /// a keyed move's offsets at t seconds into it, on its side
    private func keyed(_ K: Keyed, _ t: Double, _ side: Double) -> (o: ParamOffsets, y: Double, eye: Double, eyeL: Double, eyeR: Double, s: Double, mouth: Double, vowel: Double) {
        var o: ParamOffsets = [:]
        var y = 0.0, eye = 0.0, eyeL = 0.0, eyeR = 0.0, s = 0.0, mouth = 0.0, vowel = 0.0
        func c1(_ v: Double) -> Double { max(-1, min(1, v)) }
        for (k, tr) in K.tracks {
            let v = sampleTrack(tr, t) * (Self.mirrored.contains(k) ? side : 1)
            switch k {
            case "y": y = grounded ? min(0, v) : v
            case "s": s = v
            case "brow": o[.browLY] = c1(v); o[.browRY] = c1(v)
            case "browL": if side < 0 { o[.browRY] = c1(v) } else { o[.browLY] = c1(v) }
            case "browR": if side < 0 { o[.browLY] = c1(v) } else { o[.browRY] = c1(v) }
            case "eye": eye = c1(v)
            case "eyeL": if side < 0 { eyeR = c1(v) } else { eyeL = c1(v) }
            case "eyeR": if side < 0 { eyeL = c1(v) } else { eyeR = c1(v) }
            case "mouthOpen": mouth = max(0, min(1, v))
            case "vowel": vowel = c1(v)
            default: if let pk = ParamKey(rawValue: k) { o[pk] = v }
            }
        }
        return (o, y, eye, eyeL, eyeR, s, mouth, vowel)
    }

    public init(seed: UInt64 = UInt64.random(in: 0...UInt64.max)) { rng = SplitMix(seed: seed) }

    /// play a move (strength 0..1 scales it); pressed again, the running one fades out as the new one starts
    public func play(_ id: ActionID, strength: Double = 1) {
        for i in playing.indices where playing[i].id == id && playing[i].out < 0 { playing[i].out = 0 }
        playing.append((id, 0, -1, strength.isFinite ? max(0, min(1, strength)) : 1, id.isKeyed && rng.unit() < 0.5 ? -1 : 1))
    }
    public var busy: Bool { !playing.isEmpty || awayW > 0 }

    public func update(_ dt: Double) -> ParamOffsets {
        var o: ParamOffsets = [:]
        y = 0; s = 1; expr = [:]; gaze = (0, 0)
        quiet = speaking ? 0 : min(1, quiet + dt / 0.3)
        let mouthK = smooth(0.5, 1, quiet)
        var wantFace = 0.0
        for i in playing.indices {
            playing[i].t += dt
            if playing[i].out >= 0 { playing[i].out += dt }
            let p = playing[i], d = Self.dur(p.id)
            let fade = p.out < 0 ? 1 : 1 - smooth(0, 0.15, p.out), f = p.strength * fade
            if let K = keyedMoves[p.id] {
                let m = keyed(K, min(p.t, d), p.side)
                for (k, v) in m.o where v != 0 { o[k, default: 0] += v * f }
                // the head's tilt is the head's (as the curves'): the torso leans only by its own bodyZ track
                if let z = m.o[.angleZ], bodyRollShare != 0 { o[.bodyZ, default: 0] -= z * bodyRollShare * f }
                y += m.y * f
                if m.s != 0 { s += m.s * f }
                gaze.x += (m.o[.eyeBallX] ?? 0) * f; gaze.y += (m.o[.eyeBallY] ?? 0) * f
                if K.usesFace { wantFace = max(wantFace, smooth(0, 0.05, p.t) * (1 - smooth(d - 0.16, d, p.t)) * fade) }
                let es = K.wholeEye ? fade : f
                if m.eye != 0 { o[.eyeLOpen, default: 0] += m.eye * es; o[.eyeROpen, default: 0] += m.eye * es }
                if m.eyeL != 0 { o[.eyeLOpen, default: 0] += m.eyeL * es }
                if m.eyeR != 0 { o[.eyeROpen, default: 0] += m.eyeR * es }
                if mouthK > 0 {
                    if m.mouth != 0 { o[.mouthOpen, default: 0] += m.mouth * f * mouthK }
                    if m.vowel != 0 { o[.vowel, default: 0] += m.vowel * f * mouthK }
                }
            } else {
                let (off, my, ms, ex) = curve(p.id, min(p.t, d))
                for (k, v) in off { o[k, default: 0] += v * f }
                y += my * f
                s *= 1 + (ms - 1) * f
                for (k, v) in ex { expr[k] = max(expr[k] ?? 0, v * f) }
            }
        }
        playing.removeAll { !($0.t < Self.dur($0.id) && $0.out < 0.15) }
        awayW += ((away ? 1 : 0) - awayW) * min(1, dt * (away ? 2.2 : 4))
        if awayW < 0.002 && !away { awayW = 0 }
        faceW += (wantFace - faceW) * min(1, dt * (wantFace > faceW ? 24 : 10))
        if faceW < 0.002 && wantFace == 0 { faceW = 0 }
        return o
    }

    /// the away pose at time t: eyes closed, head down and a little to one side, a slow breath
    public func awayPose(_ t: Double) -> ParamOffsets {
        [.eyeLOpen: 0, .eyeROpen: 0, .angleY: -14, .angleZ: 5, .angleX: 0, .mouthOpen: 0, .smile: 0, .eyeBallX: 0, .eyeBallY: -0.3,
         .breath: 0.5 + 0.5 * sin(t * 1.15)]
    }
}
