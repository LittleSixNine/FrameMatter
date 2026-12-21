//  RightSections.swift — the grade rail: White Balance, Exposure, Curve,
//  Color Balance, in the 2026-09-17 drawing's order and with its names. All
//  Layer 2. The histogram that used to head this rail is on the canvas now
//  (`EditorWindow`'s badge stack). Each is its own view; the rail lists them
//  and puts a hairline between.
//
//  **No wells.** The drawing keeps exactly two in the whole interface, both on
//  the left rail, and both hold a choice from a set. Everything here sits
//  directly on the rail — which is also what makes the sliders legible, since
//  a track is the ground colour and a ground-coloured track on a
//  ground-coloured well is not a track at all.

import SwiftUI

// Compare exactly the fields the action would restore, including the
// currently targeted half frame. Read the live grade again on click.
private extension Session {
    func gradeReset(_ help: String, reset: @escaping (inout Adjustments) -> Void) -> SectionAction {
        let current = layerAdjustments
        var neutral = current
        reset(&neutral)
        return SectionAction(help: help, enabled: current != neutral) {
            var live = self.layerAdjustments
            reset(&live)
            self.layerAdjustments = live
        }
    }
}

struct WhiteBalanceSection: View {
    @Bindable var session: Session
    @State private var zone = 0

    private var warmth: WritableKeyPath<Adjustments, Double> {
        switch zone {
        case 1: \.shadowBalance.warmth
        case 2: \.highlightBalance.warmth
        default: \.temperature
        }
    }

    private var tint: WritableKeyPath<Adjustments, Double> {
        switch zone {
        case 1: \.shadowBalance.tint
        case 2: \.highlightBalance.tint
        default: \.tint
        }
    }

    var body: some View {
        PanelSection(L(.sectionWhiteBalance), key: "wb2", initiallyExpanded: false,
                     action: session.gradeReset(L("Reset all ranges", zh: "重置全部明暗区域")) { a in
                         a.temperature = 0
                         a.tint = 0
                         a.shadowBalance = BalanceShift()
                         a.highlightBalance = BalanceShift()
                     }) {
            RailRows {
                Picker(L("Tone range", zh: "明暗范围"), selection: $zone) {
                    Text(L("All", zh: "整体")).tag(0)
                    Text(L(.exposureShadows)).tag(1)
                    Text(L(.exposureHighlights)).tag(2)
                }.labelsHidden().pickerStyle(.segmented).controlSize(.small)
                ScrubSlider(label: L("Temp.", zh: "色温偏移"), value: adj(warmth), range: -100...100, fine: true, snap: 5,
                            format: { String(format: "%+.1f", $0) },
                            trackGradient: [Color(hex: 0x005982), Color(hex: 0x8FA83C), Color(hex: 0xFFF100)])
                    .id("warmth-" + String(zone))
                ScrubSlider(label: L("Tint", zh: "色调偏移"), value: adj(tint), range: -100...100, fine: true, snap: 5,
                            format: { String(format: "%+.1f", $0) },
                            trackGradient: [Color(hex: 0x00A93A), Color(hex: 0x8AA45E), Color(hex: 0xE4007F)])
                    .id("tint-" + String(zone))
                Text(L(.statusRightRailWBScope))
                    .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private func adj(_ kp: WritableKeyPath<Adjustments, Double>) -> Binding<Double> {
        Binding(get: { session.layerAdjustments[keyPath: kp] }, set: { var a = session.layerAdjustments; a[keyPath: kp] = $0; session.layerAdjustments = a })
    }
}

struct ExposureSection: View {
    @Bindable var session: Session
    var body: some View {
        PanelSection(L(.sectionExposure), key: "exposure2", initiallyExpanded: false,
                     action: session.gradeReset(L(.helpReset)) { a in
                         a.exposure = 0; a.contrast = 0; a.brightness = 0; a.saturation = 0; a.vibrance = 0
                         a.clarity = 0; a.texture = 0
                         a.highlights = 0; a.shadows = 0; a.blackPoint = 0; a.whitePoint = 0
                         if session.pair == nil { a.vignette.amount = 0 }
                     }) {
            RailRows {
                Toggle(L("Clipping warning", zh: "黑白场裁切提示"), isOn: $session.showClipping)
                    .toggleStyle(.checkbox).controlSize(.small).font(Theme.Font.label)
                    .accessibilityIdentifier("exposure.clipping")
                    .help(L("Blue for black, red for a clipped channel. Canvas only.",
                            zh: "蓝色标记纯黑，红色标记触顶的颜色通道。仅画布显示。"))
                // The slider is `Exposure`, which the spec does not list — it
                // gives the *section* that name (曝光). Its own pair, not the
                // section's key: the spec forbids collapsing two strings that
                // share a spelling, not two that share a translation.
                ScrubSlider(label: L("Exposure", zh: "曝光"), value: adj(\.exposure), range: -3...3, fine: true, snap: 0.25, format: { String(format: "%+.2f", $0) })
                ScrubSlider(label: L(.exposureContrast), value: adj(\.contrast), range: -50...50, fine: true, snap: 5, format: { String(format: "%+.0f", $0) })
                ScrubSlider(label: L(.exposureBrightness), value: adj(\.brightness), range: -50...50, fine: true, snap: 5, format: { String(format: "%+.0f", $0) })
                ScrubSlider(label: L(.exposureSaturation), value: adj(\.saturation), range: -100...100, fine: true, snap: 5, format: { String(format: "%+.0f", $0) })
                ScrubSlider(label: L("Vibrance", zh: "自然饱和度"), value: adj(\.vibrance), range: -100...100, fine: true, snap: 5, format: { String(format: "%+.0f", $0) })
                ScrubSlider(label: L("Clarity", zh: "清晰度"), value: adj(\.clarity), range: -100...100, fine: true, snap: 5, format: { String(format: "%+.0f", $0) })
                ScrubSlider(label: L("Texture", zh: "纹理"), value: adj(\.texture), range: -100...100, fine: true, snap: 5, format: { String(format: "%+.0f", $0) })
                // A hairline, like the ones between sections — the same wall,
                // one storey down. It separates the four global controls from
                // the four that reach into a tonal range.
                Hairline().padding(.vertical, 2)
                ScrubSlider(label: L(.exposureHighlights), value: adj(\.highlights), range: -100...100, fine: true, snap: 5, format: { String(format: "%+.0f", $0) })
                ScrubSlider(label: L(.exposureShadows), value: adj(\.shadows), range: -100...100, fine: true, snap: 5, format: { String(format: "%+.0f", $0) })
                ScrubSlider(label: L(.exposureBlackPoint), value: adj(\.blackPoint), range: 0...50, fine: true, snap: 1, format: { String(format: "%.0f", $0) })
                ScrubSlider(label: L(.exposureWhitePoint), value: adj(\.whitePoint), range: 0...50, fine: true, snap: 1, format: { String(format: "%.0f", $0) })
                // The centre of a pair falls between the frames.
                if session.pair == nil {
                    ScrubSlider(label: L(.cameraVignetting), value: adj(\.vignette.amount),
                                range: -100...100, fine: true, snap: 5, format: { String(format: "%+.0f", $0) })
                }
            }
        }
    }
    private func adj(_ kp: WritableKeyPath<Adjustments, Double>) -> Binding<Double> {
        Binding(get: { session.layerAdjustments[keyPath: kp] }, set: { var a = session.layerAdjustments; a[keyPath: kp] = $0; session.layerAdjustments = a })
    }
}

struct CurveSection: View {
    @Bindable var session: Session
    var body: some View {
        PanelSection(L(.sectionCurve), key: "curve",
                     action: session.gradeReset(L(.helpResetChannels)) { $0.curves = CurveSet() }) {
            CurveEditor(session: session)
                .padding(.horizontal, Theme.Metric.plotInset)
        }
    }
}

struct ColorBalanceSection: View {
    @Bindable var session: Session
    var body: some View {
        PanelSection(L(.sectionColorBalance), key: "colorbalance", initiallyExpanded: false,
                     action: session.gradeReset(L(.helpReset)) { a in
                         a.colorBalance = ColorBalance(); a.colorBalanceAmount = 100
                     }) {
            // In a well, like Exposure and Print White Balance beside it. The
            // triangle is fitted to the width the **panel** has, which
            // `EditorWindow` passes down as `\.colorBalanceWidth` — the wheels
            // cannot measure it themselves (a preference arrives as zero before
            // the first layout, and a wheel sized to its floor still looks like
            // a wheel; see `ColorBalanceEditor`), and they cannot assume it
            // either now that the panel is the user's.
            RailRows {
                ScrubSlider(label: L("Amount", zh: "整体强度"), value: $session.layerAdjustments.colorBalanceAmount,
                            range: 0...100, zero: 100, snap: 5, format: { String(format: "%.0f%%", $0) })
            }
            ColorBalanceEditor(session: session)
                .padding(.horizontal, Theme.Metric.plotInset)
        }
    }
}

struct HSLSection: View {
    @Bindable var session: Session
    @State private var selected = 0
    private let colors: [Color] = [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink]
    private var names: [String] { [L("Red", zh: "红"), L("Orange", zh: "橙"), L("Yellow", zh: "黄"),
        L("Green", zh: "绿"), L("Aqua", zh: "青"), L("Blue", zh: "蓝"), L("Purple", zh: "紫"), L("Magenta", zh: "洋红")] }
    var body: some View {
        PanelSection("HSL", key: "hsl", initiallyExpanded: false,
                     action: SectionAction(help: L(.helpReset),
                                           enabled: session.layerAdjustments.hsl != HSLAdjustments()
                                               || session.layerAdjustments.pointColor != nil) {
                         session.endPointPreview()
                         var a = session.layerAdjustments
                         a.hsl = HSLAdjustments()
                         a.pointColor = nil
                         session.layerAdjustments = a
                     }) {
            RailRows {
                HStack(spacing: 0) {
                    ForEach(0..<8, id: \.self) { i in
                        Button { selected = i } label: {
                            Circle().fill(colors[i]).frame(width: 15, height: 15)
                                .padding(4).overlay(Circle().stroke(selected == i ? Theme.text : .clear, lineWidth: 1))
                        }.buttonStyle(.plain).help(names[i]).accessibilityLabel(names[i])
                            .accessibilityAddTraits(selected == i ? .isSelected : [])
                            .frame(maxWidth: .infinity)
                    }
                }
                HStack {
                    Text(pointMode ? L("Point Color", zh: "选点调色") : names[min(selected, 7)])
                        .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText)
                    Spacer()
                    if session.pair == nil {
                        Button {
                            session.curvePickerActive = false
                            session.maskColorPick = nil
                            session.wbPickerActive = false
                            session.pointMessage = nil
                            session.pointPickerActive.toggle()
                        } label: {
                            Label(L("Pick", zh: "取色"), systemImage: "eyedropper")
                                .foregroundStyle(session.pointPickerActive ? Theme.accent : Theme.text)
                        }
                        .disabled(!session.layerAdjustments.enabled || session.renderer.graded == nil)
                        .accessibilityIdentifier("hsl.pick")
                    }
                    if let p = session.layerAdjustments.pointColor {
                        Button { selected = 8 } label: {
                            Circle().fill(Color(red: Double(p.sample.x), green: Double(p.sample.y), blue: Double(p.sample.z)))
                                .frame(width: 15, height: 15).padding(3)
                                .overlay(Circle().stroke(pointMode ? Theme.text : .clear))
                        }.buttonStyle(.plain).help(L("Sampled color", zh: "已选颜色"))
                        Button {
                            session.endPointPreview()
                            var a = session.layerAdjustments
                            a.pointColor = nil
                            session.layerAdjustments = a
                            selected = 0
                        } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.plain).help(L("Clear sample", zh: "清除取色"))
                    }
                }.controlSize(.small)
                if session.pointPickerActive || session.pointMessage != nil {
                    Text(session.pointMessage ?? L("Click a color on the canvas.", zh: "请在画面上点选颜色。"))
                        .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText)
                }
                if pointMode {
                    Toggle(L("Show range", zh: "显示选区"), isOn: $session.showPointRange)
                        .toggleStyle(.checkbox).controlSize(.small).font(Theme.Font.label)
                        .accessibilityIdentifier("hsl.range")
                        .help(L("White pixels are affected most. Canvas only.", zh: "越白影响越大。仅在画布显示。"))
                        .disabled(session.pair != nil || !session.layerAdjustments.enabled)
                    ScrubSlider(label: L("Hue range", zh: "色相范围"), value: width(\.hueWidth), range: 5...180, snap: 1, format: { String(format: "±%.0f°", $0) })
                    ScrubSlider(label: L("Sat. range", zh: "饱和度范围"), value: width(\.saturationWidth), range: 5...100, snap: 1, format: { String(format: "±%.0f", $0) })
                    ScrubSlider(label: L("Light. range", zh: "明度范围"), value: width(\.lightnessWidth), range: 5...100, snap: 1, format: { String(format: "±%.0f", $0) })
                    Hairline()
                }
                ScrubSlider(label: L("Hue", zh: "色相"), value: band(\.hue), range: -30...30, fine: true, snap: 1, format: { String(format: "%+.0f°", $0) })
                ScrubSlider(label: L("Saturation", zh: "饱和度"), value: band(\.saturation), range: -100...100, fine: true, snap: 5, format: { String(format: "%+.0f", $0) })
                ScrubSlider(label: L("Lightness", zh: "明度"), value: band(\.lightness), range: -100...100, fine: true, snap: 5, format: { String(format: "%+.0f", $0) })
            }
            .onDisappear { session.endPointPreview() }
            .onChange(of: session.selection) { _, _ in session.endPointPreview(); selected = 0 }
            .onChange(of: session.rightCollapsed) { _, hidden in if hidden { session.endPointPreview() } }
            .onChange(of: session.layerAdjustments.enabled) { _, enabled in if !enabled { session.endPointPreview() } }
            .onChange(of: session.layerAdjustments.pointColor) { _, point in
                if point == nil { session.endPointPreview(); selected = 0 }
                else { selected = 8 }
            }
            .onChange(of: selected) { _, index in if index < 8 { session.endPointPreview() } }
        }
    }

    private var pointMode: Bool { selected == 8 && session.layerAdjustments.pointColor != nil }
    private func width(_ key: WritableKeyPath<PointColor, Double>) -> Binding<Double> {
        Binding(get: { session.layerAdjustments.pointColor?[keyPath: key] ?? 5 }, set: {
            var a = session.layerAdjustments
            a.pointColor?[keyPath: key] = $0
            session.layerAdjustments = a
        })
    }
    private func band(_ key: WritableKeyPath<HSLBand, Double>) -> Binding<Double> {
        Binding(get: {
            let a = session.layerAdjustments
            if pointMode { return a.pointColor?.shift[keyPath: key] ?? 0 }
            return a.hsl[keyPath: HSLAdjustments.keys[min(selected, 7)]][keyPath: key]
        }, set: {
            var a = session.layerAdjustments
            if pointMode { a.pointColor?.shift[keyPath: key] = $0 }
            else { a.hsl[keyPath: HSLAdjustments.keys[min(selected, 7)]][keyPath: key] = $0 }
            session.layerAdjustments = a
        })
    }
}

struct PerspectiveSection: View {
    @Bindable var session: Session
    var body: some View {
        PanelSection(L("Perspective", zh: "透视校正"), key: "perspective", initiallyExpanded: false,
                     action: SectionAction(help: L(.helpReset), enabled: !session.decode.perspective.isNeutral) {
                         var d = session.decode; d.perspective = RawPerspective(); session.decode = d
                     }) {
            RailRows {
                ScrubSlider(label: L("Vertical", zh: "垂直"), value: axis(\.vertical), range: -30...30, snap: 1, format: { String(format:"%+.1f°",$0) })
                ScrubSlider(label: L("Horizontal", zh: "水平"), value: axis(\.horizontal), range: -30...30, snap: 1, format: { String(format:"%+.1f°",$0) })
                Text(L("RAW source correction, before film.", zh: "仅单张 RAW，在胶片模拟前校正。"))
                    .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText)
            }.disabled(!session.canCorrectPerspective)
        }
    }
    private func axis(_ key: WritableKeyPath<RawPerspective, Double>) -> Binding<Double> {
        Binding(get:{session.decode.perspective[keyPath:key]},set:{var d=session.decode;d.perspective[keyPath:key]=$0;session.decode=d})
    }
}

struct SceneCurveSection: View {
    @Bindable var session: Session
    var body: some View {
        PanelSection(L("Scene Curve", zh: "场景曲线"), key: "sceneCurve", initiallyExpanded: false,
                     action: SectionAction(help: L(.helpResetChannels), enabled: session.params.sceneCurve != CurveSet()) {
                         var p = session.params; p.sceneCurve = CurveSet(); session.params = p
                     }) {
            VStack(spacing: 6) {
                CurveEditor(session: session, scene: true)
                Text(L("−8 to +8 stops around film mid-grey, after Scene Placement and including Film Exposure. Before the film; not the print curve.",
                       zh: "以胶片中灰为中心 −8 至 +8 档；在场景放置之后，坐标包含胶片曝光补偿。作用于胶片前，与成片曲线不同。"))
                    .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText)
            }.padding(.horizontal, Theme.Metric.plotInset)
        }
    }
}

struct ChannelMixerSection: View {
    @Bindable var session: Session
    @State private var selected = ChannelMixer.Channel.red
    var body: some View {
        PanelSection(L("Channel Mixer", zh: "通道混合器"), key: "channelMixer", initiallyExpanded: false,
                     action: session.gradeReset(L(.helpReset)) { $0.channelMixer = ChannelMixer() }) {
            RailRows {
                Picker(L("Output", zh: "输出"), selection: $selected) {
                    ForEach(ChannelMixer.Channel.allCases) { c in Text(c.title).tag(c) }
                }.pickerStyle(.segmented)
                ForEach(ChannelMixer.Channel.allCases) { c in
                    ScrubSlider(label: c.title, value: coefficient(c), range: -100...100, fine: true, snap: 5,
                                format: { String(format: "%+.0f", $0) })
                }
                Text(L("Offsets from the identity matrix. Zero keeps the original channels.", zh: "相对于单位矩阵的百分比偏移；全部为零时保留原通道。"))
                    .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText)
            }
        }
    }
    private func coefficient(_ input: ChannelMixer.Channel) -> Binding<Double> {
        Binding(get: { session.layerAdjustments.channelMixer[selected][input] },
                set: { var a = session.layerAdjustments; a.channelMixer[selected][input] = $0; session.layerAdjustments = a })
    }
}
