import Metal
import SwiftUI

struct ProjectHome: View {
    let session: Session
    @Bindable var library: ProjectLibrary
    @Environment(\.openWindow) private var openWindow
    @State private var search = ""
    @State private var renaming: PhotoProject?
    @State private var deleting: PhotoProject?
    @State private var name = ""
    @State private var hovered: UUID?

    private var matches: [PhotoProject] {
        let order = WorkflowPreferences.shared.value.imports.order
        let projects = library.recent.sorted {
            if order == 1 { return ($0.created ?? $0.modified) > ($1.created ?? $1.modified) }
            if order == 2 { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return $0.modified > $1.modified
        }
        return projects.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            WindowDragHandle().frame(height: Theme.Metric.topBarHeight)
            VStack(spacing: 24) {
                HStack(spacing: 16) {
                    Image("BootTitle").resizable().scaledToFit().frame(width: 200, height: 38)
                        .offset(x: -12) // Align the visible F, excluding transparent padding.
                    Spacer()
                    Button { session.createProject(Library.chooseFilesOrFolder()) } label: {
                        Label(L("New Project", zh: "新建项目"), systemImage: "plus")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color(hex: 0x261D12))
                            .padding(.horizontal, 20).frame(height: 38)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("projects.create")
                }
                HStack(spacing: 10) {
                    Text(L("Recent projects", zh: "最近项目")).font(.system(size: 20, weight: .semibold))
                    Text("\(library.recent.count)").foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    if !library.recent.isEmpty {
                        HStack {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                            TextField(L("Search projects", zh: "搜索项目"), text: $search).textFieldStyle(.plain)
                            if !search.isEmpty {
                                Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12).frame(width: 220, height: 32)
                        .background(Color.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
                    }
                }
                if library.recent.isEmpty {
                    empty
                } else if matches.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 248, maximum: 360), spacing: 22)],
                                  alignment: .leading, spacing: 24) {
                            ForEach(matches) { p in card(p) }
                        }
                        .padding(2)
                    }
                }
                Divider()
                HStack(spacing: 18) {
                    Button { openWindow(id: "settings") } label: {
                        Label {
                            Text(L("Settings", zh: "设置"))
                        } icon: {
                            Image(systemName: "gearshape")
                                .overlay(alignment: .topTrailing) {
                                    if AppUpdates.shared.badge { UpdateDot().offset(x: 3, y: -3) }
                                }
                        }
                    }.buttonStyle(.plain)
                    if !library.recent.isEmpty {
                        Text(L("Drop photos or a folder to create a project", zh: "拖入照片或文件夹即可新建项目"))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle(L("Reopen last project at launch", zh: "启动时继续上次项目"), isOn: $library.resume)
                        .toggleStyle(.checkbox).accessibilityIdentifier("projects.resume")
                }
                .font(.system(size: 13))
                .shadow(color: .black.opacity(0.7), radius: 1.4, x: 0, y: 0)
            }
            .padding(.horizontal, 56).padding(.top, 20).padding(.bottom, 32)
            .frame(maxWidth: 1370, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ProjectHomeBackground() }
        .contentShape(Rectangle())
        .alert(L("Rename project", zh: "重命名项目"), isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { project in
            TextField(L("Project name", zh: "项目名称"), text: $name)
            Button(L("Cancel", zh: "取消"), role: .cancel) {}
            Button(L("Save", zh: "保存")) {
                library.rename(project, to: name)
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert(L("Move project to Trash?", zh: "将项目移到废纸篓？"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { p in
            Button(L("Cancel", zh: "取消"), role: .cancel) {}
            Button(L("Move to Trash", zh: "移到废纸篓"), role: .destructive) { library.trash(p) }
        } message: { p in
            Text(L("“\(p.name)” and its edits will be moved to Trash. Original photos are kept.",
                   zh: "「\(p.name)」和本项目的编辑记录将移到废纸篓。硬盘上的原片会保留。"))
        }
    }

    private var empty: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.stack").font(.system(size: 44, weight: .light)).foregroundStyle(Theme.accent)
            Text(L("Drop photos or a folder here", zh: "将照片或文件夹拖到这里"))
                .font(.system(size: 19, weight: .semibold))
            Text(L("Edits are saved automatically in each project. Originals stay in place.",
                   zh: "每个项目独立保存编辑进度，原片留在原位置。")).foregroundStyle(.secondary)
            Button(L("Choose Photos…", zh: "选择照片…")) { session.openPanel() }
                .controlSize(.large).padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.018), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.16),
                 style: StrokeStyle(lineWidth: 1, dash: [6, 6])).allowsHitTesting(false))
    }

    private func card(_ p: PhotoProject) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { session.enterProject(p) } label: {
                let latest = WorkflowPreferences.shared.value.imports.latestCover
                ProjectCover(project: p, latest: latest)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Open \(p.name)", zh: "打开 \(p.name)"))
            .accessibilityIdentifier("projects.open.\(p.id)")
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(p.name).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(L("\(p.files.count) photos · \(p.edited) edited", zh: "\(p.files.count) 张 · 已编辑 \(p.edited) 张"))
                        Spacer(minLength: 0)
                        Text(p.modified.formatted(.relative(presentation: .named)))
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                .contentShape(Rectangle()).onTapGesture(count: 2) { session.enterProject(p) }
                Menu { actions(p) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L("Project options", zh: "项目操作"))
                    .accessibilityIdentifier("projects.menu.\(p.id)")
            }.padding(14)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(
            hovered == p.id ? Theme.accent : Color.white.opacity(0.07)).allowsHitTesting(false))
        .onHover { inside in
            if inside { hovered = p.id } else if hovered == p.id { hovered = nil }
        }
        .contextMenu { actions(p) }
    }

    @ViewBuilder private func actions(_ p: PhotoProject) -> some View {
        Button(L("Open Project", zh: "打开项目")) { session.enterProject(p) }
        Button(L("Rename…", zh: "重命名…")) { name = p.name; renaming = p }
        Button(L("Duplicate", zh: "复制项目")) { library.duplicate(p) }
        Button(L("Show in Finder", zh: "在 Finder 中显示")) {
            NSWorkspace.shared.activateFileViewerSelecting([library.directory(p.id)])
        }
        Divider()
        Button(L("Delete Project…", zh: "删除项目…"), role: .destructive) { deleting = p }
    }
}

private struct ProjectCover: View {
    let project: PhotoProject
    let latest: Bool
    private var preferred: URL? { project.cover ?? (latest ? project.lastEdited : nil) ?? project.coverURL }
    @State private var image: CGImage?

    var body: some View {
        Color.black.opacity(0.25)
            .aspectRatio(1.65, contentMode: .fit)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo.stack").font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .task(id: preferred) {
                image = nil
                for url in [preferred].compactMap({ $0 }) + project.coverCandidates.filter({ $0 != preferred }) {
                    guard !Task.isCancelled else { return }
                    if let preview = await ThumbnailCache.shared.thumbnail(for: url, maxPixel: 720) {
                        image = preview
                        break
                    }
                }
            }
    }
}

/// The full frame maps to the full window. The crest stays at the same
/// fraction of the height in every aspect ratio, independent of width.
private struct ProjectHomeBackground: View {
    @State private var image: CGImage?

    var body: some View {
        Color(hex: 0x010F0D)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task { image = await ProjectHomeArtwork.image.value }
    }
}

/// One lazy render shared by all home views, including those recreated after
/// an edit or a UI scale change. No display link, recurring GPU work or disk file.
final class ProjectHomeArtwork {
    static let image = Task.detached(priority: .userInitiated) { () -> CGImage? in
        do { return try render() }
        catch {
            NSLog("FrameMatter project background: %@", error.localizedDescription)
            return nil
        }
    }

    private static func render() throws -> CGImage? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let url = Bundle(for: ProjectHomeArtwork.self)
                .url(forResource: "ProjectEmulsion", withExtension: "msl", subdirectory: "Resources")
        else { return nil }
        let source = try String(contentsOf: url, encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: nil)
        guard let kernel = library.makeFunction(name: "expose") else { return nil }
        let pipeline = try device.makeComputePipelineState(function: kernel)
        let width = 5120, height = 2560
        let rowBytes = width * 4
        guard let buffer = device.makeBuffer(length: rowBytes * height, options: .storageModeShared),
              let queue = device.makeCommandQueue(), let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder(),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var size = SIMD2<UInt32>(UInt32(width), UInt32(height))
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.setBytes(&size, length: MemoryLayout.size(ofValue: size), index: 1)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }

        // Let Core Graphics retain the shared buffer for the image lifetime
        // rather than making a second 50 MiB copy of the pixels.
        let owner = Unmanaged.passRetained(buffer as AnyObject)
        guard let provider = CGDataProvider(dataInfo: owner.toOpaque(), data: buffer.contents(),
                                            size: rowBytes * height, releaseData: { info, _, _ in
            if let info { Unmanaged<AnyObject>.fromOpaque(info).release() }
        }) else {
            owner.release()
            return nil
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: rowBytes, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
