// Shared by the macOS window, CLI and MCP. Run before any store is opened.
import Foundation

struct FrameMatterPaths: Sendable {
    static let current = FrameMatterPaths(library: FileManager.default.urls(
        for: .libraryDirectory, in: .userDomainMask)[0])
    let library: URL
    var support: URL { library.appending(path: "Application Support/FrameMatter") }
    var legacySupport: URL { library.appending(path: "Application Support/SpektraLab") }
    var cache: URL { library.appending(path: "Caches/FrameMatter") }
    var legacyCache: URL { library.appending(path: "Caches/com.hanze.spektralab") }
    var logs: URL { library.appending(path: "Logs/FrameMatter") }
    var legacyLogs: URL { library.appending(path: "Logs/SpektraLab") }

    private struct Step {
        let stage: MigrationProgress.Stage
        let perform: () throws -> Void
    }

    // Inventory first so the bar measures completed operations, including
    // individual project files. Only publish a project tree after rekeying it.
    func migrate(progress: (MigrationProgress) -> Void = { _ in }) throws {
        let fm = FileManager.default
        let done = support.appending(path: ".storage-v1")
        let importStorage = !fm.fileExists(atPath: done.path)
        let projects = support.appending(path: "Projects")
        let oldProjects = legacySupport.appending(path: "Projects")
        let importProjects = !fm.fileExists(atPath: projects.path) && fm.fileExists(atPath: oldProjects.path)
        guard importStorage || importProjects else { return }
        let staging = support.appending(path: ".projects-\(UUID().uuidString)")
        defer { if importProjects { try? fm.removeItem(at: staging) } }
        var steps: [Step] = []
        func copy(_ source: URL, to destination: URL, stage: MigrationProgress.Stage) throws {
            var folder: ObjCBool = false
            guard fm.fileExists(atPath: source.path, isDirectory: &folder),
                  try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { return }
            if folder.boolValue {
                for name in try fm.contentsOfDirectory(atPath: source.path).sorted() {
                    try copy(source.appending(path: name), to: destination.appending(path: name), stage: stage)
                }
            } else if !fm.fileExists(atPath: destination.path) {
                steps.append(Step(stage: stage) {
                    let parent = destination.deletingLastPathComponent()
                    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                    // A failed copy must not look like a finished file on retry.
                    let temporary = parent.appending(path: ".import-\(UUID().uuidString)")
                    defer { try? fm.removeItem(at: temporary) }
                    try fm.copyItem(at: source, to: temporary)
                    try fm.moveItem(at: temporary, to: destination)
                })
            }
        }

        if importProjects || (importStorage && [legacySupport, legacyLogs, legacyCache].contains(where: {
            fm.fileExists(atPath: $0.path)
        })) {
            progress(MigrationProgress(stage: .checking, completed: 0, total: 0))
        }
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        if importProjects {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try copy(oldProjects, to: staging, stage: .projects)
            steps.append(Step(stage: .projects) {
                try rebaseProjects(in: staging, from: oldProjects, to: projects)
                try fm.moveItem(at: staging, to: projects)
            })
        }
        if importStorage {
            let sidecars = legacySupport.appending(path: "Sidecars")
            let target = support.appending(path: "Sidecars")
            try copy(legacySupport.appending(path: "export-recipes.json"),
                     to: support.appending(path: "export-recipes.json"), stage: .recipes)
            if fm.fileExists(atPath: sidecars.path) {
                try copy(sidecars.appending(path: "Order"), to: target.appending(path: "Order"), stage: .order)
                let oldPairs = sidecars.appending(path: "Pairs")
                let pairs = target.appending(path: "Pairs")
                try copy(oldPairs, to: pairs, stage: .pairs)
                var pairKeys = Set<String>()
                if fm.fileExists(atPath: oldPairs.path) {
                    for old in try fm.contentsOfDirectory(at: oldPairs, includingPropertiesForKeys: nil)
                    where HalfFramePair.isPair(old) {
                        let key = Sidecar.key(for: old)
                        pairKeys.insert(key)
                        let new = pairs.appending(path: old.lastPathComponent)
                        let source = sidecars.appending(path: key)
                        let destination = target.appending(path: Sidecar.key(for: new))
                        guard fm.fileExists(atPath: source.path), !fm.fileExists(atPath: destination.path) else { continue }
                        steps.append(Step(stage: .pairs) {
                            guard fm.contentsEqual(atPath: old.path, andPath: new.path) else { return }
                            let edit = try JSONDecoder().decode(Sidecar.self, from: Data(contentsOf: source))
                            try edit.save(for: new, destination: destination)
                        })
                    }
                }
                for name in try fm.contentsOfDirectory(atPath: sidecars.path).sorted()
                where name.hasSuffix(".spektra.json") && !pairKeys.contains(name) {
                    try copy(sidecars.appending(path: name), to: target.appending(path: name), stage: .edits)
                }
            }
            if fm.fileExists(atPath: legacyLogs.path) {
                for name in try fm.contentsOfDirectory(atPath: legacyLogs.path) where name.hasSuffix(".jsonl") {
                    guard let prefix = LogCleanup.sessionPrefixes.first(where: name.hasPrefix) else { continue }
                    let renamed = LogCleanup.sessionPrefix + name.dropFirst(prefix.count)
                    try copy(legacyLogs.appending(path: name), to: logs.appending(path: renamed), stage: .logs)
                }
            }
            let oldStore = legacyCache.appending(path: "store")
            let store = cache.appending(path: "store")
            if fm.fileExists(atPath: oldStore.path), !fm.fileExists(atPath: store.path) {
                steps.append(Step(stage: .cache) {
                    try fm.createDirectory(at: cache, withIntermediateDirectories: true)
                    try fm.moveItem(at: oldStore, to: store)
                })
            }
            // Verify the moved index while errors can still be retried. Also
            // covers a previous attempt interrupted after moving the directory.
            if fm.fileExists(atPath: oldStore.appending(path: "index.sqlite").path) ||
                fm.fileExists(atPath: store.appending(path: "index.sqlite").path) {
                steps.append(Step(stage: .cache) { _ = try DiskCacheStore(root: store) })
            }
            if steps.isEmpty { return try Data().write(to: done, options: .atomic) }
            steps.append(Step(stage: .finishing) { try Data().write(to: done, options: .atomic) })
        }
        for (i, step) in steps.enumerated() {
            progress(MigrationProgress(stage: step.stage, completed: i, total: steps.count))
            try step.perform()
        }
        if let last = steps.last {
            progress(MigrationProgress(stage: last.stage, completed: steps.count, total: steps.count))
        }
    }

    private func rebaseProjects(in staging: URL, from legacy: URL, to root: URL) throws {
        for folder in try FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil) {
            guard let id = UUID(uuidString: folder.lastPathComponent) else { continue }
            let manifest = folder.appending(path: "project.json")
            var p = try JSONDecoder().decode(PhotoProject.self, from: Data(contentsOf: manifest))
            guard p.id == id else { throw CocoaError(.fileReadCorruptFile) }
            let oldPairs = legacy.appending(path: id.uuidString).appending(path: "Pairs").standardizedFileURL.path
            let local = p.archivedFiles.filter {
                HalfFramePair.isPair($0) && $0.deletingLastPathComponent().standardizedFileURL.path == oldPairs
            }
            guard !local.isEmpty else { continue }
            let pairs = root.appending(path: id.uuidString).appending(path: "Pairs")
            p.replaceURLs(Dictionary(uniqueKeysWithValues: Set(local).map {
                ($0, pairs.appending(path: $0.lastPathComponent))
            }))
            try JSONEncoder().encode(p).write(to: manifest, options: .atomic)
        }
    }
}

struct MigrationProgress: Sendable, Equatable {
    enum Stage: Sendable {
        case checking, projects, recipes, order, pairs, edits, logs, cache, finishing
    }
    let stage: Stage
    let completed: Int
    let total: Int
}
