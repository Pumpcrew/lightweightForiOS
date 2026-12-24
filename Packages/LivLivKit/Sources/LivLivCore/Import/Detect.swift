// What a package is (import/detect.ts): paths, assets, and the format family its files belong to
import Foundation

public struct FormatDetection: Sendable {
    public var format: ExternalFormat
    /// the primary manifest or container among the files
    public var entryFile: String?
    /// where the model sits (ending in / or empty)
    public var baseDir: String
    public var nameHint: String
    /// 0..1
    public var confidence: Double
}

/// a path inside a package: forward slashes, no leading ./ or /, no query or hash
public func normPath(_ path: String) -> String {
    let p = String(path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0].split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0])
    return replace(#"^(?:\./|/)+"#, p.replacingOccurrences(of: "\\", with: "/"), "", once: true)
}
/// a path's directory (with a trailing / when nested, else "")
public func dirOf(_ path: String) -> String { path.range(of: "/", options: .backwards).map { String(path[..<$0.upperBound]) } ?? "" }
/// a path's file name
public func baseOf(_ path: String) -> String { path.range(of: "/", options: .backwards).map { String(path[$0.upperBound...]) } ?? path }

/// a manifest's part lists hold at most Limits.layers entries
func checkPartLists(_ raw: JObj?) throws {
    let model = raw?["model"] as? JObj
    for list in [raw?["layers"], raw?["parts"], model?["parts"]] {
        if let a = list as? [Any], a.count > Limits.layers {
            throw importError(.tooLarge, "LivLiv import: the manifest lists \(a.count) parts, more than \(Limits.layers)")
        }
    }
}

/// a relative asset reference against a base directory, with progressive fallbacks
func resolveAsset(_ files: ImportFiles, _ ref: String, _ baseDir: String) -> (path: String, data: Data)? {
    let clean = normPath(ref)
    if clean.isEmpty { return nil }
    var candidates = [baseDir + clean, clean]
    let stripped = replace("^(?:public/|assets/|model/)", clean, "", once: true)
    if stripped != clean { candidates += [baseDir + stripped, stripped] }
    if ref.hasPrefix("../") && !baseDir.isEmpty {
        var parts = baseDir.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "" { parts.removeLast() }
        var rel = ref
        while rel.hasPrefix("../") && !parts.isEmpty { parts.removeLast(); rel = String(rel.dropFirst(3)) }
        candidates.append((parts.isEmpty ? "" : parts.joined(separator: "/") + "/") + normPath(rel))
    }
    for c in candidates { if let hit = files[c] { return (c, hit) } }
    let lc = clean.lowercased(), base = baseOf(lc)
    var suffixHit: (String, Data)?, baseHit: (String, Data)?
    for (k, b) in files.entries {
        let kl = k.lowercased()
        if kl == lc || kl.hasSuffix("/" + lc) { return (k, b) }
        if suffixHit == nil && !stripped.isEmpty && kl.hasSuffix("/" + stripped.lowercased()) { suffixHit = (k, b) }
        if baseHit == nil && baseOf(kl) == base { baseHit = (k, b) }
    }
    return suffixHit ?? baseHit
}

/// whether the bytes start as an Adobe PSD (8BPS)
public func isPsd(_ d: Data) -> Bool { d.count >= 26 && d.prefix(4) == Data([0x38, 0x42, 0x50, 0x53]) }
/// whether the bytes start as a .k2d bundle (K2D1)
public func isK2d(_ d: Data) -> Bool { d.count >= 16 && d.prefix(4) == Data([0x4b, 0x32, 0x44, 0x31]) }
/// a raster part's extension
public func isImageFile(_ path: String) -> Bool { test(#"(?i)\.(?:png|webp|jpe?g)$"#, path) }

private func pickShallowest(_ paths: [String], _ pred: (String, String) -> Bool) -> String? {
    var best: String?
    for p in paths where pred(p, baseOf(p).lowercased()) { if best == nil || p.count < best!.count { best = p } }
    return best
}

private func safeJson(_ d: Data) -> JObj? { (try? parseJSON(d)) as? JObj }

private func guessNameFromPaths(_ paths: [String], _ entryFile: String? = nil) -> String {
    if let e = entryFile {
        var dir = dirOf(e); if dir.hasSuffix("/") { dir.removeLast() }
        let seg = baseOf(dir)
        if !seg.isEmpty && !test("(?i)^(?:public|model|assets|parts|layers|stage|presets|js|src)$", seg) { return seg }
        let stem = replace(#"(?i)\.(?:json|psd|k2d|js|zip|mbtk|livliv)$"#, baseOf(e), "", once: true)
        if !stem.isEmpty && !test(#"(?i)^(?:model|rig|rig\.model|rig_manifest|rig_config|manifest|project|layers)$"#, stem) { return stem }
    }
    for p in paths {
        let seg = String(p.split(separator: "/", omittingEmptySubsequences: false).first ?? "")
        if !seg.isEmpty && !isImageFile(seg) && !test(#"(?i)\.(?:json|js|ts|txt|md|py)$"#, seg)
            && !test("(?i)^(?:parts|layers|textures|img|assets|public|model|js|src)$", seg) { return seg }
    }
    return "Imported Character"
}

/// which format family a package's files belong to
public func detectFormat(_ files: ImportFiles) -> FormatDetection {
    let keys = files.order
    if keys.isEmpty { return FormatDetection(format: .loose, baseDir: "", nameHint: "Empty", confidence: 0) }
    for k in keys where k.lowercased().hasSuffix(".k2d") || isK2d(files[k]!) {
        return FormatDetection(format: .k2d, entryFile: k, baseDir: dirOf(k), nameHint: guessNameFromPaths(keys, k), confidence: 1)
    }
    for k in keys where k.lowercased().hasSuffix(".psd") || isPsd(files[k]!) {
        return FormatDetection(format: .psd, entryFile: k, baseDir: dirOf(k), nameHint: guessNameFromPaths(keys, k), confidence: 1)
    }
    let priority = #"(?i)(?:^|/)(?:model|rig\.model|rig|rig_manifest|rig_config|manifest|project|layers|history\.manifest)\.json$"#
    let jsonPaths = keys.filter { $0.lowercased().hasSuffix(".json")
        && !test(#"(?i)(?:^|/)(?:package(?:-lock)?|tsconfig|wrangler|voice_.*|characters|index)\.json$"#, $0) }
        .enumerated().sorted { a, b in
            let pa = test(priority, a.element) ? 0 : 1, pb = test(priority, b.element) ? 0 : 1
            if pa != pb { return pa < pb }
            if a.element.count != b.element.count { return a.element.count < b.element.count }
            return a.offset < b.offset
        }.map(\.element)
    for jp in jsonPaths {
        let d = files[jp]!
        if d.count > Limits.modelJson { continue }
        guard let obj = safeJson(d), let fmt = classifyManifestJson(obj, baseOf(jp).lowercased()) else { continue }
        func s(_ k: String) -> String? { (obj[k] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } }
        return FormatDetection(format: fmt, entryFile: jp, baseDir: dirOf(jp),
                               nameHint: s("name") ?? s("modelName") ?? s("project_name") ?? guessNameFromPaths(keys, jp), confidence: 1)
    }
    if let kumi = pickShallowest(keys, { _, b in b == "model.js" }), files[kumi]!.count <= Limits.modelJson,
       let txt = String(data: files[kumi]!, encoding: .utf8), test(#"DEFAULT_MODEL\s*="#, txt) && test(#"layers\s*:"#, txt) {
        return FormatDetection(format: .kumi, entryFile: kumi, baseDir: dirOf(kumi), nameHint: guessNameFromPaths(keys, kumi), confidence: 0.95)
    }
    let images = keys.filter(isImageFile)
    if images.count >= 2 {
        let first = images.enumerated().sorted { $0.element.count != $1.element.count ? $0.element.count < $1.element.count : $0.offset < $1.offset }[0].element
        return FormatDetection(format: .loose, baseDir: dirOf(first), nameHint: guessNameFromPaths(keys), confidence: 0.65)
    }
    return FormatDetection(format: .loose, baseDir: "", nameHint: guessNameFromPaths(keys), confidence: 0.2)
}

/// a parsed JSON manifest's exact format
public func classifyManifestJson(_ obj: JObj, _ baseName: String) -> ExternalFormat? {
    let format = obj["format"] as? String ?? "", schema = obj["schema"] as? String ?? ""
    let layers = obj["layers"] as? [Any], parts = obj["parts"] as? [Any]
    func isNum(_ k: String) -> Bool { jnum(obj[k]) != nil }
    if format == "livliv-model" || format == "livemaker-puppet" || (obj["canvas"] is [Any] && obj["anchors"] != nil && layers != nil && baseName == "model.json") { return .livliv }
    if test(#"^mixel\.\w+\.rig\b"#, schema) { return .mixel }
    if schema == "komarig/v1" || schema == "komarig-history/v1" { return .komarig }
    if test(#"^[\w.-]+/parts@\d+$"#, format) && parts != nil { return .lobehub }
    if test(#"^zero-sdk-[\w-]+-rig/"#, schema) { return .zerosdk }
    if format == "mabataki" { return .mabataki }
    if format == "kirie-model" { return .kirie }
    if let layers, obj["project_id"] is String || obj["recommended_crops"] is JObj || obj["recommended_crops"] is [Any]
        || ((layers.first as? JObj)?["name_jp"] is String) { return .sayaka }
    if isNum("canvasWidth") && isNum("canvasHeight") && parts != nil { return .langcore }
    if isNum("width") && isNum("height") && parts != nil, let lm = obj["landmarks"] as? JObj {
        if lm["eyeR"] != nil || lm["eyeL"] != nil || lm["neckPivot"] != nil { return .return7 }
        if lm["leftEye"] != nil || lm["rightEye"] != nil { return .komarig }
        return .return7
    }
    if isNum("canvasW") && isNum("canvasH") && layers != nil { return .fanhhh }
    if obj["canvasSize"] is JObj && parts != nil { return .fanhhh }
    if isNum("width") && isNum("height"), let layers, layers.first is String || obj["eyeLeft"] != nil || obj["eyeRight"] != nil { return .vitasid }
    if isNum("width") && isNum("height"), let layers, !layers.isEmpty, (layers[0] as? JObj)?["image"] is String { return .jeff }
    if obj["reference"] != nil && layers != nil && obj["rig"] != nil { return .kumi }
    if let layers, !layers.isEmpty, layers[0] is JObj { return .loose }
    if let parts, !parts.isEmpty, parts[0] is JObj { return .loose }
    return nil
}
