// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

private struct CropAction: View {
    let title: String
    let icon: String
    let caption: String?
    var selected = false
    var action: () -> Void

    init(_ title: String, _ icon: String, caption: String? = nil, selected: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.caption = caption
        self.selected = selected
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Label(title, systemImage: icon)
                    .font(Theme.inspectorLabel).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(selected ? Theme.accent : Theme.text)
                    .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight + 3)
                    .background(selected ? Theme.accent.opacity(0.13) : Theme.pill, in: RoundedRectangle(cornerRadius: 5))
                if let caption {
                    Text(caption).font(Theme.Font.caption).foregroundStyle(Theme.Ink.secondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct CropSection: View {
    @Bindable var session: Session
    @State private var custom = false
    @State private var width = "3"
    @State private var height = "2"
    @AppStorage("ui2.crop.ratios") private var saved = ""
    private var g: Geometry { session.geometry }
    private var size: CGSize { session.sourceImageSize }
    private var held: Bool { session.filmEdgeHoldsFrame }
    private var visit: CropWorkspace? { session.cropVisit }

    var body: some View {
        PanelSection(L(.sectionCrop), key: "crop", menu: { AnyView(menu) }) {
            RailRows {
                aspectRow
                if custom && !held { customRow }
                ScrubSlider(label: L(.cropStraighten),
                            value: Binding(get: { g.angle * g.handedness },
                                           set: { session.scrubStraighten(to: $0 * g.handedness) }),
                            range: -Geometry.maxAngle...Geometry.maxAngle, snap: 0.1,
                            format: { String(format: "%+.1f°", $0 == 0 ? 0 : $0) },
                            onDragCancel: { session.straightenScrubEnded() },
                            onCommit: { session.straightenScrubEnded() })
                HStack(alignment: .top, spacing: 6) {
                    CropAction(L("Draw line", zh: "画线拉直"), "ruler",
                               caption: L("Trace a horizon or post", zh: "沿地平线或门框画一条线"),
                               selected: visit?.mode == .ruler) {
                        session.cropLineMode(.ruler)
                    }
                    .help(L("Drag along an edge that should be horizontal or vertical. Release to rotate the photo into alignment.",
                            zh: "沿海平面或门框竖边拖出一条线。松开鼠标，照片会旋转，让这条线变水平或竖直。"))
                    CropAction(L("Auto level", zh: "自动拉直"), "level",
                               caption: L("Level the horizon", zh: "识别地平线，旋转调平")) {
                        session.analyseCrop(levelOnly: true)
                    }
                    .disabled(visit?.analysing == true)
                    .help(L("Best for a clear horizon. Rotates the photo without changing perspective. Use Draw line to pick a different reference.",
                            zh: "适合海景、平原等地平线清晰的照片。只调整旋转角度，保留原有透视。识别不准时，可用「画线拉直」指定参照。"))
                }
                turnsRow
                Text(dimensions).font(Theme.Font.caption).foregroundStyle(Theme.dim)
                    .monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
            }.disabled(size.width <= 1 || visit == nil)
        }
    }

    private var aspectRow: some View {
        let out = g.outputSize(for: size)
        let vertical = out.height > out.width
        return HStack(spacing: 6) {
            RowLabel(held ? L("Gate", zh: "片门比例") : L(.cropAspect))
            if held {
                Text(session.params.filmEdge.format.pillTitle + String(format: " · %.2f:1", max(out.width, out.height) / min(out.width, out.height)))
                    .font(Theme.inspectorLabel).foregroundStyle(Theme.Ink.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(session.params.filmEdge.format.title)
            } else {
                Menu {
                    ForEach(CropAspect.pickerCases) { a in
                        Button(a.key.map { L($0) } ?? a.label) {
                            var n = g
                            n.lockedRatio = nil
                            n.aspect = a == .original ? a : (vertical != g.swapsAxes ? a.transposed : a)
                            session.geometry = n.constrained(in: size)
                            custom = false
                        }
                    }
                    Divider()
                    ForEach(saved.split(separator: ",").map(String.init), id: \.self) { name in
                        Button(name) { applyRatio(name) }
                    }
                    Button(L("Custom…", zh: "自定义比例…")) { custom.toggle() }
                } label: {
                    HStack {
                        Text(aspectLabel).font(Theme.inspectorLabel).foregroundStyle(Theme.text)
                        Spacer()
                        InspectorChevron()
                    }.padding(.horizontal, 8).frame(height: Theme.Metric.controlHeight)
                        .background(Theme.pill, in: Capsule())
                }.buttonStyle(.plain).menuIndicator(.hidden)
            }
            glyph(vertical ? "rectangle.portrait" : "rectangle", L("Swap sides", zh: "切换横竖构图")) {
                if held { session.flipFilmEdgeGate() }
                else {
                    var n = g
                    if let r = g.lockedRatio { n.lockedRatio = 1 / r }
                    else { n.aspect = g.aspect.transposed }
                    session.geometry = n.constrained(in: size)
                }
            }.disabled((g.lockedRatio == nil && !g.aspect.hasOrientation) || g.lockedRatio == 1)
        }
    }

    private var aspectLabel: String {
        if let ratio = g.lockedRatio {
            let shown = g.swapsAxes ? 1 / ratio : ratio
            for name in saved.split(separator: ",") {
                if let r = ratioValue(String(name)), abs(shown - r) < 0.000001 { return String(name) }
            }
            return String(format: "%.3g:1", shown)
        }
        if let key = g.aspect.key { return L(key) }
        let label = g.aspect.label
        return g.aspect.isPortrait != g.swapsAxes ? label.split(separator: ":").reversed().joined(separator: ":") : label
    }

    private func ratioValue(_ name: String) -> Double? {
        let sides = name.components(separatedBy: ":")
        guard sides.count == 2, let w = Double(sides[0]), let h = Double(sides[1]),
              w > 0, h > 0, (0.1...10).contains(w / h) else { return nil }
        return w / h
    }

    private func applyRatio(_ name: String) {
        guard let r = ratioValue(name) else { return }
        var n = g
        n.aspect = .free
        n.lockedRatio = g.swapsAxes ? 1 / r : r
        session.geometry = n.constrained(in: size)
        custom = false
    }

    private var customRow: some View {
        let name = width + ":" + height
        return HStack(spacing: 5) {
            TextField(L("Width", zh: "宽"), text: $width)
            Text(":")
            TextField(L("Height", zh: "高"), text: $height)
            Button(L("Save & apply", zh: "保存并应用")) {
                let others = saved.split(separator: ",").map(String.init).filter { $0 != name }
                saved = ([name] + others).prefix(10).joined(separator: ",")
                applyRatio(name)
            }.disabled(ratioValue(name) == nil)
        }.font(Theme.inspectorLabel).controlSize(.small)
    }

    private var turnsRow: some View {
        HStack(spacing: 6) {
            RowLabel(L(.cropRotate))
            glyph("rotate.left", L("Rotate left", zh: "向左旋转 90°")) { session.geometry = g.turned(by: -1) }
            glyph("rotate.right", L("Rotate right", zh: "向右旋转 90°")) { session.geometry = g.turned(by: 1) }
            glyph("arrow.left.and.right.righttriangle.left.righttriangle.right", L("Flip horizontally", zh: "水平镜像"),
                  active: g.flipH) { session.geometry.flipH.toggle() }
            glyph("arrow.up.and.down.righttriangle.up.righttriangle.down", L("Flip vertically", zh: "垂直镜像"),
                  active: g.flipV) { session.geometry.flipV.toggle() }
            Spacer(minLength: 0)
        }.frame(height: Theme.Metric.rowHeight)
    }

    private func glyph(_ name: String, _ help: String, active: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 12))
                .foregroundStyle(active ? Theme.accent : Theme.text)
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    private var dimensions: String {
        guard size.width > 1 else { return "—" }
        let out = g.outputSize(for: size)
        let pixels = out.width * out.height
        return String(format: "%.0f × %.0f  ·  %.1f MP  ·  %.1f%%", out.width, out.height,
                      pixels / 1e6, pixels * 100 / (size.width * size.height))
    }

    private var menu: some View {
        Group {
            Button(L(.helpResetCrop)) { session.geometry = .default }
            Button(L(.helpStraightenZero)) { session.geometry = g.straightened(to: 0, in: size) }
            Button(L("Reset orientation", zh: "重置旋转和镜像")) {
                var n = g
                n.quarterTurns = 0
                n.flipH = false
                n.flipV = false
                session.geometry = n
            }
            Button(L(.helpCropWholeFrame)) {
                var n = Geometry()
                n.quarterTurns = g.quarterTurns
                n.flipH = g.flipH
                n.flipV = g.flipV
                session.geometry = n
            }
        }
    }
}

struct PerspectiveSection: View {
    @Bindable var session: Session
    private var visit: CropWorkspace? { session.cropVisit }
    private var value: RawPerspective {
        get { session.editPerspective.oriented(by: session.geometry) }
        nonmutating set { session.editPerspective = newValue.oriented(by: session.geometry, inverse: true) }
    }

    var body: some View {
        PanelSection(L("Perspective", zh: "透视校正"), key: "perspective",
                     action: SectionAction(help: L(.helpReset), enabled: value != RawPerspective()) {
                         session.editPerspective = RawPerspective()
                     }) {
            RailRows {
                axis(L("Vertical", zh: "垂直"), \.vertical, -30...30, unit: "°")
                axis(L("Horizontal", zh: "水平"), \.horizontal, -30...30, unit: "°")
                axis(L("Aspect", zh: "宽高比"), \.aspect, -100...100)
                axis(L("Scale", zh: "缩放"), \.scale, (value.constrain ? 100.0 : 50.0)...150, zero: 100, unit: "%")
                axis(L("Shift X", zh: "水平位移"), \.offsetX, -50...50, unit: "%")
                axis(L("Shift Y", zh: "垂直位移"), \.offsetY, -50...50, unit: "%")
                ToggleRow(label: L("Constrain crop", zh: "自动约束裁剪"), isOn: Binding(get: { value.constrain }, set: {
                    var n = value
                    n.constrain = $0
                    if $0 { n.scale = max(100, n.scale) }
                    value = n
                }), help: L("Fill the frame after correction", zh: "自动放大到画面四角都没有空白"))
                HStack(alignment: .top, spacing: 6) {
                    CropAction(L("Guided", zh: "引导校正"), "line.diagonal",
                               caption: L("Trace two parallel edges", zh: "沿两条本应平行的边画线"),
                               selected: visit?.mode == .guides) {
                        session.cropLineMode(.guides)
                    }
                    .help(L("Trace the left and right edges of a building. Add the top and bottom edges to correct both directions, then click Apply lines.",
                            zh: "沿建筑左右两条墙边各画一条线。想同时校正横向透视，可再沿上下两条横边画线，最后点「按引导线校正」。"))
                    CropAction(L("Auto", zh: "自动校正"), "wand.and.stars",
                               caption: L("Correct building perspective", zh: "识别建筑边线，校正透视")) {
                        session.analyseCrop(levelOnly: false)
                    }
                    .disabled(visit?.analysing == true)
                    .help(L("For buildings that appear narrower at the top or on one side. Detects strong edges and adjusts perspective and rotation. Use Guided to choose the edges yourself.",
                            zh: "适合仰拍时楼顶显窄、斜拍时墙面一侧显窄的照片。自动识别边线并调整透视和角度。识别不准时可用「引导校正」。"))
                }
                if let visit, visit.mode == .guides {
                    HStack {
                        Button(L("Clear", zh: "清除")) { visit.guides.removeAll(); visit.message = nil }
                        Spacer()
                        Text("\(visit.guides.count)/4")
                        Button(L("Apply lines", zh: "按引导线校正")) { session.applyGuides() }
                            .disabled(visit.guides.count < 2)
                    }.controlSize(.small).font(Theme.inspectorLabel)
                }
            }.disabled(!session.canCorrectPerspective || visit == nil)
        }
    }

    private func axis(_ title: String, _ key: WritableKeyPath<RawPerspective, Double>,
                      _ range: ClosedRange<Double>, zero: Double = 0, unit: String = "") -> some View {
        ScrubSlider(label: title, value: Binding(
            get: { value[keyPath: key] },
            set: { var next = value; next[keyPath: key] = $0; value = next }
        ), range: range, zero: zero, snap: 0.1,
                    format: { String(format: zero == 0 ? "%+.1f" : "%.1f", $0 == 0 ? 0 : $0) + unit })
    }
}

struct CropAssistSection: View {
    @Bindable var session: Session
    private var visit: CropWorkspace? { session.cropVisit }

    var body: some View {
        PanelSection(L("Framing aids", zh: "取景辅助"), key: "cropAssist") {
            RailRows {
                PillMenu(label: L("Grid", zh: "构图网格"), options: CropGrid.allCases,
                         title: { $0.title }, selection: $session.cropGrid)
                ScrubSlider(label: L("Mask", zh: "框外遮罩"), value: $session.cropShade, range: 0...100, zero: 60,
                            snap: 1, format: { String(format: "%.0f%%", $0) })
                ToggleRow(label: L("Lock frame", zh: "锁定裁剪框"), isOn: Binding(
                    get: { visit?.locked ?? false }, set: { session.setCropLock($0) }),
                    help: L("Drag the photo under a fixed frame", zh: "保持裁剪框位置，拖动照片调整构图"))
                if session.params.filmEdge.effective && !session.noFilm {
                    ToggleRow(label: L("Film edge preview", zh: "片边预览"), isOn: Binding(
                        get: { visit?.edge == true }, set: { session.previewCrop($0, edge: true) }),
                        help: L("Show the film gate and perforations", zh: "显示片门和齿孔，拖动照片调整构图"))
                }
                HStack(spacing: 6) {
                    CropAction(L("Reset all", zh: "重置全部"), "arrow.counterclockwise") {
                        session.previewCrop(false)
                        session.setCropLock(false)
                        session.geometry = .default
                        session.editPerspective = RawPerspective()
                        visit?.message = nil
                        visit?.guides.removeAll()
                    }
                    CropAction(visit?.preview == true ? L("Back", zh: "返回取景") : L("Preview", zh: "预览构图"),
                               "eye", selected: visit?.preview == true) {
                        session.previewCrop(visit?.preview != true)
                    }
                }.padding(.top, 3)
                Text(L("Double-click for detail · Arrow keys to nudge",
                       zh: "双击检查细节 · 方向键微调，按住 ⇧ 加快"))
                    .font(Theme.Font.caption).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.disabled(visit == nil || session.sourceImageSize.width <= 1)
        }
    }
}
