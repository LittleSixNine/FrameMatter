// Run on macOS with Swift. A transfer contains edits and references, never image data.
import Foundation
import CryptoKit

typealias Object = [String: Any]
let fm = FileManager.default
let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
let current = support.appendingPathComponent("FrameMatter/Sidecars")
let legacy = support.appendingPathComponent("SpektraLab/Sidecars")
let limit = 4 * 1024 * 1024
let usage = """
swift PairTransfer.swift pack 原半格文件 新半格文件 [Sidecars目录]
swift PairTransfer.swift unpack 半格文件 原图目录 [Sidecars目录 | --new-project 项目名]
"""

func require(_ test: Bool, _ reason: String) throws {
    if !test { throw NSError(domain: "FrameMatter", code: 1, userInfo: [NSLocalizedDescriptionKey: reason]) }
}

func object(_ url: URL) throws -> Object {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let data = try file.read(upToCount: limit) ?? Data()
    try require(data.count < limit, "JSON 文件过大")
    guard let obj = try JSONSerialization.jsonObject(with: data) as? Object else {
        throw CocoaError(.fileReadCorruptFile)
    }
    return obj
}

func write(_ obj: Object, to url: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
    try require(data.count < limit, "JSON 文件过大")
    try data.write(to: url, options: .withoutOverwriting)
}

// Mirror Sidecar.key, PhotoProject.editKey and Sidecar.storedURL in Build 6.
// A project can move, so even the long-name fallback hashes only "/<name>".
func editFile(_ pair: URL, in directory: URL, project: Bool = false) -> URL {
    var name = pair.lastPathComponent
    let suffix = ".spektra.json"
    if project && (name + suffix).utf8.count <= 255 {
        return directory.appendingPathComponent(name + suffix)
    }
    let path = project ? "/" + name : pair.standardizedFileURL.path
    let hash = SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    let tail = "-" + hash + suffix
    let old = directory.appendingPathComponent(name + (project ? suffix : tail))
    while name.utf8.count + tail.utf8.count > 255 { name.removeLast() }
    let bounded = directory.appendingPathComponent(name + tail)
    if name != pair.lastPathComponent && !fm.fileExists(atPath: bounded.path) && fm.fileExists(atPath: old.path) {
        return old
    }
    return bounded
}

func edits(for pair: URL, override: URL?) throws -> Object? {
    func read(_ file: URL) throws -> Object? {
        do { return try object(file) }
        catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile { return nil }
    }
    if let store = override { return try read(editFile(pair, in: store)) }
    let folder = pair.deletingLastPathComponent()
    let owner = folder.deletingLastPathComponent()
    if folder.lastPathComponent == "Pairs" &&
        (owner.deletingLastPathComponent().lastPathComponent == "Projects" ||
         fm.fileExists(atPath: owner.appendingPathComponent("project.json").path)) {
        // Never borrow another project's or the original global pair's grade.
        return try read(editFile(pair, in: owner.appendingPathComponent("Edits"), project: true))
    }
    let stores = owner.path == legacy.path ? [legacy, current] : [current, legacy]
    for store in stores {
        if let found = try read(editFile(pair, in: store)) { return found }
    }
    // During migration a pair may be copied before its path-keyed edit is re-keyed.
    // A matching name alone is not evidence of the same pair.
    if folder.lastPathComponent == "Pairs" && owner.path == current.path {
        let old = legacy.appendingPathComponent("Pairs").appendingPathComponent(pair.lastPathComponent)
        if fm.contentsEqual(atPath: pair.path, andPath: old.path) {
            return try read(editFile(old, in: legacy))
        }
    }
    return nil
}

// Windows stores a flat, sparse manual input. Mac BalanceShift requires both fields.
func translateDecode(_ obj: inout Object, packing: Bool) {
    guard var decode = obj["decode"] as? Object else { return }
    if !packing, let input = decode["inputBalance"] as? Object {
        decode["inputBalance"] = ["warmth": input["warmth"] ?? 0, "tint": input["tint"] ?? 0]
    }
    if var manual = decode["manualInput"] as? Object {
        let balance = manual["balance"] as? Object
        if packing {
            for key in ["warmth", "tint"] { manual[key] = balance?[key] ?? manual[key] ?? 0 }
        } else {
            manual["balance"] = ["warmth": manual["warmth"] ?? balance?["warmth"] ?? 0,
                                 "tint": manual["tint"] ?? balance?["tint"] ?? 0]
        }
        decode["manualInput"] = manual
    }
    obj["decode"] = decode
}

// Build 6 stores a sampled RGB colour. Windows edits the corresponding HSL centre.
// Match hslCoordinates in Shaders.metal, including its near-neutral threshold.
func pointColour(_ value: Object, packing: Bool) throws -> Object {
    if packing, let rgb = value["sample"] as? [Double], rgb.count == 3 {
        let r = rgb[0], g = rgb[1], b = rgb[2]
        let hi = max(r, g, b), lo = min(r, g, b)
        let d = hi - lo, l = (hi + lo) / 2
        var h = 0.0, s = 0.0
        if d > 0.00001 {
            let sector = hi == r ? (g-b)/d : hi == g ? (b-r)/d + 2 : (r-g)/d + 4
            h = sector/6 - floor(sector/6)
            s = d / max(0.00001, 1 - abs(2*l - 1))
        }
        var result = value["shift"] as? Object ?? [:]
        result["h"] = h; result["s"] = s; result["l"] = l
        result["dh"] = value["hueWidth"] ?? 40
        result["ds"] = value["saturationWidth"] ?? 50
        result["dl"] = value["lightnessWidth"] ?? 30
        return result
    }
    if !packing, value["sample"] != nil { return value }
    guard let h = value["h"] as? Double, let s = value["s"] as? Double, let l = value["l"] as? Double,
          (0...1).contains(h), (0...1).contains(s), (0...1).contains(l) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    if packing { return value } // Repacking an already portable pair.
    let amplitude = s * min(l, 1-l)
    func channel(_ offset: Double) -> Double {
        let k = (offset + 12*h).truncatingRemainder(dividingBy: 12)
        return l - amplitude * max(-1, min(k-3, 9-k, 1))
    }
    let shift: Object = ["hue": value["hue"] ?? 0, "saturation": value["saturation"] ?? 0,
                         "lightness": value["lightness"] ?? 0]
    return ["sample": [channel(0), channel(8), channel(4)], "shift": shift,
            "hueWidth": value["dh"] ?? 40, "saturationWidth": value["ds"] ?? 50,
            "lightnessWidth": value["dl"] ?? 30]
}

func translateGrade(_ obj: inout Object, packing: Bool) throws {
    guard var grade = obj["adjustments"] as? Object else { return }
    for zone in ["shadow", "highlight"] {
        let nested = zone + "Balance", temp = zone + "Temp", tint = zone + "Tint"
        if packing, let balance = grade[nested] as? Object {
            grade[temp] = balance["warmth"] ?? 0
            grade[tint] = balance["tint"] ?? 0
        } else if !packing && (grade[temp] != nil || grade[tint] != nil) {
            grade[nested] = ["warmth": grade[temp] ?? 0, "tint": grade[tint] ?? 0]
        }
    }
    let from = packing ? "colorBalanceAmount" : "wheelStrength"
    let to = packing ? "wheelStrength" : "colorBalanceAmount"
    if let amount = grade[from] { grade[to] = amount }
    if let point = grade["pointColor"] as? Object {
        grade["pointColor"] = try pointColour(point, packing: packing)
    }
    obj["adjustments"] = grade
}

func translateSettings(_ settings: inout Object, packing: Bool) throws {
    settings.removeValue(forKey: "source")
    translateDecode(&settings, packing: packing)
    try translateGrade(&settings, packing: packing)
    guard var params = settings["params"] as? Object else { return }
    if var diffusion = params["diffusion"] as? Object {
        let from = packing ? "scale" : "spatialScale"
        let to = packing ? "spatialScale" : "scale"
        diffusion[to] = diffusion[from] ?? diffusion[to] ?? 1
        params["diffusion"] = diffusion
    }
    // An invalid enum here makes Build 6 reject the entire shared edit.
    let flips = ["original", "horizontal", "vertical", "both"]
    for (group, key, values) in [("lightLeaks", "wideDirection", ["left", "right", "top", "bottom"]),
                                 ("lightLeaks", "wideFlip", flips), ("agingTextures", "flip", flips)] {
        guard var effect = params[group] as? Object, let raw = effect[key] else { continue }
        guard let i = (raw as? Int) ?? (raw as? String).flatMap(values.firstIndex(of:)), values.indices.contains(i) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if packing { effect[key] = values[i] } else { effect[key] = i }
        params[group] = effect
    }
    params.removeValue(forKey: "doubleExposure") // A local third photo is not part of the transfer.
    settings["params"] = params
}

// Publish only a complete, new project. Never rewrite an existing project's file list.
func newProject(_ name: String, pair: Object, settings: Object?) throws -> URL {
    if let settings {
        // PhotoProject.readEdit is stricter than the legacy global reader.
        let schema = settings["schemaVersion"] as? Int ?? 2
        try require((2...3).contains(schema) && settings["params"] is Object && settings["adjustments"] is Object,
                    "项目需要完整的整组编辑记录，请检查传入文件")
    }
    let root = support.appendingPathComponent("FrameMatter/Projects")
    let id = UUID().uuidString
    let dir = root.appendingPathComponent(id)
    let stage = root.appendingPathComponent(".transfer-" + id)
    let relative = "Pairs/Half-Frame " + id + ".spektrapair"
    let dest = dir.appendingPathComponent(relative)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    try fm.createDirectory(at: stage, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: stage) }
    let edits = stage.appendingPathComponent("Edits")
    try fm.createDirectory(at: edits, withIntermediateDirectories: false)
    try fm.createDirectory(at: stage.appendingPathComponent("Pairs"), withIntermediateDirectories: false)
    try write(pair, to: stage.appendingPathComponent(relative))
    if let settings { try write(settings, to: editFile(dest, in: edits, project: true)) }
    let now = Date.timeIntervalSinceReferenceDate
    let files = [dest.absoluteString]
    // Build 6 rejects a count larger than the number of non-neutral edits.
    // Only count known print work here. The app recounts direct edits on open.
    let state = settings?["state"] as? Object
    let printed = state?["processed"] != nil || state?["stale"] != nil
    let manifest: Object = ["id": id, "name": name, "created": now, "modified": now,
                            "files": files, "current": dest.absoluteString, "picked": [],
                            "recorded": settings == nil ? [] : files, "edited": printed ? 1 : 0,
                            "sort": "fileName", "filter": "all"]
    try write(manifest, to: stage.appendingPathComponent("project.json"))
    try fm.moveItem(at: stage, to: dir)
    return dest
}

func run() throws {
    let a = CommandLine.arguments
    try require((4...6).contains(a.count) && ["pack", "unpack"].contains(a[1]), usage)
    let packing = a[1] == "pack"
    let project = a.count == 6 ? a[5].trimmingCharacters(in: .whitespacesAndNewlines) : nil
    if let project { try require(!packing && a[4] == "--new-project" && !project.isEmpty, usage) }
    if a.count == 5 { try require(!a[4].isEmpty && !a[4].hasPrefix("--"), usage) }
    let store = a.count == 5 ? URL(fileURLWithPath: a[4]).standardizedFileURL : nil
    let src = URL(fileURLWithPath: a[2]).standardizedFileURL
    let target = URL(fileURLWithPath: a[3]).standardizedFileURL
    var pair = try object(src)
    try require(src.pathExtension.lowercased() == "spektrapair" &&
                (pair["schemaVersion"] == nil || pair["schemaVersion"] as? Int == 1) &&
                pair["folder"] is String, "无法识别的半格文件")
    let embedded = pair.removeValue(forKey: "frameMatterSettings")
    try require(embedded == nil || embedded is Object, "无效的整组设置")
    var settings = embedded as? Object
    if packing {
        try require(target.pathExtension.lowercased() == "spektrapair", "输出文件须为 .spektrapair")
        if let saved = try edits(for: src, override: store) { settings = saved }
    }
    var names = [String: String]()
    for key in ["left", "right"] {
        guard let value = pair[key], !(value is NSNull) else { continue }
        guard var hole = value as? Object, let original = hole["path"] as? String,
              let leaf = original.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" }).last
        else { throw CocoaError(.fileReadCorruptFile) }
        let name = String(leaf)
        try require(!["", ".", ".."].contains(name) && !name.utf8.contains(0) &&
                    (names[name.lowercased()] ?? original) == original, "原图重名或文件名无效")
        names[name.lowercased()] = original
        if !packing {
            let file = target.appendingPathComponent(name)
            let info = try file.resourceValues(forKeys: [.isRegularFileKey])
            try require(info.isRegularFile == true, "找不到原图 " + name)
            hole["path"] = file.path
        }
        hole.removeValue(forKey: "meteredEV")
        hole.removeValue(forKey: "meteredFor")
        translateDecode(&hole, packing: packing)
        try translateGrade(&hole, packing: packing)
        pair[key] = hole
    }
    try require(!names.isEmpty, "半格中没有照片")
    if var s = settings {
        try translateSettings(&s, packing: packing)
        settings = s
    } else {
        FileHandle.standardError.write(Data("注意：未找到整组设置，仅转移半格布局和单格编辑。\n".utf8))
    }
    if packing {
        pair["frameMatterSettings"] = settings
        try write(pair, to: target)
        print(target.path)
        return
    }
    pair["folder"] = target.path
    if let project {
        print(try newProject(project, pair: pair, settings: settings).path)
        return
    }
    let directory = (store ?? current).appendingPathComponent("Pairs")
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let dest = directory.appendingPathComponent("Half-Frame " + UUID().uuidString + ".spektrapair")
    let edit = editFile(dest, in: store ?? current)
    if let settings { try write(settings, to: edit) }
    do { try write(pair, to: dest) }
    catch {
        if settings != nil { try? fm.removeItem(at: edit) }
        throw error
    }
    print(dest.path)
}

do { try run() } catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
