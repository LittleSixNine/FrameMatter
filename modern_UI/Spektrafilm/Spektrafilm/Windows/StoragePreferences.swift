import SwiftUI

struct StoragePreferences: View {
    @Bindable var session: Session
    let section: PreferenceSection
    @AppStorage("projects.automaticCopies") private var copies = 0
    @State private var message = ""
    @State private var busy = false
    @State private var sizes: [URL: Int64]?
    @State private var pending: WorkflowOptions?
    @State private var matches: [URL:URL] = [:]

    var body: some View {
        if let library = session.projects {
            VStack(alignment: .leading, spacing: 22) {
                switch section {
                case .backup:
                    backups(library)
                    if !library.missing.isEmpty { missing(library) }
                case .storage: locations(library)
                case .transfer: preferences
                default: EmptyView()
                }
                if busy || !message.isEmpty {
                    HStack {
                        if busy { ProgressView().controlSize(.small) }
                        Text(message).font(.callout).textSelection(.enabled)
                        Spacer()
                        if !busy { Button(L("Close", zh: "关闭")) { message = "" } }
                    }.padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .disabled(busy || session.batchExporting)
            .alert(L("Import workflow preferences?", zh: "导入工作偏好设置？"), isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { settings in
                Button(L("Cancel", zh: "取消"), role: .cancel) {}
                Button(L("Import", zh: "导入")) {
                    WorkflowPreferences.shared.value = settings
                    session.syncItems = settings.syncItems
                    message = L("Preferences imported.", zh: "偏好设置已导入。")
                }
            } message: { _ in
                Text(L("Replaces layout, import, editing, scope, export and shortcut defaults. Permissions and paths are unchanged.",
                       zh: "替换布局、导入、编辑、勾选范围、导出和快捷键偏好。权限和本机路径保持不变。"))
            }
            .alert(L("Relink \(matches.count) originals?", zh: "重新关联 \(matches.count) 张原片？"),
                   isPresented: Binding(get: { !matches.isEmpty }, set: { if !$0 { matches = [:] } }), presenting: matches) { changes in
                Button(L("Cancel", zh: "取消"), role: .cancel) {}
                Button(L("Relink", zh: "重新关联")) { session.relinkBatch(changes) }
            } message: { changes in
                Text(changes.values.first?.deletingLastPathComponent().path ?? "")
            }
        }
    }

    private func locations(_ library: ProjectLibrary) -> some View {
        let backups = library.root.deletingLastPathComponent().appending(path: "ProjectBackups")
        let paths = [library.root, backups, Session.diskCacheRoot, Diagnostics.shared.logDirectory]
        let labels = [L("Projects & edits", zh: "项目与编辑记录"), L("Automatic backups", zh: "自动备份"),
                      L("Cache", zh: "磁盘缓存"), L("Logs", zh: "运行日志")]
        return SettingsGroup(L("Data on this Mac", zh: "本机数据")) {
            ForEach(paths.indices, id: \.self) { index in
                let url = paths[index]
                HStack {
                    Text(labels[index])
                    Spacer()
                    if let sizes {
                        Text(sizes[url].map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
                            ?? L("Unavailable", zh: "暂不可用"))
                    } else {
                        Text("…")
                    }
                    Button(L("Show", zh: "在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        .disabled(!FileManager.default.fileExists(atPath: url.path))
                }
                Text(url.path).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                Divider()
            }
            if FileManager.default.fileExists(atPath: FrameMatterPaths.current.support.appending(path: ".storage-v1").path) {
                Text(L("Storage migration complete", zh: "旧版数据迁移检查已完成")).font(.callout).foregroundStyle(.secondary)
            }
            Button(L("Check project files", zh: "检查项目数据完整性")) { run(library, .check) }
        }.task(id: paths) {
            sizes = nil
            let measured = await Task.detached(priority: .utility) {
                Self.sizesOf(paths)
            }.value
            guard !Task.isCancelled else { return }
            sizes = measured
        }
    }

    nonisolated static func sizesOf(_ paths: [URL]) -> [URL:Int64] {
        var result: [URL:Int64] = [:]
        for path in paths {
            // A missing volume or an incomplete traversal has no reliable total.
            guard (try? path.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            var count: Int64 = 0
            var complete = true
            let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
            guard let files = FileManager.default.enumerator(at: path, includingPropertiesForKeys: Array(keys),
                errorHandler: { _, _ in complete = false; return false }) else { continue }
            for case let file as URL in files {
                guard let info = try? file.resourceValues(forKeys: keys), let regular = info.isRegularFile
                else { complete = false; break }
                if regular {
                    guard let bytes = info.fileSize else { complete = false; break }
                    count += Int64(bytes)
                }
            }
            if complete { result[path] = count }
        }
        return result
    }

    private func backups(_ library: ProjectLibrary) -> some View {
        SettingsGroup(L("Project backup", zh: "项目备份")) {
            Picker(L("On closing a project", zh: "关闭项目时自动备份"), selection: $copies) {
                Text(L("Off", zh: "关闭")).tag(0)
                ForEach([1,3,5,10,30], id: \.self) { n in Text(L("Keep \(n) per project", zh: "每个项目保留 \(n) 份")).tag(n) }
            }
            Text(L("Includes edits (also for removed photos), pairs and paths. Keep originals separately. Restore creates new projects.",
                   zh: "包含编辑记录（含已移出队列的照片）、半格拼接和原片路径。请另存原片。恢复时会新建项目副本。")).font(.callout)
            HStack {
                Button(L("Back up current…", zh: "备份当前项目…")) { run(library, .current) }.disabled(library.active == nil)
                Button(L("Back up all…", zh: "备份全部项目…")) { run(library, .all) }
                Button(L("Restore copy…", zh: "恢复为副本…")) { run(library, .restore) }
            }

        }
    }

    private enum Operation { case all, current, restore, check }
    private func run(_ library: ProjectLibrary, _ action: Operation) {
        guard !busy, !session.batchExporting else { return }
        var target: URL?
        if action == .restore {
            let panel = NSOpenPanel()
            guard panel.runModal() == .OK, let url = panel.url else { return }
            target = url
        } else if action != .check {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "FrameMatter-\(Int(Date().timeIntervalSince1970)).fmbackup"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            target = url
        }
        if action == .current || action == .all {
            guard let target else { return }
            do { try Exporter.validateDocument(target, kind: .backup, session: session) }
            catch { message = Exporter.outputMessage(error); return }
            guard session.flushSave(), session.saveProject() else { return }
        }
        library.refresh()
        if let issue = library.message, action != .restore { message = issue; return }
        let projects = action == .current ? [library.active].compactMap { $0 } : library.recent
        guard action == .restore || !projects.isEmpty else {
            message = L("No projects yet.", zh: "暂无可处理的项目。")
            return
        }
        let root = library.root
        let suffix = L(" (restored)", zh: "（恢复副本）")
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do {
                if action == .check {
                    let missing = try await Task.detached(priority: .utility) {
                        try ProjectArchive.check(projects, root: root)
                    }.value
                    message = missing == 0
                        ? L("Checked \(projects.count) saved projects", zh: "已检查 \(projects.count) 个已保存项目")
                        : L("Project records intact · \(missing) originals offline", zh: "项目记录完整，\(missing) 张原片不在线")
                    return
                }
                let count = try await Task.detached(priority: .utility) { [target] in
                    if action == .restore, let target {
                        let archive = try Sidecar.projectDecoder.decode(ProjectArchive.self, from: Data(contentsOf: target))
                        return try archive.restore(into: root, suffix: suffix).count
                    }
                    let archive = try ProjectArchive.snapshot(projects, root: root)
                    if let target { try archive.write(to: target) }
                    return archive.entries.count
                }.value
                library.refresh()
                message = L("Completed · \(count) projects", zh: "已完成，共 \(count) 个项目")
            } catch { message = error.localizedDescription }
        }
    }

    private func missing(_ library: ProjectLibrary) -> some View {
        SettingsGroup(L("Missing originals", zh: "丢失的原片")) {
            Button(L("Match filenames in folder…", zh: "选择文件夹，匹配同名原片…")) {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                guard panel.runModal() == .OK, let url = panel.url else { return }
                matches.removeAll()
                let candidates = Dictionary(grouping: Library.frames(at: url), by: { $0.id.lastPathComponent })
                let existing = Set(session.frames.map(\.id))
                for (name, group) in Dictionary(grouping: library.missing, by: \.lastPathComponent) {
                    guard group.count == 1, let found = candidates[name], found.count == 1,
                          !existing.contains(found[0].id) else { continue }
                    if let saved = session.loadEdit(for: group[0])?.source, let digest = saved.headDigest {
                        let current = Sidecar.identity(of: found[0].id)
                        guard current.headDigest == digest, saved.size == current.size else { continue }
                    }
                    matches[group[0]] = found[0].id
                }
                if matches.isEmpty { message = L("No unique matches", zh: "没有可唯一匹配的原片。") }
            }
            ForEach(library.missing, id: \.self) { file in
                Button(file.lastPathComponent) { session.locatePhoto(file) }.help(file.path)
            }
        }
    }

    private var preferences: some View {
        SettingsGroup(L("Workflow preferences", zh: "工作偏好设置")) {
            HStack {
                Button(L("Export…", zh: "导出偏好…")) {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "FrameMatter-settings.json"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do {
                        try Exporter.validateDocument(url, kind: .preferences, session: session)
                        try JSONEncoder().encode(WorkflowPreferences.shared.value.validated()).write(to: url, options: .atomic)
                        message = url.path
                    } catch { message = Exporter.outputMessage(error) }
                }
                Button(L("Import…", zh: "导入偏好…")) {
                    let panel = NSOpenPanel()
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do { pending = try JSONDecoder().decode(WorkflowOptions.self, from: Data(contentsOf: url)).validated() }
                    catch { message = error.localizedDescription }
                }
            }
        }
    }
}
