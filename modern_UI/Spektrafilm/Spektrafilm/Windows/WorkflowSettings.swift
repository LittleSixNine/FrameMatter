import SwiftUI

struct WorkflowSettings: View {
    @Bindable var session: Session
    let item: PreferenceSection
    @Bindable private var prefs = WorkflowPreferences.shared
    @State private var message = ""
    @State private var recipes: [ExportRecipe] = []
    @State private var scope = 0
    @AppStorage("export.customParent") private var folder = ""
    @AppStorage("cache.customParent") private var cache = ""

    var body: some View {
        SettingsGroup(item.title) {
            switch item {
            case .layout: layout
            case .viewing: viewing
            case .projects: projects
            case .imports: imports
            case .editing: editing
            case .presets: presets
            case .output: output
            case .metadata: metadata
            case .cacheLocation: cacheLocation
            default: EmptyView()
            }
            if !message.isEmpty { note(message) }
        }
        .onAppear {
            if item == .editing || item == .presets { session.reloadDevelopPresets() }
            if item == .output { recipes = ExportRecipeStore().recipes }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Theme.secondaryText).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func choice(_ label: String, _ selection: Binding<Int>, _ labels: [String], _ values: [Int] = []) -> some View {
        Picker(label, selection: selection) {
            ForEach(labels.indices, id: \.self) { i in Text(labels[i]).tag(values.isEmpty ? i : values[i]) }
        }.frame(minHeight: 30)
    }

    @ViewBuilder private var layout: some View {
        choice(L("Panel spacing", zh: "编辑面板间距"), $prefs.value.display.density,
               [L("Compact", zh: "紧凑"), L("Standard", zh: "标准"), L("Relaxed", zh: "宽松")], [-1,0,1])
        choice(L("Thumbnail size", zh: "队列缩略图大小"), $prefs.value.display.thumb,
               [L("Small", zh: "小"), L("Medium", zh: "中"), L("Large", zh: "大")], [80,110,140])
        SettingsToggle(label: L("Remember panel visibility", zh: "记住上次侧栏和照片队列的展开状态"), isOn: $prefs.value.display.remember)
        if !prefs.value.display.remember {
            SettingsToggle(label: L("Show inspector on launch", zh: "启动时展开右侧编辑面板"), isOn: $prefs.value.display.inspector)
            SettingsToggle(label: L("Show filmstrip on launch", zh: "启动时展开照片队列"), isOn: $prefs.value.display.strip)
        }
        SettingsToggle(label: L("Toolbar hints", zh: "显示工具栏提示"), isOn: $prefs.value.display.tooltips)
    }

    @ViewBuilder private var viewing: some View {
        HStack {
            Text(L("Canvas gray", zh: "画布灰度"))
            Slider(value: Binding(get: { Double(prefs.value.display.gray) }, set: { prefs.value.display.gray = Int($0) }), in: 0...255, step: 1)
            RoundedRectangle(cornerRadius: 4).fill(Color(white: Double(prefs.value.display.gray)/255)).frame(width: 38, height: 24)
            Button(L("Default", zh: "默认")) { prefs.value.display.gray = 95 }
        }
        SettingsToggle(label: L("Keep zoom when switching photos", zh: "切换照片时保持缩放比例"), isOn: $prefs.value.display.keepZoom)
        if prefs.value.display.keepZoom {
            SettingsToggle(label: L("Keep viewing position", zh: "同时保持画面查看位置"), isOn: $prefs.value.display.keepCenter)
        }
        SettingsToggle(label: L("Reverse wheel zoom", zh: "反转滚轮缩放方向"), isOn: $prefs.value.display.reverseWheel)
        SettingsToggle(label: L("Show file information", zh: "在画布显示文件名与尺寸"), isOn: $prefs.value.display.info)
        SettingsToggle(label: L("Processing indicator", zh: "显示居中处理提示"), isOn: $prefs.value.display.hud)
        if prefs.value.display.hud {
            SettingsToggle(label: L("Also while adjusting exposure", zh: "调整曝光时也显示"), isOn: $prefs.value.display.exposureHUD)
        }
    }

    @ViewBuilder private var projects: some View {
        choice(L("Recent projects", zh: "最近项目排序"), $prefs.value.imports.order,
               [L("Recently edited", zh: "最近编辑"), L("Created", zh: "创建时间"), L("Name", zh: "项目名称")])
        SettingsToggle(label: L("Use latest edit for automatic cover", zh: "自动封面优先使用最近编辑的照片"), isOn: $prefs.value.imports.latestCover)
        SettingsToggle(label: L("Open at first visible photo", zh: "打开项目时回到第一张可见照片"), isOn: $prefs.value.imports.first)
        choice(L("Autosave after editing", zh: "停止操作后自动保存"), $prefs.value.imports.seconds,
               [L("Auto", zh: "自动"),"5 s","15 s","30 s"], [0,5,15,30])
        note(L("Switching photos or closing a project saves immediately.", zh: "切换照片、关闭项目或退出时立即保存。"))
        if let date = session.lastProjectSave { Text(L("Last saved", zh: "上次保存") + "  " + date.formatted()).font(.callout) }
    }

    @ViewBuilder private var imports: some View {
        Picker(L("New project order", zh: "新项目照片排序"), selection: $prefs.value.imports.queue) {
            Text(L("Filename ↑", zh: "文件名升序")).tag(FilmstripSort.fileName)
            Text(L("Filename ↓", zh: "文件名降序")).tag(FilmstripSort.fileNameDescending)
            Text(L("Import order", zh: "导入顺序")).tag(FilmstripSort.manual)
        }
        SettingsToggle(label: L("Include subfolders", zh: "导入文件夹时包含子文件夹"), isOn: $prefs.value.imports.recursive)
        SettingsToggle(label: L("Notify on skipped duplicates", zh: "跳过重复照片时提示"), isOn: $prefs.value.imports.warnDuplicate)
        SettingsToggle(label: L("Open imported photo automatically", zh: "导入时自动打开照片"), isOn: $prefs.value.imports.selectNew)
        SettingsToggle(label: L("Warn about missing originals", zh: "原片丢失时提示"), isOn: $prefs.value.imports.warnMissing)
        note(L("Drop on Home to create a project. Drop in the editor to append. Multiple selections are kept.", zh: "在首页拖入新建项目，在编辑器拖入追加照片。批量追加或多选时保留当前照片。"))
    }

    @ViewBuilder private var editing: some View {
        let catalog = StockCatalog.shared
        Picker(L("Input", zh: "输入模式"), selection: $prefs.value.editing.simulate) {
            Text(L("Direct exposure", zh: "原始曝光直通")).tag(false)
            Text(L("Simulate capture", zh: "模拟二次曝光")).tag(true)
        }
        Picker(L("Film", zh: "默认胶片"), selection: $prefs.value.editing.film) {
            ForEach(catalog.films) { Text($0.name).tag($0.id) }
        }.onChange(of: prefs.value.editing.film) { _, film in
            if catalog.stock(film)?.isPositive == true || !catalog.canPrint(film: film, on: prefs.value.editing.paper) { prefs.value.editing.paper = "" }
        }
        if catalog.stock(prefs.value.editing.film)?.isPositive != true {
            Picker(L("Paper", zh: "默认相纸"), selection: $prefs.value.editing.paper) {
                Text(L("Automatic", zh: "自动匹配")).tag("")
                ForEach(catalog.papers.filter { catalog.canPrint(film: prefs.value.editing.film, on: $0.id) }) {
                    Text($0.name).tag($0.id)
                }
            }
        }
        Picker(L("Apply preset", zh: "自动应用预设"), selection: $prefs.value.editing.preset) {
            Text(L("None", zh: "无")).tag(UUID?.none)
            ForEach(session.developPresets) { Text($0.name).tag(Optional($0.id)) }
            if let id = prefs.value.editing.preset, !session.developPresets.contains(where: { $0.id == id }) {
                Text(L("Missing · skipped", zh: "预设已丢失，将跳过")).tag(Optional(id))
            }
        }
        note(L("Only for new photos without saved edits. Included preset values take priority.", zh: "只应用于新导入且没有编辑记录的照片。预设中勾选的参数优先。"))
        Divider()
        SettingsToggle(label: L("Keep current editing tab", zh: "切换照片时保留编辑面板"), isOn: $prefs.value.editing.rememberPanel)
    }

    @ViewBuilder private var presets: some View {
        SettingsToggle(label: L("Large previews", zh: "使用单列大预览图"), isOn: $prefs.value.largePreviews)
        Picker("", selection: $scope) {
            Text(L("New preset", zh: "保存预设")).tag(0)
            Text(L("Sync", zh: "同步照片")).tag(1)
        }.labelsHidden().pickerStyle(.segmented)
        AdjustmentScope(title: L("Default selection", zh: "默认勾选范围"), selectedItems:
            scope == 0 ? $prefs.value.presetItems : $prefs.value.syncItems).id(scope)
        note(L("Existing presets are unchanged. Change the selection again when saving or syncing.", zh: "两套范围独立保存，不修改已有预设。实际保存或同步时仍可临时调整。"))
        HStack {
            Button(L("Import presets…", zh: "导入预设…")) {
                let panel = NSOpenPanel()
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do {
                    let count = try session.importDevelopPresets(Data(contentsOf: url))
                    message = L("Imported \(count) presets", zh: "已导入 \(count) 个预设")
                } catch { message = error.localizedDescription }
            }
            Button(L("Export all…", zh: "导出全部预设…")) {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "FrameMatter-presets.json"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do {
                    try Exporter.validateDocument(url, kind: .presets, session: session)
                    try JSONEncoder().encode(session.developPresets).write(to: url, options: .atomic)
                    message = url.path
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                catch { message = Exporter.outputMessage(error) }
            }.disabled(session.developPresets.isEmpty)
        }
    }

    private func choose(_ binding: Binding<String>) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if panel.runModal() == .OK, let url = panel.url { binding.wrappedValue = url.path }
    }

    @ViewBuilder private var output: some View {
        Picker(L("Default recipe", zh: "打开导出页时选择"), selection: $prefs.value.output.recipe) {
            Text(L("Last used", zh: "上次使用的配方")).tag(UUID?.none)
            ForEach(recipes) { Text($0.name).tag(Optional($0.id)) }
            if let id = prefs.value.output.recipe, !recipes.contains(where: { $0.id == id }) {
                Text(L("Missing · use first", zh: "已删除，使用首个配方")).tag(Optional(id))
            }
        }
        choice(L("New recipe location", zh: "新配方导出位置"), $prefs.value.output.location,
               [L("Subfolder", zh: "原片子目录"), L("Beside original", zh: "原片所在目录"), L("Custom", zh: "指定目录"), L("Ask before export", zh: "每次导出前询问")])
        if prefs.value.output.location == 0 {
            TextField(L("Subfolder", zh: "子目录名称"), text: $prefs.value.output.folder).textFieldStyle(.roundedBorder)
            if !WorkflowOptions.validFolder(prefs.value.output.folder) { note(L("Invalid name. Using _prints.", zh: "目录名称无效，将使用 _prints。")) }
        } else if prefs.value.output.location == 2 {
            Button(L("Choose folder…", zh: "选择目录…")) { choose($folder) }
            note(folder.isEmpty ? L("Choose a folder first.", zh: "请先选择目录。") : folder)
        }
        Picker(L("New recipe conflicts", zh: "新配方遇到同名文件"), selection: $prefs.value.output.conflict) {
            Text(L("Add suffix", zh: "自动编号")).tag(ExistingFilePolicy.addSuffix)
            Text(L("Skip", zh: "跳过")).tag(ExistingFilePolicy.skip)
            Text(L("Overwrite", zh: "覆盖")).tag(ExistingFilePolicy.overwrite)
        }
        note(L("Existing recipes keep their folders and conflict rules. Ask applies to every run.", zh: "已有配方沿用各自的目录和重名规则。“每次询问”对所有手动导出生效。"))
        SettingsToggle(label: L("Ask on filename conflicts", zh: "手动导出遇到同名文件时询问"), isOn: $prefs.value.output.askConflict)
        SettingsToggle(label: L("Reveal completed files", zh: "完成后在访达中显示"), isOn: $prefs.value.output.reveal)
        SettingsToggle(label: L("Stop on first error", zh: "遇到错误时停止批量导出"), isOn: $prefs.value.output.stop)
    }

    @ViewBuilder private var metadata: some View {
        SettingsToggle(label: L("Keep EXIF", zh: "保留相机 EXIF"), isOn: $prefs.value.output.exif)
        SettingsToggle(label: L("Keep capture time", zh: "保留拍摄时间"), isOn: $prefs.value.output.date)
        SettingsToggle(label: L("Keep GPS", zh: "保留 GPS 信息"), isOn: $prefs.value.output.gps)
        SettingsToggle(label: L("Keep copyright", zh: "保留版权与作者信息"), isOn: $prefs.value.output.rights)
        note(L("Applies to JPEG, PNG and TIFF files. Descriptions and place names may still identify locations.", zh: "适用于 JPEG、PNG 和 TIFF 文件。关闭 GPS 后，文字描述和地名仍可能包含位置信息。"))
    }

    @ViewBuilder private var cacheLocation: some View {
        note(cache.isEmpty ? L("System default", zh: "系统默认目录") : cache + "/FrameMatter-Cache/store")
        HStack {
            Button(L("Choose…", zh: "选择目录…")) { choose($cache) }
            if !cache.isEmpty { Button(L("Use default", zh: "使用默认目录")) { cache = "" } }
        }
        note(L("Takes effect on restart. Cache rebuilds on demand. The old folder is kept. Unavailable volumes fall back to local cache.", zh: "下次启动生效。新缓存按需重建，旧目录保留。外置磁盘不可用时使用本地缓存。"))
    }
}
