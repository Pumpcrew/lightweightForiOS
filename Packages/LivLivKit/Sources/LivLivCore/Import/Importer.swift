// Any supported layered part package (or a native .livliv) in, a validated LivLiv 4.3 package out (import.ts, pack.ts,
// zip-select.ts). Everything here runs off the main thread on the caller's queue; `cancelled` is polled between steps.
import Foundation

private let studioAuxDir = #"(?i)(?:^|/)(?:raw|crops|head_refs|expr_refs|refs|reference|references|thumbs|thumbnails|preview|previews|history|backups?|docs)/"#
private let looseSkipStem = #"(?i)^(?:full|source|original|master|master_front|composite|preview|thumb|thumbnail|cover|avatar|all|input|reference|ref|sheet)"#

/// the image paths a manifest names, so a studio's oversized archive inflates only those
func collectAssetRefs(_ raw: JObj, _ format: ExternalFormat) -> [String] {
    var refs: [String] = [], seen = Set<String>()
    func add(_ v: Any?) {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, !test("(?i)^data:", s), !seen.contains(s) else { return }
        seen.insert(s); refs.append(s)
    }
    func walk(_ arr: Any?, _ keys: [String], _ prefix: String = "") {
        for item in (arr as? [Any]) ?? [] {
            if let s = item as? String { add("\(prefix)\(s).png"); continue }
            guard let o = item as? JObj else { continue }
            var found = false
            for k in keys { if let s = o[k] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty { add(s); found = true } }
            if !found, let id = o["id"] as? String, !prefix.isEmpty { add("\(prefix)\(id).png") }
        }
    }
    switch format {
    case .livliv:
        walk(raw["layers"], ["texture", "mask", "talk", "brow_tex"])
        for l in (raw["layers"] as? [Any]) ?? [] { for f in ((l as? JObj)?["frames"] as? [Any]) ?? [] { add(f) } }
        for v in ((raw["files"] as? JObj) ?? [:]).values { add(v) }
    case .langcore, .return7, .komarig, .mixel, .zerosdk, .lobehub, .kirie:
        walk(raw["parts"], ["src", "imageUrl", "file"], "parts/")
    case .fanhhh:
        walk(raw["layers"], ["file", "src"]); walk(raw["parts"], ["file", "src"], "parts/")
    case .vitasid:
        walk(raw["layers"], ["file"], "parts/")
        add("parts/eye_closed_left.png"); add("parts/eye_closed_right.png"); add("parts/mouth_open.png")
    case .kumi, .jeff:
        walk(raw["layers"], ["src", "image", "file"])
    case .mabataki:
        for v in ((raw["images"] as? JObj) ?? [:]).values { add(v) }
    case .sayaka:
        walk(raw["layers"], ["file"], "parts/")
    default: break
    }
    return refs
}

/// the files of a ZIP for import. A package within Zip.maxBytes unpacks whole; a studio archive past it (hundreds of MiB of
/// raw/ or reference sheets) reads its manifests first and inflates just the layers they name
func unzipForImport(_ zip: Data, limit: Int = Zip.maxBytes, cancelled: () -> Bool = { false }) throws -> ImportFiles {
    let entries = try Zip.list(zip)
    func ordered(_ m: [String: Data]) -> ImportFiles {
        var f = ImportFiles()
        for e in entries { if let d = m[e.name] { f[normPath(e.name)] = d } }
        return f
    }
    let total = entries.reduce(0) { $0 + $1.usize }
    if total <= limit { return ordered(try Zip.unzip(zip)) }
    if cancelled() { throw CancellationError() }

    let manifestNames = Set(entries.filter { test(#"(?i)\.(?:json|js)$"#, $0.name) && $0.usize <= Limits.modelJson && !test(studioAuxDir, normPath($0.name)) }.map(\.name))
    let rawManifests = try Zip.unzip(zip, only: manifestNames)
    var manifests = ImportFiles()
    for e in entries { if let d = rawManifests[e.name] { manifests[normPath(e.name)] = d } }
    let det = detectFormat(manifests)

    let norm = entries.map { (raw: $0.name, norm: normPath($0.name), lc: normPath($0.name).lowercased()) }
    var byNorm: [String: String] = [:]
    for e in norm where byNorm[e.norm] == nil { byNorm[e.norm] = e.raw }
    var keep = Set<String>()
    func pick(_ ref: String, _ baseDir: String) -> String? {
        let clean = normPath(ref)
        if clean.isEmpty { return nil }
        let stripped = replace(#"^(?:public/|assets/|model/)"#, clean, "", once: true)
        var cands = [baseDir + clean, clean]
        if stripped != clean { cands += [baseDir + stripped, stripped] }
        for c in cands { if let hit = byNorm[c] { return hit } }
        let lc = clean.lowercased(), slc = stripped.lowercased(), base = baseOf(lc)
        var suffixHit: String?, baseHit: String?
        for e in norm {
            if e.lc == lc || e.lc.hasSuffix("/" + lc) { return e.raw }
            if suffixHit == nil && !slc.isEmpty && e.lc.hasSuffix("/" + slc) { suffixHit = e.raw }
            if baseHit == nil && baseOf(e.lc) == base && !test(studioAuxDir, e.norm) { baseHit = e.raw }
        }
        return suffixHit ?? baseHit
    }
    if let entry = det.entryFile {
        if let r = byNorm[entry] { keep.insert(r) }
        if let blob = manifests[entry] {
            var parsed: JObj?
            if det.format == .kumi && entry.lowercased().hasSuffix(".js") {
                parsed = String(data: blob, encoding: .utf8).flatMap { extractJsObjectLiteral($0) }
            } else if entry.lowercased().hasSuffix(".json") {
                parsed = (try? parseJSON(blob)) as? JObj
            }
            if let parsed {
                try checkPartLists(parsed)
                if det.format == .sayaka {
                    for (i, item) in ((parsed["layers"] as? [Any]) ?? []).enumerated() {
                        guard let l = item as? JObj, jbool(l["visible"]) != false, jbool(l["hidden"]) != true else { continue }
                        let id = l["id"] as? String ?? "sayaka_\(i)"
                        if let hit = pick("parts/\(id).png", det.baseDir) ?? pick("raw/\(id).png", det.baseDir) ?? pick("\(id).png", det.baseDir) { keep.insert(hit) }
                    }
                } else if ![.loose, .psd, .k2d].contains(det.format) {
                    for ref in collectAssetRefs(parsed, det.format) { if let hit = pick(ref, det.baseDir) { keep.insert(hit) } }
                }
            }
        }
    } else {
        for e in norm where isImageFile(e.norm) && !test(studioAuxDir, e.norm) {
            if test(looseSkipStem, replace(#"\.[^.]+$"#, baseOf(e.norm), "")) { continue }
            keep.insert(e.raw)
        }
    }
    if keep.isEmpty { return ordered(try Zip.unzip(zip)) }
    let partNames = keep.subtracting(rawManifests.keys)
    var sum = rawManifests.values.reduce(0) { $0 + $1.count }
    for e in entries where partNames.contains(e.name) { sum += e.usize }
    if sum > limit { throw importError(.tooLarge, "LivLiv: the package's chosen files come to \(sum) bytes, more than \(limit)") }
    if cancelled() { throw CancellationError() }
    var parts = try Zip.unzip(zip, only: partNames)
    for (name, d) in rawManifests where keep.contains(name) { parts[name] = d }
    return ordered(parts)
}

/// the files of one picked file: a ZIP's contents, or the file itself (a .psd, a .k2d, a model.js)
public func importFiles(data: Data, fileName: String, cancelled: () -> Bool = { false }) throws -> ImportFiles {
    if Zip.isZip(data) { return try unzipForImport(data, cancelled: cancelled) }
    let name = fileName.isEmpty ? (isK2d(data) ? "model.k2d" : isPsd(data) ? "model.psd" : "model.bin") : fileName
    return ImportFiles([(normPath(name), data)])
}

/// the files of a picked folder, read where they are (memory-mapped), litter skipped; a lone ZIP inside is unpacked
public func importFiles(folder: URL, cancelled: () -> Bool = { false }) throws -> ImportFiles {
    let fm = FileManager.default
    guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
        throw importError(.notAModel, "LivLiv import: could not read the folder \(folder.lastPathComponent)")
    }
    let root = folder.standardizedFileURL.resolvingSymlinksInPath().path
    var files = ImportFiles(), total = 0, count = 0
    var found: [(String, URL, Int)] = []
    for case let url as URL in walker {
        if cancelled() { throw CancellationError() }
        let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard v?.isRegularFile == true else { continue }
        let full = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard full.hasPrefix(root + "/") else { continue }
        let rel = String(full.dropFirst(root.count + 1))
        let base = baseOf(rel)
        if base.hasPrefix("._") || base == ".DS_Store" || base == "Thumbs.db" || rel.hasPrefix("__MACOSX/") { continue }
        found.append((rel, url, v?.fileSize ?? 0))
    }
    found.sort { $0.0.count != $1.0.count ? $0.0.count < $1.0.count : $0.0 < $1.0 }
    // a studio folder's aux trees (raw/, references, previews) are left unread when the package would pass the limit
    let whole = found.reduce(0) { $0 + $1.2 }
    for (rel, url, size) in found {
        if whole > Zip.maxBytes && test(studioAuxDir, rel) { continue }
        count += 1; total += size
        if count > Zip.maxEntries { throw importError(.tooLarge, "LivLiv import: the folder has more than \(Zip.maxEntries) files") }
        if total > Zip.maxBytes { throw importError(.tooLarge, "LivLiv import: the folder's files are larger than \(Zip.maxBytes) bytes in all") }
        files[normPath(rel)] = try Data(contentsOf: url, options: .mappedIfSafe)
    }
    if files.order.count == 1, let only = files.map[files.order[0]], Zip.isZip(only) { return try unzipForImport(only, cancelled: cancelled) }
    return files
}

/// Import and compile any supported package (part-list manifests, model.js descriptors, .k2d, .mbtk, layered .psd, loose
/// RGBA folders) into a validated LivLiv 4.3 package; a native package passes through, its paths made relative to it
public func importModel(_ files: ImportFiles, options: ImportOptions = ImportOptions(), codec: ImageCodec,
                        cancelled: () -> Bool = { false }) throws -> ImportedModel {
    if cancelled() { throw CancellationError() }
    let det = detectFormat(files)
    let nameHint = options.name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? det.nameHint
    let px = PixelBudget(codec)

    if det.format == .livliv, let entry = det.entryFile, let json = files[entry] {
        let raw = try parseJSON(json)
        let model = try readModel(raw)
        var out: [String: Data] = [:]
        for (k, d) in files.entries { out[!det.baseDir.isEmpty && k.hasPrefix(det.baseDir) ? String(k.dropFirst(det.baseDir.count)) : k] = d }
        var roles: [String: String] = [:]
        for l in model.layers { roles[l.id] = l.role ?? l.group.rawValue }
        let report = ImportReport(format: .livliv, sourceLabel: "Native LivLiv Model", name: model.name, canvas: (Int(model.canvas.w), Int(model.canvas.h)),
                                  inputLayers: model.layers.count, outputLayers: model.layers.count, mappedRoles: roles, unmappedLayers: [],
                                  fixesApplied: [], diagnostics: [], score: 100)
        return ImportedModel(format: .livliv, modelJson: json, model: model, files: out, report: report)
    }

    func json(_ path: String) throws -> JObj {
        guard let d = files[path] else { throw importError(.missingFile, "LivLiv import: \(path) is missing") }
        if d.count > Limits.modelJson { throw importError(.tooLarge, "LivLiv import: \(path) is larger than \(Limits.modelJson) bytes") }
        guard let o = try parseJSON(d) as? JObj else { throw importError(.invalid, "LivLiv import: \(path) is not a JSON object") }
        return o
    }

    let ir: RigIR
    if det.format == .k2d, let e = det.entryFile, let d = files[e] {
        ir = try parseK2d(d, nameHint: nameHint, px: px)
    } else if det.format == .psd, let e = det.entryFile, let d = files[e] {
        ir = try parsePsd(d, nameHint: nameHint, px: px, cancelled: cancelled)
    } else if det.format == .kumi, let e = det.entryFile, let d = files[e] {
        let raw: JObj?
        if e.lowercased().hasSuffix(".js") { raw = String(data: d, encoding: .utf8).flatMap { extractJsObjectLiteral($0) } }
        else { raw = try json(e) }
        guard let raw else { throw importError(.notAModel, "LivLiv import: could not parse the model descriptor in \(e)") }
        try checkPartLists(raw)
        let parent = det.baseDir.hasSuffix("js/") ? String(det.baseDir.dropLast(3)) : det.baseDir
        ir = parseKumi(raw, files, parent, nameHint)
    } else if let e = det.entryFile, det.format != .loose {
        let raw = try json(e)
        try checkPartLists(raw)
        let base = det.baseDir
        switch det.format {
        case .langcore, .return7: ir = parseLangCoreOrReturn7(raw, files, base, nameHint, det.format)
        case .komarig, .mixel, .zerosdk: ir = try parseKomaMixelOrZeroSdk(raw, files, base, nameHint, det.format)
        case .lobehub: ir = parseLobeHub(raw, files, base, nameHint)
        case .mabataki: ir = parseMabataki(raw, files, base, nameHint)
        case .kirie: ir = parseKirie(raw, files, base, nameHint)
        case .fanhhh: ir = parseFanhhh(raw, files, base, nameHint)
        case .vitasid: ir = parseVitasid(raw, files, base, nameHint)
        case .jeff: ir = parseJeff(raw, files, base, nameHint)
        case .sayaka: ir = parseSayakaProject(raw, files, base, nameHint)
        default: ir = parseLooseFolder(files, base, nameHint, raw)
        }
    } else {
        var opt: JObj?
        if let e = det.entryFile, e.lowercased().hasSuffix(".json") { opt = try? json(e) }
        try checkPartLists(opt)
        ir = parseLooseFolder(files, det.baseDir, nameHint, opt)
    }

    if ir.layers.isEmpty, let e = det.entryFile, det.format != .psd, det.format != .k2d, !files.order.contains(where: isImageFile) {
        throw importError(.missingFile, "LivLiv import: \"\(e)\" was opened without its part PNGs. Pick the whole folder (including parts/ or img/), or zip the folder and open the .zip.")
    }
    if cancelled() { throw CancellationError() }
    return try compileRigIR(ir, options, px, cancelled: cancelled)
}

private extension String { var nonEmpty: String? { isEmpty ? nil : self } }

// MARK: - pack

private let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
    var c = UInt32(n)
    for _ in 0..<8 { c = c & 1 != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1 }
    return c
}
private func crc32(_ d: Data) -> UInt32 {
    var c: UInt32 = 0xffffffff
    d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in for x in b { c = crcTable[Int((c ^ UInt32(x)) & 0xff)] ^ (c >> 8) } }
    return c ^ 0xffffffff
}

/// a package's files as one standard .livliv (stored ZIP, model.json first, UTF-8 names)
public func packLivLiv(_ files: [String: Data]) -> Data {
    let names = files.keys.sorted { a, b in
        if a == "model.json" { return b != "model.json" }
        if b == "model.json" { return false }
        return a < b
    }
    var out = Data(), central = Data()
    func le16(_ v: Int, _ d: inout Data) { d.append(UInt8(v & 0xff)); d.append(UInt8(v >> 8 & 0xff)) }
    func le32(_ v: UInt32, _ d: inout Data) { for s in stride(from: 0, to: 32, by: 8) { d.append(UInt8(v >> UInt32(s) & 0xff)) } }
    for name in names {
        let clean = replace("^/+", name.replacingOccurrences(of: "\\", with: "/"), "")
        let nb = Data(clean.utf8), data = files[name]!, crc = crc32(data), size = UInt32(data.count), offset = UInt32(out.count)
        le32(0x04034b50, &out); le16(20, &out); le16(0x0800, &out); le16(0, &out); le16(0, &out); le16(0x5421, &out)
        le32(crc, &out); le32(size, &out); le32(size, &out); le16(nb.count, &out); le16(0, &out)
        out.append(nb); out.append(data)
        le32(0x02014b50, &central); le16(20, &central); le16(20, &central); le16(0x0800, &central); le16(0, &central); le16(0, &central); le16(0x5421, &central)
        le32(crc, &central); le32(size, &central); le32(size, &central); le16(nb.count, &central)
        le16(0, &central); le16(0, &central); le16(0, &central); le16(0, &central); le32(0, &central); le32(offset, &central)
        central.append(nb)
    }
    let cdStart = UInt32(out.count)
    out.append(central)
    le32(0x06054b50, &out); le16(0, &out); le16(0, &out); le16(names.count, &out); le16(names.count, &out)
    le32(UInt32(central.count), &out); le32(cdStart, &out); le16(0, &out)
    return out
}

/// a package's files written out as a folder (model.json beside its textures), replacing what was there
public func writeLivLivFolder(_ files: [String: Data], to folder: URL) throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, data) in files {
        let clean = normPath(name)
        if clean.isEmpty || clean.split(separator: "/").contains("..") { continue }
        let url = folder.appendingPathComponent(clean)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
