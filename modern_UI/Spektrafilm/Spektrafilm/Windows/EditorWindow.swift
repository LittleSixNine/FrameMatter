//  The filmstrip shares the canvas width. The inspector fills the right edge.

import SwiftUI
import UniformTypeIdentifiers

struct EditorWindow: View {
    @Bindable var session: Session
    /// Opening the export page's scene. A `Window` scene is addressed by its
    /// id from anywhere with the environment, which is how this window hands
    /// the request on without either of them owning the other.
    @Environment(\.openWindow) private var openWindow

    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Group {
            if let projects = session.projects, projects.active == nil {
                ProjectHome(session: session, library: projects)
            } else {
                printLayout
            }
        }
        .alert(L("Project notice", zh: "项目提示"), isPresented: Binding(
            get: { session.projects?.message != nil },
            set: { if !$0 { session.projects?.message = nil } })) {
            Button(L("OK", zh: "知道了")) { session.projects?.message = nil }
        } message: { Text(session.projects?.message ?? "") }
        .sheet(isPresented: Binding(
            get: { session.syncFailure != nil },
            set: { if !$0 { session.syncFailure = nil } })) {
            SyncFailureSheet(session: session)
        }
        // A batch export writes whatever frame is open, with whatever it is
        // set to (`Session.batchExporting`): the editor is look-only until the
        // run finishes, so a slider or a click cannot land mid-file.
        .allowsHitTesting(!session.batchExporting)
        .onPreferenceChange(AdjustmentDragKey.self) { adjusting = $0 }
        .background(Theme.ground)
        // Above the browse/print switch, so the buttons are re-placed in
        // either state and the observer outlives every card that can fold.
        // See `TrafficLightAlignment` for why that matters.
        .background(
            TrafficLightAlignment(centreY: Theme.Metric.trafficLightCentreY,
                                  leading: Theme.Metric.trafficLightLeading)
                .frame(width: 0, height: 0)
        )
        .onAppear {
            let display = WorkflowPreferences.shared.value.display
            session.rightCollapsed = display.remember ? UserDefaults.standard.bool(forKey: "layout.rightCollapsed") : !display.inspector
            if !display.remember { session.filmstripCollapsed = !display.strip }
        }
        .onChange(of: WorkflowPreferences.shared.value.display.gray, initial: true) { _, gray in
            session.renderer.canvasGray = CanvasGround.encodedGray(gray)
            session.renderer.needsDraw?()
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .onExitCommand {
            if let projects = session.projects, projects.active == nil { return }
            if session.pointPickerActive || session.showPointRange { session.endPointPreview() }
            else if session.tool == .crop { session.cancelCrop() }
            else if CanvasArea.showsLatitude(for: session), session.latitude.collapseOverlay() { return }
            else if !session.endPlacement(), !session.rightCollapsed {
                session.toggleInspector(session.inspectorTab)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            let project = session.projects?.active?.id
            Task { @MainActor in
                var urls: [URL] = []
                for p in providers {
                    if let u = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                       let url = URL(dataRepresentation: u, relativeTo: nil) { urls.append(url) }
                }
                guard project == session.projects?.active?.id else { return }
                session.dropped(files: urls)
            }
            return true
        }
        // The export page is a window of its own (RFC-018 §6): with a
        // per-destination transform the canvas is a Display P3 proof of a
        // different thing, so the two are worth looking at side by side, which
        // a modal sheet over the editor forbids. `showExport` is unchanged and
        // still means "an export was asked for" — it is now consumed here
        // rather than presented, so ⌘E, the editor's menu item and the
        // toolbar's button all keep working without knowing the page moved.
        .onChange(of: session.projects?.active?.id) { old, _ in
            if old != nil { dismissWindow(id: ExportWindowID.scene) }
        }
        .onChange(of: session.showExport) { _, wanted in
            guard wanted else { return }
            session.showExport = false
            openWindow(id: ExportWindowID.scene)
        }
    }

    @State private var adjusting = false
    @State private var rightWidth = PanelWidthStore(name: "editor.right",
                                                    range: Theme.Metric.rightPanelRange)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var printLayout: some View {
        let width = session.snapshotPanelWidths ? rightWidth.range.standard : rightWidth.width
        return VStack(spacing: 0) {
            TopBar(session: session)
            Hairline(tier: .region)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    CanvasArea(session: session, adjusting: adjusting)
                    Hairline(tier: .region)
                    Filmstrip(session: session)
                        .frame(height: session.filmstripCollapsed ? Theme.Metric.filmstripControlsHeight
                                                                  : (Theme.Metric.filmstripControlsHeight + CGFloat(WorkflowPreferences.shared.value.display.thumb) + 10))
                }
                RightPanel(session: session)
                    .environment(\.colorBalanceWidth, ColorBalanceLayout.interior(panelWidth: width))
                    .frame(width: width)
                    .overlay(alignment: .leading) {
                        PanelResizeHandle(side: .leadingEdge, range: rightWidth.range, width: $rightWidth.width)
                    }
                    .overlay(alignment: .leading) { VerticalHairline().allowsHitTesting(false) }
                    .frame(width: session.rightCollapsed ? 0 : width, alignment: .trailing)
                    .clipped()
                    .allowsHitTesting(!session.rightCollapsed)
                    .accessibilityHidden(session.rightCollapsed)
                InspectorTabs(session: session)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: session.rightCollapsed)

        }
    }
}

/// One interval covers the decode and subsequent renders of the same photo.
/// After a drag, wait for an idle gap longer than the 350 ms input reopen
/// and 400 ms full-render debounce before admitting a new interval.
struct CanvasWorkTiming {
    enum Display { case hidden, compact, detailed }
    static let compactDelay: Duration = .milliseconds(500)
    static let detailDelay: Duration = .seconds(3)
    private(set) var started: ContinuousClock.Instant?
    private var immediate = false
    private var suppressDragWork = false
    private var idleSince: ContinuousClock.Instant?

    mutating func update(working: Bool, adjusting: Bool, exposure: Bool = false, now: ContinuousClock.Instant) {
        immediate = working && exposure
        if immediate {
            suppressDragWork = false
            idleSince = nil
            if started == nil { started = now }
        } else if adjusting {
            suppressDragWork = true
            idleSince = nil
            started = nil
        } else if !working {
            started = nil
            idleSince = now
        } else {
            if suppressDragWork, let idleSince, now - idleSince >= .milliseconds(600) {
                suppressDragWork = false
            }
            idleSince = nil
            if !suppressDragWork, started == nil { started = now }
        }
    }

    func display(at now: ContinuousClock.Instant) -> Display {
        guard let started, immediate || now - started >= Self.compactDelay else { return .hidden }
        return now - started >= Self.detailDelay ? .detailed : .compact
    }
}

struct CanvasProcessingHUD: View {
    let stage: Session.CanvasStage?
    let adjusting: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var timing = CanvasWorkTiming()
    @State private var display = CanvasWorkTiming.Display.hidden

    private struct Input: Equatable {
        let working: Bool
        let adjusting: Bool
        let exposure: Bool
    }

    var body: some View {
        let input = Input(working: stage != nil, adjusting: adjusting && stage != .exposure,
                          exposure: stage == .exposure)
        ZStack {
            if let stage, let start = timing.started, display != .hidden, !input.adjusting {
                let expanded = display == .detailed
                VStack(spacing: 12) {
                    HStack(spacing: 9) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text(expanded ? stage.title : L("Processing", zh: "正在处理"))
                            .font(.system(size: 13, weight: .semibold))
                        if expanded {
                            Spacer(minLength: 6)
                            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                                let elapsed = start.duration(to: .now).components
                                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                                Text(String(format: L("%.1f s", zh: "%.1f 秒"), seconds))
                                    .font(.system(size: 12, weight: .medium)).monospacedDigit()
                                    .foregroundStyle(Theme.accent)
                            }
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.85).fixedSize(horizontal: !expanded, vertical: true)
                    if expanded && !reduceMotion { activityLine }
                }
                .padding(.horizontal, 18)
                .frame(width: expanded ? 228 : 132, height: expanded && !reduceMotion ? 70 : 40)
                .foregroundStyle(.white)
                .background {
                    let shape = RoundedRectangle(cornerRadius: expanded ? 13 : 20, style: .continuous)
                    shape.fill(Color.black.opacity(0.55)).background(.thinMaterial, in: shape)
                        .overlay(shape.strokeBorder(.white.opacity(0.13)))
                        .shadow(color: .black.opacity(0.24), radius: 9, y: 3)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("canvas.processing")
                .transition(.opacity)
            }
        }
        .animation(reduceMotion || adjusting || input.exposure ? nil : .easeInOut(duration: 0.18), value: display)
        .animation(adjusting ? nil : .easeOut(duration: 0.14), value: input.working)
        .task(id: input) {
            timing.update(working: input.working, adjusting: input.adjusting, exposure: input.exposure, now: .now)
            display = timing.display(at: .now)
            guard let start = timing.started else { return }
            do {
                for delay in [CanvasWorkTiming.compactDelay, CanvasWorkTiming.detailDelay] {
                    try await Task.sleep(until: start.advanced(by: delay), clock: .continuous)
                    try Task.checkCancellation()
                    display = timing.display(at: .now)
                }
            } catch { return }
        }
    }

    private var activityLine: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            GeometryReader { bounds in
                let phase = context.date.timeIntervalSinceReferenceDate * Double.pi / 1.35
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(Theme.accent)
                    .frame(width: bounds.size.width * 0.34)
                    .offset(x: bounds.size.width * 0.33 * (1 - cos(phase)))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

/// The centre: the Metal view (or, in snapshot mode, an offscreen render of
/// it) with the four collapse tabs on its edges.
struct CanvasArea: View {
    @Bindable var session: Session
    var adjusting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var showsNavigator: Bool {
        session.selection != nil && !session.zoomLocked && session.viewportSnapshot.imageOverflowsCanvas
    }
    // Keep the top-right grip visible on upright and nearly square frames.
    private var cropNeedsCorner: Bool {
        guard let visit = session.cropVisit else { return false }
        if visit.preview { return true }
        let v = session.viewportSnapshot
        let r = visit.geometry.editCropRect(pivot: session.cropPivot, in: session.sourceImageSize)
        let corner = v.viewPoint(atImage: CGPoint(x: r.maxX * v.image.width, y: r.minY * v.image.height))
        let stack = CanvasBadges.stackHeight(badges: session.canvasBadges.count, histogram: true)
        return corner.x > v.viewport.width - CanvasBadges.reservedWidth - 10 && corner.y < stack + 10
    }
    @Environment(\.snapshotMode) private var snapshotMode
    @FocusState private var latitudeButtonFocused: Bool

    static func showsLatitude(for session: Session) -> Bool {
        session.selection != nil && session.latitudeExposureEnabled && session.tool != .crop
            && !session.showingOriginal && session.sidecar.state == .processed
    }

    private var showsLatitude: Bool { Self.showsLatitude(for: session) }

    private static let exposureIcon = Bundle.main
        .url(forResource: "exposure", withExtension: "svg", subdirectory: "Resources/Icons")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        ZStack {
            if snapshotMode {
                SnapshotCanvas(session: session)
            } else {
                MetalCanvasView(host: session)
            }
            // Handles, thirds grid and the straighten line. The shader does
            // the dimming; this does the lines, which want to stay crisp.
            if session.tool == .crop && !snapshotMode {
                CropOverlay(session: session)
            } else if FeatureFlags.masks && !snapshotMode && session.selectedMask != nil {
                MaskOverlay(session: session)
            }
            // Above both: the split's handle is a control, and it is the only
            // overlay that takes the mouse.
            //
            // Drawn in snapshot mode too, unlike the other two. The shader
            // puts the split at `ouv.x`, this puts the line at a view point,
            // and the two arithmetics are written in different files — so a
            // capture where the line does not sit on the seam is the only
            // thing that catches them disagreeing.
            CompareOverlay(session: session)
            // A pair's own marks: the + on an empty hole, the picked hole's
            // frame, the frame picker.
            if session.pair != nil { PairOverlay(session: session) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(PairDrop(session: session))
        // Everything in this stack is positioned in **view coordinates**, and
        // a view coordinate at high zoom is off the canvas: the crop frame's
        // corners, its grips and the mask handles all ran past the canvas edge
        // and were painted over the side panels and the toolbar. SwiftUI does
        // not clip by default; the canvas is the one place that must.
        //
        // Not the Metal view's problem — a `CAMetalLayer` cannot draw outside
        // itself (which is why a zoomed picture looks *cut off* at the canvas
        // edge rather than spilling, and why the crop tool's view is fitted to
        // the picture: `Renderer.fitRotatedPhoto`). This is the overlay half.
        .clipped()
        .overlay(alignment: .topLeading) {
            ZStack {
                if showsNavigator {
                    NavigatorSection(session: session)
                        .id(session.selection)
                        .padding(CanvasBadges.inset)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: showsNavigator)
            .allowsHitTesting(showsNavigator)
        }
        .overlay(alignment: .topTrailing) {
            // The finished picture's histogram heads the stack: it describes
            // the pixels on this canvas, as the tier badge under it does, so
            // it moved here from the right rail. No ground and no grid -- it
            // sits on the surround like the text below it. Not a hit target.
            VStack(alignment: .trailing, spacing: CanvasBadges.spacing) {
                if session.selection != nil && !cropNeedsCorner {
                    HistogramPlot(bins: session.histogram, channels: [.rgb],
                                  showGrid: false, showGround: false)
                        .frame(width: CanvasBadges.histogram.width,
                               height: CanvasBadges.histogram.height)
                        // A soft black haze, not a plate: blurred past its
                        // own edge so there is no outline to read, and dark
                        // enough that the lines hold over a white print.
                        .background {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.black.opacity(0.45))
                                .padding(-6)
                                .blur(radius: 10)
                        }
                }
                if let notice = session.importNotice {
                    badge(notice).task(id: notice) {
                        try? await Task.sleep(for: .seconds(4))
                        if !Task.isCancelled { session.importNotice = nil }
                    }
                }
                if !cropNeedsCorner, WorkflowPreferences.shared.value.display.info, let file = session.selection {
                    let size = session.decoded?.pixelSize ?? .zero
                    badge(file.lastPathComponent + "  " + String(Int(size.width)) + " × " + String(Int(size.height)))
                }
                if !cropNeedsCorner { ForEach(session.canvasBadges, id: \.self) { badge($0) } }
            }
            .padding(CanvasBadges.inset)
            .allowsHitTesting(false)
        }
        .overlay {
            let prefs = WorkflowPreferences.shared.value.display
            if !snapshotMode && prefs.hud && (prefs.exposureHUD || session.canvasStage != .exposure) {
                CanvasProcessingHUD(stage: session.canvasStage, adjusting: adjusting)
                    .id(session.selection)
                    .allowsHitTesting(false)
            }
        }
        // Contract §2's "a visible error rather than a blank canvas". Centred
        // and opaque, not a corner badge: the app is not going to render, and
        // a caption the user has to go looking for would leave them staring at
        // an empty canvas deciding the app is broken — which it is, but not in
        // a way they can act on without being told.
        .overlay {
            if let why = session.serviceBlocked {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(Theme.accent)
                    Text(L("The render service cannot be used", zh: "渲染服务无法使用"))
                        .font(Theme.Font.sectionTitle).foregroundStyle(Theme.text)
                    Text(why)
                        .font(Theme.Font.caption).foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center).frame(maxWidth: 380)
                    Button(L("Restart the render service", zh: "重启渲染服务")) { session.restartService() }
                        .buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.accent)
                        .padding(.top, 2)
                }
                .padding(20)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 8)
            }
        }
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 6) {
                if let warning = session.stockWarning {
                    Text(warning).font(Theme.Font.caption).foregroundStyle(Theme.text).lineLimit(2)
                        .padding(6).background(Theme.card.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
                        .frame(maxWidth: 360, alignment: .leading)
                }
                if showsLatitude, session.latitude.overlay.isOpen {
                    LatitudeSection(session: session, collapse: {
                        if session.latitude.collapseOverlay() { latitudeButtonFocused = true }
                    })
                    .id(session.selection)
                }
                HStack(alignment: .bottom, spacing: 6) {
                    if session.tool != .crop { CanvasZoomControls(session: session) }
                    if showsLatitude, session.latitude.overlay == .collapsed {
                        latitudeButton
                    }
                }
            }
            .padding(CanvasBadges.inset)
        }
        .overlay(alignment: .bottomTrailing) {
            if session.tool != .crop {
                OriginalPreviewButton(session: session)
                    .padding(CanvasBadges.inset)
            }
        }
    }

    private var latitudeButton: some View {
        let label = L("Adjust exposure", zh: "调整曝光")
        return Button {
            session.latitude.expandOverlay()
            if session.latitude.reply == nil, session.latitude.failure == nil { session.requestPrint() }
        } label: {
            Group {
                if let icon = Self.exposureIcon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "sun.max")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Theme.card, in: Circle())
                }
            }
            .frame(width: CanvasZoomControls.height, height: CanvasZoomControls.height)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focused($latitudeButtonFocused)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier("canvas.latitude.exposure")
    }

    /// Plain text, no capsule. The shadow is not a plate: it is what keeps a
    /// white word readable where the picture under the corner is white too.
    private func badge(_ text: String) -> some View {
        Text(text).font(Theme.Font.caption).foregroundStyle(Theme.text)
            .frame(height: CanvasBadges.height)
            .shadow(color: .black.opacity(0.6), radius: 1.5)
    }
}

private struct OriginalPreviewButton: View {
    @Bindable var session: Session
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        let available = session.selection != nil
        let help = L("Hold to view original", zh: "按住查看原图")
        Label(L(.actionOriginal), systemImage: "eye")
            .font(Theme.Font.caption)
            .foregroundStyle(session.showingOriginal ? Theme.accent : Theme.text)
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(Theme.card.opacity(0.92), in: Capsule())
            .contentShape(Capsule())
            .overlay {
                OriginalPressTarget(session: session)
                    .accessibilityHidden(true)
            }
            .onChange(of: activeState) { _, state in
                if state == .inactive { session.holdOriginalButton(false) }
            }
            .onDisappear { session.holdOriginalButton(false) }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(L(.actionOriginal))
            .accessibilityValue(session.showingOriginal ? L(.actionOriginal) : L(.actionDeveloped))
            .accessibilityAction { session.holdOriginalButton(!session.showingOriginal) }
            .disabled(!available)
            .rowEnabled(available)
            .help(help)
    }
}

private struct OriginalPressTarget: NSViewRepresentable {
    let session: Session

    final class Target: NSView {
        weak var session: Session?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { session?.holdOriginalButton(true) }
        override func mouseUp(with event: NSEvent) { session?.holdOriginalButton(false) }
    }

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ target: Target, context: Context) { target.session = session }
}

/// Snapshot stand-in: the renderer draws offscreen into an image at the
/// canvas's real size, so a capture shows the real render path.
///
/// It takes over `Renderer.needsDraw`, which in the running app is the
/// `MTKView`'s `scheduleDraw`. That is the whole point: the previous version
/// re-rendered on a hand-written list of properties — `previewSoft`,
/// `histogram`, `zoomPercent`, `detailTier`, `detailPending` — and so was
/// blind to every state that invalidates the canvas without touching one of
/// them. Masks were the case that found it: `--mask` captured an image with
/// no mask in it, and the feature was fine. Anything the renderer considers a
/// reason to redraw is now a reason to re-capture, with no list to maintain.
struct SnapshotCanvas: View {
    @Bindable var session: Session
    @State private var image: CGImage?
    @State private var revision = 0
    @State private var rendering = false
    /// The scene's own window does not draw. It is up too in a snapshot run,
    /// with a stand-in of its own at another size; the two
    /// share one renderer, and whichever appeared last took its redraw
    /// callback and its viewport -- when that was the scene's, the capture
    /// was of a canvas that never drew, and of a zoom fitted to another view.
    @Environment(\.snapshotCapture) private var capture

    var body: some View {
        GeometryReader { geo in
            Group {
                if let image { Image(decorative: image, scale: 2).resizable() } else { Theme.ground }
            }
            .onAppear { if capture { session.renderer.needsDraw = { revision &+= 1 } } }
            .onChange(of: geo.size, initial: true) { _, size in render(size) }
            .onChange(of: revision) { _, _ in render(geo.size) }
        }
    }

    private func render(_ size: CGSize) {
        guard capture, size.width > 1, size.height > 1 else { return }
        // A render can invalidate the canvas again (the detail tier swaps a
        // texture in), and that arrives here as another revision. One level
        // is enough; re-entering would be a loop.
        guard !rendering else { return }
        rendering = true
        defer { rendering = false }
        session.renderer.viewport.backingScale = 2
        session.renderer.viewport.resize(viewport: size)
        session.viewportChanged()
        image = session.renderer.renderOffscreen(size: size, backingScale: 2)?.makeCGImage()
    }
}

private struct SnapshotModeKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var snapshotMode: Bool { get { self[SnapshotModeKey.self] } set { self[SnapshotModeKey.self] = newValue } }
    /// False in the one window a snapshot run is not taken of (see `SnapshotCanvas`).
    var snapshotCapture: Bool { get { self[SnapshotCaptureKey.self] } set { self[SnapshotCaptureKey.self] = newValue } }
}

private struct SnapshotCaptureKey: EnvironmentKey { static let defaultValue = true }

/// The window's drag handle. `.windowStyle(.hiddenTitleBar)` removes the
/// titlebar a window is normally dragged by, and the strip reserved for the
/// traffic lights is SwiftUI content, which would otherwise eat the gesture.
/// `performDrag` hands it to the window server the way the real titlebar does.
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
        }
    }
}

private struct SyncFailureSheet: View {
    @Bindable var session: Session

    var body: some View {
        if let failure = session.syncFailure {
            VStack(alignment: .leading, spacing: 16) {
                Text(L("Could not sync \(failure.errors.count) photos", zh: "\(failure.errors.count) 张照片同步失败"))
                    .font(.title2.bold())
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(failure.errors.keys.sorted(by: { $0.path < $1.path }), id: \.self) { url in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(url.lastPathComponent).bold()
                                Text(url.deletingLastPathComponent().path).foregroundStyle(.secondary)
                                Text(failure.errors[url] ?? "")
                            }.textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 280)
                HStack {
                    Spacer()
                    Button(L("Close", zh: "关闭")) { session.syncFailure = nil }.keyboardShortcut(.cancelAction)
                    Button(L("Retry failed photos", zh: "仅重试失败照片")) { session.retryFailedSync() }
                        .disabled(session.batchExporting || failure.source != session.selection)
                        .keyboardShortcut(.defaultAction)
                }
            }.padding(24).frame(width: 510)
        }
    }
}
