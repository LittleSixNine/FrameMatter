// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

// Export settings are local to this window until explicitly saved.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ExportPage: View {
    @Bindable var session: Session
    /// Which mode to open in. Only the snapshot harness passes anything but
    /// the default: `--export-grid` is how the Grid half of the mode
    /// transition gets looked at, and a transition only ever exercised in one
    /// direction is the one that is broken.
    var startIn: Mode = .viewer
    @State private var store = ExportRecipeStore()

    /// Which of the two modes the centre is in (`notes.md`: "There are two
    /// modes").
    @State private var mode: Mode = .viewer
    @AppStorage(Session.uiKey + "exportSettingsCollapsed") private var settingsCollapsed = false
    @State private var railWidth = PanelWidthStore(name: "export.left", range: M.leftRange)
    @State private var stripHidden = false
    @State private var original: URL?
    @State private var initial = Set<URL>()
    @State private var excluded = Set<URL>()
    @State private var scope = 0
    @State private var drafts: [UUID: ExportRecipe] = [:]
    @State private var options = WorkflowPreferences.shared.value.output
    @State private var saveAs = false
    @State private var deleting = false
    @State private var editingPreview = false
    @State private var compression = false
    @State private var fit = true
    @State private var recent = UserDefaults.standard.stringArray(forKey: "export.recentDirectories") ?? []
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dismiss) private var dismiss
    /// How many columns the Grid draws its thumbnails in — the value the bar's
    /// detented slider sets. Persisted like every other view setting, so the
    /// grid someone arranged is the grid they come back to.
    @AppStorage(Session.uiKey + "exportGridColumns") private var gridColumns = 5

    @State private var zoom: CGFloat = 1
    @State private var paneSize: CGSize = .zero
    @State private var proof: SoftProof?
    @State private var proving = false
    /// **The picture that came out of the file**, after an export has actually
    /// written one. The user's answer to what the pane shows once there is a
    /// file to show: "the render before, the file's own embedded preview
    /// after" — which is a stronger claim than the proof makes, because it is
    /// not "this is what it will look like" but "this is what it does look
    /// like".
    ///
    /// Cleared whenever a new proof is rendered, so any edit puts the render
    /// back: it describes one file that exists, and the next keystroke is
    /// about to make a different one.
    @State private var filePreview: CGImage?

    @State private var running = false
    @State private var progressPresented = false
    @State private var exportStatus = ExportRunStatus()
    /// The batch in flight, kept so Stop can cancel it.
    @State private var runTask: Task<Void, Never>?
    @State private var note: ResultNote?
    /// The rename dialog's draft, non-nil while it is up. A recipe is a named
    /// thing — the list is a list of names — and the old sheet's Name field
    /// went with the sheet: without this, every recipe anyone creates is called
    /// "Untitled" for good, which the drawing would not have caught because it
    /// draws the list, not the making of one.
    @State private var renameDraft: String?

    /// The drawing's own numbers, so the body reads the way the drawing does.
    private typealias M = Theme.Metric.Export
    private typealias F = Theme.Font.Export

    private static let sectionMetrics = SectionMetrics(
        headerHeight: M.headerHeight, headerToWell: M.headerToWell,
        wellToHeader: M.wellToHeader, titleFont: F.sectionTitle, exportStyle: true)

    /// Every label in the page's label column, so the column can be measured
    /// off them (`Theme.Metric.Export.labelWidth(fitting:)`). A label added to
    /// a row goes here too; `LayoutTests` checks the column holds them all.
    @MainActor static var columnLabels: [String] { [L("Folder", zh: "文件夹"), L("Subfolder", zh: "子文件夹"), L("Existing File", zh: "已有文件"), L("Format", zh: "文件格式"), L("File name", zh: "文件名"),
                               L("Color Space", zh: "色彩空间"), L("Quality", zh: "图像质量"), L("Size", zh: "输出尺寸"), L("Open With", zh: "打开方式"), L("Preview", zh: "预览")] }

    /// The label column: wide enough for the widest label at the scale in use.
    @MainActor static var labelColumn: CGFloat { M.labelWidth(fitting: columnLabels) }

    private static var sliderMetrics: SliderMetrics { SliderMetrics(
        labelWidth: labelColumn, valueWidth: 54, rowHeight: M.rowHeight,
        trackHeight: M.trackHeight, labelFont: F.label, valueFont: F.value, exportStyle: true) }

    enum Mode: String, CaseIterable, Identifiable {
        case grid, viewer
        var id: String { rawValue }
        /// `notes.md` names both glyphs.
        var glyph: String { self == .grid ? "square.grid.2x2" : "rectangle.grid.3x1" }
        @MainActor var help: String { self == .grid ? L("Grid", zh: "网格") : L("Viewer", zh: "查看器") }
    }

    private struct ResultNote: Identifiable {
        let id = UUID()
        var text: String
        var warning: Bool
    }

    private var recipe: Binding<ExportRecipe> {
        Binding(get: {
            guard let saved = store.selected else { return ExportRecipe() }
            return drafts[saved.id] ?? saved
        }, set: { drafts[$0.id] = $0 })
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                topBar
                if mode == .grid { gridCard } else {
                    centre
                    if worklist.count > 1 && !stripHidden {
                        Hairline()
                        stripPanel.frame(height: 186)
                    }
                }
            }
            .overlay(alignment: .trailing) {
                HoverEdgeTab(edge: .trailing, collapsed: $settingsCollapsed, stroked: mode == .grid)
            }
            if !settingsCollapsed {
                settingsPanel.frame(width: railWidth.width)
                    .overlay(alignment: .leading) {
                        PanelResizeHandle(side: .leadingEdge, range: M.leftRange, width: $railWidth.width)
                    }
            }
        }
        .disabled(inspecting)
        .onDisappear {
            if inspecting { runTask?.cancel() }
            if !running, let original, session.picked == initial, session.frames.contains(where: { $0.id == original }),
               session.selection != original { session.select(original) }
        }
        .onAppear {
            original = session.selection
            initial = session.picked
            scope = initial.count > 1 ? 1 : 0
            mode = startIn
            let last = UserDefaults.standard.string(forKey: "export.lastRecipe").flatMap(UUID.init(uuidString:))
            if let id = WorkflowPreferences.shared.value.output.recipe ?? last,
               store.recipes.contains(where: { $0.id == id }) { store.selectedID = id }
        }
        .onChange(of: session.picked) { _, picks in
            guard !running, !inspecting else { return }
            original = session.selection
            initial = picks
            scope = picks.count > 1 ? 1 : 0
            excluded.removeAll()
        }
        .onChange(of: session.sidecar) {
            if !running { revision &+= 1 }
        }
        .onChange(of: recipe.wrappedValue.format) { editingPreview = false; filePreview = nil }
        .onChange(of: session.selection) { _, next in
            if original == nil, let next { original = next; initial = session.picked }
            if !running { fit = true }
        }
        .overlay {
            if inspecting {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(L("Checking export…", zh: "正在检查导出条件…"))
                    Button(L("Cancel", zh: "取消")) { runTask?.cancel(); inspecting = false }
                }.padding().background(.regularMaterial, in: Capsule())
            }
        }
        .allowsHitTesting(!running)
        .sheet(isPresented: $progressPresented) {
            ExportProgressSheet(status: exportStatus, stop: { runTask?.cancel() }, done: { progressPresented = false },
                                failures: pending.failed.count, remaining: pending.unprocessed.count,
                                retry: { perform(pending.failed) }, resume: { perform(pending.unprocessed) })
        }
        .task(id: proofKey) { await makeProof() }
        .task(id: recipe.wrappedValue.format) { OpenWithCatalog.refresh(for: recipe.wrappedValue.format) }
    }

    // MARK: - the worklist

    /// The picked set, in the strip's order, is the page's content.
    private var worklist: [Frame] {
        let ids = original == nil ? session.picked : initial
        return session.filmstripSort.applied(to: session.frames.filter {
            if original == nil { return ids.contains($0.id) }
            return scope == 2 || (scope == 1 ? ids.contains($0.id) : $0.id == original)
        })
    }

    private var batch: [URL] { worklist.map(\.id).filter { !excluded.contains($0) } }

    private func tap(_ frame: Frame) {
        if session.selection != frame.id { session.select(frame.id) }
    }

    private func check(_ frame: Frame) -> some View {
        let off = excluded.contains(frame.id)
        return Button {
            if off { excluded.remove(frame.id) } else { excluded.insert(frame.id) }
        } label: {
            ExportMark(checked: !off, thumbnail: true)
                .frame(width: 38, height: 38).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel((off ? L("Include ", zh: "加入导出 ") : L("Exclude ", zh: "取消导出 ")) + frame.name)
    }

    // MARK: - the proof

    /// What the proof depends on: which frame, which destination space, and
    /// whether the format has a colour at all. Everything else a recipe
    /// carries — the name, the folder, the existing-file policy — changes no
    /// pixel, and keying on the whole recipe would re-render the proof on
    /// every keystroke in the Name field.
    ///
    /// **The window's size is not in here and must not be.** The render is the
    /// file's own full-size pixels regardless of how much of it is on screen;
    /// the pane contributes only the display downsample chosen when that
    /// render starts. A resize that started a 24-megapixel render would be the
    /// worst kind of waste, and there used to be a budget in this key that did
    /// exactly that.
    private struct ProofKey: Hashable {
        var frame: URL?
        var stamp: Int
        var space: ExportColorSpace
        var takesColour: Bool
        /// The recipe's own output size, because it is a size the *file* will
        /// have — the proof is the file's pixels now, so anything that changes
        /// how many there are changes the proof. (It is a size, unlike the
        /// next field, and it comes from the recipe rather than the window.)
        var paperBorder: PaperBorder?
        var outputSize: OutputSize
        var sharpening: Double
        /// Whether the centre has a pane to draw in — **not a render input but
        /// a cost input**, and the one thing here that does not change the
        /// file-sized render. In Grid mode there is no pane at all, and the
        /// render is seconds of engine time. It is a `Bool` and not `paneSize`
        /// for the reason above: a resize must not re-key this, and a resize
        /// cannot change whether a pane exists.
        var hasPane: Bool
        var pixels: Bool
        var compare: Bool
        var quality: Double?
    }

    private var proofKey: ProofKey {
        ProofKey(frame: session.selection, stamp: revision,
                 space: recipe.wrappedValue.colorSpace,
                 takesColour: recipe.wrappedValue.format.takesColorSpace,
                 paperBorder: session.paperBorder,
                 outputSize: recipe.wrappedValue.outputSize,
                 sharpening: recipe.wrappedValue.sharpening,
                 hasPane: paneSize.width > 1 && mode == .viewer && !running,
                 pixels: !fit, compare: editingPreview,
                 quality: compression && recipe.wrappedValue.format == .jpeg ? recipe.wrappedValue.quality : nil)
    }

    /// **The render is still full size; only what the page holds and draws
    /// shrank.** `softProofForDisplay` runs `Exporter.filePixels` at the
    /// file's own size, keeps the full-frame statistics, then downsamples the
    /// converted texture once to roughly twice the pane's longest side. The
    /// page holds only that display image and the file's real pixel size.
    ///
    /// This does **not** reverse "the proof is the file": it is still the same
    /// `Exporter.filePixels` tail, with the display downsample after the
    /// transform. Do not re-add the old `maxPixels` or canvas-tier clamps;
    /// those bounded the render, while this bounds only the page's copy.

    /// Renders the proof, keeping whatever is already on screen until the new
    /// one is ready.
    ///
    /// **Coalescing is `.task(id:)`'s**, not a queue: when the key changes
    /// SwiftUI cancels this task and starts another, so the last edit wins and
    /// the ones before it are abandoned rather than run in turn. A full-size
    /// proof is expensive enough that the difference matters — a queue would
    /// render every keystroke and show the first one last.
    private func makeProof() async {
        guard !worklist.isEmpty, session.selection != nil else { proof = nil; return }
        // Nothing to show it in. In Grid mode there is no pane at all, and the
        // proof is wanted the moment the Viewer brings one back.
        guard proofKey.hasPane else { return }
        let key = proofKey
        if filePreview != nil, fit, previewKey == key { proving = false; return }
        if renderedFrame != key.frame { proof = nil; filePreview = nil; compressed = nil }
        var cached = previewKey
        cached?.quality = key.quality
        proving = true
        if key.quality != nil { try? await Task.sleep(for: .milliseconds(180)) }
        guard !Task.isCancelled else { return }
        defer { if !Task.isCancelled { proving = false } }
        // The develop, if the frame has not been through one, is `softProof`'s
        // — it is the same request for the page and for the export, so it is
        // asked for on the side both of them share rather than here.
        //
        // Cancellation is the task's too: a superseded call returns nil rather
        // than a stale picture, so a keystroke that changes the key does not
        // have to be waited on and cannot land the old proof. A superseded
        // render's result is dropped rather than shown — the pane is already
        // showing the previous proof, which is a truer thing to look at than a
        // picture of a recipe the person has moved on from.
        let r = editingPreview ? ExportRecipe() : recipe.wrappedValue
        let made: SoftProof?
        if cached == key, let proof {
            made = proof
        } else if !fit {
            made = await session.softProof(recipe: r)
        } else {
            made = await session.softProofForDisplay(recipe: r, paneSize: paneSize)
        }
        guard !Task.isCancelled, key == proofKey else { return }
        filePreview = nil
        compressed = nil
        if !editingPreview, let quality = key.quality, let image = made?.displayImage {
            let result = await Task.detached(priority: .userInitiated) { Self.jpegPreview(image, quality: quality) }.value
            guard !Task.isCancelled, key == proofKey else { return }
            compressed = result
        }
        guard !Task.isCancelled, key == proofKey else { return }
        previewKey = key
        renderedFrame = key.frame
        proof = made
    }

    /// The file's second page, or nil when it has one image and no more.
    ///
    /// **By index, not by thumbnail.** `CGImageSourceCreateThumbnailAtIndex`
    /// does not find an embedded preview — measured by the writer's half of
    /// this seam — and silently returns a downscale of the full picture at the
    /// same cost, so a thumbnail call looks like it worked and shows the wrong
    /// thing.
    ///
    /// A JPEG or a PNG has one image and returns nil here, which is the whole
    /// of the "only where there is something to swap to" rule: the caller
    /// keeps the render it already had.
    /// `internal`, not private, so a test can reach it: the index is the whole
    /// of the behaviour and the obvious alternative is silently wrong.
    static func embeddedPreview(of url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(src) > 1 else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 1, nil)
    }

    // MARK: - the top bar

    /// The page's own bar: the mode toggle, the zoom cluster and the count. It
    /// is the window's first row and spans it, like the editor's, so the three
    /// window buttons land on its centreline (`Windows/TrafficLights.swift`).
    ///
    private var topBar: some View {
        ViewThatFits(in: .horizontal) {
            toolbar(compact: false)
            toolbar(compact: true)
        }.frame(maxWidth: .infinity).frame(height: M.topBarHeight).background(Color(hex: 0x262627))
    }

    private func toolbar(compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 14) {
            Button { dismiss() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.system(size: 13 * InterfaceScaleStore.shared.scale.factor))
                    if !compact {
                        let title = L("Edit", zh: "返回编辑")
                        Text(title).frame(minWidth: Theme.textWidth(title, size: 13, weight: .regular))
                    }
                }.fixedSize()
            }.buttonStyle(.plain).help(L("Edit", zh: "返回编辑"))
            Divider().frame(height: 20)
            Menu {
                Button(L("Current", zh: "当前照片")) { scope = 0 }
                Button(L("Selected (\(initial.count))", zh: "选中的 \(initial.count) 张")) { scope = 1 }
                    .disabled(initial.isEmpty)
                Button(L("All (\(session.frames.count))", zh: "全部 \(session.frames.count) 张")) { scope = 2 }
                Divider()
                Button(L("Include all in range", zh: "全选当前范围")) { excluded.removeAll() }
            } label: {
                ExportFieldLabel(title: [L("Current", zh: "当前照片"), L("Selection", zh: "选中照片"), L("All", zh: "全部照片")][scope] + "    \(batch.count) / \(worklist.count)", toolbar: true)
            }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
            .onChange(of: scope) {
                excluded.removeAll()
                if let first = worklist.first, !worklist.contains(where: { $0.id == session.selection }) { tap(first) }
            }
            WindowDragHandle().frame(minWidth: 2, maxWidth: .infinity)
            if mode == .viewer && recipe.wrappedValue.format != .di {
                let label = editingPreview ? L("Output", zh: "查看输出模拟") : L("Edit view", zh: "查看编辑效果")
                Button { editingPreview.toggle() } label: {
                    if compact { Image(systemName: "rectangle.lefthalf.inset.filled") }
                    else { Text(label).frame(minWidth: Theme.textWidth(label, size: 12, weight: .medium)) }
                }.buttonStyle(ExportButtonStyle()).fixedSize().help(label)
                    .keyboardShortcut("p", modifiers: [.command, .shift])
            }
            windowCluster
            HStack(spacing: 0) { modeButton(.viewer); modeButton(.grid) }
                .padding(2).background(Color(hex: 0x19191A), in: RoundedRectangle(cornerRadius: 8))
            if worklist.count > 1 && mode == .viewer && stripHidden {
                Button { stripHidden = false } label: { Image(systemName: "rectangle.bottomthird.inset.filled") }
                    .buttonStyle(.plain).help(L("Show strip", zh: "显示照片列表"))
            }
        }
        .font(F.label).padding(.leading, 86).padding(.trailing, 16)
    }

    @ViewBuilder private var windowCluster: some View {
        if mode == .viewer {
            // One `HStack`, not three loose controls: a transition belongs to
            // a view, and three siblings each fading on their own is a
            // cross-fade with holes in it — the buttons would pop while the
            // pill dissolved. One container is one transition, in both
            // directions.
            HStack(spacing: 0) {
                zoomButton("minus.magnifyingglass", L("Zoom out", zh: "缩小"), 1 / 1.5)
                zoomPill.padding(.horizontal, 6)
                zoomButton("plus.magnifyingglass", L("Zoom in", zh: "放大"), 1.5)
            }
            .frame(width: 165)
            .transition(.opacity)
        } else {
            DetentSlider(value: $gridColumns, range: M.gridColumns,
                         width: M.zoomClusterWidth,
                         help: L("Thumbnail size — \(gridColumns) columns", zh: "缩略图大小——\(gridColumns) 列"))
                .transition(.opacity)
        }
    }

    /// Both glyphs are named in `notes.md`, and the viewer's is drawn turned a
    /// quarter turn. Selection is this page's accent rather than a plate — the
    /// rule the editor's tool row follows for the same reason, and the one
    /// `notes.md` restates for the naming chips.
    private func modeButton(_ m: Mode) -> some View {
        let on = mode == m
        return Button { mode = m } label: {
            Image(systemName: m.glyph)
                .font(.system(size: M.modeGlyph, weight: .regular))
                .rotationEffect(.degrees(m == .viewer ? 90 : 0))
                .foregroundStyle(on ? Color.white : Color(hex: 0xB4B4B5))
                .frame(width: 34, height: 28)
                .background(on ? Color(hex: 0x49494B) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(m.help).help(m.help)
    }

    private func zoomButton(_ glyph: String, _ help: String, _ factor: CGFloat) -> some View {
        Button { zoom = (actualZoom * factor).clamped(to: 0.01...8); fit = false } label: {
            Image(systemName: glyph)
                .font(.system(size: M.modeGlyph, weight: .regular))
                .foregroundStyle(Theme.text.opacity(0.5))
                .frame(width: 24, height: M.topBarHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(mode != .viewer)
        .opacity(mode == .viewer ? 1 : 0.4)
        .help(help)
    }

    /// A plain well-coloured capsule with no outline: the drawing strokes
    /// neither this pill nor the count beside it.
    private var zoomPill: some View {
        Menu {
            Button(L("Fit", zh: "适合窗口")) { fit = true }
            Divider()
            ForEach([0.5, 1.0, 2.0, 4.0], id: \.self) { f in
                Button(f == 1 ? L("Actual pixels 100%", zh: "实际像素 100%") : "\(Int(f * 100)) %") { zoom = CGFloat(f); fit = false }
            }
        } label: {
            ExportFieldLabel(title: fit ? L("Fit", zh: "适合窗口") : "\(Int((zoom * 100).rounded())) %", toolbar: true)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .disabled(mode != .viewer)
        .opacity(mode == .viewer ? 1 : 0.4)
    }

    private var settingsPanel: some View {
        VStack(spacing: 0) {
            ScrollView {
                // A hairline **between** sections, never after the last —
                // the same rule the editor's rail follows, and for the same
                // reason: a rule with nothing under it is a border, and this
                // rail has no bottom to border. The sections used to sit
                // flush against each other inside a card, which is what made
                // five headers read as one undifferentiated column.
                VStack(spacing: 0) {
                    let sections: [(String, AnyView)] =
                        [("formula", AnyView(formulaSection)),
                         ("location", AnyView(locationSection)),
                         ("format", AnyView(formatSection)),
                         ("naming", AnyView(namingSection)),
                         ("metadata", AnyView(metadataSection)),
                         ("advanced", AnyView(advancedSection))]
                    ForEach(Array(sections.enumerated()), id: \.element.0) { index, entry in
                        if index > 0 { Hairline().padding(.horizontal, M.wellInset) }
                        entry.1
                    }
                }
            }
            .scrollIndicators(.hidden)
            footer
        }
        .toggleStyle(ExportToggleStyle())
        .background(Color(hex: 0x2B2B2C))
        .overlay(alignment: .leading) { Color.black.opacity(0.45).frame(width: 1) }
        // The system's own alert with a text field in it — the same rule the
        // section menus follow, applied to the one thing on this page that
        // needs typing.
        .alert(saveAs ? L("Save as", zh: "另存为新配方") : L("Rename", zh: "重命名配方"), isPresented: Binding(
            get: { renameDraft != nil }, set: { if !$0 { renameDraft = nil } })) {
            TextField(L("Name", zh: "名称"), text: Binding(get: { renameDraft ?? "" }, set: { renameDraft = $0 }))
            Button(L("Cancel", zh: "取消"), role: .cancel) { renameDraft = nil }
            Button(L("Save", zh: "保存")) {
                let name = (renameDraft ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, var saved = store.selected else { return }
                if saveAs {
                    store.duplicate(recipe.wrappedValue, name: name)
                } else {
                    saved.name = name
                    store.selected = saved
                    drafts[saved.id]?.name = name
                }
                renameDraft = nil
            }
        }
        .confirmationDialog(L("Delete recipe?", zh: "删除当前配方？"), isPresented: $deleting) {
            Button(L("Delete", zh: "删除"), role: .destructive) {
                if let r = store.selected { drafts.removeValue(forKey: r.id); store.remove(r) }
            }
        }
    }

    private var formulaSection: some View {
        let r = recipe.wrappedValue
        let changed = store.selected != r
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("Export recipe", zh: "导出配方")).font(F.sectionTitle)
                if changed { Text(L("Modified", zh: "已修改")).font(F.chip).foregroundStyle(Theme.exportAccent) }
                Spacer()
                Menu {
                    Button(L("New", zh: "新建配方")) { store.add() }
                    Button(L("Duplicate", zh: "复制")) { store.duplicate(r) }
                    Button(L("Rename", zh: "重命名")) { saveAs = false; renameDraft = r.name }
                    Button(L("Delete", zh: "删除"), role: .destructive) { deleting = true }.disabled(store.recipes.count < 2)
                    Button(L("Show in Finder", zh: "在访达中显示配方文件")) { NSWorkspace.shared.activateFileViewerSelecting([store.url]) }
                } label: { Image(systemName: "ellipsis").frame(width: 22, height: 24) }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
                    .accessibilityLabel(L("Recipe actions", zh: "配方操作"))
            }
            Menu {
                ForEach(store.recipes) { item in
                    Button(item.name) { store.selectedID = item.id }
                }
                Divider()
                Section(L("Start from a template", zh: "本次套用输出模板")) {
                    let labels = ["高清照片", "高质量存档", "无损图片", "数字中间片", "日常分享", "社交媒体"]
                    ForEach(Array(ExportRecipe.defaults.enumerated()), id: \.offset) { i, item in
                        Button(chinese ? labels[i] + " · " + item.name : item.name) {
                            var next = item
                            next.id = r.id
                            next.name = r.name
                            next.folder = r.folder
                            next.subfolder = r.subfolder
                            next.existing = r.existing
                            next.naming = r.naming
                            recipe.wrappedValue = next
                        }
                    }
                }
            } label: { ExportFieldLabel(title: r.name) }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).help(r.name)
            HStack(spacing: 7) {
                Button(L("Reset", zh: "恢复配方")) { drafts.removeValue(forKey: r.id) }.disabled(!changed)
                Button(L("Update", zh: "更新配方")) { store.selected = r }.disabled(!changed || !r.validSubfolder)
                Button(L("Save as…", zh: "另存为…")) { saveAs = true; renameDraft = r.name + L(" copy", zh: " 副本") }
                    .disabled(!r.validSubfolder)
            }.buttonStyle(ExportButtonStyle())
        }.font(F.label).padding(.horizontal, M.wellInset).padding(.vertical, 17)
    }

    private var locationSection: some View {
        PanelSection(L("Save to", zh: "保存位置"), key: "exportLocation", menu: sectionMenu {
            Button(L("Choose Folder…", zh: "选择文件夹…")) { chooseFolder() }
            Button(L("Use the Frame's Own Folder", zh: "使用原图所在文件夹")) { recipe.wrappedValue.folder = .besideOriginal }
            Divider()
            Button(L("Clear Subfolder", zh: "清除子文件夹")) { recipe.wrappedValue.subfolder = "" }
            Button(L("Reveal in Finder", zh: "在访达中显示")) { reveal(destinationFolders.first) }
                .disabled(destinationFolders.isEmpty)
        }, metrics: Self.sectionMetrics, foldedNote: options.location == 3 ? L("Ask", zh: "每次询问") : folderLabel(recipe.wrappedValue.folder)) {
            Well(padding: M.wellPadding, vertical: M.wellVertical, inset: M.wellInset, fill: false) {
                VStack(alignment: .leading, spacing: M.rowSpacing) {
                    if options.location != 3 {
                        HStack(spacing: 0) {
                            Text(L("Folder", zh: "文件夹")).font(F.label).foregroundStyle(Theme.Ink.secondary)
                                .fixedSize().frame(minWidth: ExportPage.labelColumn, alignment: .leading)
                            PillField(title: folderLabel(recipe.wrappedValue.folder),
                                      help: folderHelp) {
                                Button(L("Beside the original", zh: "原图旁")) {
                                    recipe.wrappedValue.folder = .besideOriginal
                                }
                                ForEach(recent, id: \.self) { path in
                                    Button((path as NSString).abbreviatingWithTildeInPath) {
                                        recipe.wrappedValue.folder = .fixed(path: path)
                                        options.location = 2
                                    }
                                }
                                if case .fixed(let p) = recipe.wrappedValue.folder {
                                    Button((p as NSString).abbreviatingWithTildeInPath) {}
                                        .disabled(true)
                                }
                                Divider()
                                Button(L("Choose Folder…", zh: "选择文件夹…")) { chooseFolder() }
                            }
                        }
                        .frame(height: M.rowHeight)
                        row(L("Subfolder", zh: "子文件夹")) {
                            TextField(L("None", zh: "无"), text: recipe.subfolder)
                                .textFieldStyle(.plain)
                                .font(F.label).foregroundStyle(Theme.text)
                                .padding(.horizontal, 8)
                                .frame(height: M.rowHeight)
                                .background(Theme.exportField, in: RoundedRectangle(cornerRadius: 7))

                        }
                        if !recipe.wrappedValue.validSubfolder {
                            Text(Exporter.outputMessage(Exporter.ExportError.invalidSubfolder))
                                .font(F.label).foregroundStyle(Theme.exportAccent)
                        }
                    }
                    if !options.askConflict {
                        exportPicker(L("Existing File", zh: "已有文件"), options: ExistingFilePolicy.allCases,
                                 title: { [names = existingNames] in names[$0] ?? $0.label }, selection: recipe.existing)
                    }
                    Toggle(L("Ask for folder when exporting", zh: "导出时询问保存位置"), isOn: Binding(
                        get: { options.location == 3 }, set: { options.location = $0 ? 3 : 0 }))
                    Toggle(L("Ask if files exist", zh: "遇到同名文件时询问"), isOn: $options.askConflict)
                }
            }
        }
    }

    /// The resolved destination, and the Finder button for it.
    private var destinationLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "folder").foregroundStyle(Theme.dim)
            Text(destinationSummary)
                .font(F.pill).foregroundStyle(Theme.Ink.secondary)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(destinationHelp)
            Button(L("Reveal", zh: "在访达中显示")) { reveal(destinationFolders.first) }
                .buttonStyle(.plain)
                .font(F.pill).foregroundStyle(Theme.secondaryText).fixedSize()
                .help(destinationFolders.count > 1
                      ? L("Open the first of these folders. The rest are beside their own frames.", zh: "打开其中第一个文件夹。其余文件夹位于各自原图旁。")
                      : L("Open this folder in the Finder. A folder that does not exist yet opens "
                        + "its nearest parent — the export creates the rest.",
                        zh: "在访达中打开此文件夹。尚不存在的文件夹会打开其最近的上级文件夹——其余部分由导出创建。"))
                .rowEnabled(!destinationFolders.isEmpty)
        }
    }

    /// Every distinct folder this recipe would write into for the current
    /// selection. One under a fixed folder; under `.besideOriginal`, as many
    /// as the batch has source folders.
    private var destinationFolders: [URL] {
        let r = recipe.wrappedValue
        let sources = batch.isEmpty ? [session.selection].compactMap { $0 } : batch
        guard !sources.isEmpty else { return [URL(fileURLWithPath: writePath)] }
        var seen = Set<URL>()
        return sources.map { r.directory(for: $0) }.filter { seen.insert($0).inserted }
    }

    private var destinationSummary: String {
        let folders = destinationFolders
        guard let first = folders.first else { return writePath }
        let path = (first.path as NSString).abbreviatingWithTildeInPath
        guard folders.count > 1 else { return path }
        return L("\(folders.count) folders", zh: "分别保存到 \(folders.count) 个文件夹")
    }

    private var destinationHelp: String {
        let folders = destinationFolders
        guard folders.count > 1 else { return folders.first?.path ?? writePath }
        let shown = folders.prefix(8).map(\.path)
        let rest = folders.count - shown.count
        return ([L("Beside the original writes into each frame's own folder:", zh: "“原图旁”会写入每张图像各自的文件夹：")] + shown
                + (rest > 0 ? [L("…and \(rest) more", zh: "……以及另外 \(rest) 个")] : [])).joined(separator: "\n")
    }

    private var folderHelp: String {
        switch recipe.wrappedValue.folder {
        case .besideOriginal:
            L("Each frame's own folder. A batch drawn from several folders therefore writes "
            + "into several — the line below counts them.",
              zh: "每张图像各自的文件夹。因此来自多个文件夹的一批图像会写入多个文件夹——下方一行列出了数量。")
        case .fixed:
            L("One folder for every frame in the batch.", zh: "本批所有图像写入同一个文件夹。")
        }
    }

    /// Open a folder in the Finder, walking up to the nearest one that exists:
    /// the subfolder is created by the export and not before, so the exact
    /// path is usually not there yet and `selectFile` on it would do nothing
    /// at all rather than say why.
    private func reveal(_ url: URL?) {
        guard var u = url else { return }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        while !(fm.fileExists(atPath: u.path, isDirectory: &isDir) && isDir.boolValue) {
            let parent = u.deletingLastPathComponent()
            if parent.path == u.path { return }
            u = parent
        }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: u.path)
    }

    private var namingSection: some View {
        PanelSection(L("File naming", zh: "文件命名"), key: "exportFileNaming", initiallyExpanded: false, menu: sectionMenu {
            Button(L("Original Name Only", zh: "仅原文件名")) {
                var n = recipe.wrappedValue.naming
                if !n.isOn(.originalName) { n.toggle(.originalName) }
                for t in n.chips where n.isOn(t) && t != .originalName { n.toggle(t) }
                recipe.wrappedValue.naming = n
            }
            Button(L("Select All", zh: "全选")) {
                var n = recipe.wrappedValue.naming
                for t in n.chips where !n.isOn(t) { n.toggle(t) }
                recipe.wrappedValue.naming = n
            }
            Divider()
            Button(L("Reset the Order", zh: "恢复默认顺序")) {
                var n = recipe.wrappedValue.naming
                n.resetOrder()
                recipe.wrappedValue.naming = n
            }
        }, metrics: Self.sectionMetrics, foldedNote: recipe.wrappedValue.naming.chosen.map(tokenName).joined(separator: " + ")) {
            Well(padding: M.wellPadding, vertical: M.wellVertical, inset: M.wellInset, fill: false) {
                VStack(alignment: .leading, spacing: M.rowSpacing) {
                    Text(L("Click to include, drag to reorder", zh: "点按选用，拖动排序")).foregroundStyle(Theme.dim)
                    tokenRow
                    if recipe.wrappedValue.naming.isOn(.custom) {
                        TextField(L("Custom text", zh: "自定义文字"), text: recipe.naming.text)
                    }
                    if recipe.wrappedValue.naming.isOn(.number) {
                        HStack {
                            Text(L("Start", zh: "起始序号"))
                            TextField("1", value: recipe.naming.start, format: .number.grouping(.never))
                                .onChange(of: recipe.wrappedValue.naming.start) { _, n in recipe.naming.start.wrappedValue = n.clamped(to: 0...999999) }
                            Stepper(L("\(recipe.wrappedValue.naming.digits) digits", zh: "\(recipe.wrappedValue.naming.digits) 位"), value: recipe.naming.digits, in: 1...8)
                        }
                    }
                    if recipe.wrappedValue.naming.isOn(.capture) && session.shootingData.captureDay == nil {
                        Text(L("No capture date, omitted", zh: "当前照片没有拍摄日期，将省略该项"))
                    }
                    resolvedNameRow
                }
            }
        }
    }

    /// The filename this recipe writes, **whole**.
    ///
    /// It was one line, `truncationMode(.middle)`, at the width of a 313 pt
    /// card — so the moment more than two tokens were on, the middle of the
    /// name was replaced by an ellipsis. The middle is where the tokens are.
    /// A naming control whose read-out hides the part you are editing is a
    /// control you verify by exporting, which is the thing the read-out exists
    /// to avoid: "the current truncated sample hides the exact information
    /// users need to check".
    ///
    /// So it wraps instead of truncating, it is selectable so the exact string
    /// can be copied and compared, and it is drawn in the value face because
    /// it is the answer rather than the question. It is resolved against the
    /// open frame whenever there is one (`nameContext`) — the rest of a batch
    /// differs only where the original-name token is.
    private var resolvedNameRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(L("File name", zh: "文件名")).font(F.label).foregroundStyle(Theme.Ink.secondary)
                .fixedSize().frame(minWidth: ExportPage.labelColumn, alignment: .leading)
            Text(sampleName)
                .font(F.value).foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(L("Example for the previewed photo. Conflicts are resolved at export.", zh: "当前预览照片的文件名示例，同名冲突以导出时为准。"))
    }

    private var tokenRow: some View {
        // Wraps (2026-09-28): the chips' words are in full now, and four of
        // them are wider than the row at a large interface scale.
        FlowLayout(spacing: M.chipSpacing, lineSpacing: 3) {
            ForEach(recipe.wrappedValue.naming.chips) { t in tokenChip(t) }
        }
    }

    private func tokenChip(_ t: NameToken) -> some View {
        let on = recipe.wrappedValue.naming.isOn(t)
        let last = recipe.wrappedValue.naming.tokens.count == 1
        return Text(tokenName(t))
            .font(F.chip)
            .frame(minWidth: Theme.textWidth(tokenName(t), size: 12, weight: .medium))
            .foregroundStyle(on ? Theme.card : Theme.text)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 5)
            .frame(height: M.chipHeight)
            .background(on ? Theme.exportAccent : Theme.exportChip, in: Capsule())
            .contentShape(Capsule())
            .onTapGesture {
                var n = recipe.wrappedValue.naming
                n.toggle(t)
                recipe.wrappedValue.naming = n
            }
            // Only the last one on refuses to go off (`NamingRule.toggle`), so
            // the chip says so rather than looking broken.
            .help(on && last ? L("A filename needs at least one part", zh: "文件名至少需要一个部分")
                  : (on ? L("Remove \(t.helpName) from the filename", zh: "从文件名中移除\(tokenName(t))")
                      : L("Add \(t.helpName) to the filename", zh: "将\(tokenName(t))加入文件名")))
            .draggable(t.rawValue)
            .dropDestination(for: String.self) { items, _ in
                guard let raw = items.first, let moving = NameToken(rawValue: raw) else { return false }
                var n = recipe.wrappedValue.naming
                n.move(moving, before: t)
                recipe.wrappedValue.naming = n
                return true
            }
    }

    /// **No section menu.** It carried two items, and both were a second way
    /// to do something the well already does: "Set to Original Size" is now
    /// the Size row's own first choice, and Open With had a row of its own
    /// three lines below it. The user's note — "there are two repeated paths
    /// to show open with, keep the explicit one" — is the general rule as much
    /// as the particular fix: a "..." that only repeats the panel under it
    /// teaches people to open it looking for something that is not there.
    private var formatSection: some View {
        PanelSection(L("Format and Size", zh: "格式与尺寸"), key: "exportFormat", metrics: Self.sectionMetrics, foldedNote: formatName(recipe.wrappedValue.format) + " · " + sizeModeLabel) {
            Well(padding: M.wellPadding, vertical: M.wellVertical, inset: M.wellInset, fill: false) {
                VStack(spacing: M.rowSpacing) {
                    HStack(spacing: 0) {  // the label column carries the gap
                        Text(L("Format", zh: "文件格式")).font(F.label).foregroundStyle(Theme.Ink.secondary)
                            .fixedSize().frame(minWidth: ExportPage.labelColumn, alignment: .leading)
                        PillField(title: formatName(recipe.wrappedValue.format)) {
                            ForEach(ExportFormat.allCases) { f in
                                Button(formatName(f)) { recipe.wrappedValue.format = f }
                            }
                        }
                        // Its natural width, so the format name beside it keeps the
                        // rest of the row. Sharing it evenly truncated "DI
                        // package" to "DI pack…" to make room for a pill that
                        // says "16 bit" and cannot be changed.
                        depthPill.fixedSize().padding(.leading, 12)
                    }
                    .frame(height: M.rowHeight)
                    if recipe.wrappedValue.format == .di { diNote }
                    if recipe.wrappedValue.format.takesColorSpace {
                        // The name is data, not a fixed label: an installed
                        // profile can be called anything, and the narrowest
                        // card truncates the long ones. The tooltip carries
                        // the whole of it, so a truncated name costs a hover
                        // rather than the information.
                        exportPicker(L("Color Space", zh: "色彩空间"), options: ColorSpaceCatalog.all.map(\.space),
                                 title: { [unknown = L("Unknown profile", zh: "未知描述文件")] in ColorSpaceCatalog.name(for: $0) ?? unknown },
                                 selection: recipe.colorSpace)
                            .help(ColorSpaceCatalog.name(for: recipe.wrappedValue.colorSpace)
                                  ?? L("This profile is not on this machine", zh: "本机没有此描述文件"))
                    }
                    if recipe.wrappedValue.format.takesQuality {
                        ScrubSlider(label: L("Quality", zh: "图像质量"), sublabel: nil,
                                    value: recipe.quality, range: 0.3...1, snap: 0.01,
                                    format: { String(format: "%.0f", $0 * 100) },
                                    metrics: Self.sliderMetrics,
                                    onCommit: {})
                    }
                    if recipe.wrappedValue.format == .tiff {
                        exportPicker(L("Compression", zh: "压缩"), options: TIFFCompression.allCases,
                                 title: { $0.label }, selection: recipe.tiffCompression)
                            .help(L("Uncompressed skips compression; files may be larger.",
                                    zh: "无压缩可减少编码等待，文件可能更大。"))
                    }
                    if recipe.wrappedValue.format.carriesPreviewPage { previewRow }
                    sizeRows
                    if recipe.wrappedValue.format == .jpeg {
                        Toggle(L("Preview JPEG compression", zh: "预览 JPEG 压缩效果"), isOn: $compression)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    /// What the Digital Intermediate **is**, on the page, because nothing else
    /// on it says (RFC-028). The file is Cineon log, not a picture, and the
    /// last line is the next step: it is an input to a grading system.
    private var diNote: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L("The frame's Digital Intermediate, whatever paper is chosen: the negative with its orange mask removed, as 16-bit Cineon log in ProPhoto primaries, untagged.",
                   zh: "这张照片的数字中间片，与所选相纸无关：去除橙色色罩的负片，以 ProPhoto 原色的 16 位 Cineon 对数保存，不嵌入色彩配置。"))
            Text(L("Next: open it in Resolve, Nuke or Photoshop with one of the two view LUTs beside it (to ProPhoto RGB, to Rec.709) — the view the canvas shows.",
                   zh: "下一步：在 Resolve、Nuke 或 Photoshop 中打开，并套用旁边两个视图 LUT 之一（转 ProPhoto RGB、转 Rec.709），即画布上看到的样子。"))
        }
        .font(F.value).foregroundStyle(Theme.Ink.tertiary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(L("Cineon: white 685, black 95 (the film base), 0.002 density per code. The file's second page is the DI view, so it has a picture for whoever opens it. A slide film has no Digital Intermediate.",
                zh: "Cineon：白点 685，黑点 95（片基），每码值 0.002 密度。文件第二页是数字中间片视图，打开即可看到画面。正片没有数字中间片。"))
    }

    /// The bit depth is not a free choice: `ExportFormat` *is* the format and
    /// the depth together, so this pill switches between the two containers
    /// that carry the asked-for depth, and says why it is inert for JPEG and
    /// the DI package rather than pretending to move.
    private var depthPill: some View {
        let format = recipe.wrappedValue.format
        return PillField(title: L("\(format.bitDepth) bit", zh: "\(format.bitDepth) 位"),
                         dimmed: !format.depthIsChoosable,
                         help: format.depthIsChoosable
                         ? L("Bit depth. 16-bit switches to TIFF, 8-bit to PNG.", zh: "位深。16 位切换为 TIFF，8 位切换为 PNG。")
                         : L("\(format.shortLabel) has one depth — it is part of the format.", zh: "\(formatName(format)) 只有一种位深——它是格式的一部分。")) {
            ForEach([8, 16], id: \.self) { depth in
                Button(L("\(depth) bit", zh: "\(depth) 位")) {
                    if let f = ExportFormat.withDepth(depth, like: format) { recipe.wrappedValue.format = f }
                }
            }
        }
    }

    /// Write a preview into the TIFF. Off by default, TIFF only, and a row
    /// that exists in no drawing — the user's call of 2026-09-14: "every TIFF,
    /// but opt-in per recipe".
    ///
    /// The checkbox is the app's own `CheckBox`; the row is this page's,
    /// because `ToggleRow` is drawn at the editor's size and font and this
    /// page's rows are tighter. The cost is in the tooltip rather than on the
    /// page: it is a tenth of the file, which is worth knowing before ticking
    /// it and not worth a sentence in front of someone who has not.
    private var previewRow: some View {
        row(L("Preview", zh: "预览")) {
            Toggle(L("Embed preview", zh: "嵌入预览图"), isOn: recipe.embedsPreview)
                .help(L("Writes a preview image into the TIFF, about a tenth larger. "
                      + "Off unless a recipe asks for it.",
                      zh: "在 TIFF 中写入一张预览图，文件约增大十分之一。除非配方要求，否则关闭。"))
        }
    }

    /// Size: **what kind of size**, then the number it needs, then the pixels
    /// that fall out of it.
    ///
    /// It was two fields, `width × height`, and both of its problems came from
    /// that. The first is the bug: each field wrote its own axis and left the
    /// other alone, so typing a width silently changed the shape of the
    /// picture and the resample stretched it. The second is that a width means
    /// nothing to a batch — one recipe runs over every selected frame
    /// (`notes.md`), and a selection of portraits and landscapes has no common
    /// width, only a common long edge.
    ///
    /// So the row leads with the choice and the number is subordinate to it,
    /// and the line under it states the result in pixels rather than leaving
    /// it to be inferred: a size control whose consequence you have to work
    /// out is a size control you check after the export instead of before.
    private var sizeRows: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 0) {  // the label column carries the gap
                Text(L("Size", zh: "输出尺寸")).font(F.label).foregroundStyle(Theme.Ink.secondary)
                    .fixedSize().frame(minWidth: ExportPage.labelColumn, alignment: .leading)
                PillField(title: sizeModeLabel,
                          help: L("Original keeps each frame's own pixels. "
                          + "Long edge resamples every frame so its longer side is the "
                          + "number you set, whichever way round the frame is.",
                          zh: "“原始”保留每张图像自身的像素。“长边”会重新采样每张图像，使其较长的一边等于设定值，无论横竖。")) {
                    Button(L("Original Size", zh: "原始尺寸")) { recipe.wrappedValue.outputSize = .original }
                    Button(L("Resize: Long Edge", zh: "调整尺寸：长边")) {
                        recipe.wrappedValue.outputSize = OutputSize.clamped(currentLongEdge)
                    }
                }
                if recipe.wrappedValue.outputSize.edge != nil { longEdgeField.padding(.leading, 6) }
            }
            .frame(height: M.rowHeight)
            Text(resultingSizeLine)
                .font(F.pill).foregroundStyle(Color(hex: 0xB4B4B5))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, ExportPage.labelColumn)
                .help(resultingSizeHelp)
        }
    }

    /// The frame's own long edge, which is what "Resize" starts at — switching
    /// the mode must not itself resample anything. The number is there to be
    /// changed, not to be discovered afterwards.
    private var currentLongEdge: Int {
        let p = nameContext.pixelSize
        return max(1, Int(max(p.width, p.height).rounded()))
    }

    private var sizeModeLabel: String {
        recipe.wrappedValue.outputSize.isOriginal ? L("Original", zh: "原始尺寸") : L("Long Edge", zh: "长边")
    }

    /// The largest number the field takes. For one frame that is the frame's
    /// own long edge — there is no super-resolution path, so anything above
    /// it would be a promise the export does not keep. A batch can hold
    /// frames bigger than this one, so it keeps the global bound and
    /// `OutputSize.pixels(for:)` stops each frame at its own size.
    private var longEdgeCeiling: Int {
        batch.count > 1 ? OutputSize.bounds.upperBound
                        : max(OutputSize.bounds.lowerBound, currentLongEdge)
    }

    /// One number, committed on Return or on leaving the field, clamped to
    /// `OutputSize.bounds` and to `longEdgeCeiling` rather than accepted and
    /// quietly not honoured.
    private var longEdgeField: some View {
        TextField("", value: Binding(
            get: { recipe.wrappedValue.outputSize.edge ?? currentLongEdge },
            set: { recipe.wrappedValue.outputSize = OutputSize.clamped(min($0, longEdgeCeiling)) }),
                  format: .number.grouping(.never))
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(F.label).foregroundStyle(Theme.text)
            .frame(width: 62, height: M.rowHeight)
            .background(Theme.exportField, in: RoundedRectangle(cornerRadius: 7))

            .help(L("Pixels on the longer side, \(OutputSize.bounds.lowerBound)–"
                  + "\(longEdgeCeiling). Frames are never enlarged.",
                  zh: "较长一边的像素数，\(OutputSize.bounds.lowerBound)–\(longEdgeCeiling)。图像永远不会被放大。"))
    }

    /// The pixels this recipe writes **for the frame on the canvas** — and, in
    /// a batch, the fact that the others are their own shape.
    ///
    /// Said about one named frame rather than about "the export", because
    /// under Original a batch has as many answers as it has frames and under a
    /// long edge it still has one answer per aspect ratio. Naming which frame
    /// it is is the difference between a read-out and a claim.
    private var resultingSizeLine: String {
        let source = session.printPixelSize
        let out = recipe.wrappedValue.outputSize.pixels(for: source) ?? source
        let px = "\(Int(out.width)) × \(Int(out.height)) px"
        guard batch.count > 1 || session.selection.map(excluded.contains) == true else { return px }
        return L("Preview · \(px)", zh: "当前预览 · \(px)")
    }

    private var resultingSizeHelp: String {
        recipe.wrappedValue.outputSize.isOriginal
            ? L("Every frame is written at its own pixels, after the crop and the straighten.", zh: "每张图像按裁剪和拉直后的原始像素写出。")
            : L("Every frame is resampled so its longer side is "
              + "\(recipe.wrappedValue.outputSize.edge ?? currentLongEdge) px. "
              + "A portrait and a landscape in the same batch therefore come out the same "
              + "size on their long side and keep their own shape. A frame already smaller "
              + "than that is written at its own pixels — nothing is ever enlarged.",
                zh: "每张图像都会重新采样，使较长一边为 \(recipe.wrappedValue.outputSize.edge ?? currentLongEdge) px。"
                  + "因此同一批中的竖幅和横幅长边尺寸相同，并保持各自的比例。本已小于此尺寸的图像按原始像素写出——永远不会放大。")
    }

    /// `notes.md`: "Open with allows the user to select the default open_app."
    ///
    /// **The only way in.** It used to be reachable from here, from the Size
    /// row's "..." and from the section's — three doors onto one pill, two of
    /// them invisible until opened. This is the explicit one and the other two
    /// are gone.
    private var openWithRow: some View {
        HStack(spacing: 0) {  // the label column carries the gap
            Text(L("Open With", zh: "打开方式")).font(F.label).foregroundStyle(Theme.Ink.secondary)
                .fixedSize().frame(minWidth: ExportPage.labelColumn, alignment: .leading)
            PillField(title: recipe.wrappedValue.openWith?.name ?? L("None", zh: "无"),
                      help: L("Hand the finished files to this application when the export ends.", zh: "导出结束后，用此应用打开生成的文件。")) {
                openWithItems
            }
        }
        .frame(height: M.rowHeight)
    }

    @ViewBuilder private var openWithItems: some View {
        Button(L("None", zh: "无")) { recipe.wrappedValue.openWith = nil }
        if !OpenWithCatalog.apps.isEmpty { Divider() }
        ForEach(OpenWithCatalog.apps, id: \.path) { app in
            Button(app.name) { recipe.wrappedValue.openWith = app }
        }
    }

    private var privacy: String {
        options.gps ? L("Keep GPS", zh: "保留 GPS") : L("Remove GPS", zh: "移除 GPS")
    }

    private var metadataSection: some View {
        PanelSection(L("Metadata & privacy", zh: "元数据与隐私"), key: "exportPrivacy", initiallyExpanded: false,
                     metrics: Self.sectionMetrics, foldedNote: (options.exif ? L("Keep camera EXIF", zh: "保留相机 EXIF") : L("Remove camera EXIF", zh: "移除相机 EXIF")) + " · " + privacy) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(L("Camera EXIF", zh: "相机 EXIF"), isOn: $options.exif)
                Toggle(L("Capture time", zh: "拍摄时间"), isOn: $options.date)
                Toggle(L("GPS location", zh: "GPS 位置"), isOn: $options.gps)
                Toggle(L("Copyright", zh: "版权信息"), isOn: $options.rights)
                Text(L("This window only. Text may still mention places.", zh: "仅本窗口生效。文字描述中仍可能包含地点。"))
                    .foregroundStyle(Theme.dim)
            }.padding(.horizontal, M.wellInset).padding(.vertical, 6).font(F.label).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var advancedSection: some View {
        PanelSection(L("Advanced", zh: "高级设置"), key: "exportAdvanced", initiallyExpanded: false,
                     metrics: Self.sectionMetrics, foldedNote: recipe.wrappedValue.format == .di ? nil : recipe.wrappedValue.sharpening == 0 ? L("Sharpening off", zh: "输出锐化关闭") : L("Sharpening", zh: "输出锐化") + " \(Int(recipe.wrappedValue.sharpening))") {
            VStack(alignment: .leading, spacing: 12) {
                if recipe.wrappedValue.format != .di {
                    ScrubSlider(label: L("Sharpening", zh: "输出锐化"), sublabel: nil,
                                value: recipe.sharpening, range: 0...100, snap: 1,
                                format: { String(format: "%.0f", $0) },
                                metrics: Self.sliderMetrics, onCommit: {})
                        .disabled(!session.canSharpenOutput)
                        .help(L("After resizing. Skipped on frames with film edges, dates or paper borders.",
                                zh: "缩放后锐化。带片边、日期或相纸边框的照片会跳过。"))
                }
                if !session.canSharpenOutput && recipe.wrappedValue.format != .di {
                    Text(L("Sharpening skips dates and borders.", zh: "带片边、日期或相纸边框的照片会跳过锐化。")).foregroundStyle(Theme.dim)
                }
                openWithRow
                Toggle(L("Reveal in Finder", zh: "完成后在访达中显示"), isOn: $options.reveal)
                Toggle(L("Stop on error", zh: "遇到错误时停止"), isOn: $options.stop)
            }.padding(.horizontal, M.wellInset).padding(.vertical, 6).font(F.label)
        }
    }

    private var footer: some View {
        let r = recipe.wrappedValue
        let count = batch.count
        let canRun = !running && count > 0 && (options.location == 3 || r.validSubfolder)
        let space = r.format.takesColorSpace ? (ColorSpaceCatalog.name(for: r.colorSpace) ?? "Display P3") : "DI"
        let quality = r.format == .jpeg ? L(" Q", zh: " 质量 ") + String(format: "%.0f", r.quality * 100) : ""
        let size = r.outputSize.edge.map { "\($0) px" } ?? sizeModeLabel
        return VStack(alignment: .leading, spacing: 8) {
            if let problem = store.problem { message(problem, warning: true) }
            if let note, note.warning { Text(note.text).lineLimit(2).help(note.text) }
            ViewThatFits(in: .horizontal) {
                Text([formatName(r.format) + quality, space, size, privacy].joined(separator: " · ")).fixedSize()
                VStack(alignment: .leading, spacing: 4) {
                    Text(formatName(r.format) + quality + " · " + space).lineLimit(1).truncationMode(.middle)
                    Text(size + " · " + privacy)
                }
            }.font(F.chip)
            if options.location == 3 {
                Text(L("Choose folder at export", zh: "导出时选择文件夹"))
            } else { destinationLine }
            Button { run() } label: {
                HStack {
                    ExportGlyph().stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                        .frame(width: 18, height: 18)
                    Text(count == 0 ? L("No selection", zh: "未选择照片") : L("Export \(count) photos", zh: "导出 \(count) 张照片"))
                }.font(F.action).foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 44)
                    .background(Color(hex: 0xA82E13), in: RoundedRectangle(cornerRadius: 10))
            }.buttonStyle(.plain).keyboardShortcut(.defaultAction).disabled(!canRun).opacity(canRun ? 1 : 0.5)
        }.padding(.horizontal, M.wellInset).padding(.vertical, 17).background(Color(hex: 0x242425)).overlay(alignment: .top) { Hairline() }
    }

    private func message(_ text: String, warning: Bool) -> some View {
        Text(text)
            .font(Theme.Font.caption)
            .foregroundStyle(warning ? Theme.exportAccent : Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - the centre

    /// The proof, on the ground — Viewer mode's centre pane. Grid mode does not
    /// put cells here at all: the grid card takes this space and the filmstrip
    /// card's together, which is the correction the second drawing makes.
    private var centre: some View {
        viewerPane
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: 0x49494A))
    }

    /// The bar's reserved strip: ground, with the pill floating on it.
    ///
    /// The strip is *reserved* rather than overlaid, which is the editor's
    /// arrangement and is there for the same reason — it is the only one in
    /// which a picture fitted to the pane is never partly under a toolbar.
    @State private var revision = 0
    @State private var previewKey: ProofKey?
    @State private var renderedFrame: URL?
    @State private var compressed: CGImage?

    nonisolated static func jpegPreview(_ image: CGImage, quality: Double) -> CGImage? {
        let data = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dst), let src = CGImageSourceCreateWithData(data, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private var displayImage: CGImage? { filePreview ?? compressed ?? proof?.displayImage }

    private var actualZoom: CGFloat {
        guard fit else { return zoom }
        return fitted.width * displayScale / max(1, proof?.filePixelSize.width ?? 1)
    }

    private var viewerPane: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    ZStack {
                        if let shown = displayImage {
                            Image(decorative: shown, scale: 1)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: fitted.width, height: fitted.height)
                        } else if proving {
                            VStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(L("Rendering the preview…", zh: "正在渲染预览…"))
                                    .font(Theme.Font.label).foregroundStyle(Theme.Ink.tertiary)
                            }
                        } else {
                            Text(worklist.isEmpty
                                 ? L("Choose a range above.", zh: "请在上方选择导出范围。")
                                 : session.selection == nil
                                   ? L("No frame is open. Choose one from the strip.", zh: "没有打开的图像。请从胶片条中选择一张。")
                                   : L("Nothing to prove for this recipe.", zh: "此配方没有可预览的内容。"))
                                .font(Theme.Font.label).foregroundStyle(Theme.dim)
                        }
                    }
                    .frame(width: max(geo.size.width, fitted.width),
                           height: max(geo.size.height, fitted.height))
                }

                .onAppear { paneSize = geo.size }
                .onChange(of: geo.size) { _, s in paneSize = s }
            }
            proofCaption
        }
        .transition(.opacity)
    }

    /// At 100%, each file pixel occupies one display pixel, including on Retina.
    private var fitted: CGSize {
        guard let shown = displayImage else { return CGSize(width: 320, height: 213) }
        let w = CGFloat(shown.width), h = CGFloat(shown.height)
        guard w > 0, h > 0, paneSize.width > 1 else { return CGSize(width: 320, height: 213) }
        if !fit, let proof {
            return CGSize(width: proof.filePixelSize.width * zoom / displayScale,
                          height: proof.filePixelSize.height * zoom / displayScale)
        }
        let avail = CGSize(width: max(1, paneSize.width - M.proofInset * 2),
                           height: max(1, paneSize.height - M.proofInset * 2))
        let s = min(avail.width / w, avail.height / h, 1)
        return CGSize(width: (w * s).rounded(), height: (h * s).rounded())
    }

    /// RFC-018 §6's three statements in one place: which space the proof is in
    /// and that the canvas is in another, what the destination could not hold,
    /// and whether this is a proof at all. The middle one is proportional on
    /// purpose — "a saturated frame into sRGB is worth a word, a frame that
    /// fits is worth silence" — so it is absent when the frame fits.
    ///
    /// `isPlaceholder` is false now that the output transform has landed, and
    /// the branch stays because the API keeps the field: it is what a future
    /// approximation — a lower-resolution proof, a cached one — would set.
    @ViewBuilder private var proofCaption: some View {
        if let proof, session.selection != nil {
            // **What it is, then what is wrong with it.** The caveats used to
            // come first, so the first line of the caption was "44 % rolled
            // into Display P3" — a statement about a picture that had not yet
            // been identified as a preview of anything. Naming the thing costs
            // one line and is what the rest of the caption is then about.
            let caveats = ProofCaveat.lines(for: proof, chinese: chinese)
            HStack(spacing: 12) {
                Text(spaceLine(proof)).font(F.chip).foregroundStyle(Theme.text).fixedSize()
                if proving {
                    ProgressView().controlSize(.small)
                    Text(L("Updating…", zh: "正在更新预览…"))
                } else if proof.isPlaceholder {
                    Text(L("Placeholder", zh: "占位预览")).foregroundStyle(Theme.exportAccent)
                } else if !caveats.isEmpty {
                    Divider().frame(height: 16)
                    Circle().fill(Theme.exportAccent).frame(width: 6, height: 6)
                    Text(caveats.map(\.text).joined(separator: " · ")).foregroundStyle(Theme.secondaryText)
                }
            }
            .font(F.pill)
            .help(captionHelp(proof))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(Theme.card.opacity(0.9), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .padding(.horizontal, 16).padding(.bottom, 20)
        }
    }

    /// The space, and **only** the space. The size is stated two other places
    /// — the Size row and the Summary — and the canvas is worth mentioning
    /// only when it is a different space, which is the case RFC-018 §6 is
    /// actually about. Naming the file's pixels and both spaces in one line
    /// told a photographer nothing they could act on.
    /// The long version, one hover away: what a proof is, one size, and both
    /// spaces. Cheap to reach, and not in the way.
    private func captionHelp(_ proof: SoftProof) -> String {
        // The size is the file's, carried by the proof independently of the
        // smaller display image. It used to say "the file *will be*", which was
        // true while the proof was a sample rather than the same render.
        let pixels = "\(Int(proof.filePixelSize.width)) × \(Int(proof.filePixelSize.height))"
        let canvas = session.workingSpaceName
        var lines = [
            L("The picture above is a proof of the file: the same render and conversion "
              + "as the export, shown downsampled for the pane.",
              zh: "上方画面是文件的校样：与导出相同的渲染和转换，按窗格大小缩小显示。"),
            L("The file is \(pixels) px, in \(proof.targetName).", zh: "文件为 \(pixels) px，色彩空间为 \(proof.targetName)。"),
        ]
        if proof.targetName != canvas { lines.append(L("The canvas is in \(canvas).", zh: "画布的色彩空间为 \(canvas)。")) }
        if let detail = ProofCaveat.explain(proof, chinese: chinese) { lines.append(detail) }
        return lines.joined(separator: "\n")
    }

    /// The one-line caption. See `captionHelp` for the rest of it.
    ///
    /// **It leads with what the picture is.** It used to read "Proof in
    /// Display P3 · the canvas is Linear ProPhoto", which asks the reader to
    /// hold two spaces and two meanings of the word *canvas* — the pane in
    /// front of them, and the working space — before it has told them what
    /// they are looking at. The working space is still one hover away in
    /// `captionHelp`, where a second space is a detail rather than a
    /// comparison the caption makes on the reader's behalf.
    private func spaceLine(_ proof: SoftProof) -> String {
        if editingPreview { return L("Edit view · Display P3", zh: "编辑效果 · Display P3") }
        if filePreview != nil { return L("Embedded TIFF preview", zh: "已导出 TIFF 内嵌预览") }
        if compressed != nil { return fit ? L("JPEG · reduced preview", zh: "JPEG 压缩模拟 · 缩略图") : L("JPEG · actual resolution", zh: "JPEG 压缩模拟 · 原分辨率") }
        return L("Output · \(proof.targetName)", zh: "输出模拟 · \(proof.targetName)")
    }

    private var gridCard: some View {
        let frames = worklist
        return GeometryReader { geo in
            let columns = min(max(1, gridColumns), max(1, Int(geo.size.width / 110)))
            let pitch = max(1, geo.size.width - M.gridPadding) / CGFloat(columns)
            let cell = pitch * M.gridCellFraction
            let gap = pitch - cell
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(cell), spacing: gap),
                                         count: columns),
                          alignment: .leading,
                          spacing: M.gridRowSpacing) {
                    if frames.isEmpty {
                        emptyWorklist
                    } else {
                        ForEach(frames) { frame in
                            ExportThumbnail(frame: frame, chosen: frame.id == session.selection,
                                            tileHeight: cell * 0.8, geometry: session.thumbnailGeometry(for: frame.id))
                                .frame(width: cell)
                                .onTapGesture { tap(frame) }
                                .overlay(alignment: .topLeading) { if frames.count > 1 { check(frame) } }
                                .contextMenu {
                                    Button(L("Reveal in Finder", zh: "在访达中显示")) {
                                        NSWorkspace.shared.activateFileViewerSelecting([frame.id])
                                    }
                                }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, M.gridPadding)
                .padding(.top, M.gridTopInset)
                .padding(.bottom, M.gridTopInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .railCard()
        .transition(.opacity)
    }

    // MARK: - filmstrip

    // Internal so the export-panel test can render the smallest view that owns
    // the worklist ForEach, rather than trying to count cells in the full page.
    var stripPanel: some View {
        let frames = worklist
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(L("Export list", zh: "导出列表")).font(F.label.weight(.semibold))
                Text(L("\(batch.count) of \(frames.count) selected", zh: "已选 \(batch.count) 张，共 \(frames.count) 张"))
                    .font(F.pill).foregroundStyle(Color(hex: 0xB4B4B5))
                Spacer()
                Button { stripHidden = true } label: {
                    Image(systemName: "chevron.down").frame(width: 24, height: 28)
                }.buttonStyle(.plain).help(L("Hide strip", zh: "收起照片列表"))
            }.frame(height: 42).padding(.horizontal, M.thumbMargin)
            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(spacing: 16) {
                    ForEach(frames) { frame in
                        ExportThumbnail(frame: frame, chosen: frame.id == session.selection,
                                        geometry: session.thumbnailGeometry(for: frame.id))
                            .frame(width: 192)
                            .onTapGesture { tap(frame) }
                            .overlay(alignment: .topLeading) { if frames.count > 1 { check(frame) } }
                    }
                }.padding(.horizontal, M.thumbMargin).padding(.vertical, 2)
            }
        }.background(Color(hex: 0x242425))
    }

    private var emptyWorklist: some View {
        Text(L("Choose a range above.", zh: "请在上方选择导出范围。"))
            .font(Theme.Font.label)
            .foregroundStyle(Theme.dim)
            .multilineTextAlignment(.center)
            .padding(20)
    }

    // MARK: - derived strings

    private var folderOptions: [ExportFolder] {
        if case .fixed(let p) = recipe.wrappedValue.folder { return [.besideOriginal, .fixed(path: p)] }
        return [.besideOriginal]
    }

    /// The display names of what the recipe stores in English: the chips,
    /// the format and the existing-file policy keep their English values,
    /// which the recipe file and the tests read.
    private var chinese: Bool { Localization.shared.resolved == .simplifiedChinese }

    private func tokenName(_ t: NameToken) -> String {
        guard chinese else { return t.label }
        switch t {
        case .originalName: return "原文件名"
        case .filmStock: return "胶片"
        case .printStock: return "相纸"
        case .date: return "导出日期"
        case .capture: return "拍摄日期"
        case .project: return "项目"
        case .custom: return "自定义文字"
        case .number: return "序号"
        }
    }

    private func formatName(_ f: ExportFormat) -> String {
        f == .di ? L(f.shortLabel, zh: "数字中间片") : f.shortLabel
    }

    private var existingNames: [ExistingFilePolicy: String] {
        guard chinese else { return [:] }
        return [.addSuffix: "自动编号", .overwrite: "覆盖", .skip: "跳过"]
    }

    private func folderLabel(_ f: ExportFolder) -> String {
        switch f {
        case .besideOriginal: L("Original folder", zh: "原片所在文件夹")
        // The folder's own name (2026-09-28). The whole path did not fit the
        // pill and truncated to "~/Documents/Summer 2026/SpektraL…"; it is
        // stated in full, wrapped, on the line under the rows and in this
        // pill's menu.
        case .fixed(let p): (p as NSString).lastPathComponent
        }
    }

    /// The naming context for the frame on the canvas, or the model sample
    /// when there is none — so the page shows a real filename whenever it can.
    private var nameContext: NamingRule.Context {
        guard let sel = session.selection else { return NamingRule.sampleContext }
        return NamingRule.Context(
            originalName: sel.deletingPathExtension().lastPathComponent,
            filmStock: session.params.filmStock,
            printStock: session.params.printStock,
            pixelSize: session.printPixelSize,
            counter: (batch.firstIndex(of: sel) ?? 0) + 1, date: Date(),
            project: session.projects?.active?.name ?? "",
            capture: session.shootingData.captureDay.map { String(format: "%04d%02d%02d", $0.year, $0.month, $0.day) } ?? "")
    }

    private var sampleName: String {
        let r = recipe.wrappedValue
        let c = nameContext
        guard let url = session.selection else { return r.naming.stem(c) + "." + r.format.ext }
        let candidate = r.destinationPath(for: url, context: c, stem: r.naming.stem(c))
        guard options.location != 3, !options.askConflict else { return candidate.lastPathComponent }
        return (r.destination(for: url, context: c) ?? candidate).lastPathComponent
    }

    private var writePath: String {
        let source = session.selection ?? URL(fileURLWithPath: "/Users/you/Pictures/_DSC4037.NEF")
        return recipe.wrappedValue.directory(for: source).path
    }

    // MARK: - helpers

    /// A labelled row: the label in the drawing's own column, the control
    /// after it, and the pair on the drawing's row height.
    ///
    /// **`maxWidth: .infinity, alignment: .leading` is load-bearing.** A
    /// `VStack` centres its children, so a row whose control is narrower than
    /// the well — a checkbox is 21 pt — collapses to the width of its own
    /// contents and is then centred, which puts the label halfway across the
    /// well while every neighbouring row's label is at the column. It filled
    /// by accident before, because every control in a row happened to want all
    /// the width it could get.
    private func exportPicker<T: Hashable>(_ label: String, options: [T], title: @escaping (T) -> String, selection: Binding<T>) -> some View {
        row(label) {
            PillField(title: title(selection.wrappedValue)) {
                ForEach(options, id: \.self) { option in
                    Button { selection.wrappedValue = option } label: {
                        if selection.wrappedValue == option { Label(title(option), systemImage: "checkmark") }
                        else { Text(title(option)) }
                    }
                }
            }
        }
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 0) {
            // `Ink.secondary`, as every label in the editor is: a label is the
            // thing being asked and the control beside it is the thing being
            // said. Drawn in `Theme.text` they were the same weight, the same
            // size and the same colour as the values, which is the "everything
            // competing, nothing leading" the rails were rebuilt to fix — and
            // this page had stayed behind. `PillMenu`'s own rows were already
            // secondary, so the well did not even agree with itself.
            Text(label).font(F.label).foregroundStyle(Theme.Ink.secondary)
                .fixedSize().frame(minWidth: ExportPage.labelColumn, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: M.rowHeight)
    }

    /// `PanelSection`'s menu is an `AnyView` closure; this keeps the call sites
    /// reading like a menu rather than like a cast.
    private func sectionMenu<V: View>(@ViewBuilder _ content: @escaping () -> V) -> () -> AnyView {
        { AnyView(content()) }
    }

    private func remember(_ url: URL) {
        recent = Array(([url.path] + recent.filter { $0 != url.path }).prefix(5))
        UserDefaults.standard.set(recent, forKey: "export.recentDirectories")
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("Choose", zh: "选择")
        panel.message = L("Where should this recipe write its files?", zh: "此配方应将文件写入何处？")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        options.location = 2
        recipe.wrappedValue.folder = .fixed(path: url.path)
        remember(url)
    }

    // MARK: - running it

    /// `notes.md`: "the export setting is applied to all the selected images".
    /// The batch runs through the one frame at a time the engine can hold, so
    /// each is selected, developed and written in turn, and the frame the
    /// person was looking at is put back afterwards.
    ///
    /// While it runs, `session.batchExporting` holds the open frame and the
    /// picked set still — the exporter writes whatever frame is open, so a
    /// click that moved it mid-run used to put one frame's render under
    /// another's name.
    @State private var pending = ExportRemainder()
    @State private var runRecipe = ExportRecipe()
    @State private var runDate = Date()
    @State private var reserved = Set<String>()
    @State private var approved = Set<String>()
    @State private var inspecting = false

    private func run() {
        guard !batch.isEmpty, !running, !inspecting else { return }
        var r = recipe.wrappedValue
        let options = self.options
        if options.location == 3 {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            r.folder = .fixed(path: url.path)
            r.subfolder = ""
        }
        if case .fixed(let path) = r.folder { remember(URL(fileURLWithPath: path)) }
        let urls = batch
        let project = session.projects?.active?.name ?? ""
        let date = Date()
        let current = session.selection
        let currentParams = session.params
        let snapshot = session.projects?.active
        let root = session.projects?.root
        inspecting = true
        runTask = Task {
            defer { if !Task.isCancelled { inspecting = false } }
            let inspection = Task.detached(priority: .userInitiated) { [r] in
                ExportInspection.inspect(urls: urls, recipe: r, date: date, project: project,
                                         inspectConflicts: options.askConflict || r.existing == .overwrite) { url in
                    if url == current { return currentParams }
                    if let snapshot, let root { return (try? snapshot.readEdit(url, root: root))?.params ?? .default }
                    return Sidecar.load(for: url, migrate: false)?.params ?? .default
                }
            }
            let check = await withTaskCancellationHandler {
                await inspection.value
            } onCancel: { inspection.cancel() }
            guard !Task.isCancelled, snapshot?.id == session.projects?.active?.id else { return }
            if !check.issues.isEmpty {
                let alert = NSAlert()
                alert.messageText = L("Check export", zh: "请检查导出条件")
                alert.informativeText = check.issues.prefix(5).joined(separator: "\n")
                alert.addButton(withTitle: L("Back", zh: "返回修改"))
                if check.blocked.count < urls.count {
                    alert.addButton(withTitle: L("Continue with available photos", zh: "继续导出可用照片"))
                }
                guard alert.runModal() == .alertSecondButtonReturn else { return }
            }
            if !check.conflicts.isEmpty {
                let alert = NSAlert()
                let count = check.conflicts.count
                alert.messageText = L("\(count) existing files", zh: "有 \(count) 个同名文件")
                alert.informativeText = L("Apply to all listed conflicts", zh: "统一处理本批已发现的同名文件") + "\n" +
                    check.conflicts.prefix(4).map(\.path).joined(separator: "\n")
                alert.addButton(withTitle: L("Add suffix", zh: "自动编号"))
                alert.addButton(withTitle: L("Skip", zh: "跳过"))
                alert.addButton(withTitle: L("Overwrite", zh: "覆盖")).hasDestructiveAction = true
                alert.addButton(withTitle: L("Cancel", zh: "取消")).keyEquivalent = "\u{1b}"
                switch alert.runModal() {
                case .alertFirstButtonReturn: r.existing = .addSuffix
                case .alertSecondButtonReturn: r.existing = .skip
                case .alertThirdButtonReturn: r.existing = .overwrite
                default: return
                }
            } else if options.askConflict { r.existing = .addSuffix }
            approved = Set(check.conflicts.map(ExportRecipe.batchKey))
            reserved.removeAll()
            pending = ExportRemainder(urls)
            runDate = date
            runRecipe = r
            UserDefaults.standard.set(r.id.uuidString, forKey: "export.lastRecipe")
            perform(urls, blocked: check.blocked)
        }
    }

    private func perform(_ urls: [URL], blocked: [URL: String] = [:]) {
        guard !running, !urls.isEmpty else { return }
        let r = runRecipe
        let options = self.options
        running = true
        let home = session.selection
        exportStatus = ExportRunStatus(total: urls.count)
        progressPresented = true
        session.batchExporting = true
        note = nil
        // The file on the pane is about to be replaced by one that does not
        // exist yet; until it does, the render stands.
        filePreview = nil
        runTask = Task {
            await Task.yield()
            defer { running = false; session.batchExporting = false; runTask = nil }
            var batchPaths = reserved
            var written: [URL] = []
            /// The file the pane will show once the run is over: the one
            /// written for the frame the person was looking at.
            ///
            /// **A batch writes several files and the pane shows one picture**,
            /// and the frame the person was viewing is the one they were
            /// looking at when they pressed Export — `notes.md`'s "the viewed
            /// image stays as the one the user is previously on" is about
            /// exactly that. If their frame was not in the batch, the first
            /// file remains unshown instead of substituting a different photo.
            var shown: URL?
            var problems: [String] = []
            var fellBack = false
            var stoppedAt: Int?
            for (i, url) in urls.enumerated() {
                if options.stop && exportStatus.failed > 0 {
                    exportStatus.stoppedOnError = true
                    stoppedAt = i
                    break
                }
                if Task.isCancelled { stoppedAt = i; break }
                session.exportProgress = Double(i) / Double(urls.count)
                exportStatus.processed = i
                exportStatus.currentFile = url.lastPathComponent
                if let issue = blocked[url] {
                    exportStatus.failed += 1
                    pending.record(url, failed: true)
                    problems.append(issue)
                    continue
                }
                // `select`, not `click`: the run has to put each frame on the
                // canvas — the exporter reads the open frame — and a click
                // would collapse the picked set to that one frame on the first
                // pass and empty the batch it is walking.
                if session.selection != url { session.select(url) }
                session.lastError = nil
                guard let sid = await session.ensureDeveloped() else {
                    if Task.isCancelled { stoppedAt = i; break }
                    // The frame was just selected and nothing else can move
                    // it, so a nil here is a develop that failed — say why
                    // rather than suggesting a wait that will not help.
                    let why = session.refusal?.message ?? session.lastError
                    problems.append(L("\(url.lastPathComponent) could not be developed",
                                      zh: "\(url.lastPathComponent) 无法显影")
                                    + (why.map { L(": \($0)", zh: "：\($0)") } ?? L(".", zh: "。")))
                    exportStatus.failed += 1
                    pending.record(url, failed: true)
                    continue
                }
                if Task.isCancelled { stoppedAt = i; break }
                // Belt and braces for the lock above: the exporter writes the
                // open frame, so it must be this one.
                guard session.selection == url else {
                    problems.append(L("\(url.lastPathComponent) was skipped: another frame was opened.",
                                      zh: "已跳过 \(url.lastPathComponent)：打开了另一张图像。"))
                    exportStatus.failed += 1
                    pending.record(url, failed: true)
                    continue
                }
                do {
                    var job = r
                    var context = nameContext
                    context.counter = pending.number[url] ?? (i + 1)
                    context.date = runDate
                    if job.existing == .overwrite {
                        let candidate = job.destinationPath(for: url, context: context, stem: job.naming.stem(context))
                        // A new or differently resolved file was never approved for replacement.
                        if !approved.contains(ExportRecipe.batchKey(candidate)) { job.existing = .addSuffix }
                    }
                    let out = try await Exporter.export(session: session, recipe: job,
                                                        context: context, sessionID: sid, metadataOptions: options, written: batchPaths)
                    pending.record(url, failed: false)
                    switch out {
                    case .wrote(let files, _, let fb):
                        batchPaths.formUnion(files.map(ExportRecipe.batchKey))
                        written += files
                        exportStatus.written += 1
                        if url == home, let first = files.first { shown = first }
                        fellBack = fellBack || fb
                    case .skipped(let existing):
                        exportStatus.skipped += 1
                        problems.append(L("\(existing.lastPathComponent) already exists — skipped.",
                                          zh: "\(existing.lastPathComponent) 已存在——已跳过。"))
                    }
                } catch is CancellationError {
                    stoppedAt = i; break
                } catch {
                    exportStatus.failed += 1
                    pending.record(url, failed: true)
                    let why = (error as? Exporter.ExportError).flatMap { chinese ? $0.chineseDescription : nil }
                        ?? EngineMessage.userFacing(error)
                    problems.append(L("\(url.lastPathComponent): \(why)", zh: "\(url.lastPathComponent)：\(why)"))
                }
            }
            if let stoppedAt {
                problems.append(L("Stopped — \(urls.count - stoppedAt) of \(urls.count) not exported.",
                                  zh: "已停止——\(urls.count) 张中有 \(urls.count - stoppedAt) 张未导出。"))
            }
            reserved = batchPaths
            session.exportProgress = nil
            if let home, session.selection != home { session.select(home) }
            if fit, !editingPreview, let target = shown { filePreview = Self.embeddedPreview(of: target) }
            if fellBack {
                problems.append(L("That profile is not on this machine — the files were tagged "
                                  + "Display P3 instead.",
                                  zh: "本机没有该描述文件——文件已改为标记 Display P3。"))
            }
            if !written.isEmpty, let app = r.openWith {
                NSWorkspace.shared.open(written,
                                        withApplicationAt: URL(fileURLWithPath: app.path),
                                        configuration: NSWorkspace.OpenConfiguration()) { _, error in
                    guard let error else { return }
                    Task { @MainActor in
                        note = ResultNote(text: L("\(app.name) would not open them: ", zh: "\(app.name) 无法打开这些文件：")
                                          + error.localizedDescription, warning: true)
                    }
                }
            }
            var parts: [String] = written.isEmpty
                ? [L("Nothing was written.", zh: "没有写入任何文件。")]
                : [L("Wrote ", zh: "已写入 ") + written.map(\.lastPathComponent).joined(separator: ", ")]
            parts += problems
            note = problems.first.map { ResultNote(text: $0, warning: true) }
            exportStatus.processed = stoppedAt ?? urls.count
            exportStatus.files = written
            exportStatus.detail = parts.joined(separator: "\n")
            exportStatus.hasWarning = !problems.isEmpty
            exportStatus.cancelled = stoppedAt != nil && !exportStatus.stoppedOnError
            exportStatus.finished = true
            if options.reveal && !written.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(written) }
        }
    }
}

/// The white outline follows the current preview. Batch membership is
/// indicated independently by the check button over the tile.
private struct ExportThumbnail: View {
    let frame: Frame
    let chosen: Bool
    var tileHeight: CGFloat = 106
    /// The frame's crop, turn and flips, drawn over its thumbnail.
    var geometry: Geometry = .default

    var body: some View {
        CropMaskedThumbnail(url: frame.id, geometry: geometry, maxPixel: 1024) { image in
            cell(image)
        }
        .help(frame.name)
    }

    private func cell(_ image: CGImage?) -> some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color(hex: 0x181819))
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit().padding(4)
                } else {
                    Image(systemName: "photo").foregroundStyle(Theme.dim)
                }
            }
            .frame(height: tileHeight)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white, lineWidth: chosen ? 1.8 : 0))
            Text(frame.name).font(Theme.Font.Export.pill)
                .foregroundStyle(chosen ? Theme.text : Theme.secondaryText)
                .lineLimit(1).truncationMode(.middle)
        }
    }
}

// MARK: - the pill chrome

private struct PillField<MenuContent: View>: View {
    let title: String
    var dimmed = false
    var help: String?
    @ViewBuilder var menu: () -> MenuContent

    var body: some View {
        Menu { menu() } label: {
            ExportFieldLabel(title: title, dimmed: dimmed)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .disabled(dimmed)
        .help(help ?? "")
    }
}

// MARK: - what the destination could not hold

/// RFC-018 §6's middle statement, in words whose size follows the number: "a
/// saturated frame into sRGB is worth a word, a frame that fits is worth
/// silence."
///
/// Two things get said, because they are two different losses. *Compressed*
/// means the gamut map moved the pixel and it kept its detail at a lower
/// chroma; *clipped* means it ended up pinned to the container's edge and lost
/// detail. The second is the one worth interrupting for, so it is the one
/// drawn in the accent.
///
/// `compressedFraction` and not `movedFraction`: the latter is RFC §5.3's
/// literal counter — pixels the knee acted on — which reads ~1.0 on a plain
/// grey frame and is not a warning about anything.
enum ProofCaveat {
    struct Line: Hashable {
        var text: String
        var isWarning: Bool
    }

    /// Below this fraction the sentence is longer than the problem.
    static let silence = 0.0001      // 0.01 % of the frame
    /// At least this much and the wording stops being hedged.
    static let emphatic = 0.01       // 1 %

    /// **A number and a verb, and nothing else.** The verbs are the whole
    /// distinction — *rolled* kept its detail at a lower chroma, *clipped*
    /// lost it — and the sentences that used to spell that out are what the
    /// user asked to stop reading. `explain(_:)` is the same two statements
    /// for a tooltip, where they cost nothing.
    static func lines(for proof: SoftProof, chinese: Bool = false) -> [Line] {
        var out: [Line] = []
        if proof.compressedFraction >= silence {
            out.append(Line(text: chinese ? "\(share(proof.compressedFraction, chinese: true)) 的像素超出 \(proof.targetName) 色域，已自动调整"
                                    : "\(share(proof.compressedFraction)) rolled into \(proof.targetName)",
                            isWarning: false))
        }
        if proof.clippedFraction >= silence {
            out.append(Line(text: chinese ? "\(share(proof.clippedFraction, chinese: true)) 在 \(proof.targetName) 中被裁切"
                                    : "\(share(proof.clippedFraction)) clipped in \(proof.targetName)",
                            isWarning: true))
        }
        return out
    }

    /// The long form, for wherever there is room to hover.
    static func explain(_ proof: SoftProof, chinese: Bool = false) -> String? {
        guard !lines(for: proof).isEmpty else { return nil }
        var out: [String] = []
        if proof.compressedFraction >= silence {
            out.append(chinese
                       ? "画面中有 \(share(proof.compressedFraction, chinese: true)) 超出 \(proof.targetName)，已被压入其中而非直接裁掉。"
                       : "\(share(proof.compressedFraction)) of the frame is outside "
                       + "\(proof.targetName) and was rolled into it rather than cut off.")
        }
        if proof.clippedFraction >= silence {
            out.append(chinese
                       ? "画面中有 \(share(proof.clippedFraction, chinese: true)) 落在 \(proof.targetName) 的边缘，已丢失细节。"
                       : "\(share(proof.clippedFraction)) of the frame sits on the edge of "
                       + "\(proof.targetName) and has lost detail.")
        }
        return out.joined(separator: "\n")
    }

    static func share(_ fraction: Double, chinese: Bool = false) -> String {
        if fraction >= emphatic { return "\(Int((fraction * 100).rounded())) %" }
        if fraction * 1000 < 1 { return chinese ? "不足 0.1 %" : "Under 0.1 %" }
        return String(format: "%.1f %%", fraction * 100)
    }
}

// MARK: - Open With

/// The applications this machine says can open the recipe's format.
///
/// Asked once per extension and cached: `NSWorkspace`'s handler query wants a
/// file to ask about, so a throwaway one with the right suffix is made in the
/// temporary directory — cheaper and far more reliable than walking
/// `/Applications` and guessing at which bundles open a TIFF.
@MainActor
enum OpenWithCatalog {
    private(set) static var apps: [OpenWith] = []
    private static var cache: [String: [OpenWith]] = [:]

    static func refresh(for format: ExportFormat) {
        let ext = format.ext
        if let hit = cache[ext] { apps = hit; return }
        let probe = FileManager.default.temporaryDirectory
            .appending(path: "FrameMatter-openwith-\(UUID().uuidString).\(ext)")
        FileManager.default.createFile(atPath: probe.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: probe) }
        let list = NSWorkspace.shared.urlsForApplications(toOpen: probe)
            .map { OpenWith(path: $0.path) }
            .filter { !$0.name.isEmpty }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        cache[ext] = list
        apps = list
    }
}

private struct ExportFieldLabel: View {
    let title: String
    var toolbar = false
    var dimmed = false

    var body: some View {
        HStack(spacing: 6) {
            // Intrinsic toolbar controls keep their original width at every scale.
            Text(title).font(Theme.Font.Export.value).lineLimit(1).truncationMode(.middle)
                .frame(minWidth: toolbar ? Theme.textWidth(title, size: 13, weight: .medium) : nil)
                .foregroundStyle(dimmed ? Theme.secondaryText : Theme.text)
            if !dimmed {
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xB4B4B5))
            }
        }
        .padding(.horizontal, 12)
        .frame(minWidth: dimmed ? 64 : nil)
        .frame(height: Theme.Metric.Export.rowHeight)
        .background(dimmed ? Color(hex: 0x373739) : Theme.exportField, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }
}

private struct ExportButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Theme.Font.Export.chip).lineLimit(1).minimumScaleFactor(0.85)
            .padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: Theme.Metric.Export.rowHeight)
            .foregroundStyle(Theme.text)
            .background(configuration.isPressed ? Color(hex: 0x585859) : Theme.exportField,
                        in: RoundedRectangle(cornerRadius: 7))
            .opacity(enabled ? 1 : 0.52)
            .contentShape(Rectangle())
    }
}

struct ExportMark: View {
    let checked: Bool
    var thumbnail = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: thumbnail ? 4.7 : 4, style: .continuous)
        let fill = checked ? Theme.exportAccent : Color(hex: 0x282829).opacity(0.9)
        let edge = checked ? Theme.exportAccent : Color.white.opacity(thumbnail ? 0.82 : 0.34)
        shape.fill(fill)
            .overlay(shape.strokeBorder(edge, lineWidth: thumbnail ? 1.3 : 1))
            .overlay {
                if checked {
                    Path { path in
                        path.move(to: CGPoint(x: 0.75, y: 3.5))
                        path.addLine(to: CGPoint(x: 3.8, y: 6.55))
                        path.addLine(to: CGPoint(x: 9.25, y: 0.35))
                    }.stroke(Color(hex: 0x282625), style: StrokeStyle(lineWidth: 1.85, lineCap: .round, lineJoin: .round))
                        .frame(width: 10, height: 7)
                }
            }
            .frame(width: thumbnail ? 18 : 16, height: thumbnail ? 18 : 16)
            .background(shape.fill(Color.black.opacity(thumbnail ? 0.38 : 0)).padding(-1))
            .accessibilityHidden(true)
    }
}

private struct ExportToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                ExportMark(checked: configuration.isOn)
                configuration.label.font(Theme.Font.Export.pill).foregroundStyle(Theme.secondaryText)
            }.frame(minHeight: 20).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox) }
    }
}
