// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

//  SettingsClipboard.swift — RFC-027: copying and syncing adjustments.
//
//  Groups are ticked **at copy time**: a clip is the source frame's settings
//  plus the groups it was taken with, and a paste writes exactly those.
//
//  A paste writes **settings, not solved numbers** (the user's decision,
//  2026-09-28). The target meters its own exposure, keeps its own camera
//  white balance under As Shot, and fits its own Scene Placement curve. The
//  source's fitted curve is never pasted: it is the source photograph's
//  histogram in absolute scene stops, and on a contrastier frame it was what
//  blew the print out.
//
//  `applied(to:)` is pure, Sidecar in and Sidecar out, so the whole meaning of
//  a paste is testable without a window, an engine or a file. `Session`
//  decides only how the result reaches a frame.

import Foundation

enum ClipboardGroup: String, CaseIterable, Codable, Sendable, Identifiable {
    /// The boxes the section shows. 遮罩 (the Tone Mask and local masks) is not
    /// offered while both are withdrawn (`FeatureFlags`): a box for settings
    /// that cannot be seen or changed would be a box that lies. The group stays
    /// in the model, so its fields keep their one owner.
    static let copyDefaults: Set<ClipboardGroup> = [.filmAndPaper, .exposure, .whiteBalance, .filmEffects,
                                                     .printEffects, .scenePlacement, .postDev]
    static var offered: [ClipboardGroup] {
        allCases.filter { $0 != .masks || FeatureFlags.masks || FeatureFlags.toneMask }
    }

    case filmAndPaper, exposure, whiteBalance, filmEffects, printEffects, scenePlacement, masks, postDev, perspective, rawInterpretation

    var id: String { rawValue }

    /// The stored fields this group owns, as prefixes of the encoded sidecar
    /// (`params.effects` owns every `params.effects.*`).
    ///
    /// **Every stored field has exactly one owner or a `notCopied` reason**,
    /// and `SettingsClipboardTests` enforces it by walking the model. A new
    /// field fails that test until someone decides which it is.
    var paths: [String] {
        switch self {
        case .filmAndPaper:
            ["noFilm", "params.filmStock", "params.printStock", "params.scanFilm", "params.digitalIntermediate",
             "params.extendedDynamicRange"]
        case .exposure:
            // The enlarger's brightness is the print's exposure (user, 2026-09-28).
            ["decode.manualInput.exposure", "decode.manualInput.contrast", "decode.manualInput.brightness",
             "decode.manualInput.highlights", "decode.manualInput.shadows", "decode.manualInput.saturation",
             "params.simulateCapture", "params.autoExposure", "params.autoExposureMethod", "params.exposureCompensationEV",
             "params.printBrightnessStops"]
        case .whiteBalance:
            // The enlarger's filters: in the darkroom, colour *is* the filter pack.
            ["decode.manualInput.balance", "decode.whiteBalance", "decode.temperature", "decode.tint", "decode.inputBalance",
             "params.yFilterShift", "params.mFilterShift"]
        case .filmEffects:
            // The film format sets the physical scale of grain and halation.
            ["params.filmFormatMM", "params.filmFrame", "params.filmSide", "params.sideLengthMM",
             "params.grainActive", "params.halationActive", "params.glareActive", "params.effects",
             "params.diffusion", "params.doubleExposure", "params.filmEdge.independentLetteringHalation", "params.filmEdge.slitFilmPerforations"]
        case .printEffects:
            // Pre-flash is gated by the Print Effects switch already.
            ["params.printEffects", "params.preflashExposure"]
        case .scenePlacement:
            ["params.sceneLatitude", "params.sceneCurve", "placementNeedsFit"]
        case .rawInterpretation:
            ["decode.rawInterpretation"]
        case .perspective:
            ["decode.perspective"]
        case .postDev:
            ["adjustments"]
        case .masks:
            ["params.contrastMask", "masks"]
        }
    }

    /// Stored fields no group owns, and why.
    static let notCopied: [String: String] = [
        "params.blueOverride": "Per-photo import policy, preserved on the destination.",
        "params.cropScaleOverride": "Per-photo import policy, preserved on the destination.",
        "decode.lensCorrection": "a property of the lens, not of the look",
        "geometry": "crop and framing belong to the photograph (PRD §7)",
        "paperBorder": "The final paper framing belongs to the photograph",
        "heldCrop": "the photograph's own crop, kept while Film Edge frames it",
        // Undecided (answer sheet F10 is open): whether Film Edge and Date Back
        // become a group of their own. Only the independent-lettering look is
        // copied with Film Effects; seeds, format and resolved text remain local.
        "params.filmEdge.active": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.format": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.view": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.gate": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.gateDepth": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.gateSampleDivisor": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.gateSeed": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.holes": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.cameraSeed": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.frameSeed": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.rollOffset": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.frameNumber": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.fog": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.leaks": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.edgeText": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.fNumber": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.framing": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.pair": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.filmEdge.seeded": "Film Edge: photograph-specific settings are not copied (F10)",
        "params.agingTextures": "Saved whole-frame aging texture belongs to the photograph",
        "params.lightLeaks": "Perforation light and its saved patterns belong to the photograph",
        "params.scratches": "Film-border wear belongs to the photograph, like Film Edge and Date Back",
        "params.dateBack": "Date Back: not copied until a group is decided (F10)",
        // A half-frame pair's second placement and which frame is which: they
        // belong to the piece's two frames, and a frame has neither.
        "params.sceneLatitudeOther": "a half-frame pair's other frame's placement",
        "params.placementIsRight": "which frame of a pair the placement is shown for",
        "params.pairSplit": "resolved from the pair's layout",
        "solvedEV": "a report of the meter, refilled by the target's own develop",
        "state": "whether the frame has been rendered",
        "source": "which file the sidecar belongs to",
        "schemaVersion": "the file format",
        "decoder": "the file format",
    ]

    @MainActor var title: String {
        switch self {
        case .filmAndPaper: L(.clipFilmAndPaper)
        case .exposure: L(.clipExposure)
        case .whiteBalance: L(.clipWhiteBalance)
        case .filmEffects: L(.clipFilmEffects)
        case .printEffects: L(.clipPrintEffects)
        case .scenePlacement: L(.clipScenePlacement)
        case .masks: L(.clipMasks)
        case .rawInterpretation: L("RAW Interpretation", zh: "RAW 解释")
        case .perspective: L("Perspective", zh: "透视校正")
        case .postDev: L("Post-Dev", zh: "后期调色")
        }
    }

    @MainActor var help: String {
        switch self {
        case .filmAndPaper: L(.clipFilmAndPaperHelp)
        case .exposure: L(.clipExposureHelp)
        case .whiteBalance: L(.clipWhiteBalanceHelp)
        case .filmEffects: L(.clipFilmEffectsHelp)
        case .printEffects: L(.clipPrintEffectsHelp)
        case .scenePlacement: L(.clipScenePlacementHelp)
        case .masks: L(.clipMasksHelp)
        case .rawInterpretation: L("Copy the RAW shadow interpretation to RAW targets only.", zh: "仅向 RAW 目标复制阴影解释版本。")
        case .perspective: L("Copy perspective and framing adjustments to single photos.", zh: "向单张照片复制透视、变形、缩放和位移设置。")
        case .postDev: L("Copy the complete post-print grade, including HSL, vibrance and channel mixing.", zh: "复制完整的成片后调色，包括 HSL、自然饱和度和通道混合。")
        }
    }
}

struct SettingsClip: Equatable, Sendable {
    var groups: Set<ClipboardGroup>
    /// The source frame's settings when it was copied.
    var settings: Sidecar
    /// The source frame's file name, for the section's "what is held" line.
    var sourceName: String

    /// `target` with this clip's groups written into it, and nothing else.
    func applied(to target: Sidecar, perspectiveAllowed: Bool = true, rawAllowed: Bool? = nil) -> Sidecar {
        var out = target
        let s = settings
        if (rawAllowed ?? perspectiveAllowed) && groups.contains(.rawInterpretation) {
            out.decode.rawInterpretation = s.decode.rawInterpretation
        }
        if perspectiveAllowed && groups.contains(.perspective) { out.decode.perspective = s.decode.perspective }
        if groups.contains(.postDev) { out.adjustments = s.adjustments }
        if groups.contains(.filmAndPaper) {
            out.noFilm = false
            out.params.filmStock = s.params.filmStock
            out.params.printStock = s.params.printStock
            out.params.scanFilm = s.params.scanFilm
            out.params.digitalIntermediate = s.params.digitalIntermediate
            out.params.extendedDynamicRange = s.params.extendedDynamicRange
        }
        if groups.contains(.exposure) {
            let meterChanged = out.params.simulateCapture != s.params.simulateCapture
                || out.params.autoExposure != s.params.autoExposure
                || out.params.autoExposureMethod != s.params.autoExposureMethod
            let balance = out.decode.manualInput.balance
            out.decode.manualInput = s.decode.manualInput
            out.decode.manualInput.balance = balance
            out.params.simulateCapture = s.params.simulateCapture
            out.params.autoExposure = s.params.autoExposure
            out.params.autoExposureMethod = s.params.autoExposureMethod
            out.params.exposureCompensationEV = s.params.exposureCompensationEV
            out.params.printBrightnessStops = s.params.printBrightnessStops
            // The target's report is of the target's old meter. Nil until its
            // develop, or `retargetSolvedEV`, measures the new one.
            if meterChanged { out.solvedEV = nil }
        }
        if groups.contains(.whiteBalance) {
            out.decode.whiteBalance = s.decode.whiteBalance
            out.decode.manualInput.balance = s.decode.manualInput.balance
            out.decode.inputBalance = s.decode.inputBalance
            // As Shot is the *target's* camera: its numbers are its own, and
            // the source's Kelvin must not come with the word.
            if s.decode.whiteBalance != .asShot {
                out.decode.temperature = s.decode.temperature
                out.decode.tint = s.decode.tint
            }
            out.params.yFilterShift = s.params.yFilterShift
            out.params.mFilterShift = s.params.mFilterShift
        }
        if groups.contains(.filmEffects) {
            // `filmFormatMM` is derived from these and the target's aspect;
            // the session re-derives it (`recomputeFilmFormat`), and so does
            // the next decode.
            out.params.filmFormatMM = s.params.filmFormatMM
            out.params.filmFrame = s.params.filmFrame
            out.params.filmSide = s.params.filmSide
            out.params.sideLengthMM = s.params.sideLengthMM
            out.params.grainActive = s.params.grainActive
            out.params.halationActive = s.params.halationActive
            out.params.glareActive = s.params.glareActive
            out.params.effects = s.params.effects
            out.params.diffusion = s.params.diffusion
            out.params.doubleExposure = s.params.doubleExposure
            out.params.filmEdge.slitFilmPerforations = s.params.filmEdge.slitFilmPerforations
            out.params.filmEdge.independentLetteringHalation = s.params.filmEdge.independentLetteringHalation
        }
        if groups.contains(.printEffects) {
            out.params.printEffects = s.params.printEffects
            out.params.preflashExposure = s.params.preflashExposure
        }
        if groups.contains(.scenePlacement) {
            // The intent and the Fit's inputs; the curve stays the identity
            // until the target's own Fit lands (`resolvePendingPlacement`).
            let from = s.params.sceneLatitude
            var to = SceneLatitudeSettings()
            to.highlightPullBack = from.highlightPullBack
            to.shadowPullBack = from.shadowPullBack
            to.highlightPercentile = from.highlightPercentile
            to.shadowPercentile = from.shadowPercentile
            to.rolloff = from.rolloff
            to.maxLift = from.maxLift
            to.norm = from.norm
            out.params.sceneCurve = s.params.sceneCurve
            out.params.sceneLatitude = to
            out.placementNeedsFit = to.highlightPullBack > 0 || to.shadowPullBack > 0
        }
        if groups.contains(.masks) {
            out.params.contrastMask = s.params.contrastMask
            out.masks = s.masks
        }
        return out
    }
}

// Shared order for the inspector and the preset editor. Only PresetItem IDs are persisted.
enum PresetSection: String, CaseIterable, Identifiable {
    case mode, manualInput, inputLatitude, filmFormat, scenePlacement, sceneCurve
    case film, print, grain, enlarger
    case wb2, exposure2, hsl, channelMixer, curve, colorbalance
    case diffusion, doubleExposure, filmEdge, paperBorder, lightLeaks, dateBack, scratches
    case perspective
    var id: Self { self }

    var tab: ParametersTab {
        switch self {
        case .mode, .manualInput, .inputLatitude, .filmFormat, .scenePlacement, .sceneCurve: .preDev
        case .perspective: .crop
        case .film, .print, .grain, .enlarger: .film
        case .wb2, .exposure2, .hsl, .channelMixer, .curve, .colorbalance: .postDev
        case .diffusion, .doubleExposure, .filmEdge, .paperBorder, .lightLeaks, .dateBack, .scratches: .effects
        }
    }

    @MainActor var title: String {
        switch self {
        case .mode: L("Simulate capture", zh: "模拟拍摄")
        case .manualInput: L("Adjust input manually", zh: "手动调整输入")
        case .inputLatitude: L("Input & Latitude", zh: "输入与宽容度")
        case .perspective: L("Perspective", zh: "透视校正")
        case .filmFormat: L(.filmFormat)
        case .scenePlacement: L(.sectionScenePlacement)
        case .sceneCurve: L("Scene Curve", zh: "场景曲线")
        case .film: L(.sectionFilm)
        case .print: L("Paper", zh: "相纸")
        case .grain: L(.filmGrain)
        case .enlarger: L(.sectionEnlarger)
        case .wb2: L(.sectionWhiteBalance)
        case .exposure2: L(.sectionExposure)
        case .hsl: "HSL"
        case .channelMixer: L("Channel Mixer", zh: "通道混合器")
        case .curve: L(.sectionCurve)
        case .colorbalance: L(.sectionColorBalance)
        case .diffusion: L("Diffusion Filter", zh: "柔光镜")
        case .doubleExposure: L("Double Exposure", zh: "双重曝光")
        case .filmEdge: L(.sectionFilmEdge)
        case .paperBorder: L("Paper Border", zh: "相纸边框")
        case .lightLeaks: L("Light Leaks", zh: "漏光")
        case .dateBack: L(.sectionDateBack)
        case .scratches: L("Scratches & Dust", zh: "划痕与灰尘")
        }
    }

    var items: [PresetItem] {
        switch self {
        case .mode: [.mode]
        case .manualInput: [.inputExposure, .inputContrast, .inputBrightness, .inputHighlights, .inputShadows, .warmth, .tint, .inputSaturation]
        case .inputLatitude: [.meter, .filmEV, .captureWB, .rawInput, .rawWB, .lensCorrection]
        case .perspective: [.perspective]
        case .filmFormat: [.format, .halation, .scatter, .couplers, .glare]
        case .scenePlacement: [.placement]
        case .sceneCurve: [.sceneCurve]
        case .film: [.film]
        case .print: [.paper, .scan, .printSwitch, .preflash, .edr]
        case .grain: [.grain]
        case .enlarger: [.printLight, .filters]
        case .wb2: [.wb, .split]
        case .exposure2: [.exposure, .contrast, .brightness, .saturation, .vibrance, .clarity, .texture, .highlights, .shadows, .blackPoint, .whitePoint, .vignette]
        case .hsl: [.hsl, .pointColor]
        case .channelMixer: [.channelMixer]
        case .curve: [.curves]
        case .colorbalance: [.wheels]
        case .diffusion: [.diffusion]
        case .doubleExposure: [.second]
        case .filmEdge: [.edge, .edgeDetails]
        case .paperBorder: [.paperBorder]
        case .lightLeaks: [.leaks]
        case .dateBack: [.dateBack]
        case .scratches: [.scratches, .aging]
        }
    }
}

extension ParametersTab {
    var presetSections: [PresetSection] { PresetSection.allCases.filter { $0.tab == self } }
    var presetItems: [PresetItem] {
        (self == .postDev ? [PresetItem.gradeSwitch] : []) + presetSections.flatMap(\.items)
    }
}

enum PresetItem: String, Codable, CaseIterable, Identifiable {
    case film, paper, scan, edr
    case format, grain, halation, scatter, couplers
    case printLight, filters, printSwitch, preflash, glare
    case gradeSwitch, wb, split, exposure, contrast, brightness, highlights, shadows, blackPoint, whitePoint, saturation, vibrance, clarity, texture, vignette, hsl, pointColor, channelMixer, curves, wheels
    case diffusion, edge, edgeDetails, leaks, aging, scratches, second
    case mode, meter, filmEV
    case inputExposure, inputContrast, inputBrightness, inputHighlights, inputShadows, inputSaturation
    case warmth, tint, captureWB, rawWB
    case placement, sceneCurve, perspective, paperBorder, dateBack, rawInput, lensCorrection
    var id: Self { self }

    // The physical format and its optical effects still belong to the film look.
    static let style = Set(ParametersTab.film.presetItems + ParametersTab.postDev.presetItems
                           + PresetSection.filmFormat.items)
    // A linked source file always requires an explicit choice.
    static let full = Set(allCases).subtracting([.second])

    @MainActor var title: String {
        switch self {
        case .perspective: PresetSection.perspective.title
        case .paperBorder: PresetSection.paperBorder.title
        case .dateBack: PresetSection.dateBack.title
        case .rawInput: L("RAW Input", zh: "RAW 输入")
        case .lensCorrection: L(.cameraLensCorrection)
        case .film: L("Film stock", zh: "胶片型号")
        case .paper: L("Paper stock", zh: "相纸型号")
        case .scan: L("Scan & digital intermediate", zh: "扫描与数字中间片")
        case .edr: L(.printEDR)
        case .format: L(.filmFormatSize)
        case .grain: L("Grain", zh: "颗粒")
        case .halation: L(.filmHalation)
        case .scatter: L(.filmScatterStrength)
        case .couplers: L(.filmCouplers)
        case .printLight: L("Brightness", zh: "亮度")
        case .filters: L("Y / M filters", zh: "黄 / 品红滤色")
        case .printSwitch: L(.printEffects)
        case .preflash: L("Pre-flash", zh: "预曝光")
        case .glare: L(.filmGlare)
        case .gradeSwitch: L("Grade switch", zh: "调色总开关")
        case .wb: L("All", zh: "整体")
        case .split: L("Split balance", zh: "分区白平衡")
        case .exposure: L("Exposure", zh: "曝光")
        case .contrast: L("Contrast", zh: "对比度")
        case .brightness: L("Brightness", zh: "亮度")
        case .highlights: L("Highlights", zh: "高光")
        case .shadows: L("Shadows", zh: "阴影")
        case .blackPoint: L("Black point", zh: "黑场")
        case .whitePoint: L("White point", zh: "白场")
        case .saturation: L("Saturation", zh: "饱和度")
        case .vibrance: L("Vibrance", zh: "自然饱和度")
        case .clarity: L("Clarity", zh: "清晰度")
        case .texture: L("Texture", zh: "纹理")
        case .vignette: L("Vignette", zh: "暗角")
        case .hsl: L("HSL", zh: "八色调色")
        case .pointColor: L("Point color", zh: "选点调色")
        case .channelMixer: L("Channel mixer", zh: "通道混合")
        case .curves: L("Curves", zh: "曲线")
        case .wheels: L("Color wheels", zh: "色彩平衡")
        case .diffusion: L("Diffusion", zh: "柔光镜")
        case .edge: L("Film edge", zh: "片边")
        case .edgeDetails: L("Lettering & perforations", zh: "边字光晕与齿孔")
        case .leaks: L("Light leaks", zh: "漏光")
        case .aging: L("Aging textures", zh: "做旧纹理")
        case .scratches: L("Scratches", zh: "划痕")
        case .second: L("Second exposure file", zh: "双重曝光的第二张照片")
        case .mode: L("Capture switch", zh: "模拟拍摄开关")
        case .meter: L("Metering", zh: "测光方式")
        case .filmEV: L("Film exposure", zh: "胶片曝光")
        case .inputExposure: L("Exposure (EV)", zh: "曝光 (EV)")
        case .inputContrast: L("Contrast", zh: "对比度")
        case .inputBrightness: L("Brightness", zh: "亮度")
        case .inputHighlights: L("Highlights", zh: "高光")
        case .inputShadows: L("Shadows", zh: "阴影")
        case .inputSaturation: L("Saturation", zh: "饱和度")
        case .warmth: L("Warmth", zh: "冷暖")
        case .tint: L("Tint", zh: "色调")
        case .captureWB: L("Input white balance", zh: "输入白平衡")
        case .rawWB: L("RAW white balance", zh: "RAW 白平衡")
        case .placement: L("Scene placement", zh: "场景置位")
        case .sceneCurve: L("Scene curve", zh: "显影前曲线")
        }
    }
}

/// Presets carry a reusable look. Frame-specific crop, borders, stamps and wear
/// stay with the target, using the same transfer rules as Copy Adjustments.
struct DevelopPreset: Identifiable, Codable {
    static let previewLongEdge = 800
    var id: UUID
    var name: String
    var settings: Sidecar
    var category: String?
    var favorite: Bool?
    // nil is a pre-scope preset. Decoding must never inject today's defaults.
    var items: Set<PresetItem>?
    var includedGroups: Set<ClipboardGroup>?
    var includesEffects: Bool?
    var includesSecondPhoto: Bool?

    static let groups: Set<ClipboardGroup> = [.filmAndPaper, .exposure, .whiteBalance, .filmEffects,
                                              .printEffects, .scenePlacement, .postDev]
    var clip: SettingsClip {
        // The live and offline paste paths use these flags for render side effects.
        var selected = includedGroups ?? Self.groups
        if let items {
            selected = []
            if !items.isDisjoint(with: [.film, .paper, .scan]) { selected.insert(.filmAndPaper) }
            if items.contains(.format) { selected.insert(.filmEffects) }
            if !items.isDisjoint(with: [.mode, .meter]) { selected.insert(.exposure) }
        }
        return SettingsClip(groups: selected, settings: settings, sourceName: name)
    }

    init(name: String, source: Sidecar, items: Set<PresetItem>? = PresetItem.style) {
        id = UUID()
        self.name = name
        settings = source
        self.items = items
    }

    func applied(to target: Sidecar, perspectiveAllowed: Bool = true, rawAllowed: Bool? = nil) -> Sidecar {
        if let items {
            return applyItems(items, to: target, perspectiveAllowed: perspectiveAllowed,
                              rawAllowed: rawAllowed ?? perspectiveAllowed)
        }
        var result = clip.applied(to: target, perspectiveAllowed: perspectiveAllowed, rawAllowed: rawAllowed)
        if includesEffects == false { result.params.diffusion = target.params.diffusion }
        if includesEffects == true {
            result.params.diffusion = settings.params.diffusion
            result.params.lightLeaks = settings.params.lightLeaks
            result.params.agingTextures = settings.params.agingTextures
            result.params.scratches = settings.params.scratches
            result.params.filmEdge = edgeForTarget(target)
        }
        // Old presets retain their saved scope; new ones explicitly decide whether a second photo travels.
        if let include = includesSecondPhoto {
            result.params.doubleExposure = include ? settings.params.doubleExposure : target.params.doubleExposure
        }
        return result
    }
}

extension DevelopPreset {
    /// Old presets retain the original application path. This projection is
    /// only for showing their scope and starting an explicit edit.
    var selectedItems: Set<PresetItem> {
        if let items { return items }
        let groups = includedGroups ?? Self.groups
        var result: Set<PresetItem> = []
        if groups.contains(.filmAndPaper) { result.formUnion([.film, .paper, .scan, .edr]) }
        if groups.contains(.postDev) { result.formUnion(ParametersTab.postDev.presetItems) }
        if groups.contains(.filmEffects) {
            result.formUnion([.format, .grain, .halation, .scatter, .couplers])
            result.formUnion([.edgeDetails, .glare])
        }
        if groups.contains(.printEffects) { result.formUnion([.preflash, .printSwitch]) }
        if groups.contains(.exposure) {
            result.formUnion([.mode, .meter, .filmEV])
            result.formUnion([.inputExposure, .inputContrast, .inputBrightness, .inputHighlights, .inputShadows, .inputSaturation])
            result.insert(.printLight)
        }
        if groups.contains(.whiteBalance) {
            result.formUnion([.warmth, .tint, .captureWB, .rawWB])
            result.insert(.filters)
        }
        if groups.contains(.scenePlacement) { result.formUnion([.placement, .sceneCurve]) }
        if groups.contains(.perspective) { result.insert(.perspective) }
        if groups.contains(.rawInterpretation) { result.insert(.rawInput) }
        if includesEffects == true {
            result.formUnion([.diffusion, .edge, .edgeDetails, .leaks, .aging, .scratches])
        } else if includesEffects == nil && groups.contains(.filmEffects) {
            result.insert(.diffusion)
        }
        if includesSecondPhoto ?? groups.contains(.filmEffects) { result.insert(.second) }
        return result
    }

    var transfersEdge: Bool { items?.contains(.edge) ?? (includesEffects == true) }

    private func edgeForTarget(_ target: Sidecar) -> FilmEdgeSettings {
        var edge = settings.params.filmEdge
        let own = target.params.filmEdge
        edge.cameraSeed = own.cameraSeed
        edge.frameSeed = own.frameSeed
        edge.rollOffset = own.rollOffset
        edge.gateSeed = own.gateSeed
        edge.gateSampleDivisor = own.gateSampleDivisor
        edge.frameNumber = own.frameNumber
        edge.edgeText = own.edgeText
        edge.framing = own.framing
        edge.pair = own.pair
        return edge
    }

    private func applyItems(_ items: Set<PresetItem>, to target: Sidecar, perspectiveAllowed: Bool, rawAllowed: Bool) -> Sidecar {
        let s = settings
        var out = target
        // Apply framing first so a simultaneous edge-off item cannot hide
        // the held crop before the paper border restores it.
        if items.contains(.paperBorder) { out.paperBorder = s.paperBorder }
        for item in items {
            switch item {
            case .perspective:
                if perspectiveAllowed { out.decode.perspective = s.decode.perspective }
            case .rawInput:
                if rawAllowed { out.decode.rawInterpretation = s.decode.rawInterpretation }
            case .lensCorrection:
                if rawAllowed { out.decode.lensCorrection = s.decode.lensCorrection }
            case .paperBorder: break
            case .dateBack:
                // Resolved EXIF and frame geometry belong to the destination.
                var date = s.params.dateBack
                let own = target.params.dateBack
                date.text = own.text
                date.textB = own.textB
                date.dataText = own.dataText
                date.camera = own.camera
                date.framing = own.framing
                date.frameScale = own.frameScale
                out.params.dateBack = date
            case .film:
                out.params.filmStock = s.params.filmStock
            case .paper:
                out.params.printStock = s.params.printStock
            case .scan:
                out.params.scanFilm = s.params.scanFilm
                out.params.digitalIntermediate = s.params.digitalIntermediate
            case .edr:
                out.params.extendedDynamicRange = s.params.extendedDynamicRange
            case .format:
                out.params.filmFormatMM = s.params.filmFormatMM
                out.params.filmFrame = s.params.filmFrame
                out.params.filmSide = s.params.filmSide
                out.params.sideLengthMM = s.params.sideLengthMM
            case .grain:
                out.params.grainActive = s.params.grainActive
                out.params.effects.grain = s.params.effects.grain
                out.params.effects.grainLayered = s.params.effects.grainLayered
                out.params.effects.grainParticleAreaUM2 = s.params.effects.grainParticleAreaUM2
                out.params.effects.grainBlur = s.params.effects.grainBlur
            case .halation:
                out.params.halationActive = s.params.halationActive
                out.params.effects.halation = s.params.effects.halation
                out.params.effects.antihalationRemoved = s.params.effects.antihalationRemoved
                out.params.effects.highlightBoost = s.params.effects.highlightBoost
                out.params.effects.highlightHeadroom = s.params.effects.highlightHeadroom
            case .scatter:
                out.params.effects.scatter = s.params.effects.scatter
            case .couplers:
                out.params.effects.couplersActive = s.params.effects.couplersActive
                out.params.effects.couplers = s.params.effects.couplers
            case .printLight:
                out.params.printBrightnessStops = s.params.printBrightnessStops
            case .filters:
                out.params.yFilterShift = s.params.yFilterShift
                out.params.mFilterShift = s.params.mFilterShift
            case .printSwitch:
                out.params.printEffects = s.params.printEffects
            case .preflash:
                out.params.preflashExposure = s.params.preflashExposure
            case .glare:
                out.params.glareActive = s.params.glareActive
                out.params.effects.glare = s.params.effects.glare
            case .gradeSwitch:
                out.adjustments.enabled = s.adjustments.enabled
            case .wb:
                out.adjustments.temperature = s.adjustments.temperature
                out.adjustments.tint = s.adjustments.tint
            case .split:
                out.adjustments.shadowBalance = s.adjustments.shadowBalance
                out.adjustments.highlightBalance = s.adjustments.highlightBalance
            case .exposure:
                out.adjustments.exposure = s.adjustments.exposure
            case .contrast:
                out.adjustments.contrast = s.adjustments.contrast
            case .brightness:
                out.adjustments.brightness = s.adjustments.brightness
            case .highlights:
                out.adjustments.highlights = s.adjustments.highlights
            case .shadows:
                out.adjustments.shadows = s.adjustments.shadows
            case .blackPoint:
                out.adjustments.blackPoint = s.adjustments.blackPoint
            case .whitePoint:
                out.adjustments.whitePoint = s.adjustments.whitePoint
            case .saturation:
                out.adjustments.saturation = s.adjustments.saturation
            case .vibrance:
                out.adjustments.vibrance = s.adjustments.vibrance
            case .clarity:
                out.adjustments.clarity = s.adjustments.clarity
            case .texture:
                out.adjustments.texture = s.adjustments.texture
            case .vignette:
                out.adjustments.vignette = s.adjustments.vignette
            case .hsl:
                out.adjustments.hsl = s.adjustments.hsl
            case .pointColor:
                out.adjustments.pointColor = s.adjustments.pointColor
            case .channelMixer:
                out.adjustments.channelMixer = s.adjustments.channelMixer
            case .curves:
                out.adjustments.curves = s.adjustments.curves
            case .wheels:
                out.adjustments.colorBalance = s.adjustments.colorBalance
                out.adjustments.colorBalanceAmount = s.adjustments.colorBalanceAmount
            case .diffusion:
                out.params.diffusion = s.params.diffusion
            case .edge:
                out.params.filmEdge = edgeForTarget(target)
            case .edgeDetails:
                out.params.filmEdge.independentLetteringHalation = s.params.filmEdge.independentLetteringHalation
                out.params.filmEdge.slitFilmPerforations = s.params.filmEdge.slitFilmPerforations
            case .leaks:
                out.params.lightLeaks = s.params.lightLeaks
            case .aging:
                out.params.agingTextures = s.params.agingTextures
            case .scratches:
                out.params.scratches = s.params.scratches
            case .second:
                out.params.doubleExposure = s.params.doubleExposure
            case .mode:
                out.params.simulateCapture = s.params.simulateCapture
            case .meter:
                out.params.autoExposure = s.params.autoExposure
                out.params.autoExposureMethod = s.params.autoExposureMethod
            case .filmEV:
                out.params.exposureCompensationEV = s.params.exposureCompensationEV
            case .inputExposure:
                out.decode.manualInput.exposure = s.decode.manualInput.exposure
            case .inputContrast:
                out.decode.manualInput.contrast = s.decode.manualInput.contrast
            case .inputBrightness:
                out.decode.manualInput.brightness = s.decode.manualInput.brightness
            case .inputHighlights:
                out.decode.manualInput.highlights = s.decode.manualInput.highlights
            case .inputShadows:
                out.decode.manualInput.shadows = s.decode.manualInput.shadows
            case .inputSaturation:
                out.decode.manualInput.saturation = s.decode.manualInput.saturation
            case .warmth:
                out.decode.manualInput.balance.warmth = s.decode.manualInput.balance.warmth
            case .tint:
                out.decode.manualInput.balance.tint = s.decode.manualInput.balance.tint
            case .captureWB:
                out.decode.inputBalance = s.decode.inputBalance
            case .rawWB:
                out.decode.whiteBalance = s.decode.whiteBalance
                if s.decode.whiteBalance != .asShot {
                    out.decode.temperature = s.decode.temperature
                    out.decode.tint = s.decode.tint
                }
            case .placement:
                var placement = SettingsClip(groups: [.scenePlacement], settings: s, sourceName: name).applied(to: out)
                placement.params.sceneCurve = out.params.sceneCurve
                out = placement
            case .sceneCurve:
                out.params.sceneCurve = s.params.sceneCurve
            }
        }
        if items.contains(.edge) && !items.contains(.edgeDetails) {
            out.params.filmEdge.independentLetteringHalation = target.params.filmEdge.independentLetteringHalation
            out.params.filmEdge.slitFilmPerforations = target.params.filmEdge.slitFilmPerforations
        }
        if items.contains(.film) || items.contains(.paper) {
            out.noFilm = false
            let catalog = StockCatalog.shared
            let film = out.params.filmStock
            if !catalog.canPrint(film: film, on: out.params.printStock) {
                out.params.printStock = items.contains(.film)
                    ? (catalog.stock(film)?.targetPrint ?? s.params.printStock) : target.params.printStock
            }
        }
        if (items.contains(.film) || items.contains(.scan)),
           StockCatalog.shared.stock(out.params.filmStock)?.isPositive == true {
            out.params.scanFilm = true
            out.params.digitalIntermediate = false
        }
        if out.params.simulateCapture != target.params.simulateCapture ||
            out.params.autoExposure != target.params.autoExposure ||
            out.params.autoExposureMethod != target.params.autoExposureMethod {
            out.solvedEV = nil
        }
        return out
    }
}
