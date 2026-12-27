//  The editor inspector. Section keys also own disclosure and resize preferences.
import SwiftUI

enum ParametersTab: String, CaseIterable, Identifiable {
    case presets, preDev, film, postDev, effects, crop
    var id: Self { self }

    @MainActor var title: String {
        switch self {
        case .presets: L("Presets", zh: "预设")
        case .preDev: L(.tabPreDev)
        case .film: L(.sectionFilm)
        case .postDev: L(.tabPostDev)
        case .effects: L("Effects", zh: "效果")
        case .crop: L("Crop", zh: "裁剪")
        }
    }
}

private struct CaptureOffBadge: View {
    let ink: Color

    var body: some View {
        Canvas { context, size in
            // The 28-unit drawing corresponds to a 14 pt badge on a Retina display.
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: size.width / 28, y: size.height / 28)
            var camera = Path(roundedRect: CGRect(x: -11, y: -4.8, width: 22, height: 13.1),
                              cornerRadius: 2)
            camera.addLines([CGPoint(x: -5, y: -4.8), CGPoint(x: -3.3, y: -7.4),
                             CGPoint(x: 3.3, y: -7.4), CGPoint(x: 5, y: -4.8)])
            camera.closeSubpath()
            context.fill(camera, with: .color(ink))
            context.stroke(camera, with: .color(ink), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
            context.fill(Path(ellipseIn: CGRect(x: -4.5, y: -3.2, width: 9, height: 9)),
                         with: .color(Theme.card))
            var slash = Path()
            slash.move(to: CGPoint(x: -9.3, y: -9.3))
            slash.addLine(to: CGPoint(x: 9.3, y: 9.3))
            context.stroke(slash, with: .color(Theme.card), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            context.stroke(slash, with: .color(ink), style: StrokeStyle(lineWidth: 2.55, lineCap: .round))
        }
    }
}

struct InspectorTabs: View {
    @Bindable var session: Session
    static let width: CGFloat = 66

    var body: some View {
        VStack(spacing: 4) {
            ForEach(ParametersTab.allCases) { tab in
                let selected = !session.rightCollapsed && session.inspectorTab == tab
                Button { session.toggleInspector(tab) } label: {
                    VStack(spacing: 4) {
                        InspectorGlyph(tab: tab).stroke(style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
                            .frame(width: 22, height: 22)
                            .overlay(alignment: .bottomTrailing) {
                                if tab == .preDev && !session.simulatesCapture {
                                    CaptureOffBadge(ink: selected ? Theme.accent : Theme.secondaryText)
                                        .frame(width: 14, height: 14)
                                        .background(Theme.card, in: Circle())
                                        .offset(x: 5, y: 3)
                                }
                            }
                            .accessibilityHidden(true)
                        Text(tab.title).font(Theme.Font.caption)
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(selected ? Theme.accent : Theme.secondaryText)
                    .background(selected ? Theme.accent.opacity(0.12) : .clear,
                                in: RoundedRectangle(cornerRadius: 5))
                    .overlay(alignment: .leading) {
                        if selected { Capsule().fill(Theme.accent).frame(width: 2, height: 18) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if tab == .postDev && session.layerAdjustments.enabled && !session.layerAdjustments.isNeutral {
                            Circle().fill(Theme.accent).frame(width: 5, height: 5).padding(5)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab == .preDev && !session.simulatesCapture
                    ? L("Pre-Dev, capture simulation off", zh: "显影前，模拟拍摄已关闭") : tab.title)
                .accessibilityIdentifier("inspector." + tab.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(width: Self.width)
        .railCard()
        .overlay(alignment: .leading) { VerticalHairline().allowsHitTesting(false) }
    }
}

struct RightPanel: View {
    @Bindable var session: Session
    @State private var offsets: [ParametersTab: CGFloat] = [:]

    private var captureModeTitle: String {
        if session.simulatesCapture { return L("Simulated re-exposure", zh: "模拟二次曝光") }
        return L("Direct exposure", zh: "原始曝光直通")
    }

    private var captureExplanation: String {
        if session.noFilm {
            return L("Enable film simulation to choose how to expose the image.",
                     zh: "先启用胶片模拟，再选择如何处理原片。")
        }
        if session.simulatesCapture {
            return L("Simulate photographing the scene again with a film camera. The film’s exposure latitude shapes the highlights and shadows for a closer match to its look.",
                     zh: "像用胶片相机再拍一次，并模拟胶片的宽容度范围，更贴近胶片的风格。")
        }
        return L("Apply the film to the photo as shot, keeping its exposure and white balance. Film and paper can still change the final brightness and color. Skipping re-exposure helps keep results consistent when editing a batch.",
                 zh: "沿用原片的曝光和白平衡，直接套用胶片效果。胶片和相纸仍会改变成片的亮度和颜色。由于不需要二次曝光，在批量编辑过程中效果更稳定。")
    }

    private var captureMode: some View {
        VStack(alignment: .leading, spacing: 15) {
            Toggle(isOn: $session.simulatesCapture) {
                Text(L("Simulate capture", zh: "模拟拍摄"))
                    .font(Theme.Font.sectionTitle).frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(Theme.accent)
            .disabled(session.selection == nil || session.batchExporting || session.noFilm)
            .accessibilityIdentifier("preDev.simulateCapture")
            if !session.noFilm {
                Text(captureModeTitle)
                    .font(Theme.Font.railTitle).foregroundStyle(Theme.accent)
            }
            Text(captureExplanation)
                .font(Theme.Font.captureNote)
                .foregroundStyle(Theme.text.opacity(0.82))
                .lineSpacing(8)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Theme.Metric.rowInset)
        .padding(.vertical, 22)
    }

    private func sections(for tab: ParametersTab) -> [(String, AnyView)] {
        var s: [(String, AnyView)] = []
        for section in tab.presetSections {
            let view: AnyView
            switch section {
            case .mode: continue // Pinned above the scrolling cards.
            case .manualInput:
                guard !session.simulatesCapture else { continue }
                view = AnyView(ManualInputSection(session: session))
            case .inputLatitude:
                guard session.simulatesCapture else { continue }
                view = AnyView(CameraSection(session: session))
            case .perspective:
                continue // Framing and perspective share the single-photo crop workspace.
            case .filmFormat:
                view = AnyView(FilmFormatSection(session: session))
            case .scenePlacement:
                guard session.simulatesCapture else { continue }
                view = AnyView(ScenePlacementSection(session: session))
            case .sceneCurve:
                guard session.simulatesCapture else { continue }
                view = AnyView(SceneCurveSection(session: session))
            case .film:
                view = AnyView(FilmSection(session: session))
            case .print:
                view = AnyView(PrintProfileSection(session: session))
            case .grain:
                view = AnyView(GrainSection(session: session))
            case .enlarger:
                view = AnyView(EnlargerSection(session: session))
            case .wb2:
                view = AnyView(WhiteBalanceSection(session: session))
            case .exposure2:
                view = AnyView(ExposureSection(session: session))
            case .hsl:
                view = AnyView(HSLSection(session: session))
            case .channelMixer:
                view = AnyView(ChannelMixerSection(session: session))
            case .curve:
                view = AnyView(CurveSection(session: session))
            case .colorbalance:
                view = AnyView(ColorBalanceSection(session: session))
            case .diffusion:
                view = AnyView(DiffusionSection(session: session))
            case .doubleExposure:
                view = AnyView(DoubleExposureSection(session: session))
            case .filmEdge:
                view = AnyView(FilmEdgeSection(session: session))
            case .paperBorder:
                view = AnyView(PaperBorderSection(session: session))
            case .lightLeaks:
                view = AnyView(LightLeakSection(session: session))
            case .dateBack:
                view = AnyView(DateBackSection(session: session))
            case .scratches:
                view = AnyView(ScratchSection(session: session))
            }
            s.append((section == .lightLeaks ? LightLeakSection.key : section.rawValue, view))
        }
        if tab == .preDev && FeatureFlags.toneMask { s.append(("toneMask", AnyView(ToneMaskSection(session: session)))) }
        if tab == .postDev && FeatureFlags.masks { s.append(("masks", AnyView(MasksSection(session: session)))) }
        if tab == .crop {
            if session.pair != nil {
                s.append((PairSection.key, AnyView(PairSection(session: session))))
            } else {
                s.append(("crop", AnyView(CropSection(session: session))))
                s.append(("perspective", AnyView(PerspectiveSection(session: session))))
                s.append(("cropAssist", AnyView(CropAssistSection(session: session))))
            }
        }
        return s
    }

    var body: some View {
        VStack(spacing: 0) {
            if session.inspectorTab == .presets {
                DevelopPresetsSection(session: session)
            } else {
                HStack {
                    Text(session.inspectorTab.title).font(Theme.Font.railTitle)
                    Spacer()
                    Button { session.toggleInspector(session.inspectorTab) } label: {
                        Label(L("Collapse", zh: "收起"), systemImage: "sidebar.right")
                            .font(Theme.Font.caption)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("inspector.collapse")
                }
                .padding(.horizontal, Theme.Metric.rowInset)
                .frame(height: Theme.Metric.panelHeaderHeight)
                .background(WindowDragHandle())
                Hairline()
                let tab = session.inspectorTab
                if tab == .preDev {
                    captureMode
                    Hairline()
                }
                InspectorPage(items: sections(for: tab), offset: Binding(
                    get: { offsets[tab, default: 0] },
                    set: { offsets[tab] = $0 }
                ))
                .environment(\.editorSections, tab != .crop)
                .id(tab)
                if session.showsSelectionSync {
                    Hairline()
                    SelectionSyncBar(session: session)
                }
            }
        }
        .disabled(session.rightCollapsed)
        .environment(\.railSliderMetrics, .parameters)
        .railCard()
    }
}

/// Only the current page is mounted, including its AppKit-backed controls.
private struct InspectorPage: View {
    let items: [(String, AnyView)]
    @Binding var offset: CGFloat
    @State private var position = ScrollPosition(edge: .top)
    @State private var restored = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.0) { index, entry in
                    if index > 0 { SectionDivider(above: items[index - 1].0) }
                    entry.1
                }
            }
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            max(0, geometry.contentOffset.y + geometry.contentInsets.top)
        } action: { _, y in
            if restored { offset = y }
        }
        .onAppear {
            if offset > 0 { position.scrollTo(y: offset) }
            restored = true
        }
    }
}

/// Six darkroom tools, drawn on the same 24-point grid.
private struct InspectorGlyph: Shape {
    let tab: ParametersTab

    func path(in rect: CGRect) -> Path {
        var p = Path()
        func line(_ points: CGPoint...) {
            guard let first = points.first else { return }
            p.move(to: first)
            for next in points.dropFirst() { p.addLine(to: next) }
        }
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, radius: CGFloat = 0) {
            p.addRoundedRect(in: CGRect(x: x, y: y, width: w, height: h),
                             cornerSize: CGSize(width: radius, height: radius))
        }
        switch tab {
        case .presets: // Two overlapping test prints, and a registration mark.
            line(pt(3, 16), pt(2, 4), pt(15, 3))
            box(6, 6, 15, 15, radius: 1)
            box(9, 9, 9, 6)
            line(pt(9, 18), pt(14, 18))
        case .preDev: // Iris blades around an open aperture.
            p.addEllipse(in: CGRect(x: 2, y: 2, width: 20, height: 20))
            for i in 0..<6 {
                let a = CGFloat(i) * .pi / 3
                func polar(_ r: CGFloat, _ angle: CGFloat) -> CGPoint {
                    pt(12 + r * cos(angle), 12 + r * sin(angle))
                }
                line(polar(9.9, a - 0.58), polar(4.4, a), polar(4.4, a + .pi / 3))
            }
        case .film: // 135 cartridge with the leader pulled out.
            box(3, 5, 10, 15, radius: 2)
            line(pt(5, 5), pt(5, 3), pt(11, 3), pt(11, 5))
            line(pt(13, 8), pt(21, 7), pt(21, 14), pt(18, 15), pt(18, 18), pt(13, 18))
            line(pt(6, 9), pt(10, 9)); line(pt(6, 16), pt(10, 16))
        case .postDev: // Enlarger on its column above a print easel.
            line(pt(4, 20), pt(4, 4), pt(14, 4), pt(14, 6))
            box(10, 6, 8, 4, radius: 1)
            line(pt(12, 10), pt(12, 12), pt(16, 12), pt(16, 10))
            line(pt(12, 15), pt(10, 18)); line(pt(16, 15), pt(18, 18))
            line(pt(2, 21), pt(21, 21))
        case .effects: // A light leak bleeding across the perforations.
            box(3, 3, 18, 18, radius: 1.5)
            for y in [5, 11, 17] { box(5, CGFloat(y), 2, 2, radius: 0.4) }
            p.move(to: pt(16, 3)); p.addQuadCurve(to: pt(12, 12), control: pt(9, 6))
            p.addQuadCurve(to: pt(14, 21), control: pt(16, 17))
            line(pt(17, 8), pt(16, 10))
        case .crop: // Opposing easel blades framing a composition guide.
            line(pt(2, 6), pt(18, 6), pt(18, 22))
            line(pt(6, 2), pt(6, 18), pt(22, 18))
            line(pt(10, 14), pt(15, 9)); line(pt(12, 9), pt(15, 9), pt(15, 12))
        }
        return p.applying(CGAffineTransform(scaleX: rect.width / 24, y: rect.height / 24))
    }
}
