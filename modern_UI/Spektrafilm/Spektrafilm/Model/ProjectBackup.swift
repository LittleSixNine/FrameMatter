import Foundation

/// Archives carry references and typed records only. No path from a backup is
/// ever used as a write destination. Each restore creates new project IDs.
struct ProjectArchive: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var project: PhotoProject
        var edits: [Int: Sidecar] = [:]
        var pairs: [Int: HalfFramePair] = [:]

        func validate() throws {
            try project.validateReferences()
            let files = project.archivedFiles
            let indices = Set(files.indices)
            guard Set(edits.keys).isSubset(of: indices),
                  Set(pairs.keys) == Set(indices.filter { HalfFramePair.isPair(files[$0]) }),
                  (project.recorded ?? []).isSubset(of: Set(edits.keys.map { files[$0] })),
                  edits.filter({ $0.key < project.files.count && $0.value.hasProjectEdits }).count >= project.edited
            else { throw CocoaError(.fileReadCorruptFile) }
        }
    }
    var version = 1
    var entries: [Entry]

    static func snapshot(_ projects: [PhotoProject], root: URL) throws -> Self {
        guard !projects.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let entries = try projects.map { original -> Entry in
            var project = original
            try project.indexLegacyEdits(root: root)
            try project.validateReferences()
            var entry = Entry(project: project)
            let directory = root.appending(path: project.id.uuidString)
            // Edits, pairs and manifests are written atomically. Refuse a
            // mixed snapshot if a containing directory changed during reads.
            func revisions() throws -> [Date?] {
                try [directory, directory.appending(path: "Edits"), directory.appending(path: "Pairs")].map {
                    guard FileManager.default.fileExists(atPath: $0.path) else { return nil }
                    return try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                }
            }
            let before = try revisions()
            for (i, photo) in project.archivedFiles.enumerated() {
                let isPair = HalfFramePair.isPair(photo)
                if isPair {
                    let src = directory.appending(path: "Pairs").appending(path: photo.lastPathComponent)
                    guard let pair = HalfFramePair.load(src) else { throw CocoaError(.fileReadCorruptFile) }
                    entry.pairs[i] = pair
                }
                entry.edits[i] = try project.readEdit(photo, root: root, verifySource: false)
            }
            guard try revisions() == before else { throw CocoaError(.fileReadUnknown) }
            try entry.validate()
            return entry
        }
        let detached = entries.contains { $0.project.archivedFiles.count > $0.project.files.count }
        return Self(version: detached ? 2 : 1, entries: entries)
    }

    /// Inspect the saved revision without rewriting a sidecar or changing recency.
    static func check(_ projects: [PhotoProject], root: URL) throws -> Int {
        let archive = try snapshot(projects, root: root)
        var missing = Set<URL>()
        for entry in archive.entries {
            let files = entry.project.archivedFiles
            for (i, url) in files.enumerated() where !HalfFramePair.isPair(url) {
                if FileManager.default.fileExists(atPath: url.path) {
                    try entry.edits[i]?.source?.verifyOriginal(url)
                } else if i < entry.project.files.count {
                    missing.insert(url)
                }
            }
            for pair in entry.pairs.values {
                for url in [pair.left?.url, pair.right?.url].compactMap({ $0 })
                where !FileManager.default.fileExists(atPath: url.path) {
                    missing.insert(url)
                }
            }
        }
        return missing.count
    }

    func write(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    @discardableResult func restore(into root: URL, suffix: String) throws -> [PhotoProject] {
        guard (1...2).contains(version), !entries.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let fm = FileManager.default
        let stage = root.appending(path: ".restore-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        let copies = try entries.map { entry -> PhotoProject in
            var p = entry.project
            try entry.validate()
            let files = p.archivedFiles
            p.name += suffix
            p.id = UUID()
            p.modified = Date()
            let base = stage.appending(path: p.id.uuidString)
            let final = root.appending(path: p.id.uuidString)
            let edits = base.appending(path: "Edits")
            try fm.createDirectory(at: edits, withIntermediateDirectories: true)
            var renamed: [URL:URL] = [:]
            for (i, pair) in entry.pairs {
                let name = UUID().uuidString + "." + HalfFramePair.fileExtension
                try pair.save(to: base.appending(path: "Pairs").appending(path: name))
                renamed[files[i]] = final.appending(path: "Pairs").appending(path: name)
            }
            p.recorded = Set(entry.edits.keys.map { files[$0] })
            p.replaceURLs(renamed)
            for (i, edit) in entry.edits {
                let photo = renamed[files[i]] ?? files[i]
                let key = PhotoProject.editKey(photo)
                var restored = edit
                if HalfFramePair.isPair(photo) { restored.source = nil }
                try JSONEncoder().encode(restored).write(to: edits.appending(path: key), options: .withoutOverwriting)
            }
            try JSONEncoder().encode(p).write(to: base.appending(path: "project.json"))
            return p
        }
        var published: [URL] = []
        do {
            for copy in copies {
                let final = root.appending(path: copy.id.uuidString)
                try fm.moveItem(at: stage.appending(path: copy.id.uuidString), to: final)
                published.append(final)
            }
        } catch {
            for directory in published { try? fm.removeItem(at: directory) }
            throw error
        }
        return copies
    }

    static func rotate(_ project: PhotoProject, root: URL, keep: Int) throws {
        guard keep > 0 else { return }
        let fm = FileManager.default
        let directory = root.deletingLastPathComponent().appending(path: "ProjectBackups").appending(path: project.id.uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "auto-\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString).fmbackup")
        // A parseable archive can still fail restoration. Prove it before pruning.
        let trial = directory.appending(path: ".verify-" + UUID().uuidString)
        try fm.createDirectory(at: trial, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: trial) }
        let candidate = trial.appending(path: file.lastPathComponent)
        try snapshot([project], root: root).write(to: candidate)
        let saved = try Sidecar.projectDecoder.decode(ProjectArchive.self, from: Data(contentsOf: candidate))
        guard saved.entries.count == 1, saved.entries.first?.project.id == project.id else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try saved.restore(into: trial, suffix: "")
        try fm.moveItem(at: candidate, to: file)
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter {
                let name = $0.deletingPathExtension().lastPathComponent
                return $0.lastPathComponent != file.lastPathComponent && $0.pathExtension == "fmbackup" && name.hasPrefix("auto-") &&
                    name.count > 42 && Int(name.dropFirst(5).dropLast(37)) != nil &&
                    name.dropLast(36).last == "-" && UUID(uuidString: String(name.suffix(36))) != nil
            }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in files.dropFirst(keep - 1) {
            guard try old.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            try fm.removeItem(at: old)
        }
    }
}

extension ProjectLibrary {
    func backupBeforeClosing() {
        guard let active else { return }
        let keep = defaults.integer(forKey: "projects.automaticCopies")
        do { try ProjectArchive.rotate(active, root: root, keep: min(keep, 30)) }
        catch { message = L("Backup failed", zh: "自动备份失败") + " · " + error.localizedDescription }
    }
}
