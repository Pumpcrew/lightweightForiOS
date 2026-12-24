#if canImport(CoreGraphics) && canImport(ImageIO)
import Foundation
import LivLivCore

/// A layered picture or part package the player does not open as it is (a layered .psd, a .k2d, a part-list folder or
/// ZIP, loose part PNGs) converted once into a .livliv package beside the others, then opened like any of them
public enum CharacterImporter {
    public struct Result: Sendable {
        /// the .livliv written
        public let package: URL
        public let report: ImportReport
    }

    /// whether `url` looks like something the importer converts (only names and small manifests are read)
    public static func importable(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return false }
        if isDir.boolValue { return folderImportable(url) }
        let ext = url.pathExtension.lowercased()
        if ["psd", "k2d", "mbtk"].contains(ext) { return true }
        if ext == "json" || ext == "js" { return folderImportable(url.deletingLastPathComponent()) }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        if isPsd(data) || isK2d(data) { return true }
        guard Zip.isZip(data), let entries = try? Zip.list(data) else { return false }
        let manifests = Set(entries.filter { isManifestName($0.name) && $0.usize <= Limits.modelJson }.map(\.name))
        let small = (try? Zip.unzip(data, only: manifests)) ?? [:]
        var files = ImportFiles()
        for e in entries { files[normPath(e.name)] = small[e.name] ?? Data() }
        return converts(files)
    }

    private static func folderImportable(_ folder: URL) -> Bool {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return false }
        let root = folder.standardizedFileURL.path
        var files = ImportFiles(), n = 0
        for case let u as URL in walker {
            n += 1
            if n > Zip.maxEntries { break }
            let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard v?.isRegularFile == true else { continue }
            let path = u.standardizedFileURL.path
            guard path.hasPrefix(root + "/") else { continue }
            let rel = normPath(String(path.dropFirst(root.count + 1)))
            let small = isManifestName(rel) && (v?.fileSize ?? .max) <= Limits.modelJson
            files[rel] = small ? ((try? Data(contentsOf: u)) ?? Data()) : Data()
        }
        return converts(files)
    }

    private static func isManifestName(_ n: String) -> Bool { let l = n.lowercased(); return l.hasSuffix(".json") || l.hasSuffix(".js") }

    private static func converts(_ files: ImportFiles) -> Bool {
        let det = detectFormat(files)
        if det.format == .livliv { return false }
        if det.entryFile != nil { return true }
        return files.order.filter(isImageFile).count >= 2
    }

    /// converts `url` (a file or a folder) and writes the .livliv into `folder`, named after the character
    public static func convert(_ url: URL, into folder: URL, options: ImportOptions = ImportOptions(),
                               cancelled: @escaping () -> Bool = { false }) throws -> Result {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        var source = url
        if !isDir.boolValue, ["json", "js"].contains(url.pathExtension.lowercased()) { source = url.deletingLastPathComponent(); isDir = true }
        let files: ImportFiles
        if isDir.boolValue {
            files = try importFiles(folder: source, cancelled: cancelled)
        } else {
            let data: Data
            do { data = try Data(contentsOf: source, options: .mappedIfSafe) } catch {
                throw LivLivError(.permission, "LivLiv: \(source.lastPathComponent) cannot be read (\(error.localizedDescription))")
            }
            if data.count > Zip.maxBytes { throw LivLivError(.tooLarge, "LivLiv import: \(source.lastPathComponent) is larger than \(Zip.maxBytes) bytes") }
            files = try importFiles(data: data, fileName: source.lastPathComponent, cancelled: cancelled)
        }
        let opts = options
        let model = try importModel(files, options: opts, codec: ImageIOCodec(), cancelled: cancelled)
        if cancelled() { throw CancellationError() }
        let packed = packLivLiv(model.files)
        let base = safeName(model.report.name.isEmpty ? source.deletingPathExtension().lastPathComponent : model.report.name)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var target = folder.appendingPathComponent(base + ".livliv"), k = 2
        while fm.fileExists(atPath: target.path) { target = folder.appendingPathComponent("\(base) \(k).livliv"); k += 1 }
        try packed.write(to: target, options: .atomic)
        return Result(package: target, report: model.report)
    }

    /// a file name from a character's name: no path separators or control characters, not empty, not too long
    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        let cleaned = s.unicodeScalars.map { bad.contains($0) ? "_" : String($0) }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "Imported" : String(cleaned.prefix(80))
    }
}
#endif
