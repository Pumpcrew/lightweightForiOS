// LivLiv puppet runtime (runtime/puppet.ts), without the GPU: loads a LivLiv model (layers + anchors) and animates it
// with the automatic rig. Each frame it moves every layer's mesh (`out`) and says what to draw, in which order, with
// which texture, opacity, stencil and mask (`frame(width:height:)`); a renderer (LivLivKit's Metal one) only executes it.
//
// Rig summary (procedural, derived from anchors written by the pipeline):
//  - head layers sit on a paraboloid "head bulge"; yaw/pitch rotate it and per-layer depth adds parallax
//  - hair is skinned between head and body by height and driven by a two-segment spring chain
//  - eyes: blank-white eye patch squashes onto the lid line over the closed patch; the iris slides inside the whites
//  - mouth: closed -> half -> open frames by loudness, and round / wide frames by the voice's vowel
//  - brows: local lift of every head layer but the irises (one field), or of the `brows` layer alone
//  - body: lags the head turn / tilt, breathes, optional chest spring
import Foundation

// MARK: - Constants

private let mouthAt = (0.12, 0.5), mouthHyst = 0.04, mouthHold = 0.055
private let neckShadow = 0.3
private let vowelIn = 0.65, vowelOut = 0.35
private let talkLatch = 0.4
private let sideAt = (0.5, 0.85)

@inline(__always) private func interp(_ xs: [Double], _ ys: [Double], _ x: Double) -> Double {
    if x <= xs[0] { return ys[0] }
    for i in 1..<xs.count where x <= xs[i] { return ys[i - 1] + ((ys[i] - ys[i - 1]) * (x - xs[i - 1])) / (xs[i] - xs[i - 1]) }
    return ys[ys.count - 1]
}
@inline(__always) private func browWx(_ b: [Double], _ x: Double) -> Double { 1 - smooth(0, (b[2] - b[0]) * 0.45, max(b[0] - x, x - b[2], 0)) }
@inline(__always) private func browUp(_ b: [Double]) -> Double { (b[3] - b[1]) * 1.6 + 6 }

/// brow lift weight at (x, y): fading out above the brow box, full down to the brow's lowest pixel in this column and
/// gone at the lash's highest
private func browWeight(_ b: [Double], _ line: BrowLine, _ x: Double, _ y: Double) -> Double {
    if y < b[1] { return browWx(b, x) * (1 - smooth(0, browUp(b), b[1] - y)) }
    let bot = interp(line.x, line.bottom, x)
    return y <= bot ? browWx(b, x) : browWx(b, x) * (1 - smooth(bot, interp(line.x, line.lid, x), y))
}

/// how far the brows may move (model px) before the mesh folds. Both brows share the smaller limit
private func browLimits(_ A: Anchors, _ amp: Double) -> (Double, Double) {
    var up = amp, down = amp, any = false
    for (side, b) in (A.brows ?? []).enumerated() {
        guard let b, let lines = A.browLines, side < lines.count, let line = lines[side] else { continue }
        any = true
        up = min(up, 0.6 * browUp(b))
        for (k, x) in line.x.enumerated() where k < line.lid.count && k < line.bottom.count {
            down = min(down, (0.6 * (line.lid[k] - line.bottom[k])) / max(1e-3, browWx(b, x)))
        }
    }
    return any ? (up, down) : (0, 0)
}

/// an eye highlight's scale at time t: a slow 3 % breath and, about every 5 s, a 0.35 s sparkle up to 12 %
private func twinkle(_ t: Double) -> Double {
    let k = (t / 5.3).rounded(.down)
    let km = (k * 7919).truncatingRemainder(dividingBy: 13)
    let u = t - k * 5.3 - km / 13 * 3.5
    let spark = u > 0 && u < 0.35 ? sin((u / 0.35) * .pi) : 0
    return 1 + 0.03 * sin(t * 2.1) + 0.12 * spark
}

/// lidCurve's models: front-view anime and painterly characters, whose closed eye is a drawn row of lashes
public func lidCurveFits(_ m: ModelDef) -> Bool {
    guard let p = m.profile else { return false }
    return (p.id == "anime_half" || p.id == "painterly") && p.facing == "front" && p.glasses != true && !m.layers.contains { $0.id == "glasses" }
}

// MARK: - Per layer and chain state

/// a layer's images as decoded, for what the rig measures in them when it loads
public struct LayerImages: Sendable {
    public var main: RGBAImage
    public var frames: [RGBAImage]
    public var mask: RGBAImage?
    public var talk: RGBAImage?
    public var brows: RGBAImage?
    public init(main: RGBAImage, frames: [RGBAImage] = [], mask: RGBAImage? = nil, talk: RGBAImage? = nil, brows: RGBAImage? = nil) {
        self.main = main; self.frames = frames; self.mask = mask; self.talk = talk; self.brows = brows
    }
}

/// per vertex and bone (n x B, flat): the chain, the segment its nearest point lies on, how far along it, the vertex's
/// offset from that point, and its weight
struct Skin {
    var B: Int
    var c: [Int], seg: [Int]
    var t: [Double], ux: [Double], uy: [Double], w: [Double]
    var sum: [Double]
}

final class ChainRun {
    let def: ChainDef
    var R: [Double], p: [Double], q: [Double], len: [Double], s: [Double]
    var disp: [Double], beta: [Double]
    var W = (0.0, 0.0), V = (0.0, 0.0), acc = (0.0, 0.0)
    var rho = 0.0
    var started = false
    let phase: Double
    var moving = false

    init(_ def: ChainDef) {
        self.def = def
        let m = def.points.count
        R = def.points.flatMap { [$0[0], $0[1]] }
        p = R; q = R
        len = [Double](repeating: 0, count: m); s = [Double](repeating: 0, count: m)
        for j in 1..<max(1, m) { len[j] = hypot(R[2 * j] - R[2 * j - 2], R[2 * j + 1] - R[2 * j - 1]); s[j] = s[j - 1] + len[j] }
        let total = s[m - 1] == 0 ? 1 : s[m - 1]
        for j in 1..<max(1, m) { s[j] /= total }
        var h = 0
        for ch in def.id.utf16 { h = (h * 31 + Int(ch)) % 997 }
        phase = Double(h) / 997 * 2 * .pi
        disp = [Double](repeating: 0, count: 2 * m); beta = [Double](repeating: 0, count: m)
    }
}


public final class PuppetLayer {
    public let def: LayerDef
    public let index: Int
    /// the mesh at rest and as moved this frame (model px, x y pairs), its triangles and texture coordinates
    public let rest: [Float]
    public internal(set) var out: [Float]
    public let tri: [UInt32]
    public let uv: [Float]
    public let frameCount: Int
    public let hasMask: Bool, hasTalk: Bool, hasBrowTex: Bool
    /// the brows an expression drew, moved with the bangs where they lie over them (drawn from outB)
    public internal(set) var outB: [Float]?

    var wHead: [Float], wPhys1: [Float], wPhys2: [Float], wSway: [Float], dep: [Float], wFront: [Float]
    /// long hair resting on the body: how much of the head's motion it gives up (tuning.hairRest scales it)
    var wHold: [Float]?
    var wBrow: [Float], browSide: [Int8], browU: [Float], wJaw: [Float], browCap: [Float]
    var wNeck: [Float]?, wTwist: [Float]?
    var fol: [Float]?, folB: [Float]?, alt: [Float]?
    var stencilRef = 0
    var pivY: [Float]?
    var pivC: Double?
    var soft = 0.0
    var maskCh = -1
    /// a shine_* layer's sibling iris (its half-blink drop and soft mask go with it)
    weak var irisRef: PuppetLayer?
    /// a smile patch's eye zones (two boxes as centre, half size in its uv): its own eyes switch on their own
    var eyeZone: [Float]?
    var kf: [[Float]?]?
    var skin: Skin?, altSkin: Skin?
    /// the soft parts' fields over this layer: part index, its vertices, and what each keeps at rest (vertexData)
    var inParts: [(k: Int, i: [Int32], d: [Float])]?

    init(def: LayerDef, index: Int, rest: [Float], tri: [UInt32], uv: [Float], frameCount: Int, hasMask: Bool, hasTalk: Bool, hasBrowTex: Bool) {
        self.def = def; self.index = index; self.rest = rest; self.out = rest; self.tri = tri; self.uv = uv
        self.frameCount = frameCount; self.hasMask = hasMask; self.hasTalk = hasTalk; self.hasBrowTex = hasBrowTex
        let n = rest.count / 2
        wHead = [Float](repeating: 0, count: n); wPhys1 = wHead; wPhys2 = wHead; wSway = wHead; dep = wHead; wFront = wHead
        wBrow = wHead; browSide = [Int8](repeating: -1, count: n); browU = wHead; wJaw = wHead; browCap = [Float](repeating: .infinity, count: n)
    }
}

// MARK: - What to draw

public struct DrawCommand: Sendable {
    public enum Texture: Sendable, Equatable { case main, frame(Int), mask, talk, browTex }
    public enum Vertices: Sendable { case out, outB, custom([Float]) }
    public enum Stencil: Sendable, Equatable { case none, write(UInt8), test(UInt8) }
    public var layer: Int
    public var texture: Texture
    public var alpha: Float
    public var vertices: Vertices
    /// fragments below this alpha are discarded (the stencil's cut)
    public var cut: Float
    /// 0: a layer; 2: an iris times its whites in the mask texture (channel `maskChannel`), from the stencil's 0.5 cut
    /// (soft 0) to their alpha (soft 1)
    /// 3: the bangs' shadow; 4: the hair's ring of light; 5: far-side turn shading; 6: the eye socket's shadow; 7: a
    /// smile patch whose eyes switch on their own (eyes, zone)
    public var mode: Int32
    public var maskChannel: Int
    public var soft: Float
    public var stencil: Stencil
    /// normal: premultiplied over (ONE, ONE_MINUS_SRC_ALPHA); multiply: the colour times (1 - src), alpha kept
    /// (ZERO, ONE_MINUS_SRC_COLOR / ZERO, ONE); glow: src times the canvas's alpha added, alpha kept (DST_ALPHA, ONE / ZERO, ONE)
    public enum Blend: Sendable, Equatable { case normal, multiply, glow }
    public var blend: Blend = .normal
    /// modes 4-6: the light (model px)
    public var light: SIMD4<Float> = .zero
    /// mode 7: the eye zones (centre, half size in the layer's uv, each eye) and how opaque they are drawn
    public var eyesL: SIMD4<Float> = .zero, eyesR: SIMD4<Float> = .zero
    public var zone: Float = 0
}

public struct PuppetFrame: Sendable {
    /// clip space = model px * (sx, sy) + (ox, oy), then y negated (the original's vertex shader)
    public var sx: Float, sy: Float, ox: Float, oy: Float
    /// the whites of each eye whose iris sits off it, drawn first into a channel each of the mask texture
    public var maskEyes: [(layer: Int, channel: Int)]
    public var commands: [DrawCommand]
}

// MARK: - The puppet

public final class Puppet {
    public private(set) var model: ModelDef?
    public private(set) var layers: [PuppetLayer] = []
    var byId: [String: PuppetLayer] = [:]
    public var params = Params()
    var chains: [String: [Spring2]] = ["front": [Spring2(), Spring2()], "back": [Spring2(), Spring2()], "side": [Spring2(), Spring2()]]
    /// the hair wave's L/R springs and the eyes' jelly (Dynamics.swift)
    var hairField = HairFieldState()
    var jelly = (L: EyeJelly(), R: EyeJelly())
    /// the long hair's swing below the shoulders, where the hair ends, where the body lies (blurred) and which hair hangs
    var sway = SwayState()
    var swayBottom = 0.0
    var bodyCover: CoverField?
    var hairHang: Hang?
    /// the bangs (the largest hair_front layer): their shadow and ring of light
    weak var bangs: PuppetLayer?
    public private(set) var bangsDepth = 0.0
    /// a full-body model (anchors.body): its measures, its springs (hips, hem) and its pose's memo
    public private(set) var fb: FullBody?
    var fbm = (hs: 0.0, hv: 0.0, tilt: 0.0, tanTilt: 0.0, hem: 0.0, hemV: 0.0, breath: 0.0)
    private var pv = (roll: Double.nan, yaw: 0.0, cr: 0.0, dp: 0.0, mx: 0.0, hs: 0.0, tilt: 0.0,
                      aw: 0.0, cw: 1.0, sw: 0.0, aa: 0.0, ca: 1.0, sa: 0.0, x: 0.0, y: 0.0, dip: 0.0)
    private var fbParts = false
    private enum HemMode { case none, merged, split }
    private var fbHemMode = HemMode.none
    private var fbSkirtTop: Double?
    private var hasSplitSkirt = false
    /// a full-body model's crouch and talking dip (shares of its height)
    var crouch = 0.0, dip = 0.0
    /// how much of the idle hip sway a full-body model does (0..1)
    public var fbIdle = 1.0
    /// what the camera fits on a full-body model with a frame: the head-chest frame, down to the knees, or the whole figure
    public var fit = Fit.frame
    /// the share of move.s an action asks for (approach, stepBack): kept from pushing the figure's top out of view
    var actS = 1.0
    /// the effects this frame draws (none while keyforms are measured)
    public private(set) var fx = Effects.none
    /// the effects may be drawn (a hot device turns them off: each is an extra pass over a layer)
    public var effectsEnabled = true
    /// toggle slots, brow style, the eyelash spring, the eyelids' mode
    public private(set) var toggleStore = ToggleStore()
    private var browStyleValue: BrowStyle?
    private var lashSpring = LashSpring()
    private var lidCurveActive = false
    private var openShut = false
    /// the blink hand-over: the open eye stays whole until it is a thin slit (eyeFade)
    public var blinkHandover = true
    /// the smile patch's own eyes (stepSmileEyes / smileEyesShown)
    private var smileEyes = 0.0, smileEyesOn = false, smileEyesDrawn = 0.0, smileEyesW = 0.0, reactSmile = 0.0
    /// the soft parts in motion (rig.parts)
    var soft: SoftRig?
    /// a seed for the soft parts' twitches and the touch reaction's draws (nil: random)
    public var partsSeed: UInt32?
    /// what a held cheek shows (nil: none)
    public var touchReaction: TouchReaction? = TouchReaction(expression: "shy", weight: 0.8, tap: 1.2)
    private var reactFaces: [ReactFace] = []
    private var pressN = 0
    private var runFace: String?, ownFace: String?
    private var reactRandom: (() -> Double)?
    private var reactIdsKey: (TouchReaction?, Int)?
    private var reactIdsValue: ReactionIds?
    /// set while the page shows the smile as an expression of its choosing / while dozing: the touch reaction keeps out
    public var smileChosen = false
    public var away = 0.0
    private var softRoll = (1.0, 0.0)
    private var kfFile: KeyformFile?
    var lastHead = (x: 0.0, y: 0.0, roll: 0.0)
    var drive = (x: 0.0, y: 0.0, vx: 0.0, vy: 0.0, ax: 0.0, ay: 0.0, started: false)
    var body = (yaw: 0.0, roll: 0.0)
    var bust = (x: 0.0, y: 0.0, vx: 0.0, vy: 0.0, px: 0.0, py: 0.0)
    public private(set) var time = 0.0
    public var zoom = 1.0
    public var panY = 0.0
    /// where the user put the character: x, y as shares of the canvas (y up), s a scale around the canvas center
    public var view = (x: 0.0, y: 0.0, s: 1.0)
    /// automatic movement on top of that (talking hops, actions)
    public var move = (x: 0.0, y: 0.0, s: 1.0)
    public private(set) var cutBottom = false
    public var physicsScale = 1.0
    public var hidden = Set<String>()
    public private(set) var tuning = Tuning()
    public private(set) var rig = Rig()
    /// expression weights by layer param name (smile lives in params)
    public var expr: [String: Double] = [:]
    public private(set) var smileShown = 0.0
    private var hairBuf = [Double](repeating: 0, count: 12)
    private var shadowVerts: [Float] = []
    var mouthFrame = 0
    var mouthW: [Double] = [1, 0, 0]
    var mouthHeld = 1.0
    var mouthAmp = 0
    var mouthShape = ""
    var vis: [String: Int] = [:]
    var frameKind = ["closed", "half", "open"]
    var frameJaw: [Double] = [0, 0, 0]
    public var procJaw = 0.015
    public var chinFollow = true
    public var chinNeck = 0.08
    public var chinNeckX = (0.2, 0.34)
    public var neckFollow = 0.2
    public var neckFollowY = 0.6
    public var neckFollowX = (0.6, 1.3)
    var talkLeft = 0.0
    public var focusHead = false
    var keys: [(param: KeyformKey.Param, value: Double, scale: Double)] = []
    private var kfPair: [Int]?
    var kfOff = false
    public var keyWeights: [Double]?
    public var masks = false
    public var lidCurve = true
    public var irisLid = true
    public var irisDrop = 0.3
    public var softIris = true
    public var irisNasal = true
    public var irisNasalNarrow = 0.7
    private var nasal: [String: Nasal] = [:]
    var chainRuns: [ChainRun] = []
    var chained: Bool { !chainRuns.isEmpty }
    public var bodyHidden = false
    public var headHidden = false
    /// the last frame's view transform: scale x / y, offset x / y in clip space, and the drawing buffer size
    public private(set) var lastView: (sx: Double, sy: Double, ox: Double, oy: Double, w: Double, h: Double) = (1, 1, 0, 0, 1, 1)

    public init() {}

    // MARK: Loading

    /// installs `model` with its layers' images. All or nothing: on a throw the puppet keeps the model before.
    /// keepMotion: the same character edited and loaded again goes on from its last frame (carryMotion)
    public func load(_ model: ModelDef, images: [LayerImages], keyforms: KeyformFile? = nil, keepMotion: Bool = false) throws {
        guard images.count == model.layers.count else { throw LivLivError(.invalid, "LivLiv: the model's images do not match its layers") }
        var texels = 0
        for im in images {
            for i in [im.main] + im.frames + [im.mask, im.talk, im.brows].compactMap({ $0 }) {
                texels += i.width * i.height
                if i.width > Limits.texture || i.height > Limits.texture || texels > Limits.texels {
                    throw LivLivError(.tooLarge, "LivLiv: this model's images are too large (\(i.width) x \(i.height): \(Limits.texture) px a side and \(Limits.texels) pixels in all at most)")
                }
            }
        }
        keepMotionFrom = keepMotion && self.model != nil ? snapshot() : nil
        build(model, images, keyforms)
        keepMotionFrom = nil
    }

    // MARK: Motion carried over

    /// what goes on from one model to the next built in its place (load(keepMotion:))
    struct MotionSnapshot {
        var chains: [String: [Spring2]]
        var runs: [String: ChainRun]
        var lastHead: (x: Double, y: Double, roll: Double)
        var drive: (x: Double, y: Double, vx: Double, vy: Double, ax: Double, ay: Double, started: Bool)
        var body: (yaw: Double, roll: Double)
        var bust: (x: Double, y: Double, vx: Double, vy: Double, px: Double, py: Double)
        var fbm: (hs: Double, hv: Double, tilt: Double, tanTilt: Double, hem: Double, hemV: Double, breath: Double)
        var sway: SwayState, crouch: Double, dip: Double
        var expr: [String: Double], smileShown: Double
        var smileEyes: Double, smileEyesOn: Bool, smileEyesDrawn: Double, smileEyesW: Double, reactSmile: Double
        var hairField: HairFieldState, jelly: (L: EyeJelly, R: EyeJelly)
        var lash: LashSpring, toggles: ToggleStore, soft: SoftRig?
        var reactFaces: [ReactFace], pressN: Int, runFace: String?, ownFace: String?
    }
    private var keepMotionFrom: MotionSnapshot?

    private func snapshot() -> MotionSnapshot {
        MotionSnapshot(chains: chains, runs: Dictionary(chainRuns.map { ($0.def.id, $0) }, uniquingKeysWith: { a, _ in a }),
                       lastHead: lastHead, drive: drive, body: body, bust: bust, fbm: fbm, sway: sway, crouch: crouch, dip: dip,
                       expr: expr, smileShown: smileShown, smileEyes: smileEyes, smileEyesOn: smileEyesOn, smileEyesDrawn: smileEyesDrawn,
                       smileEyesW: smileEyesW, reactSmile: reactSmile, hairField: hairField, jelly: jelly, lash: lashSpring,
                       toggles: toggleStore, soft: soft, reactFaces: reactFaces, pressN: pressN, runFace: runFace, ownFace: ownFace)
    }

    /// the hair springs, every swinging chain with the same id and as many joints, the torso's lag, the face's drive, the
    /// long hair's swing, a full-body figure's motion and the expressions as they show go on from the model before
    private func carryMotion(_ b: MotionSnapshot) {
        for (g, c) in b.chains where chains[g] != nil { chains[g] = c }
        for C in chainRuns {
            guard let o = b.runs[C.def.id], o.p.count == C.p.count else { continue }
            C.p = o.p; C.q = o.q; C.disp = o.disp; C.beta = o.beta
            C.W = o.W; C.V = o.V; C.acc = o.acc; C.rho = o.rho; C.started = o.started; C.moving = o.moving
        }
        lastHead = b.lastHead; drive = b.drive; body = b.body; bust = b.bust; fbm = b.fbm; sway = b.sway
        crouch = b.crouch; dip = b.dip; expr = b.expr; smileShown = b.smileShown
        smileEyes = b.smileEyes; smileEyesOn = b.smileEyesOn; smileEyesDrawn = b.smileEyesDrawn; smileEyesW = b.smileEyesW
        reactSmile = b.reactSmile; hairField = b.hairField; jelly = b.jelly
        lashSpring.carry(b.lash)
        toggleStore.carry(b.toggles)
        if let s = soft, let o = b.soft { s.carry(o, now: time, cheekGain: partsGains(tuning).cheek) }
        let cheeks = soft?.hasCheeks ?? false
        let ex = model?.expressions
        func has(_ id: String) -> Bool { ex == nil || ex!.contains { $0.id == id } }
        reactFaces = cheeks ? b.reactFaces.filter { has($0.id) } : []
        pressN = cheeks ? b.pressN : 0
        runFace = cheeks && b.runFace != nil && (ex?.contains { $0.id == b.runFace } ?? false) ? b.runFace : nil
        ownFace = cheeks ? b.ownFace : nil
        pv.roll = .nan
    }

    private func build(_ model: ModelDef, _ imgs: [LayerImages], _ keyforms: KeyformFile?) {
        let keep = keepMotionFrom
        self.model = model
        openShut = model.profile?.eyelids == "open_shut"
        // where the long hair ends (the swing's reach): the lowest hair layer's box, the drawing's bottom at most. Twin tails
        // that end at the chest swing to their tips, not to the picture's bottom edge
        let A0 = model.anchors
        let hairBoxes = model.layers.filter { ($0.group == .hair_back || $0.group == .hair_side || $0.group == .hair_inner) && $0.rigid == nil }
        swayBottom = min(A0.body != nil && A0.hairBottomY != nil ? A0.hairBottomY! : A0.bottomY,
                         hairBoxes.isEmpty ? A0.bottomY : hairBoxes.map { $0.y + $0.h }.max()!)
        // ... and where the body is (blurred): long hair over the body or between the arms and the torso swings less
        let fw0 = A0.face[2] - A0.face[0]
        if let bi = model.layers.firstIndex(where: { $0.id == "body" }) {
            bodyCover = bodyCoverOf(imgs[bi].main, model.layers[bi], model.canvas, fw0)
        } else { bodyCover = nil }
        // ... and which of it hangs from the head: a scrap of a cape left in the hair layers stays put instead of swinging off
        hairHang = hairHangOf(model, imgs.map { Optional($0) }, fw0)
        chainRuns = model.rig.chains.map(ChainRun.init)
        let mouth = model.layers.first { $0.role == "mouth" }
        let names = ["closed", "half", "open"]
        frameKind = (mouth?.frames ?? ["", "", ""]).indices.map { i in
            if let v = mouth?.visemes, i < v.count { return v[i] }
            return i < names.count ? names[i] : ""
        }
        let J = model.anchors.jaw
        frameJaw = frameKind.map { k in
            guard let J, k != "closed", k != "half" || J.open > 0 else { return 0 }
            return J[k] ?? 0
        }
        let pj = procJaw > 0 ? (model.rig.jaw ?? procJaw) : 0
        if J != nil && pj > 0 && !frameJaw.contains(where: { $0 > 0 }) {
            let fh = model.anchors.face[3] - model.anchors.face[1]
            let amt: [String: Double] = ["half": 0.45, "open": 1, "round": 0.7, "wide": 0.35]
            frameJaw = frameKind.map { pj * fh * (amt[$0] ?? 0) }
        }
        vis = [:]
        for (i, k) in frameKind.enumerated() where k == "round" || k == "wide" || k == "shut" { vis[k] = i }
        let fi = model.layers.firstIndex { $0.group == .hair_front }
        let bangs = fi.map { (img: imgs[$0].main, def: model.layers[$0]) }
        bangsDepth = bangs?.def.depth ?? 0
        var built: [PuppetLayer] = []
        for (i, L) in model.layers.enumerated() {
            let over = L.id == "brows" || L.role == "expr_brows" || L.browTex != nil
            built.append(buildLayer(L, i, imgs[i], over ? bangs : nil))
        }
        layers = built
        byId = Dictionary(layers.map { ($0.def.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.bangs = built.filter { $0.def.group == .hair_front }.reduce(nil as PuppetLayer?) { a, L in
            a == nil || L.def.w * L.def.h > a!.def.w * a!.def.h ? L : a
        }
        soft = buildSoft(model)
        // each shine_* layer goes with its sibling iris (half-blink drop and soft eye mask stay pixel-locked)
        for side in ["L", "R"] {
            guard let irisL = layers.first(where: { $0.def.role == "iris_\(side)" }) else { continue }
            for L in layers where L.def.role == "shine_\(side)" { L.irisRef = irisL }
        }
        // a smile patch's eyes switch on their own (SmileEyes) over each eye's layers, a little beyond their box
        for P in layers {
            let pd = P.def
            guard pd.role == "expr", pd.param == nil || pd.param == "smile", pd.w > 0, pd.h > 0 else { continue }
            var z = [Float](repeating: 0, count: 8)
            var any = false
            for (k, side) in ["L", "R"].enumerated() {
                var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
                for E in layers {
                    let r = E.def.roleString
                    guard r == "eye_\(side)" || r == "lid_\(side)" || r == "iris_\(side)" || r == "shine_\(side)" else { continue }
                    x0 = min(x0, E.def.x); y0 = min(y0, E.def.y); x1 = max(x1, E.def.x + E.def.w); y1 = max(y1, E.def.y + E.def.h)
                }
                if !(x1 > x0 && y1 > y0) { z[4 * k] = -9; z[4 * k + 1] = -9; z[4 * k + 2] = 1; z[4 * k + 3] = 1; continue }
                let g = 1 + SmileEyes.margin
                z[4 * k] = Float(((x0 + x1) / 2 - pd.x) / pd.w); z[4 * k + 1] = Float(((y0 + y1) / 2 - pd.y) / pd.h)
                z[4 * k + 2] = Float(((x1 - x0) / 2) * g / pd.w); z[4 * k + 3] = Float(((y1 - y0) / 2) * g / pd.h)
                any = true
            }
            if any { P.eyeZone = z }
        }
        nasal = [:]
        if let eyes = model.anchors.eyes, eyes.count >= 2 {
            let mid = eyes.reduce(0) { $0 + ($1[0] + $1[2]) / 2 } / Double(eyes.count)
            for (i, I) in model.layers.enumerated() {
                let side = (I.role ?? "").hasPrefix("iris_") ? String((I.role ?? "").dropFirst(5)) : ""
                let j = I.clip.flatMap { c in model.layers.firstIndex { $0.id == c } } ?? -1
                let mask = j >= 0 ? imgs[j].mask : nil
                guard !side.isEmpty, I.range != nil, let mask, nasal[side] == nil else { continue }
                if let n = nasalRoom(imgs[i].main, I, mask, model.layers[j], sign: mid > I.x + I.w / 2 ? 1 : -1) { nasal[side] = n }
            }
        }
        lidCurveActive = false
        if lidCurve && lidCurveFits(model) {
            for side in ["L", "R"] {
                guard let i = model.layers.firstIndex(where: { $0.role == "lid_\(side)" }), let line = closedLashLine(imgs[i].main, model.layers[i]) else { continue }
                lidCurveActive = true
                for L in layers {
                    let r = L.def.roleString
                    guard r == "eye_\(side)" || r == "iris_\(side)" || r == "shine_\(side)" else { continue }
                    var piv = [Float](repeating: 0, count: L.rest.count / 2)
                    for k in 0..<piv.count { piv[k] = Float(line(Double(L.rest[2 * k]))) }
                    L.pivY = piv
                    L.pivC = line(L.def.x + L.def.w / 2)
                }
            }
        }
        browStyleValue = sanitizeBrowStyle(model.browStyle)
        tuning = model.tuning
        // the chest spring (rig.body.bust) is off for every model: a value saved in a model is not applied
        rig = model.rig
        rig.body.bust = 0
        expr = [:]
        toggleStore = ToggleStore(model.toggles ?? [])
        lashSpring = LashSpring()
        resetMouth(); talkLeft = 0
        fb = model.anchors.body != nil ? fullBody(model.anchors, model.canvas) : nil
        hasSplitSkirt = fb != nil && layers.contains { $0.def.role == "skirt" }
        cutBottom = fb == nil && model.anchors.bottomY >= model.canvas.h - 4
        resetPhysics()
        keys = []; kfPair = nil; kfFile = nil
        if let keyforms { kfFile = keyforms; prepareKeyforms(keyforms) }
        if let keep { carryMotion(keep) }
    }

    private func buildLayer(_ L: LayerDef, _ index: Int, _ im: LayerImages, _ bangs: (img: RGBAImage, def: LayerDef)?) -> PuppetLayer {
        let model = self.model!, A = model.anchors
        let browLayer = model.layers.contains { $0.id == "brows" }
        let cell = latticeOf(model)
        let gx0 = Int((L.x / cell).rounded(.down)), gy0 = Int((L.y / cell).rounded(.down))
        let cols = Int(((L.x + L.w) / cell).rounded(.up)) - gx0, rows = Int(((L.y + L.h) / cell).rounded(.up)) - gy0
        let occ = alphaGrid([im.main] + im.frames, cols: cols, rows: rows, ox: (L.x - Double(gx0) * cell) / cell,
                            oy: (L.y - Double(gy0) * cell) / cell, w: L.w / cell, h: L.h / cell)
        var vid = [Int32](repeating: -1, count: (cols + 1) * (rows + 1))
        var pos: [Float] = [], uv: [Float] = [], idx: [UInt32] = []
        func vert(_ c: Int, _ r: Int) -> UInt32 {
            let k = r * (cols + 1) + c
            if vid[k] < 0 {
                vid[k] = Int32(pos.count / 2)
                let X = Double(gx0 + c) * cell, Y = Double(gy0 + r) * cell
                pos.append(Float(X)); pos.append(Float(Y))
                uv.append(Float((X - L.x) / L.w)); uv.append(Float((Y - L.y) / L.h))
            }
            return UInt32(vid[k])
        }
        for r in 0..<rows {
            for c in 0..<cols where occ[r * cols + c] != 0 {
                let a = vert(c, r), b = vert(c + 1, r), d = vert(c, r + 1), e = vert(c + 1, r + 1)
                idx += [a, b, d, b, e, d]
            }
        }
        let P = PuppetLayer(def: L, index: index, rest: pos, tri: idx, uv: uv, frameCount: im.frames.count,
                            hasMask: im.mask != nil, hasTalk: im.talk != nil, hasBrowTex: im.brows != nil)
        let n = pos.count / 2
        let rest = pos
        if bodyCover != nil && L.group != .head && L.group != .body { P.wHold = [Float](repeating: 0, count: n) }
        if neckFollow > 0 && L.group == .body { P.wNeck = [Float](repeating: 0, count: n) }
        let NT = model.rig.neck
        if let NT, NT.twist > 0, L.group == .body { P.wTwist = [Float](repeating: 0, count: n) }
        if let bangs, L.id == "brows" || L.role == "expr_brows" { P.fol = coverAt(im.main, L, bangs.img, bangs.def, rest, cell) }
        if let bangs, let brows = im.brows { P.folB = coverAt(brows, L, bangs.img, bangs.def, rest, cell) }
        if P.fol != nil || P.folB != nil { P.alt = [Float](repeating: 0, count: 5 * n) }
        let fw = A.face[2] - A.face[0]
        let h = A.head
        let hairTop = A.neckY - 0.1 * h.ry
        // ... and swings fully at its own tips: on a full-body model the drawing's bottom is the feet, far below them
        let hairLen = max(1, (A.body != nil && A.hairBottomY != nil ? A.hairBottomY! : A.bottomY) - hairTop)
        // the swing's reach (SwayK): from the shoulders down to the hair's own bottom
        let swayTop = A.neckY + SwayK.top * h.ry
        let swayLen = swayBottom - swayTop
        let jawOn = frameJaw.contains { $0 > 0 }
        for i in 0..<n {
            let x = Double(rest[2 * i]), y = Double(rest[2 * i + 1])
            let rr = hypot((x - h.cx) / h.rx, (y - h.cy) / h.ry)
            switch L.group {
            case .head: P.dep[i] = Float(L.depth)
            case .hair_front: P.dep[i] = Float(L.depth * smooth(L.fallEnd ?? 1.0, L.fall ?? 0.55, rr))
            default: P.dep[i] = Float(L.depth * smooth(L.fallEnd ?? 1.0, L.fallEnd == nil ? 0.7 : (L.fall ?? 0.7), rr))
            }
            let longHead = 1 - smooth(A.neckY + 0.05 * h.ry, A.neckY + 1.1 * h.ry, y)
            let tl = min(1, max(0, (y - hairTop) / hairLen))
            let lp1 = smooth(0, 0.55, tl), lp2 = pow(smooth(0.25, 1, tl), 1.3)
            let f = smooth(0.95, 0.7, rr) * (1 - smooth(A.neckY - 0.2 * h.ry, A.neckY + 0.3 * h.ry, y))
            let tb = smooth(A.hairRootY + 0.25 * h.ry, h.cy + 0.7 * h.ry, y)
            if L.group == .head { P.wHead[i] = 1 }
            else if L.group == .body { P.wHead[i] = 0 }
            else {
                P.wHead[i] = Float(f + (1 - f) * longHead)
                P.wPhys1[i] = Float(f * tb + (1 - f) * lp1); P.wPhys2[i] = Float(f * tb * tb + (1 - f) * lp2)
                P.wFront[i] = Float(f)
                if L.group == .hair_inner { P.wHead[i] *= 0.5; P.wPhys1[i] *= 0.35; P.wPhys2[i] *= 0.35 }
                // resting on the body: one field of position for every hair layer; from the neck down, none of it in the bangs (f)
                if P.wHold != nil { P.wHold![i] = Float((1 - f) * fieldAt(bodyCover, x, y) * smooth(A.neckY - 0.1 * h.ry, A.neckY + 0.35 * h.ry, y)) }
                P.wSway[i] = hangsAt(hairHang, Int((x / cell).rounded()), Int((y / cell).rounded()))
                    ? Float(swayWeight(y, swayTop, swayLen, f, fieldAt(bodyCover, x, y))) : 0
            }
            if P.alt != nil, let bangs {
                let k = 5 * i
                P.alt![k] = Float(bangs.def.depth * smooth(1.0, bangs.def.fall ?? 0.55, rr)); P.alt![k + 1] = Float(f + (1 - f) * longHead)
                P.alt![k + 2] = Float(f * tb + (1 - f) * lp1); P.alt![k + 3] = Float(f * tb * tb + (1 - f) * lp2); P.alt![k + 4] = Float(f)
            }
            let hairFront = L.group == .hair_side || L.group == .hair_front
            let mouthCopy = chinFollow && L.role == "mouth"
            if (L.id == "face" || L.role == "expr" || hairFront || mouthCopy || L.role == "neck_shadow"), let jaw = A.jaw, jawOn {
                let vy = smooth(jaw.top - 0.02 * h.ry, jaw.chin, y) * (hairFront ? 1 - smooth(jaw.chin, jaw.chin + 0.15 * h.ry, y) : 1)
                let vx = 1 - smooth(0.22 * fw, 0.5 * fw, abs(x - h.cx))
                P.wJaw[i] = Float(vy * vx)
            }
            if L.role == "neck_shadow", let jaw = A.jaw {
                let k = 1 - smooth(jaw.chin, jaw.chin + neckShadow * (A.face[3] - A.face[1]), y)
                P.wHead[i] = Float(k)
                P.wJaw[i] *= Float(k)
            }
            if chinFollow && L.group == .body, let jaw = A.jaw {
                let fh = A.face[3] - A.face[1]
                let wy = 1 - smooth(jaw.chin, jaw.chin + chinNeck * fh, y)
                let wx = 1 - smooth(chinNeckX.0 * fw, chinNeckX.1 * fw, abs(x - h.cx))
                let w = wy * wx
                if w > 0 {
                    P.wHead[i] = Float(w)
                    if jawOn {
                        let vy = smooth(jaw.top - 0.02 * h.ry, jaw.chin, y)
                        P.wJaw[i] = Float(vy * (1 - smooth(0.22 * fw, 0.5 * fw, abs(x - h.cx))) * w)
                    }
                }
            }
            if P.wNeck != nil {
                let fh = A.face[3] - A.face[1]
                P.wNeck![i] = Float(max(0, neckFollow * (1 - smooth(A.neckY, A.neckY + neckFollowY * fh, y))
                    * (1 - smooth(neckFollowX.0 * fw, neckFollowX.1 * fw, abs(x - h.cx))) - Double(P.wHead[i])))
            }
            if P.wTwist != nil, let NT {
                let fh = A.face[3] - A.face[1], cy = A.jaw?.chin ?? A.neckY
                P.wTwist![i] = Float(max(0, NT.twist * (1 - smooth(cy, cy + (NT.reach ?? 0.45) * fh, y))
                    * (1 - smooth(chinNeckX.0 * fw, chinNeckX.1 * fw, abs(x - h.cx))) - Double(P.wHead[i])))
            }
            if let brows = A.brows, L.group == .head, !L.roleString.hasPrefix("iris_"), !browLayer || L.id == "brows" {
                for (side, b) in brows.enumerated() {
                    guard let b, let lines = A.browLines, side < lines.count, let line = lines[side] else { continue }
                    let w = browWeight(b, line, x, y)
                    if w > Double(P.wBrow[i]) {
                        P.wBrow[i] = Float(w); P.browSide[i] = Int8(side)
                        P.browCap[i] = line.cap.map { Float(interp(line.x, $0, x)) } ?? .infinity
                        let bw = max(1e-3, b[2] - b[0]), rawU = min(1, max(0, (x - b[0]) / bw))
                        P.browU[i] = Float((b[0] + b[2]) * 0.5 < A.head.cx ? 1 - rawU : rawU)
                    }
                }
            }
        }
        if let bones = L.bones, !bones.isEmpty {
            P.skin = skinOf(bones, rest)
            if P.skin != nil && !bones.allSatisfy({ id in chainRuns.first { $0.def.id == id }?.def.reach != nil }) {
                P.wPhys1 = [Float](repeating: 0, count: n); P.wPhys2 = P.wPhys1
            }
        }
        if L.rigid != nil { P.wPhys1 = [Float](repeating: 0, count: n); P.wPhys2 = P.wPhys1 }
        if P.alt != nil, let bb = bangs?.def.bones, !bb.isEmpty {
            P.altSkin = skinOf(bb, rest)
            if P.altSkin != nil { for i in 0..<n { P.alt![5 * i + 2] = 0; P.alt![5 * i + 3] = 0 } }
        }
        if P.folB != nil { P.outB = rest }
        return P
    }

    /// each vertex's place on the chains `ids`: its nearest point on each chain's line, its offset from there, and a
    /// weight by distance (a Gaussian of sigma, normalised over the chains)
    private func skinOf(_ ids: [String], _ rest: [Float]) -> Skin? {
        let cs = ids.compactMap { id in chainRuns.firstIndex { $0.def.id == id } }
        if cs.isEmpty { return nil }
        let n = rest.count / 2, B = cs.count
        var S = Skin(B: B, c: [Int](repeating: 0, count: n * B), seg: [Int](repeating: 0, count: n * B), t: [Double](repeating: 0, count: n * B),
                     ux: [Double](repeating: 0, count: n * B), uy: [Double](repeating: 0, count: n * B), w: [Double](repeating: 0, count: n * B),
                     sum: [Double](repeating: 0, count: n))
        for i in 0..<n {
            let x = Double(rest[2 * i]), y = Double(rest[2 * i + 1])
            var sum = 0.0
            for (b, ci) in cs.enumerated() {
                let C = chainRuns[ci], R = C.R, m = R.count / 2
                var best = Double.infinity, bk = 0, bt = 0.0
                for k in 0..<(m - 1) {
                    let ax = R[2 * k], ay = R[2 * k + 1], dx = R[2 * k + 2] - ax, dy = R[2 * k + 3] - ay
                    let L2 = dx * dx + dy * dy == 0 ? 1 : dx * dx + dy * dy
                    var t = ((x - ax) * dx + (y - ay) * dy) / L2
                    if k > 0 { t = max(0, t) }
                    if k < m - 2 { t = min(1, t) }
                    let px = ax + dx * t, py = ay + dy * t, d = hypot(x - px, y - py)
                    if d < best { best = d; bk = k; bt = t }
                }
                let j = i * B + b, k = bk, tt = min(1, bt)
                let px = R[2 * k] + (R[2 * k + 2] - R[2 * k]) * tt, py = R[2 * k + 1] + (R[2 * k + 3] - R[2 * k + 1]) * tt
                let sg = C.def.sigma ?? 40
                S.c[j] = ci; S.seg[j] = k; S.t[j] = bt; S.ux[j] = x - px; S.uy[j] = y - py
                S.w[j] = exp(-((best / sg) * (best / sg))) + 1e-6
                sum += S.w[j]
            }
            var near = Double.infinity, reach = Double.infinity
            for b in 0..<B {
                let C = chainRuns[S.c[i * B + b]]
                S.w[i * B + b] /= sum
                if let r = C.def.reach { reach = min(reach, r) }
                near = min(near, hypot(S.ux[i * B + b], S.uy[i * B + b]))
            }
            if reach < .infinity { let k = 1 - smooth(reach, 1.6 * reach, near); for b in 0..<B { S.w[i * B + b] *= k } }
            for b in 0..<B { S.sum[i] += S.w[i * B + b] }
        }
        return S
    }

    /// The soft parts this player plays (rig.parts, within the limits), and each layer's vertices inside their fields
    private func buildSoft(_ model: ModelDef) -> SoftRig? {
        for L in layers { L.inParts = nil }
        reactIdsKey = nil; reactIdsValue = nil
        runFace = nil; ownFace = nil; reactRandom = nil
        guard model.rig.parts != nil else { return nil }
        let parts = readParts(model)
        if parts.isEmpty { return nil }
        let cell = latticeOf(model)
        let kept = withinBudget(parts.map { ($0, fieldOf($0)) }, model.layers, cell)
        if kept.isEmpty { return nil }
        // the face's middle across, which a cheek is pushed toward: between the eyes; with one eye, the face's box's middle
        let A = model.anchors, eyes = A.eyes ?? []
        let midX = eyes.count >= 2 ? eyes.reduce(0) { $0 + ($1[0] + $1[2]) / 2 } / Double(eyes.count) : (A.face[0] + A.face[2]) / 2
        let rnd: () -> Double, react: () -> Double
        if let seed = partsSeed {
            let a = Mulberry(seed), b = Mulberry(seed ^ PartK.reactSeed)
            rnd = { a.next() }; react = { b.next() }
        } else {
            rnd = { Double.random(in: 0..<1) }; react = { Double.random(in: 0..<1) }
        }
        let rig = SoftRig(kept.map { $0.0 }, headCx: A.head.cx, now: time, random: rnd, fields: kept.map { $0.1 }, midX: midX)
        reactRandom = react
        for L in layers {
            let lb = latticeBox(L.def.x, L.def.y, L.def.w, L.def.h, cell)
            var sets: [(k: Int, i: [Int32], d: [Float])] = []
            for (k, R) in rig.runs.enumerated() {
                let f = R.field, (x0, y0, x1, y1) = f.box
                if x0 > lb.2 || x1 < lb.0 || y0 > lb.3 || y1 < lb.1 || R.part.shared.avoid.contains(L.def.group.rawValue) { continue }
                var ii: [Int32] = [], dd: [Float] = []
                for i in 0..<(L.rest.count / 2) {
                    let x = Double(L.rest[2 * i]), y = Double(L.rest[2 * i + 1])
                    if x < x0 || x > x1 || y < y0 || y > y1 { continue }
                    let w = f.at(x, y)
                    if w > 1e-3 { ii.append(Int32(i)); vertexData(R, x, y, w, &dd) }
                }
                if !ii.isEmpty { sets.append((k, ii, dd)) }
            }
            if !sets.isEmpty { L.inParts = sets }
        }
        // a cheek is pulled no farther than its weights over the meshes drawn allow before a triangle would turn over
        var slope: [Int: Double] = [:], ways: [Int: [Double]] = [:]
        for L in layers {
            for s in L.inParts ?? [] where rig.runs[s.k].cheek != nil {
                var w = [Double](repeating: 0, count: L.rest.count / 2)
                for j in 0..<s.i.count { w[Int(s.i[j])] = Double(s.d[4 * j]) }
                slope[s.k] = max(slope[s.k] ?? 0, meshSlope(L.rest, L.tri, w))
                var acc = ways[s.k] ?? [Double](repeating: 0, count: PartK.capWays)
                pullSlopes(L.rest, L.tri, w, &acc)
                ways[s.k] = acc
            }
        }
        for (k, g) in slope {
            let R = rig.runs[k]
            if !R.isEar { R.cap = foldCap(g); R.caps = (ways[k] ?? []).map(foldCap) }
        }
        return rig
    }

    /// the soft parts this player plays for the model loaded (rig.parts): their ids and kinds
    public var parts: [(id: String, kind: String)] { (soft?.runs ?? []).map { ($0.part.id, $0.part.kind) } }

    /// each key pose's fields, as a per-vertex offset from the rig's own pose at that key: measured once here with the
    /// springs at rest, the torso settled and the face neutral
    private func prepareKeyforms(_ K: KeyformFile) {
        var seen: [String: [UInt8]] = [:]
        func bytes(_ b64: String) -> [UInt8] {
            if let o = seen[b64] { return o }
            let o = [UInt8](Data(base64Encoded: b64) ?? Data())
            seen[b64] = o
            return o
        }
        let saveParams = params, saveBody = body, saveBust = bust, saveMouthW = mouthW, saveSmile = smileShown, saveChains = chains
        let B = rig.body, tt = tuning.turn
        for (ki, key) in K.keys.enumerated() {
            var P = Params()
            switch key.param {
            case .angleX: P.angleX = key.value
            case .angleY: P.angleY = key.value
            case .diag: break
            }
            params = P
            body = (yaw: P.bodyX + P.angleX * B.yaw * tt, roll: P.bodyZ + P.angleZ * rig.body.roll * tt)
            for k in chains.keys { chains[k] = [Spring2(), Spring2()] }
            bust.x = 0; bust.y = 0; bust.vx = 0; bust.vy = 0
            mouthW = frameKind.indices.map { $0 == 0 ? 1 : 0 }; smileShown = 0
            kfOff = true; let fxSave = fx; fx = .none
            deform(nil)
            kfOff = false; fx = fxSave
            for L in layers {
                func has(_ f: String) -> Bool { key.fields[f] != nil || (key.same?.contains(f) ?? false) }
                let g: String
                if key.fields[L.def.id] != nil { g = L.def.id }
                else if L.def.group == .head { g = "head" }
                else if L.def.group.rawValue.hasPrefix("hair") { g = "hair" }
                else if L.def.group == .body && has("torso") { g = "torso" }
                else { g = L.def.id }
                let b64 = key.fields[g] ?? ((key.same?.contains(g) ?? false) ? key.fields["head"] : nil)
                if L.kf == nil { L.kf = [[Float]?](repeating: nil, count: K.keys.count) }
                guard let b64 else { L.kf![ki] = nil; continue }
                let raw = bytes(b64)
                var f = [Int16](repeating: 0, count: raw.count >> 1)
                for i in 0..<f.count { f[i] = Int16(bitPattern: UInt16(raw[2 * i]) | UInt16(raw[2 * i + 1]) << 8) }
                guard f.count >= K.cols * K.rows * 2 else { L.kf![ki] = nil; continue }
                let m = K.mask?[g].map(bytes)
                var d = [Float](repeating: 0, count: L.rest.count)
                f.withUnsafeBufferPointer { fp in
                    for i in stride(from: 0, to: d.count, by: 2) {
                        let rx = Double(L.rest[i]), ry = Double(L.rest[i + 1])
                        let (dx, dy) = K.sampleField(fp, rx, ry)
                        let w = (m != nil && m!.count >= K.cols * K.rows) ? K.sampleMask(m!, rx, ry) : 1
                        d[i] = Float((rx + dx - Double(L.out[i])) * w); d[i + 1] = Float((ry + dy - Double(L.out[i + 1])) * w)
                    }
                }
                L.kf![ki] = d
            }
            let nod = key.param == .angleY
            keys.append((key.param, key.value, (tt * (nod ? tuning.nod : 1)) / (K.turn * (nod ? K.nod : 1))))
        }
        params = saveParams; body = saveBody; bust = saveBust; mouthW = saveMouthW; smileShown = saveSmile; chains = saveChains
        kfPair = K.hermite ? keys.map { k in keys.firstIndex { o in o.param == k.param && k.param != .diag && o.value == -k.value } ?? -1 } : nil
    }

    // MARK: Expressions, toggles, brows

    /// how opaque an expression patch (or its brows) is drawn
    private func exprAlpha(_ d: LayerDef) -> Double {
        patchAlpha(d.param == "smile" || d.param == nil ? exprValue("smile") : exprValue(d.param!))
    }
    /// how opaque a smile patch's own eyes are drawn (its eyeZone), `a` the rest of it; a patch without: a
    private func eyesAlpha(_ L: PuppetLayer, _ a: Double) -> Double { L.eyeZone != nil ? smileEyesAlpha(smileEyesDrawn, a) : a }
    /// an expression's weight as set (the smile as shown), or the touch reaction's where it shows more of it
    private func exprValue(_ param: String) -> Double {
        var w = param == "smile" ? smileShown : (expr[param] ?? 0)
        for f in reactFaces where f.id == param && f.shown > w { w = f.shown }
        return w
    }
    /// how far the toggles and expressions show a layer (toggle, toggle_show, show, hide): 1 without them
    private func moodAlpha(_ d: LayerDef) -> Double {
        d.show != nil || d.hide != nil || d.toggle != nil || d.toggleShow != nil ? toggleStore.layerAlpha(d) { self.exprValue($0) } : 1
    }
    /// how open an eye is drawn: on an open_shut model (profile.eyelids) wide open or shut, never between
    @inline(__always) private func drawnOpen(_ open: Double) -> Double { openShut ? (open < openShutBelow ? 0 : 1) : open }

    /// the loaded model's toggle slots
    public var toggles: [ToggleInfo] { toggleStore.list() }
    /// which slots are on (id: on)
    public var toggleState: [String: Bool] { toggleStore.state() }
    /// switch slots on and off (the offs first; one on in a group turns the others off), fading unless immediate
    public func setToggles(_ patch: [(String, Bool)], immediate: Bool = false) { toggleStore.setMany(patch, immediate: immediate) }

    /// the brow style (transparency over the bangs, 3-point curve), nil when default
    public var browStyle: BrowStyle? { browStyleValue }
    /// live-update the brow style (nil resets it)
    public func setBrowStyle(_ style: BrowStyle?) { browStyleValue = sanitizeBrowStyle(style) }
    /// whether the loaded model has anchors.brow_lines (needed for the curve)
    public var hasBrowLines: Bool { model?.anchors.browLines?.contains { $0 != nil } ?? false }

    /// whether frame() will draw the layer this frame (deform() skips the rest)
    private func shown(_ L: PuppetLayer) -> Bool {
        let d = L.def, role = d.roleString
        if hidden.contains(d.id) { return false }
        if d.group == .body ? bodyHidden : headHidden { return false }
        if moodAlpha(d) <= 0.01 { return false }
        if role == "expr" { let a = exprAlpha(d); return max(a, eyesAlpha(L, a)) > 0.01 }
        if role == "expr_brows" { return exprAlpha(d) > 0.01 }
        if role.hasPrefix("lid_") { return 1 - smooth(0.05, 0.35, drawnOpen(role == "lid_L" ? params.eyeLOpen : params.eyeROpen)) > 0.01 }
        if role == "blush" {
            var a = 0.0
            for (k, v) in d.blush ?? [:] { a += v * exprValue(k) }
            return a > 0.01
        }
        return true
    }

    // MARK: Chains

    private func skinOffset(_ S: Skin, _ i: Int) -> (Double, Double) {
        if S.sum[i] < 1e-4 { return (0, 0) }
        var ox = 0.0, oy = 0.0
        for b in 0..<S.B {
            let j = i * S.B + b, C = chainRuns[S.c[j]], k = S.seg[j]
            if !C.moving { continue }
            let t = min(1, max(0, S.t[j])), e = S.t[j] < 0 ? 0.0 : 1.0
            let dx = (C.disp[2 * k] + (C.disp[2 * k + 2] - C.disp[2 * k]) * t) * e
            let dy = (C.disp[2 * k + 1] + (C.disp[2 * k + 3] - C.disp[2 * k + 1]) * t) * e
            let be = (C.beta[k] + (C.beta[k + 1] - C.beta[k]) * t) * e
            let c = cos(be), s = sin(be), ux = S.ux[j], uy = S.uy[j]
            let lx = dx + ux * c - uy * s - ux, ly = dy + ux * s + uy * c - uy
            let cr = cos(C.rho), sr = sin(C.rho)
            ox += S.w[j] * (lx * cr - ly * sr); oy += S.w[j] * (lx * sr + ly * cr)
        }
        return (ox, oy)
    }

    private func chainRoot(_ def: ChainDef, _ P: Params, _ nb: (Double, Double)) -> (Double, Double, Double) {
        let rx = def.points[0][0], ry = def.points[0][1], A = model!.anchors
        if def.attachBody {
            let b = bodyOffset(rx, ry, P)
            // the torso's lean there (a full-body model: the waist's and the ankles' turns)
            return (rx + b.0, ry + b.1, fb != nil ? fbTurn(ry) : body.roll * .pi / 180 * smooth(A.bottomY, A.neckY, ry))
        }
        let h = headXform(rx, ry, def.depth ?? 0, P)
        return (h.0 + nb.0, h.1 + nb.1, P.angleZ * .pi / 180 * rig.roll * tuning.turn)
    }

    private func stepChains(_ dt: Double) {
        guard !chainRuns.isEmpty, dt > 0, let A = model?.anchors else { return }
        let P = params
        let nb = bodyOffset(A.head.cx, A.neckY, P)
        let g = physicsScale * (tuning.hairBack ?? tuning.hair)
        for C in chainRuns {
            let d = C.def, m = C.R.count / 2
            let r = chainRoot(d, P, nb)
            if !C.started { C.W = (r.0, r.1); C.V = (0, 0); C.acc = (0, 0); C.started = true }
            let vx = (r.0 - C.W.0) / dt, vy = (r.1 - C.W.1) / dt
            let ax = (vx - C.V.0) / dt, ay = (vy - C.V.1) / dt
            C.W = (r.0, r.1); C.V = (vx, vy); C.rho = r.2
            let ks = min(1, dt * 30)
            C.acc.0 += (ax - C.acc.0) * ks; C.acc.1 += (ay - C.acc.1) * ks
            let cr = cos(-C.rho), sr = sin(-C.rho)
            let lax = C.acc.0 * cr - C.acc.1 * sr, lay = C.acc.0 * sr + C.acc.1 * cr
            var bias = 0.0
            for (k, v) in d.bias ?? [:] { bias += v * exprValue(k) }
            let turn = -C.rho * d.hang + bias * .pi / 180, ct = cos(turn), st = sin(turn)
            let f = d.freq ?? 0.5, wt = 2 * .pi * f * time + C.phase
            let wind = d.wind * g * rig.wind * (sin(wt) + 0.4 * sin(1.7 * wt + 2 * C.phase))
            let damp = max(0, 1 - d.damp * dt)
            let R = C.R
            for j in 1..<m {
                let s = C.s[j], k = d.k[0] + (d.k[1] - d.k[0]) * s
                let tx = R[2 * j] - R[0], ty = R[2 * j + 1] - R[1]
                let gx = R[0] + tx * ct - ty * st + wind * s, gy = R[1] + tx * st + ty * ct
                let fx = k * (gx - C.p[2 * j]) - d.drive * g * lax, fy = k * (gy - C.p[2 * j + 1]) - d.drive * g * lay
                let nx = C.p[2 * j] + (C.p[2 * j] - C.q[2 * j]) * damp + fx * dt * dt
                let ny = C.p[2 * j + 1] + (C.p[2 * j + 1] - C.q[2 * j + 1]) * damp + fy * dt * dt
                C.q[2 * j] = C.p[2 * j]; C.q[2 * j + 1] = C.p[2 * j + 1]; C.p[2 * j] = nx; C.p[2 * j + 1] = ny
            }
            let lim = d.limit ?? .infinity
            for j in 1..<m {
                let dx = C.p[2 * j] - C.p[2 * j - 2], dy = C.p[2 * j + 1] - C.p[2 * j - 1]
                let l = hypot(dx, dy) == 0 ? 1 : hypot(dx, dy)
                C.p[2 * j] = C.p[2 * j - 2] + (dx / l) * C.len[j]; C.p[2 * j + 1] = C.p[2 * j - 1] + (dy / l) * C.len[j]
                let ex = C.p[2 * j] - R[2 * j], ey = C.p[2 * j + 1] - R[2 * j + 1], e = hypot(ex, ey)
                if e > lim { C.p[2 * j] = R[2 * j] + (ex * lim) / e; C.p[2 * j + 1] = R[2 * j + 1] + (ey * lim) / e }
            }
            var mv = 0.0
            for j in 0..<m {
                C.disp[2 * j] = C.p[2 * j] - R[2 * j]; C.disp[2 * j + 1] = C.p[2 * j + 1] - R[2 * j + 1]
                mv = max(mv, abs(C.disp[2 * j]), abs(C.disp[2 * j + 1]))
            }
            C.moving = mv > 1e-3
            var al: [Double] = []
            for k in 0..<(m - 1) {
                let rx = R[2 * k + 2] - R[2 * k], ry = R[2 * k + 3] - R[2 * k + 1], cx = C.p[2 * k + 2] - C.p[2 * k], cy = C.p[2 * k + 3] - C.p[2 * k + 1]
                al.append(atan2(rx * cy - ry * cx, rx * cx + ry * cy))
            }
            C.beta[0] = 0
            if m > 2 { for j in 1..<(m - 1) { C.beta[j] = 0.5 * (al[j - 1] + al[j]) } }
            C.beta[m - 1] = al[m - 2]
        }
    }

    // MARK: Rig

    private var hxKey = (ax: Double.nan, ay: Double.nan, az: Double.nan, t: Double.nan, n: Double.nan, ry: Double.nan, rp: Double.nan, rr: Double.nan, pe: Double.nan)
    private var hxTrig = (cy: 1.0, sy: 0.0, cp: 1.0, sp: 0.0, cr: 1.0, sr: 0.0)
    /// the head's turn, nod and roll as sines and cosines: the same for every vertex of a frame, so worked out once per pose
    @inline(__always) private func headTrig(_ P: Params) -> (cy: Double, sy: Double, cp: Double, sp: Double, cr: Double, sr: Double) {
        let R = rig, tt = tuning.turn, nd = tuning.nod, pe = R.pitchEase ?? 0.25
        let k = hxKey
        if k.ax != P.angleX || k.ay != P.angleY || k.az != P.angleZ || k.t != tt || k.n != nd || k.ry != R.yaw || k.rp != R.pitch || k.rr != R.roll || k.pe != pe {
            let py = P.angleY / 30
            let yaw = (P.angleX / 30) * R.yaw * tt, pitch = py * (1 - pe * py * py) * R.pitch * tt * nd
            let roll = P.angleZ * .pi / 180 * R.roll * tt
            hxKey = (P.angleX, P.angleY, P.angleZ, tt, nd, R.yaw, R.pitch, R.roll, pe)
            hxTrig = (cos(yaw), sin(yaw), cos(pitch), sin(pitch), cos(roll), sin(roll))
        }
        return hxTrig
    }

    @inline(__always) private func headXform(_ x: Double, _ y: Double, _ depth: Double, _ P: Params) -> (Double, Double) {
        let A = model!.anchors, h = A.head
        let u = (x - h.cx) / h.rx, v = (y - h.cy) / h.ry
        let R = rig
        let q = R.bulgeShape ?? 1
        var bu = u, bv = v
        if let E = R.bulgeExtent {
            var ex = E[0]
            if E.count > 3 && v > 0 {
                let t = min(1, v / (E[2] * (E.count > 4 ? E[4] : 1)))
                ex += (E[3] - E[0]) * t * t * (3 - 2 * t)
            }
            bu = u / ex; bv = v / (v < 0 ? E[1] : E[2])
        }
        let bulge = R.bulge * max(0, q == 1 ? 1 - bu * bu - bv * bv : 1 - pow(bu * bu + bv * bv, q))
        let relief = fx.relief
        let T = headTrig(P)
        let turnAmt = hypot(T.sy, T.sp)
        let dz = relief > 0 && turnAmt > 1e-4 ? facialReliefZ(u, v, relief, T.sy) : 0
        let z = bulge + depth + dz
        var u2 = u * T.cy + z * T.sy
        let z2 = -u * T.sy + z * T.cy
        var v2 = v * T.cp - z2 * T.sp
        // the cheek and jaw contour's perspective taper, strictly inside the skull and jaw silhouette
        if relief > 0 && abs(T.sy) > 1e-4 {
            let headMask = 1 - smooth(0.95, 1.25, hypot(u, v))
            let jawOuter = max(smooth(0.56, 0.94, abs(u)), smooth(0.18, 0.62, v)) * headMask
            if jawOuter > 0 {
                let kP = 0.16 * jawOuter * relief
                let zYaw = max(-0.45, min(0.45, -u * T.sy))
                let pScale = 1 / max(0.88, 1 - kP * zYaw)
                u2 *= pScale
                v2 *= 1 + 0.14 * (pScale - 1)
            }
        }
        u2 += (R.drift?[0] ?? 0.12) * T.sy; v2 -= (R.drift?[1] ?? 0.08) * T.sp
        let X = h.cx + u2 * h.rx, Y = h.cy + v2 * h.ry
        let nx = h.cx, ny = A.neckY
        let dx = X - nx, dy = Y - ny
        return (nx + dx * T.cr - dy * T.sr, ny + dx * T.sr + dy * T.cr)
    }

    /// rigid torso motion at (x, y): breathing, turn-follow, lean; plus the chest bump when `withBust`. A full-body model
    /// (anchors.body) moves by fullBodyOffset instead
    @inline(__always) private func bodyOffset(_ x: Double, _ y: Double, _ P: Params, _ withBust: Bool = true) -> (Double, Double) {
        if fb != nil { return fullBodyOffset(x, y, P, withBust) }
        let A = model!.anchors, h = A.head, B = rig.body
        let t = smooth(A.bottomY, A.neckY, y)
        let fw = A.face[2] - A.face[0]
        let br = P.breath * tuning.breath * rig.breath * B.breath
        var dx = (x - h.cx) * 0.01 * br * t
        var dy = -br * 0.024 * h.ry * pow(t, 1.3)
        // turn-follow: the upper torso slides toward the turn, the far side compresses and recedes a little
        let yaw = body.yaw / 30
        let bw = 1.4 * fw
        let u = max(-1.6, min(1.6, (x - h.cx) / bw))
        let sgn: Double = u > 0 ? 1 : u < 0 ? -1 : 0
        let twistGain = fx.twist
        dx += yaw * bw * 0.16 * pow(t, 1.2) * (1 - 0.18 * u * u) + yaw * (x - h.cx) * (-0.04 - 0.055 * twistGain) * sgn * t
        if twistGain > 0 && yaw != 0 { dy += shoulderTwistDy(u, t, yaw, h.ry, twistGain) }
        let a = (body.roll * .pi / 180) * t
        if a != 0 {
            let px = h.cx, py = A.bottomY + 0.4 * (A.bottomY - A.neckY)
            let rx = x - px, ry = y - py, c = cos(a), s = sin(a)
            dx += rx * (c - 1) - ry * s; dy += rx * s + ry * (c - 1)
        }
        if let C = A.chest, withBust {
            let ux = (x - C.cx) / C.rx, uy = (y - C.cy) / C.ry, d = (ux * ux + uy * uy).squareRoot()
            let w = 1 - smooth(0.2, 1.15, d)
            if w > 0 {
                dy -= br * 0.012 * h.ry * w * (0.4 + B.bust)
                dx += bust.x * w; dy += bust.y * w
            }
        }
        return (dx, dy)
    }

    // MARK: Full body

    /// the upper body's own motion at (x, y) on a full-body model, `t` of the way from the hips (0) to the neck (1), and the
    /// waist's turn about the hips' midpoint by its weight `w` there
    @inline(__always) private func upperOffset(_ x: Double, _ y: Double, _ t: Double, _ w: Double, _ P: Params, _ withBust: Bool) -> (Double, Double) {
        let A = model!.anchors, h = A.head, B = rig.body, fb = self.fb!, v = pv
        let br = P.breath * tuning.breath * rig.breath * B.breath
        var dx = (x - h.cx) * 0.01 * br * t
        var dy = -br * 0.024 * h.ry * pow(t, 1.3)
        let yaw = (body.yaw / 30) * FB.gain
        let bw = 1.4 * fb.fw
        let u = max(-1.6, min(1.6, (x - h.cx) / bw))
        let twistGain = fx.twist
        if twistGain > 0 && yaw != 0 && t > 0 {
            let tw = fullBodyTorsoTwist(u, t, yaw, bw, h.ry, twistGain)
            dx += tw.0; dy += tw.1
        } else {
            let sgn: Double = u > 0 ? 1 : u < 0 ? -1 : 0
            dx += yaw * bw * 0.16 * pow(t, 1.2) * (1 - 0.18 * u * u) + yaw * (x - h.cx) * -0.04 * sgn * t
        }
        if v.aw != 0 && w > 0 {
            let rx = x - fb.hx, ry = y - fb.hy
            dx += (rx * (v.cw - 1) - ry * v.sw) * w; dy += (rx * v.sw + ry * (v.cw - 1)) * w
        }
        if let C = A.chest, withBust {
            let ux = (x - C.cx) / C.rx, uy = (y - C.cy) / C.ry, d = (ux * ux + uy * uy).squareRoot()
            let wc = 1 - smooth(0.2, 1.15, d)
            if wc > 0 {
                dy -= br * 0.012 * h.ry * wc * (0.4 + B.bust)
                dx += bust.x * wc; dy += bust.y * wc
            }
        }
        return (dx, dy)
    }

    /// a full-body model's weight of the waist's turn (and the talking dip) at height y: 0 below the waist band, 1 above
    @inline(__always) private func fbWaist(_ y: Double) -> Double { let fb = self.fb!; return smooth(fb.hy + FB.waist * fb.fw, fb.hy - FB.waist * fb.fw, y) }
    /// ... and of the sway from the ankles: 0 at the ankles and below, 1 above the ankle band
    @inline(__always) private func fbAnkle(_ y: Double) -> Double {
        let fb = self.fb!
        return smooth(fb.ankleY - FB.ankleBand.0 * fb.fw, fb.ankleY - FB.ankleBand.1 * fb.fw, y)
    }
    /// how far a full-body model's body is turned at height y (rad)
    private func fbTurn(_ y: Double) -> Double { fbPose(); return pv.aw * fbWaist(y) + pv.aa * fbAnkle(y) }

    /// a full-body model's pose, worked out again only when what it is made of changed: the lean split into the waist's
    /// turn and the ankles', the webcam's sideways move as a sway from the ankles, the hips' shift, the crouch and the dip
    private func fbPose() {
        let m = fbm
        if pv.roll == body.roll && pv.yaw == body.yaw && pv.cr == crouch && pv.dp == dip && pv.mx == move.x && pv.hs == m.hs && pv.tilt == m.tilt { return }
        let fb = self.fb!, A = model!.anchors
        let lean = (body.roll * FB.gain * .pi) / 180, lim = (FB.camSway * .pi) / 180
        // a soft limit: a hard one stopped the sway dead at 3 degrees while the head still turned
        let cam = lim * tanh(atan2(move.x * fb.uw, max(1, fb.ankleY - A.neckY)) / lim)
        let yawLean = (body.yaw / 30) * 0.042 * fx.waist
        let aw = lean * (1 - FB.ankle) - FB.shoulderAnswer * m.tilt + yawLean, aa = lean * FB.ankle + cam
        pv = (body.roll, body.yaw, crouch, dip, move.x, m.hs, m.tilt, aw, cos(aw), sin(aw), aa, cos(aa), sin(aa),
              m.hs, -crouch * fb.uh, -dip * fb.uh)
    }

    /// a full-body model's body motion at (x, y): the upper body's own, the legs taking the hips' shift and the crouch, the
    /// talking dip above the waist band, the body layers' hips tilt and hem, then the lean from the ankles
    @inline(__always) private func fullBodyOffset(_ x: Double, _ y: Double, _ P: Params, _ withBust: Bool) -> (Double, Double) {
        let fb = self.fb!, A = model!.anchors
        fbPose()
        let v = pv
        let t = smooth(fb.hy, A.neckY, y), w = fbWaist(y)
        var out = upperOffset(x, y, t, w, P, withBust)
        if v.x != 0 || v.y != 0 {
            let wl = min(1, max(0, (fb.ankleY - y) / (fb.ankleY - fb.hy)))
            out.0 += v.x * wl; out.1 += v.y * wl
        }
        if v.dip != 0 { out.1 += v.dip * w }
        if fbParts { partsOffset(x, y, &out) }
        if v.aa != 0 {
            let wa = fbAnkle(y)
            if wa > 0 {
                let X = x + out.0 - fb.ax, Y = y + out.1 - fb.ay, top = fb.ankleY - FB.ankleBand.1 * fb.fw
                let wl = min(1, max(0, (top - y) / max(1, top - fb.hy)))
                out.0 += (X * (v.ca - 1) - Y * v.sa) * wa; out.1 += (X * v.sa * wl + Y * (v.ca - 1)) * wa
            }
        }
        return out
    }

    /// what a full-body model's body layers take on top: the hips' tilt and the hem, with a slow breath across its width
    private func partsOffset(_ x: Double, _ y: Double, _ out: inout (Double, Double)) {
        let fb = self.fb!, m = fbm, B = model!.anchors.body!, fw = fb.fw
        if m.tilt != 0 {
            let below = min(1, max(0, (fb.ankleY - y) / max(1, fb.ankleY - fb.hy)))
            let band = y < fb.hy ? smooth(fb.hy - 1.3 * fw, fb.hy - 0.2 * fw, y) : below
            out.1 += m.tanTilt * (x - fb.hx) * band
        }
        let wave = fx.hem
        if wave > 0 {
            if fbHemMode != .none {
                fullBodyHemWave(x, y, fb, B, m.hem, m.hemV, m.breath, body.yaw, time, physicsScale, wave, &out, fbHemMode == .split, fbSkirtTop)
            }
            return
        }
        let top = fb.hy - 0.4 * fw
        if let hem = B.hemY, y > top {
            let g = y <= hem ? pow(min(1, max(0, (y - top) / max(1, hem - top))), 1.6) : 1 - smooth(hem, hem + 0.45 * fw, y)
            if g > 0 {
                let hx0 = B.hemX.map { ($0[0] + $0[1]) / 2 } ?? fb.hx
                out.0 += (m.hem + (x - hx0) * 0.012 * m.breath) * g
            }
        }
    }

    /// a full-body model's springs, one sub-step: the hips follow the upper body and shift their weight a little by
    /// themselves; the hem answers them (a skirt layer of its own drapes richer with full_body_wave)
    private func stepFb(_ dt: Double) {
        let fb = self.fb!, t = time, A = model!.anchors, fw = fb.fw, k = physicsScale
        fbPose()
        let v = pv
        let split = hasSplitSkirt && fx.hem > 0
        let fbWave = split ? fx.hem : 0
        let slide = (body.yaw / 30) * FB.gain * 1.4 * fw * 0.16, leanMove = sin(v.aw) * (fb.hy - A.neckY)
        let idle = FB.hipIdle * fw * (sin((t * 2 * .pi) / 8.6) * 0.75 + sin((t * 2 * .pi) / 3.9 + 1.1) * 0.25)
        let target = k * (FB.hipSlide * slide - FB.hipBack * leanMove + fbIdle * idle)
        fbm.hv += (-FB.hipK * (fbm.hs - target) - FB.hipC * fbm.hv) * dt
        fbm.hs += fbm.hv * dt
        fbm.tilt = -FB.hipTilt * max(-1.2, min(1.2, fbm.hs / (FB.hipReach * fw)))
        fbm.tanTilt = tan(fbm.tilt)
        if A.body!.hemY == nil { return }
        fbm.breath = sin(t * 1.7) * k
        if split {
            let waistDrive = (fb.hy - A.neckY) * sin(v.aw) * 0.12 * fbWave
            let yawDrive = slide * 0.32 * fbWave
            let push = -k * FB.hemLag * (1 + 0.12 * fbWave) * (fbm.hs + (fb.ankleY - fb.hy) * sin(v.aa) * 0.45 + waistDrive + yawDrive)
            let wind = k * FB.hemWind * (1 + 0.10 * fbWave) * fw * (sin(t * 1.25) + 0.45 * sin(t * 2.7 + 0.6))
            let hemLim = FB.hemMax * 0.72 * fw
            fbm.hemV += (-FB.hemK * 1.15 * (fbm.hem - push - wind) - FB.hemC * 1.25 * fbm.hemV - fbm.hv * 0.18 * fbWave) * dt
            fbm.hem = max(-hemLim, min(hemLim, fbm.hem + fbm.hemV * dt))
        } else {
            let push = -k * FB.hemLag * (fbm.hs + (fb.ankleY - fb.hy) * sin(v.aa) * 0.6)
            let wind = k * FB.hemWind * fw * (sin(t * 1.3) + 0.5 * sin(t * 2.9 + 0.6))
            fbm.hemV += (-FB.hemK * (fbm.hem - push - wind) - FB.hemC * fbm.hemV) * dt
            fbm.hem = max(-FB.hemMax * fw, min(FB.hemMax * fw, fbm.hem + fbm.hemV * dt))
        }
    }

    private func stepBody(_ dt: Double) {
        let P = params, B = rig.body
        let tt = tuning.turn
        let ty = P.bodyX + P.angleX * B.yaw * tt, tr = P.bodyZ + P.angleZ * B.roll * tt
        let k = min(1, dt * 5)
        body.yaw += (ty - body.yaw) * k
        body.roll += (tr - body.roll) * k
        guard let C = model?.anchors.chest, B.bust > 0 else { bust.x = 0; bust.y = 0; return }
        let o = bodyOffset(C.cx, C.cy, P, false)
        let inv = 1 / max(dt, 1e-4)
        let ax = (o.0 - bust.px) * inv, ay = (o.1 - bust.py) * inv
        bust.px = o.0; bust.py = o.1
        let s = B.bust * physicsScale
        let K = 70.0, D = 7.0
        bust.vx += (-K * bust.x - D * bust.vx - ax * 3.2 * s) * dt
        bust.vy += (-K * bust.y - D * bust.vy - ay * 4.2 * s) * dt
        bust.x += bust.vx * dt; bust.y += bust.vy * dt
        let lim = 0.035 * model!.anchors.head.ry * (0.5 + s)
        bust.x = max(-lim, min(lim, bust.x)); bust.y = max(-lim, min(lim, bust.y))
    }

    /// automatic movement: the webcam's sideways move `x` and distance `s`, a talking bob `talkHop` (<= 0), an action's move
    /// `actY` and the webcam's lean `camY`, as shares of the view (y up). A half-body model moves the picture by their sum.
    /// A full-body model keeps its feet on the ground: the sideways move sways it from the ankles, a hop's crouch and a lean
    /// down crouch it, the talking bob dips the upper body, only an action's flight lifts it. `actS`: the share of `s` an
    /// action asks for, which frame() keeps from pushing the figure's top out of view
    public func setMove(x: Double, s: Double, talkHop: Double, actY: Double, camY: Double, actS: Double = 1) {
        move.x = x; move.s = s; self.actS = actS
        if fb == nil { move.y = talkHop + actY + camY; crouch = 0; dip = 0; return }
        move.y = max(0, actY)
        crouch = min(0, actY) + max(-FB.crouchCam, min(0, camY))
        dip = min(0, talkHop)
    }

    /// whether the loaded model stands on the ground (a full-body model)
    public var grounded: Bool { fb != nil }

    /// closed mouth, no hold pending
    public func resetMouth() {
        mouthFrame = 0; mouthAmp = 0; mouthShape = ""; mouthHeld = 1
        mouthW = frameKind.indices.map { $0 == 0 ? 1 : 0 }
    }

    private func stepMouth(_ dt: Double) {
        let m = min(1, max(0, params.mouthOpen)), v = min(1, max(-1, params.vowel))
        let (t1, t2) = mouthAt, h = mouthHyst
        mouthHeld += dt
        var a = mouthAmp
        if a == 0 && m > t1 + h { a = m > t2 + h ? 2 : 1 }
        else if a == 1 && (m < t1 - h || m > t2 + h) { a = m < t1 - h ? 0 : 2 }
        else if a == 2 && m < t2 - h { a = m < t1 - h ? 0 : 1 }
        var s = mouthShape
        if s.isEmpty || (s == "round" ? v > -vowelOut : v < vowelOut) { s = v < -vowelIn ? "round" : v > vowelIn ? "wide" : "" }
        var want = a > 0 && !s.isEmpty && vis[s] != nil ? vis[s]! : a
        if want == 0 && talkLeft > 0, let shut = vis["shut"] { want = shut }
        if want == mouthFrame { mouthAmp = a; mouthShape = s }
        else if mouthHeld >= mouthHold { mouthFrame = want; mouthAmp = a; mouthShape = s; mouthHeld = 0 }
        let f = mouthFrame
        talkLeft = f > 0 && f != vis["shut"] ? talkLatch : max(0, talkLeft - dt)
        let k = min(1, dt * 28)
        for i in mouthW.indices { mouthW[i] += ((i == f ? 1 : 0) - mouthW[i]) * k }
    }

    private func frameEase(_ i: Int, _ m: Double) -> Double {
        let (t1, t2) = mouthAt, kind = i < frameKind.count ? frameKind[i] : ""
        return kind == "half" ? smooth(t1, t2, m) : kind == "open" ? smooth(t2, 1, m) : smooth(t1, 1, m)
    }

    /// the long hair's swing one step: its pivot halfway between the hair's root on the head and the neck on the torso
    private func stepSwayOnce(_ dt: Double) {
        let P = params, A = model!.anchors
        let st = physicsScale * (tuning.hairBack ?? tuning.hair) * (tuning.hairSway ?? 1)
        let hp = headXform(A.head.cx, A.hairRootY, 0, P), bp = bodyOffset(A.head.cx, A.neckY, P)
        stepSway(&sway, 0.5 * hp.0 + 0.5 * (A.head.cx + bp.0), dt, st, A.face[2] - A.face[0])
    }

    private func stepPhysics(_ dt: Double) {
        let P = params, A = model!.anchors
        let ht = headXform(A.head.cx, A.hairRootY, 0, P)
        let inv = 1 / max(dt, 1e-4)
        let vx = (ht.0 - lastHead.x) * inv, vy = (ht.1 - lastHead.y) * inv
        lastHead = (ht.0, ht.1, P.angleZ)
        let D = rig.hairDrive
        if D != nil {
            let fp = headXform(A.head.cx, A.head.cy, 0, P)
            if !drive.started { drive = (fp.0, fp.1, 0, 0, 0, 0, true) }
            let ks = min(1, dt * 25)
            let svx = drive.vx + ((fp.0 - drive.x) * inv - drive.vx) * ks, svy = drive.vy + ((fp.1 - drive.y) * inv - drive.vy) * ks
            drive.ax += ((svx - drive.vx) * inv - drive.ax) * ks; drive.ay += ((svy - drive.vy) * inv - drive.ay) * ks
            drive.x = fp.0; drive.y = fp.1; drive.vx = svx; drive.vy = svy
        }
        let R = rig
        let lim = A.head.ry * R.hairLimit
        for key in (R.hairSide != nil ? ["front", "back", "side"] : ["front", "back"]) {
            let cfg = key == "front" ? R.hairFront : key == "back" ? R.hairBack : R.hairSide!
            let s = physicsScale * ((key == "back" ? tuning.hairBack : tuning.hairFront) ?? tuning.hair)
            let wind = key == "side" ? sin(time * 1.5 + 0.7) * 1.2 * s * R.wind
                : sin(time * (key == "front" ? 1.9 : 1.15)) * (key == "front" ? 0.6 : 1.8) * s * R.wind
            let gravity = -P.angleZ * 0.2 * s
            let dr = D.map { key == "front" ? $0[0] : key == "back" ? $0[1] : ($0.count > 2 ? $0[2] : $0[0]) } ?? 0
            stepSpring2(&chains[key]!, dt, cfg[0], cfg[1], cfg[2], cfg[3], cfg[4], chainThrow, vx, vy, drive.ax, drive.ay, dr, wind, gravity, s, lim)
        }
        // the hair wave's L/R springs and the eye jelly
        stepHairField(&hairField, dt, time, P, tuning, R.hairFront, R.hairBack, R.hairSide, D, R.wind, lim, physicsScale, fx.hairWave,
                      vx, vy, drive.ax, drive.ay, fb != nil)
        var eyesP = P
        if openShut { eyesP.eyeLOpen = drawnOpen(P.eyeLOpen); eyesP.eyeROpen = drawnOpen(P.eyeROpen) }
        var jl = jelly.L, jr = jelly.R
        stepEyeJellyPair(&jl, &jr, dt, eyesP, max(40, A.face[2] - A.face[0]), vx, vy, physicsScale, fx.jelly)
        jelly = (jl, jr)
        stepSwayOnce(dt)
    }

    /// one frame: time, physics, the mesh. `mesh` false keeps the physics going without moving the mesh
    public func update(_ dt: Double, mesh: Bool = true) {
        guard let model else { return }
        time += dt
        let P0 = params
        smileShown += (P0.smile - smileShown) * min(1, dt * 7)
        toggleStore.step(dt)
        stepMouth(dt)
        fx = effectsEnabled ? effectsOf(tuning, mascot: model.profile?.id == "mascot", keyforms: !keys.isEmpty, physicsScale: physicsScale) : .none
        lashSpring.trigger(dt, drawnOpen(P0.eyeLOpen), drawnOpen(P0.eyeROpen), lidCurveActive, fx.lash, physicsScale)
        for k in [ParamKey.angleX, .angleY, .angleZ] { params[k] = max(k.range.lowerBound, min(k.range.upperBound, params[k])) }
        let steps = max(1, Int((dt / (1.0 / 120)).rounded(.up)))
        fbParts = false
        // the soft parts: off (tuning.parts 0, or a kind's 0), at rest and not stepped
        let S = soft, gains = S != nil ? partsGains(tuning) : nil
        let softOn: SoftRig? = S != nil && partsOn(gains!) ? S : nil
        if let S, dt > 0 { S.frame(time, gains!.ear) }
        if let S, softOn == nil { S.reset() }
        for i in 0..<steps {
            let subDt = dt / Double(steps), t = time - dt + Double(i + 1) * subDt
            stepBody(subDt); stepPhysics(subDt); stepChains(subDt)
            if dt > 0 { lashSpring.step(subDt) }
            if let so = softOn, !so.turns.isEmpty { stepSoft(subDt, t, gains!.ear) }
            if fb != nil { stepFb(subDt) }
            if let so = softOn, !so.shifts.isEmpty { stepShift(subDt, t, gains!.cheek, gains!.mass) }
        }
        if (S?.hasCheeks ?? false) || !reactFaces.isEmpty { stepReaction(dt, gains?.cheek ?? 0) } else { reactSmile = 0 }
        // the smile's own eyes, from the smile as this frame draws it (the touch reaction's included)
        let smileW = exprValue("smile")
        (smileEyes, smileEyesOn) = stepSmileEyes(smileEyes, smileEyesOn, smileW, dt)
        smileEyesDrawn = smileEyesShown(smileEyesDrawn, smileEyes, smileW, max(params.smile, reactSmile), dt, smileEyesW)
        smileEyesW = smileW
        if mesh { deform(gains) }
    }

    /// every layer's vertices at the current params, springs and torso: into each layer's out
    private func deform(_ gains: PartsGains?) {
        guard let model else { return }
        let P = params, A = model.anchors
        fbParts = false
        let neckBody = bodyOffset(A.head.cx, A.neckY, P)
        let (liftUp, liftDown) = browLimits(A, A.head.ry * rig.brow)
        func lift(_ v: Double) -> Double { v > 0 ? min(1, v) * liftUp : max(-1, v) * liftDown }
        let fx = self.fx
        let jellyOn = fx.jelly > 0, shineLive = fx.shine > 0
        let talkC = computeTalkCoupling(P, time, max(40, A.face[3] - A.face[1]), physicsScale, fx.talk)
        let browLift = [
            lift(P.browLY) + (jellyOn ? max(0, jelly.L.lo) * 0.45 * liftUp : 0) + talkC.browSpeechLift * liftUp,
            lift(P.browRY) + (jellyOn ? max(0, jelly.R.lo) * 0.45 * liftUp : 0) + talkC.browSpeechLift * liftUp,
        ]
        let mo = min(1, max(0, P.mouthOpen))
        var jawDrop = 0.0
        for (i, w) in mouthW.enumerated() where w > 0 && i < frameJaw.count && frameJaw[i] > 0 {
            jawDrop += w * frameJaw[i] * (frameKind[i] == "half" ? 0.6 + 0.4 * frameEase(i, mo) : 0.75 + 0.25 * frameEase(i, mo))
        }
        let swayX = kfOff ? 0 : sway.x
        let sideOn = rig.hairSide != nil
        let hw = fx.hairWave, waveOn = hw > 0
        let sWaveF = waveOn ? physicsScale * (tuning.hairFront ?? tuning.hair) : 0
        let sWaveB = waveOn ? physicsScale * (tuning.hairBack ?? tuning.hair) : 0
        let front = chains["front"]!, back = chains["back"]!, side = chains["side"]!
        let hf = hairField
        var hb = hairBuf
        func place(_ x: Double, _ y: Double, _ wh: Double, _ dep: Double, _ w1: Double, _ w2: Double, _ f: Double) -> (Double, Double) {
            let bp = wh < 1 ? bodyOffset(x, y, P) : (0, 0)
            var X = x + bp.0, Y = y + bp.1
            if wh > 0 {
                let hp = headXform(x, y, dep, P)
                X = X * (1 - wh) + (hp.0 + neckBody.0) * wh
                Y = Y * (1 - wh) + (hp.1 + neckBody.1) * wh
            }
            if w1 > 0 || w2 > 0 {
                if waveOn {
                    let u = (x - A.head.cx) / max(1, A.head.rx)
                    sampleHairLR(hf, u, time, hw, sWaveF, sWaveB, (front[0], front[1]), sideOn ? (side[0], side[1]) : nil, (back[0], back[1]), &hb)
                    let sd = smooth(sideAt.0, sideAt.1, abs(u)), ff = f * (1 - sd), fs = f * sd
                    let c0x = hb[0] * ff + hb[4] * fs + hb[8] * (1 - f), c0y = hb[1] * ff + hb[5] * fs + hb[9] * (1 - f)
                    let c1x = hb[2] * ff + hb[6] * fs + hb[10] * (1 - f), c1y = hb[3] * ff + hb[7] * fs + hb[11] * (1 - f)
                    X += c0x * w1 + c1x * w2; Y += c0y * w1 + c1y * w2
                } else if sideOn {
                    let sd = smooth(sideAt.0, sideAt.1, abs(x - A.head.cx) / A.head.rx), ff = f * (1 - sd), fs = f * sd
                    let c0x = front[0].x * ff + side[0].x * fs + back[0].x * (1 - f), c0y = front[0].y * ff + side[0].y * fs + back[0].y * (1 - f)
                    let c1x = front[1].x * ff + side[1].x * fs + back[1].x * (1 - f), c1y = front[1].y * ff + side[1].y * fs + back[1].y * (1 - f)
                    X += c0x * w1 + c1x * w2; Y += c0y * w1 + c1y * w2
                } else {
                    let c0x = front[0].x * f + back[0].x * (1 - f), c0y = front[0].y * f + back[0].y * (1 - f)
                    let c1x = front[1].x * f + back[1].x * (1 - f), c1y = front[1].y * f + back[1].y * (1 - f)
                    X += c0x * w1 + c1x * w2; Y += c0y * w1 + c1y * w2
                }
            }
            return (X, Y)
        }
        var kw: [Double] = kfOff ? [] : keyWeights ?? keys.map { k in
            switch k.param {
            case .diag: return 0
            case .angleX: return min(2, max(0, (P.angleX * k.scale) / k.value))
            case .angleY: return min(2, max(0, (P.angleY * k.scale) / k.value))
            }
        }
        if let kfPair, !kfOff, keyWeights == nil {
            let u = kw
            for k in u.indices {
                let j = kfPair[k]
                if j < 0 || u[k] <= 0 || u[k] >= 1 { continue }
                let t = u[k], h10 = t * t * t - 2 * t * t + t
                kw[k] = 3 * t * t - 2 * t * t * t + 0.5 * h10 + t * t * t - t * t
                kw[j] -= 0.5 * h10
            }
        }
        let roll = P.angleZ * .pi / 180 * rig.roll * tuning.turn
        let g = tuning.gaze, gz = g >= 0 && g < 1 ? g : 1
        var chinDx = 0.0
        if rig.neck != nil {
            let cy = A.jaw?.chin ?? A.neckY
            let hp = headXform(A.head.cx, cy, 0, P), bp = bodyOffset(A.head.cx, cy, P)
            chinDx = hp.0 + neckBody.0 - (A.head.cx + bp.0)
        }
        // tuning.fringe: the bangs' depth, and the brows over them that move as the bangs do (alt)
        let fringeB = fringeScale(bangsDepth, tuning.fringe)
        let holdK = hairRestOf(tuning)
        // soft parts: not while the keyforms are measured, nor when they are off or every one is at rest
        let softOn = soft != nil && !kfOff && partsOn(gains ?? partsGains(tuning)) && !(soft!.still)
        var softC = 1.0, softS = 0.0
        if soft != nil {
            softC = cos(roll); softS = sin(roll)
            if !kfOff { softRoll = (softC, softS) }
        }
        let browCurve = !kfOff ? browStyleValue?.curve : nil
        let hasBrowCurve = browCurve.map { $0.0 != 0 || $0.1 != 0 || $0.2 != 0 } ?? false
        let splitOn = hasSplitSkirt && fx.hem > 0
        let rc = cos(roll), rs = sin(roll)
        for L in layers {
            let isSplitSkirt = L.def.role == "skirt"
            fbParts = fb != nil && L.def.group == .body
            fbHemMode = fb == nil || L.def.group != .body ? .none : splitOn ? (isSplitSkirt ? .split : .none) : .merged
            fbSkirtTop = isSplitSkirt ? L.def.y + 0.08 * L.def.h : nil
            if !kfOff && !shown(L) { continue }
            let d = L.def, r = L.rest
            let fringeL = d.group == .hair_front ? fringeScale(d.depth, tuning.fringe) : 1
            let n = r.count / 2
            let role = d.roleString
            let eyeSide = role.hasSuffix("_L") ? "L" : role.hasSuffix("_R") ? "R" : ""
            let isEye = role.hasPrefix("eye_") || role.hasPrefix("iris_") || role.hasPrefix("shine_")
            let open = eyeSide == "L" ? drawnOpen(P.eyeLOpen) : eyeSide == "R" ? drawnOpen(P.eyeROpen) : 1
            let jEye: EyeJelly? = jellyOn && !eyeSide.isEmpty ? (eyeSide == "L" ? jelly.L : jelly.R) : nil
            // the happy squint fades as the lid closes, so a quick double blink always shuts tight
            let openEff = role.hasPrefix("eye_") ? drawnOpen(min(1.06, max(0, open - talkC.eyeHappySquint * smooth(0.25, 0.75, open)))) : open
            let squash = 0.12 + 0.88 * openEff
            let iris = role.hasPrefix("iris_"), shine = role.hasPrefix("shine_")
            var ix = 0.0, iy = 0.0
            if iris, let range = d.range {
                ix = P.eyeBallX * range[0] * gz + (jEye?.ix ?? 0)
                iy = -P.eyeBallY * range[1] * gz + (jEye?.iy ?? 0)
            }
            if shine, let range = d.range, shineLive || chained {
                ix = P.eyeBallX * range[0] * gz + (jEye?.sx ?? 0)
                iy = -P.eyeBallY * range[1] * gz + (jEye?.sy ?? 0)
            }
            var nx = ix, nk = 0.0
            if irisNasal && ix != 0, let nz = nasal[eyeSide], ix * nz.sign > nz.room {
                let far = min(ix * nz.sign, nz.room + (1 - irisNasalNarrow) * nz.w)
                nk = -(far - nz.room) / nz.w; nx = nz.sign * nz.room - nk * nz.inner
            }
            let hasTravel = { (q: LayerDef?) -> Bool in q?.range.map { $0[0] > 0 || $0[1] > 0 } ?? false }
            let lidIris = iris && irisLid && d.pivot != nil && hasTravel(d)
            let sib = shine ? L.irisRef : nil, sibD = sib?.def
            let lidShine = shine && shineLive && irisLid && d.pivot != nil && sibD?.pivot != nil && hasTravel(sibD)
            let lidTrack = lidIris || lidShine
            if lidIris { iy += irisDrop * (1 - squash) * ((L.pivC ?? d.pivot![1]) - (d.y + d.h / 2)) }
            else if lidShine { iy += irisDrop * (1 - squash) * ((sib!.pivC ?? sibD!.pivot![1]) - (sibD!.y + sibD!.h / 2)) }
            let jSq = iris && hasTravel(d) ? (jEye?.sq ?? 0) : 0
            if iris { L.soft = min(1, hypot(ix, iy) + abs(jSq) * 12 + (lidIris ? (1 - squash) * d.h / 2 : 0)) }
            else if shine, let sib, shineLive { L.soft = max(sib.soft, jEye.map { min(1, hypot($0.sx, $0.sy)) } ?? 0) }
            // the eyelash's end-of-blink overshoot on the upper lid: LashSpring for lidCurve eyes, the jelly for the others
            var lashOff = 0.0
            if !kfOff && role.hasPrefix("eye_") {
                if L.pivY != nil { lashOff = eyeSide == "L" ? lashSpring.l : eyeSide == "R" ? lashSpring.r : 0 }
                else if let jEye { lashOff = 0.88 * jEye.lo * smooth(0.15, 0.55, open) }
            }
            let twBase: Double = !shine ? 1 : shineLive ? (time > 0 ? twinkle(time + (eyeSide == "R" ? 1.3 : 0)) : 1)
                : chained ? twinkle(time + (eyeSide == "R" ? 1.3 : 0)) : 1
            let tw = shine && jEye != nil ? twBase * (1 + jEye!.sp) : twBase
            let tcx = d.x + d.w / 2, tcy = d.y + d.h / 2
            var rgx = 0.0, rgy = 0.0
            if let rigid = d.rigid { let hp = headXform(rigid[0], rigid[1], d.depth, P); rgx = hp.0 + neckBody.0; rgy = hp.1 + neckBody.1 }
            let irEmo = iris && hasTravel(d) ? talkC.irisEmotionScale : 1
            let irSx = (1 - 0.55 * jSq) * irEmo, irSy = (1 + jSq) * irEmo
            let cheekOn = d.id == "face" && talkC.cheekLiftPx > 0
            let glassesGain = d.id == "glasses" || d.role == "glasses" ? fx.relief : 0
            var o = [Float](); swap(&o, &L.out)
            if o.count != r.count { o = r }
            var ob: [Float]? = nil
            if L.outB != nil { ob = []; swap(&ob!, &L.outB!) }
            let wHead = L.wHead, dep = L.dep, wPhys1 = L.wPhys1, wPhys2 = L.wPhys2, wFront = L.wFront, wSway = L.wSway, wHold = L.wHold
            let browSide = L.browSide, browCap = L.browCap, wBrow = L.wBrow, wJaw = L.wJaw, browU = L.browU
            let pivY = L.pivY, wTwist = L.wTwist, wNeck = L.wNeck, fol = L.fol, folB = L.folB, alt = L.alt
            let skin = L.skin, altSkin = L.altSkin, kf = L.kf
            for i in 0..<n {
                var x = Double(r[2 * i]), y = Double(r[2 * i + 1])
                if tw != 1 { x = tcx + (x - tcx) * tw; y = tcy + (y - tcy) * tw }
                if jSq != 0 || irEmo != 1 { x = tcx + (x - tcx) * irSx; y = tcy + (y - tcy) * irSy }
                if cheekOn {
                    let cu = (abs((x - A.head.cx) / max(1, A.head.rx)) - 0.50) / 0.28
                    let cv = ((y - A.head.cy) / max(1, A.head.ry) - 0.26) / 0.22
                    let cw = exp(-(cu * cu + cv * cv))
                    if cw > 0.01 { y -= talkC.cheekLiftPx * cw }
                }
                if isEye, let pivot = d.pivot {
                    let py = pivY.map { Double($0[i]) } ?? pivot[1]
                    x += nx + nk * Double(r[2 * i]); y += iy
                    if !lidTrack || y > py {
                        let sq = lashOff != 0 && y < py ? squash + lashOff : squash
                        y = py + (y - py) * sq
                    }
                }
                if browSide[i] >= 0 {
                    var v = browLift[Int(browSide[i])]
                    if hasBrowCurve { v += browCurveDelta(Double(browU[i]), browCurve!, liftUp, liftDown) }
                    let sg: Double = v > 0 ? 1 : v < 0 ? -1 : 0
                    y -= sg * min(abs(v), Double(browCap[i])) * Double(wBrow[i])
                }
                if jawDrop > 0 && wJaw[i] > 0 { y += jawDrop * Double(wJaw[i]) }
                let wh = wHold != nil && holdK > 0 ? Double(wHead[i]) * (1 - holdK * Double(wHold![i])) : Double(wHead[i])
                var pt: (Double, Double)
                if let rigid = d.rigid {
                    let vx = x - rigid[0], vy = y - rigid[1]
                    pt = (rgx + vx * rc - vy * rs, rgy + vx * rs + vy * rc)
                } else {
                    let gzv = glassesGain > 0 ? glassesReliefZ((x - A.head.cx) / max(1, A.head.rx), glassesGain) : 0
                    pt = place(x, y, wh, (fringeL == 1 ? Double(dep[i]) : Double(dep[i]) * fringeL) + gzv,
                               Double(wPhys1[i]), Double(wPhys2[i]), Double(wFront[i]))
                    if swayX != 0 && wSway[i] > 0 { pt.0 += swayX * Double(wSway[i]) }
                }
                if let skin { let so = skinOffset(skin, i); pt.0 += so.0; pt.1 += so.1 }
                var X = pt.0, Y = pt.1
                if let wTwist, wTwist[i] > 0 { X += chinDx * Double(wTwist[i]) }
                if let wNeck, wNeck[i] > 0 {
                    let a = roll * Double(wNeck[i]), c = cos(a), s = sin(a)
                    let nx2 = A.head.cx + neckBody.0, ny2 = A.neckY + neckBody.1, dx = X - nx2, dy = Y - ny2
                    X = nx2 + dx * c - dy * s; Y = ny2 + dx * s + dy * c
                }
                let c = fol.map { Double($0[i]) } ?? 0, cB = folB.map { Double($0[i]) } ?? 0
                if c > 0 || cB > 0, let al = alt {
                    let k = 5 * i
                    let X0 = X, Y0 = Y
                    var q = place(x, y, Double(al[k + 1]), fringeB == 1 ? Double(al[k]) : Double(al[k]) * fringeB, Double(al[k + 2]), Double(al[k + 3]), Double(al[k + 4]))
                    if let altSkin { let so = skinOffset(altSkin, i); q.0 += so.0; q.1 += so.1 }
                    X += (q.0 - X0) * c; Y += (q.1 - Y0) * c
                    if ob != nil { ob![2 * i] = Float(X0 + (q.0 - X0) * cB); ob![2 * i + 1] = Float(Y0 + (q.1 - Y0) * cB) }
                } else if ob != nil { ob![2 * i] = Float(X); ob![2 * i + 1] = Float(Y) }
                if let kf {
                    var dx = 0.0, dy = 0.0
                    for k in 0..<min(kw.count, kf.count) {
                        if let f = kf[k], kw[k] != 0 { dx += kw[k] * Double(f[2 * i]); dy += kw[k] * Double(f[2 * i + 1]) }
                    }
                    if dx != 0 || dy != 0 {
                        let a = roll * wh, c = cos(a), s = sin(a)
                        let ox = dx * c - dy * s, oy = dx * s + dy * c
                        X += ox; Y += oy
                        if ob != nil { ob![2 * i] += Float(ox); ob![2 * i + 1] += Float(oy) }
                    }
                }
                o[2 * i] = Float(X); o[2 * i + 1] = Float(Y)
            }
            swap(&o, &L.out)
            if ob != nil { swap(&ob!, &L.outB!) }
            if softOn, let sets = L.inParts { applySoft(L, sets, softC, softS) }
        }
        hairBuf = hb
    }

    // MARK: Soft parts and touch

    /// the ears' springs, one physics sub-step: each root where the head puts it (and the torso under the head)
    private func stepSoft(_ dt: Double, _ t: Double, _ gain: Double) {
        let P = params, A = model!.anchors, S = soft!
        let nb = bodyOffset(A.head.cx, A.neckY, P)
        let roll = P.angleZ * .pi / 180 * rig.roll * tuning.turn
        for R in S.turns {
            let hp = headXform(R.root.0, R.root.1, 0, P)
            S.step(R, SoftInput(dt: dt, time: t, gain: gain, root: (hp.0 + nb.0, hp.1 + nb.1), roll: roll, mouth: nil, breath: nil))
        }
        S.settle()
    }

    /// the cheeks' and the masses' springs, one physics sub-step
    private func stepShift(_ dt: Double, _ t: Double, _ cheek: Double, _ mass: Double) {
        let P = params, S = soft!
        let breath = P.breath * tuning.breath * rig.breath * rig.body.breath
        for R in S.shifts {
            var w: (Double, Double)
            if let M = R.mass {
                let c = R.anchor, hd = M.head
                let b = bodyOffset(c.0, c.1, P, false)
                w = (b.0 + c.0, b.1 + c.1)
                if fb == nil {
                    let sx = lastView.sx, sy = lastView.sy
                    if move.x != 0 && sx.isFinite && sx != 0 { w.0 += (move.x * 2) / abs(sx) }
                    if move.y != 0 && sy.isFinite && sy != 0 { w.1 -= (move.y * 2) / abs(sy) }
                }
                w.0 += hd.0 * P.angleX + hd.2 * P.angleZ; w.1 -= hd.1 * P.angleY
            } else { w = R.anchor }
            S.stepShift(R, SoftInput(dt: dt, time: t, gain: R.mass != nil ? mass : cheek, root: w, roll: 0, mouth: P.mouthOpen, breath: breath))
        }
    }

    /// each vertex in a part's field moves by the part's motion, worked out from its place at rest
    private func applySoft(_ L: PuppetLayer, _ sets: [(k: Int, i: [Int32], d: [Float])], _ rc: Double, _ rs: Double) {
        let runs = soft!.runs
        var o = [Float](); swap(&o, &L.out)
        var ob = L.outB
        for s in sets { moveVertices(runs[s.k], s.i, s.d, &o, &ob, rc, rs) }
        swap(&o, &L.out)
        if ob != nil { L.outB = ob }
    }

    /// the touch reaction as this model plays it, looked up again only when it or the model's expressions change
    private func touchIds() -> ReactionIds? {
        guard let r = touchReaction, let model else { return nil }
        let key = (Optional(r), model.expressions?.count ?? -1)
        if let k = reactIdsKey, k.0 == key.0, k.1 == key.1 { return reactIdsValue }
        reactIdsKey = key
        reactIdsValue = reactionIds(model.expressions ?? [], r)
        return reactIdsValue
    }

    /// the touch reaction, a frame: the expression the run of presses picks, the faces eased toward it
    private func stepReaction(_ dt: Double, _ cheekGain: Double) {
        reactSmile = 0
        guard let S = soft, S.hasCheeks else { reactFaces = []; return }
        let ids = touchIds()
        if !(cheekGain > 0) || (ids != nil && ids!.tap == nil && ids!.pool.isEmpty && runFace == nil && ids!.poke == nil && ids!.many == nil && ids!.hold == nil) {
            reactFaces = []; return
        }
        let held = S.held != nil, t = S.touchT
        let id = ids.flatMap { reactionPick($0, pressN, t, held, time, runFace) }
        let other = (smileChosen && id != "smile") || expr.contains { $0.key != id && $0.value > 0.01 }
        let keep = max(0, min(1, 1 - away))
        let on = id != nil ? reactionOn(time, t, held, touchReaction?.weight, touchReaction?.tap ?? 0, other) * keep : 0
        reactFaces = stepReactions(reactFaces, id, on, dt)
        reactSmile = id == "smile" ? on : 0
    }

    /// the touch reaction's face on top and its weight as shown now; nil when none shows
    public var touchReactionShown: (expression: String, weight: Double)? { reactFaces.last.map { ($0.id, $0.shown) } }

    public enum TouchPhase: Sendable { case down, move, up, cancel }

    /// A pointer on a cheek, which a press dents, a drag pulls and letting go springs back; while held the touch reaction
    /// shows. (x, y): model px as the last frame drew them (viewToModel). `down` returns whether a cheek took the pointer
    @discardableResult public func touch(_ phase: TouchPhase, _ x: Double, _ y: Double) -> Bool {
        guard let S = soft, model != nil else { return false }
        if phase == .down {
            guard S.hasCheeks, x.isFinite, y.isFinite, partsGains(tuning).cheek > 0 else { return false }
            let face = byId["face"] ?? layers.first { L in L.def.group == .head && (L.inParts?.contains { S.runs[$0.k].cheek != nil } ?? false) && shown(L) }
            let rest = face.flatMap { restOn($0.rest, $0.out, $0.tri, x, y) } ?? (x, y)
            var best: SoftRun?, most = PartK.take
            for R in S.shifts where R.cheek != nil {
                let w = R.field.at(rest.0, rest.1)
                if w > most { most = w; best = R }
            }
            guard let best else { return false }
            let ids = touchIds(), gap = ids?.gap ?? PartK.reactGap
            if !reactionGoesOn(S.touchT, time, gap) {
                if let pool = ids?.pool, !pool.isEmpty, let rnd = reactRandom { runFace = reactionDraw(pool, ownFace, rnd) } else { runFace = nil }
                ownFace = runFace ?? ids?.tap
            }
            pressN = reactionRun(pressN, S.touchT, time, gap)
            S.touchDown(best, at: (x, y), rest: rest, time: time)
            // how steeply the dent there bends the meshes drawn
            let k = S.runs.firstIndex { $0 === best }!, c = best.cheek!, rp = PartK.dentR * min(c.radius.0, c.radius.1)
            var bend = 0.0
            for L in layers {
                for s in L.inParts ?? [] where s.k == k {
                    var env = [Double](repeating: 0, count: L.rest.count / 2)
                    for j in 0..<s.i.count { env[Int(s.i[j])] = Double(s.d[4 * j + 1]) }
                    bend = max(bend, dentNormOf(L.rest, L.tri, env, best.pressAt, rp))
                }
            }
            if bend > 0 { best.dentNorm = bend }
            return true
        }
        guard let R = S.held else { return false }
        if phase == .move {
            let dx = x - R.hold.at.0, dy = y - R.hold.at.1, (c, s) = softRoll
            S.touchMove(dx * c + dy * s, -dx * s + dy * c, time: time)
        } else { S.touchUp(time, cancel: phase == .cancel) }
        return true
    }
    /// whether a pointer holds a cheek
    public var touching: Bool { soft?.held != nil }

    // MARK: Draw list

    /// the frame for a drawing buffer of w x h pixels: the view transform, the eyes' mask pass and the draw commands
    public func frame(width w: Double, height h: Double) -> PuppetFrame {
        guard let model, w >= 1, h >= 1 else { return PuppetFrame(sx: 1, sy: 1, ox: 0, oy: 0, maskEyes: [], commands: []) }
        let MW = model.canvas.w, MH = model.canvas.h
        let V = view, M = move, A = model.anchors, hd = A.head
        // what the camera fits (model px): the canvas, or on a full-body model its head-chest frame, the whole figure or down
        // to the knees (fit). cx2 / cy2: twice its centre
        let F = A.frame != nil ? fitBox(focusHead ? .frame : fit, A, model.canvas, fb) : nil
        let BW = F.map { $0[2] - $0[0] } ?? MW, BH = F.map { $0[3] - $0[1] } ?? MH
        let cx2 = F.map { $0[0] + $0[2] } ?? MW, cy2 = F.map { $0[1] + $0[3] } ?? MH
        func offY(_ k: Double, _ y: Double) -> Double { (focusHead ? -(hd.cy + hd.ry * 0.15) * (2 * k) / h : -cy2 * k / h) + panY - 2 * y }
        func bottom(_ k: Double, _ oy: Double) -> Double { -(MH * (2 * k) / h + oy) }
        let base = min(w / BW, h / BH) * zoom
        let allowed = cutBottom ? max(bottom(base * V.s, offY(base * V.s, V.y)), -1) : 0
        let feet = fb != nil && F == nil && !focusHead
        func place(_ k: Double) -> Double {
            var o = offY(k, V.y + M.y)
            if cutBottom { o += max(0, bottom(k, o) - allowed) }
            // the whole figure scales with the webcam's distance about the ground line, where it stands
            if feet { o += (MH - 2 * fb!.groundY) * (k - base * V.s) / h }
            return o
        }
        var s = base * V.s * M.s, oy = place(s)
        // an action's growth (approach) keeps the top of the figure in view
        if actS > 1 {
            func top(_ k: Double, _ o: Double) -> Double { -(A.topY * 2 * k / h + o) }
            let k0 = s / actS, t0 = top(k0, place(k0)), lim = max(t0, 1 - 2 * FB.topRoom)
            if t0 < 1 && top(s, oy) > lim {
                if feet {
                    var lo = k0, hi = s
                    for _ in 0..<20 { let m = (lo + hi) / 2; if top(m, place(m)) > lim { hi = m } else { lo = m } }
                    s = lo; oy = place(s)
                } else { oy += top(s, oy) - lim }
            }
        }
        let sx = (2 * s) / w, sy = (2 * s) / h
        // a full-body model takes the sideways move as a sway from the ankles (fbPose): sliding it would slide the feet
        let ox = (focusHead ? -hd.cx * sx : -cx2 * s / w) + 2 * (V.x + (fb != nil ? 0 : M.x))
        lastView = (sx, sy, ox, oy, w, h)

        // the mask pass: the whites of the eyes whose iris sits off them (softIris)
        var maskEyes: [(layer: Int, channel: Int)] = []
        for L in layers { L.maskCh = -1 }
        if softIris {
            for L in layers {
                guard L.def.roleString.hasPrefix("iris_"), let clip = L.def.clip, let parent = byId[clip], parent.hasMask, L.soft > 0,
                      parent.maskCh < 0, maskEyes.count < 4 else { continue }
                if hidden.contains(L.def.id) || hidden.contains(parent.def.id) { continue }
                parent.maskCh = maskEyes.count
                maskEyes.append((parent.index, parent.maskCh))
            }
        }

        var cmds: [DrawCommand] = []
        cmds.reserveCapacity(layers.count + 12)
        func draw(_ L: PuppetLayer, _ tex: DrawCommand.Texture, _ alpha: Double, _ verts: DrawCommand.Vertices = .out, cut: Float = 0,
                  mode: Int32 = 0, channel: Int = 0, soft: Double = 0, stencil: DrawCommand.Stencil = .none,
                  blend: DrawCommand.Blend = .normal, light: SIMD4<Float> = .zero) {
            var c = DrawCommand(layer: L.index, texture: tex, alpha: Float(alpha), vertices: verts, cut: cut, mode: mode,
                                maskChannel: channel, soft: Float(soft), stencil: stencil)
            c.blend = blend; c.light = light
            cmds.append(c)
        }
        let P = params
        func drawMouth(_ L: PuppetLayer, _ a: Double) {
            let m = min(1, max(0, P.mouthOpen)), f = min(mouthFrame, L.frameCount - 1)
            let py = L.def.pivot?[1] ?? L.def.y
            let k = frameKind[f] == "half" ? 0.88 + 0.12 * frameEase(f, m) : 0.9 + 0.1 * frameEase(f, m)
            var verts: DrawCommand.Vertices = .out
            if f > 0 && f != vis["shut"] {
                var v = L.out
                let fade: [Float]? = chinFollow ? L.wJaw : nil
                for i in stride(from: 1, to: v.count, by: 2) {
                    v[i] += Float((Double(L.rest[i]) - py) * (k - 1) * (fade.map { 1 - Double($0[i >> 1]) } ?? 1))
                }
                verts = .custom(v)
            }
            draw(L, .frame(f), a, verts)
        }
        let lastExpr = talkLeft > 0 ? (layers.lastIndex { $0.def.role == "expr" } ?? -1) : -1
        var deferred: (PuppetLayer, Double)?
        let lastBrow = layers.lastIndex { $0.def.id == "brows" || $0.def.role == "expr_brows" } ?? -1
        var newBrows = lastBrow < 0
        func drawNewBrows() {
            newBrows = true
            if headHidden { return }
            for E in layers where E.hasBrowTex && E.def.role == "expr" && !hidden.contains(E.def.id) {
                let a = exprAlpha(E.def) * moodAlpha(E.def)
                if a > 0.01 { draw(E, .browTex, a, .outB) }
            }
        }
        var ref = 0
        let fx = self.fx, bs = fx.shadow, gs = fx.shading
        let shadowOn = bs > 0 && !headHidden && bangs != nil && bangs!.def.depth > 0
        let glossOn = gs > 0 && !headHidden
        var headCtr = (hd.cx, hd.cy)
        if glossOn {
            let nb = bodyOffset(hd.cx, A.neckY, P), hp = headXform(hd.cx, hd.cy, 0, P)
            headCtr = (hp.0 + nb.0, hp.1 + nb.1)
        }
        func f4(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> SIMD4<Float> { SIMD4(Float(a), Float(b), Float(c), Float(d)) }
        var faceStencil = false
        for (li, L) in layers.enumerated() {
            let d = L.def, role = d.roleString
            if let dl = deferred, li > lastExpr { drawMouth(dl.0, dl.1); deferred = nil }
            if !newBrows && li > lastBrow { drawNewBrows() }
            if hidden.contains(d.id) || (d.group == .body ? bodyHidden : headHidden) { continue }
            let ma = moodAlpha(d)
            if ma <= 0.01 { L.stencilRef = 0; continue }
            // the bangs' shadow: softly multiplied onto the face silhouette right behind the bangs
            if L === bangs && shadowOn && faceStencil {
                let fh = max(40, A.face[3] - A.face[1])
                let angX = P.angleX / 30, angY = P.angleY / 30
                let flAvg = 0.5 * (hairField.frontL[0].x + hairField.frontL[1].x + hairField.frontR[0].x + hairField.frontR[1].x)
                let bangX = (chains["front"]![0].x + chains["front"]![1].x + flAvg) * 0.5
                let sdx = (-angX * 0.032 * fh + bangX * 0.36) * bs
                let sdy = (0.025 * fh + angY * 0.020 * fh) * bs
                for (kOff, aTap) in [(0.48, 0.088 * bs), (1.0, 0.062 * bs)] {
                    let oxS = Float(sdx * kOff), oyS = Float(sdy * kOff)
                    var sv = L.out
                    for i in stride(from: 0, to: sv.count, by: 2) { sv[i] += oxS; sv[i + 1] += oyS }
                    draw(L, .main, min(0.18, aTap), .custom(sv), mode: 3, stencil: .test(251), blend: .multiply)
                }
            }
            if (role == "hole" || role == "edge" || role == "edge_wide") && !masks { continue }
            if role == "mouth" && L.frameCount >= 3 {
                if li < lastExpr { deferred = (L, ma) } else { drawMouth(L, ma) }
                continue
            }
            if role == "expr" {
                let a = exprAlpha(d), e = eyesAlpha(L, a)
                let tex: DrawCommand.Texture = talkLeft > 0 && L.hasTalk ? .talk : .main
                if e == a { if a > 0.01 { draw(L, tex, a * ma) } }
                else if max(a, e) > 0.01, let z = L.eyeZone {
                    // a smile patch between hidden and whole: its eyes as switched, the rest of it as weighed
                    var c = DrawCommand(layer: L.index, texture: tex, alpha: Float((a > 0.01 ? a : 0) * ma), vertices: .out, cut: 0, mode: 7,
                                        maskChannel: 0, soft: 0, stencil: .none)
                    c.eyesL = SIMD4(z[0], z[1], z[2], z[3]); c.eyesR = SIMD4(z[4], z[5], z[6], z[7]); c.zone = Float(e * ma)
                    cmds.append(c)
                }
                continue
            }
            if role == "expr_brows" {
                let a = exprAlpha(d)
                if a > 0.01 { draw(L, .main, a * ma) }
                continue
            }
            if d.id == "brows" {
                var fade = 0.0
                for E in layers where E.def.role == "expr" && (E.def.brows == "redrawn" || E.hasBrowTex) && !hidden.contains(E.def.id) {
                    fade = max(fade, exprAlpha(E.def))
                }
                let a = (1 - fade) * (browStyleValue?.overBangsAlpha ?? 1)
                if a > 0.01 { draw(L, .main, a * ma) }
                continue
            }
            if role.hasPrefix("lid_") {
                let open = drawnOpen(role == "lid_L" ? P.eyeLOpen : P.eyeROpen)
                let a = 1 - smooth(0.05, 0.35, open)
                if a > 0.01 { draw(L, .main, a * ma) }
                continue
            }
            if role.hasPrefix("eye_") {
                let open = drawnOpen(role == "eye_L" ? P.eyeLOpen : P.eyeROpen)
                draw(L, .main, eyeFade(open, blinkHandover) * ma)
                L.stencilRef = 0
                if L.hasMask && L.maskCh < 0 {
                    ref = (ref % 250) + 1
                    L.stencilRef = ref
                    draw(L, .mask, 1, cut: 0.5, stencil: .write(UInt8(ref)))
                }
                continue
            }
            if role == "blush" {
                var a = 0.0
                for (k, v) in d.blush ?? [:] { a += v * exprValue(k) }
                if a > 0.01 { draw(L, .main, min(1, a) * ma) }
                continue
            }
            if role.hasPrefix("iris_") || role.hasPrefix("shine_") {
                let parent = d.clip.flatMap { byId[$0] }
                let open = drawnOpen(role.hasSuffix("_L") ? P.eyeLOpen : P.eyeROpen)
                let alpha = eyeFade(open, blinkHandover) * ma
                if let parent, parent.maskCh >= 0 {
                    draw(L, .main, alpha, mode: 2, channel: parent.maskCh, soft: L.soft)
                } else if let parent, parent.stencilRef > 0 {
                    draw(L, .main, alpha, stencil: .test(UInt8(parent.stencilRef)))
                }
                // the upper lid's eye-socket shadow (after the iris, before the highlights)
                if glossOn && role.hasPrefix("iris_"), let parent, parent.hasMask, open > 0.12 {
                    var yMin = Float.infinity, yMax = -Float.infinity
                    for i in stride(from: 1, to: parent.out.count, by: 2) { let yv = parent.out[i]; if yv < yMin { yMin = yv }; if yv > yMax { yMax = yv } }
                    if yMax > yMin + 4 {
                        draw(parent, .mask, min(0.065, 0.045 * eyeFade(open, blinkHandover) * gs), mode: 6, blend: .multiply,
                             light: SIMD4(0, yMin, 0, yMax - yMin))
                    }
                }
                continue
            }
            draw(L, .main, ma)
            if d.group == .body && glossOn && abs(body.yaw) > 0.5 {
                // the far side of a turned torso and skirt, a little darker (none at rest)
                let bodyTurn = min(1, abs(body.yaw) / 22)
                let bodySpan = max(120, (A.face[2] - A.face[0]) * (fb != nil ? 1.75 : 1.45))
                let bodyCy = fb != nil ? (A.neckY + (A.body?.hemY ?? fb!.hy)) * 0.52 : (A.neckY + A.bottomY) * 0.5
                draw(L, .main, min(0.095, 0.068 * bodyTurn * gs) * ma, mode: 5, blend: .multiply,
                     light: f4(headCtr.0, bodyCy, bodySpan, body.yaw < 0 ? -1 : 1))
            }
            if d.id == "face" {
                // the far cheek of a turned face (none when angleX is 0)
                if glossOn && abs(P.angleX) > 0.5 {
                    let turnFrac = min(1, abs(P.angleX) / 30)
                    draw(L, .main, min(0.10, 0.072 * turnFrac * gs) * ma, mode: 5, blend: .multiply,
                         light: f4(headCtr.0, headCtr.1, hd.rx, P.angleX < 0 ? -1 : 1))
                }
                if shadowOn {
                    draw(L, .main, 1, cut: 0.45, stencil: .write(251))
                    faceStencil = true
                }
            }
            // the hair's ring of light, gliding across the bangs as the head turns and nods
            if L === bangs && glossOn {
                let angX = P.angleX / 30, angY = P.angleY / 30
                let flAvg = 0.5 * (hairField.frontL[0].x + hairField.frontR[0].x)
                let gx = headCtr.0 + angX * 0.34 * hd.rx + (chains["front"]![0].x + flAvg) * 0.40
                let gy = headCtr.1 - 0.47 * hd.ry - angY * 0.22 * hd.ry
                draw(L, .main, min(0.21, 0.155 * gs) * ma, mode: 4, blend: .glow, light: f4(gx, gy, hd.rx, hd.ry * 0.76))
            }
        }
        if let dl = deferred { drawMouth(dl.0, dl.1) }
        if !newBrows { drawNewBrows() }
        return PuppetFrame(sx: Float(sx), sy: Float(sy), ox: Float(ox), oy: Float(oy), maskEyes: maskEyes, commands: cmds)
    }

    /// An attachment point that follows the same deformation and projection as the last frame: its place as shares of the
    /// view from its top left, its clockwise turn (rad) and the attachment's width as a share of the view's width
    public enum AnchorName: String, Sendable, CaseIterable { case head, eyes, crown, body }
    public struct AttachmentAnchor: Sendable, Equatable { public var x, y, rotation, scale: Double }
    public func anchor(_ name: AnchorName) -> AttachmentAnchor? {
        guard let model else { return nil }
        let A = model.anchors, P = params, h = A.head
        let isBody = name == .body
        let neck = isBody ? (0, 0) : bodyOffset(h.cx, A.neckY, P)
        let v = lastView
        func point(_ px: Double, _ py: Double) -> (Double, Double) {
            var o: (Double, Double)
            if !isBody { o = headXform(px, py, 0, P); o.0 += neck.0; o.1 += neck.1 }
            else { let b = bodyOffset(px, py, P); o = (px + b.0, py + b.1) }
            return ((o.0 * v.sx + v.ox + 1) / 2, (o.1 * v.sy + v.oy + 1) / 2)
        }
        func projected(_ c: (Double, Double), _ e: (Double, Double)) -> AttachmentAnchor {
            let dx = e.0 - c.0, dy = (e.1 - c.1) * (v.h / max(1, v.w))
            return AttachmentAnchor(x: c.0, y: c.1, rotation: atan2(dy, dx), scale: hypot(dx, dy) * 2)
        }
        switch name {
        case .eyes:
            guard let eyes = A.eyes, !eyes.isEmpty else { return nil }
            if eyes.count >= 2 {
                let sorted = eyes.prefix(2).sorted { ($0[0] + $0[2]) < ($1[0] + $1[2]) }
                let lx = (sorted[0][0] + sorted[0][2]) / 2, ly = (sorted[0][1] + sorted[0][3]) / 2
                let rx = (sorted[1][0] + sorted[1][2]) / 2, ry = (sorted[1][1] + sorted[1][3]) / 2
                return projected(point((lx + rx) / 2, (ly + ry) / 2), point(rx, ry))
            }
            let e = eyes[0], cx = (e[0] + e[2]) / 2, cy = (e[1] + e[3]) / 2
            return projected(point(cx, cy), point(e[2], cy))
        case .crown:
            let cy = max(A.topY, min(h.cy - h.ry, A.hairRootY))
            return projected(point(h.cx, cy), point(h.cx + h.rx, cy))
        default:
            let x = name == .head ? h.cx : A.chest?.cx ?? h.cx
            let y = name == .head ? h.cy : A.chest?.cy ?? (A.neckY + (fb?.hy ?? A.bottomY)) / 2
            let radius = name == .head ? h.rx : h.rx * 1.5
            return projected(point(x, y), point(x + radius, y))
        }
    }

    /// a point on the view (points from its top-left, in a view `size` points large) in model px, as the last frame drew it
    public func viewToModel(_ px: Double, _ py: Double, viewWidth: Double, viewHeight: Double) -> (Double, Double) {
        let v = lastView
        let cx = (2 * px) / max(1, viewWidth) - 1, cy = (2 * py) / max(1, viewHeight) - 1
        return ((cx - v.ox) / v.sx, (cy - v.oy) / v.sy)
    }

    /// a flick at model point (x, y): every chain passing near it is thrown. Returns how many chains it moved
    @discardableResult public func poke(_ x: Double, _ y: Double, strength: Double = 1) -> Int {
        var hit = 0
        for C in chainRuns {
            let R = C.R, m = R.count / 2, reach = 1.5 * (C.def.sigma ?? 40) + 20
            var near = Double.infinity
            for j in 0..<m { near = min(near, hypot(R[2 * j] - x, R[2 * j + 1] - y)) }
            if near > reach { continue }
            hit += 1
            let side: Double = x < R[0] ? 1 : -1
            for j in 1..<m {
                let k = (1 - near / reach) * C.s[j] * 9 * strength
                C.q[2 * j] -= side * k; C.q[2 * j + 1] += k * 0.3
            }
        }
        return hit
    }

    /// springs back to rest (eval / screenshots must not inherit wind sway)
    public func resetPhysics() {
        for C in chainRuns {
            C.p = C.R; C.q = C.R
            C.disp = [Double](repeating: 0, count: C.disp.count); C.beta = [Double](repeating: 0, count: C.beta.count)
            C.started = false; C.moving = false
        }
        for k in chains.keys { chains[k] = [Spring2(), Spring2()] }
        hairField = HairFieldState()
        jelly = (EyeJelly(), EyeJelly())
        lastHead = (0, 0, 0)
        drive.started = false
        sway = SwayState()
        body = (0, 0)
        bust = (0, 0, 0, 0, 0, 0)
        fbm = (0, 0, 0, 0, 0, 0, 0)
        crouch = 0; dip = 0; pv.roll = .nan
        soft?.reset()
        reactFaces = []; pressN = 0; reactSmile = 0
        lashSpring.reset(drawnOpen(params.eyeLOpen), drawnOpen(params.eyeROpen))
    }

    /// The keyforms measured again after the feel settings' turn, nod, fringe or hairRest changed: the motion going on is kept
    public func retune() {
        guard let K = kfFile, model != nil else { return }
        let runs = chainRuns.map { ($0.p, $0.q, $0.disp, $0.beta, $0.started, $0.moving) }
        let keepChains = chains, keepHF = hairField, keepJelly = jelly
        let keepLH = lastHead, keepDrive = drive, keepBody = body, keepBust = bust, keepFbm = fbm, keepSway = sway
        let keepCrouch = crouch, keepDip = dip, keepKfOff = kfOff, keepReact = reactFaces
        let softKeep = soft
        soft = nil
        resetPhysics()
        keys = []; kfPair = nil
        for L in layers { L.kf = nil }
        prepareKeyforms(K)
        for (C, r) in zip(chainRuns, runs) { C.p = r.0; C.q = r.1; C.disp = r.2; C.beta = r.3; C.started = r.4; C.moving = r.5 }
        chains = keepChains; hairField = keepHF; jelly = keepJelly
        lastHead = keepLH; drive = keepDrive; body = keepBody; bust = keepBust; fbm = keepFbm; sway = keepSway
        crouch = keepCrouch; dip = keepDip; kfOff = keepKfOff; reactFaces = keepReact
        soft = softKeep
        pv.roll = .nan
    }

    /// the feel settings, live: a change of turn, nod, fringe or hairRest measures the keyforms again
    public func setTuning(_ t: Tuning) {
        let re = t.turn != tuning.turn || t.nod != tuning.nod || t.fringe != tuning.fringe || t.hairRest != tuning.hairRest
        tuning = t
        if re { retune() }
    }

    /// For tools: every layer drawn in the last frame, bottom first, with its mesh at rest and as drawn, and its triangles
    public func meshes() -> [(id: String, rest: [Float], out: [Float], tri: [UInt32])] {
        layers.filter { shown($0) }.map { ($0.def.id, $0.rest, $0.out, $0.tri) }
    }

    /// the head ellipse in model px, and the canvas size: what the idle motion's pointer follow needs
    public var headInfo: (cx: Double, cy: Double, rx: Double, ry: Double)? {
        guard let h = model?.anchors.head else { return nil }
        return (h.cx, h.cy, h.rx, h.ry)
    }
}

/// where (X, Y) of the frame is at rest on this mesh (model px), nil off it
func restOn(_ r: [Float], _ o: [Float], _ t: [UInt32], _ X: Double, _ Y: Double) -> (Double, Double)? {
    var i = 0
    while i + 2 < t.count {
        let a = 2 * Int(t[i]), b = 2 * Int(t[i + 1]), c = 2 * Int(t[i + 2]); i += 3
        let ax = Double(o[a]), ay = Double(o[a + 1]), bx = Double(o[b]), by = Double(o[b + 1]), cx = Double(o[c]), cy = Double(o[c + 1])
        if (X < ax && X < bx && X < cx) || (X > ax && X > bx && X > cx) || (Y < ay && Y < by && Y < cy) || (Y > ay && Y > by && Y > cy) { continue }
        let d = (by - cy) * (ax - cx) + (cx - bx) * (ay - cy)
        if abs(d) < 1e-6 { continue }
        let u = ((by - cy) * (X - cx) + (cx - bx) * (Y - cy)) / d, v = ((cy - ay) * (X - cx) + (ax - cx) * (Y - cy)) / d, w = 1 - u - v
        if u < -1e-4 || v < -1e-4 || w < -1e-4 { continue }
        return (u * Double(r[a]) + v * Double(r[b]) + w * Double(r[c]), u * Double(r[a + 1]) + v * Double(r[b + 1]) + w * Double(r[c + 1]))
    }
    return nil
}
