// The effects' motion (runtime/dynamics.ts, format 4.3 tuning; pure arithmetic): L/R hair springs, the eyes' give, the
// face's and the glasses' relief, the shoulders' and a full body's twist, talk coupling, a full body's hem.
import Foundation

/// how strong each effect is in a frame: 0 unless turned on, at most 1.5; `shine` a switch
public struct Effects: Sendable, Equatable {
    public var lash = 0.0, shading = 0.0, shadow = 0.0, relief = 0.0, twist = 0.0, hem = 0.0, waist = 0.0
    public var hairWave = 0.0, talk = 0.0, jelly = 0.0, shine = 0.0
    public static let none = Effects()
}

/// the effects a frame draws: none on a mascot, none at physicsScale 0
public func effectsOf(_ t: Tuning, mascot: Bool, keyforms: Bool, physicsScale: Double) -> Effects {
    if mascot || !(physicsScale > 0) { return .none }
    func g(_ v: Double?) -> Double { if let v, v > 0 { return min(1.5, v) }; return 0 }
    let relief = g(t.relief), wave = g(t.fullBodyWave)
    return Effects(lash: g(t.lashBounce), shading: g(t.shading), shadow: g(t.bangsShadow), relief: keyforms ? 0 : relief, twist: relief,
                   hem: wave, waist: wave, hairWave: g(t.hairWave), talk: g(t.talkCoupling), jelly: g(t.eyeJelly), shine: (t.eyeShine ?? 0) > 0 ? 1 : 0)
}

/// a hair spring segment: offset from rest and velocity
public struct Spring2: Sendable { public var x = 0.0, y = 0.0, vx = 0.0, vy = 0.0 }
struct Throw { var vx, vy, tipX, tipY: Double }
let chainThrow = Throw(vx: 0.06, vy: 0.04, tipX: 1.6, tipY: 1.4)
private let fieldThrow = Throw(vx: 0.085, vy: 0.055, tipX: 1.78, tipY: 1.52)

struct HairFieldState {
    var frontL = [Spring2(), Spring2()], frontR = [Spring2(), Spring2()]
    var sideL = [Spring2(), Spring2()], sideR = [Spring2(), Spring2()]
    var backL = [Spring2(), Spring2()], backR = [Spring2(), Spring2()]
}

struct EyeJelly {
    var gx = 0.0, gy = 0.0, open = 1.0, started = false
    var ix = 0.0, ivx = 0.0, iy = 0.0, ivy = 0.0, sq = 0.0, vsq = 0.0
    var sx = 0.0, svx = 0.0, sy = 0.0, svy = 0.0, sp = 0.0, vsp = 0.0
    var lo = 0.0, vlo = 0.0
}

/// one step of a two-segment hair spring (root, tip)
func stepSpring2(_ pair: inout [Spring2], _ dt: Double, _ k1: Double, _ c1: Double, _ g: Double, _ k2: Double, _ c2: Double, _ t: Throw,
                 _ vx: Double, _ vy: Double, _ ax: Double, _ ay: Double, _ drive: Double,
                 _ wind: Double, _ grav: Double, _ s: Double, _ lim: Double) {
    var a = pair[0], b = pair[1]
    var fx = -k1 * (a.x - wind - grav) - c1 * a.vx - vx * g * k1 * t.vx * s
    var fy = -k1 * a.y - c1 * a.vy - vy * g * k1 * t.vy * s
    if drive != 0 { let m = drive * s; fx -= ax * m; fy -= ay * m }
    a.vx += fx * dt; a.vy += fy * dt; a.x += a.vx * dt; a.y += a.vy * dt
    let bx = -k2 * (b.x - a.x * t.tipX) - c2 * b.vx
    let by = -k2 * (b.y - a.y * t.tipY) - c2 * b.vy
    b.vx += bx * dt; b.vy += by * dt; b.x += b.vx * dt; b.y += b.vy * dt
    for i in 0..<2 {
        var q = i == 0 ? a : b
        q.x = max(-lim, min(lim, q.x)); q.y = max(-lim * 0.6, min(lim * 0.6, q.y))
        if i == 0 { a = q } else { b = q }
    }
    pair[0] = a; pair[1] = b
}

/// the L/R hair springs, a physics sub-step on (hair_wave)
func stepHairField(_ hf: inout HairFieldState, _ dt: Double, _ time: Double, _ P: Params, _ tuning: Tuning,
                   _ front: [Double], _ back: [Double], _ side: [Double]?, _ drive: [Double]?, _ windScale: Double, _ lim: Double,
                   _ physicsScale: Double, _ hairWave: Double, _ vx: Double, _ vy: Double, _ dvAx: Double, _ dvAy: Double, _ fullBody: Bool = false) {
    if !(hairWave > 0) { hf = HairFieldState(); return }
    let sF = physicsScale * (tuning.hairFront ?? tuning.hair) * hairWave
    let sB = physicsScale * (tuning.hairBack ?? tuning.hair) * hairWave
    let sideLim = lim, backLim = fullBody ? lim * 1.35 : lim, fbBoost = fullBody ? 1.25 : 1.0
    let (fk1, fc1, fg, fk2, fc2) = (front[0], front[1], front[2], front[3], front[4])
    let (bk1, bc1, bg, bk2, bc2) = (back[0], back[1], back[2], back[3], back[4])
    let sd = side ?? back
    let (sk1, sc1, sg, sk2, sc2) = (sd[0], sd[1], sd[2], sd[3], sd[4])
    let dF = drive?[0] ?? 0, dB = drive.map { $0[1] } ?? 0, dS = drive.map { $0.count > 2 ? $0[2] : $0[0] } ?? 0
    let turnFlare = (P.angleX / 30) * 0.14 * lim
    let trailL = max(0, turnFlare) - max(0, -turnFlare) * 0.25
    let trailR = max(0, -turnFlare) - max(0, turnFlare) * 0.25
    stepSpring2(&hf.frontL, dt, fk1 * 0.78, fc1 * 0.80, fg * 1.12, fk2 * 0.72, fc2 * 0.78, fieldThrow, vx, vy, dvAx, dvAy, dF * 1.15,
                sin(time * 2.35 + 0.9) * 0.85 * sF * windScale - trailL * 0.22 * sF, -P.angleZ * 0.22 * sF, sF, lim)
    stepSpring2(&hf.frontR, dt, fk1 * 0.68, fc1 * 0.74, fg * 1.20, fk2 * 0.64, fc2 * 0.72, fieldThrow, vx, vy, dvAx, dvAy, dF * 1.22,
                sin(time * 2.70 + 2.55) * 0.92 * sF * windScale + trailR * 0.22 * sF, -P.angleZ * 0.25 * sF, sF, lim)
    stepSpring2(&hf.sideL, dt, sk1 * 0.86, sc1 * 0.82, sg * 1.18, sk2 * 0.78, sc2 * 0.80, fieldThrow, vx, vy, dvAx, dvAy, dS * 1.20,
                (sin(time * 1.65 + 0.4) + 0.30 * sin(time * 3.1 + 1.2)) * 1.35 * sF * windScale - trailL * 0.45 * sF, -P.angleZ * 0.30 * sF, sF, sideLim)
    stepSpring2(&hf.sideR, dt, sk1 * 0.74, sc1 * 0.74, sg * 1.28, sk2 * 0.68, sc2 * 0.72, fieldThrow, vx, vy, dvAx, dvAy, dS * 1.30,
                (sin(time * 1.88 + 2.75) + 0.30 * sin(time * 3.45 + 3.6)) * 1.48 * sF * windScale + trailR * 0.45 * sF, -P.angleZ * 0.34 * sF, sF, sideLim)
    stepSpring2(&hf.backL, dt, bk1 * 0.88, bc1 * 0.82, bg * 1.18 * fbBoost, bk2 * 0.78, bc2 * 0.78, fieldThrow, vx, vy, dvAx, dvAy, dB * 1.20 * fbBoost,
                (sin(time * 1.18 + 0.3) + 0.35 * sin(time * 2.3 + 1.6)) * 1.90 * fbBoost * sB * windScale - trailL * 0.50 * fbBoost * sB,
                -P.angleZ * 0.28 * fbBoost * sB, sB, backLim)
    stepSpring2(&hf.backR, dt, bk1 * 0.76, bc1 * 0.74, bg * 1.28 * fbBoost, bk2 * 0.68, bc2 * 0.70, fieldThrow, vx, vy, dvAx, dvAy, dB * 1.30 * fbBoost,
                (sin(time * 1.35 + 2.75) + 0.35 * sin(time * 2.60 + 4.2)) * 2.05 * fbBoost * sB * windScale + trailR * 0.50 * fbBoost * sB,
                -P.angleZ * 0.32 * fbBoost * sB, sB, backLim)
}

/// the L/R hair displacements at u = (x - head.cx) / head.rx, blended over the group springs:
/// [f0x f0y f1x f1y  s0x s0y s1x s1y  b0x b0y b1x b1y]
func sampleHairLR(_ hf: HairFieldState, _ u: Double, _ time: Double, _ hairWave: Double, _ sFront: Double, _ sBack: Double,
                  _ baseFront: (Spring2, Spring2), _ baseSide: (Spring2, Spring2)?, _ baseBack: (Spring2, Spring2), _ out: inout [Double]) {
    let hw = min(1.4, hairWave)
    let rMix = smooth(-0.68, 0.68, u)
    let edgeW = min(1, (0.28 + 0.72 * smooth(0.10, 0.78, abs(u))) * min(1, hw))
    let sideW = min(1, (0.45 + 0.55 * smooth(0.15, 0.85, abs(u))) * min(1, hw))
    let backW = min(1, (0.38 + 0.62 * smooth(0.12, 0.82, abs(u))) * min(1, hw))
    func mix(_ a: Double, _ b: Double) -> Double { a * (1 - rMix) + b * rMix }
    let fl0x = mix(hf.frontL[0].x, hf.frontR[0].x), fl0y = mix(hf.frontL[0].y, hf.frontR[0].y)
    let fl1x = mix(hf.frontL[1].x, hf.frontR[1].x), fl1y = mix(hf.frontL[1].y, hf.frontR[1].y)
    let f0x = baseFront.0.x * (1 - edgeW) + fl0x * edgeW, f0y = baseFront.0.y * (1 - edgeW) + fl0y * edgeW
    var f1x = baseFront.1.x * (1 - edgeW) + fl1x * edgeW
    let f1y = baseFront.1.y * (1 - edgeW) + fl1y * edgeW
    f1x += sin(time * 2.55 + u * 4.2) * (1.7 + 0.14 * abs(f1x)) * sFront * hw
    let sl0x = mix(hf.sideL[0].x, hf.sideR[0].x), sl0y = mix(hf.sideL[0].y, hf.sideR[0].y)
    let sl1x = mix(hf.sideL[1].x, hf.sideR[1].x), sl1y = mix(hf.sideL[1].y, hf.sideR[1].y)
    let bs0 = baseSide?.0 ?? baseBack.0, bs1 = baseSide?.1 ?? baseBack.1
    let s0x = bs0.x * (1 - sideW) + sl0x * sideW, s0y = bs0.y * (1 - sideW) + sl0y * sideW
    let s1x = bs1.x * (1 - sideW) + sl1x * sideW + sin(time * 2.1 + u * 3.1) * (1.6 * sFront * hw)
    let s1y = bs1.y * (1 - sideW) + sl1y * sideW
    let bl0x = mix(hf.backL[0].x, hf.backR[0].x), bl0y = mix(hf.backL[0].y, hf.backR[0].y)
    let bl1x = mix(hf.backL[1].x, hf.backR[1].x), bl1y = mix(hf.backL[1].y, hf.backR[1].y)
    let b0x = baseBack.0.x * (1 - backW) + bl0x * backW, b0y = baseBack.0.y * (1 - backW) + bl0y * backW
    let b1x = baseBack.1.x * (1 - backW) + bl1x * backW + sin(time * 1.55 + u * 2.6) * (2.3 * sBack * hw)
    let b1y = baseBack.1.y * (1 - backW) + bl1y * backW
    out[0] = f0x; out[1] = f0y; out[2] = f1x; out[3] = f1y
    out[4] = s0x; out[5] = s0y; out[6] = s1x; out[7] = s1y
    out[8] = b0x; out[9] = b0y; out[10] = b1x; out[11] = b1y
}

/// the face's height relief (skull-radius z units) on a turn or nod; 0 at rest
func facialReliefZ(_ u: Double, _ v: Double, _ g: Double, _ sy: Double = 0) -> Double {
    if !(g > 0) { return 0 }
    if abs(u) > 1.18 || v < -0.78 || v > 1.08 { return 0 }
    let nu = u / 0.23, nv = (v - 0.16) / 0.27
    let nose = 0.155 * exp(-(nu * nu + nv * nv))
    let mu = u / 0.34, mv = (v - 0.56) / 0.26
    let mouthChin = 0.082 * exp(-(mu * mu + mv * mv))
    let cu = (abs(u) - 0.52) / 0.34, cv = (v - 0.28) / 0.30
    let cheek = 0.068 * exp(-(cu * cu + cv * cv))
    let bu = u / 0.64, bv = (v + 0.26) / 0.18
    let brow = 0.036 * exp(-(bu * bu + bv * bv))
    var farEyeKeep = 0.0
    if abs(sy) > 0.03 && u * sy > 0 {
        let feu = (abs(u) - 0.52) / 0.20, fev = (v - 0.02) / 0.20
        farEyeKeep = 0.075 * min(1, abs(sy) / 0.35) * exp(-(feu * feu + fev * fev))
    }
    return (nose + mouthChin + cheek + brow + farEyeKeep) * g
}

/// the glasses' standoff over the nose bridge, wrapping back toward the temples
func glassesReliefZ(_ u: Double, _ g: Double) -> Double {
    if !(g > 0) { return 0 }
    let au = min(1.1, abs(u))
    let bridge = exp(-(au * au) / (0.48 * 0.48))
    return (0.058 * bridge - 0.014 * smooth(0.45, 0.90, au)) * g
}

/// the shoulders' small vertical twist on a half body's turn
@inline(__always) func shoulderTwistDy(_ u: Double, _ t: Double, _ yaw: Double, _ headRy: Double, _ gain: Double) -> Double {
    if !(t > 0) || yaw == 0 || !(gain > 0) { return 0 }
    return -yaw * u * 0.036 * headRy * pow(t, 1.35) * gain
}

/// a full body's upper torso turn: the chest's cylindrical follow and the shoulders' drop and lift
func fullBodyTorsoTwist(_ u: Double, _ t: Double, _ yaw: Double, _ bw: Double, _ headRy: Double, _ g: Double) -> (Double, Double) {
    if !(t > 0) || yaw == 0 || !(g > 0) { return (0, 0) }
    let t1 = pow(t, 1.12), t2 = pow(t, 1.35)
    let au = abs(u)
    let isFar = u * yaw > 0
    let compress = isFar ? -0.145 * abs(yaw) * g : 0.042 * abs(yaw) * g
    let dx = yaw * bw * (0.26 * (1 - 0.14 * au * au) * t1) + u * bw * compress * t1
    let dy = -yaw * u * 0.048 * headRy * t2 * g
    return (dx, dy)
}

/// the eyes' give, a physics sub-step on
func stepEyeJellyPair(_ L: inout EyeJelly, _ R: inout EyeJelly, _ dt: Double, _ P: Params, _ fw: Double, _ headVx: Double, _ headVy: Double,
                      _ physicsScale: Double, _ eyeJelly: Double) {
    let g = physicsScale * eyeJelly
    if !(g > 0) { L = EyeJelly(); R = EyeJelly(); return }
    let f = max(40, fw)
    let hKx = max(-2.8, min(2.8, headVx / f)), hKy = max(-2.8, min(2.8, headVy / f))
    func one(_ j: inout EyeJelly, _ open: Double, _ phaseSign: Double) {
        if !j.started { j.gx = P.eyeBallX; j.gy = P.eyeBallY; j.open = open; j.started = true; return }
        let dGx = max(-1.5, min(1.5, P.eyeBallX - j.gx)), dGy = max(-1.5, min(1.5, P.eyeBallY - j.gy))
        let dOpen = max(-1.0, min(1.0, open - j.open))
        j.gx = P.eyeBallX; j.gy = P.eyeBallY; j.open = open
        let reopen = open > 0.25 && dOpen > 0 ? dOpen : 0
        let dart = hypot(dGx, dGy)
        let irK = 260.0, irC = 11.0
        j.ivx += (-dGx * 0.30 * f - hKx * 0.68 * f * dt) * g
        j.ivy += (dGy * 0.25 * f - hKy * 0.68 * f * dt) * g
        j.ivx += (-irK * j.ix - irC * j.ivx) * dt
        j.ivy += (-irK * j.iy - irC * j.ivy) * dt
        j.ix += j.ivx * dt; j.iy += j.ivy * dt
        let irLim = 0.032 * f * g
        j.ix = max(-irLim, min(irLim, j.ix)); j.iy = max(-irLim, min(irLim, j.iy))
        let sqK = 295.0, sqC = 10.2
        j.vsq += (reopen * 2.35 - dart * 0.45 - hKy * 0.22 * dt) * g
        j.vsq += (-sqK * j.sq - sqC * j.vsq) * dt
        j.sq = max(-0.10, min(0.115, j.sq + j.vsq * dt))
        let shK = 185.0, shC = 7.4
        j.svx += (-dGx * 0.46 * f - reopen * 0.06 * f * phaseSign - hKx * 1.05 * f * dt) * g
        j.svy += (dGy * 0.40 * f - reopen * 0.24 * f - hKy * 1.05 * f * dt) * g
        j.svx += (-shK * j.sx - shC * j.svx) * dt
        j.svy += (-shK * j.sy - shC * j.svy) * dt
        j.sx += j.svx * dt; j.sy += j.svy * dt
        let shLim = 0.036 * f * g
        j.sx = max(-shLim, min(shLim, j.sx)); j.sy = max(-shLim, min(shLim, j.sy))
        j.vsp += (reopen * 2.8 + dart * 1.2) * g
        j.vsp += (-240 * j.sp - 9.8 * j.vsp) * dt
        j.sp = max(-0.10, min(0.16, j.sp + j.vsp * dt))
        j.vlo += open > 0.45 && dOpen > 0 ? dOpen * 1.25 * g : 0
        j.vlo += (-250 * j.lo - 13.0 * j.vlo) * dt
        j.lo = max(-0.02, min(0.06, j.lo + j.vlo * dt))
    }
    one(&L, P.eyeLOpen, 1)
    one(&R, P.eyeROpen, -1)
}

struct TalkCoupling { var eyeHappySquint = 0.0, browSpeechLift = 0.0, irisEmotionScale = 1.0, cheekLiftPx = 0.0 }

/// speaking and smiling engage the lower lids, brows, cheeks and iris a little; neutral at rest
func computeTalkCoupling(_ P: Params, _ time: Double, _ fh: Double, _ physicsScale: Double, _ talkCoupling: Double) -> TalkCoupling {
    let g = min(1.5, talkCoupling * physicsScale)
    if !(g > 0) { return TalkCoupling() }
    let mo = max(0, min(1, P.mouthOpen)), sm = max(0, min(1, P.smile)), wide = max(0, P.vowel)
    let breathPulse = time > 0 ? sin(time * 2.2) * 0.008 * g : 0
    let warmth = min(1, sm * 0.85 + mo * (0.28 + 0.22 * wide))
    return TalkCoupling(eyeHappySquint: warmth * 0.075 * g, browSpeechLift: (mo * 0.16 + sm * 0.10) * g,
                        irisEmotionScale: 1 + warmth * 0.026 * g + breathPulse, cheekLiftPx: warmth * 0.015 * fh * g)
}

/// a full body's hem: gentle on a body drawn in one layer with its legs; a dedicated skirt layer drapes and waves
func fullBodyHemWave(_ x: Double, _ y: Double, _ fb: FullBody, _ B: BodyAnchors, _ hemX: Double, _ hemV: Double, _ breath: Double,
                     _ bodyYaw: Double, _ time: Double, _ physicsScale: Double, _ waveGain: Double, _ out: inout (Double, Double),
                     _ splitLayer: Bool = false, _ skirtTopY: Double? = nil) {
    guard let hem = B.hemY else { return }
    let fw = fb.fw
    let rawTop = skirtTopY.map { min($0, hem - 0.5 * fw) } ?? fb.hy - 1.15 * fw
    let skirtH = max(0.5 * fw, hem - rawTop)
    let top = splitLayer ? rawTop + 0.18 * skirtH : fb.hy - 0.40 * fw
    if y <= top { return }
    let g = splitLayer
        ? (y <= hem ? pow(min(1, max(0, (y - top) / max(1, hem - top))), 2.05) : 1)
        : (y <= hem ? pow(min(1, max(0, (y - top) / max(1, hem - top))), 1.6) : 1 - smooth(hem, hem + 0.45 * fw, y))
    if !(g > 0) { return }
    let hx0 = B.hemX.map { ($0[0] + $0[1]) / 2 } ?? fb.hx
    let halfW = B.hemX.map { max(0.55 * fw, ($0[1] - $0[0]) / 2) } ?? 0.9 * fw
    let rawU = (x - hx0) / halfW
    let latEnv = !splitLayer && B.hemX != nil ? 1 - smooth(0.95, 1.12, abs(rawU)) : 1
    if !(latEnv > 0) { return }
    let footGuard = smooth(fb.ankleY, fb.ankleY - 0.25 * fw, y)
    let mask = g * latEnv * footGuard
    if !(mask > 0) { return }
    if !splitLayer {
        let safeHem = max(-0.14 * fw, min(0.14 * fw, hemX))
        out.0 += (safeHem + (x - hx0) * 0.012 * breath) * mask
        return
    }
    let u = max(-1.15, min(1.15, rawU))
    let wScale = waveGain * physicsScale
    let yawN = max(-1, min(1, bodyYaw / 20))
    let dressScale = 0.80 + 0.20 * min(1.35, max(0.9, halfW / (0.95 * fw)))
    let lenFlow = min(1.60, max(1.0, skirtH / (1.45 * fw)))
    let baseHemX = max(-0.135 * fw * dressScale, min(0.135 * fw * dressScale, hemX * dressScale))
    let dirS = tanh(baseHemX / max(1, 0.035 * fw))
    let drape = 0.65 + 0.35 * tanh(u * dirS * 1.8)
    let cyl = max(0.18, cos(min(1, abs(u)) * Double.pi * 0.5))
    var dx = baseHemX * drape + (x - hx0) * 0.010 * breath
    var dy = 0.0
    if wScale > 0 {
        let bellRotX = yawN * 0.046 * fw * dressScale * (0.85 + 0.15 * lenFlow) * cyl * wScale
        let bellRotY = -yawN * u * 0.010 * fw * wScale
        let hemOnly = g
        let phase = u * 6.8 - yawN * 0.9 - (baseHemX / max(1, halfW)) * 1.6
        let pleatAmp = (0.010 * fw + 0.018 * fw * abs(yawN) + 0.036 * abs(baseHemX)) * lenFlow * wScale
        let pleatX = sin(phase + time * 2.2) * pleatAmp * (0.28 + 0.72 * cyl) * hemOnly
        let pleatY = cos(phase + time * 2.2) * pleatAmp * 0.30 * hemOnly
        let swingMag = abs(baseHemX) + abs(hemV) * 0.022
        let outwardFlare = min(0.022 * fw * dressScale * lenFlow, swingMag * 0.095 * lenFlow) * u * wScale
        let lift = -min(0.012 * fw * dressScale, abs(baseHemX) * 0.044 * (0.2 + 0.8 * abs(u))) * wScale
        dx += bellRotX + pleatX + outwardFlare
        dy += bellRotY + pleatY + lift
    }
    out.0 += dx * mask
    out.1 += dy * mask
}
