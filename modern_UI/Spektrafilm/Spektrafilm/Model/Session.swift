// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

//  Session.swift — all application state, on the main actor.
//
//  One `Session` per app. It owns the library, the current frame's sidecar,
//  the renderer, the service client and the scheduler, and it is the only
//  thing views bind to. The flows worth knowing:
//
//    select(frame)  →  decode (Core Image, off main)  →  the display decode on canvas
//
//  Opening stops at the decode. The develop is the slow half of the path —
//  the *linear* decode rendered for the engine and the `open` that borrows
//  it — and it happens when someone asks for the print, not when they ask to
//  look at the frame. The display decode never reaches the engine:
//
//    Solve          →  linear decode → EngineFrame     →  engine open
//                   →  solve(exposure)                 →  the Exp. Comp. baseline
//                   →  solve(both)                     →  the enlarger filter pack
//                   →  reprint(live)                   →  print on canvas
//    params edit    →  the develop if the engine does not hold the frame yet,
//                      else scheduler.request         →  reprint/preview_render
//    adjustments    →  renderer.layer2 (no service)    →  redraw
//    decode edit    →  re-decode (both looks)          →  reopen
//    an edit settles→  reprint(preview resolution)      →  the full render follows
//    open(folder)   →  Browse, nothing rendered        →  select() enters Print

import AppKit
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers
import simd

@MainActor
@Observable
final class Session: CanvasHost {
    var projects: ProjectLibrary?
    var lastProjectSave: Date?
    var importNotice: String?
    var agentReadOnly = false
    private var workflow: WorkflowOptions { WorkflowPreferences.shared.value }
    private func importedFrames(_ frames: [Frame], into id: UUID, library: ProjectLibrary) throws -> [Frame] {
        let options = workflow.editing
        if options.preset != nil { reloadDevelopPresets() }
        return try library.imported(frames, into: id, options: options, presets: developPresets)
    }
    @ObservationIgnored private var projectSaveTask: Task<Void, Never>?
    // MARK: library
    private(set) var frames: [Frame] = [] { didSet { scheduleProjectSave() } }
    private(set) var frameStates: [URL: FrameState] = [:] { didSet { scheduleProjectSave() } }
    var selection: URL? { didSet { scheduleProjectSave() } }
    var filmstripFilter: FilmstripFilter = .all { didSet { scheduleProjectSave() } }
    var filmstripSort: FilmstripSort = .fileName { didSet { scheduleProjectSave() } }

    var filmstripFrames: [Frame] {
        filmstripSort.applied(to: frames.filter { filmstripFilter.includes(frameStates[$0.id] ?? .unprocessed) })
    }

    /// The picked frames, as a set. `selectedFrames` is the read side.
    ///
    /// `private(set)` on purpose. Only selection operations may move it:
    /// `click` and `selectAllFrames`, which are the person; `open(urls:)`,
    /// where a new folder is a new set; `remove(_:)`, where a frame that goes takes its membership
    /// with it; and `select(_:)`'s callers are deliberately *not* among them —
    /// putting a frame on the canvas is not picking it, which is the whole
    /// reason the export run can walk a batch without eating it. Writable from
    /// a view, this would be a fifth notion of "selected".
    private(set) var picked: Set<URL> = [] { didSet { scheduleProjectSave() } }

    /// Every picked frame, **in display order**.
    ///
    /// One property, so the filmstrip, the Browse grid and the export page
    /// cannot disagree about which photographs "the selected images" are —
    /// `notes.md` says "the export setting is applied to all the selected
    /// images", and RFC-017 §8 Q2 wants apply-to-all to take "the selection
    /// when there is one, the folder otherwise". When that lands this is its
    /// input; today the export page's batch is its only reader.
    ///
    /// Deliberately *not* `selection`. That one is what is on the canvas, and
    /// ⌘-click must be able to grow this set without moving it (`notes.md`:
    /// "the viewed image stays as the one the user is previously on").
    var selectedFrames: [URL] { filmstripSort.applied(to: frames.filter { picked.contains($0.id) }).map(\.id) }

    /// Membership alone. The export page's grids want this and not `framing`:
    /// they draw every chosen frame the same way (`notes.md`) rather than
    /// distinguishing the one on the canvas.
    func isPicked(_ url: URL) -> Bool { picked.contains(url) }

    /// How a cell is framed, from the one place that knows.
    ///
    /// Both surfaces ask this, so "the filmstrip and Browse agree" is a
    /// property of the code rather than a convention two files keep in step
    /// by hand — which is what the two of them have failed to do before.
    func framing(of url: URL) -> FrameFraming {
        if url == selection { return .open }
        return picked.contains(url) ? .picked : .none
    }

    var libraryTitle: String = ""

    // MARK: the current frame
    var sidecar = Sidecar() {
        didSet {
            if oldValue.params.simulateCapture != sidecar.params.simulateCapture {
                cancelBalanceMeasurement()
                resetLatitudeExposurePreview()
                latitude.clear()
                // Pair exposure is baked into the uploaded strip. Reopen it
                // when either direction changes, even with identical wire fields.
                if pair != nil {
                    pairExposureTask?.cancel()
                    releaseEngineFrame()
                }
            }
            if oldValue.noFilm != sidecar.noFilm { applyNoFilm() }
            if oldValue.paperBorder != sidecar.paperBorder { renderer.paperBorder = sidecar.paperBorder }
        }
    }

    var paperBorder: PaperBorder? {
        get { sidecar.paperBorder }
        set {
            guard newValue != sidecar.paperBorder else { return }
            if newValue != nil && params.filmEdge.active {
                // Use the normal gate transition, including the paired-frame
                // path, reprint and undo snapshot, before applying the paper.
                params.filmEdge.active = false
            } else {
                pushUndo()
            }
            sidecar.paperBorder = newValue
            scheduleSave()
        }
    }
    /// "Don't apply film simulation" (`Sidecar.noFilm`), for the menu.
    var noFilm: Bool {
        get { sidecar.noFilm }
        set { guard newValue != sidecar.noFilm else { return }
              pushUndo()
              sidecar.noFilm = newValue
              if let url = selection, let tex = newValue ? renderer.original : renderer.live {
                  updateThumbnail(url, from: tex)
              }
              scheduleSave() }
    }
    /// The canvas and the thumbnail follow the flag: the decode is the
    /// picture, at the photograph's own size, under the frame's geometry.
    private func applyNoFilm() {
        renderer.noFilm = sidecar.noFilm
        if sidecar.noFilm { resetLatitudeExposurePreview() }
        // Without a film edge or the date the print is the decode's shape,
        // so only the source of Layer 2 changes.
        if geometryIsInTheNegative { syncFilmEdgeFraming() }
    }
    /// The half-frame pair on the canvas, when the open item is one (its file
    /// is `selection`), and the layer its section is showing.
    private(set) var pair: HalfFramePair?
    var pairLayer = PairLayer.film { didSet { if pairLayer != oldValue { pairLayerChanged() } } }
    /// The right hole's frame's EXIF: its date, for the strip's second imprint.
    private(set) var pairRightExif: EXIFReadout?
    @ObservationIgnored private var pairExposureTask: Task<Void, Never>?
    @ObservationIgnored private(set) var pairMeterRuns = 0
    // Reopens, renders and a requested solve can overlap. Each completion
    // releases only its own work, never another task's busy indicator.
    private var openDepth = 0
    private var renderDepth = 0
    private var solveRequested = false
    /// The engine's last print of the pair and the generation it landed with:
    /// what a frame's print or grade is composed over again.
    @ObservationIgnored private var pairLastRender: (outcome: RenderOutcome, generation: Int)?
    @ObservationIgnored private var pairComposeTask: Task<Void, Never>?
    /// Whether the canvas is showing a picture cut together from the frames'
    /// own prints (already graded), rather than the engine's one print.
    @ObservationIgnored private var pairShowsComposite = false
    /// Placement mode on a pair, the drag in flight, and where the engine put
    /// the gates on the strip (normalised to the canvas).
    var pairPlacing = false
    /// The hole whose Add Frame picker is open on the canvas.
    var pairPicker: HalfFramePair.Side?
    private(set) var pairDrag: PairDrag?
    @ObservationIgnored private var draggedFrameBox: URL?
    /// The wheel's, the pinch's and a slider's change to a placement is one
    /// gesture: shown as it goes, written once it stops.
    @ObservationIgnored private var pairPlacementTask: Task<Void, Never>?
    private(set) var pairGates: [CGRect] = []
    var params: FilmParams {
        get { sidecar.params }
        set { guard newValue != sidecar.params else { return }
              if latitude.exposureDraft != nil ||
                  (latitude.pendingExposure != nil && latitude.pendingExposure != newValue.exposureCompensationEV) {
                  resetLatitudeExposurePreview()
              }
              pushUndo()
              // The film edge takes the crop into its gate and gives it back
              // (`Session+FilmEdge.swift`); the geometry moves before the
              // params land, so the develop below cuts the new framing.
              filmEdgeWillChange(from: sidecar.params, to: newValue)
              let inputChanged = sidecar.requiresInputReopen(for: newValue, pair: pair != nil)
              sidecar.params = newValue
              renderer.geometry = canvasGeometry
              if inputChanged {
                  wantsDevelop = true
                  scheduleReopen()
              } else { requestPrint() }
              markStale()
              scheduleSave() }
    }
    var adjustments: Adjustments {
        get { sidecar.adjustments }
        set { guard newValue != sidecar.adjustments else { return }
              pushUndo()
              // A pair's grade is in the picture it composes, frame by frame;
              // the canvas draws that picture with none of its own.
              if pair != nil {
                  sidecar.adjustments = newValue
                  scheduleSave()
                  recomposePair()
                  renderer.needsDraw?()
                  return
              }
              let curvesChanged = newValue.curves != sidecar.adjustments.curves
              sidecar.adjustments = newValue
              renderer.layer2 = newValue.uniforms
              renderer.hsl = newValue.colorUniforms
              if curvesChanged { renderer.setCurves(newValue.curves) } else { renderer.needsDraw?() }
              scheduleSave() }
    }
    /// One direct-input adjustment for the photo or the complete half-frame strip.
    var manualInput: ManualInput {
        get { sidecar.decode.manualInput }
        set {
            guard selection != nil, !params.simulateCapture, newValue != manualInput else { return }
            let was = sidecar.renderDecode
            let exposureChanged = newValue.exposure != manualInput.exposure
            let reset = newValue.isNeutral
            if reset { lastUndoAt = .distantPast }
            pushUndo()
            sidecar.decode.manualInput = newValue
            if reset { lastUndoAt = .distantPast }
            scheduleSave()
            if was != sidecar.renderDecode { scheduleReopen(exposure: exposureChanged) }
        }
    }

    var canCorrectPerspective: Bool { pair == nil && selection != nil && nativeSourceSize != nil }
    var canApplyRAW: Bool {
        pair == nil && (decoded?.isRAW ?? ImageDecoder.rawExtensions.contains(selection?.pathExtension.lowercased() ?? ""))
    }

    var decode: DecodeSettings {
        get {
            guard var d = focusHole?.decode else { return sidecar.decode }
            // As shot: the camera's own values, as a frame's decode carries
            // them once it has landed.
            if d.whiteBalance == .asShot, let shot = asShotWhiteBalance { d.temperature = shot.temperature; d.tint = shot.tint }
            return d
        }
        set {
              guard newValue.perspective == decode.perspective || canCorrectPerspective || newValue.perspective.isNeutral else { return }
              // On a pair the white balance and lens correction are the
              // picked frame's own, written to that frame.
              if pair != nil { setFocusDecode(newValue); return }
              guard newValue != sidecar.decode else { return }
              pushUndo()
              sidecar.decode = newValue; scheduleSave(); scheduleReopen() }
    }
    /// Crop, straighten, quarter turns and flips. Every mutation goes
    /// through `Geometry`'s own fitted-by-construction methods, so nothing
    /// assigned here can put a corner outside the frame.
    var geometry: Geometry {
        get { cropVisit?.geometry ?? sidecar.geometry }
        set {
              if let visit = cropVisit {
                  guard visit.url == selection, visit.geometry != newValue else { return }
                  let wasFraming = filmEdgeFraming
                  visit.geometry = filmEdgeHoldsFrame && newValue.lockedRatio == nil
                    ? Self.gateFramed(newValue, format: params.filmEdge, imageSize: sourceImageSize) : newValue
                  renderer.geometry = visit.geometry
                  if filmEdgeFraming != wasFraming { syncFilmEdgeFraming(); updateCropProjection() }
                  return
              }
              guard newValue != sidecar.geometry else { return }
              pushUndo()
              sidecar.geometry = newValue
              // Before the canvas is told: whether the engine's frame is cut
              // by this geometry is resolved from it (`dateBack.framing`).
              let wasFraming = filmEdgeFraming
              resolveFilmEdge()
              renderer.geometry = canvasGeometry
              // The date alone cuts the frame only once the crop is not the
              // whole frame, so the first ratio chosen in the tool turns
              // framing on mid-session (and "Original" turns it off). The
              // canvas must swap to the decode then, not on the next entry:
              // left on the print, the whole frame jumped under the crop.
              if filmEdgeFraming != wasFraming { syncFilmEdgeFraming() }
              // A crop changes the physical scale only if the user has said
              // it should (`physicalAspect`). Off — the default — this is a
              // no-op, and the check is here rather than inside so that the
              // common case does not walk the arithmetic on every drag event.
              // Not under a film edge: the engine sizes the film from the
              // gate then and ignores `film_format_mm` (API-SPEC §13).
              if (sidecar.params.cropScaleOverride ?? Session.recalculateEffectsAfterCrop) && !sidecar.params.filmEdge.effective {
                  recomputeFilmFormat()
              }
              // With a film edge, or the date alone, the crop is in the
              // negative: a new one is a develop — once, when the crop tool
              // lets go of it.
              if geometryIsInTheNegative && tool != .crop { requestPrint(); markStale() }
              // Resolving a downstream crop can update dormant frame metadata without changing the engine wire.
              if params != scheduler.sent && params.delta(from: scheduler.sent).delta.isEmpty { scheduler.request(params) }
              scheduleSave() }
    }
    /// The live tier's pixel size, which is what the geometry is normalised
    /// against. Zero before the first image lands.
    ///
    /// While the canvas shows a film edge the renderer's frame is the film
    /// canvas, which the geometry knows nothing about: the crop is still the
    /// photograph's, so it is measured against the photograph.
    var sourceImageSize: CGSize {
        if tool == .crop || filmEdgeShowsFilm, let native = nativeSourceSize { return native }
        return renderer.sourceSize ?? .zero
    }

    /// The frame's **own** pixels, whatever tier is on the canvas, or nil
    /// before a decode has landed.
    ///
    /// `renderer.sourceSize` is the size the viewport is expressed against,
    /// and since D4 that is the native frame: "100 %" has to mean one native
    /// pixel per device pixel while a 1600 px live tier of a 6000 px frame is
    /// on screen, not one *texture* pixel. A nil means "the frame's size is
    /// not known yet", and the callers pass it as "leave the size alone".
    var nativeSourceSize: CGSize? { decoded?.pixelSize ?? displaySourceSize }

    // MARK: masks (蒙版) — Layer 2, local
    //
    // A mask is a region plus its own adjustments (`Model/Mask.swift`), so it
    // runs in the same kernel the right panel does and reaches no service.
    // Everything here is one write path: change the list, repack, redraw.

    var masks: [EditMask] {
        get { sidecar.masks }
        set { guard newValue != sidecar.masks else { return }
              pushUndo()
              sidecar.masks = newValue
              syncMasks()
              scheduleSave() }
    }
    /// The mask being edited. Its region is tinted red on the canvas (unless
    /// the overlay is off) and its handles are draggable.
    var selectedMaskID: UUID? { didSet { guard oldValue != selectedMaskID else { return }; syncMasks() } }
    /// The red coverage tint. Every editor has one and every editor's users
    /// turn it off, so it is a toggle rather than a mode.
    var maskOverlayVisible = true { didSet { guard oldValue != maskOverlayVisible else { return }; syncMasks() } }
    /// The colour-range component waiting for an eyedropper click, if any.
    var maskColorPick: UUID?

    var selectedMask: EditMask? {
        get { masks.first { $0.id == selectedMaskID } }
        set {
            guard let newValue, let i = masks.firstIndex(where: { $0.id == newValue.id }) else { return }
            var list = masks; list[i] = newValue; masks = list
        }
    }

    /// Repack for the kernel. Disabled and empty masks are dropped here
    /// rather than branched on per pixel, so the shader's loop is only over
    /// masks that can actually do something.
    private func syncMasks() {
        // `FeatureFlags.masks` is off while the user redesigns the system.
        // The sidecar still carries whatever masks it had — nothing is
        // deleted — but none of them reaches a pixel, so a frame saved with
        // masks looks the same as one saved without while the feature is
        // withdrawn. That is the difference between hiding a feature and
        // hiding its effect, and only the second one is honest.
        guard FeatureFlags.masks else {
            guard !renderer.masks.isEmpty || renderer.maskOverlay >= 0 else { return }
            renderer.masks = []
            renderer.maskOverlay = -1
            renderer.needsDraw?()
            return
        }
        let live = masks.filter { $0.enabled && !$0.isEmpty }.prefix(EditMask.maxCount)
        renderer.masks = live.map { $0.uniform() }
        renderer.maskOverlay = maskOverlayVisible
            ? Int32(live.firstIndex { $0.id == selectedMaskID }.map(Int32.init) ?? -1)
            : -1
        renderer.needsDraw?()
    }

    /// The draggable grips on the selected mask's geometry, in
    /// source-normalised coordinates. `CanvasNSView` hit-tests these and
    /// `MaskOverlay` draws them, so the two cannot disagree about where a
    /// grip is.
    var maskHandles: [MaskHandle] {
        guard FeatureFlags.masks else { return [] }
        guard let m = selectedMask, m.enabled, sourceImageSize.width > 1 else { return [] }
        let size = sourceImageSize
        return m.components.flatMap { c -> [MaskHandle] in
            switch c.kind {
            case .linearGradient:
                [MaskHandle(component: c.id, role: .a, position: c.a),
                 MaskHandle(component: c.id, role: .b, position: c.b)]
            case .radialGradient:
                [MaskHandle(component: c.id, role: .centre, position: c.a),
                 MaskHandle(component: c.id, role: .radiusX, position: MaskGeometry.point(on: c, at: 0, imageSize: size)),
                 MaskHandle(component: c.id, role: .radiusY, position: MaskGeometry.point(on: c, at: .pi / 2, imageSize: size)),
                 MaskHandle(component: c.id, role: .rotate, position: MaskGeometry.point(on: c, at: 0, scale: 1.3, imageSize: size))]
            default: []
            }
        }
    }

    /// Apply a grip drag. `n` is where the pointer is, source-normalised.
    func maskHandleDragged(_ h: MaskHandle, to n: CGPoint) {
        guard var m = selectedMask, let i = m.components.firstIndex(where: { $0.id == h.component }) else { return }
        var c = m.components[i]
        let size = sourceImageSize
        // Long-edge units, matching `toLongEdge` in the shader — the radii
        // are in them, so the arithmetic has to be too or a drag on a 3:2
        // frame resizes the wrong axis.
        let long = max(size.width, size.height)
        let sx = size.width / long, sy = size.height / long
        switch h.role {
        case .a: c.a = n
        case .b: c.b = n
        case .centre:
            let d = CGSize(width: n.x - c.a.x, height: n.y - c.a.y)
            c.a = n
            // A linear component in the same mask does not move with a
            // radial's centre, but a radial's own geometry is its centre, so
            // there is nothing else to carry.
            _ = d
        case .radiusX, .radiusY, .rotate:
            let dx = (n.x - c.a.x) * sx, dy = (n.y - c.a.y) * sy
            if h.role == .rotate {
                c.angle = atan2(dy, dx) * 180 / .pi
            } else {
                let a = c.angle * .pi / 180
                let ex = dx * cos(a) + dy * sin(a)
                let ey = -dx * sin(a) + dy * cos(a)
                if h.role == .radiusX { c.radii.width = max(abs(ex), 0.01) }
                else { c.radii.height = max(abs(ey), 0.01) }
            }
        }
        m.components[i] = c
        selectedMask = m
    }

    func addMask(_ kind: MaskComponentKind) {
        guard masks.count < EditMask.maxCount else {
            lastError = "Eight masks is the limit."
            return
        }
        var m = EditMask.make(kind)
        // Names repeat in Lightroom too, but a number is worth more than a
        // second "Radial Gradient" in the list.
        let n = masks.filter { $0.name.hasPrefix(kind.label) }.count
        if n > 0 { m.name = "\(kind.label) \(n + 1)" }
        masks.append(m)
        selectedMaskID = m.id
    }

    func deleteMask(_ id: UUID) {
        masks.removeAll { $0.id == id }
        if selectedMaskID == id { selectedMaskID = masks.last?.id }
    }

    func duplicateMask(_ id: UUID) {
        guard masks.count < EditMask.maxCount, var m = masks.first(where: { $0.id == id }) else { return }
        m.id = UUID()
        m.name += " copy"
        m.components = m.components.map { var c = $0; c.id = UUID(); return c }
        masks.append(m)
        selectedMaskID = m.id
    }
    private let decodeResidency: DecodeResidency
    var decoded: DecodedImage? { decodeResidency.image }
    /// The source's native long edge. The escalation decision is about the
    /// *file's* resolution, not the live tier's 1600 px: a 45 MP frame needs a
    /// real render long before a 2 MP one does.
    private(set) var sourceLongEdge: CGFloat = 0
    private(set) var exif: EXIFReadout?

    // MARK: ui state
    //
    // Keys are namespaced. The previous version of this app shipped under the
    // same bundle identifier and left its own `leftCollapsed`,
    // `filmstripCollapsed`, `dock.*` and `panel.*` values behind, so an
    // unprefixed key is not this app's state — it is whatever that build last
    // wrote, and it opened this one with both panels and the filmstrip folded
    // away for no reason the user could see.
    nonisolated static let uiKey = "ui2."
    var inspectorTab: ParametersTab = .film
    private var previousInspectorTab: ParametersTab = .film
    var rightCollapsed = false {
        didSet { if projects != nil && workflow.display.remember { UserDefaults.standard.set(rightCollapsed, forKey: "layout.rightCollapsed") } }
    }

    func showInspector(_ tab: ParametersTab) {
        if inspectorTab != .crop { previousInspectorTab = inspectorTab }
        inspectorTab = tab
        rightCollapsed = false
        if tab == .crop {
            if pair != nil {
                if !pairPlacing { togglePairPlacing() }
            } else if tool != .crop { tool = .crop }
        } else {
            if tool == .crop { commitCrop() }
            if pairPlacing { _ = endPlacement() }
        }
    }

    func toggleInspector(_ tab: ParametersTab) {
        if !rightCollapsed && inspectorTab == tab {
            rightCollapsed = true
            if tool == .crop { commitCrop() }
            if pairPlacing { _ = endPlacement() }
        } else {
            showInspector(tab)
        }
    }

    var topCollapsed = UserDefaults.standard.bool(forKey: Session.uiKey + "topCollapsed") { didSet { UserDefaults.standard.set(topCollapsed, forKey: Session.uiKey + "topCollapsed") } }
    var filmstripCollapsed = UserDefaults.standard.bool(forKey: Session.uiKey + "filmstripCollapsed") { didSet { UserDefaults.standard.set(filmstripCollapsed, forKey: Session.uiKey + "filmstripCollapsed") } }
    /// Snapshot mode only: hold both rails at `PanelWidthRange.standard`.
    ///
    /// A rail's width is the user's and persists, so a rail dragged wide in
    /// some earlier session would be what every capture measured — the same
    /// defect the collapse flags had, which cost a round of "the layout
    /// drifted" before anyone noticed a card was simply absent. A capture is
    /// a check against the drawing, and the drawing's width is `standard`.
    var snapshotPanelWidths = false

    var tool: CanvasTool = .select {
        didSet {
            guard oldValue != tool else { return }
            // A pair has no crop: the tool's button and key are its placement
            // mode, where each picture is moved under its own hole.
            if tool == .crop, pair != nil { tool = oldValue; togglePairPlacing(); return }
            if oldValue == .crop, inspectorTab == .crop, !rightCollapsed {
                inspectorTab = previousInspectorTab
            }
            if tool == .crop {
                comparing = false
                curvePickerActive = false
                wbPickerActive = false
                endPointPreview()
                cropVisit = CropWorkspace(url: selection, geometry: sidecar.geometry,
                                          perspective: sidecar.decode.perspective)
                renderer.cropPhotoSize = nativeSourceSize
                renderer.geometry = geometry
                renderer.editingCrop = true
                cropPivot = renderer.cropPivot
                if geometryIsInTheNegative { syncFilmEdgeFraming() }
                updateCropProjection()
                refreshCropGate()
            } else if oldValue == .crop {
                finishCropVisit()
            }
            renderer.needsDraw?()
        }
    }

    private(set) var cropVisit: CropWorkspace?
    var cropGrid: CropGrid = .thirds
    var cropShade: Double = 60 { didSet { renderer.cropShade = Float(cropShade / 100) } }
    private var discardCrop = false

    private func finishCropVisit() {
        let visit = cropVisit
        let apply = !discardCrop && visit?.url == selection
        discardCrop = false
        visit?.stop()
        cropVisit = nil
        straightenPreview = nil
        renderer.editingCrop = false
        renderer.cropLocked = false
        renderer.cropResult = false
        renderer.cropGate = nil
        renderer.cropInput = nil
        renderer.cropProjection = matrix_identity_float3x3
        renderer.cropPhotoSize = nil
        let changed = apply && visit?.geometry != sidecar.geometry
        let projectionChanged = apply && visit?.perspective != sidecar.decode.perspective
        if let visit, changed || projectionChanged {
            lastUndoAt = .distantPast
            pushUndo()
            sidecar.geometry = visit.geometry
            sidecar.decode.perspective = visit.perspective
            resolveFilmEdge()
            if (params.cropScaleOverride ?? Self.recalculateEffectsAfterCrop) && !params.filmEdge.effective {
                recomputeFilmFormat(beforeOpen: true)
            }
            lastUndoAt = .distantPast
            scheduleSave()
        }
        renderer.geometry = canvasGeometry
        if geometryIsInTheNegative { syncFilmEdgeFraming() }
        if projectionChanged {
            // As with other input edits, a photo still showing its decode
            // stays in that mode. Reopen re-develops existing prints.
            markStale()
            scheduleReopen()
        } else if changed {
            if geometryIsInTheNegative || params.filmFormatMM != scheduler.sent.filmFormatMM {
                requestPrint()
                markStale()
            } else if params != scheduler.sent && params.delta(from: scheduler.sent).delta.isEmpty {
                scheduler.request(params)
            }
        }
    }

    /// Show what the crop tool frames under a film edge or the date: the
    /// undeveloped decode while framing, the film canvas otherwise, with the
    /// viewport expressed against whichever it is.
    private func syncFilmEdgeFraming() {
        renderer.showOriginal = showingOriginal || filmEdgeFraming
        renderer.geometry = canvasGeometry
        if let live = renderer.live {
            renderer.setLive(live, logical: filmEdgeFraming || sidecar.noFilm ? nativeSourceSize
                             : filmCanvasLogicalSize(for: live, frame: nativeSourceSize))
        }
        // The frame the view is expressed against may have just changed
        // shape; in the tool the view is locked to the whole photograph.
        renderer.fitRotatedPhoto()
    }
    var zoomLocked: Bool { tool == .crop }

    func commitCrop() {
        guard tool == .crop else { return }
        tool = .select
    }

    func cancelCrop() {
        guard tool == .crop else { return }
        discardCrop = true
        tool = .select
    }

    /// An observable mirror of the renderer's viewport, so `CropOverlay` can
    /// draw handles in view coordinates. The renderer is not `@Observable`
    /// and should not become so — it is touched per draw.
    private(set) var viewportSnapshot = ViewportState()
    /// The Latitude section's measurement and Scene Placement's refusals
    /// (`Model/Latitude.swift`).
    let latitude = LatitudeModel()
    /// The crop tool's pivot, mirrored from the renderer for the same reason
    /// and the same audience: the overlay draws in edit space, which is a
    /// rotation about this point. The renderer owns it — it feeds the uniform
    /// and carries the re-pivot rule — and every change it makes to it is
    /// accompanied by a viewport change, so this stays current through
    /// `viewportChanged` (plus the tool's own entry, which moves nothing).
    private(set) var cropPivot = CGPoint(x: 0.5, y: 0.5)
    /// The ⌘-drag straighten line, while one is being drawn.
    private(set) var straightenPreview: StraightenLine?
    /// Which executor the service is rendering with, once `open` has said.
    /// Shown in the status bar: "it feels slow" is not diagnosable without
    /// it, and the app ran a whole session on the CPU core because nothing
    /// asked.
    private(set) var backend: Capabilities.Backend?
    var renderCore: String? { backend?.renderCore }
    var curvePickerActive = false
    var showClipping = false {
        didSet { renderer.showClipping = showClipping }
    }
    var pointPickerActive = false
    var pointMessage: String?
    var showPointRange = false { didSet { renderer.showPointRange = showPointRange } }
    func endPointPreview() {
        pointPickerActive = false
        showPointRange = false
        pointMessage = nil
    }
    var wbPickerActive = false
    private(set) var measuringBalance = false
    private(set) var balanceMessage: String?
    @ObservationIgnored private var balanceTask: Task<Void, Never>?
    var pickerActive: Bool { pointPickerActive || curvePickerActive || wbPickerActive || maskColorPick != nil }
    var zoomPercent = 100
    var isFit = true
    /// Mirrors `Renderer.showOriginal` so the canvas badge can react: the
    /// renderer is a plain class, not `@Observable`.
    private var originalKeyHeld = false
    private var originalButtonHeld = false
    var showingOriginal: Bool { originalKeyHeld || originalButtonHeld }

    /// The status badges in the canvas's top-right corner, top to bottom.
    ///
    /// One list rather than conditions written into the view, because two
    /// things need it: the badge stack draws it, and `CompareOverlay` moves
    /// its "After" label out from under it — at 200 % the picture fills the
    /// canvas, its top-right corner *is* the canvas's, and "After" and "full"
    /// were drawn on top of each other.
    var canvasBadges: [String] {
        var badges: [String] = []
        // Space is a decode-vs-print comparison, and the spec's "show
        // original" was ambiguous about which; the label says which
        // (HANDOFF §6) — and that the decode is Apple's rendering of it.
        if showingOriginal { badges.append("original · decode") }
        if showClipping && !showingOriginal && tool != .crop && selection != nil {
            badges.append(L("Clipping · blue / red", zh: "裁切提示 · 蓝色为纯黑，红色为通道触顶"))
        }
        if fullPending {
            badges.append("full resolution…")
        } else if renderer.showsFullRender {
            badges.append("full")
        }
        if previewSoft && selection != nil { badges.append("preview") }
        // RFC-016 §11.5: "a refusal is a visible event, not a log line". Both
        // of these ride the badge stack that `EditorWindow` already draws —
        // the existing surface, not a second one — and both clear when the
        // frame they are about changes.
        if let refusal { badges.append(refusal.badge) }
        if memoryWarning != nil { badges.append("low memory headroom") }
        return badges
    }

    /// A frame the app declined to render, and why (§11.5). Set from
    /// `EngineMessage`'s classification rather than by matching text here, so
    /// the badge, the sentence in the status bar and the `error` record cannot
    /// disagree about what happened.
    private(set) var refusal: Refusal?
    struct Refusal: Equatable, Sendable {
        var badge: String
        var message: String
        var kind: EngineMessage.Kind
    }

    /// A projected peak that does not fit (§11.5): a warning the user can
    /// override, not a refusal. Nil when the last forecast fitted.
    private(set) var memoryWarning: String?
    /// True while the frame on screen is over the reserve and the user has not
    /// said to go ahead anyway.
    var canOverrideMemoryWarning: Bool { memoryWarning != nil }

    /// "Proceed anyway" (§11.5). The warning stays a *warning*: nothing was
    /// ever blocked, so the override is a dismissal plus a record — and the
    /// log keeps the fact that the user was told and chose to continue.
    func overrideMemoryWarning() {
        guard let warning = memoryWarning else { return }
        memoryWarning = nil
        diagnostics.allowOverReserve = true
        log.info(.memory, "memory warning overridden by the user", [
            .init("warning", warning), .init("frame", selection?.lastPathComponent ?? "-"),
        ])
    }

    /// Dismiss without granting the standing override.
    func dismissMemoryWarning() {
        guard memoryWarning != nil else { return }
        memoryWarning = nil
    }

    // MARK: before / after
    //
    // Capture One's split: the decoded frame on the left of a draggable line,
    // the print on its right, both through the same crop. The shader does the
    // pixels (`canvasFragment`); `Canvas/CompareOverlay.swift` does the line,
    // the handle and the two labels, because a one-point line drawn into the
    // image would be resampled with it.
    //
    // These mirror the renderer, which is not `@Observable` — the same
    // arrangement `viewportSnapshot` uses and for the same reason.

    var comparing = false {
        didSet {
            guard oldValue != comparing else { return }
            if comparing { leaveCropTool(); requestNativeOriginal(trigger: "comparing") }
            renderer.compareSplit = comparing
        }
    }
    /// 0…1 across the output. Stored here so the overlay can bind to it.
    var comparePosition: Double = 0.5 {
        didSet {
            let clamped = comparePosition.clamped(to: 0...1)
            if clamped != comparePosition { comparePosition = clamped; return }
            renderer.comparePosition = Float(comparePosition)
        }
    }
    /// There has to be something to compare against: the decode preview, which
    /// arrives with the frame.
    /// Not while the canvas shows a film edge: the original is the bare
    /// photograph and the print is the film around a cut of it, so a split
    /// would set two different framings side by side (the gate's place in
    /// the canvas needs `spk_overscan_geometry`).
    var canSharpenOutput: Bool {
        paperBorder == nil && (noFilm || !geometryIsInTheNegative)
    }
    var canCompare: Bool { selection != nil && renderer.canCompare && !filmEdgeShowsFilm }
    var histogram: [Float] = Array(repeating: 0, count: 1024)
    var hoverValue: SIMD3<Float>?      // encoded RGB under the cursor, for the curve readout
    var status = "Open a folder or an image to begin."
    var busy: Bool { openDepth > 0 || renderDepth > 0 || solveRequested }
    var previewSoft = false            // the canvas shows a stale/interpolated print
    /// Whether the canvas holds the frame at its **own** resolution with
    /// nothing pending — no interpolated print, no render on its way, and no
    /// deferred native original. What the snapshot harness waits on before it
    /// captures.
    var canvasIsSettled: Bool {
        !fullPending && !nativeOriginalInFlight && (!wantsFullRender || renderer.showsFullRender)
    }
    var serviceReady = false
    var lastError: String?
    var exportProgress: Double?
    /// A batch export is walking the picked set (`ExportPage.run`).
    ///
    /// The exporter writes **whatever frame is open**, and the run opens each
    /// frame in turn with `select`. While this is set, every *person's* way of
    /// changing the open frame or the set — `click`, `open(_:)`, `togglePick`,
    /// `open(urls:)`, the arrow keys through `click` — is a no-op, so a click
    /// mid-batch cannot put a different frame under the file being written.
    /// `select` itself is not gated: it is the run's own door.
    var batchExporting = false

    /// Every library frame's geometry as last saved, for the thumbnails that
    /// mask each frame's crop (`CropMaskedThumbnail`). Read from the sidecars
    /// `open(urls:)` already loads, and kept by `flushSave` and
    /// `refreshState`. The open frame is not read from here — see
    /// `thumbnailGeometry(for:)`.
    private(set) var savedGeometry: [URL: Geometry] = [:]
    /// The frames whose prints are film canvases: their thumbnails are drawn
    /// whole, since the crop is already inside them. Read with `savedGeometry`.
    private(set) var filmEdgeThumbnails: Set<URL> = []

    /// The geometry a frame's thumbnail is drawn with: the live one for the
    /// frame on the canvas, so a crop drag shows in the strip as it happens,
    /// and the saved one for every other.
    func thumbnailGeometry(for url: URL) -> Geometry {
        url == selection ? (params.cutsFrame && !noFilm ? .default : canvasGeometry)
            : (filmEdgeThumbnails.contains(url) ? .default : (savedGeometry[url] ?? .default))
    }
    var lastRenderMs: Double = 0
    private var statusBase: String?
    var stockWarning: String?
    var showExport = false { willSet { if newValue { commitCrop() } } }

    // MARK: - colour

    /// The space the engine develops into **and the space the canvas draws in**,
    /// as the *engine* named it (RFC-018 §5.1).
    ///
    /// One name where there used to be two. It is read from every open reply
    /// rather than assumed — `spk_open`'s convention is ProPhoto RGB, but an
    /// explicit `io.output_color_space` in the delta wins — and it is now the
    /// only colour fact on this line, because the canvas is *tagged* with this
    /// space and ColorSync converts for the display. There is no display space
    /// for the app to name.
    private(set) var workingSpaceName = Session.defaultWorkingSpace
    /// What a session renders into when the engine has not said otherwise.
    /// The engine's own default, spelled once here so the two can be compared
    /// rather than silently agreed with.
    static let defaultWorkingSpace = "ProPhoto RGB"

    // MARK: - the fast stock flip

    /// Print stocks with a shipped preview LUT, and what each was baked
    /// against. Read from the engine once the wire is agreed; empty when
    /// none are bundled, which is what hides the feature rather than letting
    /// it fail when pressed.
    private(set) var printLUTStocks: [String: PrintLUTEntry] = [:]

    /// Show the baked print LUT the instant a paper is picked, and let the
    /// real reprint replace it.
    ///
    /// **Off by default, and not out of caution.** The table bakes the whole
    /// print+scan chain at the *bake's* settings, so the user's print
    /// exposure, filter pack and preflash do not reach it, and neither does
    /// glare. On an ungraded frame that is a free look at the paper; on a
    /// graded one it is a flash of somebody else's grade before the real
    /// render lands. Which of those a given user wants is theirs to say, so
    /// it is a switch with the caveat written next to it.
    var fastStockPreview: Bool = UserDefaults.standard.bool(forKey: "fastStockPreview") {
        didSet { UserDefaults.standard.set(fastStockPreview, forKey: "fastStockPreview") }
    }

    /// Bumped by every render that reaches the canvas. A stock preview that
    /// resolves *after* the real print has landed must not overwrite it, and
    /// comparing this before and after the await is how that is known —
    /// `serviceGeneration` does not move for a print-layer edit.
    private(set) var rendersLanded = 0
    /// Keep the previous developed photo on screen during input re-decode.
    /// An intermediate RAW preview would temporarily lose the entire film look.
    @ObservationIgnored private var printOnCanvas: URL?
    private var holdsFilmCanvas: Bool {
        wantsDevelop && !noFilm && tool != .crop && renderer.live != nil &&
            printOnCanvas != nil && printOnCanvas == selection
    }

    // The Browse grid is gone (2026-09-17). Opening a folder no longer
    // switches the window to a separate worklist page: the frames land in the
    // filmstrip and the editor stays on screen with nothing selected.
    //
    // What the grid was *for* is kept, and it is the part that matters — a
    // folder still renders **nothing** until a frame is chosen, so opening
    // one does not spend seven seconds and 363 MB developing whichever frame
    // sorts first (HANDOFF-FRONTEND-POLISH §2). That guarantee never needed a
    // page of its own; it needed `selection` to stay nil, which is what
    // `unloadSelection()` below does.

    // MARK: - the preview resolution, and the original image
    //
    // Two states, not a ladder (the product decision of 2026-09-12):
    //
    //   1. **the preview resolution.** One of four settable long edges
    //      (3840, 2560, 1920 or 1080; 2560 by default) and what every
    //      interactive edit renders at. It is the engine's `live` tier: the
    //      *name* is the wire's (contract §1.2.3, the three tier names are
    //      load-bearing), while the chosen size is the user's
    //      (`io.preview_long_edge`).
    //   2. **the original image.** A render at the frame's own resolution,
    //      started once the edit stops moving, and what the canvas shows when
    //      it lands.
    //
    // Zoom selects neither. It used to: `wantedTier` escalated live → preview
    // → full as the zoom passed each tier's native scale and the sharper
    // render replaced the one on screen when it landed. That ladder is gone —
    // one working resolution plus the finished picture is Capture One's model
    // (预览图像), and it is what the user asked for. The zoom readout still
    // means native pixels and the viewport is still expressed against the
    // frame (D4); the canvas is simply soft above the preview resolution until
    // the original lands, which is what `previewSoft` reports.
    //
    // What the sizes cost, measured on the 45 MP Nikon Z7 II frame
    // (8256×5504, grain and glare off) on the GPU core — a live reprint:
    //
    //   | long edge     | reprint |
    //   |---------------|---------|
    //   | 1600 (before) |  6.2 ms |
    //   | 2560 (default)| 13.7 ms |
    //   | 8192 (native) | 121.7 ms|
    //
    // So the interactive render is 7 ms a frame more expensive than it was and
    // still far inside a drag; the native render is 0.12 s and runs once per
    // settled edit rather than on every zoom step. The memory argument that
    // shaped the old two-step escalation is unchanged, and is now the reason
    // there is exactly *one* native render alive at a time: 360 MB at 45 MP,
    // 1.2 GB at 151 MP.

    /// Long edges offered by the preview picker. These are deliberately
    /// discrete: a preview size is a small set of predictable memory/render
    /// costs, not a value that benefits from pixel-by-pixel tuning.
    nonisolated static let previewEdgeChoices = [3840, 2560, 1920, 1080]
    /// Kept as a coarse compatibility range for callers that only need the
    /// bounds. Settings and persistence use `previewEdgeChoices` as the
    /// actual constraint.
    nonisolated static let previewEdgeRange = 1080...3840
    /// A fresh install's preview resolution — Capture One's own default for
    /// its preview image, and 2.56× the pixels of the 1600 it replaces.
    nonisolated static let defaultPreviewEdge = 2560
    nonisolated static let previewEdgeKey = Session.uiKey + "previewLongEdge"
    /// How long the edit must be still before the native render is committed
    /// to. It cannot be cancelled once the engine has started it, so some
    /// wait is right; 400 ms is a slider release and one breath.
    nonisolated static let fullRenderDebounceMs = 400

    /// The long edge every interactive edit renders at — the engine's `live`
    /// tier, and what the app sends as `preview_long_edge`.
    private(set) var previewLongEdge: Int = Session.previewEdge(in: .standard)

    /// The rule, as a function of a defaults object.
    ///
    /// Split out so it can be tested on a **throwaway suite**, the way
    /// `PanelWidthStore` is. That is not a style preference: the obvious test
    /// — put the value in the argument domain, build a `Session`, check it —
    /// cannot be undone. `removeVolatileDomain(forName: UserDefaults
    /// .argumentDomain)` does not take, so the value stays for the rest of the
    /// process and every later `Session()` in the same test run reads it. That
    /// is not hypothetical: it happened here, and it surfaced three tests away
    /// as `the canvas is holding the frame itself` in
    /// `FrontendPolicyTests.testTheZoomLabelIsMeasuredAgainstTheNativeFrame`,
    /// whose canvas had been quietly raised to 8192.
    nonisolated static func previewEdge(in defaults: UserDefaults) -> Int {
        (defaults.object(forKey: previewEdgeKey) as? Int)
            .map { nearestPreviewEdge($0) } ?? defaultPreviewEdge
    }

    /// Map values persisted by older builds (or supplied through launch
    /// arguments) to the nearest supported picker value.
    nonisolated static func nearestPreviewEdge(_ edge: Int) -> Int {
        previewEdgeChoices.min { lhs, rhs in
            let leftDistance = abs(lhs - edge)
            let rightDistance = abs(rhs - edge)
            return leftDistance == rightDistance ? lhs < rhs : leftDistance < rightDistance
        } ?? defaultPreviewEdge
    }

    /// Set it. A build-layer field: the engine rebuilds its pipeline and drops
    /// the live tier's cached image and negative (`spk_set_params`), so the
    /// reprint that follows is made at the new size. Nothing else moves — the
    /// decode, the sidecar and the export are unaffected — and the native
    /// render that follows picks the change up for free.
    func setPreviewLongEdge(_ edge: Int) {
        let clamped = Session.nearestPreviewEdge(edge)
        guard clamped != previewLongEdge else { return }
        previewLongEdge = clamped
        UserDefaults.standard.set(clamped, forKey: Session.previewEdgeKey)
        guard let sid = serviceSessionID, selection != nil else { return }
        Task { [weak self] in
            guard let self else { return }
            let key = self.selection.flatMap {
                self.residentPrintKey(for: $0, params: self.scheduler.sent, tier: .live, previewEdge: clamped)
            }
            do {
                let rr = try await self.client.render(.reprint, RenderRequest(sessionID: sid,
                    paramsDelta: ["preview_long_edge": .double(Double(clamped))],
                    includePictureMask: self.scheduler.sent.filmEdge.effective && self.pair == nil))
                guard self.serviceSessionID == sid else { return }
                self.applyRender(rr, generation: self.serviceGeneration, cacheKey: key)
            } catch {
                self.noteFailure(error, operation: "preview_size", frame: self.selection?.lastPathComponent)
            }
        }
    }

    /// The native render in flight, and whether the canvas is waiting on one.
    private(set) var fullPending = false
    private var fullTask: Task<Void, Never>?
    private var fullGeneration = 0
    private var presentedLatitudeExposure: Double?
    private var exposureReopenID: UUID?
    private var exposureFullGeneration: Int?
    private var exposurePreviewTask: Task<Void, Never>?
    private(set) var previewedExposure: Double?

    /// Legacy in-memory clip. The inspector only exposes live selection sync.
    private(set) var clipboard: SettingsClip?
    private(set) var developPresets: [DevelopPreset] = []
    var activeDevelopPresetID: UUID?
    private static let presetPrefix = "editor.developPreset."


    /// Preference store shared by presets and sync, with independent keys.
    @ObservationIgnored private let clipboardDefaults: UserDefaults
    /// The store's writes made outside this window (CLI, MCP server, a
    /// script): the open frame follows them instead of waiting for a relaunch.
    @ObservationIgnored private let sidecarWatch = SidecarWatch()
    var clipboardGroups: Set<ClipboardGroup> {
        didSet {
            clipboardDefaults.set(clipboardGroups.map(\.rawValue).sorted(),
                                      forKey: Self.clipboardGroupsKey)
        }
    }

    // Keep sync choices separate from the default scope of a new preset.
    private static let syncKey = uiKey + "sync.items"
    var syncItems: Set<PresetItem> {
        didSet {
            if clipboardDefaults !== UserDefaults.standard {
                clipboardDefaults.set(syncItems.map(\.rawValue).sorted(), forKey: Self.syncKey)
            }
        }
    }

    nonisolated static let clipboardGroupsKey = uiKey + "clipboard.groups"

    private static func storedClipboardGroups(in defaults: UserDefaults) -> Set<ClipboardGroup> {
        guard let raw = defaults.stringArray(forKey: clipboardGroupsKey)
        else { return ClipboardGroup.copyDefaults }
        return Set(raw.compactMap(ClipboardGroup.init(rawValue:)))
    }

    // MARK: undo and the work clock

    private var undoStack: [Sidecar] = []
    private var redoStack: [Sidecar] = []
    private var redoURL: URL?
    private var redoPairs: [(url: URL, pair: HalfFramePair)?] = []
    /// The piece each snapshot was taken with, in step with `undoStack`: a
    /// pair's own edits (its frames, their crops, the spacing) undo with the
    /// look. Nil for a frame.
    private var undoPairs: [(url: URL, pair: HalfFramePair)?] = []
    private var lastUndoAt = Date.distantPast
    private(set) var workSeconds: Double = 0
    private var workStarted: Date?
    private var workClock: Task<Void, Never>?
    /// Anything that holds the service or the user's attention. Drives the
    /// elapsed-time readout in the top bar; the service cannot report real
    /// progress over a blocking stdio transport (see `startClock`).
    private var loadingGeneration: Int?
    private var solving = false
    var working: Bool { busy || fullPending || loadingGeneration != nil || exportProgress != nil }

    enum CanvasStage {
        case decoding, developing, solving, fullResolution, exposure

        @MainActor var title: String {
            switch self {
            case .exposure: L("Adjusting exposure", zh: "正在调整曝光")
            case .decoding: L("Decoding", zh: "正在解码")
            case .developing: L("Developing", zh: "正在显影")
            case .solving: L("Balancing", zh: "正在配光")
            case .fullResolution: L("Full-size render", zh: "全尺寸渲染")
            }
        }
    }

    var canvasStage: CanvasStage? {
        guard selection != nil, serviceBlocked == nil, !batchExporting, exportProgress == nil else { return nil }
        if exposurePreviewTask != nil || latitude.pendingExposure != nil ||
            exposureReopenID != nil || (exposureFullGeneration == fullGeneration && fullTask != nil) {
            return .exposure
        }
        if solving { return .solving }
        if busy { return .developing }
        if fullPending { return .fullResolution }
        return loadingGeneration == nil ? nil : .decoding
    }

    // MARK: engine
    let renderer: Renderer
    let client: EngineClient
    let scheduler: RenderScheduler
    /// The app's diagnostics model (RFC-016). One object rather than a
    /// singleton reached for directly, so a test can hand in a session whose
    /// samples and records go to a directory of its own — but the app's is
    /// `.shared`, which is also what the Settings page binds to, so the memory
    /// numbers the page shows and the ones this session records are the same
    /// numbers from the same sampler (§8.5).
    let diagnostics: Diagnostics
    /// The display-only disk cache. It is separate from `DecodeResidency`
    /// because a cached RGBA preview cannot satisfy white-balance sampling or
    /// the engine's linear frame input.
    private let diskCache: DiskCacheStore?
    private let printWriteback: PrintWriteback?
    /// What the disk cache currently holds, for the Settings readout. Sampled
    /// on demand rather than maintained: the store is the one that knows, and
    /// a running total kept here would be a second source of truth that drifts
    /// every time an eviction happens without the app asking.
    private(set) var diskCacheBytes: UInt64 = 0
    /// Nil when the cache could not be opened at all — the readout says so
    /// rather than showing a confident 0.
    var hasDiskCache: Bool { diskCache != nil }
    /// The record's door. `diagnostics.log` and not `Log.shared` for the same
    /// reason: a test that injects a `Diagnostics` gets its records too.
    var log: Log { diagnostics.log }
    let catalog = StockCatalog.shared
    private var serviceSessionID: String?
    /// What `isDigitalIntermediate` last answered for a print of the frame on
    /// the canvas, by texture; weak, so it holds nothing alive.
    private let knownPrints = NSMapTable<AnyObject, NSNumber>.weakToStrongObjects()
    /// The film-edge framing the engine's frame was cut with (`framingKey`),
    /// or nil for the whole decode. Compared with `wantedEngineFraming` on
    /// every request: a different cut is a different frame (`requestPrint`).
    private(set) var engineFraming: String?
    private struct PrintInput {
        let source: String
        let decode: DecodeSettings
    }
    // Only borrow a matching single-photo decode. As-shot ignores the two
    // display values filled in after the camera metadata becomes available.
    func presetDecode(for url: URL, settings: DecodeSettings) -> DecodedImage? {
        guard !decodeIsStale, selection == url, !HalfFramePair.isPair(url),
              decodeResidency.key?.url == url, let input = decodedPrintInput,
              input.source == CacheKey.sourceIdentity(for: url) else { return nil }
        var actual = input.decode
        if actual.whiteBalance == .asShot {
            actual.temperature = settings.temperature
            actual.tint = settings.tint
        }
        return actual == settings ? decoded : nil
    }

    func presetLinearSource(for url: URL, decoded image: DecodedImage, settings: Sidecar) async -> EngineFrame? {
        // The engine drops alpha. Only a whole, unwarped RAW can be borrowed
        // here without reapplying crop, orientation or composite operations.
        guard image.isRAW, settings.renderDecode.perspective.isNeutral,
              let id = serviceSessionID, pair == nil, engineFraming == nil,
              !params.cutsFrame, !params.doubleExposure.active,
              !settings.params.cutsFrame, !settings.params.doubleExposure.active,
              let input = enginePrintInput, let current = decodedPrintInput,
              input.source == current.source, input.decode == current.decode,
              presetDecode(for: url, settings: settings.renderDecode)?.lifetime === image.lifetime,
              image.linear.extent.origin == .zero, image.linear.extent.size == image.pixelSize,
              let source = await client.linearSource(sessionID: id),
              serviceSessionID == id, decoded?.lifetime === image.lifetime,
              CGSize(width: source.width, height: source.height) == image.pixelSize else { return nil }
        return source
    }

    private var decodedPrintInput: PrintInput?
    @ObservationIgnored private var faceEvidenceCache = FaceEvidenceCache()
    private var enginePrintInput: PrintInput?
    private var engineHasFaceEvidence = false

    // shortcut: complex producers bypass cross-frame finished prints until their full input is represented.
    private var canCacheSinglePrint: Bool {
        pair == nil && !sidecar.noFilm && !sidecar.params.cutsFrame
            && !sidecar.params.digitalIntermediate && !sidecar.params.scanFilm
    }

    private func requestedPrintKey(for url: URL, tier: CacheTier) -> CacheKey? {
        guard canCacheSinglePrint, let version = diagnostics.engineVersion,
              version != "unknown" else { return nil }
        return Self.printCacheKey(url: url, params: sidecar.params, settings: sidecar.renderDecode,
                                 tier: tier, previewLongEdge: previewLongEdge, engineVersion: version)
    }

    private func residentPrintKey(for url: URL, params: FilmParams, tier: CacheTier, previewEdge: Int? = nil) -> CacheKey? {
        guard canCacheSinglePrint, !params.cutsFrame, !params.digitalIntermediate, !params.scanFilm,
              let input = enginePrintInput, let version = diagnostics.engineVersion,
              version != "unknown" else { return nil }
        return Self.printCacheKey(url: url, params: params, settings: input.decode,
                                 sourceIdentity: input.source, tier: tier,
                                 previewLongEdge: previewEdge ?? previewLongEdge, engineVersion: version)
    }
    private var engineArenaHandle: MemoryArena.Handle?
    /// Approximate engine session footprint for a 45 MP frame (PRD/IMPL-RFC-019-memory.md §3.2);
    /// this is an accounting estimate, not a live measurement.
    private static let engineArenaEstimateBytes = 1_200_000_000
    var serviceSessionIDForExport: String? { serviceSessionID }
    private var serviceGeneration = 0

    // MARK: the develop, on request
    //
    // A frame opens onto its *decode* — the display decode, Apple's own
    // rendering of the RAW (`DecodedImage.display`). It is what the user asked
    // to look at, it lands in a few hundred milliseconds, and it is the
    // picture the frame actually is. The develop — the linear decode rendered
    // for the engine, `open`, the solve and the first print, about half a
    // second at 45 MP — happens when someone asks for the *print*: Solve, an
    // edit, an export, a capture. `wantsDevelop` is that request, and it
    // survives a re-decode because a white-balance change is also a request
    // to see the result.

    /// Whether this frame's develop has been asked for.
    private var wantsDevelop = false
    /// Tests only: called after the develop's `open` delta is built and before
    /// it is sent, which is the one point where an edit lands on a session the
    /// engine is being handed without it (RFC-027 §5.1).
    @ObservationIgnored var afterOpenDeltaForTesting: (() -> Void)?
    /// What each available exposure intent would choose for the frame on
    /// screen, as the last develop's `solve` reported them.
    ///
    /// Per frame and not persisted, like the decode itself: the numbers are a
    /// property of *this* frame's pixels, and a stale map would put another
    /// frame's exposure under this one's Tone pill. It exists so the Exp.
    /// Comp. sublabel can stay true across a Tone change without waiting for
    /// the develop's round trip — which is the reason `solve` reports all available intents
    /// at once.
    private var exposureEvByMethod: [String: Double]?
    /// Whether `decoded` has been superseded by a re-decode that has not
    /// landed yet.
    ///
    /// The reopen window is the one moment `decoded` is a frame the engine
    /// must not be handed: the white balance has changed, the new decode is
    /// still in flight, and `decoded` is the *previous* one. A develop asked
    /// for in that window would open the engine on a frame the user has
    /// already changed away from — and worse, `load`'s own tail calls
    /// `ensureDeveloped` and would find that session waiting for it, which is
    /// how a white-balance change came to do nothing at all (RFC-015 §1.1).
    ///
    /// It is a flag rather than `decoded = nil` because the white-balance
    /// panel reads `decoded` (`setWhiteBalance`, `pickNeutral`): clearing it
    /// for the length of a re-decode would blank and refill the panel on every
    /// drag.
    private var decodeIsStale = false
    /// The develop in flight, if any. Anything that needs the engine to hold
    /// the frame awaits it rather than starting a second one — which is what
    /// Solve pressed while the decode is still landing turns into.
    private var developTask: Task<String?, Never>?
    /// The decode in flight. `ensureDeveloped` waits on it; a reopen replaces it.
    private var loadTask: Task<Void, Never>?
    /// The single-flight frame pipeline (IMP §3, step 1). Every heavy stage of
    /// a load — RAW decode, preview render, native original — runs on its one
    /// serial queue under a generation that a frame switch supersedes.
    /// Detached tasks inherit no cancellation, which is how five stale jobs
    /// used to run to completion per click; a stale job here stops at its
    /// first checkpoint, and the blocking Metal wait runs off the cooperative
    /// pool.
    private let pipeline = FramePipeline()
    /// The open path's clock for the frame being loaded (RFC-016 §3). Set by
    /// `load`, so a develop that joins the open in flight reports the open's
    /// whole path — the decode and the preview texture included — rather than
    /// starting its own record at the engine.
    private var openClock: LoadClock?
    /// The largest texture side this app's device will make, from the engine's
    /// capabilities. Metal publishes no such property (D1), and over it
    /// `MTLTextureDescriptor` asserts rather than returning nil, so the app
    /// must stay inside it. Nil until capabilities land.
    private(set) var maxTextureEdge: Int?
    /// The background render of the *native* original (D3). One per selected
    /// frame: it is a full-resolution texture (363 MB at 45 MP, 1.2 GB at
    /// 151 MP), so it is replaced rather than accumulated, and the preview
    /// cache that makes switching frames instant stays at the live tier.
    private var nativeOriginalTask: Task<Void, Never>?
    /// The schedule key, count and delay state are read by the tests that pin
    /// one deferred native original per (frame, decode).
    private(set) var nativeOriginalKey: (URL, Int)?
    private(set) var nativeOriginalScheduleCount = 0
    private(set) var nativeOriginalPendingDelay = false
    /// True from the moment a native-original task is scheduled until it lands
    /// or is cancelled; `canvasIsSettled` and the snapshot harness wait on it.
    private(set) var nativeOriginalInFlight = false
    private var nativeOriginalToken = 0
    private var decodedGeneration = 0
    private var displaySourceSize: CGSize? {
        didSet {
            if tool == .crop, let displaySourceSize {
                renderer.cropPhotoSize = displaySourceSize
                updateCropProjection()
            }
        }
    }
    /// Testable counters for the two paths Q5 separates. A display-cache hit
    /// must leave `decodeCount` unchanged.
    private(set) var displayCacheHitCount = 0
    private(set) var decodeCount = 0
    /// Why the last display-cache lookup did not answer, or nil if it did.
    /// Cleared on a hit, so it always describes the most recent lookup rather
    /// than the worst one ever seen. A test that expects a hit reads this to
    /// say *which* step failed instead of only that the open decoded.
    private(set) var lastDisplayCacheMiss: CacheMissReason?
    private var wasPastPreview = false
    private var saveTask: Task<Void, Never>?
    private var reopenTask: Task<Void, Never>?
    private var printWritebackTask: Task<Void, Never>?
    /// The sidecar this window and the file last agreed on, per frame.
    ///
    /// The watch cannot tell who wrote a file, and its debounce runs *after*
    /// the save's: by the time it fires, the in-memory sidecar can already be
    /// newer than the bytes on disk. Comparing the disk against memory would
    /// then read this window's own save as an outside edit and roll the newer
    /// one back, so a change that matches what was last agreed on carries no
    /// news and is ignored.
    private var lastSynced: [URL: Sidecar] = [:]
    nonisolated static let cacheRoot = FrameMatterPaths.current.cache
    nonisolated static let diskCacheRoot: URL = {
        if let path = UserDefaults.standard.string(forKey: "cache.customParent"),
           FileManager.default.isWritableFile(atPath: path) {
            return URL(fileURLWithPath: path).appending(path: "FrameMatter-Cache/store")
        }
        return cacheRoot.appending(path: "store")
    }()

    init(renderer: Renderer? = nil, diagnostics: Diagnostics = .shared,
         diskCache: DiskCacheStore? = nil, clipboardDefaults: UserDefaults = .standard) {
        self.clipboardDefaults = clipboardDefaults
        self.clipboardGroups = Self.storedClipboardGroups(in: clipboardDefaults)
        if clipboardDefaults === UserDefaults.standard {
            self.syncItems = WorkflowPreferences.shared.value.syncItems
        } else if let saved = clipboardDefaults.stringArray(forKey: Self.syncKey) {
            self.syncItems = Set(saved.compactMap(PresetItem.init(rawValue:)))
        } else {
            self.syncItems = PresetItem.full.subtracting([.perspective, .lensCorrection, .rawInput])
        }
        guard let renderer = renderer ?? Renderer(arena: diagnostics.arena) else {
            fatalError("Metal is required")
        }
        precondition(renderer.arena === diagnostics.arena,
                     "Session.renderer and Diagnostics must share one MemoryArena")
        self.renderer = renderer
        self.diagnostics = diagnostics
        self.decodeResidency = DecodeResidency(arena: diagnostics.arena)
        let cache = diskCache ?? (try? DiskCacheStore(root: Self.diskCacheRoot,
                                                     capBytes: diagnostics.diskCacheCapBytes))
        self.diskCache = cache
        self.printWriteback = cache.map { PrintWriteback(store: $0) }
        // The engine is in this process now (RFC-014): no subprocess, no
        // workspace directory, and no walking up to a checkout's `.venv`. It
        // gets the canvas's own `MTLDevice`, so a render lands in a texture
        // the canvas can draw without a copy.
        client = EngineClient(device: renderer.device, log: diagnostics.log)
        scheduler = RenderScheduler(client: client, log: diagnostics.log)
        scheduler.cacheKeyForRender = { [weak self] params in
            guard let self, let url = self.selection else { return nil }
            return self.residentPrintKey(for: url, params: params, tier: .live)
        }
        scheduler.onResult = { [weak self] r, gen, key in
            self?.applyRender(r, generation: gen, cacheKey: key)
        }
        scheduler.onError = { [weak self] error in
            // Three, deliberately: the status line gets something a user can
            // act on, the canvas trace keeps the engine's own words, and the
            // log gets both plus what produced it (RFC-016 §3 `error`).
            self?.resetLatitudeExposurePreview()
            self?.noteFailure(error, operation: "render")
        }
        scheduler.onBusy = { [weak self] b in
            guard let self else { return }
            self.renderDepth += b ? 1 : -1
            if b { self.startClock() }
        }
        renderer.onHistogram = { [weak self] h in self?.histogram = h }
        renderer.onViewportChanged = { [weak self] in self?.viewportChanged() }
        // RFC-028: a Digital Intermediate's pixels are Cineon codes. The
        // canvas, Post-Dev and every rendered export read them through the DI
        // view (`CineonLUT`); only the Digital Intermediate export writes the
        // codes themselves.
        renderer.layer2DecodesCineon = { [weak self] texture in
            self?.isDigitalIntermediate(texture) ?? false
        }
        renderer.layer2 = sidecar.adjustments.uniforms
        renderer.hsl = sidecar.adjustments.colorUniforms
        Session.removeLegacyLinearCache()
        if let cache {
            Task.detached(priority: .utility) {
                try? await cache.garbageCollect()
                try? await cache.trimToCap()
            }
            // The Settings row and the store, joined here because this is the
            // object that has both. A cap changed while the app is running is
            // applied at once, not at the next launch: lowering it is how a
            // person asks for the disk back.
            diagnostics.onDiskCacheCapChanged = { bytes in
                Task.detached(priority: .utility) { try? await cache.setCapBytes(bytes) }
            }
            Task { [weak self] in
                let bytes = (try? await cache.totalBytes()) ?? 0
                await MainActor.run { self?.diskCacheBytes = bytes }
            }
        }
        Task { await client.set(onTermination: { [weak self] reason in
            Task { @MainActor in self?.serviceReady = false; self?.status = reason; self?.lastError = reason }
        }) }
        sidecarWatch.start { [weak self] in self?.sidecarStoreChanged() }
        bootTask = warmUp()
    }

    /// Start the service and pay for its imports before anyone asks it to do
    /// something.
    ///
    /// `call` starts the process lazily, so the first request of the session
    /// was always `open` — and it carried ~1.9 s of Python interpreter start
    /// and module import (numpy, mlx, colour-science) on its back. Measured
    /// through the app: `service.open` 4.5 s cold against 2.6 s for the same
    /// call in a warm process. The app knows at launch that it is going to
    /// need the service, so it should not make the user's first frame pay for
    /// finding that out.
    ///
    /// `capabilities` is the request to warm with: it touches the import path
    /// and the Metal device, and it is how the client learns which executor
    /// it got — so the status bar can say "Metal" before a frame is open
    /// rather than after the first render.
    /// Awaited by the first `open` (see `bootTask`), so warm-up is a *gate*
    /// rather than a race. `ServiceClient` is an actor and serialises calls in
    /// submission order, so `capabilities` normally landed first anyway — but
    /// "normally" is not a guarantee: a frame restored at launch can submit
    /// `open` first, and then the first `open` carries the whole interpreter
    /// start on its back, which is the bug this method exists to prevent.
    @discardableResult
    private func warmUp() -> Task<Void, Never> {
        Task { [weak self] in
            guard let self else { return }
            do {
                let caps: Capabilities = try await self.client.call(.capabilities, as: Capabilities.self)
                self.accept(caps)
                canvasLog("service warm · core=\(caps.backend?.renderCore ?? "?") · engine \(caps.engine)")
                // §1.1: "which engine am I actually running?" — a whole day
                // went to an app rendering on an engine nobody had chosen, so
                // this is one record at startup carrying the version, the
                // resources directory, the render core and both size limits.
                let bundled = await self.client.resourcesAreBundled
                let resourcesPath = self.client.resources.path
                if let json = await self.client.capabilitiesJSON {
                    self.diagnostics.noteCapabilities(json: json, version: caps.engine)
                }
                self.log.info(.engine, "capabilities", [
                    .init("version", caps.version),
                    .init("engine", caps.engine),
                    .init("render_core", caps.backend?.renderCore ?? "unreported"),
                    .init("backend", caps.backend?.label ?? "unreported"),
                    .init("gpu", caps.backend?.gpu ?? ""),
                    .init("precision", caps.backend?.workingPrecision ?? ""),
                    .init("max_mp", caps.maxMP),
                    .init("max_texture_dimension_2d", caps.maxTextureDimension2D ?? 0),
                    .init("transport", caps.transportVersion),
                    .init("schema", caps.schemaVersion),
                    .init("tiers", caps.tiers.keys.sorted().joined(separator: ",")),
                    .init("resources", bundled ? "bundle" : resourcesPath),
                ])
            } catch {
                // Deliberately not swallowed. This used to be `try?`, so a
                // capabilities block the client could not decode looked
                // exactly like a service that had not started yet — and the
                // first symptom would have been the *next* thing to fail,
                // several seconds later, somewhere else.
                canvasLog("warm-up failed: \(error)")
                self.serviceBlocked = Session.capabilitiesFailure(error)
                // The boot window must not trap the user in it. A service we
                // cannot talk to is a thing to say in the editor, where the
                // blocking panel and its restart button already live.
                self.bootPhase = .failed(Session.capabilitiesFailure(error))
                return
            }
            self.bootPhase = .warming
            await self.payFirstFrameSetup()
            self.bootPhase = .ready
        }
    }

    /// `warm_up` (RFC-013 §3): build the profile pair and its pipeline before
    /// the first `open` asks for them.
    ///
    /// This is not the same saving as `capabilities`. That one pays the
    /// interpreter start and the imports; this one pays the *pipeline
    /// construction* for a stock pair — the filming `tc_lut`, the enlarger and
    /// scanner LUTs, the fused kernel constants. Measured by the backend at
    /// ~130 ms, removing 124 ms from a 1 MP first open and 169–502 ms from a
    /// 45 MP one.
    ///
    /// It is warmed with the **sidecar's** stocks, not the defaults: the engine
    /// builds a pipeline for the pair it is handed, so warming
    /// `portra_400 / supra_endura` when the restored frame wants
    /// `provia_100f / 2383` pays the cost twice and saves nothing.
    ///
    /// A failed step is not fatal — the work is simply paid again inside
    /// `open` — so this logs and returns rather than blocking the app.
    private func payFirstFrameSetup() async {
        let p = sidecar.params
        do {
            let r: WarmUpResponse = try await client.call(
                .warmUp, WarmUpRequest(filmStock: p.filmStock, printStock: p.printStock),
                as: WarmUpResponse.self)
            warmUpMs = r.totalMs
            let failed = r.failedSteps
            canvasLog("warm_up: \(Int(r.totalMs ?? 0)) ms · core=\(r.renderCore ?? "?")"
                      + (r.alreadyWarm == true ? " · already warm" : "")
                      + (failed.isEmpty ? "" : " · FAILED: \(failed.joined(separator: ", "))"))
            // §3 `engine`: every `warm_up` with its elapsed time. A step that
            // failed is not fatal — it is paid again inside `open` — so this is
            // a `warn` rather than an `error` when it happens.
            log.log(failed.isEmpty ? .info : .warn, .engine, "warm_up", [
                .init("ms", r.totalMs ?? 0),
                .init("core", r.renderCore ?? "?"),
                .init("already_warm", r.alreadyWarm ?? false),
                .init("failed", failed.joined(separator: ",")),
            ])
        } catch {
            // Older services do not have the method at all, which is fine:
            // the wire addition is optional and a client that skips it behaves
            // exactly as it did before (handoff §"Wire").
            canvasLog("warm_up unavailable or failed: \(error)")
            log.warn(.engine, "warm_up unavailable", [.init("error", "\(error)")])
        }
    }

    /// Awaited before the first `open`. Nil once boot has been paid.
    private var bootTask: Task<Void, Never>?
    @ObservationIgnored private var projectRelease: Task<Void, Never>?
    /// What `warm_up` cost, for the open-path log.
    private var warmUpMs: Double?

    // MARK: - boot
    //
    // RFC-012 §6 and RFC-013 §3: the app has a fixed amount of setup to do
    // before it can render anything, and it should do it while the user is
    // looking at something that says so — the way Photoshop and Capture One
    // start with a small window before their main one.
    //
    // The rule that keeps this from being a slow app with a logo: **the boot
    // window must cover work the app has to do anyway.** Nothing here sleeps,
    // nothing is padded, and if the engine is already warm the window is on
    // screen for a few frames and gone. What it buys is not time — it is that
    // the ~1.3 s of interpreter start and pipeline construction happens
    // somewhere the user can see a reason for it, instead of inside their
    // first photograph.

    enum BootPhase: Equatable, Sendable {
        case starting            // spawning the process, paying imports
        case warming             // building the pipeline for the sidecar's stocks
        case ready
        case failed(String)

        var label: String {
            switch self {
            case .starting: "Starting the render engine…"
            case .warming: "Preparing the film pipeline…"
            case .ready: "Ready"
            case .failed(let why): why
            }
        }
    }

    private(set) var bootPhase: BootPhase = .starting
    /// True once the app is fit to show its main window.
    var booted: Bool { if case .ready = bootPhase { true } else { false } }

    /// Why the app will not render, or nil. Contract §2: "FE refuses to start
    /// against a transport version it does not know, with a visible error
    /// rather than a blank canvas."
    private(set) var serviceBlocked: String?

    /// Take a capabilities block and decide whether we can talk to it.
    private func accept(_ caps: Capabilities) {
        if let why = caps.unsupportedTransport {
            serviceBlocked = why
            serviceReady = false
            return
        }
        serviceBlocked = nil
        backend = caps.backend
        serviceReady = true
        // Metal publishes no maximum-texture property, so this comes from the
        // engine, which probes the device (`capabilities.max_texture_dimension_2d`).
        // Nil from an engine that does not report it.
        if let edge = caps.maxTextureDimension2D, edge > 0 { maxTextureEdge = Int(edge) }
        if let why = caps.schemaMismatch { stockWarning = why }
        Task { [client] in
            let catalog = (try? await client.printLUTCatalog()) ?? [:]
            await MainActor.run { self.printLUTStocks = catalog }
        }
    }

    /// A decoding failure against `capabilities` is a wire problem, and the
    /// message has to say so — `keyNotFound(CodingKeys(stringValue:
    /// "transport_version"))` is true and useless.
    static func capabilitiesFailure(_ error: Error) -> String {
        guard let d = error as? DecodingError else {
            return "The render service did not answer `capabilities`: \(error)"
        }
        let field: String
        switch d {
        case .keyNotFound(let key, _): field = key.stringValue
        case .typeMismatch(_, let ctx), .valueNotFound(_, let ctx):
            field = ctx.codingPath.map(\.stringValue).joined(separator: ".")
        default: field = "?"
        }
        return "The render service's `capabilities` block is missing or malformed "
             + "at `\(field)`. The app cannot tell which wire it is speaking, so it "
             + "will not render. See CONTRACT-frontend-backend.md §2."
    }

    // MARK: - library

    func open(urls: [URL]) {
        if projects != nil { createProject(urls); return }
        guard !batchExporting else { status = "An export is running."; return }
        // A pair opened by its own file: its folder's filmstrip, with the pair
        // on the canvas.
        if let pairURL = urls.first(where: HalfFramePair.isPair), let p = HalfFramePair.load(pairURL) {
            open(urls: [URL(fileURLWithPath: p.folder)])
            if let listed = frames.first(where: { $0.id.standardizedFileURL == pairURL.standardizedFileURL }) {
                click(listed.id)
            }
            return
        }
        let files = Library.frames(from: urls, recursive: projects != nil && workflow.imports.recursive)
        guard !files.isEmpty else { status = "Nothing openable in the selection."; return }
        let new = FrameOrder.applied(to: Self.withPairs(files))
        installFrames(new, title: urls.count == 1 ? urls[0].lastPathComponent : "\(files.count) files")
        if files.count == 1 { click(files[0].id) } else { unloadSelection() }
    }

    private func installFrames(_ new: [Frame], title: String, records: [URL: Sidecar]? = nil) {
        if let selection, !new.contains(where: { $0.id == selection }) {
            enqueuePrintWriteback(for: selection)
        }
        ThumbnailCache.shared.clear()
        frames = new
        filmstripFilter = .all
        filmstripSort = new == FilmstripSort.fileName.applied(to: new) ? .fileName : .manual
        // One read per frame, for both things the library shows of it.
        let saved = new.map { ($0.id, records == nil ? loadEdit(for: $0.id) : records?[$0.id]) }
        projects?.edited = Set(saved.compactMap { $0.1?.hasProjectEdits == true ? $0.0 : nil })
        frameStates = Dictionary(uniqueKeysWithValues: saved.map { ($0.0, $0.1?.state ?? .unprocessed) })
        savedGeometry = Dictionary(uniqueKeysWithValues: saved.map { ($0.0, $0.1?.geometry ?? .default) })
        filmEdgeThumbnails = Set(saved.filter { $0.1?.params.cutsFrame == true }.map(\.0))
        libraryTitle = title
        renderer.store.removeAll()
        picked = []
    }

    /// Put the session down to nothing selected, keeping `frames`.
    ///
    /// This was `enterBrowse()` and it is the same teardown; only the page it
    /// used to switch to has gone. The name says what it does rather than
    /// where it went, because it is also what `remove(_:)` calls when the
    /// open frame is the one dropped.
    private func unloadSelection() {
        cancelCrop()
        clearFrameHistory()
        cancelBalanceMeasurement()
        if let selection { enqueuePrintWriteback(for: selection) }
        selection = nil
        clearLatitudeCanvas()
        latitude.clear()
        sidecarWatch.watch(nil)
        pair = nil
        pairRightExif = nil
        renderer.store.dropIdleScratch()
        decodeResidency.clear()
        displaySourceSize = nil
        decodeIsStale = false
        exposureEvByMethod = nil
        wantsDevelop = false
        developTask?.cancel(); developTask = nil
        sourceLongEdge = 0
        exif = nil
        stockWarning = nil
        previewSoft = false
        refusal = nil
        memoryWarning = nil
        fullPending = false
        fullTask?.cancel(); fullTask = nil
        fullGeneration += 1
        loadTask?.cancel()
        loadingGeneration = nil
        pipeline.supersede()
        renderer.dropFullRender()
        renderer.setLive(nil)
        renderer.original = nil
        renderer.releaseFrameStorage()
        pairLastRender = nil
        cancelNativeOriginal()
        decodedGeneration = 0
        scheduler.invalidate()
        releaseEngineAccounting()
        serviceSessionID = nil
        engineFraming = nil
        enginePrintInput = nil
        engineHasFaceEvidence = false
        status = "\(frames.count) frames · pick one in the filmstrip to develop."
    }

    func openPanel() { importPanel() }
    func importPanel() { addToQueue(Library.chooseFilesOrFolder()) }

    /// Re-read a frame's sidecar state — used after a reset from the grid.
    func refreshState(for url: URL) {
        let saved = loadEdit(for: url)
        frameStates[url] = saved?.state ?? .unprocessed
        savedGeometry[url] = saved?.geometry ?? .default
        if url == selection { sidecar = loadEdit(for: url) ?? Sidecar.newPhoto }
    }

    /// The store changed on disk. Adopt the open frame's sidecar when the
    /// write is not one this session made. A project watches only its
    /// own directory, never the legacy CLI / MCP sidecar for this path.
    ///
    /// The comparison is the **edit**, not the file: `save` stamps `source`
    /// with the frame's identity on the way out, so the copy on disk never
    /// equals the one in memory. Content that matches `lastSynced` is this
    /// window's own save coming back — memory may be newer by then, and
    /// adopting the older copy would undo the newer edit.
    ///
    /// Internal rather than private so a test can drive the callback without
    /// waiting on a file descriptor and a debounce.
    func sidecarStoreChanged() {
        guard pair == nil, let url = selection,
              let fresh = loadEdit(for: url) else { return }
        var comparable = fresh
        comparable.source = sidecar.source
        if var agreed = lastSynced[url] {
            agreed.source = sidecar.source
            guard comparable != agreed else { return }
        }
        guard comparable != sidecar else { return }
        adopt(fresh, for: url)
    }

    /// Apply a sidecar written elsewhere to the frame on the canvas.
    ///
    /// Nothing is saved back: the file just read is the truth, and writing it
    /// again would race the process that wrote it. A save this window queued
    /// but has not written is cancelled for the same reason. The app's next
    /// own edit saves as usual.
    private func adopt(_ fresh: Sidecar, for url: URL) {
        let old = sidecar
        saveTask?.cancel()
        saveTask = nil
        // The film edge takes the crop into its gate and gives it back, so
        // the geometry moves before the params land — the `params` setter's
        // order, for the same reason.
        filmEdgeWillChange(from: old.params, to: fresh.params)
        sidecar = fresh
        lastSynced[url] = fresh
        frameStates[url] = fresh.state
        savedGeometry[url] = fresh.geometry
        renderer.geometry = canvasGeometry
        pushLayer2(fresh.adjustments)
        syncMasks()
        // Layer 1 changed: the engine has to print again. Layer 2 alone is a
        // draw, which is what makes a slider live. A decode change is an open,
        // not a delta.
        if fresh.renderDecode != old.renderDecode || old.requiresInputReopen(for: fresh.params, pair: pair != nil) {
            if fresh.params != old.params { wantsDevelop = true }
            scheduleReopen()
        } else if fresh.params != old.params || fresh.geometry != old.geometry {
            requestPrint()
        } else {
            renderer.needsDraw?()
        }
        status = "\(url.lastPathComponent)  ·  reloaded from the sidecar"
        log.info(.canvas, "sidecar reloaded", [.init("frame", url.lastPathComponent)])
    }

    func removalTargets(for clicked: URL) -> [URL] {
        isPicked(clicked) ? selectedFrames : [clicked]
    }

    func remove(_ url: URL) { removeFromQueue([url]) }

    /// Queue membership only. Keep originals, pair files and saved edits.
    func removeFromQueue(_ urls: [URL]) {
        guard !batchExporting, !urls.isEmpty else { return }
        let removing = Set(urls)
        let currentRemoved = selection.map(removing.contains) == true
        var replacement: URL?
        if currentRemoved {
            let visible = filmstripFrames.map(\.id)
            let start = selection.flatMap { visible.firstIndex(of: $0) } ?? 0
            replacement = visible.dropFirst(start).first { !removing.contains($0) }
                ?? visible.prefix(start).last { !removing.contains($0) }
            guard flushSave() || projects == nil else { return }
            unloadSelection()
            activeDevelopPresetID = nil
        }
        frames.removeAll { removing.contains($0.id) }
        projects?.missing.removeAll { removing.contains($0) }
        picked.subtract(removing)
        filmEdgeThumbnails.subtract(removing)
        if let draggedFrame, removing.contains(draggedFrame) { self.draggedFrame = nil }
        for url in removing {
            frameStates[url] = nil
            savedGeometry[url] = nil
            lastSynced[url] = nil
            renderer.store.invalidatePrint(for: url)
        }
        libraryTitle = frames.isEmpty ? "" : L("\(frames.count) photos", zh: "\(frames.count) 张照片")
        if frames.isEmpty {
            renderer.store.removeAll()
            status = L("Import photos to begin.", zh: "请导入照片。")
        } else if currentRemoved {
            if let next = selectedFrames.first ?? replacement {
                click(next)
            } else {
                status = L("No matching photos.", zh: "当前筛选条件下没有照片。")
            }
        }
    }

    /// Arrow keys and chevrons follow the same selection rule as a thumbnail click.
    func selectRelative(_ delta: Int) {
        guard !batchExporting, delta != 0 else { return }
        let visible = filmstripFrames
        guard !visible.isEmpty else { return }
        if let i = visible.firstIndex(where: { $0.id == selection }) {
            let j = (i + delta).clamped(to: 0...(visible.count - 1))
            if j != i { click(visible[j].id) }
        } else if let frame = delta < 0 ? visible.last : visible.first {
            click(frame.id)
        }
    }

    /// A picked thumbnail becomes the source without changing the batch.
    /// Clicking outside the set starts a new single-photo selection.
    func click(_ url: URL, command: Bool = false) {
        guard !batchExporting else { return }
        if let projects, projects.active != nil, !HalfFramePair.isPair(url),
           !FileManager.default.fileExists(atPath: url.path) {
            if !projects.missing.contains(url) { projects.missing.append(url) }
            locatePhoto(url)
            return
        }
        if projects?.missing.contains(url) == true { projects?.missing.removeAll { $0 == url } }
        if command, selection != nil {
            togglePick(url)
            return
        }
        if !picked.contains(url) { picked = [url] }
        let previous = selection
        select(url)
        if previous != url, selection == url, renderer.live != nil {
            renderer.presentSelection?()
        }
    }

    func endMultiSelection() {
        guard !batchExporting, let selection else { return }
        picked = [selection]
    }

    var canSelectAllFrames: Bool { !batchExporting && !filmstripFrames.isEmpty }

    /// Keep the current frame as the sync source while it passes the filter.
    func selectAllFrames() {
        guard !batchExporting else { return }
        let visible = filmstripFrames
        guard let first = visible.first else { return }
        picked = Set(visible.map(\.id))
        if selection.map(picked.contains) != true { select(first.id) }
    }

    /// One frame in or out of the set, canvas unmoved.
    ///
    /// The open frame cannot leave it. A batch that excludes the photograph on
    /// the canvas is a state with nothing to read off it — the export page
    /// proves the frame it is about to write, so a set without that frame in
    /// it is a proof of something the run will not produce — and it is
    /// reachable by a single ⌘-click, which is how a person loses a selection
    /// they never meant to lose. ⌘-clicking the open frame is therefore a
    /// no-op rather than an unselect, and the way to drop it is to open
    /// another frame.
    func togglePick(_ url: URL) {
        guard !batchExporting else { return }
        guard picked.contains(url) else { picked.insert(url); return }
        guard url != selection else { return }
        picked.remove(url)
    }

    /// Put a frame on the canvas without touching the picked set.
    ///
    /// The export page only accepts frames already in the batch.
    func open(_ url: URL) {
        guard !batchExporting, picked.contains(url) else { return }
        select(url)
    }

    func select(_ url: URL) {
        if let projects, projects.active == nil || !frames.contains(where: { $0.id == url }) { return }
        let checked: Sidecar?
        do { checked = try checkedProjectEdit(for: url) }
        catch { projects?.message = error.localizedDescription; return }
        guard url != selection || decoded == nil else { return }
        let sameFrame = url == selection
        if !sameFrame { commitCrop() }
        guard flushSave() || projects == nil else { return }
        let saved = projects == nil || sameFrame ? loadEdit(for: url) : checked
        renderer.store.dropIdleScratch()
        if let leaving = selection, leaving != url {
            clearFrameHistory()
            enqueuePrintWriteback(for: leaving)
            renderer.store.dropFullRender()
        }
        reopenTask?.cancel(); reopenTask = nil
        loadTask?.cancel()
        loadingGeneration = nil
        if projects != nil {
            let view = workflow.display
            renderer.nextView = (selection != nil && view.keepZoom && !renderer.viewport.isFit)
                ? (renderer.viewport.zoomFraction, view.keepCenter ? renderer.viewport.normalised(atView: CGPoint(
                    x: renderer.viewport.viewport.width / 2, y: renderer.viewport.viewport.height / 2)) : nil)
                : (nil, nil)
            if !workflow.editing.rememberPanel && !batchExporting && inspectorTab != .crop { inspectorTab = .film }
        }
        selection = url
        clearLatitudeCanvas()
        printOnCanvas = nil
        latitude.clear()
        previewSoft = false
        sourceLongEdge = 0
        // A new frame invalidates the previous frame's native render; the
        // print that lands for *this* one asks for its own.
        fullPending = false
        fullTask?.cancel(); fullTask = nil
        fullGeneration += 1
        cancelBalanceMeasurement()
        // A new frame has asked for nothing yet: it opens onto its decode, and
        // the develop waits for Solve or an edit (see `wantsDevelop`).
        wantsDevelop = false
        developTask?.cancel(); developTask = nil
        renderer.dropFullRender()
        activeDevelopPresetID = nil
        sidecar = saved ?? Sidecar.newPhoto
        lastSynced[url] = saved
        // The file this frame's edits live in: from here on, a write made
        // outside this window reaches the canvas (issue #29).
        sidecarWatch.watch(editURL(for: url))
        // Except a frame with an edit the engine has not rendered — a paste
        // made while another frame was on the canvas (RFC-027 §4). That edit
        // asked for a develop as surely as a slider does, and without one the
        // frame would open onto its bare decode. Nothing else saves `.stale`.
        if sidecar.state == .stale { wantsDevelop = true }
        adoptPair(for: url)
        // The same identity check that admits the preview also covers its
        // shooting data. Resolve this before seeding the film edge.
        let source = residentDisplay(for: url, settings: sidecar.renderDecode)
        exif = source?.exif ?? EXIFReadout.read(pair?.left?.url ?? url)
        seedFilmEdge(for: url)
        resolveFilmEdge()
        pushLayer2(sidecar.adjustments)
        renderer.geometry = canvasGeometry
        selectedMaskID = sidecar.masks.first?.id
        syncMasks()
        decodeResidency.clear()
        displaySourceSize = nil
        decodeIsStale = false
        exposureEvByMethod = nil
        openClock = nil
        stockWarning = nil
        // Both belong to the frame that is going away (§11.5): a refusal and a
        // memory warning are statements about *that* frame's pixels, and
        // carrying them to the next one would be the app crying wolf.
        refusal = nil
        memoryWarning = nil
        // Show the last print of this frame instantly if it is resident. The
        // viewport is expressed against the *native* frame (D4), which is not
        // known until this frame decodes — so until then it is expressed
        // against what is on screen, and `load` corrects it when the decode
        // lands (`refreshLogicalSize` refits, because the view was fitted).
        let expectedPrintKey = requestedPrintKey(for: url, tier: .live)
        if let resident = renderer.store.printEntry(for: url) {
            let residentFilmMatches = sidecar.params.cutsFrame && resident.stamp == Self.printStamp(sidecar.params)
            if !residentFilmMatches && (expectedPrintKey == nil || resident.cacheKey != expectedPrintKey) {
                renderer.store.invalidatePrint(for: url)
            }
        }
        displaySourceSize = source?.sourceSize
        if let cached = renderer.store.print(for: url) {
            printOnCanvas = url
            renderer.setLive(cached, logical: printLogicalSize(for: cached, params: sidecar.params, frame: nativeSourceSize)
                             ?? CGSize(width: cached.width, height: cached.height)); previewSoft = true
        } else if let source {
            renderer.setLive(source.texture, logical: source.sourceSize); previewSoft = true
        } else {
            renderer.setLive(nil)
        }
        renderer.original = source?.texture
        cancelNativeOriginal()
        decodedGeneration = 0
        scheduler.invalidate()
        releaseEngineAccounting()
        serviceSessionID = nil
        engineFraming = nil
        enginePrintInput = nil
        engineHasFaceEvidence = false
        // A memory boundary (§3): what switching frames costs is the question
        // behind "switching frames is slow".
        sampleMemory("frame_switch")
        let gen = pipeline.supersede()
        loadTask = Task { await load(url, generation: gen) }
        // `prefetchNeighbours(of:)` was deleted here (IMPL-decode-pipeline §4).
        // It had three defects and no measurement behind it: its entries were
        // never removed and never cancelled — not on a frame change, not in
        // `open(urls:)`, not on completion — so a 200-frame folder accumulated
        // 200 retained tasks and full decodes; the `prefetch[f.id] == nil`
        // guard meant a frame prefetched once was never prefetched again, even
        // after `TextureStore`'s LRU (capacity 8) had evicted its texture, so
        // the cache it existed to fill went cold and stayed cold; and
        // `.background` plus a blocking `waitUntilCompleted` is the worst case
        // for the cooperative pool. Rebuild it — same pipeline, strictly below
        // the foreground job, entries removed on completion and cancelled on
        // frame change — only if a measurement with step 1 and then the decode
        // cache in place says the misses matter. None was ever taken.
    }

    // MARK: - the load pipeline

    /// Wall-clock for one stage of the open path, logged under
    /// `SPEKTRAFILM_CANVAS_LOG=1`.
    ///
    /// This exists because "opening a frame takes eight seconds" is not
    /// actionable and points at the wrong half of the app. The render service
    /// is the visible, instrumented part — it reports `elapsed_ms` and the
    /// status bar shows it — so a slow open reads as a slow *render*. It was
    /// not: with the GPU-native core a live reprint is ~20 ms and the eight
    /// seconds are the client's own RAW decode and the 363 MB TIFF it writes
    /// to hand the frame over. One line per stage is the difference between
    /// knowing that and guessing it.
    /// A **class**, not a struct, and that is load-bearing: one open is one
    /// instrument, and a develop that joins an open already in flight (Solve
    /// pressed while the decode is still landing) has to report *that* open's
    /// stages. Handed by value, the second caller starts from zero and the
    /// `open` record describes half the path it is supposed to describe — which
    /// is exactly what RFC-016 §3 asks a record to fix.
    final class LoadClock {
        private var last = Date()
        private var total = Date()
        private var parts: [String] = []
        /// The same laps, as record fields (RFC-016 §3 `open`: "carrying the
        /// LoadClock stages as fields rather than a prose line"). Milliseconds
        /// as a `Double`, not the integer the stderr line rounds to — a 1 MP
        /// frame's `preview-texture` is under a millisecond often enough that
        /// rounding it to 0 would make the field a lie.
        private(set) var stages: [LogField] = []

        func lap(_ name: String) {
            let now = Date()
            let ms = now.timeIntervalSince(last) * 1000
            parts.append("\(name) \(Int(ms))")
            stages.append(.init(LoadClock.fieldName(name), ms))
            last = now
        }

        func summary() -> String {
            "open path (ms): " + parts.joined(separator: " · ") +
            " · TOTAL \(Int(Date().timeIntervalSince(total) * 1000))"
        }

        func totalMs() -> Double { Date().timeIntervalSince(total) * 1000 }

        /// Session setup a cold frame has to pay again before a print can be
        /// restored or recomputed.
        var setupMs: Double {
            let wanted = Set([
                Self.fieldName("decode"),
                Self.fieldName("frame"),
                Self.fieldName("engine.open"),
                Self.fieldName("solve"),
            ])
            return stages.filter { wanted.contains($0.name) }.reduce(0) { total, field in
                switch field.value {
                case .double(let value): total + value
                case .int(let value): total + Double(value)
                case .string, .bool: total
                }
            }
        }

        /// `engine.open` → `engine_open_ms`. The log's keys are snake_case and
        /// greppable; the stderr line keeps the engine's own spelling, because
        /// `AGENTS.md` documents it and people grep for it.
        static func fieldName(_ stage: String) -> String {
            stage.replacingOccurrences(of: "-", with: "_")
                 .replacingOccurrences(of: ".", with: "_") + "_ms"
        }
    }

    /// Cancel the task keyed to the current frame/decode and invalidate its
    /// token so a late cancellation cannot clear a newer task's state.
    private func cancelNativeOriginal() {
        nativeOriginalTask?.cancel()
        nativeOriginalTask = nil
        nativeOriginalPendingDelay = false
        nativeOriginalToken &+= 1
        nativeOriginalInFlight = false
        nativeOriginalKey = nil
        wasPastPreview = false
    }

    private func requestNativeOriginal(trigger: String) {
        guard let url = selection else { return }
        guard let d = decoded else {
            Task {
                guard await ensureDecoded() != nil, selection == url else { return }
                requestNativeOriginal(trigger: trigger)
            }
            return
        }
        // Zoom is already mirrored through viewportChanged; no new canvas
        // plumbing is needed. If that mirror is ever removed, keep this hook
        // as the place to instrument the zoom-past-preview trigger.
        guard trigger == "comparing" || trigger == "idle_delay" || trigger == "original"
                || wantsFullRender else { return }
        let key = (url, decodedGeneration)
        if let existing = nativeOriginalKey, existing == key {
            // One render per (frame, decode). The idle delay is still
            // interruptible by a person asking for the original now; an
            // in-flight or landed render is not asked for again.
            let preemptsDelay = nativeOriginalPendingDelay
                && (trigger == "comparing" || trigger == "zoom_past_preview"
                    || trigger == "original")
            guard preemptsDelay else { return }
        }
        log.info(.canvas, "native original trigger", [.init("trigger", trigger),
                                                       .init("frame", url.lastPathComponent)])
        // This optional native-size decode is asked through the cache rule: it
        // is skippable, even though the texture is pinned once it lands. A
        // pinned registration itself is never refused (RFC-019 §1 rule 2);
        // this is the check the old debt comment pointed at.
        let allocationBytes = nativeOriginalAllocationBytes(d)
        // Best-effort cache preflight only: this sample prediction is not a
        // reservation, and the pinned original below remains user-owned.
        guard diagnostics.arena.wouldAdmitCache(bytes: allocationBytes) else {
            log.info(.canvas, "native original skipped", [
                .init("trigger", trigger),
                .init("frame", url.lastPathComponent),
                .init("bytes", allocationBytes),
                .init("reason", "memory_admission"),
            ])
            return
        }
        scheduleNativeOriginal(d, for: url, settings: sidecar.renderDecode,
                               generation: decodedGeneration,
                               delayMs: trigger == "idle_delay" ? Session.fullRenderDebounceMs : 0)
    }

    /// Bytes for the native original after applying the same max-edge clamp
    /// `scheduleNativeOriginal` uses. The allocation never exceeds the frame's
    /// own aspect ratio or the engine-published texture edge.
    private func nativeOriginalAllocationBytes(_ d: DecodedImage) -> Int {
        let source = d.pixelSize
        let sourceEdge = max(source.width, source.height)
        guard sourceEdge > 0 else { return 0 }
        let edge = min(Int(sourceEdge), maxTextureEdge ?? previewLongEdge)
        let scale = min(1, Double(edge) / Double(sourceEdge))
        let width = max(1, Int((source.width * scale).rounded(.up)))
        let height = max(1, Int((source.height * scale).rounded(.up)))
        return width * height * 8
    }

    /// Render the *display* decode at the frame's own size and hand it to the
    /// canvas as the original.
    ///
    /// The same picture the live-tier preview is — Core Image's rendering of
    /// the RAW, not a second interpretation of it — at the size of the frame.
    /// `makePreviewTexture` with the native long edge resamples nothing: the
    /// scale comes out 1, and the only cost is the texture.
    ///
    /// Dropped rather than shown if anything has moved on by the time it
    /// lands: another frame selected, or a different decode (a white balance
    /// change) started. It is not kept in `renderer.store`, which is the
    /// small-texture cache the instant frame switch depends on.
    private func scheduleNativeOriginal(_ d: DecodedImage, for url: URL, settings: DecodeSettings,
                                        generation: Int, delayMs: Int = 0) {
        nativeOriginalTask?.cancel()
        nativeOriginalToken &+= 1
        let token = nativeOriginalToken
        nativeOriginalKey = (url, generation)
        nativeOriginalPendingDelay = delayMs > 0
        nativeOriginalInFlight = true
        nativeOriginalScheduleCount += 1
        let device = renderer.device
        // The frame's own size, capped at the largest texture the device will
        // make: past that the descriptor *asserts* and takes the process with
        // it, which is the case the engine refuses the frame for in the first
        // place. Falling back to the live tier keeps an older engine (one that
        // reports no limit) from crashing the app.
        let longEdge = min(Int(max(d.pixelSize.width, d.pixelSize.height)),
                           maxTextureEdge ?? previewLongEdge)
        let started = Date()
        let pipeline = self.pipeline
        nativeOriginalTask = Task { [weak self] in
            defer {
                if let self, self.nativeOriginalToken == token {
                    self.nativeOriginalInFlight = false
                }
            }
            if delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(delayMs))
                if let self, self.nativeOriginalToken == token {
                    self.nativeOriginalPendingDelay = false
                }
            }
            guard let self, !Task.isCancelled else { return }
            let box: TextureBox
            if FeatureFlags.framePipeline {
                box = (try? await pipeline.run(generation: generation) { checkpoint in
                    TextureBox(try ImageDecoder.makePreviewTexture(d, device: device, maxEdge: longEdge, checkpoint: checkpoint))
                }) ?? TextureBox(nil)
            } else {
                box = TextureBox(ImageDecoder.makePreviewTexture(d, device: device, maxEdge: longEdge))
            }
            guard !Task.isCancelled, self.selection == url,
                  self.sidecar.renderDecode == settings, let tex = box.texture else { return }
            self.renderer.original = tex
            // And onto the canvas, while the canvas is still the decode. Since
            // D4 the viewport is expressed against the *frame*, so a 1600 px
            // preview stretched into it claimed the frame's size while showing
            // a smaller picture — and the Original button, which showed the
            // native decode, then looked sharper than the thing it is the
            // original of. The same texture object, so this costs nothing, and
            // the store is left alone: it holds small textures for the instant
            // frame switch, and a native one there would fill it.
            //
            // Never over a print: a develop that lands first owns the canvas.
            // `previewSoft` is the direct question — is the canvas showing
            // something other than the print — and the store lookup is the
            // same answer from the cache, which an eviction could lose.
            // A reopen (a white balance change) and a frame switch both go
            // through `load`, which puts the small preview up first — the open
            // stays as fast as it was — and this replaces it when it lands.
            // `previewSoft` stays true either way: this is still not a print.
            if self.previewSoft, self.renderer.store.print(for: url) == nil, !self.holdsFilmCanvas {
                self.renderer.setLive(tex, logical: d.pixelSize)
                self.previewSoft = true
            }
            canvasLog("original \(url.lastPathComponent) at \(tex.width)x\(tex.height) "
                      + "landed in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            self.renderer.needsDraw?()
        }
    }

    /// Everything that rides with an `open`, in one place.
    ///
    /// **This is the frontend's half of the open contract.** It is a named,
    /// tested function rather than six lines in the middle of `load` because
    /// the panels that feed it are being rebuilt, and two of the three entries
    /// below are decisions the engine cannot re-derive if a rework drops them:
    ///
    ///  - `fullDelta` is the frame's own settings, from the sidecar.
    ///  - `preview_long_edge` is a *session* setting, not a frame parameter,
    ///    which is why it is added here rather than living in the sidecar: a
    ///    frame copied to another library must not carry the resolution its
    ///    author happened to be using.
    ///  - `product_defaults` asks the engine for FrameMatter's defaults rather
    ///    than the reference's — today, that Camera Exp. Comp. moves the
    ///    finished print's brightness instead of only the negative's placement
    ///    on the film curve. The engine used to infer this from the presence
    ///    of `preview_long_edge`, so moving the preview resolution to a
    ///    `set_params` after open would have silently changed every print.
    ///    `FrontendPolicyTests` pins both keys for that reason.
    nonisolated static func openDelta(sidecar: Sidecar, previewLongEdge: Int) -> [String: ParamValue] {
        var delta = sidecar.params.fullDelta
        delta["preview_long_edge"] = .double(Double(previewLongEdge))
        delta["product_defaults"] = .bool(true)
        return delta
    }

    nonisolated static func displayCacheKey(url: URL, settings: DecodeSettings,
                                            previewLongEdge: Int,
                                            engineVersion: String) -> CacheKey {
        CacheKey(
            kind: .decode,
            sourceIdentity: CacheKey.sourceIdentity(for: url),
            configuration: CacheKey.decodeConfiguration(settings),
            previewLongEdge: previewLongEdge,
            engineVersion: engineVersion
        )
    }

    nonisolated static func printCacheKey(url: URL, params: FilmParams, settings: DecodeSettings = DecodeSettings(),
                                          sourceIdentity: String? = nil, tier: CacheTier,
                                          previewLongEdge: Int,
                                          engineVersion: String) -> CacheKey {
        // As-shot numbers are UI readouts; CIRAWFilter ignores them.
        var effectiveDecode = settings
        if effectiveDecode.whiteBalance == .asShot {
            effectiveDecode.temperature = 0
            effectiveDecode.tint = 0
        }
        return CacheKey(
            kind: tier == .live ? .printLive : .printFull,
            sourceIdentity: sourceIdentity ?? CacheKey.sourceIdentity(for: url),
            configuration: "single-print-3;rgba16Unorm;" + CacheKey.decodeConfiguration(effectiveDecode)
                + ";" + printStamp(params)
                + (params.simulateCapture && params.autoExposureMethod == "adaptive" ? ";adaptive-meter-v1;" + FrameFaceDetector.identity : ""),
            tier: tier,
            previewLongEdge: tier == .live ? previewLongEdge : nil,
            engineVersion: engineVersion
        )
    }

    /// Resolve a finished print from disk without decoding or opening the
    /// engine. Layer 2 and geometry are applied at draw time, so the stored
    /// bytes are the same live engine output the canvas would otherwise
    /// wait to recompute.
    var afterPrintLookupForTesting: (() -> Void)?

    private func cachedPrint(for url: URL) async -> (texture: MTLTexture, sourceSize: CGSize,
                                                      costMs: Double, key: CacheKey)? {
        guard let key = requestedPrintKey(for: url, tier: .live) else { return nil }
        if let entry = renderer.store.printEntry(for: url), entry.cacheKey == key {
            return (entry.texture, CGSize(width: entry.sourceWidth, height: entry.sourceHeight), entry.costMs, key)
        }
        guard let diskCache else { return nil }
        let payload = try? await diskCache.load(key)
        afterPrintLookupForTesting?()
        guard let payload,
              !Task.isCancelled, selection == url,
              payload.kind == .printLive,
              payload.format == "rgba16Unorm",
              let texture = await renderer.store.uploadPreview(payload).texture,
              !Task.isCancelled, selection == url else { return nil }
        return (texture,
                CGSize(width: payload.sourceWidth, height: payload.sourceHeight),
                payload.costMs,
                key)
    }

    // The decoded CIImages have a single owner. The small display copy survives
    // a frame switch, but only for the exact file, settings and preview tier.
    private func residentDisplay(for url: URL, settings: DecodeSettings) -> DisplayPicture? {
        guard pair == nil, let version = diagnostics.engineVersion,
              renderer.store.source(for: url) != nil else { return nil }
        let key = Self.displayCacheKey(url: url, settings: settings, previewLongEdge: previewLongEdge,
                                       engineVersion: version)
        return renderer.store.source(for: url, matching: key)
    }

    private func displayPicture(for url: URL, settings: DecodeSettings) async -> DisplayPicture? {
        if let hit = residentDisplay(for: url, settings: settings) {
            lastDisplayCacheMiss = nil
            return hit
        }
        guard let diskCache else { return noteDisplayMiss(.noStore, url: url) }
        guard let engineVersion = diagnostics.engineVersion else {
            return noteDisplayMiss(.engineUnknown, url: url)
        }
        let cacheKey = Self.displayCacheKey(
            url: url,
            settings: settings,
            previewLongEdge: previewLongEdge,
            engineVersion: engineVersion
        )
        let started = Date()
        let payload: DiskCachePayload?
        do { payload = try await diskCache.load(cacheKey) }
        catch { return noteDisplayMiss(.lookupFailed, url: url, error: error) }
        guard !Task.isCancelled, selection == url, settings == sidecar.renderDecode else { return nil }
        guard let payload else { return noteDisplayMiss(.noEntry, url: url) }
        guard payload.kind == .decode else { return noteDisplayMiss(.wrongKind, url: url) }
        guard payload.format == "rgba16Unorm" else { return noteDisplayMiss(.wrongFormat, url: url) }
        let uploaded = await renderer.store.uploadPreview(payload)
        guard !Task.isCancelled, selection == url, settings == sidecar.renderDecode,
              cacheKey == Self.displayCacheKey(url: url, settings: settings, previewLongEdge: previewLongEdge,
                                               engineVersion: engineVersion) else { return nil }
        guard let texture = uploaded.texture else { return noteDisplayMiss(.uploadFailed, url: url) }
        lastDisplayCacheMiss = nil
        let size = CGSize(width: payload.sourceWidth, height: payload.sourceHeight)
        let cost = Date().timeIntervalSince(started) * 1000
        renderer.store.setSource(texture, for: url, costMs: cost, cacheKey: cacheKey, sourceSize: size, exif: exif)
        return DisplayPicture(texture: texture, sourceSize: size, costMs: cost)
    }

    /// Record why the display cache did not answer, and return the `nil` the
    /// caller was going to return anyway.
    ///
    /// `noEntry` is logged at `debug` because a cold cache is the normal state
    /// of a frame nobody has opened. Everything else is `info`: something was
    /// stored and could not be used, and the user is about to pay for a decode
    /// that should not have been necessary.
    @discardableResult
    private func noteDisplayMiss(_ reason: CacheMissReason, url: URL,
                                 error: Error? = nil) -> DisplayPicture? {
        lastDisplayCacheMiss = reason
        var fields: [LogField] = [.init("reason", reason.rawValue)]
        if diagnostics.includeFileNamesInBundle { fields.append(.init("file", url.lastPathComponent)) }
        if let error { fields.append(.init("error", String(describing: error))) }
        if reason == .noEntry {
            log.debug(.open, "display-cache miss", fields)
        } else {
            log.info(.open, "display-cache miss", fields)
        }
        return nil
    }

    private func load(_ url: URL, generation: Int, requiresDecode: Bool = false) async {
        guard !Task.isCancelled, selection == url else { return }
        loadingGeneration = generation
        startClock()
        defer {
            if loadingGeneration == generation { loadingGeneration = nil }
        }
        status = requiresDecode ? "Decoding \(url.lastPathComponent)…"
                                : "Opening \(url.lastPathComponent)…"
        // Kept on the session as well as in this scope: a develop asked for
        // from outside (`Solve` while the decode is landing, an export) joins
        // *this* open and must report its laps, not an empty clock of its own.
        let clock = LoadClock()
        openClock = clock
        // Before the first cache key is built, not merely before the engine is
        // called: the key carries `diagnostics.engineVersion`, and warm-up is
        // what publishes it. See `awaitBoot`.
        await awaitBoot(clock)
        guard !Task.isCancelled, selection == url else { return }
        let settings = sidecar.renderDecode
        let directPair = pair != nil && !params.simulateCapture
        let printInput = PrintInput(source: CacheKey.sourceIdentity(for: url), decode: settings)
        let device = renderer.device
        let edge = previewLongEdge
        // The two cache shortcuts end the open at a picture. A frame that has
        // already asked for its develop (a paste made while it was off the
        // canvas, RFC-027 §4) needs the decode anyway, so it skips them —
        // otherwise it would stop at the cached picture and never develop.
        if !requiresDecode, !wantsDevelop, let picture = await cachedPrint(for: url),
           picture.key == requestedPrintKey(for: url, tier: .live) {
            guard !Task.isCancelled, selection == url else { return }
            sourceLongEdge = max(picture.sourceSize.width, picture.sourceSize.height)
            displaySourceSize = picture.sourceSize
            if renderer.store.print(for: url) !== picture.texture {
                renderer.store.setPrint(
                    picture.texture, stamp: Self.printStamp(sidecar.params), for: url,
                    costMs: picture.costMs, cacheKey: picture.key,
                    sourceWidth: Int(picture.sourceSize.width.rounded()),
                    sourceHeight: Int(picture.sourceSize.height.rounded()), restored: true
                )
            }
            printOnCanvas = url
            let logical = printLogicalSize(for: picture.texture, params: sidecar.params, frame: picture.sourceSize)
            if renderer.live !== picture.texture || renderer.sourceSize != logical {
                renderer.setLive(picture.texture, logical: logical)
            }
            previewSoft = false
            if loadingGeneration == generation { loadingGeneration = nil }
            clock.lap("print-cache")
            // The print cache says nothing about the decode, and a relaunch
            // starts with an empty texture store — so `original` was nil and
            // Original had nothing to show. The display cache is a disk read,
            // not a decode, so the instant frame switch is untouched.
            if let display = await displayPicture(for: url, settings: settings) {
                guard !Task.isCancelled, selection == url else { return }
                displaySourceSize = display.sourceSize
                if renderer.original !== display.texture { renderer.original = display.texture }
                clock.lap("original")
            }
            guard !Task.isCancelled, selection == url else { return }
            noteOpen(clock, url: url, mode: "print-cache", pixels: picture.sourceSize)
            status = "\(url.lastPathComponent)  ·  restored print"
            return
        }
        // A finished project edit must outlive both caches. A display-only
        // preview cannot stand in for its print when returning to the project.
        guard !Task.isCancelled, selection == url else { return }
        if projects?.active != nil, sidecar.state == .processed, !noFilm, printOnCanvas != url {
            wantsDevelop = true
        }
        if !requiresDecode, !wantsDevelop, let picture = await displayPicture(for: url, settings: settings) {
            guard !Task.isCancelled, selection == url else { return }
            displayCacheHitCount += 1
            sourceLongEdge = max(picture.sourceSize.width, picture.sourceSize.height)
            displaySourceSize = picture.sourceSize
            if renderer.original !== picture.texture { renderer.original = picture.texture }
            if renderer.live !== picture.texture, renderer.store.print(for: url) == nil, !holdsFilmCanvas {
                renderer.setLive(picture.texture, logical: picture.sourceSize)
                previewSoft = true
            }
            clock.lap("display-cache")
            noteOpen(clock, url: url, mode: "display-cache", pixels: picture.sourceSize)
            status = "\(url.lastPathComponent)  ·  cached preview"
            return
        }
        // Decode and preview, and then the frame is *on the canvas* — that is
        // the whole of an open. The develop is `develop(_:_:clock:)`, below,
        // and it runs only if it has been asked for (`wantsDevelop`).
        guard !Task.isCancelled, selection == url else { return }
        let decodedImage: DecodedImage?
        decodeCount += 1
        if FeatureFlags.framePipeline {
            decodedImage = try? await pipeline.run(generation: generation) { checkpoint in
                try ImageDecoder.decode(url, settings: settings, directPair: directPair, checkpoint: checkpoint)
            }
        } else {
            decodedImage = try? ImageDecoder.decode(url, settings: settings, directPair: directPair)
        }
        clock.lap("decode")
        guard !Task.isCancelled, selection == url, let d = decodedImage else {
            // A load that *failed* rather than being superseded must not leave
            // `decodeIsStale` set: every later `ensureDeveloped` would refuse
            // to develop this frame, and the frame would be undevelopable for
            // the rest of the session. A superseded load was cancelled by the
            // reopen that replaced it, and that one set the flag again for its
            // own decode.
            if !Task.isCancelled { decodeIsStale = false }
            // One record per click that did not land on the canvas: a
            // superseded or cancelled decode used to drop silently, which is
            // how the log showed frame switches and no decodes (IMP §3.6).
            noteOpen(clock, url: url, mode: "superseded", pixels: nil)
            return
        }
        // Developing a cached photo still needs a real linear decode, but the
        // display pass would render the same immutable RGBA preview twice.
        let cached = residentDisplay(for: url, settings: settings)
        let reused = cached?.sourceSize == d.pixelSize && edge == previewLongEdge ? cached?.texture : nil
        let lease = DecodeLease(d)
        let preview: TextureBox
        if let reused {
            preview = TextureBox(reused)
        } else if FeatureFlags.framePipeline {
            preview = (try? await withTaskCancellationHandler {
                try await pipeline.run(generation: generation) { checkpoint in
                    try checkpoint()
                    guard let image = lease.take() else { throw CancellationError() }
                    return TextureBox(try ImageDecoder.makePreviewTexture(
                        image, device: device, maxEdge: edge,
                        storageMode: .shared, checkpoint: checkpoint))
                }
            } onCancel: {
                lease.release()
            }) ?? TextureBox(nil)
        } else {
            preview = TextureBox(ImageDecoder.makePreviewTexture(
                d, device: device, maxEdge: edge, storageMode: .shared
            ))
            lease.release()
        }
        clock.lap("preview-texture")
        // The next input edit may still be in its debounce. Never stamp the
        // previous pixels with those new settings, even for the same URL.
        guard !Task.isCancelled, selection == url, settings == sidecar.renderDecode else {
            noteOpen(clock, url: url, mode: "superseded", pixels: nil)
            return
        }
        if sidecar.decode.whiteBalance == .asShot, let t = d.asShotTemperature,
           let tn = d.asShotTint,
           (sidecar.decode.temperature != t || sidecar.decode.tint != tn) {
            sidecar.decode.temperature = t
            sidecar.decode.tint = tn
        }
        let key = DecodeKey(url: url, settings: sidecar.renderDecode)
        d.lifetime.shareFaceEvidence(in: faceEvidenceCache, for: key, source: printInput.source)
        decodeResidency.adopt(d, for: key)
        decodedPrintInput = printInput
        decodedGeneration = generation
        decodeIsStale = false
        sourceLongEdge = max(d.pixelSize.width, d.pixelSize.height)
        displaySourceSize = d.pixelSize
        // The physical frame's long edge is half the user's description and
        // half this photograph's shape (`physicalAspect`), so it cannot be
        // settled until a decode has landed — a sidecar restored on launch
        // carries the description and a `film_format_mm` computed against
        // whatever the *last* frame's aspect was.
        recomputeFilmFormat(beforeOpen: true)
        sampleMemory("decode")
        var diskWrite: (key: CacheKey, picture: DisplayPicture)?
        if let tex = preview.texture, !Task.isCancelled, selection == url {
            if reused == nil {
                let cacheKey = Self.displayCacheKey(
                    url: url, settings: sidecar.renderDecode, previewLongEdge: edge,
                    engineVersion: diagnostics.engineVersion ?? "unknown"
                )
                if cacheKey.sourceIdentity == printInput.source {
                    let picture = DisplayPicture(texture: tex, sourceSize: d.pixelSize, costMs: clock.totalMs())
                    renderer.store.setSource(tex, for: url, costMs: picture.costMs,
                                             cacheKey: cacheKey, sourceSize: d.pixelSize, exif: exif)
                    diskWrite = (cacheKey, picture)
                }
            }
            if renderer.original !== tex { renderer.original = tex }
            if renderer.store.print(for: url) == nil, !holdsFilmCanvas {
                renderer.setLive(tex, logical: d.pixelSize)
                previewSoft = true
            }
        }
        // Native original is deferred until evidence says it is useful: this
        // idle trigger is the baseline against which compare and zoom fires
        // are measured. The texture and clamp remain exactly the old path.
        if !wantsDevelop, loadingGeneration == generation { loadingGeneration = nil }
        requestNativeOriginal(trigger: "idle_delay")
        if let diskCache, let diskWrite {
            try? await diskCache.storePreview(diskWrite.picture, key: diskWrite.key)
            guard !Task.isCancelled, selection == url else { return }
        }
        guard wantsDevelop else {
            clock.lap("decode-only")
            canvasLog(clock.summary()
                      + "  ·  \(url.lastPathComponent) on the canvas as the decode"
                      + " — no develop until it is asked for")
            noteOpen(clock, url: url, mode: "decode", pixels: d.pixelSize)
            // A frame whose print is still resident comes back showing it —
            // that cache is what makes switching frames instant — and calling
            // that "decoded" would be describing a picture the user is not
            // looking at.
            status = renderer.store.print(for: url) == nil
                ? "\(url.lastPathComponent)  ·  \(Int(d.pixelSize.width))×\(Int(d.pixelSize.height))  ·  \(colourSummary)"
                : "\(url.lastPathComponent)  ·  showing its last print."
            return
        }
        // Handed the clock so the develop continues the same line: the decode
        // and the preview it lapped are the first half of *this* open, and a
        // summary that starts at `frame` would hide them.
        await ensureDeveloped(clock: clock)
    }

    /// The develop: the *linear* decode rendered for the engine, the engine's
    /// session for the frame, and the print that replaces the decode on the
    /// canvas. The display decode on the canvas plays no part in it.
    ///
    /// This is the slow half of the open path and it is deliberately not on
    /// it.
    @discardableResult
    private func develop(_ url: URL, _ d: DecodedImage, clock: LoadClock) async -> String? {
        await openInService(d, for: url, clock: clock)
    }

    /// Resolve the linear decode on demand.
    ///
    /// A display-cache open deliberately stops with `decoded == nil`. The
    /// first operation that needs scene-linear pixels — develop, white-balance
    /// sampling, neutral picking, export — comes through here and turns the
    /// preview-only landing into a real decode.
    func ensureDecoded() async -> DecodedImage? {
        guard !Task.isCancelled, let url = selection else { return nil }
        // Explicit develop/export/Agent edits must join the latest debounced decode edit.
        while let reopen = reopenTask {
            await reopen.value
            guard selection == url, !Task.isCancelled else { return nil }
            if reopenTask == reopen { break }
        }

        while true {
            if !decodeIsStale, decodeResidency.key?.url == url, let image = decoded {
                return image
            }
            guard let load = loadTask else { break }
            await load.value
            guard !Task.isCancelled, selection == url else { return nil }
            if !decodeIsStale, decodeResidency.key?.url == url, let image = decoded {
                return image
            }
            // If a newer reopen replaced this task, await that one too. If
            // this is still the newest task, it completed as a display-only
            // load or failed; either way, stop waiting and try a linear decode.
            if loadTask != load { continue }
            break
        }

        let generation = pipeline.supersede()
        let task = Task { await load(url, generation: generation, requiresDecode: true) }
        loadTask = task
        await task.value
        guard !Task.isCancelled, selection == url, !decodeIsStale,
              decodeResidency.key?.url == url else { return nil }
        return decoded
    }

    /// The develop, as something every caller can await.
    ///
    /// Two callers must not develop the same frame twice, and the second one is
    /// not rare — Solve pressed while the decode is still landing, an export
    /// started the moment a frame was picked. So this waits for a decode that
    /// has not landed yet and joins a develop already in flight, rather than
    /// starting another. Returns the engine's session id, or nil if the frame
    /// did not land.
    @discardableResult
    func ensureDeveloped(clock: LoadClock = LoadClock()) async -> String? {
        // `load` is what produces a decodable frame, so waiting for it is what
        // makes Solve during an open mean the same thing as Solve a moment
        // later. It is a no-op once the frame is on the canvas, and `load`'s
        // own tail comes back through here with the decode already in hand, so
        // the two cannot wait on each other.
        //
        // A *stale* decode is the other half of that wait. `decoded` is still
        // the frame the reopen is replacing, so developing now would open the
        // engine on the old white balance — and `load`'s tail would then come
        // back through here, find that session waiting, and keep it.
        //
        // Waiting once is not enough: a drag on the Kelvin slider supersedes
        // one load with another, and the load this call first waited on is
        // then cancelled with the frame still stale. Giving up there is what
        // made Solve, Export and a slider release do *nothing* while the drag
        // was settling, so the loop follows to whichever load is newest and
        // waits for that one instead. It terminates because a load is only
        // superseded by a newer load — which this then waits on — and every
        // iteration awaits a task that is already cancelled or will finish.
        guard !Task.isCancelled, let url = selection else { return nil }
        wantsDevelop = true
        while selection == url, !Task.isCancelled {
            guard await ensureDecoded() != nil, !Task.isCancelled, selection == url else { return nil }
            if let sid = serviceSessionID {
                if engineFraming != wantedEngineFraming || (params.needsFaceEvidence && !engineHasFaceEvidence) {
                    releaseEngineFrame()
                    continue
                }
                return sid
            }
            guard let d = decoded else { return nil }
            let framing = wantedEngineFraming
            let task: Task<String?, Never>
            if let pending = developTask {
                task = pending
            } else {
                let clock = openClock ?? clock
                task = Task { [weak self] in await self?.develop(url, d, clock: clock) }
                developTask = task
            }
            let sid = await task.value
            if developTask == task { developTask = nil }
            guard selection == url, !Task.isCancelled else { return nil }
            if let sid, serviceSessionID == sid, !decodeIsStale,
               decoded?.lifetime === d.lifetime, framing == wantedEngineFraming { return sid }
            if decodeIsStale || decoded?.lifetime !== d.lifetime || framing != wantedEngineFraming || developTask != nil {
                continue
            }
            return nil
        }
        return nil
    }

    /// Ask for the print of the frame on screen.
    ///
    /// Two cases, and the difference between them is the shape of the open
    /// path: the engine already holds the frame, so the delta goes to the
    /// scheduler; or it does not, and this *is* the request to develop.
    /// Everything that wants a picture rather than a decode comes through
    /// here — a parameter edit, an undo, a paste, an export, a capture.
    func requestPrint() {
        wantsDevelop = true
        resolveFilmEdge()
        // A direct open has no metering report. Restore it when re-enabling capture.
        if serviceSessionID != nil, params.simulateCapture, !scheduler.sent.simulateCapture {
            releaseEngineFrame()
        }
        // A film edge changes which frame the engine holds (the decode cut by
        // the crop), and that is an open, not a delta.
        if serviceSessionID != nil,
           engineFraming != wantedEngineFraming || (params.needsFaceEvidence && !engineHasFaceEvidence) {
            releaseEngineFrame()
        }
        guard serviceSessionID == nil else {
            let finalExposure = latitude.pendingExposure == params.exposureCompensationEV
            // If the finger outran the draft, show the exact live result first.
            // When the draft already matches, go straight to native resolution.
            let matchingDraft = finalExposure && previewedExposure == params.exposureCompensationEV
            scheduler.request(params, tier: matchingDraft && wantsFullRender ? "full" : "live",
                              settled: finalExposure)
            return
        }
        let exposureID = exposureReopenID
        Task { [selection] in
            guard self.selection == selection else { return }
            await ensureDeveloped()
            if let exposureID, exposureReopenID == exposureID { exposureReopenID = nil }
        }
    }

    /// The warm-up gate, not a race (RFC-013 §2.2). Costs nothing once boot has
    /// been paid, and on the path that matters — a frame restored at launch
    /// submitting `open` before `capabilities` has landed — it is the
    /// difference between the user's first frame paying the interpreter start
    /// and it having been paid already.
    ///
    /// **It also settles `diagnostics.engineVersion`, which every disk-cache
    /// key is built from.** That is why the gate is now at the top of `load`
    /// and not only here. `warmUp` publishes the version from a detached task,
    /// so before it lands `engineVersion` is nil and a key is built from the
    /// literal `"unknown"` — a key nothing was ever stored under, and one that
    /// a later *write* would never reuse. Every lookup in that window missed,
    /// and the open silently paid for a decode it had already cached. The
    /// suite saw this as `SessionDisplayCacheTests` failing only when enough
    /// earlier tests had warmed the engine to make `capabilities` return
    /// before the lookup rather than after it.
    private func awaitBoot(_ clock: LoadClock?) async {
        guard let boot = bootTask else { return }
        await boot.value
        bootTask = nil
        clock?.lap("warm-up")
    }

    private func isCurrentDecode(_ d: DecodedImage, for url: URL) -> Bool {
        selection == url && !Task.isCancelled && !decodeIsStale && decoded?.lifetime === d.lifetime
    }

    private func openInService(_ d: DecodedImage, for url: URL, clock: LoadClock) async -> String? {
        let clock = clock
        await awaitBoot(clock)
        await projectRelease?.value
        guard isCurrentDecode(d, for: url) else { return nil }
        if serviceBlocked != nil { status = serviceBlocked!; return nil }
        // §11.5, before the engine takes the frame on: what this is expected to
        // cost, measured against what is free. A forecast that does not fit is
        // said out loud in the window and written down either way — the app may
        // not sail into a swap storm silently.
        resolveFilmEdge()
        noteProjection(pixels: developForecastPixels(d.pixelSize), operation: "develop")
        // Overscan renders whole-frame only (the striped executor refuses
        // it), so a film too wide for one texture is refused here, in words,
        // before the engine is asked.
        if let tooLarge = filmEdgeRefusal(d.pixelSize) {
            noteFailure(tooLarge, operation: "develop", frame: url.lastPathComponent,
                        pixels: developForecastPixels(d.pixelSize))
            return nil
        }
        status = "Developing…"
        openDepth += 1
        startClock()
        defer { openDepth -= 1 }
        do {
            var r: OpenResponse
            var framing: String?
            // What the open actually carries. The scheduler is reset to *this*,
            // not to the sidecar after the await: an edit made while the engine
            // was being handed the frame is not on the engine, and recording it
            // as sent is how a paste showed the new film over the old print
            // (RFC-027 §5.1). The `request` at the end of the develop sends it.
            var opened = sidecar.params
            let printInput = decodedPrintInput
            do {
                // Its own scope, so the 727 MB buffer is gone before the solve
                // and the first render run — at -Onone too, where a value is
                // otherwise kept to the end of the function. The engine keeps
                // nothing of it (`spk_open_device` borrows for the call).
                let device = renderer.device
                // A pair: each hole exposed as the meter would expose it alone.
                let stops = try await pairExposure(d, for: url)
                let layout = pairLayout(for: d.pixelSize)
                guard isCurrentDecode(d, for: url) else { return nil }
                let cut = filmEdgeCut
                framing = wantedEngineFraming
                let needsFaces = sidecar.params.needsFaceEvidence
                let faceKey = FrameFaceDetector.identity + ";" + CacheKey.encodedConfiguration(cut)
                let makeFaces: @Sendable () throws -> String = {
                    let display = Session.engineImage(d.faceDisplay, size: d.pixelSize, cut: cut)
                    return try d.lifetime.faceEvidence(display: display, key: faceKey)
                }
                let doubleExposure = params.doubleExposure
                var frame = try await ImageDecoder.prepare {
                    var image = Session.engineImage(d.linear, size: d.pixelSize, cut: cut)
                    if let stops, let layout { image = PairComposer.exposed(image, layout: layout, stops: stops) }
                    image = try doubleExposure.compose(image)
                    let faces = needsFaces ? try makeFaces() : nil
                    return try ImageDecoder.engineFrame(from: image, device: device, facesJSON: faces)
                }
                clock.lap("frame")
                guard isCurrentDecode(d, for: url), framing == wantedEngineFraming else { return nil }
                opened = sidecar.params
                let delta = Self.openDelta(sidecar: sidecar, previewLongEdge: previewLongEdge)
                afterOpenDeltaForTesting?()
                guard isCurrentDecode(d, for: url), framing == wantedEngineFraming else { return nil }
                if (opened.needsFaceEvidence || sidecar.params.needsFaceEvidence), frame.facesJSON == nil {
                    frame.facesJSON = try await ImageDecoder.prepare(makeFaces)
                    guard isCurrentDecode(d, for: url), framing == wantedEngineFraming else { return nil }
                }
                r = try await client.open(frame, paramsDelta: delta)
                guard isCurrentDecode(d, for: url), framing == wantedEngineFraming else { return nil }
                // An edit can land while open awaits the engine. Reuse the same buffer.
                if sidecar.params.needsFaceEvidence, frame.facesJSON == nil {
                    frame.facesJSON = try await ImageDecoder.prepare(makeFaces)
                    guard isCurrentDecode(d, for: url), framing == wantedEngineFraming else { return nil }
                    opened = sidecar.params
                    r = try await client.open(frame, paramsDelta: Self.openDelta(sidecar: sidecar, previewLongEdge: previewLongEdge))
                    guard isCurrentDecode(d, for: url), framing == wantedEngineFraming else { return nil }
                }
                engineHasFaceEvidence = frame.facesJSON != nil
            }
            // The client holds one session; open replaces it. The handle follows
            // the session, not the develop, so an open only ever replaces this
            // accounted residency and a rejected develop leaves it intact.
            releaseEngineAccounting()
            engineArenaHandle = diagnostics.arena.registerPinned(bytes: Self.engineArenaEstimateBytes,
                                                                  kind: "engine")
            clock.lap("engine.open")
            sampleMemory("engine.open")
            // `open` echoes the whole block, so the check happens here too:
            // a service can be restarted under a running app.
            if let caps = r.capabilities {
                accept(caps)
                if let why = serviceBlocked { status = why; return nil }
            }
            guard isCurrentDecode(d, for: url), framing == wantedEngineFraming else { return nil }
            serviceReady = true
            serviceSessionID = r.sessionID
            engineFraming = framing
            enginePrintInput = printInput
            // Before the first render can reach the canvas, so nothing is ever
            // drawn in a space the layer cannot show. §5.1: the space comes
            // from the reply, because an explicit `io.output_color_space` in a
            // delta overrides the convention and this is the only place the
            // app can find out which one it got.
            noteWorkingSpace(r.params["output_color_space"]?.stringValue
                             ?? Self.defaultWorkingSpace)
            serviceGeneration = scheduler.reset(sessionID: r.sessionID, params: opened)
            // What the engine's own auto-exposure chose for this frame. The
            // Exp. Comp. slider is an offset from it, so the UI has to know
            // the baseline to show it (HANDOFF §4). `solve(target:"exposure")`
            // measures and reports without touching the session, so it belongs
            // here; the filter pack is `solveNow`'s half, because it is what
            // the Solve pill means.
            if opened.simulateCapture {
                let solved = try await client.call(.solve, SolveRequest(sessionID: r.sessionID, target: "exposure"), as: SolveResponse.self)
                guard isCurrentDecode(d, for: url), framing == wantedEngineFraming else { return nil }
                sidecar.solvedEV = solved.solvedParams["exposure_compensation_ev"]
                exposureEvByMethod = solved.exposureEvByMethod
                retargetSolvedEV()
            } else {
                sidecar.solvedEV = nil
                exposureEvByMethod = nil
            }
            scheduleSave()
            clock.lap("solve")
            let issuedGeneration = serviceGeneration
            let key = residentPrintKey(for: url, params: scheduler.sent, tier: .live)
            let rr = try await client.render(.reprint, RenderRequest(sessionID: r.sessionID,
                includePictureMask: scheduler.sent.filmEdge.effective && pair == nil))
            clock.lap("reprint")
            canvasLog(clock.summary()
                      + (warmUpMs.map { "  ·  warm_up \(Int($0)) ms" } ?? "")
                      + "  ·  core=\(renderCore ?? "?")"
                      + (backend?.sessionCache.map { "  ·  \($0.summary)" } ?? ""))
            guard isCurrentDecode(d, for: url), framing == wantedEngineFraming, serviceSessionID == r.sessionID else { return nil }
            applyRender(rr, generation: issuedGeneration, cacheKey: key)
            noteOpen(clock, url: url, mode: "develop",
                     pixels: CGSize(width: r.meta.width, height: r.meta.height))
            // What the status line names is the working space and the space on
            // screen. It used to name the *input* space — a third thing again,
            // so the bar read "ProPhoto RGB" under a Display P3 picture
            // (RFC-018 §4.1). `detectedInput` still carries the input space
            // for anyone who asks; it is just no longer presented as either of
            // the two this line is about.
            statusBase = "\(url.lastPathComponent)  ·  \(r.meta.width)×\(r.meta.height)  ·  \(colourSummary)"
            if let b = backend, b.isSlowPath {
                // Loud, because the symptom is otherwise just "slow" and the
                // cause is usually that the engine is not in this checkout.
                stockWarning = "Rendering on the \(b.label) path, not the GPU core — see HANDOFF-GPU-WIRING.md."
            }
            status = "\(statusBase!)  ·  \(rr.response.reprint ? "reprint" : "render") \(Int(rr.response.elapsedMs)) ms"
            // The user may have moved a slider while the film side was running.
            scheduler.request(sidecar.params)
            return r.sessionID
        } catch is CancellationError {
            return nil
        } catch {
            guard isCurrentDecode(d, for: url) else { return nil }
            noteFailure(error, operation: "develop", frame: url.lastPathComponent,
                        pixels: Int(d.pixelSize.width * d.pixelSize.height))
            // The status line keeps the *raw* text here, as it did before the
            // record existed: this is the one place a developer watching the
            // window wants the engine's own words, and `noteFailure` has
            // already put the user-facing sentence in `lastError`.
            status = "\(error)"
            if case EngineClient.ClientError.noResources = error { serviceReady = false }
            return nil
        }
    }

    // MARK: - colour

    /// What the status line says about colour: **one space**, the one the
    /// picture is in and the one the canvas is tagged with.
    ///
    /// It used to read `ProPhoto RGB → Display P3`, and before that it named
    /// the *input* space under a picture in another one (RFC-018 §4.1). Neither
    /// is true now: ColorSync converts the tagged canvas for whatever display
    /// this is, so there is no second space for the app to name — and the user
    /// asked for less of this in the interface rather than more ("there's not
    /// much need to actually explaining that much, right?").
    private var colourSummary: String { workingSpaceName }

    /// Record the space the engine resolved for this session.
    ///
    /// Nothing is installed and nothing is fetched: the canvas draws this space
    /// and is tagged with it, and the engine's colour numbers are fetched only
    /// when an export or a proof actually needs to convert to a destination
    /// (`ColourManagement`, from `Exporter` and `SoftProof`).
    private func noteWorkingSpace(_ source: String) {
        workingSpaceName = source
        log.info(.engine, "working_space", [.init("space", source)])
    }

    private func applyRender(_ outcome: RenderOutcome, generation: Int, composed: Bool = false,
                             cacheKey: CacheKey? = nil) {
        // A pair's print is cut together from its frames' own prints first
        // (`composePairRender`), and comes back here as `composed`.
        if pair != nil, !composed {
            pairLastRender = (outcome, generation)
            if pairIsLayered {
                Task { await composePairRender(outcome, generation: generation) }
                return
            }
            // One print for the whole piece: nothing to cut together.
            pairShowsComposite = false
        }
        rendersLanded += 1
        let r = outcome.response
        guard generation == serviceGeneration else {
            noteRenderOutcome(r, generation: generation, outcome: "superseded")
            canvasLog("applyRender dropped: generation \(generation) != \(serviceGeneration)"); return
        }
        guard let url = selection else { canvasLog("applyRender dropped: no selection"); return }
        if let cacheKey, cacheKey != requestedPrintKey(for: url, tier: .live) {
            noteRenderOutcome(r, generation: generation, outcome: "input_superseded")
            return
        }
        guard let tex = outcome.texture, let w = r.width, let h = r.height else {
            noteRenderOutcome(r, generation: generation, outcome: "no_pixels")
            canvasLog("applyRender dropped: the engine returned no texture"); return
        }
        noteRenderOutcome(r, generation: generation, outcome: "applied")
        canvasLog("applyRender uploaded \(w)x\(h)")
        // Before the store takes it: whether this is the frame's first print
        // decides whether it is a memory boundary (§3).
        let firstPrint = renderer.store.print(for: url) == nil
        // Only the first print in the editor gets a shorter settling period.
        // Cache eviction during a slider drag must not make a print "first".
        let initialPrint = printOnCanvas == nil && projects?.active != nil && decoded?.isRAW == true
            && pair == nil && !batchExporting && !sidecar.params.doubleExposure.active
        let sourceSize = decoded?.pixelSize
        let native = r.tier == "full"
        let sourceWidth = sourceSize.map { Int($0.width.rounded()) }
        let sourceHeight = sourceSize.map { Int($0.height.rounded()) }
        func cacheLivePrint() {
            renderer.store.setPrint(tex, stamp: Self.printStamp(scheduler.sent), for: url,
                costMs: r.elapsedMs + (openClock?.setupMs ?? 0), cacheKey: cacheKey,
                sourceWidth: sourceWidth, sourceHeight: sourceHeight)
        }
        if native {
            renderer.store.setFullRender(tex, stamp: printStamp, costMs: r.elapsedMs,
                cacheKey: residentPrintKey(for: url, params: scheduler.sent, tier: .full),
                sourceWidth: sourceWidth, sourceHeight: sourceHeight, for: url)
            renderer.setFullRender(tex)
        } else {
            cacheLivePrint()
            // Nil keeps the logical size the decode established (D4).
            renderer.setLive(tex, logical: scheduler.sent.cutsFrame && !sidecar.noFilm
                             ? filmCanvasLogicalSize(for: tex, frame: nativeSourceSize) : nativeSourceSize)
        }
        presentedLatitudeExposure = scheduler.sent.simulateCapture ? scheduler.sent.exposureCompensationEV : nil
        renderer.exposurePreviewRequiresMask = scheduler.sent.filmEdge.effective
        renderer.exposurePreviewMask = outcome.pictureMask
        if tool == .crop { refreshCropGate() }
        let finishingExposure = latitude.pendingExposure != nil && latitude.pendingExposure == presentedLatitudeExposure
        if latitude.pendingExposure == presentedLatitudeExposure {
            latitude.pendingExposure = nil
            if latitude.exposureDraft == nil { discardExposureDraft() }
        }
        printOnCanvas = url
        // This print is at the **preview resolution**. For a frame bigger than
        // that it is interpolated at 100 %, so it is not the finished picture
        // yet — the native render that follows is, and this flag is what says
        // so. It is also what the export harness waits on, which is the other
        // reason it must not clear until the native render lands.
        previewSoft = wantsFullRender
        lastRenderMs = r.elapsedMs
        if pair != nil { refreshPairGates(); placementLanded() }
        if let base = statusBase { status = "\(base)  ·  \(r.reprint ? "reprint" : "render") \(Int(r.elapsedMs)) ms" }
        if latitudeExposureEnabled, frameStates[url] == .unprocessed {
            latitude.offerOverlayOnFirstPrint()
        }
        frameStates[url] = .processed
        sidecar.state = .processed
        scheduleSave()
        updateThumbnail(url, from: sidecar.noFilm ? (renderer.original ?? tex) : tex)
        scheduleLatitudeRefresh()
        resolvePendingPlacement()
        if firstPrint {
            sampleMemory("first_print")
            // Admission used the earlier engine.open sample. If the input
            // buffers have since drained, give this same texture one more
            // chance to reach disk on selection change, under the same limits.
            if !native, cacheKey != nil, renderer.store.print(for: url) == nil {
                cacheLivePrint()
            }
        }
        // The native render is the next step. A resident one made from
        // *different* parameters is no longer the print on screen, and showing
        // it would be showing a different film; one made from these parameters
        // is still the truth, so an undo — or a slider dragged back to where
        // it started — shows it again instead of re-rendering.
        if native {
            previewSoft = false
            schedulePrintWriteback()
        } else if !wantsFullRender {
            // Nothing a native render could add: after the crop the frame is
            // no bigger than the preview resolution, so what is on the canvas
            // already is the frame's own pixels.
            fullTask?.cancel(); fullTask = nil
            fullPending = false
            renderer.dropFullRender()
            renderer.store.dropFullRender()
            previewSoft = false
        } else if let resident = renderer.store.fullRender(for: url, stamp: printStamp),
                  !canCacheSinglePrint || (renderer.store.fullEntry(for: url)?.cacheKey != nil
                    && renderer.store.fullEntry(for: url)?.cacheKey
                    == residentPrintKey(for: url, params: scheduler.sent, tier: .full)) {
            fullTask?.cancel(); fullTask = nil
            fullPending = false
            renderer.setFullRender(resident)
            previewSoft = false
        } else {
            renderer.dropFullRender()
            renderer.store.dropFullRender()
            scheduleFullRender(exposure: finishingExposure || exposureReopenID != nil, initial: initialPrint)
        }
    }

    /// The app's half of §3 `render`. The engine's record says what a render
    /// cost (`EngineClient.noteRender`); this one says what became of it —
    /// applied, superseded, or dropped because the engine returned no pixels —
    /// and which generation it belonged to.
    ///
    /// `debug`, because it answers a second question ("did the render I am
    /// looking at actually land?"), asked while diagnosing rather than in
    /// general. The `info` record is the one that is always exactly one per
    /// render; a superseded render has no `applied` line beside it, which is
    /// itself the answer.
    private func noteRenderOutcome(_ r: RenderResponse, generation: Int, outcome: String) {
        log.debug(.render, "outcome", [
            .init("outcome", outcome),
            .init("generation", generation),
            .init("service_generation", serviceGeneration),
            .init("renders_landed", rendersLanded),
            .init("tier", r.tier),
            .init("px", (r.width ?? 0) * (r.height ?? 0)),
            .init("ms", r.elapsedMs),
            .init("frame", selection?.lastPathComponent ?? "-"),
        ])
    }

    private func markStale() {
        guard let url = selection, frameStates[url] == .processed else { return }
        // The service will catch up within a reprint; only the *thumbnail*
        // goes stale, and it clears when the next render lands.
        frameStates[url] = .stale
    }

    private func updateThumbnail(_ url: URL, from tex: MTLTexture) {
        let maxEdge = 320
        let long = max(tex.width, tex.height)
        var source: MTLTexture
        if long > maxEdge {
            let scale = Double(maxEdge) / Double(long)
            let w = max(1, Int((Double(tex.width) * scale).rounded()))
            let h = max(1, Int((Double(tex.height) * scale).rounded()))
            guard let small = renderer.applyResize(tex, width: w, height: h) else { return }
            source = small
        } else {
            source = tex
        }
        // RFC-028: a DI's texture holds Cineon codes. The thumbnail and the
        // Navigator show what the canvas shows, through the same table.
        if digitalIntermediateActive {
            var viewOnly = Layer2Uniforms(); viewOnly.enabled = 0
            if let decoded = renderer.applyLayer2(to: source, uniforms: viewOnly, hsl: HSLUniforms()) { source = decoded }
        }
        let box = TextureBox(source)
        Task.detached(priority: .utility) {
            guard let cg = box.texture?.makeCGImage() else { return }
            let s = Double(maxEdge) / Double(max(cg.width, cg.height))
            let w = max(1, Int(Double(cg.width) * s)), h = max(1, Int(Double(cg.height) * s))
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: ImageDecoder.displayP3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            if let small = ctx.makeImage() { ThumbnailCache.shared.store(small, for: url) }
            await MainActor.run { NotificationCenter.default.post(name: .thumbnailUpdated, object: url) }
        }
    }

    // MARK: - the retired decode cache

    /// Where the linear-TIFF handoff cache used to live.
    nonisolated static var legacyLinearCache: URL { cacheRoot.appending(path: "linear") }

    /// Delete what the linear-TIFF cache left behind.
    ///
    /// The cache existed because the engine once lived in another process and
    /// took a file. Since RFC-014 it has taken pixels, so every entry was a
    /// file this process wrote only to read back, at 6.4–7.1 s per 45 MP
    /// frame; the frame now goes to the engine straight from the decode, and
    /// nothing reads these files. They were up to 4 GB (a 4 GB LRU, 363 MB an
    /// entry), which is the user's disk, not ours to keep. Off the main
    /// thread, and quiet on failure: a directory that is already gone is the
    /// normal case after the first launch.
    /// Re-read what the store holds. Called by the Settings page on the timer
    /// it already runs; nothing else needs the number.
    func refreshDiskCacheUsage() {
        guard let diskCache else { return }
        Task { [weak self] in
            let bytes = (try? await diskCache.totalBytes()) ?? 0
            await MainActor.run { self?.diskCacheBytes = bytes }
        }
    }

    /// Empty it. Everything here can be remade from the original files, which
    /// is why this needs no confirmation and why the caption says so.
    func clearDiskCacheNow() async throws -> UInt64 {
        guard let diskCache else { return 0 }
        let before = try await diskCache.totalBytes()
        try await diskCache.clearAll()
        diskCacheBytes = try await diskCache.totalBytes()
        return before - min(before, diskCacheBytes)
    }

    nonisolated static func removeLegacyLinearCache() {
        let dir = legacyLinearCache
        Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Drop the engine's frame and keep the decode: the next request opens
    /// the engine again on the frame as it now has to be cut (a film edge
    /// switched, or its framing moved). `scheduleReopen` without the decode.
    func releaseEngineFrame() {
        resetLatitudeExposurePreview()
        developTask?.cancel(); developTask = nil
        scheduler.invalidate()
        releaseEngineAccounting()
        serviceSessionID = nil
        engineFraming = nil
        enginePrintInput = nil
        engineHasFaceEvidence = false
        fullPending = false
        fullTask?.cancel(); fullTask = nil
        fullGeneration += 1
        renderer.dropFullRender()
        renderer.store.dropFullRender()
    }

    /// The canvas's own grade: the frame's, or none for a pair (its picture
    /// is already graded frame by frame).
    private func pushLayer2(_ adjustments: Adjustments) {
        let shown = pairIsLayered ? Adjustments() : adjustments
        renderer.layer2 = shown.uniforms
        renderer.hsl = shown.colorUniforms
        renderer.setCurves(shown.curves)
    }

    /// Whether the piece on the canvas is of an older pair than the one written.
    var pairDecodeIsStale: Bool { decodeIsStale }

    /// `scheduleReopen` for the pair's own writes (`updatePair`).
    func schedulePairReopen() { scheduleReopen() }

    /// The frame a filmstrip drag is carrying, from the moment it leaves its
    /// cell. The window's own file drop reads it: a thumbnail let go over the
    /// window is not a file handed to the app, and must not open as one.
    var draggedFrame: URL? {
        get { draggedFrameBox }
        set { draggedFrameBox = newValue }
    }

    /// Move `id` to where `target` is in the filmstrip: before it when moving
    /// left, after it when moving right — the dragged cell takes the place of
    /// the cell it is over, as the strip shows it while the drag is in flight.
    func moveFrame(_ id: URL, onto target: URL) {
        guard id != target, !batchExporting else { return }
        var ordered = filmstripSort.applied(to: frames)
        guard let from = ordered.firstIndex(where: { $0.id == id }),
              let to = ordered.firstIndex(where: { $0.id == target }) else { return }
        let frame = ordered.remove(at: from)
        ordered.insert(frame, at: to)
        frames = ordered
        filmstripSort = .manual
    }

    /// The drag ended on the strip: its order is the folder's from now on.
    func frameOrderChanged() {
        draggedFrame = nil
        guard filmstripSort == .manual, !batchExporting else { return }
        if projects == nil { FrameOrder.save(frames.map(\.id)) }
    }

    /// Ignore a thumbnail released over its own window. Finder drops, the
    /// import button and subsequent file-open events share the queue path.
    func dropped(files urls: [URL]) {
        let own = draggedFrame
        draggedFrame = nil
        if let own, urls.count == 1, urls[0].standardizedFileURL == own.standardizedFileURL { return }
        addToQueue(urls)
    }

    func addToQueue(_ urls: [URL]) {
        guard !urls.isEmpty, !batchExporting else { return }
        guard !frames.isEmpty || projects?.active != nil else { open(urls: urls); return }

        let files = Library.frames(from: urls, recursive: projects != nil && workflow.imports.recursive)
        let pairs = urls.filter { HalfFramePair.isPair($0) && HalfFramePair.load($0) != nil }
        guard !files.isEmpty || !pairs.isEmpty else {
            status = L("No supported photos found.", zh: "未找到可导入的照片。")
            return
        }
        var seen = Set(frames.map { $0.id.standardizedFileURL })
        var incoming = Self.withPairs(files) + pairs.map { Frame(id: $0) }
        let inputCount = incoming.count
        if let projects, let id = projects.active?.id {
            // Seeding a duplicate would silently change a previously untouched photo.
            incoming.removeAll { frame in
                let key = HalfFramePair.isPair(frame.id) ? projects.pairs(id).appending(path: frame.id.lastPathComponent) : frame.id
                return seen.contains(key.standardizedFileURL)
            }
            do { incoming = try importedFrames(incoming, into: id, library: projects) }
            catch { projects.message = error.localizedDescription; return }
        }
        let additions = incoming.filter { seen.insert($0.id.standardizedFileURL).inserted }
        if projects != nil, additions.count < inputCount, workflow.imports.warnDuplicate {
            let count = inputCount - additions.count
            importNotice = L("Skipped \(count) duplicates", zh: "已跳过 \(count) 张重复照片")
        }
        if !additions.isEmpty {
            // Freeze the visible sort before appending. Don't write a partial
            // queue back as the folder's saved drag order.
            frames = filmstripSort.applied(to: frames) + additions
            filmstripSort = .manual
            for frame in additions {
                let saved = loadEdit(for: frame.id)
                if saved != nil { projects?.active?.recorded?.insert(frame.id) }
                if saved?.hasProjectEdits == true { projects?.edited.insert(frame.id) }
                frameStates[frame.id] = saved?.state ?? .unprocessed
                savedGeometry[frame.id] = saved?.geometry ?? .default
                if saved?.params.cutsFrame == true { filmEdgeThumbnails.insert(frame.id) }
            }
            if additions.contains(where: { !filmstripFilter.includes(frameStates[$0.id] ?? .unprocessed) }) {
                filmstripFilter = .all
            }
            libraryTitle = L("\(frames.count) photos", zh: "\(frames.count) 张照片")
        }

        // One photo opens immediately. A batch or an existing multi-selection
        // keeps the current canvas and sync source intact.
        if projects != nil && !workflow.imports.selectNew { return }
        if projects != nil, picked.count <= 1, (selection == nil || additions.count == 1), let first = additions.first {
            click(first.id)
            return
        }
        if projects != nil { return }
        if picked.count <= 1, files.count + pairs.count == 1,
           let url = files.first?.id ?? incoming.first?.id,
           let frame = frames.first(where: { $0.id.standardizedFileURL == url.standardizedFileURL }) {
            if !filmstripFilter.includes(frameStates[frame.id] ?? .unprocessed) { filmstripFilter = .all }
            if frame.id != selection { click(frame.id) }
        }
    }

    /// Put a new item in the filmstrip (a pair made in this session).
    func insertFrame(_ frame: Frame, at index: Int) {
        guard !frames.contains(where: { $0.id == frame.id }) else { return }
        frames.insert(frame, at: min(max(index, 0), frames.count))
        frameStates[frame.id] = .stale
    }

    private func scheduleReopen(exposure: Bool = false) {
        resetLatitudeExposurePreview()
        // Include the debounce. An older decode must not dismiss a newer edit.
        let exposureID = exposure ? UUID() : nil
        exposureReopenID = exposureID
        // A cached print can be visible without a live engine session. Reopen
        // it through the film after an input edit, even on the first change.
        if sidecar.state != .unprocessed { wantsDevelop = true }
        decodeIsStale = true
        reopenTask?.cancel()
        reopenTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let url = selection else { return }
            loadTask?.cancel()
            // A develop of the *previous* decode is not the develop of this
            // one: it would open the engine on a TIFF that is already
            // superseded. `wantsDevelop` is left alone, so a frame that was
            // never developed is re-decoded and nothing more.
            developTask?.cancel(); developTask = nil
            renderer.store.invalidatePrint(for: url)
            previewSoft = true
            // The intents' EVs belong to the decode being replaced, so
            // they go with it: the label would otherwise be quoting the old
            // exposure while the new decode is on its way. The develop that
            // follows is what refills them.
            exposureEvByMethod = nil
            // The engine keeps the frame the *previous* decode made, and it
            // has no idea a decode happened after it. Without this, `load`'s
            // tail would find that session already there, decide the frame was
            // developed, and reprint from the old decode — a white-balance
            // change that changes nothing the user can see. Dropping the
            // session is what `select` and `unloadSelection` do on a frame change;
            // a re-decode is a frame change as far as the engine is concerned
            // (RFC-015 §1.1).
            scheduler.invalidate()
            releaseEngineAccounting()
            serviceSessionID = nil
            engineFraming = nil
            enginePrintInput = nil
            engineHasFaceEvidence = false
            // The native render is made from the engine's frame too, so it
            // would otherwise keep the old white balance. Both copies have to
            // go: the renderer's is the one on screen now, and the store's is
            // the one `applyRender` would find and show again.
            //
            // The store's copy is the subtle one. The slot is stamped with
            // `printStamp`, which is the *film* params — a white balance is a
            // decode setting and does not appear in it, so the resident render
            // still matches its own stamp and the cache serves it back as if
            // it were current, which puts the old colour on screen.
            fullPending = false
            fullTask?.cancel(); fullTask = nil
            fullGeneration += 1
            renderer.dropFullRender()
            renderer.store.dropFullRender()
            cancelNativeOriginal()
            decodedGeneration = 0
            // `decoded` is still the frame the user has just changed *away*
            // from, and it stays there until the new decode lands — the panel
            // reads it (`setWhiteBalance`, `pickNeutral`) and clearing it
            // would blank and refill the white-balance controls on every drag.
            // So the develop is told instead: until the new decode is in hand,
            // a develop would open the engine on the old frame, and `load`'s
            // tail would then keep that session as if it were the new one.
            decodeIsStale = true
            let gen = pipeline.supersede()
            loadTask = Task {
                await load(url, generation: gen)
                if let exposureID, exposureReopenID == exposureID { exposureReopenID = nil }
            }
        }
    }

    // MARK: - sidecar

    private func scheduleSave() {
        saveTask?.cancel()
        let seconds = projects == nil ? 0 : workflow.imports.seconds
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(seconds == 0 ? 500 : seconds * 1000))
            guard !Task.isCancelled else { return }
            flushSave()
        }
    }

    @discardableResult func flushSave() -> Bool {
        if agentReadOnly { return true }
        saveTask?.cancel()
        guard let url = selection else { return true }
        do {
            // Closing a project can beat the very first render. Restore the
            // requested print even when no finished texture has landed yet.
            if projects?.active != nil, wantsDevelop, sidecar.state == .unprocessed {
                sidecar.state = .stale
                frameStates[url] = .stale
            }
            try saveEdit(sidecar, for: url)
            // What a reader of the file will see, not what was in memory: the
            // codec is not an identity for every field (a nil date-back
            // `camera` reads back as 135), and `sidecarStoreChanged` compares
            // the file against this. Recorded as the in-memory value, the
            // window's own write looked like someone else's and was adopted
            // over every edit made after it.
            var written = (try? JSONDecoder().decode(Sidecar.self, from: JSONEncoder().encode(sidecar))) ?? sidecar
            written.source = Sidecar.identity(of: url)
            lastSynced[url] = written
        } catch {
            projects?.message = error.localizedDescription
            return false
        }
        savedGeometry[url] = sidecar.geometry
        if sidecar.params.cutsFrame { filmEdgeThumbnails.insert(url) } else { filmEdgeThumbnails.remove(url) }
        return true
    }

    // MARK: - white balance

    /// The camera's own white balance for the frame on screen, or nil until a
    /// decode has landed. Ticking an "As Shot" box means pinning to these, so
    /// with nothing to pin to the boxes are disabled (`WhiteBalanceBoxes`).
    var asShotWhiteBalance: WhiteBalanceBoxes.AsShot? {
        guard let s = shot, let t = s.asShotTemperature, let tn = s.asShotTint else { return nil }
        return (t, tn)
    }

    /// The file the white balance and the lens correction are about: the
    /// frame on the canvas, or on a pair the picked frame's own (the piece is
    /// two frames laid out, not a RAW, and has no camera white balance).
    var shot: PairComposer.Shot? {
        // Read on a pair too: the frames' shots are known when its decode lands.
        let d = decoded
        if pair != nil { return focusHole.flatMap { PairComposer.shots.shot(for: $0.path) } }
        return d.map { PairComposer.Shot(isRAW: $0.isRAW, lensCorrectionSupported: $0.lensCorrectionSupported,
                                         asShotTemperature: $0.asShotTemperature, asShotTint: $0.asShotTint) }
    }

    /// Whether native temperature and tint are available (before the decode lands, by
    /// the file's name).
    var shotIsRAW: Bool {
        if let s = shot { return s.isRAW }
        let url = pair != nil ? focusHole?.url : selection
        return url.map { ImageDecoder.rawExtensions.contains($0.pathExtension.lowercased()) } ?? false
    }

    /// What the two "As Shot" boxes read right now.
    var whiteBalanceBoxes: WhiteBalanceBoxes {
        WhiteBalanceBoxes(decode, asShot: asShotWhiteBalance)
    }

    func setTempAsShot(_ on: Bool) {
        decode = whiteBalanceBoxes.applying(temp: on, tint: nil, to: decode, asShot: asShotWhiteBalance)
    }

    func setTintAsShot(_ on: Bool) {
        decode = whiteBalanceBoxes.applying(temp: nil, tint: on, to: decode, asShot: asShotWhiteBalance)
    }

    /// Dragging the temperature slider. The axis is no longer the camera's, so
    /// the decode becomes `.custom` at the value shown — and whether the
    /// "As Shot" box then reads ticked is `WhiteBalanceBoxes`' question, not
    /// this one's: dragging onto the camera's own value is the same picture as
    /// `.asShot` and reads the same way.
    func setTemperature(_ kelvin: Double) {
        var d = decode
        d.temperature = kelvin
        d.whiteBalance = .custom
        decode = d
    }

    func setTint(_ tint: Double) {
        var d = decode
        d.tint = tint
        d.whiteBalance = .custom
        decode = d
    }

    func setWhiteBalance(_ mode: DecodeSettings.WhiteBalance) {
        var d = decode
        d.whiteBalance = mode
        if let k = mode.kelvin { d.temperature = k; d.tint = 0 }
        else if mode == .asShot, let shot = asShotWhiteBalance { d.temperature = shot.temperature; d.tint = shot.tint }
        decode = d
    }

    func cancelBalanceMeasurement() {
        balanceTask?.cancel()
        balanceTask = nil
        measuringBalance = false
        wbPickerActive = false
        balanceMessage = nil
    }

    func measureInputBalance(at point: CGPoint? = nil) {
        guard let url = selection, pair == nil, !batchExporting,
              point == nil || !filmEdgeShowsFilm else { return }
        cancelBalanceMeasurement()
        measuringBalance = true
        balanceTask = Task {
            defer {
                if !Task.isCancelled { measuringBalance = false; balanceTask = nil }
            }
            guard let frame = await ensureDecoded(), selection == url, !Task.isCancelled else { return }
            let originalSettings = decode
            let shift = await Task.detached(priority: .userInitiated) {
                ImageDecoder.estimateBalance(frame, current: originalSettings.inputBalance, point: point)
            }.value
            guard !Task.isCancelled, selection == url, decode == originalSettings,
                  decoded?.lifetime === frame.lifetime, !batchExporting else { return }
            guard let shift else {
                balanceMessage = L("No reliable neutral. Try another grey area.", zh: "未找到可靠中性色，请选另一处灰色区域。")
                return
            }
            decode.inputBalance = shift
        }
    }

    // MARK: - CanvasHost

    func viewportChanged() {
        viewportSnapshot = renderer.viewport
        // Every re-pivot compensates the viewport, so this funnel is where
        // the mirror catches up: the two cannot disagree while both are read
        // from the renderer at the same moment.
        cropPivot = renderer.cropPivot
        guard renderer.base != nil else { zoomPercent = 0; isFit = true; return }
        zoomPercent = renderer.viewport.zoomPercent
        if croppedLongEdge > 0 {
            // The zoom at which the drawn frame outgrows the preview tier's
            // texture. The trigger is the crossing, not the state: a pan,
            // resize or magnify while already past it must not ask again.
            let threshold = 100 * Double(previewLongEdge) / Double(croppedLongEdge)
            let pastPreview = wantsFullRender && Double(zoomPercent) > threshold
            if pastPreview && !wasPastPreview {
                requestNativeOriginal(trigger: "zoom_past_preview")
            }
            wasPastPreview = pastPreview
        } else {
            wasPastPreview = false
        }
        // While the crop tool is up the view is fitted to the whole
        // photograph rather than to the frame, so its scale is no longer
        // `fitScale` — but it is fitted, and the pill should say so.
        isFit = renderer.viewport.isFit || renderer.editingCrop
    }
    func picked(normalised n: CGPoint) {
        if pointPickerActive {
            pointPickerActive = false
            let source = canvasGeometry.sourcePoint(forOutput: n, imageSize: sourceImageSize)
            guard pair == nil, let rgb = renderer.pointSample(at: source),
                  rgb.max() - rgb.min() > 0.01 else {
                pointMessage = L("Pick a more colourful area.", zh: "请点选颜色更明显的区域。")
                return
            }
            pointMessage = nil
            var a = layerAdjustments
            var point = a.pointColor ?? PointColor(sample: rgb)
            point.sample = rgb
            a.pointColor = point
            layerAdjustments = a
        }
        else if wbPickerActive {
            wbPickerActive = false
            // The pointer belongs to the cropped/turned output. The linear
            // The decode includes perspective correction but no canvas geometry.
            let source = canvasGeometry.sourcePoint(forOutput: n, imageSize: sourceImageSize)
            measureInputBalance(at: source)
        }
        else if curvePickerActive { curvePickerActive = false; addCurvePoint(at: n) }
        else if let id = maskColorPick { maskColorPick = nil; pickMaskColor(id, at: n) }
    }

    /// Sample the print under the cursor into a colour-range component. Read
    /// from the *base* texture — the print before Layer 2 — because that is
    /// what the shader's coverage test compares against.
    private func pickMaskColor(_ component: UUID, at n: CGPoint) {
        guard let base = renderer.base, let rgb = Session.sample(base, at: n),
              var m = selectedMask, let i = m.components.firstIndex(where: { $0.id == component }) else { return }
        m.components[i].color = SIMD3<Double>(Double(rgb.x), Double(rgb.y), Double(rgb.z))
        selectedMask = m
    }
    /// Pick a paper. The one place print stock is chosen, so the fast flip
    /// has one place to hook into.
    ///
    /// The preview is started **before** the parameter is set, and that
    /// ordering is the whole of why it is fast: `EngineClient` is an actor,
    /// so a table lookup queued behind the reprint the setter schedules
    /// would arrive after the thing it was meant to precede.
    /// Whether the chosen film is a reversal (slide) stock — Provia, Velvia,
    /// Ektachrome, Kodachrome.
    ///
    /// A positive is already a viewable image, so the paper stage has nothing
    /// to interpret: the print list greys out and the frame is scanned rather
    /// than printed. The catalogue has carried `type` since it was generated
    /// and nothing read it until now.
    var filmIsPositive: Bool { catalog.stock(params.filmStock)?.isPositive ?? false }
    /// The film has no anti-halation layer to switch (CineStill 800T).
    var filmHasNoAntihalationLayer: Bool { catalog.stock(params.filmStock)?.hasNoAntihalationLayer ?? false }

    /// RFC-028: whether this frame renders as a Digital Intermediate.
    var digitalIntermediateActive: Bool {
        params.digitalIntermediateActive(filmIsPositive: filmIsPositive)
    }

    /// Whether `texture` holds Cineon codes: a question about the print it
    /// is, not about the settings. The settings move before a print does and
    /// stay moved if the print fails, and the canvas goes on showing the one
    /// it has — so a print of this frame answers from the parameters it was
    /// made with (its stamp in the store), the decode and a paper preview are
    /// never a DI, and anything else is a render just made from the settings
    /// (an export's own).
    func isDigitalIntermediate(_ texture: MTLTexture) -> Bool {
        if let url = selection {
            let stamp: String?
            if let full = renderer.store.fullEntry(for: url), full.texture === texture { stamp = full.stamp }
            else if let print = renderer.store.printEntry(for: url), print.texture === texture { stamp = print.stamp }
            else { stamp = nil }
            if let stamp {
                let answer = Self.stampIsDigitalIntermediate(stamp, catalog: catalog)
                knownPrints.setObject(NSNumber(value: answer), forKey: texture)
                return answer
            }
        }
        // A print the store has let go of while the canvas still shows it.
        if let known = knownPrints.object(forKey: texture) { return known.boolValue }
        if texture === renderer.live || texture === renderer.fullRender { return false }
        return digitalIntermediateActive
    }

    /// `FilmParams.digitalIntermediateActive`, read back off a print's stamp.
    nonisolated static func stampIsDigitalIntermediate(_ stamp: String, catalog: StockCatalog) -> Bool {
        var fields: [Substring: Substring] = [:]
        for field in stamp.split(separator: ";") {
            guard let eq = field.firstIndex(of: "=") else { continue }
            fields[field[..<eq]] = field[field.index(after: eq)...]
        }
        guard fields["digital_intermediate"] == "true", fields["scan_film"] != "true" else { return false }
        return !(catalog.stock(String(fields["film_stock"] ?? ""))?.isPositive ?? false)
    }

    /// Choose the Digital Intermediate in the print list. Like "No Print
    /// Profile" it leaves the paper where it was, so choosing a paper again
    /// comes back to it.
    func selectDigitalIntermediate() {
        guard !filmIsPositive else { return }
        var p = params
        p.digitalIntermediate = true
        p.scanFilm = false
        params = p
    }

    /// Settings ▸ Rendering: the DI's optional blue-sector compensation. An
    /// app setting (`FilmParams.diBlueCompensation`), so the open frame is
    /// pushed and reprinted here; every other frame reads it at open.
    var diBlueCompensation: Bool {
        get { FilmParams.diBlueCompensation }
        set {
            guard newValue != FilmParams.diBlueCompensation else { return }
            UserDefaults.standard.set(newValue, forKey: FilmParams.diBlueCompensationKey)
            diBlueCompensationRevision += 1
            guard digitalIntermediateActive, let sid = serviceSessionID, selection != nil else { return }
            Task { [weak self] in
                guard let self else { return }
                _ = try? await self.client.call(.setParams,
                    SetParamsRequest(sessionID: sid,
                                     paramsDelta: ["digital_intermediate_blue_compensation": .bool(newValue)]),
                    as: SetParamsResponse.self)
                guard self.serviceSessionID == sid, self.selection != nil else { return }
                let key = self.selection.flatMap { self.residentPrintKey(for: $0, params: self.scheduler.sent, tier: .live) }
                if let rr = try? await self.client.render(.reprint, RenderRequest(sessionID: sid,
                    includePictureMask: self.scheduler.sent.filmEdge.effective && self.pair == nil)) {
                    guard self.serviceSessionID == sid else { return }
                    self.applyRender(rr, generation: self.serviceGeneration, cacheKey: key)
                }
            }
        }
    }
    /// Observation hook for the Settings toggle; the value lives in defaults.
    private(set) var diBlueCompensationRevision = 0

    func selectPrintStock(_ stock: String) {
        // The one gate. `PrintProfileSection` greys the rows so the interface
        // says why, but the rule lives here so that a menu item, a sidecar or
        // a future caller cannot route around it.
        guard !filmIsPositive else { return }
        // Silver on silver, colour on colour (`StockCatalog.canPrint`).
        guard catalog.canPrint(film: params.filmStock, on: stock) else { return }
        if fastStockPreview, printLUTStocks[stock] != nil { startStockPreview(stock) }
        var p = params
        p.printStock = stock
        p.scanFilm = false
        p.digitalIntermediate = false
        params = p
    }

    /// Choosing a film also follows its **declared** paper, unless the user
    /// has already made a pairing of their own. The film list's rule, here so
    /// the agent layer (RFC-026) chooses a film exactly as a click does.
    func selectFilmStock(_ id: String) {
        let original = params
        var p = params
        p.filmStock = id
        if let target = catalog.stock(id)?.targetPrint,
           catalog.stock(target) != nil,
           !catalog.isDeclaredPairing(film: p.filmStock, paper: p.printStock) {
            p.printStock = target
        }
        // Between colour and black and white the paper cannot stay: the kept
        // pairing above is for a paper that can print this film.
        if !catalog.canPrint(film: id, on: p.printStock) {
            p.printStock = catalog.stock(id)?.targetPrint ?? FilmParams.default.printStock
        }
        params = p
        // A slide film has no print stage. A positive declares no
        // `targetPrint`, so the branch above leaves `printStock` where it
        // was — which is the point: coming back to a negative restores the
        // paper rather than landing on a default.
        applyFilmStageRule()
        if params == original, let selection, frameStates[selection] == .unprocessed {
            requestPrint()
        }
    }

    /// Choosing a film decides whether there is a print stage at all.
    ///
    /// Called by the film list. A positive is scanned, and `printStock` is
    /// deliberately **left alone** while that is true: `scanFilm` is a
    /// separate field from the paper for exactly this reason, so going back
    /// to a negative restores the paper that was chosen before rather than
    /// landing on a default.
    func applyFilmStageRule() {
        guard filmIsPositive, !params.scanFilm else { return }
        var p = params; p.scanFilm = true; params = p
    }

    /// The Camera section's Tone pill: which exposure intent the engine meters
    /// with (RFC-015 §2.3).
    ///
    /// A shoot-layer edit, so it re-renders the negative — and the Exp. Comp.
    /// sublabel ("auto +x EV") is a *report* of what the meter chose, so it has
    /// to be the new intent's number the moment the pill moves rather than a
    /// film render later. `retargetSolvedEV` is that, and it is a separate
    /// method because the pill is not the only thing that can change the Tone:
    /// so can a paste, which replaces `params` whole.
    ///
    /// `params`' setter is what pushes undo, requests the print and schedules
    /// the save, so this must go through it rather than around it.
    // MARK: - AE Method, Film Exposure, Lens Correction and the physical frame
    //
    // The Camera and Film sections of the 2026-09-17 drawing, wired. Every one
    // of these goes through an **existing** schema field: `auto_exposure`,
    // `auto_exposure_method`, `exposure_compensation_ev`, `film_format_mm` on
    // the engine side, and `CIRAWFilter` on the decode side. No route and no
    // parameter was added for any of it.

    /// The switch gates the exposure controls without overwriting their stored values.
    var simulatesCapture: Bool {
        get { selection != nil && params.simulateCapture }
        set {
            guard selection != nil, newValue != params.simulateCapture else { return }
            lastUndoAt = .distantPast
            var p = params
            p.simulateCapture = newValue
            params = p
            retargetSolvedEV()
            lastUndoAt = .distantPast
            if newValue {
                scheduleLatitudeRefresh()
                resolvePendingPlacement()
            }
        }
    }

    var aeMethod: AEMethod {
        get {
            // On a pair: the picked frame's own meter.
            if let hole = focusHole {
                var p = FilmParams.default
                p.autoExposure = hole.autoExposure
                p.autoExposureMethod = hole.meterMethod ?? sidecar.params.autoExposureMethod
                return AEMethod.of(p)
            }
            return AEMethod.of(params)
        }
        set {
            latitude.showsExposureHint = false
            guard newValue != aeMethod else { return }
            if let side = focusSide, pair != nil {
                var p = FilmParams.default
                p.autoExposureMethod = pair?[side]?.meterMethod ?? sidecar.params.autoExposureMethod
                newValue.apply(to: &p)
                updatePair(redecode: false) { $0[side]?.autoExposure = p.autoExposure; $0[side]?.meterMethod = p.autoExposureMethod }
                return
            }
            var p = params
            newValue.apply(to: &p)
            params = p
            retargetSolvedEV()
        }
    }

    /// The "As Shot" box under Film Exposure.
    ///
    /// It reads ticked when the frame is on the **linearized baseline**: the
    /// meter off and no compensation, which is the photograph exposed exactly
    /// as the camera recorded it. That is a *derived* state, like the two
    /// white-balance boxes beside it — it is ticked whenever the pair of
    /// values says so, not because a box was clicked.
    var filmExposureIsAsShot: Bool {
        if let hole = focusHole { return !hole.autoExposure && hole.exposureEV == 0 }
        return !params.autoExposure && params.exposureCompensationEV == 0
    }

    /// Ticking it: "+0.0 baseline (also `As Shot`, clicking this automatically
    /// switches AE method to custom)" — the PRD's own sentence, and both
    /// halves of it, because either one alone leaves the frame somewhere else.
    ///
    /// Unticking is deliberately a no-op. The box is a statement about two
    /// numbers, and "not the baseline" does not say *which* other exposure to
    /// go to; the way off it is to drag the slider or choose a method, which
    /// is also how the box came to be ticked.
    func setFilmExposureAsShot(_ on: Bool) {
        guard on, !filmExposureIsAsShot else { return }
        if let side = focusSide, pair != nil {
            updatePair(redecode: false) { $0[side]?.autoExposure = false; $0[side]?.exposureEV = 0 }
            return
        }
        var p = params
        p.autoExposure = false
        p.exposureCompensationEV = 0
        params = p
        retargetSolvedEV()
    }

    /// Whether the Lens Correction row can be used at all, and why not.
    ///
    /// The PRD's two rules, in the order it states them: only RAW can be
    /// corrected, and a RAW that does not carry the manufacturer's correction
    /// has nothing to switch — Core Image is already doing the standard thing
    /// from EXIF. Both come back as a greyed row rather than as a control that
    /// looks live and changes nothing.
    var lensCorrectionEnabled: Bool {
        guard let d = shot else { return false }
        return d.isRAW && d.lensCorrectionSupported
    }

    var lensCorrectionReason: String {
        guard let d = shot else { return "Open a frame to correct its lens." }
        if !d.isRAW { return "Lens correction applies to RAW input only." }
        if !d.lensCorrectionSupported {
            return "This RAW carries no lens correction. Core Image is already applying the standard EXIF correction."
        }
        return ""
    }

    func setLensCorrection(_ on: Bool) {
        var d = decode
        d.lensCorrection = on
        decode = d
    }

    // MARK: the physical frame

    var filmFrame: FilmFrame { FilmFrame.named(params.filmFrame) }
    var filmSide: FilmSide { FilmSide(rawValue: params.filmSide) ?? .short }

    func setFilmFrame(_ frame: FilmFrame) {
        var p = params
        p.filmFrame = frame.id
        // A preset **shows its own** side length; only Custom keeps the
        // user's. That is the PRD's "shows the actual Side length if
        // non-custom film type is selected".
        if frame.id != FilmFrame.custom.id {
            p.sideLengthMM = frame.side(filmSide)
        }
        p.filmFormatMM = derivedFilmFormatMM(side: filmSide, sideLengthMM: p.sideLengthMM)
        params = p
    }

    func setFilmSide(_ side: FilmSide) {
        var p = params
        p.filmSide = side.rawValue
        if p.filmFrame != FilmFrame.custom.id {
            p.sideLengthMM = FilmFrame.named(p.filmFrame).side(side)
        }
        p.filmFormatMM = derivedFilmFormatMM(side: side, sideLengthMM: p.sideLengthMM)
        params = p
    }

    /// Side Length, in millimetres. Only Custom may be typed into, which the
    /// view enforces by greying the field; this clamps anyway, because a
    /// number arriving from a pasted sidecar has not been through the view.
    func setSideLengthMM(_ mm: Double) {
        var p = params
        p.filmFrame = FilmFrame.custom.id
        p.sideLengthMM = mm.clamped(to: 1...500)
        p.filmFormatMM = derivedFilmFormatMM(side: filmSide, sideLengthMM: p.sideLengthMM)
        params = p
    }

    /// Re-derive `film_format_mm` from the frame the user described and the
    /// photograph's own shape. Called whenever either half can have changed:
    /// a decode landing, and a crop while the setting below is on.
    ///
    /// **`beforeOpen` is not an optimisation.** On the open path this runs
    /// between the decode landing and the engine's `open`, and going through
    /// the `params` setter there would `requestPrint()` — which is a develop,
    /// during an open that is contracted to stop at the decode
    /// (`OpenPathTests.testAnOpenStopsAtTheDecode`, which is how this was
    /// found). The value still reaches the engine, because `openDelta` is
    /// built from the sidecar a moment later and now carries it.
    func recomputeFilmFormat(beforeOpen: Bool = false) {
        let mm = derivedFilmFormatMM(side: filmSide, sideLengthMM: params.sideLengthMM)
        guard abs(mm - params.filmFormatMM) > 0.001 else { return }
        if beforeOpen {
            sidecar.params.filmFormatMM = mm
            scheduleSave()
        } else {
            var p = params
            p.filmFormatMM = mm
            params = p
        }
    }

    /// long ÷ short of the photograph, as the physical scale sees it.
    ///
    /// **Whether a crop counts is the user's decision** (PRD: "if a crop
    /// happens, user can decide in settings if the effects are
    /// recalculated"), and the default is that it does not. Off is also the
    /// physically true answer: cropping a negative does not make its grain
    /// coarser, it shows you less of the same negative. On means the opposite
    /// statement — that the cropped rectangle *is* the frame, re-mapped — and
    /// it is what someone shooting a 6×17 out of a 3:2 file wants.
    var physicalAspect: Double {
        let (w, h) = physicalFrame
        guard w > 0, h > 0 else { return 3.0 / 2.0 }
        return max(w, h) / min(w, h)
    }

    /// How many times the frame's long edge the crop's long edge is, when the
    /// crop is the frame; 1 when it is not.
    ///
    /// The engine never sees the crop — it develops the whole source and the
    /// crop is cut afterwards — and it derives the pixel pitch from the
    /// **source's** long edge (`pipeline.cpp`, `preprocess.crop_rescale`).
    /// So "the crop is a 36 mm frame" has to be said as "the source is
    /// 36 mm × this": the crop's own pixels at the crop's own pitch. Without
    /// it only the crop's *shape* reached the engine, so a crop to half the
    /// frame at the same ratio changed nothing at all, and a full-height 1:1
    /// out of a 3:2 135 frame — a 24 × 24 mm square of the same negative,
    /// whose grain should not change — came out 1.5× coarser.
    var cropScale: Double {
        guard (sidecar.params.cropScaleOverride ?? Session.recalculateEffectsAfterCrop),
              let size = decoded?.pixelSize, size.width > 0, size.height > 0 else { return 1 }
        let (w, h) = physicalFrame
        guard w > 0, h > 0 else { return 1 }
        return max(Double(size.width), Double(size.height)) / max(w, h)
    }

    /// The frame the physical scale is measured on, in pixels: the source,
    /// or the crop when the setting says the crop is the frame. The crop's
    /// size in pixels is the same at any straighten angle.
    private var physicalFrame: (Double, Double) {
        guard let size = decoded?.pixelSize, size.width > 0, size.height > 0 else { return (0, 0) }
        var w = Double(size.width), h = Double(size.height)
        if (sidecar.params.cropScaleOverride ?? Session.recalculateEffectsAfterCrop) {
            let c = sidecar.geometry.crop
            w *= c.width; h *= c.height
        }
        return (w, h)
    }

    /// `film_format_mm` for this frame, from the user's side and length.
    func derivedFilmFormatMM(side: FilmSide, sideLengthMM: Double) -> Double {
        // On a pair Film Format describes **one frame** (24 x 18 by default).
        // The engine is handed the whole piece, two frames and the gap along
        // its long edge, so its long edge is that many of the frame's.
        if let p = pair {
            let frame = Self.filmFormatMM(side: side, sideLengthMM: sideLengthMM, aspect: 24.0 / 18.0)
            return ((36 + p.effectiveSpacingMM) * frame / 24).clamped(to: 4...200)
        }
        return Self.filmFormatMM(side: side, sideLengthMM: sideLengthMM,
                          aspect: physicalAspect, cropScale: cropScale)
    }

    /// The engine's number, from the user's. It wants the frame's **long
    /// edge**; Side = Short means the length describes the other one, so the
    /// aspect is what closes the gap. `cropScale` carries a crop's physical
    /// frame out to the source's long edge (see `cropScale`).
    ///
    /// Clamped to the service's own 4…200: an extreme aspect with a 56 mm
    /// short side is arithmetic the engine would refuse, and a refused
    /// `set_params` is a render that does not happen rather than a frame that
    /// looks wrong. It is also where the crop-is-the-frame mode stops: a crop
    /// under about a fifth of a 135 frame's long edge asks for more than
    /// 200 mm, and its grain stops growing there.
    nonisolated static func filmFormatMM(side: FilmSide, sideLengthMM: Double,
                                         aspect: Double, cropScale: Double = 1) -> Double {
        let long = side == .long ? sideLengthMM : sideLengthMM * max(aspect, 1)
        return (long * max(cropScale, 1)).clamped(to: 4...200)
    }

    /// "Recalculate film effects after a crop" — `physicalAspect`'s switch,
    /// and a Settings toggle rather than a control on the rail: it is a
    /// statement about what a crop *means* in this app, not a per-frame edit.
    nonisolated static let cropRecalcKey = Session.uiKey + "recalculateEffectsAfterCrop"
    static var recalculateEffectsAfterCrop: Bool {
        get { UserDefaults.standard.bool(forKey: cropRecalcKey) }
        set { UserDefaults.standard.set(newValue, forKey: cropRecalcKey) }
    }

    /// RFC-025's *Decouple effects*: whether the Film section shows a strength
    /// for each effect beside its switch. A view preference, not an edit --
    /// `FilmParams.effects` is on the wire either way, so turning this off
    /// hides the sliders and never changes a picture. Read with `@AppStorage`
    /// under this key where a view has to follow it.
    nonisolated static let decoupleEffectsKey = Session.uiKey + "decoupleEffects"

    func setAutoExposureMethod(_ method: String?) {
        guard method != params.autoExposureMethod else { return }
        var p = params
        p.autoExposureMethod = method
        params = p
        retargetSolvedEV()
    }

    /// Put the EV the meter *would* report for the current Tone under the Exp.
    /// Comp. sublabel, from the map the last develop's `solve` left behind —
    /// which is why `solve` reports all four intents at once.
    ///
    /// Called by everything that changes the Tone: the pill above and
    /// `pasteSettings`, whose clip carries one. A method the map does not carry
    /// — a legacy sidecar's `nil`, or a frame that has never been developed —
    /// leaves the label alone for the develop to fill in.
    ///
    /// Undo needs no equivalent: it restores the whole `Sidecar`, `solvedEV`
    /// included, so the label comes back with the parameters that produced it.
    private func retargetSolvedEV() {
        guard sidecar.params.simulateCapture, sidecar.params.autoExposure else {
            sidecar.solvedEV = nil
            scheduleSave()
            return
        }
        guard let ev = sidecar.params.autoExposureMethod.flatMap({ exposureEvByMethod?[$0] })
        else { return }
        sidecar.solvedEV = ev
        scheduleSave()
    }

    private func startStockPreview(_ stock: String) {
        guard let url = selection, serviceSessionID != nil else { return }
        let landed = rendersLanded
        Task { [weak self, client] in
            guard let outcome = try? await client.previewStockLUT(stock, tier: "live"),
                  let texture = outcome.texture else { return }
            await MainActor.run {
                guard let self, self.selection == url, self.rendersLanded == landed,
                      self.params.printStock == stock, !self.params.scanFilm,
                      !self.params.digitalIntermediate else { return }
                // Not `store.setPrint`: this is not the print, and caching it
                // as one would hand it back on the next frame switch as
                // though the pipeline had produced it. It goes on the canvas
                // and is replaced by the render that is already on its way.
                self.renderer.setLive(texture)
                self.previewSoft = true
                let ms = String(format: "%.1f", outcome.meta.applyMs)
                self.status = "\(stock) from the baked print LUT in \(ms) ms — "
                            + "no glare, and not your print grade; the real print is rendering."
            }
        }
    }

    func geometryChanged(_ g: Geometry) { geometry = g }
    func straightenPreview(_ line: StraightenLine?) { straightenPreview = line }
    func stepFrame(_ delta: Int) { selectRelative(delta) }
    func toggledOriginal(_ on: Bool) {
        guard originalKeyHeld != on else { return }
        originalKeyHeld = on
        updateOriginalPreview()
    }

    func holdOriginalButton(_ on: Bool) {
        guard originalButtonHeld != on else { return }
        originalButtonHeld = on
        updateOriginalPreview()
    }

    private func updateOriginalPreview() {
        let on = showingOriginal
        if on { leaveCropTool() }
        renderer.showOriginal = on || filmEdgeFraming
        // Asking for the original is evidence that it is wanted: a frame
        // opened from the print cache only has the display cache's preview,
        // or nothing at all.
        if on { requestNativeOriginal(trigger: "original") }
    }

    /// Showing the original and cropping are two different questions about
    /// the frame, and the answers are drawn on top of one another: the crop
    /// handles, the thirds grid and the straighten line all sit over a
    /// picture that is no longer the one being cropped, and the before/after
    /// split's slider runs through the middle of them. The user asked for the
    /// simple resolution rather than a layering rule — "simply quit crop when
    /// show original is enabled" — so this is that, in the one place both
    /// entry points go through.
    ///
    /// It does not restore the crop tool afterwards. Coming back to the crop
    /// is a decision, and a tool that reappears under the pointer because a
    /// comparison ended is a tool nobody asked for.
    private func leaveCropTool() {
        guard tool == .crop else { return }
        tool = .select
    }

    func hovered(normalised n: CGPoint?) {
        guard let n, let base = renderer.base else { hoverValue = nil; return }
        hoverValue = Session.sample(base, at: n)
    }
    func contextMenu() -> NSMenu? {
        if pair != nil { return pairContextMenu() }
        let m = NSMenu()
        let fit = m.addItem(withTitle: "Zoom to Fit", action: #selector(zoomFit), keyEquivalent: "")
        fit.target = self; fit.isEnabled = !zoomLocked
        let hundred = m.addItem(withTitle: "Zoom to 100 %", action: #selector(zoomHundred), keyEquivalent: "")
        hundred.target = self; hundred.isEnabled = !zoomLocked
        m.addItem(.separator())
        m.addItem(withTitle: "Reset Crop", action: #selector(resetCrop), keyEquivalent: "").target = self
        m.addItem(withTitle: "Export…", action: #selector(exportMenu), keyEquivalent: "").target = self
        return m
    }
    @objc private func zoomFit() { zoomToFit() }
    @objc private func zoomHundred() { zoomTo(fraction: 1) }
    @objc private func resetCrop() { geometry = .default }
    @objc private func exportMenu() { showExport = true }

    /// What the engine's auto-exposure solved for this frame. The Exp. Comp.
    /// slider is an offset from it, so the UI has to say what the zero means
    /// (HANDOFF §4). The value comes from `solve(target:"exposure")` after
    /// `open` and is stored in the sidecar.
    var solvedEVLabel: String? {
        guard params.simulateCapture, let ev = sidecar.solvedEV else { return nil }
        return String(format: "auto %+.1f EV", ev)
    }

    func zoomToFit() {
        guard !zoomLocked else { return }
        renderer.viewport.fit(); viewportChanged(); renderer.needsDraw?()
    }
    /// The navigator's click and drag: put the frame's normalised point `n` at
    /// the centre of the canvas, at the current zoom. The one clamp still
    /// applies, so near an edge the view stops at the edge rather than showing
    /// the surround. Nothing to do at fit, where there is nowhere to go.
    func centreView(onNormalised n: CGPoint) {
        guard !zoomLocked else { return }
        var v = renderer.viewport
        guard !v.isFit else { return }
        v.offset = CGPoint(x: v.viewport.width / 2 - n.x * v.image.width * v.scale,
                           y: v.viewport.height / 2 - n.y * v.image.height * v.scale)
        v.clamp()
        renderer.viewport = v
        viewportChanged(); renderer.needsDraw?()
    }
    func zoomTo(fraction: CGFloat) {
        guard !zoomLocked else { return }
        let v = renderer.viewport
        renderer.viewport.setScale(fraction * v.hundredScale, about: CGPoint(x: v.viewport.width / 2, y: v.viewport.height / 2))
        viewportChanged(); renderer.needsDraw?()
    }
    func zoomStep(_ dir: Int) {
        guard !zoomLocked else { return }
        let v = renderer.viewport
        renderer.viewport.stepZoom(dir, about: CGPoint(x: v.viewport.width / 2, y: v.viewport.height / 2))
        viewportChanged(); renderer.needsDraw?()
    }

    /// The Straighten slider's write. A scrub is a stream of writes and the
    /// view must not rescale under it, so this holds the refit until the
    /// end of the gesture — `ScrubSlider.onCommit`, which fires on release
    /// and on a typed value — instead of letting every degree refit the
    /// canvas. Every other angle entry point writes `geometry` directly and
    /// refits at once: the menu, "Straighten to 0°", an undo and the canvas
    /// gestures are all single writes.
    func scrubStraighten(to degrees: Double) {
        renderer.beginRotation()
        geometry = geometry.straightened(to: degrees, in: sourceImageSize)
    }

    /// The end of a Straighten scrub: refit the crop tool's view, once.
    func straightenScrubEnded() { renderer.endRotation() }

    private func addCurvePoint(at n: CGPoint) {
        guard let base = renderer.base, let v = Session.sample(base, at: n) else { return }
        var a = adjustments
        let l = 0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z
        var c = a.curves[.rgb]
        let x = CGFloat(l)
        c.insert(CGPoint(x: x, y: c.evaluate(x)))
        a.curves[.rgb] = c
        adjustments = a
    }

    /// Read one pixel of an rgba16Unorm texture (shared storage).
    nonisolated static func sample(_ tex: MTLTexture, at n: CGPoint) -> SIMD3<Float>? {
        guard tex.storageMode == .shared || tex.storageMode == .managed else { return nil }
        let x = Int(n.x * CGFloat(tex.width - 1)), y = Int(n.y * CGFloat(tex.height - 1))
        var px = [UInt16](repeating: 0, count: 4)
        tex.getBytes(&px, bytesPerRow: 8, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
        return SIMD3(Float(px[0]) / 65535, Float(px[1]) / 65535, Float(px[2]) / 65535)
    }

    // MARK: - the native render
    //
    // The model is at the top of the file, next to its state (search for "the
    // preview resolution, and the original image"). What lives here is the
    // machinery the zoom ladder used to own and the two-state model still
    // needs: when to start the native render, and whether this frame is worth
    // one at all.

    /// The Layer 1 parameters a print was made from, as a comparable string.
    /// This is what stamps a native render, so whether a resident texture is
    /// still the truth is a question about *data* rather than about which
    /// callback happened to run last.
    nonisolated static func printStamp(_ p: FilmParams) -> String {
        var stamp = p.wire.filter { field in
            switch field.name {
            case "overscan_factory_separate_halation": return field.value != .bool(false)
            case "overscan_perforation": return field.value != .string("none")
            case "diffusion_filter_active": return field.value != .bool(false)
            case "scene_curve": return field.value != .string("")
            default: return true
            }
        }.map { "\($0.name)=\($0.value)" }.joined(separator: ";")
        if p.dateBack.effective(filmEdge: p.filmEdge) { stamp += ";date_scatter=2" }
        if p.filmEdge.effective && p.filmEdge.format.gauge == "135" &&
            ["fujifilm_xtra_400", "fujifilm_pro_400h"].contains(p.filmStock) {
            stamp += ";fuji_stripes=1"
        }
        // With a film edge the crop is in the negative (`Session+FilmEdge`),
        // so the print is a different picture for every framing. Off, the
        // stamp is exactly what it always was.
        if p.doubleExposure.active { stamp += ";double=" + CacheKey.encodedConfiguration(p.doubleExposure) }
        if p.filmEdge.effective { return stamp + ";overscan_framing=\(p.filmEdge.framing)" }
        return p.cutsFrame ? stamp + ";date_framing=\(p.dateBack.framing)" : stamp
    }

    /// What the *service* currently holds — not `sidecar.params`, which may
    /// already be a slider ahead of it. The live print on screen was made
    /// from `sent`, so stamping the native render with anything else would
    /// let the two disagree about which film they are showing.
    ///
    /// On a pair whose frames print or grade for themselves the picture is
    /// cut together from more than the film's parameters, and the stamp says
    /// so. Without it a frame's own print could change and the resident
    /// native render — made from the old one, under a stamp that had not
    /// moved — was put straight back over the new picture: the Enlarger did
    /// nothing on a pair until something else moved the stamp.
    var printStamp: String { Session.printStamp(scheduler.sent) + pairStamp }

    private var pairStamp: String {
        guard let p = pair, pairIsLayered else { return "" }
        struct Part: Encodable { let print: HalfFramePair.PrintTrim?; let grade: Adjustments? }
        let parts = HalfFramePair.Side.allCases.map { Part(print: p[$0]?.print, grade: p[$0]?.adjustments) }
            + [Part(print: nil, grade: sidecar.adjustments)]
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return ";pair=" + (String(data: (try? enc.encode(parts)) ?? Data(), encoding: .utf8) ?? "")
    }

    /// The long edge of what is actually on screen, in source pixels. A 20 %
    /// crop of a 45 MP frame has a 1651 px long edge, which the preview
    /// resolution may already cover — a native render would spend 360 MB on
    /// detail the crop threw away.
    private var croppedLongEdge: CGFloat {
        // With a film edge the engine's frame *is* the crop.
        if let size = decoded?.pixelSize, filmEdgeCut != nil {
            let picture = enginePictureSize(size)
            return max(picture.width, picture.height)
        }
        guard let live = renderer.sourceSize, max(live.width, live.height) > 0 else { return sourceLongEdge }
        let out = renderer.geometry.outputSize(for: live)
        return sourceLongEdge * max(out.width, out.height) / max(live.width, live.height)
    }

    /// Whether a frame of this size — after the crop — has anything a native
    /// render would add at this preview resolution. A pure decision, so the
    /// policy is testable without a frame, a session or a GPU.
    nonisolated static func wantsFullRender(frameLongEdge: CGFloat, previewEdge: Int) -> Bool {
        frameLongEdge > CGFloat(previewEdge)
    }

    /// Whether *this* frame has anything a native render would add.
    private var wantsFullRender: Bool {
        sourceLongEdge > 0 && Session.wantsFullRender(frameLongEdge: croppedLongEdge,
                                                      previewEdge: previewLongEdge)
    }

    /// Ask for the frame at its own resolution, once the edit has settled.
    ///
    /// Called when a print lands (`applyRender`) — the moment the canvas holds
    /// the current parameters at the preview resolution. The debounce is what
    /// keeps a dragged slider from starting one per step; the generation is
    /// what keeps a slow render from landing on a frame or a grade the user
    /// has moved on from.
    private func scheduleFullRender(exposure: Bool = false, initial: Bool = false) {
        fullTask?.cancel()
        fullTask = nil
        fullPending = false
        guard latitude.exposureDraft == nil, latitude.pendingExposure == nil,
              wantsFullRender, let url = selection, let sid = serviceSessionID else { return }
        fullGeneration += 1
        let gen = fullGeneration
        exposureFullGeneration = exposure ? gen : nil
        // Give a new selection a chance to supersede the initial preview.
        // Subsequent edits and exposure gestures keep the usual 400 ms.
        let delay = initial && !exposure ? 120 : Session.fullRenderDebounceMs
        fullTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard let self, !Task.isCancelled, gen == self.fullGeneration else { return }
            await self.renderFullRender(for: url, sessionID: sid, generation: gen)
            if self.exposureFullGeneration == gen { self.exposureFullGeneration = nil }
        }
    }

    /// Only the live tier is restored from disk. The native texture stays in
    /// its single undo slot until we leave the frame or invalidate the print.
    private func enqueuePrintWriteback(for url: URL) {
        guard let printWriteback, let live = renderer.store.takePendingPrint(for: url),
              let key = live.cacheKey else { return }
        Task {
            await printWriteback.enqueue(StagedPrint(
                key: key, texture: live.texture, sourceWidth: live.sourceWidth,
                sourceHeight: live.sourceHeight, costMs: live.costMs
            ))
            schedulePrintWriteback()
        }
    }

    /// Drain only when the current frame is settled. New work reschedules
    /// itself; a backlog can never compete with a live edit.
    private func schedulePrintWriteback() {
        printWritebackTask?.cancel()
        guard printWriteback != nil else { return }
        printWritebackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Session.fullRenderDebounceMs))
            guard let self else { return }
            while !Task.isCancelled {
                if !busy && !fullPending && !scheduler.pending {
                    await printWriteback?.drain()
                    if await printWriteback?.isEmpty == true { return }
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func renderFullRender(for url: URL, sessionID sid: String, generation gen: Int) async {
        // The transport is single-flight, so this sits in front of the user's
        // next slider release. The rule is the one the ladder used: never
        // start one while an edit is owed a render — wait for the scheduler to
        // go idle and ask again, rather than dropping it.
        guard !busy, !scheduler.pending, selection == url, serviceSessionID == sid,
              gen == fullGeneration, wantsFullRender else {
            if selection == url, serviceSessionID == sid {
                scheduleFullRender(exposure: exposureFullGeneration == gen)
            }
            return
        }
        fullPending = true
        startClock()
        // Stamped here, before the call, from what the service holds. The
        // guard above has just established that no edit is owed a render, so
        // `sent` is exactly what this reprint will be made from.
        let stamp = printStamp
        let key = residentPrintKey(for: url, params: scheduler.sent, tier: .full)
        let sourceSize = decoded?.pixelSize
        let issuedServiceGeneration = serviceGeneration
        // The peak §11.5 is about — 7.6 GB at 45 MP and the largest single
        // allocation the app ever asks for. The frame is already open, so this
        // is the last cheap moment to say so; the crop only ever makes it
        // smaller, which is why the forecast uses the frame's own pixels.
        if let size = decoded?.pixelSize {
            noteProjection(pixels: developForecastPixels(size), operation: "full")
        }
        canvasLog("full render requested for \(url.lastPathComponent)")
        defer { fullPending = false }
        do {
            let outcome = try await client.render(.reprint,
                RenderRequest(sessionID: sid, tier: "full",
                    includePictureMask: scheduler.sent.filmEdge.effective && pair == nil))
            let r = outcome.response
            // A render already committed to the engine outlives a cancelled
            // `fullTask`, and a reopen (a white-balance change) moves neither
            // the generation nor the selection. What it does move is the
            // session: a render made from any session but the one on screen is
            // a different decode, and storing it under a stamp that still
            // matches would serve the old colour on the next edit.
            guard gen == fullGeneration, selection == url, sid == serviceSessionID,
                  issuedServiceGeneration == serviceGeneration, stamp == printStamp,
                  !scheduler.pending,
                  key == nil || key == requestedPrintKey(for: url, tier: .full),
                  var tex = outcome.texture, let w = r.width, let h = r.height else { return }
            // A pair at its own resolution: the same cut of the same prints.
            if pair != nil {
                if let layered = await pairLayered(base: tex, tier: "full") { tex = layered }
                guard gen == fullGeneration, selection == url, sid == serviceSessionID else { return }
            }
            renderer.store.setFullRender(
                tex, stamp: stamp, costMs: r.elapsedMs + (openClock?.setupMs ?? 0),
                cacheKey: key,
                sourceWidth: sourceSize.map { Int($0.width.rounded()) },
                sourceHeight: sourceSize.map { Int($0.height.rounded()) },
                for: url
            )
            renderer.exposurePreviewMask = outcome.pictureMask
            renderer.setFullRender(tex)
            if tool == .crop { refreshCropGate() }
            // The canvas is the frame at its own resolution now, which is the
            // whole point: nothing on screen is interpolated any more.
            previewSoft = false
            canvasLog("full render \(w)x\(h) landed in \(Int(r.elapsedMs)) ms")
            sampleMemory("full_render")
            if let base = statusBase { status = base }
            schedulePrintWriteback()
        } catch {
            noteFailure(error, operation: "full_render", frame: url.lastPathComponent)
        }
    }

    // MARK: - editing history, clipboard, service

    /// A history snapshot is a complete edit for exactly one photo.
    private func clearFrameHistory() {
        undoStack.removeAll()
        undoPairs.removeAll()
        redoStack.removeAll()
        redoPairs.removeAll()
        redoURL = nil
        lastUndoAt = .distantPast
    }

    /// Snapshot before a mutation, coalesced. A slider drag sets its value
    /// dozens of times and only the state before the drag is worth keeping.
    private func pushUndo() {
        redoStack.removeAll(); redoPairs.removeAll(); redoURL = nil
        let now = Date()
        guard now.timeIntervalSince(lastUndoAt) > 0.5 else { return }
        lastUndoAt = now
        undoStack.append(sidecar)
        undoPairs.append(pair.flatMap { p in selection.map { ($0, p) } })
        if undoStack.count > 60 { undoStack.removeFirst(); undoPairs.removeFirst() }
    }

    var canUndo: Bool { tool != .crop && !undoStack.isEmpty }
    var canRedo: Bool { tool != .crop && !redoStack.isEmpty && redoURL == selection }

    /// Undo is a deterministic re-render from a snapshot: the params are tiny,
    /// the service never needs to know, and grain is baked into its cached
    /// negative so a reprint is stable (HANDOFF §5).
    func undo() {
        guard !batchExporting, tool != .crop, selection != nil, let previous = undoStack.popLast() else { return }
        redoURL = selection
        redoStack.append(sidecar)
        redoPairs.append(pair.flatMap { p in selection.map { ($0, p) } })
        restoreHistory(previous, piece: undoPairs.popLast() ?? nil, action: "Undo")
    }

    func redo() {
        guard !batchExporting, canRedo, let next = redoStack.popLast() else { return }
        undoStack.append(sidecar)
        undoPairs.append(pair.flatMap { p in selection.map { ($0, p) } })
        restoreHistory(next, piece: redoPairs.popLast() ?? nil, action: "Redo")
    }

    private func restoreHistory(_ previous: Sidecar, piece: (url: URL, pair: HalfFramePair)?, action: String) {
        let current = sidecar
        sidecar = previous
        pushLayer2(previous.adjustments)
        renderer.geometry = canvasGeometry
        selectedMaskID = previous.masks.first { $0.id == selectedMaskID }?.id ?? previous.masks.last?.id
        syncMasks()
        // The piece as it was, if this step changed it: its file goes back and
        // the pair is laid out again.
        if let piece, let url = selection, piece.url == url, let now = pair, now != piece.pair {
            try? piece.pair.save(to: url)
            // A crop gesture's picture is of the piece this step takes back.
            pairPlacementTask?.cancel()
            pairDrag = nil
            pair = piece.pair
            pairRightExif = piece.pair.right.flatMap { EXIFReadout.read($0.url) }
            exif = EXIFReadout.read(piece.pair.left?.url ?? url)
            renderer.store.invalidatePrint(for: url)
            refreshPairThumbnail(url)
            wantsDevelop = true
            decodeIsStale = true
            scheduleReopen()
            markStale()
            scheduleSave()
            lastUndoAt = .distantPast
            status = "\(action) — \(undoStack.count) step\(undoStack.count == 1 ? "" : "s") left."
            return
        }
        if pair == nil, current.params == previous.params, current.geometry == previous.geometry,
           current.decode == previous.decode, current.masks == previous.masks, current.noFilm == previous.noFilm {
            scheduleSave()
            lastUndoAt = .distantPast
            status = action
            return
        }
        if current.renderDecode != previous.renderDecode || current.requiresInputReopen(for: previous.params, pair: pair != nil) {
            previewSoft = true
            scheduleReopen()
        } else {
            requestPrint()
        }
        markStale()
        scheduleSave()
        lastUndoAt = .distantPast
        status = "\(action) — \(undoStack.count) step\(undoStack.count == 1 ? "" : "s") left."
    }

    var canCopySettings: Bool { selection != nil && !clipboardGroups.isEmpty }
    var canPasteSettings: Bool { clipboard != nil && selection != nil && !batchExporting }

    var syncTargets: [URL] { selectedFrames.filter { $0 != selection } }
    var showsSelectionSync: Bool {
        inspectorTab != .presets && picked.count > 1 && selection.map(picked.contains) == true
    }

    var canSyncSettings: Bool {
        !batchExporting && selection.map(picked.contains) == true && !syncItems.isEmpty && !syncTargets.isEmpty
    }

    /// Sync takes a fresh snapshot, never the older clipboard. The source is
    /// left alone (in particular its fitted Scene Placement and undo history).
    /// Offline targets use the same sidecar/cache path as a settings paste.
    struct SyncFailure {
        let source: URL
        let project: UUID?
        let snapshot: DevelopPreset
        let errors: [URL: String]
    }

    var syncFailure: SyncFailure?

    func syncSettings() {
        guard canSyncSettings, let source = selection else { return }
        let snapshot = DevelopPreset(name: source.lastPathComponent, source: sidecar, items: syncItems)
        sync(snapshot, from: source, to: syncTargets)
    }

    func retryFailedSync() {
        guard let failure = syncFailure, !batchExporting else { return }
        guard failure.project == projects?.active?.id, failure.source == selection else {
            syncFailure = nil
            return
        }
        let targets = frames.map(\.id).filter { failure.errors[$0] != nil && $0 != selection }
        sync(failure.snapshot, from: failure.source, to: targets)
    }

    private func sync(_ snapshot: DevelopPreset, from source: URL, to targets: [URL]) {
        var written = 0
        var errors = [URL: String]()
        let clip = snapshot.clip
        for url in targets {
            switch pasteOffline(clip, to: url, preset: snapshot) {
            case .written: written += 1
            case .failed: errors[url] = lastError ?? L("Could not save edits.", zh: "无法保存编辑记录。")
            case .unchanged: break
            }
        }
        syncFailure = errors.isEmpty ? nil : SyncFailure(source: source, project: projects?.active?.id,
                                                        snapshot: snapshot, errors: errors)
        status = !errors.isEmpty ? String(format: L(.clipSyncResult), written, errors.count)
            : written > 0 ? String(format: L(.clipSyncDone), written)
            : L(.clipSyncNothing)
    }

    /// Where a paste goes: every picked frame, which always includes the one
    /// on the canvas (`togglePick`), or that frame alone.
    var pasteTargets: [URL] {
        let picked = selectedFrames
        if !picked.isEmpty { return picked }
        return selection.map { [$0] } ?? []
    }

    func reloadDevelopPresets() {
        developPresets = clipboardDefaults.dictionaryRepresentation().compactMap { key, value in
            guard key.hasPrefix(Self.presetPrefix), let data = value as? Data,
                  let preset = try? JSONDecoder().decode(DevelopPreset.self, from: data),
                  key == Self.presetPrefix + preset.id.uuidString else { return nil }
            return preset
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func saveDevelopPreset(named raw: String) throws {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard selection != nil, !batchExporting, !name.isEmpty else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        reloadDevelopPresets()
        guard !developPresets.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw NSError(domain: "FrameMatter.Presets", code: 1, userInfo: [
                NSLocalizedDescriptionKey: L("A preset already has that name.", zh: "已有同名预设，请换一个名称。")
            ])
        }
        let preset = DevelopPreset(name: name, source: sidecar, items: WorkflowPreferences.shared.value.presetItems)
        let data = try JSONEncoder().encode(preset)
        clipboardDefaults.set(data, forKey: Self.presetPrefix + preset.id.uuidString)
        reloadDevelopPresets()
    }

    func importDevelopPresets(_ data: Data) throws -> Int {
        let decoder = JSONDecoder()
        let items = try (try? decoder.decode([DevelopPreset].self, from: data))
            ?? [decoder.decode(DevelopPreset.self, from: data)]
        guard !items.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        reloadDevelopPresets()
        var ids = Set(developPresets.map(\.id))
        var names = Dictionary(grouping: developPresets, by: { $0.category ?? "" })
            .mapValues { $0.map(\.name) }
        // Resolve conflicts against the library AND earlier rows before writing any row.
        let pending = try items.map { item -> (String, Data) in
            var preset = item
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            while ids.contains(preset.id) || clipboardDefaults.object(forKey: Self.presetPrefix + preset.id.uuidString) != nil {
                preset.id = UUID()
            }
            ids.insert(preset.id)
            let category = item.category ?? ""
            preset.name = name
            var suffix = 1
            while names[category]?.contains(where: { $0.localizedCaseInsensitiveCompare(preset.name) == .orderedSame }) == true {
                suffix += 1
                preset.name = name + " \(suffix)"
            }
            names[category, default: []].append(preset.name)
            return (Self.presetPrefix + preset.id.uuidString, try JSONEncoder().encode(preset))
        }
        for (key, value) in pending { clipboardDefaults.set(value, forKey: key) }
        reloadDevelopPresets()
        return pending.count
    }

    func storeDevelopPreset(_ preset: DevelopPreset) throws {
        let name = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CocoaError(.validationMissingMandatoryProperty) }
        reloadDevelopPresets()
        guard !developPresets.contains(where: { $0.id != preset.id && ($0.category ?? "") == (preset.category ?? "") && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw NSError(domain: "FrameMatter.Presets", code: 1, userInfo: [NSLocalizedDescriptionKey: L("A preset already has that name.", zh: "此分类已有同名预设。")])
        }
        var saved = preset
        saved.name = name
        let data = try JSONEncoder().encode(saved)
        clipboardDefaults.set(data, forKey: Self.presetPrefix + saved.id.uuidString)
        reloadDevelopPresets()
    }

    func applyDevelopPreset(_ preset: DevelopPreset, toSelected: Bool = false) {
        guard let current = selection, !batchExporting else { return }
        let targets = toSelected ? pasteTargets : [current]
        var failures = 0
        for url in targets where url != current {
            if pasteOffline(preset.clip, to: url, preset: preset) == .failed { failures += 1 }
        }
        if targets.contains(current) { pasteLive(preset.clip, preset: preset) }
        activeDevelopPresetID = preset.id
        status = L("Applied preset", zh: "已应用预设") + " · " + preset.name + " · \(targets.count - failures)/\(targets.count)"
        if failures > 0 { status += L(" · Some photos failed to save", zh: " · 部分照片保存失败") }
    }

    func removeDevelopPreset(_ preset: DevelopPreset) {
        clipboardDefaults.removeObject(forKey: Self.presetPrefix + preset.id.uuidString)
        reloadDevelopPresets()
    }

    /// Take the ticked groups from the frame on the canvas (RFC-027 §3).
    func copySettings() {
        guard let url = selection, !clipboardGroups.isEmpty else { return }
        clipboard = SettingsClip(groups: clipboardGroups, settings: sidecar,
                                 sourceName: url.lastPathComponent)
        status = L("Copied", zh: "已复制") + " · " + url.lastPathComponent + " · " +
            ClipboardGroup.offered.filter { clipboardGroups.contains($0) }.map(\.title).joined(separator: " / ")
    }

    /// Write what the clipboard holds onto every paste target (RFC-027 §4).
    /// The frame on the canvas takes it live and undoably; the others take it
    /// on disk and develop with it when they are opened.
    func pasteSettings() {
        guard let clip = clipboard, let open = selection, !batchExporting else { return }
        let targets = pasteTargets
        var written = 0, failed = 0
        for url in targets where url != open {
            switch pasteOffline(clip, to: url) {
            case .written: written += 1
            case .failed: failed += 1
            case .unchanged: break
            }
        }
        if targets.contains(open), pasteLive(clip) { written += 1 }
        status = failed > 0 ? String(format: L(.clipSyncResult), written, failed)
            : written > 0 ? String(format: L(.clipSyncDone), written) : L(.clipSyncNothing)
    }

    /// The paste on the frame on the canvas: one undo step, then each side
    /// effect the individual setters would have had.
    @discardableResult
    private func pasteLive(_ clip: SettingsClip, preset: DevelopPreset? = nil) -> Bool {
        let prior = sidecar
        let next = preset?.applied(to: prior, perspectiveAllowed: canCorrectPerspective, rawAllowed: canApplyRAW) ?? clip.applied(to: prior, perspectiveAllowed: canCorrectPerspective, rawAllowed: canApplyRAW)
        // Identical settings can still mean "develop" on a fresh decode.
        // Record pending film work on disk too, in case the next click moves away.
        let needsFirstPrint = clip.groups.contains(.filmAndPaper) && prior.state == .unprocessed
        guard next != prior || needsFirstPrint else { return false }
        if next != prior { pushUndo() }
        let decodeChanged = next.renderDecode != prior.renderDecode || prior.requiresInputReopen(for: next.params, pair: pair != nil)
        filmEdgeWillChange(from: prior.params, to: next.params)
        let framed = sidecar
        sidecar = next
        if needsFirstPrint { sidecar.state = .stale }
        if preset?.transfersEdge == true { sidecar.geometry = framed.geometry; sidecar.heldCrop = framed.heldCrop }
        pushLayer2(next.adjustments)
        if clip.groups.contains(.filmEffects) { recomputeFilmFormat(beforeOpen: true) }
        // The clip carries a Tone, so the label follows the paste the same way
        // it follows the pill.
        if clip.groups.contains(.exposure) { retargetSolvedEV() }
        if clip.groups.contains(.masks) {
            selectedMaskID = sidecar.masks.first?.id
            syncMasks()
        }
        let onlyGrade = pair == nil && next.params == prior.params && next.geometry == prior.geometry
            && next.decode == prior.decode && next.masks == prior.masks && next.noFilm == prior.noFilm
        if decodeChanged {
            // The load following a re-decode must open the engine with the NEW pixels.
            wantsDevelop = true
            previewSoft = true
            scheduleReopen()
        } else if !onlyGrade || needsFirstPrint {
            requestPrint()
        }
        if !onlyGrade { markStale() }
        scheduleSave()
        // A developed frame can fit at once; one that is not yet will when its
        // first render lands (`applyRender`).
        resolvePendingPlacement()
        return true
    }

    /// The Fit that completes a pasted Scene Placement (`resolvePendingPlacement`).
    ///
    /// Written straight to the sidecar with **no undo step**: it is the second
    /// half of the paste, not an edit of its own. The undo snapshot the paste
    /// pushed has the flag clear, so ⌘Z goes back past both halves at once and
    /// can never land on a state that fits again.
    func finishPastedPlacement(_ placement: SceneLatitudeSettings) {
        sidecar.params.sceneLatitude = placement
        sidecar.placementNeedsFit = false
        requestPrint()
        markStale()
        scheduleSave()
    }

    /// The paste on a frame that is not on the canvas: written to its sidecar
    /// now, rendered when it is next opened. Its resident print is the old
    /// look and `select` would show it first, so it goes (PRD R2).
    private enum SettingsWriteResult { case unchanged, written, failed }

    private func pasteOffline(_ clip: SettingsClip, to url: URL, preset: DevelopPreset? = nil) -> SettingsWriteResult {
        let current: Sidecar
        do {
            current = try (projects == nil ? loadEdit(for: url) : checkedProjectEdit(for: url)) ?? .newPhoto
        } catch {
            noteFailure(error, operation: "paste", frame: url.lastPathComponent)
            return .failed
        }
        var next = preset?.applied(to: current, perspectiveAllowed: !HalfFramePair.isPair(url), rawAllowed: ImageDecoder.rawExtensions.contains(url.pathExtension.lowercased())) ?? clip.applied(to: current, perspectiveAllowed: !HalfFramePair.isPair(url), rawAllowed: ImageDecoder.rawExtensions.contains(url.pathExtension.lowercased()))
        guard next != current || (clip.groups.contains(.filmAndPaper) && current.state == .unprocessed)
        else { return .unchanged }
        next.state = .stale
        do {
            try saveEdit(next, for: url)
        } catch {
            noteFailure(error, operation: "paste", frame: url.lastPathComponent)
            return .failed
        }
        renderer.store.setPrint(nil, for: url)
        frameStates[url] = .stale
        return .written
    }

    // MARK: - solve, and looking at the original

    /// Solve needs the engine, a frame, and nothing already in flight. It does
    /// **not** need the frame to be in the engine yet: on a frame that is
    /// still only decoded, pressing it *is* the develop, and the solve lands
    /// on top of the session that develop made.
    var canSolve: Bool {
        serviceReady && serviceBlocked == nil && selection != nil && !solveRequested && (!busy || decodeIsStale)
    }

    /// Ask the engine to solve this frame: auto-exposure **and** the enlarger
    /// filter pack for the paper that is selected.
    ///
    /// The develop already ran `solve(target: "exposure")`, which measures and
    /// reports the baseline the Exp. Comp. slider is an offset from. This is
    /// `target: "both"` — the same measurement plus the filter pack — and it is
    /// a button rather than something that happens on open because it is the
    /// user saying "print this frame".
    ///
    /// The Y/M filter shifts are offsets from the solved neutrals, so they go
    /// back to zero here — leaving a shift on top of a freshly solved pack
    /// means "solve" would visibly not solve.
    func solveNow() {
        guard serviceReady, selection != nil else {
            status = "The render service is not running."; return
        }
        // A pending decode supersedes the old render. Join the latest decode
        // instead of dropping a Solve pressed during that render.
        guard canSolve, let frame = selection else { return }
        let projectID = projects?.active?.id
        wantsDevelop = true
        solveRequested = true
        startClock()
        status = "Solving…"
        Task {
            defer { solveRequested = false; solving = false }
            guard frame == selection, projectID == projects?.active?.id else { return }
            do {
                // On a frame that is still only decoded, Solve is also the
                // develop — and the session it returns is the one to solve.
                guard let sid = await ensureDeveloped(), serviceSessionID == sid,
                      frame == selection, projectID == projects?.active?.id else { return }
                solving = true
                try await solveFilterPack(sessionID: sid)
                guard serviceSessionID == sid else { return }
                let key = selection.flatMap { residentPrintKey(for: $0, params: scheduler.sent, tier: .live) }
                let rr = try await client.render(.reprint, RenderRequest(sessionID: sid,
                    includePictureMask: scheduler.sent.filmEdge.effective && pair == nil))
                guard serviceSessionID == sid else { return }
                applyRender(rr, generation: serviceGeneration, cacheKey: key)
                status = "Solved  ·  reprint \(Int(rr.response.elapsedMs)) ms"
                scheduleSave()
            } catch {
                noteFailure(error, operation: "solve", frame: selection?.lastPathComponent)
                status = "\(error)"
            }
        }
    }

    /// `solve(target: "both")`: the auto-exposure the develop already reported
    /// plus the enlarger filter pack for the paper on the session.
    ///
    /// Zeroing the Y/M shifts is part of it — they are offsets from the solved
    /// neutrals, and a shift left on top of a freshly solved pack means Solve
    /// visibly did not solve. The scheduler's `sent` no longer describes the
    /// session once the pack has been re-solved, so its generation is reopened
    /// rather than trusted.
    private func solveFilterPack(sessionID sid: String) async throws {
        let target = params.simulateCapture ? "both" : "filter_pack"
        _ = try await client.call(.solve, SolveRequest(sessionID: sid, target: target),
                                  as: SolveResponse.self)
        guard serviceSessionID == sid else { return }
        var p = params
        p.yFilterShift = 0
        p.mFilterShift = 0
        params = p
        scheduler.invalidate()
        serviceGeneration = scheduler.reset(sessionID: sid, params: p)
    }

    /// The Python process can die; `ServiceClient.start()` is idempotent, so a
    /// restart is a stop and a reload from the sidecar (HANDOFF §5).
    func restartService() {
        resetLatitudeExposurePreview()
        loadTask?.cancel()
        // A develop in flight belongs to the engine that is being stopped.
        developTask?.cancel(); developTask = nil
        Task {
            await client.stop()
            serviceReady = false
            releaseEngineAccounting()
        serviceSessionID = nil
        engineFraming = nil
        enginePrintInput = nil
        engineHasFaceEvidence = false
            scheduler.invalidate()
            renderer.dropFullRender()
            renderer.store.dropFullRender()
            cancelNativeOriginal()
            decodedGeneration = 0
            guard let url = selection else { status = "Render service stopped."; return }
            status = "Restarting the render service…"
            let gen = pipeline.supersede()
            loadTask = Task { await load(url, generation: gen) }
        }
    }

    // MARK: - diagnostics (RFC-016)

    /// The one place a failure becomes three things: a sentence for the user,
    /// an `error` record with the engine's own words beside it (§3), and — for
    /// the classes that are refusals rather than breakage — a badge in the
    /// window (§11.5: "a refusal is a visible event, not just a log line").
    ///
    /// The classification comes from `EngineMessage`, so the sentence the user
    /// reads and the `kind` in the record cannot disagree.
    func noteFailure(_ error: Error, operation: String, frame: String? = nil, pixels: Int? = nil) {
        let raw = EngineMessage.technical(error)
        let kind = EngineMessage.kind(error)
        let message = EngineMessage.userFacing(error)
        var fields: [LogField] = [
            .init("op", operation), .init("kind", kind.rawValue),
            .init("raw", raw), .init("user", message),
        ]
        if let frame { fields.append(.init("frame", frame)) }
        if let pixels { fields.append(.init("px", pixels)) }
        log.error(.error, "\(operation) failed", fields)
        canvasLog("\(operation) failed: \(raw)")
        diagnostics.noteError(message)
        lastError = message
        status = message
        if kind.isRefusal, let badge = kind.badge {
            refusal = Refusal(badge: badge, message: message, kind: kind)
        }
    }

    /// A `memory` boundary sample (§3): after the decode, after `engine.open`,
    /// after the first print, **after a full render**, after an export, on a
    /// frame switch.
    ///
    /// The full-tier one was missing until 2026-09-20, and its absence was the
    /// reason a user could not check RFC-020's own numbers on their own
    /// machine. Every boundary here was a moment somebody had asked about
    /// except the one the memory work is *about*: the full render is where the
    /// engine holds nine planes at once, it is the 15.6 GB in RFC-020 §1.1,
    /// and nothing sampled it. `peakBytes` is a running maximum, so what the
    /// Settings page called "Session peak" was the highest of the *other*
    /// boundaries — a number that could only under-report, and did, unless the
    /// Settings page happened to be open with its own 2 s timer running.
    ///
    /// Taken after the texture has landed rather than during the render: the
    /// pool is not returned at `end_frame` (RFC-020 §3.1), so the high-water
    /// is still charged to the process here. That is the same place §1.1's
    /// table takes its "render full" row, which is what makes the app's
    /// number and the RFC's comparable at all.
    ///
    /// Through the session's own `Diagnostics`, so the record and the Settings
    /// page's readout are the same sample — one sampler, one number (§8.5).
    func sampleMemory(_ reason: String) {
        diagnostics.sampler.sample(reason, frame: selection?.lastPathComponent)
    }

    private func releaseEngineAccounting() {
        if let handle = engineArenaHandle { diagnostics.arena.release(handle); engineArenaHandle = nil }
    }

    /// Forecast what this frame will cost before the engine takes it on, and
    /// record the answer either way (§11.5).
    ///
    /// The message is not a refusal: nothing here blocks. What it buys is that
    /// the app cannot sail into a swap storm *silently* — the user is told, the
    /// log says so, and `overrideMemoryWarning` is the door out.
    @discardableResult
    private func noteProjection(pixels: Int, operation: String) -> Diagnostics.MemoryProjection {
        let projection = diagnostics.noteProjection(pixels: pixels, operation: operation,
                                                    frame: selection?.lastPathComponent)
        if let message = projection.message { memoryWarning = message }
        return projection
    }

    /// §3 `open`: one record per frame open, the `LoadClock` stages as fields
    /// rather than the prose line the stderr summary is, plus the frame's own
    /// pixels and whether this was a develop or a decode and nothing more.
    private func noteOpen(_ clock: LoadClock, url: URL, mode: String, pixels: CGSize?) {
        var fields = clock.stages
        fields.append(.init("mode", mode))
        fields.append(.init("frame", url.lastPathComponent))
        fields.append(.init("total_ms", clock.totalMs()))
        if let pixels, pixels.width > 0, pixels.height > 0 {
            fields.append(.init("w", Int(pixels.width)))
            fields.append(.init("h", Int(pixels.height)))
            fields.append(.init("px", Int(pixels.width * pixels.height)))
        }
        if let core = renderCore { fields.append(.init("core", core)) }
        log.info(.open, mode, fields)
    }

    /// Elapsed time for the current piece of work. The service cannot report
    /// real progress: `reprint` does not return until the render is finished,
    /// and the transport is single-flight, so `progress` can never be polled
    /// while a render is in flight. Elapsed time is the honest substitute.
    private func startClock() {
        guard workClock == nil else { return }
        workStarted = Date()
        workSeconds = 0
        workClock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self else { return }
                if let start = self.workStarted { self.workSeconds = Date().timeIntervalSince(start) }
                if !self.working { break }
            }
            self?.workClock = nil
            self?.workStarted = nil
            self?.workSeconds = 0
        }
    }

    // MARK: - reset helpers

    func resetParams() {
        var defaults = FilmParams.newPhoto
        defaults.blueOverride = params.blueOverride
        defaults.cropScaleOverride = params.cropScaleOverride
        params = defaults
    }
    func resetAdjustments() { adjustments = Adjustments(enabled: adjustments.enabled) }
}

/// Metal textures are thread-safe to hand across; the protocol just is not
/// marked Sendable. The box states the intent in one place.
struct TextureBox: @unchecked Sendable { let texture: MTLTexture?; init(_ t: MTLTexture?) { texture = t } }

/// A disk-cache hit is a display picture, not a decode. Carrying the source
/// dimensions separately keeps the viewport honest without pretending the
/// linear `DecodedImage` exists.
struct DisplayPicture: @unchecked Sendable {
    let texture: MTLTexture
    let sourceSize: CGSize
    let costMs: Double
    var exif: EXIFReadout?
}

/// Why a disk-cache lookup did not produce a picture.
///
/// The lookup used to be one `guard … else { return nil }` chain, which made
/// every step below indistinguishable from "nothing was stored". That is the
/// wrong shape for a cache: a cold cache and a *broken* one then look
/// identical from the outside, and the only visible symptom of either is that
/// the open quietly costs a full decode. RFC-019's display cache is worth
/// ~0.5 s and a decode's worth of memory per open, so a cache that has
/// stopped working has to be able to say so.
///
/// `noEntry` is the ordinary cold miss and is not interesting. The other four
/// all mean something was stored and could not be used, which is a defect
/// somewhere — a stale format, a key that moved, or a device that would not
/// give us a texture.
enum CacheMissReason: String, Sendable {
    /// No disk cache is attached to this session at all.
    case noStore
    /// Warm-up has not published an engine version, so any key built here
    /// would carry the literal `"unknown"` — a namespace nothing is stored
    /// under and nothing useful would ever be stored under. Reachable only
    /// when warm-up *failed*, since `load` now gates on it; the engine is
    /// blocked in that case and the frame is not going to render anyway.
    case engineUnknown
    /// The store threw. A miss that is really an error, and the `try?` that
    /// used to swallow it is the reason this enum exists.
    case lookupFailed
    /// Nothing under this key. The ordinary cold miss.
    case noEntry
    /// An entry under this key, but for a different kind of payload.
    case wrongKind
    /// An entry in a format this build cannot upload.
    case wrongFormat
    /// The bytes were there and the texture was not: `makeTexture` returned
    /// nil, which at this size means the device refused the allocation.
    case uploadFailed
}

/// Shares `SPEKTRAFILM_CANVAS_LOG=1` with `Renderer`: the canvas being blank
/// is a whole-pipeline symptom, so both ends of it log under one switch.
///
/// Since RFC-016 §9 step 2 the call sites are unchanged and every line is also
/// a `debug` record in the `canvas` category (§3): at Normal it reaches the
/// ring and not the file, so a canvas trace is available in a diagnostic
/// bundle without having had the switch on — which is the whole reason the
/// ring exists. The stderr behaviour is untouched, verbatim, including the
/// `session: ` prefix and `Renderer.logDraws`' gate: `AGENTS.md` documents
/// that line and people grep for it.
@MainActor
func canvasLog(_ message: @autoclosure () -> String) {
    if Renderer.logDraws {
        let text = message()
        Log.shared.debug(.canvas, text)
        FileHandle.standardError.write(Data("session: \(text)\n".utf8))
    } else {
        // Not evaluated unless a sink takes it (§5.3): a draw happens sixty
        // times a second and its message is a `String(format:)`.
        Log.shared.debug(.canvas, message())
    }
}

extension Notification.Name { static let thumbnailUpdated = Notification.Name("FrameMatter.thumbnailUpdated") }

extension EngineClient {
    func set(onTermination: @escaping @Sendable (String) -> Void) { self.onTermination = onTermination }
}

/// ISO / shutter / aperture for the histogram caption, via ImageIO.
struct EXIFReadout: Sendable {
    var iso: String?, shutter: String?, aperture: String?
    /// What the date back and the film edge may print (`ShootingData`).
    var shooting = ShootingData()
    static func read(_ url: URL) -> EXIFReadout? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return nil }
        var r = EXIFReadout()
        r.shooting = ShootingData(exif: exif)
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { r.iso = "ISO \(iso)" }
        if let t = exif[kCGImagePropertyExifExposureTime] as? Double {
            r.shutter = t >= 1 ? String(format: "%.0f s", t) : "1/\(Int((1 / t).rounded())) s"
        }
        if let f = exif[kCGImagePropertyExifFNumber] as? Double { r.aperture = String(format: "f/%g", f) }
        return r
    }
}

extension Session {
    /// The service session id an export needs, developing the frame first if
    /// it is still only decoded. An export is a request for the picture, so it
    /// is also a request for the develop.
    func currentServiceSession() async -> String? { await ensureDeveloped() }
}

// MARK: - the half-frame pair
//
// A pair is a filmstrip item whose file is a `HalfFramePair` and whose decode
// is both pictures on one piece of film (`PairComposer`). The session opens
// it as it opens a frame; what is here is the part a frame does not have:
// which frame is in which hole, where each picture sits, and how each hole is
// exposed.

/// The pair's layers (the design's Film / Left hole / Right hole): which one
/// the Half-Frame Pair section is showing the controls of.
enum PairLayer: String, CaseIterable, Sendable {
    case film, left, right
    var side: HalfFramePair.Side? { self == .left ? .left : self == .right ? .right : nil }
}

extension Session {
    /// Frames, with each folder's pairs put after their left frame (answer
    /// B8); a pair with no left frame goes at the end.
    nonisolated static func withPairs(_ files: [Frame]) -> [Frame] {
        var out = files
        var seen = Set<String>()
        for folder in files.map({ $0.id.deletingLastPathComponent() }) where seen.insert(folder.path).inserted {
            for (url, pair) in HalfFramePair.pairs(in: folder) {
                let after = pair.left.flatMap { hole in out.firstIndex { $0.id.standardizedFileURL.path == hole.path } }
                out.insert(Frame(id: url), at: after.map { $0 + 1 } ?? out.count)
            }
        }
        return out
    }

    /// Take up the pair at `url`, or put the last one down. Called by
    /// `select` once the pair's own sidecar is loaded.
    func adoptPair(for url: URL) {
        pairExposureTask?.cancel()
        guard var p = HalfFramePair.load(url) else {
            pair = nil
            pairRightExif = nil
            pairPlacing = false
            pairDrag = nil
            pairGates = []
            return
        }
        // The shot stays the frame's: its white balance and lens correction
        // are read from its own sidecar every time the pair is opened.
        var changed = false
        for side in HalfFramePair.Side.allCases {
            guard var hole = p[side] else { continue }
            let own = loadEdit(for: hole.url)
            let decode = own?.decode ?? hole.decode, geometry = own?.geometry ?? hole.geometry
            if decode != hole.decode || geometry != hole.geometry {
                hole.decode = decode; hole.geometry = geometry
                p[side] = hole; changed = true
            }
        }
        let strip = sidecar.params.filmEdge.active
        if p.onStrip != strip { p.onStrip = strip; changed = true }
        if changed {
            try? p.save(to: url)
            renderer.store.invalidatePrint(for: url)
            wantsDevelop = true
        }
        pair = p
        pairLayer = .film
        pairPlacing = false
        pairDrag = nil
        pairGates = []
        pairPicker = nil
        pairRightExif = p.right.flatMap { EXIFReadout.read($0.url) }
        // One strip, one meter reading per hole (`pairExposure`): the engine's
        // own meter would read both pictures and the gap as one scene.
        sidecar.params.autoExposure = false
        sidecar.geometry = .default
        sidecar.heldCrop = nil
        // Film Format describes one frame of the pair. A pair made before it
        // did was left with the stock 135 (a 36 x 24 frame), which read as a
        // half frame a third larger than it is: 24 x 18, as a new pair has.
        let stock = FilmParams.default
        if sidecar.params.filmFrame == stock.filmFrame, sidecar.params.filmSide == stock.filmSide,
           sidecar.params.sideLengthMM == stock.sideLengthMM {
            sidecar.params.filmFrame = FilmFrame.custom.id
            sidecar.params.filmSide = FilmSide.long.rawValue
            sidecar.params.sideLengthMM = 24
            scheduleSave()
        }
    }

    var canMakePair: Bool { !batchExporting && frames.contains { !HalfFramePair.isPair($0.id) } }

    /// New Half-Frame Pair (⌘J): the picked frames fill the holes in the
    /// filmstrip's order — two fill both, one fills Left, none leaves both
    /// empty. The pair's look starts as its first frame's.
    func newPair() {
        guard canMakePair else { return }
        let picks = Array(selectedFrames.filter { !HalfFramePair.isPair($0) }.prefix(2))
        let own = picks.first.flatMap { $0 == selection ? sidecar : loadEdit(for: $0) }
        // A landscape first frame is the camera turned: the holes are stacked.
        let size = picks.first.flatMap(Self.pixelSize(of:)) ?? .zero
        makePair(first: picks.first, second: picks.count > 1 ? picks[1] : nil, look: own,
                 turned: size.width > size.height)
    }

    nonisolated static func hole(for frame: URL) -> HalfFramePair.Hole {
        hole(for: frame, own: Sidecar.load(for: frame))
    }

    private func projectHole(for frame: URL) -> HalfFramePair.Hole {
        Self.hole(for: frame, own: loadEdit(for: frame))
    }

    nonisolated private static func hole(for frame: URL, own: Sidecar?) -> HalfFramePair.Hole {
        var hole = HalfFramePair.Hole(url: frame)
        hole.decode = own?.decode ?? Sidecar.newPhoto.decode
        hole.geometry = own?.geometry ?? .default
        return hole
    }

    /// Delete a pair: its file and its own settings. The frames it showed
    /// are untouched — a pair references frames, it does not own them.
    func deletePair(_ url: URL) {
        guard HalfFramePair.isPair(url), !batchExporting, projects == nil || frames.contains(where: { $0.id == url }) else { return }
        remove(url)
        if pair != nil, selection == nil { pair = nil }
        try? FileManager.default.removeItem(at: url)
        removeEdit(for: url)
    }

    /// The filmstrip's picture of the pair, from its frames' own previews,
    /// until a render replaces it.
    func refreshPairThumbnail(_ url: URL) {
        Task.detached(priority: .utility) {
            guard let image = PairComposer.thumbnail(url, maxPixel: 320) else { return }
            ThumbnailCache.shared.store(image, for: url)
            await MainActor.run { NotificationCenter.default.post(name: .thumbnailUpdated, object: url) }
        }
    }

    /// The frames a hole can take: the open folder's, never a pair.
    var pairCandidates: [Frame] { frames.filter { !HalfFramePair.isPair($0.id) } }

    /// One write path for the piece: save the file, drop what was rendered
    /// from the old one, and decode again (`redecode`) or only expose again.
    func updatePair(redecode: Bool = true, rerender: Bool = true, step: Bool = false,
                    _ change: (inout HalfFramePair) -> Void) {
        guard var p = pair, let url = selection, !batchExporting else { return }
        change(&p)
        guard p != pair else { return }
        // A slider drag is one undo step (`pushUndo` coalesces); adding,
        // removing or swapping a frame is a step of its own however fast it
        // follows the last.
        if step { lastUndoAt = .distantPast }
        pushUndo()
        do { try p.save(to: url) } catch {
            noteFailure(error, operation: "pair", frame: url.lastPathComponent)
            return
        }
        let exposureChanged = p.left?.exposureEV != pair?.left?.exposureEV ||
            p.right?.exposureEV != pair?.right?.exposureEV
        pair = p
        pairRightExif = p.right.flatMap { EXIFReadout.read($0.url) }
        exif = EXIFReadout.read(p.left?.url ?? url)
        refreshPairThumbnail(url)
        renderer.store.invalidatePrint(for: url)
        // A frame's own print or grade: the negative stands, and the caller
        // composes the picture again.
        guard rerender else { scheduleSave(); return }
        wantsDevelop = true
        sidecar.state = .stale
        frameStates[url] = .stale
        scheduleSave()
        if redecode {
            // Nothing may develop the old piece meanwhile: its shape may be
            // one the engine refuses now.
            decodeIsStale = true
            schedulePairReopen()
        } else {
            pairExposureTask?.cancel()
            exposureReopenID = exposureChanged ? UUID() : nil
            pairExposureTask = Task {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, selection == url else { return }
                releaseEngineFrame()
                requestPrint()
            }
        }
    }

    func setHole(_ side: HalfFramePair.Side, to frame: URL?) {
        updatePair(step: true) { $0[side] = frame.map(projectHole(for:)) }
        resetPlacement(of: side)
        if frame != nil { pairLayer = side == .left ? .left : .right }
    }

    func swapHoles() {
        updatePair(step: true) { let l = $0.left; $0.left = $0.right; $0.right = l }
        // Each placement goes with its frame.
        sidecar.params.placementIsRight.toggle()
        pairLayerChanged()
    }

    func setPlacement(_ side: HalfFramePair.Side, _ change: (inout HalfFramePair.Placement) -> Void) {
        updatePair { p in
            guard var hole = p[side] else { return }
            change(&hole.placement)
            hole.placement.scale = hole.placement.scale.clamped(to: HalfFramePair.Placement.scaleRange)
            hole.placement.x = hole.placement.x.clamped(to: -1...1)
            hole.placement.y = hole.placement.y.clamped(to: -1...1)
            p[side] = hole
        }
    }

    func setHoleExposure(_ side: HalfFramePair.Side, _ ev: Double) {
        let was = pair?[side]?.exposureEV ?? 0
        let now = ev.clamped(to: -5...5)
        // + Film: the film's print brightness moves by the same stops, so the
        // rebate follows the frame (answer B3). It is set first, without a
        // render of its own: the develop this exposure asks for carries it.
        if pair?[side]?.exposureScope == .film, now != was {
            let film = HalfFramePair.PrintTrim(sidecar.params)
            for s in HalfFramePair.Side.allCases where pair?[s] != nil && pair?[s]?.print == nil {
                updatePair(redecode: false, rerender: false) { $0[s]?.print = film }
            }
            sidecar.params.printBrightnessStops = (sidecar.params.printBrightnessStops + (now - was)).clamped(to: -3...3)
        }
        updatePair(redecode: false) { $0[side]?.exposureEV = now }
    }

    func setPairSpacing(_ mm: Double) {
        updatePair { $0.spacingMM = mm.clamped(to: HalfFramePair.spacingRange) }
    }

    /// Film Edge went on or off on a pair: on a strip the camera decides the
    /// gap, so the piece is laid out again when that changes it.
    func pairFilmEdgeChanged(to on: Bool) {
        guard var p = pair, p.onStrip != on, let url = selection else { return }
        let before = p.effectiveSpacingMM
        p.onStrip = on
        if p.effectiveSpacingMM != before {
            updatePair { $0.onStrip = on }
        } else {
            // The same piece: only the note of it changes. The `params` setter
            // that called this asks for the develop itself; asking again here
            // ran two at once.
            try? p.save(to: url)
            pair = p
        }
    }

    /// The piece's layout for a decode of it.
    func pairLayout(for decodedSize: CGSize) -> HalfFramePair.Layout? {
        guard let p = pair else { return nil }
        return HalfFramePair.layout(holeHeight: Int(p.turned ? decodedSize.width : decodedSize.height),
                                    spacingMM: p.effectiveSpacingMM, turned: p.turned)
    }

    /// Each hole's exposure on the strip, in stops: what the engine's meter
    /// chooses for that picture alone, plus the hole's own setting. A hole is
    /// metered once (for its frame, decode and intent) and the reading is
    /// kept in the pair's file.
    func pairExposure(_ d: DecodedImage, for url: URL) async throws -> [HalfFramePair.Side: Double]? {
        guard params.simulateCapture, var p = pair, let layout = pairLayout(for: d.pixelSize) else { return nil }
        let pairMethod = sidecar.params.autoExposureMethod
        var stops: [HalfFramePair.Side: Double] = [:]
        var metered = false
        for side in HalfFramePair.Side.allCases {
            guard var hole = p[side], hole.exists else { continue }
            // The meter off (Custom) is the frame as it was shot: no gain.
            guard hole.autoExposure else { stops[side] = hole.exposureEV; continue }
            let method = hole.meterMethod ?? pairMethod
            let key = HalfFramePair.meterKey(hole: hole, method: method ?? "legacy")
            if hole.meteredFor != key || hole.meteredEV == nil {
                let device = renderer.device
                let canonical = d.pairMeterInputs[side]
                if method == "adaptive", canonical == nil { continue }
                let image = method == "adaptive"
                    ? canonical!.linear
                    : PairComposer.meterImage(d.linear, layout: layout, side: side)
                var alone = sidecar
                alone.params.autoExposure = true
                alone.params.autoExposureMethod = method
                alone.params.exposureCompensationEV = 0
                alone.params.filmEdge.active = false
                alone.params.dateBack.active = false
                alone.params.filmFormatMM = 24
                let delta = Self.openDelta(sidecar: alone, previewLongEdge: previewLongEdge)
                let needsFaces = alone.params.needsFaceEvidence
                let display = canonical?.display
                let lifetime = canonical?.lifetime ?? d.lifetime
                let faceKey = FrameFaceDetector.identity + ";canonical-pair;" + CacheKey.encodedConfiguration(hole.geometry)
                pairMeterRuns += 1
                let frame = try await ImageDecoder.prepare {
                    let faces = needsFaces ? try lifetime.faceEvidence(display: display!, key: faceKey) : nil
                    return try ImageDecoder.engineFrame(from: image, device: device, facesJSON: faces)
                }
                guard isCurrentDecode(d, for: url) else { return nil }
                let r = try await client.open(frame, paramsDelta: delta)
                guard isCurrentDecode(d, for: url) else { return nil }
                let solved = try await client.call(.solve, SolveRequest(sessionID: r.sessionID, target: "exposure"),
                                                   as: SolveResponse.self)
                guard let ev = solved.solvedParams["exposure_compensation_ev"] else { continue }
                guard isCurrentDecode(d, for: url) else { return nil }
                hole.meteredEV = ev
                hole.meteredFor = key
                p[side] = hole
                metered = true
            }
            stops[side] = (hole.meteredEV ?? 0) + hole.exposureEV
        }
        if metered, selection == url {
            // The reading, not an edit: carried over onto whatever the user
            // changed while the meter ran.
            var live = pair ?? p
            for side in HalfFramePair.Side.allCases where live[side]?.path == p[side]?.path {
                live[side]?.meteredEV = p[side]?.meteredEV
                live[side]?.meteredFor = p[side]?.meteredFor
            }
            try? live.save(to: url)
            pair = live
        }
        return stops
    }
}

// MARK: - the pair on the canvas: picking a hole, placing its picture

extension Session {
    /// Where the holes are on the canvas, normalised with y down. Without a
    /// film edge the piece is the canvas, so they are the layout's; on a strip
    /// they are the engine's gates (`refreshPairGates`).
    var pairHoleRects: [HalfFramePair.Side: CGRect] {
        guard let p = pair else { return [:] }
        if sidecar.params.filmEdge.effective {
            guard pairGates.count == 2 else { return [:] }
            let sorted = pairGates.sorted { p.turned ? $0.minY < $1.minY : $0.minX < $1.minX }
            return [.left: sorted[0], .right: sorted[1]]
        }
        let l = HalfFramePair.layout(holeHeight: 2400, spacingMM: p.effectiveSpacingMM, turned: p.turned)
        return Dictionary(uniqueKeysWithValues: HalfFramePair.Side.allCases.map { ($0, l.normalisedRect($0)) })
    }

    /// Ask the engine where it put the gates, after a strip render.
    func refreshPairGates() {
        guard pair != nil, sidecar.params.filmEdge.effective, let url = selection else { pairGates = []; return }
        Task {
            let gates = (try? await client.overscanGates()) ?? []
            guard selection == url else { return }
            pairGates = gates
        }
    }

    /// A click on the canvas: the hole under it becomes the picked layer, and
    /// anywhere else on the piece picks the film.
    func clicked(normalised: CGPoint?) {
        guard pair != nil, let n = normalised else { return }
        let hit = pairHoleRects.first { $0.value.contains(n) }?.key
        let layer: PairLayer = hit == .left ? .left : hit == .right ? .right : .film
        // Not written when it is the same: a drag over the canvas asks on
        // every move, and a write is every rail drawn again.
        if layer != pairLayer { pairLayer = layer }
    }

    /// Placement mode (the crop tool's button and key, on a pair): the picked
    /// hole's picture moves under the fixed hole.
    func togglePairPlacing() {
        guard let p = pair else { pairPlacing = false; return }
        if pairPlacing { pairPlacing = false; return }
        // The picked frame, or the first hole that has one; nothing to crop in
        // an empty pair.
        if pairLayer.side.flatMap({ p[$0] }) == nil {
            guard let filled = HalfFramePair.Side.allCases.first(where: { p[$0] != nil }) else { return }
            pairLayer = filled == .left ? .left : .right
        }
        pairPlacing = true
        // The gesture's picture, ready before the first notch of the wheel.
        if let hole = pairLayer.side.flatMap({ p[$0] }) {
            Task.detached(priority: .userInitiated) { _ = PairComposer.framedPreview(hole) }
        }
    }

    func endPlacement() -> Bool {
        guard pairPlacing else { return false }
        // A zoom still in flight is kept, not thrown away with the mode.
        commitPlacement()
        pairPlacing = false
        if inspectorTab == .crop, !rightCollapsed { inspectorTab = previousInspectorTab }
        return true
    }

    /// The frame's pixel size as ImageIO reports it (turned by its EXIF
    /// orientation), for how far a drag moves the picture.
    nonisolated static func pixelSize(of url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double,
              let h = props[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0 else { return nil }
        let turned = ((props[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
        return turned ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// `origin` after the picture is dragged by `d` — a fraction of the hole,
    /// x right and y down. The picture follows the pointer, so the rectangle
    /// cut from the source moves the other way.
    nonisolated static func placement(_ origin: HalfFramePair.Placement, draggedBy d: CGSize,
                                      source: CGSize, aspect: Double = 0.75) -> HalfFramePair.Placement {
        let turned = HalfFramePair.turned(source, by: origin)
        let cut = HalfFramePair.sourceRect(for: origin, source: turned, aspect: aspect)
        var p = origin
        let slackX = (turned.width - cut.width) / 2, slackY = (turned.height - cut.height) / 2
        if slackX > 0.5 { p.x = (origin.x - Double(d.width * cut.width / slackX)).clamped(to: -1...1) }
        if slackY > 0.5 { p.y = (origin.y - Double(d.height * cut.height / slackY)).clamped(to: -1...1) }
        return p
    }

    /// `origin` zoomed by `factor` about `anchor` — a point of the hole, 0…1
    /// each way, y down. What is under the anchor stays under it for as long
    /// as the picture still covers the hole; at the picture's edge the edge
    /// wins.
    nonisolated static func placement(_ origin: HalfFramePair.Placement, zoomedBy factor: Double,
                                      about anchor: CGPoint, source: CGSize,
                                      aspect: Double = 0.75) -> HalfFramePair.Placement {
        let turned = HalfFramePair.turned(source, by: origin)
        let was = HalfFramePair.sourceRect(for: origin, source: turned, aspect: aspect)
        var p = origin
        let from = origin.scale.clamped(to: HalfFramePair.Placement.scaleRange)
        p.scale = (from * factor).clamped(to: HalfFramePair.Placement.scaleRange)
        guard p.scale != from, was.width > 0, was.height > 0 else { return origin }
        let w = was.width * from / p.scale, h = was.height * from / p.scale
        // The source point under the anchor, and the cut that keeps it there.
        let cx = was.minX + anchor.x * was.width - anchor.x * w + w / 2
        let cy = was.minY + anchor.y * was.height - anchor.y * h + h / 2
        let slackX = (turned.width - w) / 2, slackY = (turned.height - h) / 2
        p.x = slackX > 0.5 ? Double((cx - turned.width / 2) / slackX).clamped(to: -1...1) : 0
        p.y = slackY > 0.5 ? Double((cy - turned.height / 2) / slackY).clamped(to: -1...1) : 0
        return p
    }

    /// The placement a hole is shown at: the gesture's while one is in
    /// flight or its develop is still to land, the written one otherwise.
    func shownPlacement(_ side: HalfFramePair.Side) -> HalfFramePair.Placement? {
        if let drag = pairDrag, drag.side == side { return drag.live }
        return pair?[side]?.placement
    }

    /// The gesture on `side`: the one in flight, or a new one from the
    /// written placement.
    private func placementGesture(_ side: HalfFramePair.Side, at n: CGPoint) -> PairDrag? {
        // Not across a turn made meanwhile (the Turn button writes at once).
        if var drag = pairDrag, drag.side == side,
           drag.live.quarterTurns == pair?[side]?.placement.quarterTurns { drag.settling = false; return drag }
        guard let hole = pair?[side], hole.exists, let whole = Self.pixelSize(of: hole.url) else { return nil }
        return PairDrag(side: side, start: n, origin: hole.placement,
                        source: hole.geometry.outputSize(for: whole), live: hole.placement)
    }

    func placementBegan(at n: CGPoint) -> Bool {
        guard pairPlacing, let side = pairLayer.side,
              let rect = pairHoleRects[side], rect.contains(n),
              var drag = placementGesture(side, at: n) else { return false }
        // A drag that follows a zoom carries on from where the zoom has it.
        pairPlacementTask?.cancel()
        drag = PairDrag(side: side, start: n, origin: drag.live, source: drag.source, live: drag.live)
        pairDrag = drag
        return true
    }

    func placementMoved(to n: CGPoint) {
        guard var drag = pairDrag, !drag.settling,
              let rect = pairHoleRects[drag.side], rect.width > 0, rect.height > 0 else { return }
        let d = CGSize(width: (n.x - drag.start.x) / rect.width, height: (n.y - drag.start.y) / rect.height)
        drag.live = Self.placement(drag.origin, draggedBy: d, source: drag.source, aspect: pair?.holeAspect ?? 0.75)
        pairDrag = drag
    }

    func placementEnded() { commitPlacement() }

    /// The wheel or the pinch, in the crop mode: the picked frame's picture
    /// is scaled under its hole about the pointer (about the hole's middle
    /// when the pointer is off it). Every scroll in the mode is this — the
    /// canvas's own pan would move the piece away from the hole being cut.
    func placementZoomed(by factor: Double, at n: CGPoint) -> Bool {
        guard pairPlacing, let side = pairLayer.side, factor.isFinite, factor > 0,
              var drag = placementGesture(side, at: n) else { return false }
        var anchor = CGPoint(x: 0.5, y: 0.5)
        if let rect = pairHoleRects[side], rect.width > 0, rect.height > 0, rect.contains(n) {
            anchor = CGPoint(x: (n.x - rect.minX) / rect.width, y: (n.y - rect.minY) / rect.height)
        }
        drag.live = Self.placement(drag.live, zoomedBy: factor, about: anchor, source: drag.source,
                                   aspect: pair?.holeAspect ?? 0.75)
        pairDrag = drag
        schedulePlacementCommit()
        return true
    }

    /// A slider's change to a placement: shown at once, written when the
    /// slider rests.
    func previewPlacement(_ side: HalfFramePair.Side, _ change: (inout HalfFramePair.Placement) -> Void) {
        guard var drag = placementGesture(side, at: .zero) else { return }
        change(&drag.live)
        drag.live.scale = drag.live.scale.clamped(to: HalfFramePair.Placement.scaleRange)
        drag.live.x = drag.live.x.clamped(to: -1...1)
        drag.live.y = drag.live.y.clamped(to: -1...1)
        pairDrag = drag
        schedulePlacementCommit()
    }

    private func schedulePlacementCommit() {
        pairPlacementTask?.cancel()
        pairPlacementTask = Task {
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            commitPlacement()
        }
    }

    /// Write the gesture: one undo step, one save, one develop. Its picture
    /// stays on the hole until that develop lands (`placementLanded`), so the
    /// hole does not fall back to the old crop in between.
    func commitPlacement() {
        pairPlacementTask?.cancel()
        guard var drag = pairDrag, !drag.settling else { return }
        guard pair?[drag.side]?.placement != drag.live else { pairDrag = nil; return }
        drag.settling = true
        pairDrag = drag
        lastUndoAt = .distantPast
        setPlacement(drag.side) { $0 = drag.live }
        // Never left up for good: a develop that fails says so elsewhere.
        pairPlacementTask = Task {
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, pairDrag?.settling == true else { return }
            pairDrag = nil
        }
    }

    /// The pair's print landed: a gesture that was waiting for it is done.
    func placementLanded() {
        guard pairDrag?.settling == true, !pairDecodeIsStale else { return }
        pairPlacementTask?.cancel()
        pairDrag = nil
    }
}

/// A placement drag in flight: where it started and what it has made so far.
struct PairDrag: Equatable, Sendable {
    let side: HalfFramePair.Side
    let start: CGPoint
    let origin: HalfFramePair.Placement
    let source: CGSize
    var live: HalfFramePair.Placement
    /// Written, and waiting for its develop: no longer the pointer's.
    var settling = false
}

// MARK: - entering a pair from a half frame, and the hole's own menu

extension Session {
    /// A half frame with its Film Edge format on "Half" can become the first
    /// frame of a pair: this is what the row under Format offers.
    var canEnterPair: Bool {
        guard pair == nil, let url = selection, !HalfFramePair.isPair(url), !batchExporting else { return false }
        return sidecar.params.filmEdge.format == .f135Half
    }

    /// Enter Half-Frame Pair: the frame on the canvas becomes the first hole
    /// of a new piece, cut as its half-frame crop cut it; the second hole is
    /// empty, with a + on it. The piece takes the frame's look, film edge
    /// included, and its orientation (a landscape half frame is the camera
    /// turned, so the holes are stacked).
    func enterPair() {
        guard canEnterPair, let frame = selection else { return }
        flushSave()
        let size = nativeSourceSize ?? Self.pixelSize(of: frame) ?? .zero
        let cut = sidecar.geometry.outputSize(for: size)
        makePair(first: frame, second: nil, look: sidecar,
                 turned: sidecar.params.filmEdge.effective ? cut.width > cut.height : size.width > size.height,
                 placement: sidecar.params.filmEdge.effective ? sidecar.geometry : nil, source: size,
                 keepFilmEdge: true)
    }

    /// The one place a pair is made: its file, its own settings, its place in
    /// the filmstrip, and then it is on the canvas.
    func makePair(first: URL?, second: URL?, look own: Sidecar?, turned: Bool,
                  placement: Geometry? = nil, source: CGSize = .zero, keepFilmEdge: Bool = false) {
        guard !batchExporting,
              let anchor = first ?? frames.first(where: { !HalfFramePair.isPair($0.id) })?.id else { return }
        let folder = anchor.deletingLastPathComponent()
        var p = HalfFramePair(folder: folder.standardizedFileURL.path)
        p.turned = turned
        if let first {
            // The frame's own crop and turn come with it (`Hole.geometry`),
            // so a half frame entered from its Film Edge crop sits under the
            // hole exactly as it was framed.
            p.left = projectHole(for: first)
        }
        p.right = second.map(projectHole(for:))
        var look = Sidecar.newPhoto
        if let own { look.params = own.params }
        look.params.autoExposure = false
        look.params.exposureCompensationEV = 0
        look.params.filmFrame = FilmFrame.custom.id
        look.params.filmSide = FilmSide.long.rawValue
        look.params.sideLengthMM = 24
        if keepFilmEdge {
            look.params.filmEdge.format = .f135Half
        } else {
            look.params.filmEdge = FilmEdgeSettings()
        }
        look.params.dateBack.textB = ""
        p.onStrip = look.params.filmEdge.active
        look.state = .stale
        let url = HalfFramePair.newURL(in: folder, storeDirectory: projectPairs ?? HalfFramePair.storeDirectory)
        do {
            try p.save(to: url)
            try saveEdit(look, for: url)
        } catch {
            noteFailure(error, operation: "pair", frame: url.lastPathComponent)
            return
        }
        let after = first.flatMap { f in frames.firstIndex { $0.id == f } }
        insertFrame(Frame(id: url), at: after.map { $0 + 1 } ?? frames.count)
        click(url)
        if p.left != nil, p.right == nil { pairLayer = .right }
        status = L("Half-frame pair: add the second frame with the + on the empty hole.",
                   zh: "半格拼接：点击空格上的 + 添加第二张照片。")
    }

    /// A frame's crop as a placement under a hole of `aspect`: the same
    /// rectangle where the crop is level and unflipped, the middle otherwise.
    nonisolated static func placement(from g: Geometry, source: CGSize, aspect: Double) -> HalfFramePair.Placement {
        var p = HalfFramePair.Placement()
        guard source.width > 0, source.height > 0, g.quarterTurns % 4 == 0, !g.flipH, !g.flipV,
              abs(g.angle) < 0.01, !g.crop.isFull else {
            p.quarterTurns = ((g.quarterTurns % 4) + 4) % 4
            return p
        }
        let fit = HalfFramePair.sourceRect(for: p, source: source, aspect: aspect)
        let ch = g.crop.height * source.height, cw = ch * aspect
        p.scale = (fit.height / max(ch, 1)).clamped(to: HalfFramePair.Placement.scaleRange)
        let cut = HalfFramePair.sourceRect(for: p, source: source, aspect: aspect)
        let cx = (g.crop.x + g.crop.width / 2) * source.width, cy = (g.crop.y + g.crop.height / 2) * source.height
        let slackX = (source.width - cut.width) / 2, slackY = (source.height - cut.height) / 2
        _ = cw
        if slackX > 0.5 { p.x = Double((cx - source.width / 2) / slackX).clamped(to: -1...1) }
        if slackY > 0.5 { p.y = Double((cy - source.height / 2) / slackY).clamped(to: -1...1) }
        return p
    }

    /// A frame dropped on the canvas: into the hole under the pointer, or the
    /// first empty one, or — both full and dropped on the gap — nowhere.
    @discardableResult
    func dropFrame(_ url: URL, atNormalised n: CGPoint?) -> Bool {
        guard let p = pair, !batchExporting,
              let listed = pairCandidates.first(where: { $0.id.standardizedFileURL == url.standardizedFileURL })
        else { return false }
        let under = n.flatMap { point in pairHoleRects.first { $0.value.contains(point) }?.key }
        guard let side = under ?? HalfFramePair.Side.allCases.first(where: { p[$0] == nil }) else { return false }
        setHole(side, to: listed.id)
        return true
    }

    /// The picked frame's Scene Placement is the one the section shows:
    /// `params.sceneLatitude` and `sceneLatitudeOther` trade places when the
    /// other frame is picked. The wire is the same before and after, so this
    /// renders nothing; the Latitude readout is measured again for the frame.
    func pairLayerChanged() {
        guard pair != nil, let side = pairLayer.side else { return }
        let wantRight = side == .right
        guard sidecar.params.placementIsRight != wantRight else { return }
        let shown = sidecar.params.sceneLatitude
        sidecar.params.sceneLatitude = sidecar.params.sceneLatitudeOther
        sidecar.params.sceneLatitudeOther = shown
        sidecar.params.placementIsRight = wantRight
        scheduleSave()
        scheduleLatitudeRefresh()
    }

    /// The frame the Scene Placement section is about, as the Fit's region:
    /// the picked one, or the one last picked while the film is.
    var pairFitRegion: [Double]? {
        guard let p = pair else { return nil }
        let l = HalfFramePair.layout(holeHeight: 2400, spacingMM: p.effectiveSpacingMM, turned: p.turned)
        let r = l.normalisedRect(sidecar.params.placementIsRight ? .right : .left)
        return [Double(r.minX), Double(r.minY), Double(r.maxX), Double(r.maxY)]
    }

    /// A frame put into, or taken out of, a hole starts with no placement:
    /// the curve was fitted to the scene that was there.
    func resetPlacement(of side: HalfFramePair.Side) {
        let isShown = (side == .right) == sidecar.params.placementIsRight
        if isShown { sidecar.params.sceneLatitude = SceneLatitudeSettings() }
        else { sidecar.params.sceneLatitudeOther = SceneLatitudeSettings() }
    }

    /// Held level (side by side) or turned (one above the other).
    func setPairTurned(_ turned: Bool) {
        updatePair(step: true) { $0.turned = turned }
    }

    /// Leave the pair for one of its frames, opened by itself.
    func openHoleAlone(_ side: HalfFramePair.Side) {
        guard let hole = pair?[side], hole.exists,
              let listed = frames.first(where: { $0.id.standardizedFileURL.path == hole.path }) else { return }
        click(listed.id)
    }

    /// The menu of the hole under the pointer (a right click picks it first).
    func pairContextMenu() -> NSMenu {
        let m = NSMenu()
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = m.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
        }
        m.autoenablesItems = false
        if let side = pairLayer.side {
            if let hole = pair?[side] {
                add(L("Replace Frame…", zh: "替换照片…"), #selector(pairMenuPick))
                add(pairPlacing ? L("Done Cropping", zh: "完成裁剪") : L("Crop This Frame", zh: "裁剪这一格"),
                    #selector(pairMenuPlace), enabled: hole.exists)
                add(L("Turn Picture 90°", zh: "画面旋转 90°"), #selector(pairMenuTurnPicture))
                add(L("Reset Crop", zh: "重置裁剪"), #selector(pairMenuResetPlacement),
                    enabled: hole.placement != HalfFramePair.Placement())
                add(L("Remove Frame", zh: "移除照片"), #selector(pairMenuRemove))
                m.addItem(.separator())
                add(L("Open Frame Alone", zh: "单独打开照片"), #selector(pairMenuOpenAlone), enabled: hole.exists)
            } else {
                add(L("Add Frame…", zh: "添加照片…"), #selector(pairMenuPick))
            }
            m.addItem(.separator())
        }
        add(L("Swap the Two Frames", zh: "两格对调"), #selector(pairMenuSwap),
            enabled: pair?.left != nil || pair?.right != nil)
        add(pair?.turned == true ? L("Hold the Camera Level (Side by Side)", zh: "相机横持（左右并排）")
                                 : L("Turn the Camera (One Above the Other)", zh: "相机竖持（上下排列）"),
            #selector(pairMenuTurnCamera))
        m.addItem(.separator())
        add("Zoom to Fit", #selector(pairMenuFit), enabled: !zoomLocked)
        add("Export…", #selector(pairMenuExport), enabled: pair?.isComplete == true)
        return m
    }

    @objc private func pairMenuPick() { pairPicker = pairLayer.side }
    @objc private func pairMenuPlace() { togglePairPlacing() }
    @objc private func pairMenuTurnPicture() {
        if let s = pairLayer.side { setPlacement(s) { $0.quarterTurns = ($0.quarterTurns + 1) % 4 } }
    }
    @objc private func pairMenuResetPlacement() {
        if let s = pairLayer.side { setPlacement(s) { $0 = HalfFramePair.Placement() } }
    }
    @objc private func pairMenuRemove() { if let s = pairLayer.side { setHole(s, to: nil) } }
    @objc private func pairMenuOpenAlone() { if let s = pairLayer.side { openHoleAlone(s) } }
    @objc private func pairMenuSwap() { swapHoles() }
    @objc private func pairMenuTurnCamera() { setPairTurned(!(pair?.turned ?? false)) }
    @objc private func pairMenuFit() { zoomToFit() }
    @objc private func pairMenuExport() { showExport = true }
}

// MARK: - a pair's frames, each with its own print and grade
//
// One negative, printed up to three times: the film's own print (the pair's
// settings), and each frame's where it differs. The three are graded — the
// film's Post-Dev, or the frame's own — and cut together along the frames'
// rectangles (`Renderer.compositePair`). The canvas draws the result with no
// grade of its own, and the export writes the same picture.

/// The enlarger's values a frame may have for itself.
enum EnlargerField: Sendable {
    case brightness, yellow, magenta, preflash
}

extension Session {
    private func value(_ f: EnlargerField, of t: HalfFramePair.PrintTrim) -> Double {
        switch f {
        case .brightness: t.brightnessStops
        case .yellow: t.yFilterShift
        case .magenta: t.mFilterShift
        case .preflash: t.preflashExposure
        }
    }

    /// `v` within the control's own range.
    private func clamped(_ f: EnlargerField, _ v: Double) -> Double {
        switch f {
        case .brightness: v.clamped(to: -3...3)
        case .yellow, .magenta: v.clamped(to: -1...1)
        case .preflash: v.clamped(to: 0...0.03)
        }
    }
    private func set(_ f: EnlargerField, _ v: Double, in t: inout HalfFramePair.PrintTrim) {
        switch f {
        case .brightness: t.brightnessStops = v
        case .yellow: t.yFilterShift = v
        case .magenta: t.mFilterShift = v
        case .preflash: t.preflashExposure = v
        }
    }

    /// The film's own print: the pair's settings (a frame's, for a frame).
    private var filmPrint: HalfFramePair.PrintTrim { HalfFramePair.PrintTrim(sidecar.params) }

    /// The frame of a pair the right rail is about — its meter, its exposure,
    /// its white balance, its Scene Placement: the picked one, or with the
    /// film picked the one picked last. Nil for a frame, or an empty pair.
    var focusSide: HalfFramePair.Side? {
        guard let p = pair else { return nil }
        let wanted = pairLayer.side ?? (sidecar.params.placementIsRight ? .right : .left)
        if p[wanted] != nil { return wanted }
        return HalfFramePair.Side.allCases.first { p[$0] != nil }
    }

    var focusHole: HalfFramePair.Hole? { focusSide.flatMap { pair?[$0] } }

    nonisolated static let filmExposureRange: ClosedRange<Double> = -4...4

    func beginLatitudeExposureDrag() -> Bool {
        guard latitudeExposureEnabled, latitude.exposureDraft == nil,
              presentedLatitudeExposure != nil, serviceSessionID != nil else { return false }
        latitude.exposureDraft = filmExposure
        fullTask?.cancel()
        fullTask = nil
        fullPending = false
        fullGeneration += 1
        return true
    }

    func previewLatitudeExposure(_ ev: Double) {
        guard latitude.exposureDraft != nil else { return }
        let target = ev.clamped(to: Self.filmExposureRange)
        guard target != latitude.exposureDraft else { return }
        latitude.showsExposureHint = true
        latitude.exposureDraft = target
        canvasLog("latitude draft t=\(ProcessInfo.processInfo.systemUptime) ev=\(target)")
        guard exposurePreviewTask == nil, let id = serviceSessionID else { return }
        // At most one print in flight. Each pass reads the latest slider
        // position, discarding intermediate requests rather than queuing them.
        let generation = serviceGeneration
        exposurePreviewTask = Task { [weak self, client] in
            defer { if !Task.isCancelled { self?.exposurePreviewTask = nil } }
            do {
                try await Task.sleep(for: .milliseconds(16))
                while let self, !Task.isCancelled, self.serviceGeneration == generation,
                      let ev = self.latitude.exposureDraft, ev != self.previewedExposure {
                    let result = try await client.exposurePreview(sessionID: id, ev: ev)
                    guard !Task.isCancelled, self.serviceGeneration == generation,
                          self.serviceSessionID == id, self.latitude.exposureDraft != nil,
                          let texture = result.texture else { return }
                    self.renderer.exposureDraftTexture = texture
                    self.previewedExposure = ev
                }
            } catch is CancellationError {
                return
            } catch {
                canvasLog("exposure preview: \(error)")
            }
        }
    }

    func endLatitudeExposureDrag(commit: Bool) {
        guard let ev = latitude.exposureDraft else { return }
        latitude.exposureDraft = nil
        exposurePreviewTask?.cancel()
        exposurePreviewTask = nil
        if commit, ev != filmExposure {
            latitude.pendingExposure = ev
            canvasLog("latitude commit t=\(ProcessInfo.processInfo.systemUptime) ev=\(ev)")
            filmExposure = ev
        } else {
            discardExposureDraft()
            if previewSoft { scheduleFullRender() }
        }
    }

    private func discardExposureDraft() {
        exposurePreviewTask?.cancel()
        exposurePreviewTask = nil
        previewedExposure = nil
        if renderer.exposureDraftTexture != nil { renderer.exposureDraftTexture = nil }
    }

    private func resetLatitudeExposurePreview() {
        latitude.exposureDraft = nil
        latitude.pendingExposure = nil
        discardExposureDraft()
    }

    private func clearLatitudeCanvas() {
        exposureReopenID = nil
        resetLatitudeExposurePreview()
        presentedLatitudeExposure = nil
        renderer.exposurePreviewMask = nil
        renderer.exposurePreviewRequiresMask = false
    }

    /// Film Exposure as the Input / Camera section shows it: a frame's own
    /// (`exposure_compensation_ev`), or on a pair the picked frame's.
    var filmExposure: Double {
        get { focusHole?.exposureEV ?? params.exposureCompensationEV }
        set {
            if let side = focusSide, pair != nil { setHoleExposure(side, newValue); return }
            var p = params
            // A cached print can be visible before there's a session for live drafts.
            if serviceSessionID == nil, selection != nil, newValue != p.exposureCompensationEV {
                exposureReopenID = UUID()
            }
            p.exposureCompensationEV = newValue
            params = p
        }
    }

    /// The picked frame's white balance or lens correction: written to the
    /// frame itself (the shot stays the frame's — it is the same shot in
    /// every pair and by itself), then the piece is laid out again.
    func setFocusDecode(_ decode: DecodeSettings) {
        guard let side = focusSide, let hole = pair?[side], decode != hole.decode else { return }
        var own = loadEdit(for: hole.url) ?? Sidecar.newPhoto
        own.decode = decode
        if own.state == .processed { own.state = .stale }
        do { try saveEdit(own, for: hole.url) } catch {
            noteFailure(error, operation: "pair", frame: hole.url.lastPathComponent)
            return
        }
        renderer.store.invalidatePrint(for: hole.url)
        if frameStates[hole.url] == .processed { frameStates[hole.url] = .stale }
        updatePair { $0[side]?.decode = decode }
    }

    /// Whether any frame of the pair prints or grades differently from the
    /// film. When none does the piece is one print, drawn as a frame's is.
    var pairIsLayered: Bool {
        guard let p = pair else { return false }
        let film = HalfFramePair.PrintTrim(sidecar.params)
        return HalfFramePair.Side.allCases.contains { side in
            guard let hole = p[side] else { return false }
            return (hole.print != nil && hole.print != film)
                || (hole.adjustments != nil && hole.adjustments != sidecar.adjustments)
        }
    }

    /// The picked frame of a pair, when the rails are showing one.
    var pickedHole: HalfFramePair.Side? {
        guard let p = pair, let side = pairLayer.side, p[side] != nil else { return nil }
        return side
    }

    /// What the Enlarger shows: the picked frame's value, else the film's.
    func enlargerValue(_ f: EnlargerField) -> Double {
        if let side = pickedHole, let own = pair?[side]?.print { return value(f, of: own) }
        return value(f, of: filmPrint)
    }

    /// An Enlarger edit. On a frame of a pair it is that frame's; with the
    /// scope on *+ Film* the film's print moves by the same amount (answer
    /// B3), so the frame and the film around it stay as far apart as they
    /// were. Anywhere else it is the one print there is.
    func setEnlarger(_ f: EnlargerField, _ v: Double) {
        guard let side = pickedHole else {
            var t = filmPrint
            let moved = v - value(f, of: t)
            set(f, v, in: &t)
            // The film is the whole piece. A frame with a print of its own
            // moves with it by the same amount and keeps its distance from
            // the film: with the film picked the Enlarger otherwise moved
            // only the rebate, and looked as if it did nothing at all.
            if moved != 0, pair != nil {
                updatePair(redecode: false, rerender: false) { p in
                    for s in HalfFramePair.Side.allCases {
                        guard var own = p[s]?.print else { continue }
                        self.set(f, self.clamped(f, self.value(f, of: own) + moved), in: &own)
                        p[s]?.print = own
                    }
                }
            }
            params = t.applied(to: params)
            return
        }
        let was = enlargerValue(f)
        guard v != was else { return }
        let scope = pair?[side]?.printScope ?? .film
        let film = filmPrint
        updatePair(redecode: false, rerender: false) { p in
            // Both frames get a print of their own first, so the other one
            // does not ride along with the film.
            for s in HalfFramePair.Side.allCases where p[s] != nil && p[s]?.print == nil { p[s]?.print = film }
            guard var own = p[side]?.print else { return }
            self.set(f, v, in: &own)
            p[side]?.print = own
        }
        if scope == .film {
            var t = film
            set(f, clamped(f, value(f, of: film) + (v - was)), in: &t)
            params = t.applied(to: params)          // renders, and the frames follow
        } else {
            recomposePair()
        }
    }

    /// Reset Enlarger: the picked frame's print back to neutral, else the film's.
    func resetEnlarger() {
        if let side = pickedHole {
            let film = filmPrint
            updatePair(redecode: false, rerender: false, step: true) { p in
                for s in HalfFramePair.Side.allCases where p[s] != nil && p[s]?.print == nil { p[s]?.print = film }
                p[side]?.print = HalfFramePair.PrintTrim()
            }
            recomposePair()
        } else {
            // The film reset is the piece reset: one print again.
            if pair != nil {
                updatePair(redecode: false, rerender: false, step: true) { p in
                    for s in HalfFramePair.Side.allCases { p[s]?.print = nil }
                }
            }
            params = HalfFramePair.PrintTrim().applied(to: params)
            if pair != nil { recomposePair() }
        }
    }

    var enlargerScope: HalfFramePair.Scope {
        get { pickedHole.flatMap { pair?[$0]?.printScope } ?? .film }
        set { if let side = pickedHole { updatePair(redecode: false, rerender: false) { $0[side]?.printScope = newValue } } }
    }

    var exposureScope: HalfFramePair.Scope {
        get { focusHole?.exposureScope ?? .frame }
        set { if let side = focusSide { updatePair(redecode: false, rerender: false) { $0[side]?.exposureScope = newValue } } }
    }

    /// The grade the Post-Dev rail is editing: the picked frame's own (the
    /// film's until it is given one), else the film's.
    var layerAdjustments: Adjustments {
        get { pickedHole.flatMap { pair?[$0]?.adjustments } ?? sidecar.adjustments }
        set {
            guard let side = pickedHole else { adjustments = newValue; return }
            guard newValue != layerAdjustments else { return }
            updatePair(redecode: false, rerender: false) { $0[side]?.adjustments = newValue }
            recomposePair()
        }
    }

    /// The grade the export applies after the engine: none on a pair, whose
    /// frames are already graded in the picture it is handed.
    var exportAdjustments: Adjustments { pairIsLayered ? Adjustments() : adjustments }

    /// The pair's picture at `tier`, from the engine's print of it: each
    /// frame printed and graded as its own, cut together. Nil when it could
    /// not be made, and the caller keeps the print it has.
    func pairLayered(base: MTLTexture, tier: String) async -> MTLTexture? {
        guard let p = pair, pairIsLayered, let sid = serviceSessionID, let url = selection else { return nil }
        let film = scheduler.sent
        var deltas: [[String: ParamValue]] = [], sides: [HalfFramePair.Side] = []
        var restore: [String: ParamValue] = [:]
        for side in HalfFramePair.Side.allCases {
            guard let own = p[side]?.print, own != HalfFramePair.PrintTrim(film) else { continue }
            let printed = own.applied(to: film)
            deltas.append(printed.delta(from: film).delta)
            restore.merge(film.delta(from: printed).delta) { a, _ in a }
            sides.append(side)
        }
        var prints: [HalfFramePair.Side: MTLTexture] = [:]
        if !deltas.isEmpty {
            // Each delta is from the film's print, so each layer is set from
            // the film's values: put them back between layers too.
            var layers: [[String: ParamValue]] = []
            for d in deltas { layers.append(restore.merging(d) { _, new in new }) }
            guard let textures = try? await client.renderLayers(sessionID: sid, tier: tier, layers: layers,
                                                                restore: restore) else { return nil }
            for (side, t) in zip(sides, textures) { if let texture = t.texture { prints[side] = texture } }
        }
        guard selection == url, pair != nil else { return nil }
        var rects = pairHoleRects
        if sidecar.params.filmEdge.effective {
            let gates = (try? await client.overscanGates()) ?? []
            guard selection == url else { return nil }
            pairGates = gates
            rects = pairHoleRects
        }
        guard let ra = rects[.left], let rb = rects[.right] else { return nil }
        // Grade: the film's own, and each frame's where it has one (or a
        // print of its own to grade).
        let filmGrade = sidecar.adjustments
        guard let graded = renderer.applyAdjustments(filmGrade, to: base) else { return nil }
        func layer(_ side: HalfFramePair.Side) -> MTLTexture? {
            let own = p[side]?.adjustments
            guard prints[side] != nil || (own != nil && own != filmGrade) else { return nil }
            return renderer.applyAdjustments(own ?? filmGrade, to: prints[side] ?? base)
        }
        return renderer.compositePair(base: graded, first: layer(.left), firstRect: ra,
                                      second: layer(.right), secondRect: rb)
    }

    /// The print on the canvas made again from the engine's last one: a
    /// frame's print or grade changed and the negative did not.
    func recomposePair() {
        // The canvas grades the piece itself while it is one print, and
        // leaves a cut-together picture alone.
        pushLayer2(sidecar.adjustments)
        guard pair != nil, let last = pairLastRender else { requestPrint(); return }
        guard pairIsLayered else {
            // Back to one print: the engine's own, if a composite is showing.
            pairComposeTask?.cancel()
            if pairShowsComposite { applyRender(last.outcome, generation: last.generation, composed: true) }
            pairShowsComposite = false
            return
        }
        pairComposeTask?.cancel()
        pairComposeTask = Task {
            // A drag sets the value dozens of times; one print per pause.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            await composePairRender(last.outcome, generation: last.generation)
        }
    }

    /// An engine print of a pair, on its way to the canvas.
    func composePairRender(_ outcome: RenderOutcome, generation: Int) async {
        guard let base = outcome.texture, generation == serviceGeneration else {
            applyRender(outcome, generation: generation, composed: true)
            return
        }
        pairLastRender = (outcome, generation)
        let composite = await pairLayered(base: base, tier: outcome.response.tier)
        guard generation == serviceGeneration, pair != nil else { return }
        pairShowsComposite = composite != nil
        applyRender(RenderOutcome(response: outcome.response, texture: composite ?? base,
                                  progress: outcome.progress),
                    generation: generation, composed: true)
    }
}

// MARK: - Local projects (interactive app only; CLI and snapshots keep the legacy store)

extension Session {
    var canChangeProject: Bool { !batchExporting && exportProgress == nil }

    private var projectPairs: URL? {
        guard let projects, let id = projects.active?.id else { return nil }
        return projects.pairs(id)
    }

    func editURL(for url: URL) -> URL {
        guard let projects, let id = projects.active?.id else { return Sidecar.url(for: url) }
        return projects.editURL(url, in: id)
    }

    func loadEdit(for url: URL) -> Sidecar? {
        guard projects != nil else { return Sidecar.load(for: url, migrate: !agentReadOnly) }
        do { return try checkedProjectEdit(for: url) }
        catch { projects?.message = error.localizedDescription; return nil }
    }

    func checkedProjectEdit(for url: URL) throws -> Sidecar? {
        guard let projects, let project = projects.active else { return nil }
        return try project.readEdit(url, root: projects.root)
    }

    private func saveEdit(_ edit: Sidecar, for url: URL) throws {
        guard !agentReadOnly else { throw CocoaError(.fileWriteNoPermission) }
        guard let projects else { return try edit.save(for: url) }
        guard let id = projects.active?.id else { throw CocoaError(.fileNoSuchFile) }
        let previous = try checkedProjectEdit(for: url)
        try edit.save(for: url, destination: projects.editURL(url, in: id), offlineSource: previous?.source)
        if projects.active?.recorded?.insert(url).inserted == true { scheduleProjectSave() }
        lastProjectSave = Date()
        let edited = edit.hasProjectEdits
        if edited, projects.active?.lastEdited != url,
           lastSynced[url]?.params != edit.params || lastSynced[url]?.adjustments != edit.adjustments ||
           lastSynced[url]?.decode != edit.decode || lastSynced[url]?.geometry != edit.geometry {
            projects.active?.lastEdited = url
            scheduleProjectSave()
        }
        if edited != projects.edited.contains(url) {
            if edited { projects.edited.insert(url) } else { projects.edited.remove(url) }
            scheduleProjectSave()
        }
    }

    func removeEdit(for url: URL) {
        guard !agentReadOnly else { return }
        guard let projects else { return Sidecar.remove(for: url) }
        guard projects.active != nil else { return }
        do { try saveEdit(.newPhoto, for: url) } catch { projects.message = error.localizedDescription }
    }

    private func scheduleProjectSave() {
        guard let id = projects?.active?.id, !batchExporting else { return }
        projectSaveTask?.cancel()
        projectSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self, !self.batchExporting, self.projects?.active?.id == id else { return }
            self.saveProject()
        }
    }

    @discardableResult func saveProject() -> Bool {
        projectSaveTask?.cancel()
        guard let projects, var p = projects.active else { return true }
        p.files = frames.map(\.id)
        // Keep the last position while an external drive is disconnected.
        let offline = p.current.flatMap { projects.missing.contains($0) ? $0 : nil }
        p.current = selection ?? offline.flatMap { p.files.contains($0) ? $0 : nil }
        p.picked = picked.intersection(p.files)
        p.sort = filmstripSort
        p.filter = filmstripFilter
        p.modified = Date()
        p.edited = projects.edited.intersection(p.files).count
        if let last = p.lastEdited, !p.files.contains(last) { p.lastEdited = nil }
        if let cover = p.cover, !p.files.contains(cover) { p.cover = nil }
        do {
            try projects.write(p)
            projects.active = p
            lastProjectSave = Date()
            return true
        } catch {
            projects.message = error.localizedDescription
            return false
        }
    }

    enum QuitChoice { case retry, cancel, discard }

    /// Ask before AppKit commits to termination. Never rotate from an incomplete save.
    func prepareToQuit(onFailure: (String) -> QuitChoice) -> Bool {
        guard !batchExporting, exportProgress == nil else { return false }
        guard let projects, projects.active != nil else { return true }
        while !flushSave() || !saveProject() {
            let issue = projects.message ?? L("Could not save this project.", zh: "无法保存当前项目。")
            projects.message = nil
            switch onFailure(issue) {
            case .retry: continue
            case .cancel: return false
            case .discard: return true
            }
        }
        projects.backupBeforeClosing()
        return true
    }

    @discardableResult func leaveProject() -> Bool {
        guard canChangeProject, let projects else { return false }
        guard projects.active != nil else { return true }
        guard flushSave(), saveProject() else { return false }
        projects.backupBeforeClosing()
        endProjectSession()
        projects.refresh()
        return true
    }

    private func endProjectSession() {
        faceEvidenceCache = FaceEvidenceCache()
        syncFailure = nil
        lastProjectSave = nil
        importNotice = nil
        projects?.active = nil
        projects?.missing = []
        projects?.edited = []
        projectSaveTask?.cancel()
        saveTask?.cancel()
        reopenTask?.cancel()
        reopenTask = nil
        pairExposureTask?.cancel()
        pairComposeTask?.cancel()
        pairPlacementTask?.cancel()
        if tool == .crop { cancelCrop() }
        endPointPreview()
        unloadSelection()
        // The renderer no longer owns the picture, but the engine still holds
        // the linear source, negatives and Metal pool. Serialize with a rapid
        // reopen so a late stop can never tear down the next project's frame.
        projectRelease = Task { [client, projectRelease] in
            await projectRelease?.value
            await client.stopIfHoldingFrame()
        }
        frames = []
        picked = []
        frameStates = [:]
        savedGeometry = [:]
        filmEdgeThumbnails = []
        lastSynced = [:]
        undoStack = []
        undoPairs = []
        redoStack = []
        redoPairs = []
        redoURL = nil
        activeDevelopPresetID = nil
        draggedFrame = nil
        libraryTitle = ""
        renderer.store.removeAll()
        ThumbnailCache.shared.clear()
        lastUndoAt = .distantPast
        wbPickerActive = false
        curvePickerActive = false
        printOnCanvas = nil
        pairDrag = nil
        pairPicker = nil
        pairPlacing = false
        sidecar = .newPhoto
    }

    func createProject(_ urls: [URL]) {
        guard let projects, canChangeProject, !urls.isEmpty else { return }
        let files = Library.frames(from: urls, recursive: projects != nil && workflow.imports.recursive)
        let pairs = urls.filter { HalfFramePair.load($0) != nil }
        guard !files.isEmpty || !pairs.isEmpty else {
            projects.message = L("No supported photos found.", zh: "未找到可导入的照片。")
            return
        }
        guard leaveProject() else { return }
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd HH.mm"
        let base = urls.count == 1 ? urls[0].lastPathComponent : format.string(from: Date())
        var p = PhotoProject(name: base)
        var n = 2
        while projects.recent.contains(where: { $0.name == p.name }) { p.name = "\(base) \(n)"; n += 1 }
        do {
            let incoming = Self.withPairs(files) + pairs.map { Frame(id: $0) }
            let imported = try importedFrames(incoming, into: p.id, library: projects)
            guard !imported.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            p.files = FrameOrder.applied(to: imported).map(\.id)
            p.sort = p.files == p.files.sorted(by: FrameOrder.byName) ? .fileName : .manual
            if workflow.imports.queue != .fileName || p.sort != .manual {
                p.sort = workflow.imports.queue
                p.files = p.sort.applied(to: imported).map(\.id)
            }
            if workflow.imports.selectNew { p.current = p.files.first }
            try projects.write(p)
            enterProject(p)
        } catch { projects.message = error.localizedDescription }
    }

    func enterProject(_ p: PhotoProject) {
        guard let projects, projects.active == nil, canChangeProject else { return }
        var p = p
        var records = [URL: Sidecar]()
        do {
            try p.indexLegacyEdits(root: projects.root)
            try p.validateReferences()
            for url in p.files {
                records[url] = try p.readEdit(url, root: projects.root)
            }
            guard records.values.filter(\.hasProjectEdits).count >= p.edited else {
                throw CocoaError(.fileReadCorruptFile)
            }
        } catch {
            projects.message = L("Project not opened. Check the originals and edits or restore a backup.",
                                 zh: "项目未打开。请检查原片和编辑记录，或从备份恢复。") + "\n" + error.localizedDescription
            return
        }
        p.recorded = (p.recorded ?? []).union(records.keys)
        projects.active = p
        syncItems = workflow.syncItems
        sidecarWatch.start(directory: projects.edits(p.id)) { [weak self] in self?.sidecarStoreChanged() }
        installFrames(p.files.map { Frame(id: $0) }, title: p.name, records: records)
        filmstripFilter = p.filter
        filmstripSort = p.sort
        picked = p.picked.intersection(p.files)
        projects.missing = p.files.filter { !HalfFramePair.isPair($0) && !FileManager.default.fileExists(atPath: $0.path) }
        if workflow.imports.warnMissing, !projects.missing.isEmpty {
            importNotice = L("\(projects.missing.count) originals missing · Settings → Storage", zh: "\(projects.missing.count) 张原片丢失，可在设置的存储与数据中重新关联")
        }
        let first = filmstripSort.applied(to: frames).first {
            !projects.missing.contains($0.id) && filmstripFilter.includes(frameStates[$0.id] ?? .unprocessed)
        }?.id
        let offline = p.current.map(projects.missing.contains) ?? false
        let redirect = workflow.imports.first || offline
        if let current = redirect ? first : p.current {
            if redirect && !picked.contains(current) { picked = [] }
            picked.insert(current)
            select(current)
        } else {
            status = L("Select a photo to edit.", zh: "从下方选择一张照片开始编辑。")
        }
        saveProject()
    }

    func locatePhoto(_ old: URL) {
        let panel = NSOpenPanel()
        panel.message = L("Locate the original for \(old.lastPathComponent)", zh: "重新关联原片 \(old.lastPathComponent)")
        panel.prompt = L("Relink", zh: "重新关联")
        panel.allowedContentTypes = [.image, .rawImage]
        if panel.runModal() == .OK, let url = panel.url { relink(old, to: url) }
    }

    func relink(_ old: URL, to new: URL) {
        relinkBatch([old: new], focus: new)
    }

    func relinkBatch(_ changes: [URL:URL], focus: URL? = nil) {
        guard let projects, canChangeProject, !changes.isEmpty, flushSave(), saveProject(),
              var p = projects.active, Set(changes.keys).isSubset(of: Set(projects.missing)),
              Set(changes.values.map(\.standardizedFileURL)).count == changes.count else { return }
        let occupied = Set(p.archivedFiles.map(\.standardizedFileURL))
        let fm = FileManager.default
        var added = [URL]()
        var previousPairs = [URL: Data]()
        do {
            for (old, new) in changes.sorted(by: { $0.key.path < $1.key.path }) {
                let dest = projects.editURL(new, in: p.id)
                guard !HalfFramePair.isPair(old), !occupied.contains(new.standardizedFileURL),
                      Library.frames(at: new).first?.id == new,
                      !fm.fileExists(atPath: dest.path) else { throw CocoaError(.fileWriteFileExists) }
                let edit = try checkedProjectEdit(for: old) ?? .newPhoto
                try edit.source?.verifyOriginal(new)
                try edit.save(for: new, destination: dest)
                added.append(dest)
                p.recorded?.insert(old)
            }
            for url in p.archivedFiles where HalfFramePair.isPair(url) {
                let original = try Data(contentsOf: url)
                guard var pair = HalfFramePair.load(url) else { throw CocoaError(.fileReadCorruptFile) }
                var changed = false
                for side in HalfFramePair.Side.allCases {
                    if let old = pair[side]?.url, let new = changes[old] {
                        pair[side]?.path = new.path
                        changed = true
                    }
                }
                if changed {
                    try pair.save(to: url)
                    previousPairs[url] = original
                }
            }
            p.replaceURLs(changes)
            if let focus { p.current = focus; p.picked = [focus] }
            try projects.write(p)
            endProjectSession()
            enterProject(p)
        } catch {
            var failures = [String]()
            for (url, data) in previousPairs {
                do { try data.write(to: url, options: .atomic) }
                catch { failures.append(url.lastPathComponent) }
            }
            for url in added {
                do { try fm.removeItem(at: url) }
                catch { failures.append(url.lastPathComponent) }
            }
            projects.message = ([error.localizedDescription] + failures).joined(separator: "\n")
        }
    }
}
