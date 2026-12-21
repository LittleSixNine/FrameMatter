import SwiftUI

struct EditorShortcut: Identifiable, Sendable {
    let id, en, zh, original: String
    init(_ id: String, _ en: String, _ zh: String, _ original: String) {
        self.id = id; self.en = en; self.zh = zh; self.original = original
    }
    @MainActor var title: String { L(en, zh: zh) }
    static let commands: [Self] = [
        .init("newProject", "New Project…", "新建项目…", "⌘N"),
        .init("home", "All Projects", "返回项目列表", "⇧⌘P"),
        .init("add", "Add Photos…", "添加照片…", "⌘O"),
        .init("export", "Export…", "导出…", "⌘E"),
        .init("zoomIn", "Zoom In", "放大", "⌘+"),
        .init("zoomOut", "Zoom Out", "缩小", "⌘-"),
        .init("fit", "Zoom to Fit", "适合窗口", ","),
        .init("actual", "Zoom to 100 %", "缩放到 100%", "."),
        .init("inspector", "Toggle Inspector", "显示／隐藏侧栏", "⌘B"),
        .init("strip", "Toggle Filmstrip", "显示／隐藏胶片条", "⇧⌘F"),
        .init("bypass", "Bypass adjustments", "暂时停用调整", "⇧⌘B"),
        .init("compare", "Before / after", "原图与效果对比", "Y"),
        .init("restart", "Restart Render Service", "重新启动渲染引擎", "⌥⌘R"),
        .init("pair", "New Half-Frame Pair", "新建半格拼接", "⌘J"),
        .init("linear", "Add Linear Gradient", "添加线性渐变", "⇧M"),
        .init("radial", "Add Radial Gradient", "添加径向渐变", "⌥⇧M"),
        .init("overlay", "Show Mask Overlay", "显示蒙版叠加", "⇧O"),
        .init("left", "Rotate Left", "向左旋转", "⌥⌘["),
        .init("right", "Rotate Right", "向右旋转", "⌥⌘]"),
        .init("select", "Select", "选择", "V"),
        .init("hand", "Hand", "抓手", "H"),
        .init("crop", "Crop", "裁剪", "C")
    ]
    static let modifiers = ["","⇧","⌘","⇧⌘","⌥⌘","⌥⇧","⌥⇧⌘","⌃⌘","⌃⇧⌘"]
    static let keys = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789,.-+[]".map { String($0) }
    static func valid(_ choices: [String:String]) -> Bool {
        guard Set(choices.keys).isSubset(of: Set(commands.map(\.id))) else { return false }
        var used: Set<String> = ["Z","⌘Z","⇧⌘Z","⌘A","⌘C","⌘V","⌘X","⌘Q","⌘W","⌘M","⌘H","⌘,","⌘F","⌘T","⌘S","⌘P","⌥⌘H","⌥⌘W","⇧⌘S"]
        for item in commands {
            let code = choices[item.id] ?? item.original
            guard keys.contains(String(code.suffix(1))), modifiers.contains(String(code.dropLast())),
                  used.insert(code).inserted else { return false }
        }
        return true
    }

    @MainActor static func binding(_ id: String) -> KeyboardShortcut? {
        guard let code = WorkflowPreferences.shared.value.shortcuts[id] ?? commands.first(where: { $0.id == id })?.original,
              let letter = code.lowercased().last else { return nil }
        var flags: EventModifiers = []
        if code.contains("⌘") { flags.insert(.command) }
        if code.contains("⇧") { flags.insert(.shift) }
        if code.contains("⌥") { flags.insert(.option) }
        if code.contains("⌃") { flags.insert(.control) }
        return KeyboardShortcut(KeyEquivalent(letter), modifiers: flags)
    }
}

struct ShortcutPreferences: View {
    @Bindable var prefs = WorkflowPreferences.shared
    @State private var filter = ""
    @State private var editing: EditorShortcut?
    @State private var flags = ""
    @State private var key = "A"
    @State private var message = ""

    private func candidate(_ item: EditorShortcut) -> [String:String] {
        var value = prefs.value.shortcuts
        value[item.id] = flags + key
        return value
    }

    var body: some View {
        SettingsGroup(L("Editor commands", zh: "编辑器命令")) {
            TextField(L("Find a command or key", zh: "搜索命令或快捷键"), text: $filter).textFieldStyle(.roundedBorder)
            HStack {
                Button(L("Import…", zh: "导入快捷键…")) {
                    let panel = NSOpenPanel()
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do {
                        let choices = try JSONDecoder().decode([String:String].self, from: Data(contentsOf: url))
                        guard EditorShortcut.valid(choices) else { throw CocoaError(.fileReadCorruptFile) }
                        prefs.value.shortcuts = choices
                        message = L("Imported.", zh: "快捷键已导入。")
                    } catch { message = L("Invalid file or conflicting keys.", zh: "文件无效或存在按键冲突。") }
                }
                Button(L("Export…", zh: "导出快捷键…")) {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "FrameMatter-shortcuts.json"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do { try JSONEncoder().encode(prefs.value.shortcuts).write(to: url, options: .atomic); message = "" }
                    catch { message = error.localizedDescription }
                }
                Text(message).font(.callout)
            }
            ForEach(EditorShortcut.commands) { item in
                let code = prefs.value.shortcuts[item.id] ?? item.original
                if filter.isEmpty || (item.title + code + (item.id == "add" ? "导入" : "")).localizedCaseInsensitiveContains(filter) {
                    HStack {
                        Text(item.title)
                        Spacer()
                        Button(code) {
                            flags = String(code.dropLast())
                            key = String(code.suffix(1))
                            editing = item
                        }.monospaced().accessibilityLabel(item.title + " " + code)
                    }.frame(minHeight: 28)
                    Divider()
                }
            }
            Text(L("Fixed · Settings ⌘,   Undo ⌘Z   Redo ⇧⌘Z   All ⌘A   Original Space   Previous/next ← →",
                   zh: "固定按键　设置 ⌘,　撤销 ⌘Z　重做 ⇧⌘Z　全选 ⌘A　查看原图 空格　切换照片 ← →"))
                .font(.system(size: 13)).foregroundStyle(.secondary)
        }.sheet(item: $editing) { item in
            VStack(alignment: .leading, spacing: 16) {
                Text(item.title).font(.headline)
                HStack {
                    Picker(L("Modifiers", zh: "组合键"), selection: $flags) {
                        ForEach(EditorShortcut.modifiers, id: \.self) { Text($0.isEmpty ? "—" : $0).tag($0) }
                    }
                    Picker(L("Key", zh: "按键"), selection: $key) {
                        ForEach(EditorShortcut.keys, id: \.self) { Text($0) }
                    }
                }
                let proposed = candidate(item)
                let valid = EditorShortcut.valid(proposed)
                if !valid { Text(L("In use or reserved.", zh: "该组合已被占用或为保留按键。")).foregroundStyle(Theme.accent) }
                HStack {
                    Button(L("Default", zh: "默认")) { flags = String(item.original.dropLast()); key = String(item.original.suffix(1)) }
                    Spacer()
                    Button(L("Cancel", zh: "取消")) { editing = nil }.keyboardShortcut(.cancelAction)
                    Button(L("Save", zh: "保存")) { prefs.value.shortcuts = proposed; editing = nil }
                        .disabled(!valid).keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width: 380)
        }
    }
}
