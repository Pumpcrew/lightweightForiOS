// A layer's role from its name, in English, Japanese, Chinese and Korean (import/semantics.ts)
import Foundation

private let exactRoleMap: [String: SemanticRole] = [
    "bg": .background,
    "background": .background,
    "backdrop": .background,
    "sky": .background,
    "back_object": .back_prop,
    "prop_back": .back_prop,
    "weapon_back": .back_prop,
    "back_hair": .back_hair,
    "hair_back": .back_hair,
    "back_hair_mid": .back_hair,
    "back_hair_low": .back_hair,
    "hairback": .back_hair,
    "rear_hair": .back_hair,
    "hair_rear": .back_hair,
    "ponytail": .back_hair,
    "hair_bun": .back_hair,
    "back_hair_base": .back_hair,
    "twintail_l": .twintail_l,
    "twin_tail_l": .twintail_l,
    "twintail_l_low": .twintail_l,
    "twin_tail_l_low": .twintail_l,
    "hair_tail_l": .twintail_l,
    "hair_tail_left": .twintail_l,
    "braid_left": .twintail_l,
    "braid_l": .twintail_l,
    "twintail_r": .twintail_r,
    "twin_tail_r": .twintail_r,
    "twintail_r_low": .twintail_r,
    "twin_tail_r_low": .twintail_r,
    "hair_tail_r": .twintail_r,
    "hair_tail_right": .twintail_r,
    "braid_right": .twintail_r,
    "braid_r": .twintail_r,
    "tail": .tail,
    "whale_tail": .tail,
    "cat_tail": .tail,
    "fox_tail": .tail,
    "dragon_tail": .tail,
    "wing_l": .wing_l,
    "wing_left": .wing_l,
    "wingl": .wing_l,
    "wing_r": .wing_r,
    "wing_right": .wing_r,
    "wingr": .wing_r,
    "wing_back": .back_prop,
    "wings": .back_prop,
    "wings_tail": .tail,
    "hairb": .back_hair,
    "cape_back": .cape_back,
    "cloak_back": .cape_back,
    "coat_back": .cape_back,
    "body": .body,
    "body_inner": .body,
    "body_base": .body,
    "torso": .body,
    "upper_body": .body,
    "legs": .legs,
    "lower_body": .legs,
    "socks": .legs,
    "shoes": .legs,
    "boots": .legs,
    "legwear": .legs,
    "footwear": .legs,
    "bottomwear": .clothes,
    "handwear": .body,
    "neck": .neck,
    "neck_base": .neck,
    "neck_shadow": .neck_shadow,
    "chin_shadow": .neck_shadow,
    "skirt": .skirt,
    "skirt_front": .skirt,
    "skirt_back": .skirt,
    "skirt_pleated": .skirt,
    "arm_l": .arm_l,
    "arm_left": .arm_l,
    "arml": .arm_l,
    "sleeve_l": .arm_l,
    "hand_l": .arm_l,
    "arm_r": .arm_r,
    "arm_right": .arm_r,
    "armr": .arm_r,
    "sleeve_r": .arm_r,
    "hand_r": .arm_r,
    "arms": .body,
    "arm": .body,
    "clothes": .clothes,
    "outfit": .clothes,
    "dress": .clothes,
    "coat": .clothes,
    "jacket": .clothes,
    "jacket_torso": .clothes,
    "topwear": .clothes,
    "clothes_front": .clothes,
    "clothes_back": .clothes,
    "cape_front": .cape_front,
    "cloak_front": .cape_front,
    "ribbon": .ribbon,
    "ribbon_bow": .ribbon,
    "bow": .ribbon,
    "ribbon_l": .ribbon,
    "ribbon_r": .ribbon,
    "strap_l": .ribbon,
    "strap_r": .ribbon,
    "neckwear": .ribbon,
    "necktie": .ribbon,
    "tie": .ribbon,
    "scarf": .ribbon,
    "lanyard": .ribbon,
    "necklace": .ribbon,
    "pendant": .ribbon,
    "ear_l": .ear_l,
    "ear_left": .ear_l,
    "earl": .ear_l,
    "ear_r": .ear_r,
    "ear_right": .ear_r,
    "earr": .ear_r,
    "face": .face,
    "face_base": .face,
    "face_blank": .face,
    "head": .face,
    "head_base": .face,
    "face_skin": .face,
    "head_skin": .face,
    "blush": .blush,
    "cheek_blush": .blush,
    "cheek": .blush,
    "cheeks": .blush,
    "nose": .nose,
    "eyes": .eye_both,
    "eyes_open": .eye_both,
    "eye": .eye_both,
    "eye_l": .eye_l,
    "eye_left": .eye_l,
    "eye_open_l": .eye_l,
    "eye_r": .eye_r,
    "eye_right": .eye_r,
    "eye_open_r": .eye_r,
    "eye_l_sclera": .eye_l_sclera,
    "sclera_l": .eye_l_sclera,
    "sclera_left": .eye_l_sclera,
    "eye_white_l": .eye_l_sclera,
    "eyewhite_l": .eye_l_sclera,
    "eye_r_sclera": .eye_r_sclera,
    "sclera_r": .eye_r_sclera,
    "sclera_right": .eye_r_sclera,
    "eye_white_r": .eye_r_sclera,
    "eyewhite_r": .eye_r_sclera,
    "eye_l_iris": .eye_l_iris,
    "eye_l_pupil": .eye_l_iris,
    "iris_l": .eye_l_iris,
    "iris_left": .eye_l_iris,
    "pupil_l": .eye_l_iris,
    "eye_r_iris": .eye_r_iris,
    "eye_r_pupil": .eye_r_iris,
    "iris_r": .eye_r_iris,
    "iris_right": .eye_r_iris,
    "pupil_r": .eye_r_iris,
    "eye_l_highlight": .eye_l_shine,
    "eye_l_highlight_main": .eye_l_shine,
    "eye_l_highlight_sub": .eye_l_shine,
    "eye_l_shine": .eye_l_shine,
    "shine_l": .eye_l_shine,
    "highlight_l": .eye_l_shine,
    "eye_r_highlight": .eye_r_shine,
    "eye_r_highlight_main": .eye_r_shine,
    "eye_r_highlight_sub": .eye_r_shine,
    "eye_r_shine": .eye_r_shine,
    "shine_r": .eye_r_shine,
    "highlight_r": .eye_r_shine,
    "eye_l_lashes": .eye_l_lashes,
    "eye_l_lashes_upper": .eye_l_lashes,
    "eye_l_lashes_lower": .eye_l_lashes,
    "lash_upper_l": .eye_l_lashes,
    "lash_lower_l": .eye_l_lashes,
    "eyelash_l": .eye_l_lashes,
    "eye_frame_left": .eye_l_lashes,
    "eye_r_lashes": .eye_r_lashes,
    "eye_r_lashes_upper": .eye_r_lashes,
    "eye_r_lashes_lower": .eye_r_lashes,
    "lash_upper_r": .eye_r_lashes,
    "lash_lower_r": .eye_r_lashes,
    "eyelash_r": .eye_r_lashes,
    "eye_frame_right": .eye_r_lashes,
    "eye_l_crease": .eye_l_crease,
    "eyelid_l": .eye_l_crease,
    "eye_r_crease": .eye_r_crease,
    "eyelid_r": .eye_r_crease,
    "eye_closed": .eye_closed_both,
    "eyes_closed": .eye_closed_both,
    "eyes_happy": .eye_closed_both,
    "eye_l_closed": .eye_l_closed,
    "eye_closed_l": .eye_l_closed,
    "lid_l": .eye_l_closed,
    "eye_r_closed": .eye_r_closed,
    "eye_closed_r": .eye_r_closed,
    "lid_r": .eye_r_closed,
    "eye_l_smile": .eye_l_smile,
    "eye_smile_l": .eye_l_smile,
    "eye_l_happy": .eye_l_smile,
    "eye_r_smile": .eye_r_smile,
    "eye_smile_r": .eye_r_smile,
    "eye_r_happy": .eye_r_smile,
    "eye_l_starry": .eye_l_starry,
    "eye_starry_l": .eye_l_starry,
    "eye_r_starry": .eye_r_starry,
    "eye_starry_r": .eye_r_starry,
    "brows": .brows,
    "eyebrows": .brows,
    "eyebrow": .brows,
    "brow": .brows,
    "brow_l": .brow_l,
    "brow_left": .brow_l,
    "eyebrow_l": .brow_l,
    "left_brow": .brow_l,
    "brow_r": .brow_r,
    "brow_right": .brow_r,
    "eyebrow_r": .brow_r,
    "right_brow": .brow_r,
    "mouth": .mouth_closed,
    "mouth_closed": .mouth_closed,
    "mouth_close": .mouth_closed,
    "mouth_neutral": .mouth_closed,
    "mouth_half": .mouth_half,
    "mouth_e": .mouth_half,
    "mouth_open": .mouth_open,
    "mouth_a": .mouth_open,
    "mouth_ah": .mouth_open,
    "mouth_o": .mouth_round,
    "mouth_u": .mouth_round,
    "mouth_round": .mouth_round,
    "mouth_i": .mouth_wide,
    "mouth_wide": .mouth_wide,
    "mouth_ee": .mouth_wide,
    "mouth_smile": .mouth_smile,
    "mouth_happy": .mouth_smile,
    "mouth_pout": .mouth_pout,
    "mouth_cavity": .mouth_cavity,
    "mouth_inside": .mouth_cavity,
    "mouth_interior": .mouth_cavity,
    "mouth_tongue": .mouth_tongue,
    "tongue": .mouth_tongue,
    "mouth_teeth": .mouth_teeth,
    "teeth": .mouth_teeth,
    "mouth_lip": .mouth_lip,
    "mouth_lip_open": .mouth_lip,
    "mouth_upper_lip": .mouth_lip,
    "mouth_lower_lip": .mouth_lip,
    "glasses": .glasses,
    "glasses_frame": .glasses,
    "glasses_lens": .glasses,
    "glasses_chain": .glasses,
    "eyewear": .glasses,
    "side_hair_l": .side_hair_l,
    "hair_side_l": .side_hair_l,
    "sidelock_l": .side_hair_l,
    "side_lock_l": .side_hair_l,
    "side_hair_r": .side_hair_r,
    "hair_side_r": .side_hair_r,
    "sidelock_r": .side_hair_r,
    "side_lock_r": .side_hair_r,
    "front_hair": .front_hair,
    "hair_front": .front_hair,
    "hair_bangs": .front_hair,
    "bangs": .front_hair,
    "hairfront": .front_hair,
    "hair": .front_hair,
    "bangs_center": .front_hair,
    "bangs_l": .front_hair,
    "bangs_r": .front_hair,
    "hairf": .front_hair,
    "ahoge": .ahoge,
    "headwear": .headwear,
    "hat": .headwear,
    "hood": .headwear,
    "crown": .headwear,
    "headband": .headwear,
    "hairpin": .headwear,
    "hair_pin": .headwear,
    "hair_acc": .headwear,
    "hairacc": .headwear,
    "accessory": .accessory,
    "acc": .accessory,
    "earring_l": .accessory,
    "earring_r": .accessory,
    "earwear": .accessory,
    "front_object": .front_prop,
    "objects": .front_prop,
    "expression": .expression_overlay,
]

/// regular expressions by their source, compiled once
private let reLock = NSLock()
nonisolated(unsafe) private var reCache: [String: NSRegularExpression] = [:]
func re(_ p: String) -> NSRegularExpression {
    reLock.lock(); defer { reLock.unlock() }
    if let r = reCache[p] { return r }
    let r = try! NSRegularExpression(pattern: p)
    reCache[p] = r
    return r
}
/// whether `s` matches the pattern somewhere (JavaScript's RegExp.test)
func test(_ p: String, _ s: String) -> Bool { re(p).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
/// the first match's groups (JavaScript's RegExp.exec), nil when none
func exec(_ p: String, _ s: String) -> [String?]? {
    guard let m = re(p).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
    return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } }
}
/// `s` with every match replaced (JavaScript's replace with a /g pattern; `once`: only the first)
func replace(_ p: String, _ s: String, _ with: String, once: Bool = false) -> String {
    let r = re(p), ns = NSRange(s.startIndex..., in: s)
    if once {
        guard let m = r.firstMatch(in: s, range: ns), let rg = Range(m.range, in: s) else { return s }
        return s.replacingCharacters(in: rg, with: with)
    }
    return r.stringByReplacingMatches(in: s, range: ns, withTemplate: NSRegularExpression.escapedTemplate(for: with))
}

public enum SideHint: Sendable { case L, R }

/// the side ('L' / 'R') from English, Japanese, Chinese or Korean tokens
public func detectSideHint(_ text: String) -> SideHint? {
    let s = text.lowercased()
    let hasL = test(#"(?:^|[_.\-\s(])(l|left)(?:$|[_.\-\s)\d])"#, s) || test("(?:左|왼)", text) || test(#"(?:[^\x{00}-\x{7f}]|\d)L(?:$|[^a-zA-Z])"#, text)
    let hasR = test(#"(?:^|[_.\-\s(])(r|right)(?:$|[_.\-\s)\d])"#, s) || test("(?:右|오른)", text) || test(#"(?:[^\x{00}-\x{7f}]|\d)R(?:$|[^a-zA-Z])"#, text)
    if hasL && !hasR { return .L }
    if hasR && !hasL { return .R }
    let parts = "(?:eye|brow|iris|pupil|lash|lid|sclera|shine|highlight|arm|ear|wing|tail|hair|lock|cheek|strap|ribbon|sleeve|hand|leg|shoe|boot|braid|bang)"
    if test(parts + "l(?:$|[^a-z])", s) { return .L }
    if test(parts + "r(?:$|[^a-z])", s) { return .R }
    return nil
}

private let sidePairs: [(SemanticRole, SemanticRole)] = [
    (.twintail_l, .twintail_r), (.wing_l, .wing_r), (.arm_l, .arm_r), (.ear_l, .ear_r), (.eye_l, .eye_r), (.eye_l_sclera, .eye_r_sclera),
    (.eye_l_iris, .eye_r_iris), (.eye_l_shine, .eye_r_shine), (.eye_l_lashes, .eye_r_lashes), (.eye_l_crease, .eye_r_crease),
    (.eye_l_closed, .eye_r_closed), (.eye_l_smile, .eye_r_smile), (.eye_l_starry, .eye_r_starry), (.brow_l, .brow_r), (.side_hair_l, .side_hair_r),
]
/// L <-> R in a role (character-left to image-left, or back)
public func flipRoleSide(_ role: SemanticRole) -> SemanticRole {
    for (a, b) in sidePairs { if role == a { return b }; if role == b { return a } }
    return role
}

/// a layer's role from its explicit role, id, name, file name and group
public func classifySemanticRole(_ id: String, _ name: String = "", _ explicitRole: String = "", _ sourceGroup: String = "",
                                 _ convention: LeftRightConvention = .image) -> SemanticRole {
    for raw in [explicitRole, id, name].map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !raw.isEmpty {
        var s = replace(#"\.(?:png|webp|jpe?g)$"#, raw, "", once: true)
        s = replace(#"^(?i:\d+[a-z]?[_\-\s.]+)"#, s, "", once: true)
        s = replace(#"^(?i:part[_\-\s]+)"#, s, "", once: true).lowercased()
        s = replace(#"[\s-]+"#, s, "_")
        if let exact = exactRoleMap[s] { return convention == .character ? flipRoleSide(exact) : exact }
    }
    let combined = "\(explicitRole) \(id) \(name)".trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = combined.lowercased()
    let side = detectSideHint(combined)
    func pickLR(_ l: SemanticRole, _ r: SemanticRole, _ fallback: SemanticRole) -> SemanticRole {
        let out = side == .L ? l : side == .R ? r : fallback
        return convention == .character ? flipRoleSide(out) : out
    }
    func t(_ p: String) -> Bool { test(p, lower) }
    if t("(?:^|_)bg(?:$|_)|background|backdrop|背景|キャンバス") { return .background }
    if t("eye|sclera|iris|irides|pupil|lash|lid|まぶた|白目|瞳|目|まつ毛|睫毛|眼|눈|속눈썹|동공") {
        if t("starry|star|星星|星目|星") { return pickLR(.eye_l_starry, .eye_r_starry, .eye_l_starry) }
        if t("smile|happy|笑|にこ|笑顔") { return pickLR(.eye_l_smile, .eye_r_smile, .eye_l_smile) }
        if t("closed|close|shut|sleep|blink|閉|闭|감은") { return pickLR(.eye_l_closed, .eye_r_closed, .eye_closed_both) }
        if t("highlight|shine|sparkle|catchlight|glint|高光|ハイライト|光") { return pickLR(.eye_l_shine, .eye_r_shine, .eye_l_shine) }
        if t("sclera|white|mask|白目|眼白|白眼|흰자") { return pickLR(.eye_l_sclera, .eye_r_sclera, .eye_l_sclera) }
        if t("crease|fold|double_lid|上まぶた|まぶた肌|二重|双眼皮|眼皮") { return pickLR(.eye_l_crease, .eye_r_crease, .eye_l_crease) }
        if t("lash|frame|line|lid|まつ毛|睫毛|眼眶|眼线|속눈썹") { return pickLR(.eye_l_lashes, .eye_r_lashes, .eye_l_lashes) }
        if t("iris|irides|pupil|虹膜|瞳|동공") { return pickLR(.eye_l_iris, .eye_r_iris, .eye_l_iris) }
        return pickLR(.eye_l, .eye_r, .eye_both)
    }
    if t("brow|眉|눈썹") { return pickLR(.brow_l, .brow_r, .brows) }
    if t("mouth|lip|tongue|teeth|oral|口|嘴|唇|舌|歯|牙|입") {
        if t("tongue|舌") { return .mouth_tongue }
        if t("teeth|tooth|歯|牙") { return .mouth_teeth }
        if t("cavity|inside|interior|口腔|口内|口中") { return .mouth_cavity }
        if t("pout|鼓|嘟") { return .mouth_pout }
        if t("smile|happy|grin|笑") { return .mouth_smile }
        if t("round|(?:^|_)o(?:$|_)|(?:^|_)u(?:$|_)|圆口") { return .mouth_round }
        if t("wide|(?:^|_)i(?:$|_)|ee|龇") { return .mouth_wide }
        if t("half|(?:^|_)e(?:$|_)|半") { return .mouth_half }
        if t("open|(?:^|_)a(?:$|_)|ah|開|张|張") && !t("lip|唇") { return .mouth_open }
        if t("lip|唇") { return .mouth_lip }
        return .mouth_closed
    }
    if t("glass|eyewear|spectacle|monocle|眼鏡|メガネ|眼镜|안경") { return .glasses }
    if t("blush|cheek|頬紅|頬赤|赤み|腮红|红晕|볼터치") { return .blush }
    if t("nose|鼻|코") { return .nose }
    if t("head_base|face|顔|脸|臉|輪郭|轮廓|얼굴") && !t("hair|髪|发|髮") { return .face }
    if t("ahoge|アホ毛|呆毛") { return .ahoge }
    if t("twin.?tail|braid|pigtail|双马尾|雙馬尾|ツインテ|辮|辫") { return pickLR(.twintail_l, .twintail_r, .back_hair) }
    if t("back.?hair|hair.?back|rear.?hair|ponytail|hair.?bun|後ろ髪|後髪|後頭部|后发|後髮|马尾|馬尾|뒷머리") { return .back_hair }
    if t("side.?hair|hair.?side|side.?lock|横髪|鬓|鬢|侧发|側髮|옆머리") { return pickLR(.side_hair_l, .side_hair_r, .front_hair) }
    if t("front.?hair|hair.?front|bang|fringe|前髪|前发|前髮|刘海|瀏海|앞머리|頭頂|发冠|crown_hair") { return .front_hair }
    if t("hair|髪|发|髮|머리") {
        if t("acc|pin|clip|ribbon|ornament|飾|饰") { return .headwear }
        return sourceGroup == "hair_back" ? .back_hair : .front_hair
    }
    if t("ear|耳|귀") && !t("wear|ring|飾|饰") { return pickLR(.ear_l, .ear_r, .ear_l) }
    if t("ear.?wear|ear.?ring|耳飾|耳饰|耳环|耳環|귀걸이") { return .accessory }
    if t("wing|羽|翼|翅") { return sourceGroup == "head" ? .headwear : pickLR(.wing_l, .wing_r, .back_prop) }
    if t("tail|尻尾|尾") { return .tail }
    if t("hat|hood|crown|headwear|headdress|headband|beret|hairpin|hairclip|helmet|ピン留め|髪飾|发卡|頭飾|头饰|帽子|发饰|髮飾|王冠|花") { return .headwear }
    if t("ribbon|bow|strap|tie|collar|scarf|necklace|pendant|charm|tassel|lanyard|領結|领结|飘带|飄帶|丝带|絲帶|领饰|領飾|链|鏈") { return .ribbon }
    if t("neck.?shadow|chin.?shadow|颈影|頸影|首影") { return .neck_shadow }
    if t("neck|首|颈|頸|목") { return .neck }
    if t("skirt|スカート|裙|치마") { return .skirt }
    if t("arm|sleeve|hand|wrist|腕|袖|手|팔") { return pickLR(.arm_l, .arm_r, .body) }
    if t("leg|foot|feet|shoe|boot|sock|thigh|下装|下裝|脚|腳|腿|靴") { return .legs }
    if t("cape|cloak|veil|披風|披风|斗篷") { return t("back|後|后") ? .cape_back : .cape_front }
    if t("coat|jacket|dress|shirt|topwear|bodice|clothes|outfit|vest|apron|上衣|外套|衣|服") { return .clothes }
    if t("body|torso|chest|bust|躯干|軀幹|身体|身體|胴|몸") { return .body }
    if t("shadow|影") { return .accessory }
    if sourceGroup == "hair" { return .front_hair }
    if sourceGroup == "body" { return .body }
    if sourceGroup == "head" || sourceGroup == "face" { return .accessory }
    return .unknown
}

/// the default back-to-front order where a package has none (a folder of PNGs)
public let defaultZOrder: [SemanticRole: Double] = [.background: 0, .back_prop: 5, .cape_back: 8, .wing_l: 10, .wing_r: 11, .tail: 12, .back_hair: 15, .twintail_l: 18, .twintail_r: 19, .legs: 22, .body: 25, .neck: 27, .neck_shadow: 29, .arm_l: 31, .arm_r: 32, .skirt: 34, .clothes: 36, .cape_front: 38, .ribbon: 40, .ear_l: 43, .ear_r: 44, .face: 48, .blush: 50, .nose: 52, .eye_l_closed: 54, .eye_r_closed: 55, .eye_closed_both: 55, .eye_both: 58, .eye_l: 58, .eye_r: 59, .eye_l_sclera: 58, .eye_r_sclera: 59, .eye_l_iris: 61, .eye_r_iris: 62, .eye_l_shine: 64, .eye_r_shine: 65, .eye_l_lashes: 67, .eye_r_lashes: 68, .eye_l_crease: 69, .eye_r_crease: 70, .eye_l_smile: 71, .eye_r_smile: 72, .eye_l_starry: 73, .eye_r_starry: 74, .mouth_cavity: 75, .mouth_tongue: 76, .mouth_teeth: 77, .mouth_closed: 78, .mouth_half: 78, .mouth_open: 78, .mouth_round: 78, .mouth_wide: 78, .mouth_smile: 79, .mouth_pout: 79, .mouth_lip: 80, .expression_overlay: 82, .side_hair_l: 85, .side_hair_r: 86, .front_hair: 90, .ahoge: 92, .brow_l: 94, .brow_r: 95, .brows: 95, .glasses: 97, .headwear: 99, .accessory: 100, .front_prop: 102, .unknown: 50]

/// a role's LivLiv group and default parallax depth
public func groupAndDepthFor(_ role: SemanticRole, _ sourceGroup: String? = nil) -> (group: LayerGroup, depth: Double) {
    switch role {
    case .back_hair: return (.hair_back, -0.35)
    case .twintail_l, .twintail_r: return (.hair_back, -0.25)
    case .side_hair_l, .side_hair_r: return (.hair_side, 0.25)
    case .front_hair, .ahoge: return (.hair_front, 0.35)
    case .background, .back_prop, .cape_back, .wing_l, .wing_r, .tail, .body, .legs, .neck, .neck_shadow, .skirt, .arm_l, .arm_r,
         .clothes, .cape_front, .ribbon, .front_prop: return (.body, 0)
    case .ear_l, .ear_r: return (.head, -0.05)
    case .face: return (.head, 0)
    case .blush, .nose: return (.head, 0.08)
    case .eye_both, .eye_l, .eye_r, .eye_l_sclera, .eye_r_sclera, .eye_l_iris, .eye_r_iris, .eye_l_shine, .eye_r_shine, .eye_l_lashes,
         .eye_r_lashes, .eye_l_crease, .eye_r_crease, .eye_closed_both, .eye_l_closed, .eye_r_closed, .eye_l_smile, .eye_r_smile,
         .eye_l_starry, .eye_r_starry: return (.head, 0.12)
    case .mouth_closed, .mouth_half, .mouth_open, .mouth_round, .mouth_wide, .mouth_smile, .mouth_pout, .mouth_cavity, .mouth_tongue,
         .mouth_teeth, .mouth_lip: return (.head, 0.14)
    case .brows, .brow_l, .brow_r: return (.head, 0.16)
    case .glasses: return (.head, 0.3)
    case .headwear: return (.head, 0.25)
    case .expression_overlay: return (.head, 0.1)
    case .accessory, .unknown:
        let g = (sourceGroup ?? "").lowercased()
        if g == "hair" || g == "hair_front" { return (.hair_front, 0.2) }
        if g == "hair_back" { return (.hair_back, -0.25) }
        if g == "hair_side" { return (.hair_side, 0.2) }
        if g == "head" || g == "face" { return (.head, 0.12) }
        return (.body, 0)
    }
}

public func isSwingingRole(_ r: SemanticRole) -> Bool { [.twintail_l, .twintail_r, .ribbon, .tail, .ahoge, .wing_l, .wing_r].contains(r) }
public func isEyeRole(_ r: SemanticRole) -> Bool { r.rawValue.hasPrefix("eye_") }
public func isMouthRole(_ r: SemanticRole) -> Bool { r.rawValue.hasPrefix("mouth_") }
public func isHeadAttachedRole(_ r: SemanticRole, _ g: String? = nil) -> Bool { groupAndDepthFor(r, g).group != .body }
