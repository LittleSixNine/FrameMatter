// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreImage
import Metal
import Observation
import simd

enum CropGrid: String, CaseIterable, Identifiable {
    case thirds, golden, diagonals, centre, fine, none
    var id: Self { self }
    @MainActor var title: String {
        switch self {
        case .thirds: L("Thirds", zh: "三分线")
        case .golden: L("Golden ratio", zh: "黄金分割")
        case .diagonals: L("Diagonals", zh: "对角线")
        case .centre: L("Centre", zh: "中心十字")
        case .fine: L("Fine grid", zh: "密集网格")
        case .none: L("None", zh: "关闭")
        }
    }
}

/// One visit to the crop tool. No draft is written into a project or an engine key.
@MainActor @Observable
final class CropWorkspace {
    enum Tool { case frame, ruler, guides }
    let url: URL?
    var geometry: Geometry
    var perspective: RawPerspective
    var mode = Tool.frame
    var guides: [CropAnalysis.Guide] = []
    var message: String?
    var analysisPrompt: String?
    var analysing: Bool { analysisPrompt != nil }
    var preview = false
    var edge = false
    var gate: CGRect?
    var locked = false
    @ObservationIgnored var source: MTLTexture?
    @ObservationIgnored var sourceTask: Task<Void, Never>?
    @ObservationIgnored var analysisTask: Task<Void, Never>?
    @ObservationIgnored var gateTask: Task<Void, Never>?
    @ObservationIgnored var printTask: Task<Void, Never>?

    init(url: URL?, geometry: Geometry, perspective: RawPerspective) {
        self.url = url
        self.geometry = geometry
        self.perspective = perspective
    }

    func stop() {
        sourceTask?.cancel()
        analysisTask?.cancel()
        gateTask?.cancel()
        printTask?.cancel()
    }
}

extension RawPerspective {
    /// The decode remains in sensor orientation. Axes in the inspector follow
    /// the screen. The two camera tilts have opposite signs in the projection's
    /// denominator, whereas displacement follows the ordinary x/y directions.
    func oriented(by geometry: Geometry, inverse: Bool = false) -> Self {
        let transform = inverse ? geometry.unorient : geometry.orient
        let corner = transform(.zero)
        let x = 1 - 2 * corner.x, y = 1 - 2 * corner.y
        var p = self
        p.offsetX = x * (geometry.swapsAxes ? offsetY : offsetX)
        p.offsetY = y * (geometry.swapsAxes ? offsetX : offsetY)
        p.horizontal = x * (geometry.swapsAxes ? -vertical : horizontal)
        p.vertical = y * (geometry.swapsAxes ? -horizontal : vertical)
        if geometry.swapsAxes { p.aspect = -aspect }
        return p
    }
}

extension Session {
    var editPerspective: RawPerspective {
        get { cropVisit?.perspective ?? decode.perspective }
        set {
            guard canCorrectPerspective, let visit = cropVisit, visit.perspective != newValue else { return }
            visit.perspective = newValue
            updateCropProjection()
        }
    }

    func updateCropProjection() {
        guard let visit = cropVisit else { return }
        let needsPreview = visit.perspective != decode.perspective
        let size = sourceImageSize
        guard size.width > 0, size.height > 0 else { return }
        // Keep the original texture intact for Space, export and cancelled edits.
        let neutralSource = visit.source ?? (decode.perspective.isNeutral ? renderer.original : nil)
        let waitingForSource = filmEdgeFraming && renderer.original == nil
        if needsPreview || waitingForSource {
            // A full uncorrected print can be sampled directly while dragging,
            // retaining the current grade. A cut print or an earlier correction
            // would lose pixels, so use a neutral decode in those cases.
            let usePrint = !filmEdgeFraming && decode.perspective.isNeutral
            if usePrint || neutralSource != nil {
                let pixels = simd_double3x3(diagonal: SIMD3(Double(size.width), Double(size.height), 1))
                let map = pixels.inverse * visit.perspective.map(in: size).inverse * pixels
                renderer.cropProjection = simd_float3x3((0..<3).map { SIMD3<Float>(map[$0]) })
                renderer.cropInput = usePrint ? nil : neutralSource
            } else if visit.sourceTask == nil, let url = selection {
                var settings = sidecar.renderDecode
                settings.perspective = RawPerspective()
                let device = renderer.device
                visit.message = L("Preparing photo…", zh: "正在准备原片…")
                visit.sourceTask = Task { [weak self, weak visit, settings] in
                    let result = await Self.makeCropSource(url, settings: settings, device: device)
                    guard let self, let visit, self.cropVisit === visit, !Task.isCancelled else { return }
                    visit.sourceTask = nil
                    guard let texture = result.texture else {
                        visit.message = L("Photo preview unavailable", zh: "无法读取原片预览")
                        return
                    }
                    visit.message = nil
                    visit.source = texture
                    self.updateCropProjection()
                }
            }
        } else {
            renderer.cropInput = nil
            renderer.cropProjection = matrix_identity_float3x3
        }
    }

    @concurrent private static func makeCropSource(_ url: URL, settings: DecodeSettings,
                                                   device: MTLDevice) async -> TextureBox {
        guard let decoded = try? ImageDecoder.decode(url, settings: settings, checkpoint: Task.checkCancellation),
              !Task.isCancelled else { return TextureBox(nil) }
        return TextureBox(try? ImageDecoder.makePreviewTexture(decoded, device: device, maxEdge: 2560,
                                                               checkpoint: Task.checkCancellation))
    }

    func refreshCropGate() {
        guard let visit = cropVisit, params.filmEdge.effective, !noFilm else { return }
        visit.gateTask?.cancel()
        visit.gateTask = Task { [weak self, weak visit, client] in
            let gate = try? await client.overscanGates().first
            guard let self, let visit, self.cropVisit === visit, !Task.isCancelled else { return }
            visit.gate = self.renderer.exposurePreviewMask == nil ? nil : gate
            if visit.edge { self.renderer.cropGate = visit.gate }
        }
    }

    func setCropLock(_ on: Bool) {
        guard let visit = cropVisit else { return }
        if visit.preview { previewCrop(false) }
        visit.locked = on
        renderer.cropLocked = on
        renderer.fitRotatedPhoto()
    }

    func previewCrop(_ on: Bool, edge: Bool = false) {
        guard let visit = cropVisit else { return }
        visit.mode = .frame
        visit.preview = on
        visit.edge = on && edge
        renderer.cropGate = visit.edge ? visit.gate : nil
        renderer.cropResult = on
        // A restored print has pixels, but the picture mask lives only in
        // the engine. Develop the committed frame on demand to recover it.
        if visit.edge, visit.gate == nil, visit.printTask == nil {
            visit.printTask = Task { [weak self, weak visit] in
                guard let self, let visit, self.cropVisit === visit else { return }
                let sid = await self.ensureDeveloped()
                guard self.cropVisit === visit, !Task.isCancelled else { return }
                visit.printTask = nil
                if sid != nil, self.renderer.exposurePreviewMask != nil {
                    self.refreshCropGate()
                } else if visit.edge {
                    visit.message = L("Film preview unavailable", zh: "暂时无法预览片边")
                    self.previewCrop(false)
                }
            }
        }
    }

    func cropLineMode(_ mode: CropWorkspace.Tool) {
        guard let visit = cropVisit else { return }
        // Switching to a manual reference supersedes an automatic search.
        visit.analysisTask?.cancel()
        visit.analysisPrompt = nil
        let previous = visit.mode
        previewCrop(false)
        visit.mode = previous == mode ? .frame : mode
        visit.guides.removeAll()
        visit.message = nil
    }

    func finishCropLine(_ line: StraightenLine) {
        guard let visit = cropVisit else { return }
        if visit.mode == .ruler { visit.mode = .frame; return }
        guard visit.mode == .guides else { return }
        let size = sourceImageSize
        let map = editPerspective.map(in: size)
        func raw(_ p: CGPoint) -> CGPoint {
            let r = map.source(CGPoint(x: p.x * size.width, y: p.y * size.height))
            return CGPoint(x: r.x / size.width, y: r.y / size.height)
        }
        let a = raw(line.from), b = raw(line.to)
        guard hypot(b.x - a.x, b.y - a.y) > 0.05, [a,b].allSatisfy({
            (0...1).contains($0.x) && (0...1).contains($0.y)
        }) else {
            visit.message = L("Draw a longer line inside the photo", zh: "请在照片内画一条更长的线")
            return
        }
        visit.message = nil
        if visit.guides.count == 4 { visit.guides.removeAll() }
        visit.guides.append(.init(from: a, to: b))
    }

    func applyGuides() {
        guard let visit = cropVisit else { return }
        guard let result = CropAnalysis.guided(visit.guides, size: sourceImageSize, perspective: editPerspective) else {
            visit.message = L("Use two separated lines on parallel edges", zh: "请沿两条相距较远的平行边画线")
            return
        }
        visit.mode = .frame
        visit.guides.removeAll()
        visit.message = nil
        editPerspective = result.perspective
        geometry = geometry.straightened(to: result.angle, in: sourceImageSize)
    }

    func analyseCrop(levelOnly: Bool) {
        guard let url = selection, let visit = cropVisit, !visit.analysing else { return }
        let original = editPerspective, initial = geometry
        var settings = sidecar.renderDecode
        settings.perspective = RawPerspective()
        visit.mode = .frame
        visit.analysisPrompt = levelOnly
            ? L("Looking for the horizon…", zh: "正在识别地平线…")
            : L("Looking for edges to correct perspective…", zh: "正在识别可用于校正透视的边线…")
        visit.message = nil
        visit.analysisTask = Task { [weak self, weak visit, settings] in
            let result = await Self.detectCrop(url, settings: settings, perspective: original, levelOnly: levelOnly, turns: initial.quarterTurns)
            guard let self, let visit, self.cropVisit === visit, !Task.isCancelled else { return }
            visit.analysisPrompt = nil
            guard self.geometry == initial, self.editPerspective == original else { return }
            guard let result else {
                visit.message = levelOnly
                    ? L("No clear horizon. Use Draw line along a horizontal or vertical edge.",
                        zh: "没有找到清晰的地平线。可用「画线拉直」沿横边或竖边画一条线。")
                    : L("No reliable pair of edges. Use Guided to trace two edges that should be parallel.",
                        zh: "没有找到合适的边线。可用「引导校正」沿两条本应平行的边画线。")
                return
            }
            self.editPerspective = result.0
            self.geometry = initial.straightened(to: result.1, in: self.sourceImageSize)
        }
    }

    @concurrent private static func detectCrop(_ url: URL, settings: DecodeSettings, perspective: RawPerspective,
                                               levelOnly: Bool, turns: Int) async -> (RawPerspective, Double)? {
        guard let frame = try? ImageDecoder.decode(url, settings: settings, checkpoint: Task.checkCancellation) else { return nil }
        let scale = min(1, 1400 / max(frame.pixelSize.width, frame.pixelSize.height))
        let preview = frame.display.transformed(by: .init(scaleX: scale, y: scale))
        guard !Task.isCancelled, let cg = ImageDecoder.context.createCGImage(preview, from: preview.extent) else { return nil }
        if levelOnly {
            return CropAnalysis.straighten(cg, perspective: perspective, quarterTurns: turns).map { (perspective, $0) }
        }
        return CropAnalysis.automatic(cg, perspective: perspective).map { ($0.perspective, $0.angle) }
    }

    func nudgeCrop(dx: Int, dy: Int) {
        let size = sourceImageSize, g = geometry
        guard let visit = cropVisit, size.width > 0, size.height > 0 else { return }
        let edit = g.editSize(size)
        let sign: CGFloat = visit.preview || visit.locked ? -1 : 1
        let p = CGPoint(x: CGFloat(dx) * sign / edit.width, y: CGFloat(dy) * sign / edit.height)
        let a = g.sourcePoint(forEdit: .zero, pivot: cropPivot, imageSize: size)
        let b = g.sourcePoint(forEdit: p, pivot: cropPivot, imageSize: size)
        geometry = g.moved(by: CGSize(width: b.x - a.x, height: b.y - a.y), in: size)
    }

    func scaleCrop(by factor: CGFloat) {
        let g = geometry, size = sourceImageSize
        guard size.width > 0, size.height > 0, factor > 0 else { return }
        let w = g.crop.width / factor, h = g.crop.height / factor
        guard min(w * size.width, h * size.height) >= Geometry.minSide else { return }
        geometry = g.redrawn(as: CropRect(x: g.centre.x - w / 2, y: g.centre.y - h / 2,
                                           width: w, height: h), in: size)
    }
}
