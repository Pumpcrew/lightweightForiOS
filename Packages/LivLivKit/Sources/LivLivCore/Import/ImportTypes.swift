// The importer (import.ts, import/*): compiles layered part packages made by other tools (a layered .psd, a project
// ZIP, a folder of part PNGs, part-list manifests, .k2d / .mbtk packs) into a standard LivLiv format 4.3 model. Its
// intermediate representation (RigIR) and public types (import/types.ts).
import Foundation

public enum ExternalFormat: String, Sendable, CaseIterable {
    case livliv, langcore, komarig, mixel, k2d, fanhhh, lobehub, sayaka, return7, kumi, vitasid, zerosdk, mabataki, kirie, jeff, psd, loose
}

public enum SemanticRole: String, Sendable, CaseIterable {
    case background, back_prop, back_hair, twintail_l, twintail_r, tail, wing_l, wing_r, cape_back, body, legs, neck, neck_shadow
    case skirt, arm_l, arm_r, clothes, cape_front, ribbon, ear_l, ear_r, face, blush, nose, eye_both, eye_l, eye_r
    case eye_l_sclera, eye_r_sclera, eye_l_iris, eye_r_iris, eye_l_shine, eye_r_shine, eye_l_lashes, eye_r_lashes
    case eye_l_crease, eye_r_crease, eye_closed_both, eye_l_closed, eye_r_closed, eye_l_smile, eye_r_smile, eye_l_starry, eye_r_starry
    case brows, brow_l, brow_r, mouth_closed, mouth_half, mouth_open, mouth_round, mouth_wide, mouth_smile, mouth_pout
    case mouth_cavity, mouth_tongue, mouth_teeth, mouth_lip, glasses, side_hair_l, side_hair_r, front_hair, ahoge, headwear
    case accessory, front_prop, expression_overlay, unknown
}

public enum LeftRightConvention: String, Sendable { case image, character, unknown }

public struct RectPx: Sendable, Equatable {
    public var x, y, w, h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
}
public struct PointPx: Sendable, Equatable {
    public var x, y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}
public struct SourceCrop: Sendable {
    public enum Unit: String, Sendable { case norm, px }
    public var unit: Unit
    public var x0, y0, x1, y1: Double
}
public struct AffinePlacement: Sendable {
    public var scale: Double, rotation: Double
    public var anchor: PointPx, position: PointPx
}

/// a straight-alpha RGBA8 picture the importer reads and makes
public struct ImageRGBA: Sendable {
    public var width: Int
    public var height: Int
    /// width * height * 4 bytes
    public var data: [UInt8]
    public init(width: Int, height: Int, data: [UInt8]) { self.width = width; self.height = height; self.data = data }
    public init(width: Int, height: Int) { self.width = width; self.height = height; data = [UInt8](repeating: 0, count: width * height * 4) }
}

public final class RigIRLayer {
    public var id: String
    public var name: String
    public var role: SemanticRole
    public var sourceGroup: String?
    public var sourcePath: String?
    /// the file's bytes (decoded when compiled) or its pixels (a PSD's layers)
    public var blob: Data?
    public var rgba: ImageRGBA?
    public var zIndex: Double
    public var rect: RectPx?
    public var fullCanvas = false
    public var crop: SourceCrop?
    public var affine: AffinePlacement?
    public var pivot: PointPx?
    public var depthHint: Double?
    public var clipBy: String?
    public var expression: String?
    public var toggle: String?
    public var toggleGroup: String?
    public var toggleDefault: Bool?
    public var visible: Bool?
    public var opacity: Double?
    public var blendMode: String?
    public var swingHint: (root: PointPx?, tip: PointPx?, strength: Double?)?
    public init(id: String, name: String, role: SemanticRole, zIndex: Double) { self.id = id; self.name = name; self.role = role; self.zIndex = zIndex }
    /// a copy (a half of a split layer, a lid made from a lash), with its own id and role
    func clone(id: String? = nil, role: SemanticRole? = nil) -> RigIRLayer {
        let c = RigIRLayer(id: id ?? self.id, name: name, role: role ?? self.role, zIndex: zIndex)
        c.sourceGroup = sourceGroup; c.sourcePath = sourcePath; c.blob = blob; c.rgba = rgba; c.rect = rect; c.fullCanvas = fullCanvas
        c.crop = crop; c.affine = affine; c.pivot = pivot; c.depthHint = depthHint; c.clipBy = clipBy; c.expression = expression
        c.toggle = toggle; c.toggleGroup = toggleGroup; c.toggleDefault = toggleDefault; c.visible = visible; c.opacity = opacity
        c.blendMode = blendMode; c.swingHint = swingHint
        return c
    }
}

public struct RigIRLandmarks: Sendable {
    public var headPivot: PointPx?, neckPivot: PointPx?, headCenter: PointPx?
    public var faceRadius: (rx: Double, ry: Double)?
    public var faceBox: RectPx?, eyeL: RectPx?, eyeR: RectPx?, browL: RectPx?, browR: RectPx?, mouth: RectPx?
    public var cheekL: PointPx?, cheekR: PointPx?, earL: PointPx?, earR: PointPx?
    public var chest: (cx: Double, cy: Double, rx: Double, ry: Double)?
    public var hairRootY: Double?, hairBottomY: Double?, hipY: Double?, groundY: Double?, eyeSplitX: Double?
    public init() {}
}

public final class RigIR {
    public var format: ExternalFormat
    public var sourceLabel: String
    public var name: String
    public var canvas: (Double, Double)
    public var lrConvention: LeftRightConvention
    /// meta as the model's own (generator, author, licence): a JSON object
    public var meta: JObj?
    public var landmarks = RigIRLandmarks()
    public var layers: [RigIRLayer] = []
    public var expressions: [(id: String, label: String?)]?
    public var fixes: [String] = []
    public var warnings: [String] = []
    public init(format: ExternalFormat, sourceLabel: String, name: String, canvas: (Double, Double), lrConvention: LeftRightConvention = .unknown) {
        self.format = format; self.sourceLabel = sourceLabel; self.name = name; self.canvas = canvas; self.lrConvention = lrConvention
    }
}

public struct ImportDiagnostic: Sendable {
    public enum Level: String, Sendable { case info, warn, error }
    public var level: Level
    public var code: String
    public var message: String
}

public struct ImportReport: Sendable {
    public var format: ExternalFormat
    public var sourceLabel: String
    public var name: String
    public var canvas: (Int, Int)
    public var inputLayers: Int
    public var outputLayers: Int
    public var mappedRoles: [String: String]
    public var unmappedLayers: [String]
    public var fixesApplied: [String]
    public var diagnostics: [ImportDiagnostic]
    /// overall compatibility and rig completeness, 0..100
    public var score: Int
}

public struct ImportOptions: Sendable {
    public var includeBackground = false
    public var enableEffects = true
    public var enableSoftParts = true
    public var enableToggles = true
    public var enableChains = true
    public var name: String?
    public init() {}
}

/// a compiled LivLiv 4.3 package: model.json and its pictures (PNG), ready to write out or to play
public struct ImportedModel: Sendable {
    public var format: ExternalFormat
    public var modelJson: Data
    public var model: ModelDef
    /// the package's files by path (model.json, textures/*.png)
    public var files: [String: Data]
    public var report: ImportReport
}

/// the package's files by path, in the order they were found
public struct ImportFiles: Sendable {
    public private(set) var order: [String] = []
    public private(set) var map: [String: Data] = [:]
    public init() {}
    public init(_ pairs: [(String, Data)]) { for (k, v) in pairs { self[k] = v } }
    public subscript(_ k: String) -> Data? {
        get { map[k] }
        set {
            if let newValue { if map[k] == nil { order.append(k) }; map[k] = newValue }
            else if map[k] != nil { map[k] = nil; order.removeAll { $0 == k } }
        }
    }
    public var isEmpty: Bool { order.isEmpty }
    public var entries: [(String, Data)] { order.map { ($0, map[$0]!) } }
}

/// decodes and encodes the pictures (LivLivKit: ImageIO; here, a plain PNG writer)
public protocol ImageCodec: Sendable {
    func decode(_ data: Data) throws -> ImageRGBA
    /// decoded straight to a smaller size (a large package), where the codec can
    func decode(_ data: Data, width: Int, height: Int) throws -> ImageRGBA?
    func encodePNG(_ image: ImageRGBA) throws -> Data
}
public extension ImageCodec {
    func decode(_ data: Data, width: Int, height: Int) throws -> ImageRGBA? { nil }
}

func importError(_ code: LivLivError.Code, _ message: String) -> LivLivError { LivLivError(code, message) }
