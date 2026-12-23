// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

//  SettingsWindow.swift — FrameMatter ▸ Settings… (⌘,).
import AppKit
import SwiftUI

struct SettingsWindow: View {
    @Bindable var session: Session
    /// The observable the RFC-016 work put the settings on. Read directly
    /// rather than copied into `@State`: a copy is a second source of truth,
    /// and the whole point of §8.5 is that there is one.
    private var diagnostics: Diagnostics { Diagnostics.shared }

    @State private var bundleResult: String?
    @State private var savingBundle = false
    @Bindable private var updates = AppUpdates.shared
    @AppStorage(Session.decoupleEffectsKey) private var decoupleEffects = false
    @AppStorage(Session.cropRecalcKey) private var cropRecalc = false
    @AppStorage("ui2.skipQueueRemovalConfirmation") private var skipRemoval = false
    @AppStorage(Session.uiKey + "settingsPage") private var page: SettingsPage = .general
    @Environment(\.openWindow) private var openWindow
    @State private var query = ""
    @FocusState private var searching: Bool
    @State private var target: PreferenceSection?
    @State private var pending: SettingsAction?
    @State private var positions: [SettingsPage: ScrollPosition] = [:]
    @AppStorage(PresetCardDisk.preference) private var cardLimit = PresetCardDisk.defaultGB
    @State private var cardUsage: (used: UInt64, cap: UInt64)?
    @State private var cacheMessage: String?
    @State private var clearing = false

    private var results: [PreferenceSection] {
        PreferenceSection.allCases.filter { $0.matches(query) }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(page.title).font(.system(size: 22, weight: .semibold))
                    .padding(.horizontal, 28).padding(.top, 23).padding(.bottom, 8)
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            ForEach(page.sections, id: \.self) { item in
                                section(item)
                                    .overlay {
                                        if target == item {
                                            RoundedRectangle(cornerRadius: 12).stroke(Theme.accent, lineWidth: 1.5)
                                                .padding(-5).allowsHitTesting(false)
                                        }
                                    }
                                    .id(item)
                            }
                            if page != .about {
                                HStack {
                                    Spacer()
                                    Button(L("Restore page defaults…", zh: "恢复本页默认设置…")) {
                                        pending = .reset(page)
                                    }
                                }
                            }
                        }
                        .scrollTargetLayout()
                        .padding(.horizontal, 28).padding(.vertical, 18)
                    }
                    .scrollPosition(Binding(get: { [page] in positions[page] ?? ScrollPosition(edge: .top) },
                                            set: { [page] in positions[page] = $0 }))
                    .task(id: target) {
                        guard let item = target, item.page == page else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        reader.scrollTo(item, anchor: UnitPoint(x: 0.5, y: 0.04))
                        try? await Task.sleep(for: .seconds(1.6))
                        if !Task.isCancelled { withAnimation { target = nil } }
                    }
                }
                .id(page)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 780, idealWidth: Theme.Metric.Settings.width, minHeight: 580, idealHeight: Theme.Metric.Settings.height)
        .font(.system(size: 14)).foregroundStyle(Theme.text)
        .background(Color(white: 0.13)).preferredColorScheme(.dark)
        .tint(Theme.accent)
        .background {
            Button("Find") { searching = true }
                .keyboardShortcut("f").opacity(0).accessibilityHidden(true)
        }
        .onChange(of: WorkflowPreferences.shared.value.syncItems) { _, items in session.syncItems = items }
        .task(id: page) {
            guard page == .memory else { return }
            while !Task.isCancelled {
                diagnostics.refreshMemory()
                session.refreshDiskCacheUsage()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .alert(pending?.title ?? "", isPresented: Binding(get: { pending != nil },
               set: { if !$0 { pending = nil } }), presenting: pending) { action in
            Button(L("Cancel", zh: "取消"), role: .cancel) {}
            Button(action.confirm, role: .destructive) { perform(action) }
        } message: { action in
            Text(action.detail)
        }
    }

    private var sidebar: some View {
        VStack(spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                let searchTitle = L("Search settings", zh: "搜索设置")
                TextField(searchTitle, text: $query, prompt: Text(searchTitle).foregroundColor(Theme.secondaryText))
                    .textFieldStyle(.plain).focused($searching)
                    .onSubmit { if let first = results.first { select(first.page, first) } }
                    .onExitCommand { query = ""; searching = false }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel(L("Clear", zh: "清除"))
                }
            }
            .padding(9).background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 8))
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if query.isEmpty {
                        ForEach(SettingsPage.allCases) { item in
                            if item == .memory || item == .agents { Divider().padding(.vertical, 9) }
                            navButton(item, nil)
                        }
                    } else {
                        if results.isEmpty { Text(L("No results", zh: "未找到相关设置")).foregroundStyle(.secondary) }
                        ForEach(results, id: \.self) { navButton($0.page, $0) }
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.top, 20)
        .frame(width: Theme.Metric.Settings.sidebar).background(.black.opacity(0.15))
    }

    private func select(_ destination: SettingsPage, _ item: PreferenceSection?) {
        searching = false
        query = ""
        page = destination
        target = item
    }

    private func navButton(_ item: SettingsPage, _ result: PreferenceSection?) -> some View {
        let selected = item == page && result == nil
        return Button { select(item, result ?? (item == .general && updates.badge ? .updates : nil)) } label: {
            HStack(spacing: 10) {
                Image(systemName: item.symbol).frame(width: 20)
                    .overlay(alignment: .topTrailing) {
                        if item == .general && (result == nil || result == .updates) && updates.badge {
                            UpdateDot().offset(x: 2, y: -3)
                        }
                    }
                    .foregroundStyle(selected ? Theme.accent : Theme.secondaryText)
                VStack(alignment: .leading, spacing: 7) {
                    Text(result?.title ?? item.title).fontWeight(selected ? .semibold : .regular)
                    if result != nil { Text(item.title).font(.system(size: 12)).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 10)
            .background(.white.opacity(selected ? 0.105 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func section(_ item: PreferenceSection) -> some View {
        switch item {
        case .layout, .viewing, .projects, .imports, .editing, .presets, .output, .metadata, .cacheLocation:
            WorkflowSettings(session: session, item: item)
        case .shortcuts: ShortcutPreferences()
        case .storage, .backup, .transfer: StoragePreferences(session: session, section: item)
        case .startup:
            SettingsGroup(item.title) {
                if let library = session.projects {
                    SettingsToggle(label: L("Reopen last project at launch", zh: "启动时继续上次项目"),
                                   isOn: Binding(get: { library.resume }, set: { library.resume = $0 }))
                    Divider()
                }
                SettingsToggle(label: L("Confirm removal from queue", zh: "从队列移除照片前询问"),
                               isOn: Binding(get: { !skipRemoval }, set: { skipRemoval = !$0 }))
                caption(L("Removing a photo keeps the original on disk.", zh: "移除照片会保留硬盘上的原片。"))
            }
        case .language: languageSection
        case .appearance: appearanceSection
        case .preview: previewSection
        case .blue: blueSection
        case .effects: effectsSection
        case .memory: memorySection
        case .disk: diskCacheSection
        case .diagnostics: diagnosticsSection
        case .logs: logsSection
        case .bundle: bundleSection
        case .machine: machineSection
        case .updates: updateSection
        case .related: relatedToolsSection
        case .covers: FilmArtworkSettingsPage()
        case .agents: AgentsSettingsPage()
        case .about:
            SettingsGroup("FrameMatter") {
                HStack {
                    Text("Build \(Diagnostics.bundleInfo.build)")
                    Spacer()
                    Button(L("About & licenses…", zh: "关于与开源许可…")) { openWindow(id: "about") }
                }
            }
        }
    }

    private func perform(_ action: SettingsAction) {
        switch action {
        case .cache:
            clearing = true
            cacheMessage = nil
            Task {
                defer { clearing = false }
                do {
                    var released = try await session.clearDiskCacheNow()
                    released += try await PresetCardDisk.shared.clear()
                    cardUsage = try await PresetCardDisk.shared.usage(limit: cardLimit)
                    cacheMessage = L("Cleared \(bytes(released))", zh: "已清理 \(bytes(released)) 缓存")
                } catch { cacheMessage = error.localizedDescription }
            }
        case .logs: diagnostics.clearLogsNow()
        case .layout: SectionLayoutStore.resetAllLayout()
        case .reset(let item):
            let prefs = WorkflowPreferences.shared
            switch item {
            case .projects: prefs.value.imports = .init()
            case .presets:
                prefs.value.largePreviews = false
                prefs.value.presetItems = PresetItem.style
                prefs.value.syncItems = WorkflowOptions().syncItems
                session.syncItems = prefs.value.syncItems
            case .export:
                prefs.value.output = WorkflowOptions().output
                UserDefaults.standard.removeObject(forKey: "export.customParent")
                UserDefaults.standard.removeObject(forKey: "export.lastRecipe")
            case .storage: UserDefaults.standard.removeObject(forKey: "projects.automaticCopies")
            case .shortcuts: prefs.value.shortcuts = [:]
            case .general:
                session.projects?.resume = false
                skipRemoval = false
                updates.skip(0)
                updates.automatic = true
                Localization.shared.language = .system
            case .appearance:
                prefs.value.display = .init()
                session.filmstripCollapsed = false
                session.rightCollapsed = false
                SectionLayoutStore.resetAllLayout()
                InterfaceScaleStore.shared.scale = .defaultValue
            case .rendering:
                decoupleEffects = false
                prefs.value.editing = .init()
                if cropRecalc { prefs.value.editing.mapCrop = false }
                if session.diBlueCompensation { prefs.value.editing.blue = false }
            case .memory:
                UserDefaults.standard.removeObject(forKey: "cache.customParent")
                session.fastStockPreview = false
                session.setPreviewLongEdge(Session.defaultPreviewEdge)
                diagnostics.memoryReserveMegabytes = Diagnostics.defaultMemoryReserveMB
                diagnostics.memoryCapMegabytes = Diagnostics.defaultMemoryCapMB
                diagnostics.allowOverReserve = false
                diagnostics.diskCacheCapMegabytes = Diagnostics.defaultDiskCacheCapMB
                cardLimit = PresetCardDisk.defaultGB
                Task { _ = try? await PresetCardDisk.shared.usage(limit: cardLimit) }
            case .diagnostics:
                diagnostics.includeFileNamesInBundle = false
                diagnostics.perNodeGPUTimings = false
                diagnostics.level = .normal
                diagnostics.writeExportJobLog = false
                diagnostics.retentionDays = LogRetention.default.days
                diagnostics.retentionMegabytes = 100
                diagnostics.retentionFiles = LogRetention.default.maxFiles
                diagnostics.logDirectory = Diagnostics.defaultLogDirectory
            case .agents:
                UserDefaults.standard.set(false, forKey: AgentAccess.key)
                UserDefaults.standard.removeObject(forKey: AgentAccess.denyEdits)
                UserDefaults.standard.removeObject(forKey: AgentAccess.denyExports)
            case .covers:
                UserDefaults.standard.removeObject(forKey: "filmArtwork.choices")
                UserDefaults.standard.removeObject(forKey: "filmArtwork.alternate")
            case .about: break
            }
        }
    }


    private var languageSection: some View {
        let active = Localization.shared.resolved
        return SettingsGroup(L(.setLanguage)) {
            VStack(spacing: 8) {
                SettingsMenu(label: L(.setLanguage),
                         options: LanguageSetting.allCases,
                         title: { $0.label(in: active) },
                         selection: Binding(get: { Localization.shared.language },
                                            set: { Localization.shared.language = $0 }))
                caption(L(.setLanguageCaption))
            }
        }
    }

    private var relatedToolsSection: some View {
        SettingsGroup(L("Other photography tools", zh: "其他摄影工具")) {
            HStack(alignment: .top, spacing: 10) {
                Image("PhotoTrail").resizable().scaledToFit()
                    .frame(width: 32, height: 32).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("PhotoTrail", zh: "PhotoTrail · 相迹"))
                        .font(.system(size: 14)).foregroundStyle(Theme.text)
                    Text(L("Photo geotagging, metadata editing and batch renaming.", zh: "用于照片定位、元数据编辑与批量重命名。"))
                        .font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(L("View GitHub project ↗", zh: "查看 GitHub 项目 ↗")) {
                        if let url = URL(string: AboutWindow.photoTrailURL) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link).font(.system(size: 13))
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - appearance

    private var appearanceSection: some View {
        SettingsGroup(L(.setInterface)) {
            VStack(spacing: 8) {
                SettingsMenu(label: L(.setScale),
                         options: InterfaceScale.allCases,
                         title: { $0.label },
                         selection: Binding(get: { InterfaceScaleStore.shared.scale },
                                            set: { InterfaceScaleStore.shared.scale = $0 }))
                caption(L("Scales the editor and export page immediately.", zh: "立即调整编辑器和导出页面的字号。设置窗口保持当前字号。"))
                HStack {
                    Button(L(.setResetLayout)) { pending = .layout }
                        .buttonStyle(.bordered).font(.system(size: 13))
                    Spacer(minLength: 0)
                }
                caption(L(.setResetLayoutCaption))
            }
        }
    }

    private var previewSection: some View {
        SettingsGroup(L("Preview", zh: "预览")) {
            VStack(spacing: 8) {
                SettingsMenu(label: L("Preview", zh: "预览"), options: Session.previewEdgeChoices,
                         title: { [1080: L("Fast", zh: "流畅"), 1920: L("Balanced", zh: "均衡"), 2560: L("High", zh: "高清"), 3840: L("Ultra", zh: "超高清")][$0, default: ""] + " · \($0) px" },
                         selection: Binding(get: { session.previewLongEdge },
                                            set: { session.setPreviewLongEdge($0) }))
                caption(L("Edits use this preview until full resolution is ready. Export size is unchanged.", zh: "调整时先显示预览，完成后更新为完整分辨率。不影响导出尺寸。"))
                SettingsToggle(label: L("Fast stock preview", zh: "快速相纸预览"), isOn: $session.fastStockPreview)
                caption(L("Preview a new paper using the existing negative while the final print renders.", zh: "切换相纸时先用当前底片快速预览，减少等待。"))
            }
        }

    }
    private var blueSection: some View {
        SettingsGroup(L("Digital Intermediate", zh: "数字中间片")) {
            VStack(spacing: 8) {
                SettingsToggle(label: L("Blue compensation", zh: "蓝紫色偏移修正"),
                          isOn: Binding(get: { WorkflowPreferences.shared.value.editing.blue ?? session.diBlueCompensation },
                                        set: { WorkflowPreferences.shared.value.editing.blue = $0 }))
                caption(L("Corrects saturated blues that shift toward violet in the digital intermediate. New imports only.", zh: "修正数字中间片中高饱和蓝色偏紫的问题。仅影响新导入的照片。"))
            }
        }

    }
    private var effectsSection: some View {
        SettingsGroup(L("Film effects", zh: "胶片效果")) {
            VStack(spacing: 8) {
                SettingsToggle(label: L("Crop re-maps the frame", zh: "裁剪后重新计算颗粒与光晕"),
                          isOn: Binding(get: { WorkflowPreferences.shared.value.editing.mapCrop ?? cropRecalc },
                                        set: { WorkflowPreferences.shared.value.editing.mapCrop = $0 }))
                caption(L("Off keeps grain size unchanged. When on, tighter crops produce coarser grain and wider halation. New imports only.", zh: "关闭时保留颗粒大小。开启后，裁剪越多，颗粒越粗、光晕越宽。仅影响新导入的照片。"))
                SettingsToggle(label: L("Decouple effects", zh: "显示高级胶片效果控制"), isOn: $decoupleEffects)
                caption(L("Show halation, scatter, DIR and glare sliders. Hiding them keeps photo settings.", zh: "显示光晕、散射、DIR 耦合剂和耀光强度滑块。隐藏后保留已有调整。"))
            }
        }
    }

    // MARK: - diagnostics

    private var diagnosticsSection: some View {
        // Read once, outside the pill's title closure, for the reason
        // `languageSection` gives.
        let chinese = Localization.shared.resolved == .simplifiedChinese
        return SettingsGroup(L("Diagnostics", zh: "诊断")) {
            VStack(spacing: 8) {
                SettingsMenu(label: L("Log level", zh: "日志级别"), options: LogLevelSetting.allCases,
                         title: { [chinese] in chinese ? Self.logLevelZH[$0.label] ?? $0.label : $0.label },
                         selection: Binding(get: { diagnostics.level },
                                            set: { diagnostics.level = $0 }))
                caption(L(diagnostics.level.detail, zh: Self.zh[diagnostics.level.detail] ?? ""))
                SettingsToggle(label: L("Per-node GPU timings", zh: "逐节点 GPU 计时"),
                          isOn: Binding(get: { diagnostics.perNodeGPUTimings },
                                        set: { diagnostics.perNodeGPUTimings = $0 }))
                // Visible, not hover help. RFC-016 §5.2 is specific: "the
                // Settings toggle must say so in the same sentence". A
                // tooltip is not the toggle saying so — it is the toggle
                // saying so to whoever already suspected there was
                // something to hover over.
                caption(L(Diagnostics.perNodeTimingsNote, zh: Self.zh[Diagnostics.perNodeTimingsNote] ?? ""))
                SettingsToggle(label: L("Write a job log beside exports", zh: "在导出文件旁写入任务日志"),
                          isOn: Binding(get: { diagnostics.writeExportJobLog },
                                        set: { diagnostics.writeExportJobLog = $0 }))
                caption(L(Diagnostics.exportJobLogNote, zh: Self.zh[Diagnostics.exportJobLogNote] ?? ""))
            }
        }
    }

    // MARK: - memory

    /// §6's live readout, and §11.5's override in the one place it can be
    /// taken back. The override is a *standing* permission — granting it from
    /// a warning is easy and forgetting it was granted is easier, so this is
    /// where it is visible and revocable.
    private var memorySection: some View {
        SettingsGroup(L("Memory", zh: "内存")) {
            VStack(alignment: .leading, spacing: 7) {
                if let m = diagnostics.memory {
                    readout(L("Footprint", zh: "应用总占用"), bytes(m.footprintBytes))
                    readout(L("Session peak", zh: "本次峰值"), bytes(m.peakBytes))
                    readout(L("Free", zh: "系统可用"), bytes(m.freeBytes))
                } else {
                    readout(L("Footprint", zh: "应用总占用"), L("not sampled yet", zh: "尚未采样"))
                }
                Divider().overlay(Theme.plotGrid).padding(.vertical, 4)
                // A setting, not a readout — so it lives outside the
                // `memory` branch above. Inside it, the control would
                // disappear until the first sample landed, which is
                // exactly when someone setting up a small machine would
                // go looking for it.
                intRow(L("Reserve", zh: "为其他应用预留"), diagnostics.memoryReserveMegabytes, "GB",
                       Diagnostics.memoryReserveRange, inGB: true) {
                    diagnostics.memoryReserveMegabytes = $0
                }
                caption(L("Warn when an edit may use this reserve. You can still continue.", zh: Self.zh[Diagnostics.memoryReserveNote] ?? ""))
                intRow(L("Working-set cap", zh: "缓存与临时内存上限"),
                       diagnostics.memoryCapIsUnlimited
                           ? Diagnostics.defaultMemoryCapMB
                           : diagnostics.memoryCapMegabytes,
                       "GB", Diagnostics.memoryCapRange, inGB: true) {
                    diagnostics.memoryCapMegabytes = $0
                }
                .disabled(diagnostics.memoryCapIsUnlimited)
                SettingsToggle(label: L("Unlimited", zh: "不限制"),
                          isOn: Binding(get: { diagnostics.memoryCapIsUnlimited },
                                        set: { diagnostics.memoryCapIsUnlimited = $0 }))
                caption(L("Applies to caches and temporary buffers. The open photo stays in memory and total use can be higher.", zh: Self.zh[Diagnostics.memoryCapNote] ?? ""))
                Divider().overlay(Theme.plotGrid).padding(.vertical, 4)
                readout(L("Held by FrameMatter", zh: "缓存与缓冲区占用"),
                        bytes(UInt64(max(0, diagnostics.arena.totalBytes))),
                        help: arenaBreakdown())
                readout(L("Evictable", zh: "可释放"),
                        bytes(UInt64(max(0, diagnostics.arena.evictableBytes))))
                Divider().overlay(Theme.plotGrid).padding(.vertical, 4)
                SettingsToggle(label: L("Allow exceeding the reserve", zh: "跳过预留内存不足提醒"),
                          isOn: Binding(get: { diagnostics.allowOverReserve },
                                        set: { diagnostics.allowOverReserve = $0 }))
                caption(L("Turn off to show the warning again.", zh: "关闭此项可恢复内存不足提醒。"))
            }
        }
    }

    // MARK: - disk cache

    private var diskCacheSection: some View {
        SettingsGroup(L("Disk cache", zh: "磁盘缓存")) {
            VStack(alignment: .leading, spacing: 7) {
                if session.hasDiskCache {
                    readout(L("In use", zh: "已用"), "\(bytes(session.diskCacheBytes))" + L(" of ", zh: " / ")
                                      + "\(bytes(diagnostics.diskCacheCapBytes))")
                } else {
                    readout(L("In use", zh: "已用"), L("the cache could not be opened", zh: "无法打开缓存"))
                }
                if session.hasDiskCache {
                    ProgressView(value: min(1, Double(session.diskCacheBytes) / Double(max(1, diagnostics.diskCacheCapBytes))))
                }
                intRow(L("Limit", zh: "上限"), diagnostics.diskCacheCapMegabytes / 1_000, "GB",
                       Diagnostics.diskCacheCapGigabyteRange) {
                    diagnostics.diskCacheCapMegabytes = $0 * 1_000
                }
                caption(L("Speeds up reopening photos. Cleared entries rebuild on demand. Originals and edits are kept.", zh: Self.zh[Diagnostics.diskCacheCapNote] ?? ""))
                Divider().overlay(Theme.plotGrid).padding(.vertical, 4)
                intRow(L("Preset preview limit", zh: "预设预览上限"), cardLimit, "GB", PresetCardDisk.range) {
                    cardLimit = $0
                }
                .task(id: cardLimit) {
                    let usage = try? await PresetCardDisk.shared.usage(limit: cardLimit)
                    if !Task.isCancelled { cardUsage = usage }
                }
                if let cardUsage {
                    readout(L("Preset previews", zh: "预设预览已用"), "\(bytes(cardUsage.used)) / \(bytes(cardUsage.cap))")
                }
                caption(L("Separate budget. Uses space on demand and shrinks when disk space is low.",
                          zh: "预设预览单独计量，按需占用。磁盘剩余空间不足时，实际上限会自动降低。"))
                Divider().overlay(Theme.plotGrid).padding(.vertical, 4)
                labelled(L("Location", zh: "位置")) {
                    Text(Session.diskCacheRoot.path)
                        .font(.system(size: 13)).foregroundStyle(Theme.text)
                        // A path in full, wrapping; never "…/FrameMatter".
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .frame(minHeight: 16)
                        .background(Theme.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                HStack(spacing: 10) {
                    Button(L("Reveal in Finder", zh: "在访达中显示")) {
                        NSWorkspace.shared.activateFileViewerSelecting([Session.diskCacheRoot])
                    }
                    .buttonStyle(.bordered).font(.system(size: 13))
                    Button(L("Empty cache…", zh: "清空缓存…"), role: .destructive) {
                        pending = .cache(session.diskCacheBytes + (cardUsage?.used ?? 0))
                    }
                    .buttonStyle(.bordered).font(.system(size: 13))
                    .disabled(clearing || (session.diskCacheBytes == 0 && (cardUsage?.used ?? 0) == 0))
                    .help(L("Deletes every cached decode, print and preset preview. Nothing of yours is in it.", zh: "删除所有缓存的解码、印放结果与预设预览。其中没有任何你的作品。"))
                    Spacer()
                }
                .padding(.top, 2)
                if let cacheMessage { caption(cacheMessage) }
            }
        }
    }

    // MARK: - logs

    private var logsSection: some View {
        SettingsGroup(L("Logs", zh: "日志")) {
            VStack(spacing: 8) {
                intRow(L("Keep for", zh: "保留时长"), diagnostics.retentionDays, L("days", zh: "天"), 1...365) {
                    diagnostics.retentionDays = $0
                }
                intRow(L("Keep at most", zh: "最多保留"), diagnostics.retentionMegabytes, "MB", 10...10_000) {
                    diagnostics.retentionMegabytes = $0
                }
                intRow(L("Keep at most", zh: "最多保留"), diagnostics.retentionFiles, L("files", zh: "个文件"), 1...500) {
                    diagnostics.retentionFiles = $0
                }
                caption(L("Whichever limit is reached first wins, oldest file first. Cleaning runs at launch, never during a render.", zh: "先达到哪个上限就按哪个清理，最旧的文件先删。清理在启动时进行，不会在渲染时进行。"))
                Divider().overlay(Theme.plotGrid).padding(.vertical, 4)
                labelled(L("Destination", zh: "存放位置")) {
                    Text(diagnostics.logDirectory.path)
                        .font(.system(size: 13)).foregroundStyle(Theme.text)
                        // A path in full, wrapping; never "…/FrameMatter".
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .frame(minHeight: 16)
                        .background(Theme.field, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Button(L("Choose…", zh: "选择…")) { chooseLogDirectory() }
                        .buttonStyle(.bordered).font(.system(size: 13))
                }
                caption(L(Diagnostics.logDirectoryNote, zh: Self.zh[Diagnostics.logDirectoryNote] ?? ""))
                if let f = diagnostics.cleanupFailure { warning(f) }
                if let f = diagnostics.writeFailure { warning(f) }
                HStack(spacing: 10) {
                    Button(L("Reveal in Finder", zh: "在访达中显示")) { diagnostics.revealLogsInFinder() }
                        .buttonStyle(.bordered).font(.system(size: 13))
                    Button(L("Clear logs…", zh: "清空日志…"), role: .destructive) { pending = .logs }
                        .buttonStyle(.bordered).font(.system(size: 13))
                        .help(L("Deletes every log file except this session's.", zh: "删除除本次会话以外的所有日志文件。"))
                    Spacer()
                }
                .padding(.top, 2)
            }
        }
    }

    // MARK: - the bundle

    private var bundleSection: some View {
        SettingsGroup(L("Diagnostic bundle", zh: "诊断包")) {
            VStack(spacing: 8) {
                SettingsToggle(label: L("Include image file names", zh: "包含图像文件名"),
                          isOn: Binding(get: { diagnostics.includeFileNamesInBundle },
                                        set: { diagnostics.includeFileNamesInBundle = $0 }))
                caption(L("Off hides photo names, paths and error details in the bundle.", zh: "关闭时，诊断包会隐藏照片文件名、路径和错误详情。"))
                HStack(spacing: 10) {
                    Button(savingBundle ? L("Saving…", zh: "正在保存…") : L("Save diagnostic bundle…", zh: "保存诊断包…")) { saveBundle() }
                        .buttonStyle(.bordered).font(.system(size: 13))
                        .foregroundStyle(savingBundle ? Theme.secondaryText : Theme.accent)
                        .disabled(savingBundle)
                    Spacer()
                }
                caption(L("Saves logs, settings, version and device information locally without uploading.", zh: "将日志、设置、版本、错误和设备信息保存到本地，不会自动上传。"))
                if let bundleResult { caption(bundleResult) }
            }
        }
    }

    // MARK: - this machine

    /// §1.1 and §1.7, where a person can read them: which engine is actually
    /// running, and whether the last session ended cleanly. The second is the
    /// only place a hang, a jetsam kill or a panic shows up at all — its
    /// evidence is a *missing* record, so if this page did not say so nothing
    /// would.
    private var machineSection: some View {
        SettingsGroup(L("This session", zh: "本次会话")) {
            VStack(alignment: .leading, spacing: 7) {
                readout(L("App", zh: "应用"), "Build \(Diagnostics.bundleInfo.build)")
                readout(L("Engine", zh: "引擎"), diagnostics.engineVersion ?? L("not reported yet", zh: "尚未报告"))
                readout(L("Render core", zh: "渲染核心"), session.renderCore ?? L("not reported yet", zh: "尚未报告"))
                readout(L("Log file", zh: "日志文件"), diagnostics.currentLogFile?.lastPathComponent ?? L("none", zh: "无"))
                Divider().overlay(Theme.plotGrid).padding(.vertical, 4)

                if diagnostics.previousSessionChecked {
                    if let p = diagnostics.previousSession {
                        readout(L("Last session", zh: "上次会话"), p.endedCleanly
                                ? L("ended cleanly", zh: "正常结束")
                                : L("did not end cleanly (\(p.file))", zh: "未正常结束（\(p.file)）"))
                        if !p.endedCleanly {
                            caption(L("That log has no session-end record, which is how a hang, an out-of-memory kill or a crash shows up — the app never got to write one. The file is in the log folder and the diagnostic bundle includes it.", zh: "该日志没有会话结束记录——卡死、内存不足被终止或崩溃都会这样，应用没来得及写下它。文件在日志文件夹中，诊断包也会包含它。"))
                        }
                    } else {
                        readout(L("Last session", zh: "上次会话"), L("no earlier log", zh: "没有更早的日志"))
                    }
                }
                if let e = diagnostics.lastError { warning(L("Last error — ", zh: "最近一次错误 — ") + e) }
            }
        }
    }

    private var updateSection: some View {
        SettingsGroup(L("Updates", zh: "软件更新")) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(L("Automatically check for updates", zh: "自动检查更新"), isOn: $updates.automatic)
                    .toggleStyle(.switch).controlSize(.small)
                caption(L("Checks GitHub once each time FrameMatter starts. Downloads only when you click.",
                          zh: "每次启动时检查一次 GitHub。只有点击下载才会获取安装包。"))
                HStack(spacing: 10) {
                    Button(L("Check now", zh: "检查更新")) {
                        Task { await updates.checkManually() }
                    }
                    .buttonStyle(.bordered).font(.system(size: 13)).disabled(updates.checking)
                    Text(updateSummary).font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                }
                if let date = updates.lastSuccess {
                    caption(L("Last successful check", zh: "上次成功检查") + "  " + date.formatted(date: .abbreviated, time: .shortened))
                }
                if case .failed(let reason) = updates.status {
                    warning(L("Could not check: \(reason)", zh: "无法检查更新，请稍后重试。\(reason)"))
                }
                if let offer = updates.available { updateOffer(offer) }
            }
        }
    }

    private func updateOffer(_ offer: UpdateCheck.Release) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text(L("What's new in ", zh: "更新说明 · ") + offer.version).fontWeight(.semibold)
            if !offer.notes.isEmpty {
                Text(verbatim: offer.notes).font(.system(size: 13))
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack {
                if offer.hasInstaller {
                    Button { NSWorkspace.shared.open(offer.installer) } label: {
                        Label(L("Download now", zh: "立即下载"), systemImage: "arrow.down.circle")
                            .fontWeight(.semibold).foregroundStyle(Color.black.opacity(0.85))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
                Button(L("Open release page", zh: "打开发布页面")) { NSWorkspace.shared.open(offer.page) }
                    .buttonStyle(.bordered)
            }
            if updates.automatic {
                if updates.skipped == offer.build || updates.snoozed == offer.build {
                    HStack {
                        Text(updates.skipped == offer.build ? L("Version skipped", zh: "已跳过此版本")
                            : L("Reminder paused for 24 hours", zh: "已推迟提醒 24 小时"))
                        Button(L("Restore reminder", zh: "恢复提醒")) { updates.skip(0) }
                    }
                } else {
                    HStack {
                        Button(L("Remind me tomorrow", zh: "稍后提醒")) { updates.remindLater() }
                        Button(L("Skip this version", zh: "跳过此版本")) { updates.skip(offer.build) }
                    }
                }
            }
        }
        .font(.system(size: 13))
    }

    // MARK: - pieces

    /// Chinese for the Settings captions whose English lives beside the
    /// setting it describes, in `Diagnostics` and `DiagnosticBundle`.
    static let zh: [String: String] = [
        Diagnostics.perNodeTimingsNote:
            "让引擎为每个管线节点单独计时。每个节点都必须在计时结束前完成提交，这会放弃引擎赖以提速的批处理，渲染会明显变慢。这是诊断模式，不应作为默认。",
        Diagnostics.exportJobLogNote:
            "在每个导出文件旁写入一个 .joblog.jsonl：配方、引擎版本、耗时和实际应用的曝光。无论是否打开，会话日志都会记录每次导出。",
        Diagnostics.memoryReserveNote:
            "预计会占用这部分内存时提示，仍可继续处理照片。",
        Diagnostics.memoryCapNote:
            "只限制缓存与临时缓冲区。当前照片会保留，应用总占用可能超过此值。",
        Diagnostics.diskCacheCapNote:
            "缓存可以加快再次打开照片的速度。清理后会按需重建，原片和编辑记录都会保留。",
        Diagnostics.logDirectoryNote:
            "会话日志的写入位置。更改在下次启动时生效；本次会话继续写入已打开的文件。",
        DiagnosticBundle.fileNamesNote:
            "诊断包会包含你处理过的图像的文件名。取消勾选后会隐藏照片文件名、路径和错误详情。",
        LogLevelSetting.normal.detail: "日常记录：打开、渲染、导出、内存与错误。",
        LogLevelSetting.detailed.detail: "增加画布与引擎每一步的记录。下次启动时恢复为“普通”。",
        LogLevelSetting.verbose.detail: "记录全部内容，包括逐节点跟踪。会降低渲染速度，下次启动时恢复为“普通”。",
    ]

    static let logLevelZH: [String: String] = [
        LogLevelSetting.normal.label: "普通",
        LogLevelSetting.detailed.label: "详细",
        LogLevelSetting.verbose.label: "全部",
    ]

    private func readout(_ label: String, _ value: String, help: String? = nil) -> some View {
        HStack(spacing: 0) {
            Text(label).font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                .padding(.trailing, 6)
                .frame(width: 135, alignment: .leading)
            Text(value).font(.system(size: 13)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .help(help ?? "")
    }

    private func arenaBreakdown() -> String {
        let parts = diagnostics.arena.breakdown().map {
            "\($0.kind): \(bytes(UInt64(max(0, $0.bytes))))"
        }
        return parts.isEmpty ? L("No cache or frame allocations registered yet.", zh: "尚未登记任何缓存或照片内存分配。")
                             : parts.joined(separator: "\n")
    }

    private func intRow(_ label: String, _ value: Int, _ unit: String,
                        _ range: ClosedRange<Int>, inGB: Bool = false, _ set: @escaping (Int) -> Void) -> some View {
        return SettingsNumber(label: label, value: value, unit: unit, range: range, set: set, inGB: inGB)
    }
    private func labelled<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 14)).foregroundStyle(Theme.text)
                .fixedSize().padding(.trailing, 6)
                .frame(minWidth: Theme.Metric.sliderLabelWidth, alignment: .leading)
            content()
        }
        // At least a row; taller when a path under it wraps.
        .frame(minHeight: Theme.Metric.rowHeight)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13)).foregroundStyle(Theme.secondaryText).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
    }

    private func warning(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13)).foregroundStyle(Theme.accent)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
    }

    /// Bytes as a person reads them. Decimal units, because that is what
    /// Activity Monitor and the `phys_footprint` figures in the RFC use, and
    /// two numbers for the same memory that differ by 7 % is its own bug
    /// report.
    private func bytes(_ b: UInt64) -> String {
        let gb = Double(b) / 1_000_000_000
        return gb >= 1 ? String(format: "%.2f GB", gb)
                       : String(format: "%.0f MB", Double(b) / 1_000_000)
    }

    private func chooseLogDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("Choose", zh: "选择")
        panel.message = L("Where should FrameMatter write its logs?", zh: "FrameMatter 应把日志写到哪里？")
        panel.directoryURL = diagnostics.logDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        diagnostics.logDirectory = url
    }

    private func saveBundle() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "FrameMatter-diagnostics.zip"
        panel.allowedContentTypes = [.zip]
        // §7: "the bundle dialog says so plainly before saving". The message
        // is the same sentence the checkbox above carries, so what the user
        // agreed to and what the bundle contains cannot differ.
        panel.message = diagnostics.includeFileNamesInBundle
            ? L(DiagnosticBundle.fileNamesNote, zh: Self.zh[DiagnosticBundle.fileNamesNote] ?? "")
            : L("Image names, paths and error details will be hidden.", zh: "将隐藏图像文件名、路径和错误详情。")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        savingBundle = true
        bundleResult = nil
        Task {
            defer { savingBundle = false }
            do {
                let written = try await diagnostics.saveDiagnosticBundle(to: url)
                bundleResult = L("Wrote \(written.lastPathComponent).", zh: "已写入 \(written.lastPathComponent)。")
                NSWorkspace.shared.activateFileViewerSelecting([written])
            } catch {
                bundleResult = L("Could not write the bundle: \(error.localizedDescription)", zh: "无法写入诊断包：\(error.localizedDescription)")
            }
        }
    }

    private var updateSummary: String {
        switch updates.checking ? .checking : updates.status {
        case .idle:
            return L("not checked", zh: "尚未检查")
        case .checking:
            return L("checking GitHub…", zh: "正在检查 GitHub…")
        case .updateAvailable(let offer):
            let version = offer.version
            return L("\(version) is available", zh: "\(version) 可供更新")
        case .upToDate:
            return L("this is the newest release", zh: "已是最新版本")
        case .failed:
            return L("could not check", zh: "无法检查")
        }
    }

}

struct UpdateDot: View {
    var body: some View {
        Circle().fill(Theme.accent).frame(width: 7, height: 7)
            .accessibilityLabel(L("Update available", zh: "有新版本"))
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, appearance, projects, rendering, covers, presets, export, memory, storage, shortcuts, agents, diagnostics, about
    var id: String { rawValue }

    @MainActor var title: String {
        switch self {
        case .projects: L("Projects & Import", zh: "项目与导入")
        case .presets: L("Presets & Sync", zh: "预设与同步")
        case .export: L("Export", zh: "导出")
        case .storage: L("Storage & Data", zh: "存储与数据")
        case .shortcuts: L("Shortcuts", zh: "快捷键")
        case .general: L(.setTabGeneral)
        case .appearance: L("Interface & Layout", zh: "界面与布局")
        case .rendering: L("Editing & Film", zh: "编辑与显影")
        case .covers: L("Film Covers", zh: "胶片封面")
        case .memory: L("Performance & Cache", zh: "性能与缓存")
        case .agents: L("Automation & Agents", zh: "自动化与智能体")
        case .diagnostics: L("Diagnostics & Logs", zh: "诊断与日志")
        case .about: L("About", zh: "关于")
        }
    }

    var symbol: String {
        switch self {
        case .projects: "folder"
        case .presets: "slider.horizontal.2.square"
        case .export: "square.and.arrow.up"
        case .storage: "externaldrive"
        case .shortcuts: "keyboard"
        case .general: "gearshape"
        case .appearance: "rectangle.split.3x1"
        case .rendering: "slider.horizontal.3"
        case .memory: "memorychip"
        case .diagnostics: "stethoscope"
        case .covers: "square.grid.2x2"
        case .agents: "terminal"
        case .about: "info.circle"
        }
    }

    var sections: [PreferenceSection] {
        PreferenceSection.allCases.filter { $0.page == self }
    }
}

enum PreferenceSection: CaseIterable {
    case startup, language, updates, appearance, layout, viewing, projects, imports, editing, effects, blue
    case covers, presets, output, metadata, preview, memory, disk, cacheLocation, backup, storage, transfer, shortcuts
    case agents, bundle, machine, diagnostics, logs, about, related

    private var content: (SettingsPage, String, String, String) {
        switch self {
        case .layout: (.appearance,"Panels","编辑器布局","间距 密度 工具提示 缩略图 队列 面板 展开 density thumbnails")
        case .viewing: (.appearance,"Canvas","画布与查看","背景 灰度 缩放 滚轮 处理提示 浮窗 曝光 文件名 zoom hud wheel")
        case .projects: (.projects,"Projects","项目管理","封面 自动保存 间隔 排序 上次编辑 save order")
        case .imports: (.projects,"Photo import","照片导入","重复 子文件夹 丢失 选中 排序 duplicates recursive")
        case .editing: (.rendering,"New photos","新照片默认设置","模拟拍摄 输入 曝光直通 胶片 相纸 自动应用预设 default preset film")
        case .presets: (.presets,"Selection defaults","默认勾选范围","预设 导入 导出 同步 preset sync scope")
        case .output: (.export,"Export behavior","导出行为","配方 目录 文件名 冲突 覆盖 失败 访达 recipe folder")
        case .metadata: (.export,"Metadata","元数据与隐私","GPS EXIF 版权 拍摄时间 copyright")
        case .cacheLocation: (.memory,"Cache folder","缓存目录","外置 硬盘 cache location")
        case .backup: (.storage,"Project backup","项目备份","自动备份 恢复 副本 丢失 原片 重新关联 backup restore relink")
        case .storage: (.storage,"Local storage","本机数据","数据 路径 数据完整性 迁移 migration local")
        case .transfer: (.storage,"Workflow preferences","工作偏好设置","导入偏好 导出偏好 workflow preferences")
        case .shortcuts: (.shortcuts,"Shortcuts","快捷键","按键 键盘 keyboard")
        case .startup: (.general,"Startup & confirmation","启动与确认","继续上次项目 首页 移除照片 删除 队列 询问 不再显示 reopen last project remove queue")
        case .language: (.general,"Language","语言","系统 中文 英文 Chinese English")
        case .updates: (.general,"Updates","软件更新","自动检查更新 版本 下载 GitHub check version automatic")
        case .appearance: (.appearance,"Interface & layout","界面与布局","缩放 字体 字号 大小 重置 恢复布局 面板 scale font reset layout")
        case .effects: (.rendering,"Film effects","胶片效果","裁剪 颗粒 光晕 耀光 画幅 显示高级胶片效果控制 高级 grain halation crop glare DIR")
        case .blue: (.rendering,"Digital intermediate","数字中间片","蓝紫色偏移修正 蓝紫色偏移修正 DI blue compensation")
        case .covers: (.covers,"Cover selection","封面选择","第二版 默认 自定义 品牌 artwork alternate")
        case .preview: (.memory,"Interactive preview","交互预览","快速相纸预览 分辨率 渲染 画质 清晰度 fast stock resolution")
        case .memory: (.memory,"Memory","内存","占用 可用 工作集上限 预留 允许超出预留 不限制 RAM reserve unlimited")
        case .disk: (.memory,"Disk cache","磁盘缓存","预设预览 空间 硬盘 清空缓存 清理 位置 容量 上限 storage clear limit")
        case .agents: (.agents,"Agent access","智能体访问","访问权限 编辑权限 导出权限 命令行 安装 自动化 Codex Claude MCP CLI tools")
        case .bundle: (.diagnostics,"Diagnostic bundle","诊断包","保存诊断包 包含图像文件名 隐私 privacy filename")
        case .machine: (.diagnostics,"Session","本次会话","引擎 渲染核心 日志文件 上次会话 错误 engine error")
        case .diagnostics: (.diagnostics,"Logging & timings","日志与计时","日志级别 GPU 计时 导出 任务日志 log level export timing")
        case .logs: (.diagnostics,"Log storage","日志存储","存放位置 保留时长 最多保留 清空日志 清理 路径 directory retention clear")
        case .about: (.about,"About FrameMatter","关于 FrameMatter","版本 开源 许可 署名 license version")
        case .related: (.about,"Other photography tools","其他摄影工具","PhotoTrail 相迹")
        }
    }
    var page: SettingsPage { content.0 }
    @MainActor var title: String { L(content.1, zh: content.2) }
    @MainActor func matches(_ query: String) -> Bool {
        let text = [page.title, content.1, content.2, content.3].joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedCaseInsensitiveContains(String($0)) }
    }
}

@MainActor private enum SettingsAction {
    case cache(UInt64), logs, layout, reset(SettingsPage)
    var title: String {
        switch self {
        case .cache: L("Clear disk cache?", zh: "清空磁盘缓存？")
        case .logs: L("Clear previous logs?", zh: "清空历史日志？")
        case .layout: L("Reset panel layout?", zh: "恢复默认面板布局？")
        case .reset(let page): L("Reset \(page.title)?", zh: "恢复「\(page.title)」的默认设置？")
        }
    }
    var confirm: String {
        switch self {
        case .cache, .logs: L("Clear", zh: "清空")
        default: L("Restore", zh: "恢复")
        }
    }
    var detail: String {
        switch self {
        case .cache(let size):
            let amount = ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file)
            return L("Cache size: \(amount). Originals, projects and presets are kept. Previews will rebuild on demand.",
                     zh: "当前缓存约 \(amount)。原片、项目、预设和编辑记录都会保留。下次打开可能需要重新计算。")
        case .logs: return L("Only the current log will be kept.", zh: "仅保留本次运行的日志。")
        case .layout: return L("Restores panel sizes and expansion states.", zh: "将恢复面板尺寸和展开状态，保留界面缩放。")
        case .reset(.appearance): return L("Restores panel sizes and expansion states. Resetting the entire page also resets scale.", zh: "恢复面板尺寸和展开状态。恢复整页时也会重置界面缩放。")
        case .reset(.covers): return L("All custom cover selections will be removed.", zh: "所有自定义封面选择都会恢复为默认值，不影响显影效果。")
        case .reset(.agents): return L("Turns off agent access. Installed commands remain.", zh: "关闭外部工具访问权限，保留已安装的命令行工具。")
        case .reset(.storage): return L("Stops automatic backups. Existing backups are kept.", zh: "关闭自动备份，保留已有备份文件。")
        case .reset(.rendering): return L("Reset defaults for new imports.", zh: "将恢复新照片的显影默认值，保留已有照片的调整。")
        default: return L("Only this page changes. Projects, photos and presets are kept.", zh: "只恢复本页设置，保留项目、照片和预设。")
        }
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .semibold))
            VStack(alignment: .leading, spacing: 8) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

struct SettingsToggle: View {
    let label: String
    @Binding var isOn: Bool
    var body: some View {
        Toggle(isOn: $isOn) {
            Text(label).font(.system(size: 14)).frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.switch).controlSize(.small).frame(minHeight: 30)
    }
}

private struct SettingsMenu<T: Hashable>: View {
    let label: String
    let options: [T]
    let title: (T) -> String
    @Binding var selection: T
    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Picker(label, selection: $selection) {
                ForEach(options, id: \.self) { Text(title($0)).tag($0) }
            }.labelsHidden().frame(width: 210)
        }.frame(minHeight: 30)
    }
}

enum SettingsInput {
    static func storedValue(_ draft: String, range: ClosedRange<Int>, inGB: Bool,
                            locale: Locale = .current) -> Int? {
        guard let number = try? Double(draft, format: .number.locale(locale), lenient: false),
              number.isFinite else { return nil }
        let scaled = number * (inGB ? 1000 : 1)
        return Int(min(Double(range.upperBound), max(Double(range.lowerBound), scaled.rounded())))
    }
}

private struct SettingsNumber: View {
    let label: String
    let value: Int
    let unit: String
    let range: ClosedRange<Int>
    let set: (Int) -> Void
    let inGB: Bool
    @FocusState private var focused: Bool
    @State private var draft = ""
    private var step: Int { inGB ? 250 : 1 }
    private var display: String {
        inGB ? (Double(value) / 1000).formatted(.number.precision(.fractionLength(0...3))) : String(value)
    }
    private func commit() {
        guard draft != display else { return }
        if let number = SettingsInput.storedValue(draft, range: range, inGB: inGB) {
            set(number)
        }
    }
    var body: some View {
        HStack {
            Text(label)
            Spacer()
            TextField(label, text: $draft)
                .focused($focused).multilineTextAlignment(.trailing).monospacedDigit()
                .frame(width: 85)
                .onAppear { draft = display }
                .onChange(of: value) { if !focused { draft = display } }
                .onChange(of: focused) { _, editing in
                    if !editing { commit(); draft = display }
                }
                .onSubmit { focused = false }
                .onExitCommand { draft = display; focused = false }
            Stepper(label, value: Binding(get: { value }, set: { set($0) }), in: range, step: step)
                .labelsHidden()
            Text(unit).foregroundStyle(.secondary).frame(minWidth: 55, alignment: .leading)
        }.frame(minHeight: 32)
    }
}
