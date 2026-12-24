// A full-body model (runtime/fullbody.ts, format 4.1): one tall canvas through the same build, with the body's points
// in anchors.body and the head-chest window in anchors.frame. The upper body turns as one piece above the waist band,
// the whole figure sways from the ankles (the feet stay), the hips follow through a spring, a hem hangs behind.
import Foundation

/// a full-body model's body (model px): pose points [x, y, confidence] (_r the character's right), the ground line,
/// and where a skirt or coat ends
public struct BodyAnchors: Sendable {
    public var points: [String: [Double]]
    public var groundY: Double
    public var hemY: Double?
    public var hemX: [Double]?
    public func pt(_ k: String) -> [Double]? { points[k] }
    public var hipL: [Double] { points["hip_l"]! }
    public var hipR: [Double] { points["hip_r"]! }
    public var ankleL: [Double] { points["ankle_l"]! }
    public var ankleR: [Double] { points["ankle_r"]! }
}
/// the points a body may have, the first four required
public let bodyPoints = ["hip_l", "hip_r", "ankle_l", "ankle_r", "knee_l", "knee_r", "shoulder_l", "shoulder_r", "elbow_l",
                         "elbow_r", "wrist_l", "wrist_r", "neck"]
public let bodyNeeds = 4

public enum FB {
    public static let ankle = 0.5
    public static let gain = 0.7
    public static let waist = 0.5
    public static let ankleBand = (0.0, 0.3)
    public static let camSway = 3.0
    public static let crouchCam = 0.04
    public static let topRoom = 0.01
    public static let hipSlide = 0.7, hipBack = 0.35, hipIdle = 0.035, hipK = 9.0, hipC = 4.2
    public static let hipReach = 0.11, hipTilt = (2.2 * Double.pi) / 180, shoulderAnswer = 0.5
    public static let hemLag = 0.4, hemK = 16.0, hemC = 3.2, hemWind = 0.018, hemMax = 0.3
}

/// a full-body model's geometry, worked out once at load
public struct FullBody: Sendable {
    public var hx, hy, ankleY, ax, ay, groundY, fw, uw, uh, kneeY: Double
}

public func fullBody(_ A: Anchors, _ canvas: (w: Double, h: Double)) -> FullBody {
    let B = A.body!, fw = max(1, A.face[2] - A.face[0])
    let hx = (B.hipL[0] + B.hipR[0]) / 2, hy = (B.hipL[1] + B.hipR[1]) / 2
    let ankleY = max(hy + 1, min(B.ankleL[1], B.ankleR[1]))
    let ax = (B.ankleL[0] + B.ankleR[0]) / 2, ay = (B.ankleL[1] + B.ankleR[1]) / 2
    let F = A.frame ?? [0, 0, canvas.w, canvas.h]
    let knees = [B.pt("knee_l"), B.pt("knee_r")].compactMap { $0 }.filter { $0[2] >= 0.3 && $0[1] > hy && $0[1] < ankleY }
    let kneeY = knees.isEmpty ? hy + 0.5 * (ankleY - hy) : knees.reduce(0) { $0 + $1[1] } / Double(knees.count)
    return FullBody(hx: hx, hy: hy, ankleY: ankleY, ax: ax, ay: ay, groundY: B.groundY, fw: fw, uw: F[2] - F[0], uh: F[3] - F[1], kneeY: kneeY)
}

/// what the camera fits into the view: the head-chest frame (default), the knees, or the whole canvas
public enum Fit: String, Sendable, CaseIterable { case frame, knee, whole }

public func fitBox(_ fit: Fit, _ A: Anchors, _ canvas: (w: Double, h: Double), _ fb: FullBody?) -> [Double]? {
    guard let F = A.frame, fit != .whole else { return nil }
    guard fit != .frame, let fb else { return F }
    let y0 = F[1], y1 = min(canvas.h, fb.kneeY + 0.18 * (fb.ankleY - fb.kneeY))
    if !(y1 - y0 > F[3] - F[1]) { return F }
    let cx = (F[0] + F[2]) / 2, w = (y1 - y0) * (F[2] - F[0]) / (F[3] - F[1])
    return [cx - w / 2, y0, cx + w / 2, y1]
}
