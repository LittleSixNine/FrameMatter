// A project references originals. Only its settings and pair definitions are owned.
import AppKit
import Observation

struct PhotoProject: Codable, Identifiable {
    var id = UUID()
    var name: String
    var modified = Date()
    var created: Date? = Date()
    var lastEdited: URL?
    var files: [URL] = []
    var current: URL?
    var picked: Set<URL> = []
    var cover: URL?
    var sort: FilmstripSort = .fileName
    var filter: FilmstripFilter = .all
    var edited = 0
    // An absent index identifies a legacy manifest. Queue removal retains saved edits.
    var recorded: Set<URL>?

    var archivedFiles: [URL] {
        files + (recorded ?? []).subtracting(files).sorted { $0.absoluteString < $1.absoluteString }
    }

    // Old manifests only counted in-queue edits. Recover detached records
    // by their saved path and key, never by matching a basename alone.
    mutating func indexLegacyEdits(root: URL) throws {
        guard recorded == nil else { return }
        let dir = root.appending(path: id.uuidString)
        let edits = dir.appending(path: "Edits")
        let fm = FileManager.default
        guard fm.fileExists(atPath: edits.path) else { return }
        let members = Set(files.map(Self.editKey))
        var detached = Set<URL>()
        for file in try fm.contentsOfDirectory(at: edits, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        where file.lastPathComponent.hasSuffix(".spektra.json") && !members.contains(file.lastPathComponent) {
            let edit = try Sidecar.projectDecoder.decode(Sidecar.self, from: Data(contentsOf: file))
            guard let path = edit.source?.path, path.hasPrefix("/") else { continue }
            var original = URL(fileURLWithPath: path)
            if HalfFramePair.isPair(original) {
                original = dir.appending(path: "Pairs").appending(path: original.lastPathComponent)
            }
            if Self.editKey(original) == file.lastPathComponent { detached.insert(original) }
        }
        recorded = detached
    }

    func validateReferences() throws {
        let all = archivedFiles
        let members = Set(files)
        guard edited >= 0, edited <= files.count,
              all.allSatisfy({ $0.isFileURL && !$0.hasDirectoryPath && $0.path.hasPrefix("/") }),
              Set(all.map(\.standardizedFileURL)).count == all.count,
              [cover, current, lastEdited].compactMap({ $0 }).allSatisfy(members.contains),
              picked.isSubset(of: members) else { throw CocoaError(.fileReadCorruptFile) }
    }

    static func editKey(_ url: URL) -> String {
        let name = url.lastPathComponent
        if HalfFramePair.isPair(url) {
            let key = name + ".spektra.json"
            if key.utf8.count <= 255 { return key }
            // Pair paths change when a project is copied.
            return Sidecar.key(for: URL(fileURLWithPath: "/" + name))
        }
        return Sidecar.key(for: url)
    }

    func readEdit(_ url: URL, root: URL, verifySource: Bool = true) throws -> Sidecar? {
        let directory = root.appending(path: id.uuidString).appending(path: "Edits")
        let file = Sidecar.storedURL(for: url, in: directory, projectPair: HalfFramePair.isPair(url))
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile where recorded?.contains(url) != true { return nil }
        let edit = try Sidecar.projectDecoder.decode(Sidecar.self, from: data)
        if verifySource, !HalfFramePair.isPair(url), let source = edit.source {
            try source.verifyOriginal(url)
        }
        return edit
    }

    var coverURL: URL? { cover ?? files.first }
    var coverCandidates: [URL] { [cover].compactMap { $0 } + files.prefix(5).filter { $0 != cover } }

    mutating func replaceURLs(_ changes: [URL: URL]) {
        func replace(_ u: URL) -> URL { changes[u] ?? u }
        recorded = recorded.map { Set($0.map(replace)) }
        files = files.map(replace)
        current = current.map(replace)
        cover = cover.map(replace)
        lastEdited = lastEdited.map(replace)
        picked = Set(picked.map(replace))
    }
}

@MainActor @Observable
final class ProjectLibrary {
    let root: URL
    private(set) var recent: [PhotoProject] = []
    var active: PhotoProject?
    var message: String?
    var missing: [URL] = []
    @ObservationIgnored var edited = Set<URL>()
    var resume: Bool { didSet { defaults.set(resume, forKey: "projects.resume") } }
    let defaults: UserDefaults

    init(root: URL = FrameMatterPaths.current.support.appending(path: "Projects"),
         defaults: UserDefaults = .standard) {
        self.root = root
        self.defaults = defaults
        resume = defaults.bool(forKey: "projects.resume")
        refresh()
    }

    func directory(_ id: UUID) -> URL { root.appending(path: id.uuidString, directoryHint: .isDirectory) }
    func pairs(_ id: UUID) -> URL { directory(id).appending(path: "Pairs", directoryHint: .isDirectory) }
    func edits(_ id: UUID) -> URL { directory(id).appending(path: "Edits", directoryHint: .isDirectory) }
    func editURL(_ url: URL, in id: UUID) -> URL {
        // Pair filenames are unique within a project and stay stable in a copy.
        Sidecar.storedURL(for: url, in: edits(id), projectPair: HalfFramePair.isPair(url))
    }

    func refresh() {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                     options: .skipsHiddenFiles)
            var list: [PhotoProject] = []
            for entry in entries where UUID(uuidString: entry.lastPathComponent) != nil {
                do {
                    let data = try Data(contentsOf: entry.appending(path: "project.json"))
                    let p = try JSONDecoder().decode(PhotoProject.self, from: data)
                    try p.validateReferences()
                    guard p.id.uuidString == entry.lastPathComponent,
                          p.archivedFiles.allSatisfy({ $0.isFileURL && (!HalfFramePair.isPair($0) ||
                            $0.deletingLastPathComponent().standardizedFileURL.path == pairs(p.id).standardizedFileURL.path) })
                    else { throw CocoaError(.fileReadCorruptFile) }
                    list.append(p)
                } catch { message = L("Cannot read project", zh: "无法读取项目") + " \(entry.lastPathComponent)\n\(error.localizedDescription)" }
            }
            recent = list.sorted { $0.modified > $1.modified }
        } catch { message = error.localizedDescription }
    }

    func write(_ project: PhotoProject) throws {
        let target = directory(project.id).appending(path: "project.json")
        try JSONEncoder().encode(project).write(to: target, options: .atomic)
    }

    func rename(_ project: PhotoProject, to value: String) {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var p = project
        p.name = name
        do { try write(p); refresh() } catch { message = error.localizedDescription }
    }

    func duplicate(_ original: PhotoProject) {
        var copy = original
        copy.id = UUID()
        copy.name += L(" copy", zh: " 副本")
        copy.modified = Date()
        copy.created = copy.modified
        let pairsToCopy = copy.archivedFiles.filter(HalfFramePair.isPair)
        copy.replaceURLs(Dictionary(uniqueKeysWithValues: pairsToCopy.map {
            ($0, pairs(copy.id).appending(path: $0.lastPathComponent))
        }))
        do {
            try FileManager.default.copyItem(at: directory(original.id), to: directory(copy.id))
            try write(copy)
            refresh()
        } catch { message = error.localizedDescription }
    }

    func trash(_ project: PhotoProject) {
        guard active == nil else { return }
        do {
            try FileManager.default.trashItem(at: directory(project.id), resultingItemURL: nil)
            refresh()
        } catch { message = error.localizedDescription }
    }

    // Snapshot legacy edits once. Never consult the shared store during a project read.
    func imported(_ incoming: [Frame], into id: UUID, options: WorkflowOptions.Edit = .init(), presets: [DevelopPreset] = []) throws -> [Frame] {
        let fm = FileManager.default
        try fm.createDirectory(at: edits(id), withIntermediateDirectories: true)
        var seen = Set<URL>()
        var result: [Frame] = []
        for frame in incoming {
            let source = frame.id
            var target = source
            if HalfFramePair.isPair(source) {
                target = pairs(id).appending(path: source.lastPathComponent)
                if !fm.fileExists(atPath: target.path) {
                    guard let pair = HalfFramePair.load(source) else { continue }
                    try pair.save(to: target)
                }
            }
            guard seen.insert(target.standardizedFileURL).inserted else { continue }
            let dest = editURL(target, in: id)
            if active?.id == id, let active {
                _ = try active.readEdit(target, root: root)
            }
            if !fm.fileExists(atPath: dest.path) {
                if let legacy = Sidecar.load(for: source, migrate: false) {
                    if !HalfFramePair.isPair(source) { try legacy.source?.verifyOriginal(source) }
                    try legacy.save(for: target, destination: dest)
                } else if options != .init(), !HalfFramePair.isPair(target) {
                    let initial = options.seed(for: target, presets: presets)
                    try initial.save(for: target, destination: dest)
                }
            }
            result.append(Frame(id: target))
        }
        return result
    }
}

extension Sidecar {
    var hasProjectEdits: Bool {
        // Viewing seeds the film gate and reads as-shot temperature and tint.
        // Count print work by its state and direct edits by their controls.
        state != .unprocessed || !decode.manualInput.isNeutral || geometry != .default ||
            adjustments != .default || noFilm || paperBorder != nil || !masks.isEmpty ||
            decode.whiteBalance != .asShot || decode.lensCorrection || decode.perspective != RawPerspective() ||
            !decode.inputBalance.isNeutral
    }
}

extension Sidecar.Source {
    func verifyOriginal(_ url: URL) throws {
        // Offline originals still need to be readable for relinking and backup.
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let current = Sidecar.identity(of: url, includingDigest: headDigest != nil)
        if (size != nil && size != current.size) || (headDigest != nil && headDigest != current.headDigest) {
            let message = Locale.preferredLanguages.first?.hasPrefix("zh") == true
                ? "原片内容已变化，请恢复匹配的原片。" : "Original changed. Restore the matching file."
            throw NSError(domain: "FrameMatter.Project", code: 1, userInfo: [
                NSLocalizedDescriptionKey: message + " " + url.lastPathComponent
            ])
        }
    }
}
