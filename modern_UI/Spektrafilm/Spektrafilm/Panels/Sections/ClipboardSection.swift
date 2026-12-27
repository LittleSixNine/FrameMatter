import SwiftUI
import AppKit
import CoreImage
import Metal

struct DevelopPresetsSection: View {
    @Bindable var session: Session
    @AppStorage("filmArtwork.choices") private var artworkChoices = "{}"
    @AppStorage("filmArtwork.alternate") private var alternateArtwork = false
    @State private var search = ""
    @State private var category = "__all"
    @State private var favoritesOnly = false
    @State private var editing: DevelopPreset?
    @State private var removal: DevelopPreset?
    @State private var visiblePreviewIDs: Set<UUID> = []
    @State private var worker = PresetPreviewWorker()
    @State private var previewPhoto: URL?
    @State private var previews: [String: NSImage] = [:]
    @State private var previewErrors: [UUID: String] = [:]
    @State private var error: String?
    private var categories: [String] {
        Array(Set(session.developPresets.map { $0.category ?? "" })).filter { !$0.isEmpty }.sorted()
    }
    private var visible: [DevelopPreset] {
        session.developPresets.filter {
            (!favoritesOnly || $0.favorite == true) &&
            (category == "__all" || ($0.category ?? "") == category) &&
            (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search))
        }
    }
    private var requestedPreviews: [DevelopPreset] {
        PresetPreviewCache.requested(visible, onScreen: visiblePreviewIDs)
    }
    private var previewKey: String {
        guard let url = session.selection else { return "" }
        return requestedPreviews.map {
            $0.id.uuidString + PresetPreviewCache.key(for: $0, target: session.sidecar, url: url)
        }.joined(separator: "|")
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(L("Presets", zh: "预设")).font(Theme.Font.railTitle)
                Spacer(minLength: 0)
                Button { newPreset() } label: {
                    Label(L("New", zh: "新建"), systemImage: "plus")
                        .font(Theme.Font.caption)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(Theme.secondaryText.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help(L("Save new preset", zh: "保存新预设"))
                .accessibilityIdentifier("presets.new")
                .disabled(session.selection == nil || session.batchExporting)
                Button { session.toggleInspector(.presets) } label: {
                    Image(systemName: "sidebar.right").font(Theme.Font.caption)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help(L("Collapse", zh: "收起"))
                .accessibilityLabel(L("Collapse", zh: "收起"))
                .accessibilityIdentifier("inspector.collapse")
            }
            .padding(.horizontal, Theme.Metric.rowInset)
            .frame(height: Theme.Metric.panelHeaderHeight)
            .background(WindowDragHandle())
            Hairline()

            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondaryText)
                    TextField(L("Search presets", zh: "搜索预设"), text: $search)
                        .textFieldStyle(.plain)
                        .accessibilityIdentifier("presets.search")
                }
                .font(Theme.Font.caption)
                .padding(8)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.rule, lineWidth: 1))
                HStack(spacing: 4) {
                    filterButton(L("All", zh: "全部"), favorites: false)
                    filterButton(L("Favorites", zh: "收藏"), favorites: true)
                    Spacer(minLength: 4)
                    Menu {
                        Button(L("All categories", zh: "所有分类")) { category = "__all" }
                        ForEach(categories, id: \.self) { name in
                            Button(name) { category = name }
                        }
                    } label: {
                        Text(category == "__all" ? L("All categories", zh: "所有分类") : category)
                            .lineLimit(1).font(Theme.Font.caption).foregroundStyle(Theme.secondaryText)
                    }
                    .menuStyle(.borderlessButton)
                    .frame(maxWidth: 120, alignment: .trailing)
                    .accessibilityLabel(L("Category", zh: "分类"))
                }
            }
            .padding(.horizontal, Theme.Metric.rowInset)
            .padding(.top, 14).padding(.bottom, 12)

            if let active = session.developPresets.first(where: { $0.id == session.activeDevelopPresetID }) {
                let saved = active.applied(to: session.sidecar, perspectiveAllowed: session.canCorrectPerspective,
                                           rawAllowed: session.canApplyRAW)
                let modified = saved.params != session.params || saved.adjustments != session.adjustments
                    || saved.decode != session.sidecar.decode || saved.paperBorder != session.sidecar.paperBorder
                VStack(spacing: 0) {
                    Hairline()
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 4) {
                                Text(L("Current preset", zh: "当前预设")).foregroundStyle(Theme.secondaryText)
                                if modified { Text(L("· Modified", zh: "· 已修改")).foregroundStyle(Theme.accent) }
                            }.font(Theme.Font.caption)
                            Text(active.name).font(Theme.Font.caption).lineLimit(1).help(active.name)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Button(L("Update", zh: "更新")) {
                            var draft = active
                            draft.settings = session.sidecar
                            editing = draft
                        }
                        .font(Theme.Font.caption)
                        .disabled(session.selection == nil || session.batchExporting || !modified)
                    }.padding(.vertical, 12)
                    Hairline()
                }.padding(.horizontal, Theme.Metric.rowInset)
            }
            if let error {
                Text(error).font(Theme.Font.caption).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.Metric.rowInset).padding(.top, 8)
            }
            if visible.isEmpty {
                ContentUnavailableView {
                    Label(L("No presets", zh: "暂无预设"), systemImage: "square.stack")
                } description: {
                    Text(session.developPresets.isEmpty
                        ? L("Adjust a photo, then press New to save its look.", zh: "调整好照片后，点击「新建」保存为预设。")
                        : L("No matching presets. Try another search or category.", zh: "没有匹配的预设，请更换搜索词或分类。"))
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    presetGrid
                        .padding(.horizontal, Theme.Metric.rowInset)
                        .padding(.vertical, 16)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("presets.library")
            }
            Hairline()
            HStack {
                Text(L(String(visible.count) + " presets", zh: String(visible.count) + " 个预设"))
                    .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 0)
                if session.pasteTargets.count > 1,
                   let active = session.developPresets.first(where: { $0.id == session.activeDevelopPresetID }) {
                    Button(L("Apply to " + String(session.pasteTargets.count) + " photos", zh: "应用到 " + String(session.pasteTargets.count) + " 张照片")) {
                        session.applyDevelopPreset(active, toSelected: true)
                    }.font(Theme.Font.caption).disabled(session.batchExporting)
                }
            }.padding(.horizontal, Theme.Metric.rowInset).padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { session.reloadDevelopPresets() }
        .onChange(of: previewKey, initial: true) { updatePreviews() }
        .onDisappear { resetWorker() }
        .sheet(item: $editing) { preset in
            PresetEditor(preset: preset, categories: categories,
                         existing: session.developPresets.contains { $0.id == preset.id }, save: {
                try session.storeDevelopPreset($0)
            })
        }
        .alert(L("Delete preset?", zh: "删除预设？"), isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { preset in
            Button(L("Cancel", zh: "取消"), role: .cancel) {}
            Button(L("Delete", zh: "删除"), role: .destructive) { session.removeDevelopPreset(preset) }
        } message: { Text($0.name) }
    }

    private var presetGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: WorkflowPreferences.shared.value.largePreviews ? 1 : 2), spacing: 18) {
            ForEach(visible) { preset in
                VStack(alignment: .leading, spacing: 6) {
                    Button { session.applyDevelopPreset(preset) } label: {
                        ZStack {
                            Rectangle().fill(Theme.ground)
                            if previewPhoto == session.selection, let image = previews[preset.previewScopeID] {
                                Image(nsImage: image).resizable().scaledToFit()
                            } else if session.selection != nil && previewErrors[preset.id] == nil {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "photo").foregroundStyle(Theme.secondaryText)
                            }
                        }.aspectRatio(1.25, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(session.activeDevelopPresetID == preset.id ? Theme.accent : .clear, lineWidth: 2))
                            .overlay(alignment: .topLeading) {
                                PresetScopeBadges(items: preset.selectedItems)
                            }
                            .overlay(alignment: .bottomLeading) {
                                if preset.selectedItems.contains(.film),
                                   let artwork = FilmArtwork.selected(for: preset.settings.params.filmStock,
                                                                      choices: artworkChoices, alternate: alternateArtwork),
                                   let url = artwork.url, let image = NSImage(contentsOf: url) {
                                    let filmName = session.catalog.stock(artwork.stockID)?.name ?? artwork.title
                                    Image(nsImage: image).resizable().scaledToFit()
                                        .frame(width: 36, height: 36)
                                        .clipShape(RoundedRectangle(cornerRadius: 2))
                                        .shadow(color: .black.opacity(0.4), radius: 3, x: 0, y: 2)
                                        .padding(7)
                                        .help(filmName)
                                        .accessibilityLabel(filmName)
                                }
                            }
                            .overlay(alignment: .topTrailing) {
                                if session.activeDevelopPresetID == preset.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Theme.accent)
                                        .background(Theme.card, in: Circle())
                                        .padding(5)
                                        .accessibilityHidden(true)
                                }
                            }
                    }.buttonStyle(.plain)
                        .disabled(session.selection == nil || session.batchExporting)
                        .help(previewErrors[preset.id] ?? L("Apply to current photo", zh: "应用到当前照片"))
                        .accessibilityLabel(preset.name)
                        .accessibilityAddTraits(session.activeDevelopPresetID == preset.id ? .isSelected : [])
                    HStack(alignment: .center, spacing: 6) {
                        Text(preset.name).font(Theme.Font.caption).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            var changed = preset
                            changed.favorite = !(preset.favorite ?? false)
                            persist(changed)
                        } label: {
                            Image(systemName: preset.favorite == true ? "star.fill" : "star")
                                .foregroundStyle(preset.favorite == true ? Theme.accent : Theme.secondaryText)
                                .frame(width: 22, height: 22)
                        }.buttonStyle(.plain).help(L("Favorite", zh: "收藏"))
                        .accessibilityLabel((preset.favorite == true ? L("Unfavorite ", zh: "取消收藏 ") : L("Favorite ", zh: "收藏 ")) + preset.name)
                    }
                }.onScrollVisibilityChange(threshold: 0.01) { shown in
                    if shown { visiblePreviewIDs.insert(preset.id) }
                    else { visiblePreviewIDs.remove(preset.id) }
                }.contextMenu {
                    Button(L("Edit preset", zh: "编辑预设")) { editing = preset }
                    Button(L("Apply to selected photos", zh: "应用到选中照片")) { session.applyDevelopPreset(preset, toSelected: true) }
                        .disabled(session.selection == nil || session.batchExporting)
                    Button(L("Delete", zh: "删除"), role: .destructive) { removal = preset }
                }
            }
        }.padding(3)
    }

    private func filterButton(_ title: String, favorites: Bool) -> some View {
        Button { favoritesOnly = favorites } label: {
            HStack(spacing: 4) {
                if favorites { Image(systemName: "star") }
                Text(title)
            }
            .font(Theme.Font.caption)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .foregroundStyle(favoritesOnly == favorites ? Theme.text : Theme.secondaryText)
            .background(favoritesOnly == favorites ? Theme.secondaryText.opacity(0.08) : .clear,
                        in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(favoritesOnly == favorites ? .isSelected : [])
    }

    private func newPreset() {
        editing = DevelopPreset(name: "", source: session.sidecar, items: WorkflowPreferences.shared.value.presetItems)
    }

    private func persist(_ preset: DevelopPreset) {
        do { try session.storeDevelopPreset(preset); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func resetWorker() {
        worker.task?.cancel()
        worker = PresetPreviewWorker()
    }

    @MainActor private func updatePreviews() {
        guard let url = session.selection else { resetWorker(); return }
        let file = PresetPreviewCache.fileKey(url)
        if file != worker.file {
            worker.task?.cancel()
            worker = PresetPreviewWorker(file: file)
        }
        if previewPhoto != url {
            previews = [:]
            previewErrors = [:]
            previewPhoto = url
        }
        let requested = requestedPreviews
        let target = session.sidecar
        worker.pending = requested.compactMap { preset in
            let scope = preset.previewScopeID
            let key = PresetPreviewCache.key(for: preset, target: target, url: url)
            if let image = PresetPreviewCache.shared.image(for: key) {
                previews[scope] = image
                previewErrors[preset.id] = nil
                return nil
            }
            if previews[scope] == nil {
                previews[scope] = PresetPreviewCache.shared.image(for: PresetPreviewCache.previousKey(for: preset, url: url))
            }
            return .init(preset: preset, target: target, key: key)
        }
        guard worker.task == nil, !worker.pending.isEmpty else { return }
        worker.task = Task { [worker] in await generatePreviews(worker, url: url) }
    }

    // Scrolling replaces the pending list, leaving the current render alone.
    // Only publish it if the newest request still wants those exact pixels.
    @MainActor private func generatePreviews(_ worker: PresetPreviewWorker, url: URL) async {
        let device = session.renderer.device
        var client: EngineClient?
        while !Task.isCancelled, let job = worker.pending.first {
            let preset = job.preset
            var result = PresetPreviewCache.shared.image(for: job.key)
            var failure: String?
            do {
                if result == nil {
                    let cached = await PresetCardDisk.shared.load(job.key)
                    try Task.checkCancellation()
                    guard worker.pending.contains(where: { $0.key == job.key && $0.preset.id == preset.id }) else { continue }
                    if let cached { result = NSImage(cgImage: cached, size: .zero) }
                }
                if result == nil {
                    let engine = client ?? EngineClient(device: device)
                    client = engine
                    let input = preset.previewInput(for: job.target, perspectiveAllowed: !HalfFramePair.isPair(url),
                                                    rawAllowed: ImageDecoder.rawExtensions.contains(url.pathExtension.lowercased()))
                    if let card = try await worker.render(input, target: job.target, session: session, url: url, client: engine) {
                        try Task.checkCancellation()
                        result = NSImage(cgImage: card, size: .zero)
                        Task.detached(priority: .utility) { [key = job.key] in
                            await PresetCardDisk.shared.save(card, for: key)
                        }
                    }
                    if result == nil { failure = L("Preview unavailable", zh: "预览暂不可用") }
                }
            } catch { failure = String(describing: error) }
            guard !Task.isCancelled else { break }
            if let result { PresetPreviewCache.shared.store(result, for: job.key) }
            guard let index = worker.pending.firstIndex(where: { $0.key == job.key && $0.preset.id == preset.id }) else { continue }
            worker.pending.remove(at: index)
            previewErrors[preset.id] = failure
            if let result {
                PresetPreviewCache.shared.remember(job.key, for: PresetPreviewCache.previousKey(for: preset, url: url))
                previews[preset.previewScopeID] = result
            }
        }
        worker.decoded = nil
        worker.task = nil
        await client?.stop()
    }
}

@MainActor
private final class PresetPreviewWorker {
    struct Job {
        let preset: DevelopPreset
        let target: Sidecar
        let key: String
    }

    struct FrameKey: Equatable {
        let decode: DecodeSettings
        let cut: Geometry?
        let faces: Bool
        let second: DoubleExposureSettings?
        let secondFile: String?

        @MainActor init(_ settings: Sidecar) {
            decode = settings.renderDecode
            cut = settings.params.cutsFrame ? settings.geometry : nil
            faces = settings.params.needsFaceEvidence
            let overlay = settings.params.doubleExposure
            second = overlay.active ? overlay : nil
            secondFile = overlay.active ? PresetPreviewCache.fileKey(URL(fileURLWithPath: overlay.path)) : nil
        }
    }

    let file: String
    var pending: [Job] = []
    var task: Task<Void, Never>?
    var renderer: Renderer?
    var decoded: (DecodeSettings, DecodedImage)?
    private var frames: [(key: FrameKey, size: CGSize, shooting: ShootingData, frame: EngineFrame)] = []

    init(file: String = "") { self.file = file }

    func render(_ input: Sidecar, target: Sidecar, session: Session, url: URL,
                client: EngineClient) async throws -> CGImage? {
        let device = session.renderer.device
        let stock = session.catalog.stock(input.params.filmStock)
        let decode = input.renderDecode
        let size: CGSize
        let shooting: ShootingData
        if let cached = frames.first(where: { $0.key.decode == decode }) {
            (size, shooting) = (cached.size, cached.shooting)
        } else {
            let image = try await source(url, decode, session)
            (size, shooting) = (image.pixelSize, ShootingData(exif: image.sourceEXIF))
        }
        let applied = DevelopPreset.previewSettings(input, target: target, size: size, shooting: shooting, stock: stock)
        let key = FrameKey(applied)
        let frame: EngineFrame
        if let cached = frames.first(where: { $0.key == key }) {
            frame = cached.frame
        } else {
            let image = try await source(url, decode, session)
            let source = await session.presetLinearSource(for: url, decoded: image, settings: applied)
            try Task.checkCancellation()
            frame = try await Self.prepare(image, settings: applied, device: device, source: source)
            try Task.checkCancellation()
            // Keep only small linear inputs between scrolls, never a full RAW decode.
            if frames.count == 4 { frames.removeFirst() }
            frames.append((key, size, shooting, frame))
        }
        var delta = applied.params.fullDelta
        delta["preview_long_edge"] = .double(Double(DevelopPreset.previewLongEdge))
        delta["product_defaults"] = .bool(true)
        let opened = try await client.open(frame, paramsDelta: delta)
        let solveTarget = applied.params.simulateCapture ? "both" : "filter_pack"
        let _: SolveResponse = try await client.call(.solve, SolveRequest(sessionID: opened.sessionID, target: solveTarget))
        let rendered = try await client.render(.reprint, RenderRequest(sessionID: opened.sessionID))
        try Task.checkCancellation()
        if renderer == nil { renderer = Renderer(device: device) }
        guard let texture = rendered.texture, let renderer,
              let image = await DevelopPreset.previewImage(texture: texture, adjustments: applied.adjustments,
                  renderer: renderer, geometry: applied.params.cutsFrame ? .default : applied.geometry,
                  paperBorder: applied.paperBorder) else { return nil }
        return image
    }

    private func source(_ url: URL, _ settings: DecodeSettings, _ session: Session) async throws -> DecodedImage {
        if let decoded, decoded.0 == settings { return decoded.1 }
        decoded = nil
        if let resident = session.presetDecode(for: url, settings: settings) {
            decoded = (settings, resident)
            return resident
        }
        let image = try await ImageDecoder.prepare(priority: .utility) {
            try ImageDecoder.decode(url, settings: settings, checkpoint: Task.checkCancellation)
        }
        try Task.checkCancellation()
        decoded = (settings, image)
        return image
    }

    nonisolated static func prepare(_ decoded: DecodedImage, settings: Sidecar, device: MTLDevice, source: EngineFrame?) async throws -> EngineFrame {
        try await ImageDecoder.prepare(priority: .utility) {
            let cut = settings.params.cutsFrame ? settings.geometry : nil
            var image = Session.engineImage(decoded.linear, size: decoded.pixelSize, cut: cut)
            if settings.params.doubleExposure.active { image = try settings.params.doubleExposure.compose(image) }
            let factor = min(1, CGFloat(DevelopPreset.previewLongEdge) / max(image.extent.width, image.extent.height))
            image = image.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
            var faces: String?
            if settings.params.needsFaceEvidence {
                let display = Session.engineImage(decoded.faceDisplay, size: decoded.pixelSize, cut: cut)
                let faceKey = FrameFaceDetector.identity + ";" + CacheKey.encodedConfiguration(cut)
                faces = try decoded.lifetime.faceEvidence(display: display, key: faceKey,
                                                          frameExtent: image.extent)
            }
            if let source, let reduced = ImageDecoder.presetLinearImage(source, factor: factor),
               reduced.extent == image.extent,
               let frame = try? ImageDecoder.engineFrame(from: reduced, device: device, facesJSON: faces) {
                return frame
            }
            return try ImageDecoder.engineFrame(from: image, device: device, facesJSON: faces)
        }
    }
}

@MainActor
final class PresetPreviewCache {
    static let shared = PresetPreviewCache()
    static let cardSize = CGSize(width: PresetCardDisk.width, height: PresetCardDisk.height)
    private let images = NSCache<NSString, NSImage>()

    private let aliases = NSCache<NSString, NSString>()

    init() {
        aliases.countLimit = 256
        images.totalCostLimit = 128 * 1024 * 1024
    }

    func remember(_ key: String, for alias: String) {
        aliases.setObject(key as NSString, forKey: alias as NSString)
    }
    func image(for key: String) -> NSImage? {
        images.object(forKey: aliases.object(forKey: key as NSString) ?? key as NSString)
    }
    func store(_ image: NSImage, for key: String) {
        images.setObject(image, forKey: key as NSString, cost: Int(Self.cardSize.width * Self.cardSize.height) * 8)
    }

    static func requested(_ presets: [DevelopPreset], onScreen: Set<UUID>) -> [DevelopPreset] {
        let indices = presets.indices.filter { onScreen.contains(presets[$0].id) }
        guard let last = indices.last else { return Array(presets.prefix(4)) }
        let next = presets.indices.filter { $0 > last }.prefix(2)
        return (indices + next).map { presets[$0] }
    }

    static func key(for preset: DevelopPreset, target: Sidecar, url: URL) -> String {
        let applied = preset.previewInput(for: target, perspectiveAllowed: !HalfFramePair.isPair(url),
            rawAllowed: ImageDecoder.rawExtensions.contains(url.pathExtension.lowercased()))
        // Keep file state and render inputs; library names, stars and categories do not change pixels.
        var look = Sidecar()
        look.params = applied.params
        look.adjustments = applied.adjustments
        look.decode = applied.renderDecode
        look.geometry = applied.geometry
        look.heldCrop = target.heldCrop
        look.noFilm = applied.noFilm
        look.paperBorder = applied.paperBorder
        let second = applied.params.doubleExposure
        return fileKey(url) + (second.active ? fileKey(URL(fileURLWithPath: second.path)) : "")
            + CacheKey.encodedConfiguration(look)
            + String(target.params.filmEdge.effective) + target.params.filmEdge.format.rawValue
            + String(Session.recalculateEffectsAfterCrop)
    }

    static func previousKey(for preset: DevelopPreset, url: URL) -> String {
        "previous|" + fileKey(url) + preset.previewScopeID
    }

    static func fileKey(_ url: URL) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return url.path + "|" + String((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
            + "|" + String((attributes?[.size] as? Int) ?? 0) + "|"
    }
}

private struct PresetScopeBadges: View {
    let items: Set<PresetItem>

    var body: some View {
        let input = !items.isDisjoint(with: Set(ParametersTab.preDev.presetItems + ParametersTab.crop.presetItems)
            .subtracting(PresetSection.filmFormat.items).subtracting([.mode]))
        let effects = !items.isDisjoint(with: ParametersTab.effects.presetItems)
        if items.contains(.mode) || input || effects {
            badges(input: input, effects: effects)
        }
    }

    private func badges(input: Bool, effects: Bool) -> some View {
        HStack(spacing: 3) {
            if items.contains(.mode) {
                Image(systemName: "camera.fill").help(L("Includes capture mode", zh: "包含模拟拍摄开关"))
            }
            if input {
                Image(systemName: "plusminus.circle.fill").help(L("Includes input corrections", zh: "包含显影前调整"))
            }
            if effects {
                Image(systemName: "film").help(L("Includes effects", zh: "包含特殊效果"))
            }
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(.white)
        .padding(4)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
        .padding(5)
    }
}

struct AdjustmentScope: View {
    let title: String
    @Binding var selectedItems: Set<PresetItem>
    @State private var openTabs: Set<ParametersTab> = [.film]
    @State private var expanded: Set<PresetSection> = []

    private func setItems(_ items: [PresetItem], on: Bool) {
        var selected = selectedItems
        if on { selected.formUnion(items) } else { selected.subtract(items) }
        selectedItems = selected
    }

    private func selection(_ item: PresetItem) -> Binding<Bool> {
        Binding(get: { selectedItems.contains(item) }, set: { setItems([item], on: $0) })
    }

    private func itemToggle(_ item: PresetItem) -> some View {
        Toggle(item.title, isOn: selection(item))
            .toggleStyle(.checkbox)
            .accessibilityIdentifier("preset.item." + item.rawValue)
    }

    private func scopeCheck(_ count: Int, of total: Int) -> some View {
        Image(systemName: count == 0 ? "square" : (count == total ? "checkmark.square.fill" : "minus.square.fill"))
            .font(.system(size: 15))
            .foregroundStyle(count == 0 ? Theme.secondaryText : Theme.accent)
            .frame(width: 20, height: 26)
            .contentShape(Rectangle())
    }

    private func scopeHeader(_ title: String, id: String, options: [PresetItem],
                             open: Bool, primary: Bool, extra: PresetItem? = nil,
                             toggle: @escaping () -> Void) -> some View {
        let count = selectedItems.intersection(options).count
        return HStack(spacing: 9) {
            Button {
                let turnOn = count != options.count
                setItems(turnOn ? options : options + (extra.map { [$0] } ?? []), on: turnOn)
            } label: {
                scopeCheck(count, of: options.count)
            }
            .accessibilityLabel(title)
            .accessibilityValue("\(count) / \(options.count)")
            .accessibilityIdentifier("preset.group." + id)
            Button(action: toggle) {
                HStack {
                    Text(title).font(primary ? .headline : .body)
                    Spacer()
                    if let extra, selectedItems.contains(extra) {
                        Image(systemName: "link").foregroundStyle(Theme.accent)
                    }
                    Text("\(count) / \(options.count)").monospacedDigit().foregroundStyle(.secondary)
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.caption).frame(width: 13).foregroundStyle(.secondary)
                }.frame(height: primary ? 36 : 29).contentShape(Rectangle())
            }
            .accessibilityIdentifier("preset.expand." + id)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func scopeRow(_ section: PresetSection) -> some View {
        if section.items.count == 1, let item = section.items.first {
            let checked = selectedItems.contains(item)
            Button { setItems([item], on: !checked) } label: {
                HStack(spacing: 9) {
                    scopeCheck(checked ? 1 : 0, of: 1)
                    Text(section.title)
                }.frame(height: 29).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(checked ? L("On", zh: "已选") : L("Off", zh: "未选"))
            .accessibilityIdentifier("preset.item." + item.rawValue)
            if item == .second {
                Text(L("Select separately. The second photo must remain available.",
                       zh: "需单独勾选，套用时需能访问第二张照片原文件。"))
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 22)
            }
        } else {
            let open = expanded.contains(section)
            scopeHeader(section.title, id: section.rawValue, options: section.items, open: open, primary: false) {
                if open { expanded.remove(section) } else { expanded.insert(section) }
            }
            if open {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                                    GridItem(.flexible(), alignment: .leading)], spacing: 10) {
                    ForEach(section.items) { item in itemToggle(item) }
                }
                .font(.callout).padding(.leading, 29).padding(.vertical, 9)
            }
        }
    }

    private func tabRow(_ tab: ParametersTab) -> some View {
        let open = openTabs.contains(tab)
        let options = tab.presetItems.filter { $0 != .second }
        return VStack(alignment: .leading, spacing: 0) {
            scopeHeader(tab.title, id: "tab." + tab.rawValue, options: options, open: open, primary: true,
                        extra: tab == .effects ? .second : nil) {
                if open { openTabs.remove(tab) } else { openTabs.insert(tab) }
            }
            if open {
                VStack(alignment: .leading, spacing: 0) {
                    if tab == .postDev {
                        itemToggle(.gradeSwitch).font(.caption).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    ForEach(tab.presetSections) { section in scopeRow(section) }
                }
                .padding(.leading, 24).padding(.bottom, 8)
            }
            Divider()
        }
        .padding(.horizontal, 12)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button(L("All", zh: "全选")) { setItems(Array(PresetItem.full), on: true) }
                Button(L("Clear", zh: "清空")) { setItems(PresetItem.allCases, on: false) }
            }.controlSize(.small)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(ParametersTab.allCases.filter { !$0.presetSections.isEmpty }) { tab in tabRow(tab) }
                }
            }
            .frame(height: 365)
            .background(Theme.field.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
        }
    }

}

struct SelectionSyncBar: View {
    @Bindable var session: Session
    @State private var choosing = false
    @State private var draft: DevelopPreset?

    var body: some View {
        VStack(spacing: 9) {
            HStack(spacing: 6) {
                Text(L("Source", zh: "当前照片")).foregroundStyle(Theme.secondaryText)
                Text(session.selection?.lastPathComponent ?? "").lineLimit(1).truncationMode(.middle)
                    .help(session.selection?.lastPathComponent ?? "")
                Spacer(minLength: 0)
                Button { session.endMultiSelection() } label: {
                    Image(systemName: "xmark").frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(L("Keep only the current photo selected", zh: "取消多选，只保留当前照片"))
                .accessibilityIdentifier("sync.endSelection")
            }
            .font(Theme.Font.caption)
            HStack(spacing: 8) {
                Button {
                    session.reloadDevelopPresets()
                    draft = DevelopPreset(name: "", source: session.sidecar, items: WorkflowPreferences.shared.value.presetItems)
                } label: {
                    Text(L("Save new preset", zh: "保存新预设"))
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .background(Color(hex: 0x424242), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityIdentifier("sync.savePreset")
                HStack(spacing: 0) {
                    let count = session.syncTargets.count
                    Button { session.syncSettings() } label: {
                        Text(L("Sync to \(count)", zh: "同步到 \(count) 张"))
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .disabled(!session.canSyncSettings)
                    .help(session.syncItems.isEmpty
                          ? L("Choose adjustments first", zh: "请先选择同步项")
                          : L("Sync to the other selected photos. No batch undo.",
                              zh: "同步到其余选中照片。无法整批撤销。"))
                    .accessibilityIdentifier("sync.apply")
                    Rectangle().fill(Theme.ground).frame(width: 1, height: 32)
                    Button { choosing.toggle() } label: {
                        Image(systemName: "gearshape").frame(width: 30, height: 32).contentShape(Rectangle())
                    }
                    .help(L("Choose adjustments to sync", zh: "选择同步范围"))
                    .accessibilityIdentifier("sync.scope")
                    .popover(isPresented: $choosing, arrowEdge: .leading) {
                        AdjustmentScope(title: L("Sync scope", zh: "同步范围"), selectedItems: $session.syncItems)
                            .frame(width: 420).padding(16)
                    }
                }
                .background(Color(hex: 0x424242), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .font(Theme.Font.label)
            .lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, Theme.Metric.rowInset).padding(.vertical, 12)
        .disabled(session.batchExporting)
        .sheet(item: $draft) { preset in
            PresetEditor(preset: preset,
                         categories: Array(Set(session.developPresets.compactMap(\.category).filter { !$0.isEmpty })).sorted(),
                         existing: false, save: { try session.storeDevelopPreset($0) })
        }
    }
}

private struct PresetEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var preset: DevelopPreset
    let categories: [String]
    let existing: Bool
    let save: (DevelopPreset) throws -> Void
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing ? L("Edit Preset", zh: "编辑预设") : L("Save Preset", zh: "保存预设")).font(.headline)
            TextField(L("Name", zh: "名称"), text: $preset.name)
            TextField(L("Category · enter a new name", zh: "分类 · 可输入新分类"), text: Binding(get: { preset.category ?? "" }, set: { preset.category = $0.trimmingCharacters(in: .whitespacesAndNewlines) }))
            if !categories.isEmpty {
                Menu(L("Existing categories", zh: "选择已有分类")) {
                    ForEach(categories, id: \.self) { category in Button(category) { preset.category = category } }
                }
            }
            AdjustmentScope(title: L("Save scope", zh: "保存范围"), selectedItems: Binding(
                get: { preset.selectedItems }, set: { preset.items = $0 }))
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            HStack {
                Button(L("Cancel", zh: "取消")) { dismiss() }
                Spacer()
                if existing { Button(L("Save as New", zh: "另存为")) { commit(copy: true) } }
                Button(existing ? L("Update Preset", zh: "更新原预设") : L("Save", zh: "保存")) { commit(copy: false) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || preset.selectedItems.isEmpty)
            }
        }.padding(22).frame(width: 480)
    }

    private func commit(copy: Bool) {
        var next = preset
        if copy { next.id = UUID(); next.name += L(" Copy", zh: " 副本") }
        do { try save(next); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}


extension DevelopPreset {
    var previewScopeID: String {
        id.uuidString + "|" + selectedItems.map(\.rawValue).sorted().joined(separator: ",")
    }

    // Thumbnail previews isolate the saved look. Applying the preset to
    // the canvas still merges only the selected fields into the live edit.
    func previewInput(for target: Sidecar, perspectiveAllowed: Bool = true, rawAllowed: Bool? = nil) -> Sidecar {
        var base = Sidecar.newPhoto
        base.geometry = target.geometry
        base.heldCrop = target.heldCrop
        base.decode.rawInterpretation = target.decode.rawInterpretation
        base.params.grainActive = false
        base.params.halationActive = false
        base.params.glareActive = false
        base.params.filmEdge.cameraSeed = target.params.filmEdge.cameraSeed
        base.params.filmEdge.frameSeed = target.params.filmEdge.frameSeed
        base.params.filmEdge.gateSeed = target.params.filmEdge.gateSeed
        base.params.filmEdge.frameNumber = target.params.filmEdge.frameNumber
        return applied(to: base, perspectiveAllowed: perspectiveAllowed, rawAllowed: rawAllowed)
    }

    @MainActor static func previewSettings(_ applied: Sidecar, target: Sidecar, size: CGSize,
                                            shooting: ShootingData, stock: Stock?) -> Sidecar {
        var result = applied
        if applied.params.filmEdge.effective && (!target.params.filmEdge.effective || target.params.filmEdge.format != applied.params.filmEdge.format) {
            result.geometry = Session.gateFramed(applied.geometry, format: applied.params.filmEdge, imageSize: size)
        } else if !applied.params.filmEdge.effective && target.params.filmEdge.effective {
            result.geometry = target.heldCrop ?? Session.unheld(target.geometry)
        }
        var params = Session.resolvedFilmEdge(result.params, geometry: result.geometry, shooting: shooting, stock: stock)
        let physical = Session.recalculateEffectsAfterCrop
            ? CGSize(width: size.width * result.geometry.crop.width, height: size.height * result.geometry.crop.height) : size
        let aspect = max(physical.width, physical.height) / max(1, min(physical.width, physical.height))
        let scale = max(size.width, size.height) / max(1, max(physical.width, physical.height))
        params.filmFormatMM = Session.filmFormatMM(side: FilmSide(rawValue: params.filmSide) ?? .short,
            sideLengthMM: params.sideLengthMM, aspect: aspect, cropScale: scale)
        params.dateBack.camera = params.filmEdge.effective ? params.filmEdge.format
            : Session.dateBackCamera(longMM: params.filmFormatMM, shortMM: params.filmFormatMM / aspect)
        let cut = result.geometry.outputSize(for: size)
        params.dateBack.frameScale = max(cut.width, cut.height) / max(1, max(size.width, size.height))
        result.params = params
        return result
    }

    @MainActor static func previewImage(texture: MTLTexture, adjustments: Adjustments, renderer: Renderer, geometry: Geometry = .default, paperBorder: PaperBorder? = nil) async -> CGImage? {
        let size = PresetPreviewCache.cardSize
        renderer.setLive(texture, logical: CGSize(width: texture.width, height: texture.height))
        renderer.geometry = geometry
        renderer.paperBorder = paperBorder
        renderer.layer2 = adjustments.uniforms
        renderer.hsl = adjustments.colorUniforms
        renderer.setCurves(adjustments.curves)
        renderer.viewport.backingScale = 1
        let source = CGSize(width: texture.width, height: texture.height)
        renderer.viewport.resize(viewport: size, image: renderer.logicalSize(forSource: source))
        renderer.viewport.fit()
        return await renderer.renderPresetCard(size: size)
    }
}
