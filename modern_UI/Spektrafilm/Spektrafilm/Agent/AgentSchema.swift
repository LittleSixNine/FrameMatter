// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

//  AgentSchema.swift — the edit document an agent reads and patches (RFC-026 §3).
//
//  The document is the sidecar's four editable sections, `params`,
//  `adjustments`, `geometry` and `decode`, under their Codable names, and an
//  edit is a JSON merge patch over it. This file is the one table of what a
//  field means, what range the interface allows and whether it can be written
//  at all; `AgentSchemaTests` holds it to every stored field of the model, so
//  a field added to `FilmParams` without a row here fails the suite rather
//  than being silently out of an agent's reach.
//
//  **The ranges are the interface's, not the wire's.** Parity means an agent
//  can do what a person can, and a person cannot drag Exp. Comp. to +8 or the
//  couplers past 1.5 (trap 22). A value outside is refused, not clamped: an
//  agent that asked for +6 EV should hear that it did not get it.

import CoreGraphics
import Foundation

/// Why an agent call did not do what it asked. `refused` is the caller's to
/// fix (a value out of range, access switched off) and exits 2; `failed` is
/// ours (a decode or a render that went wrong) and exits 1.
enum AgentError: Error, CustomStringConvertible, Equatable {
    case refused(String)
    case failed(String)

    var description: String {
        switch self {
        case .refused(let s), .failed(let s): s
        }
    }
    var exitCode: Int32 {
        switch self {
        case .refused: 2
        case .failed: 1
        }
    }
}

struct AgentField: Sendable {
    enum Kind: Sendable {
        case number(ClosedRange<Double>)
        case integer(ClosedRange<Int>)
        case bool
        case choice([String])
        /// A stock id from the catalogue, of this stage.
        case film, paper
        /// A curve: `[[x, y], …]`, x ascending from 0 to 1, y in 0…1.
        case points
        case pointColor
        /// `[width, height]`, normalised.
        case size
    }

    let path: String
    let kind: Kind
    let doc: String
    /// Why it cannot be written, or nil when it can.
    let readOnly: String?

    init(_ path: String, _ kind: Kind, _ doc: String, readOnly: String? = nil) {
        self.path = path; self.kind = kind; self.doc = doc; self.readOnly = readOnly
    }

    /// The row as `schema` prints it.
    @MainActor
    var json: JSONValue {
        var o: [String: JSONValue] = ["path": .string(path), "doc": .string(doc)]
        switch kind {
        case .number(let r):
            o["type"] = "number"; o["min"] = .number(r.lowerBound); o["max"] = .number(r.upperBound)
        case .integer(let r):
            o["type"] = "integer"; o["min"] = .number(Double(r.lowerBound)); o["max"] = .number(Double(r.upperBound))
        case .bool: o["type"] = "boolean"
        case .choice(let c): o["type"] = "string"; o["enum"] = .array(c.map(JSONValue.string))
        case .film:
            o["type"] = "string"
            o["enum"] = .array(StockCatalog.shared.films.map { .string($0.id) })
        case .paper:
            o["type"] = "string"
            o["enum"] = .array(StockCatalog.shared.papers.map { .string($0.id) })
        case .pointColor: o["type"] = "pointColor"
        case .points: o["type"] = "points"
        case .size: o["type"] = "size"
        }
        if let readOnly { o["readOnly"] = .string(readOnly) }
        return .object(o)
    }
}

enum AgentSchema {
    static let sections = ["params", "adjustments", "geometry", "decode"]

    private static let viaPlace = "Scene Placement goes through the engine's Fit: use `place` / place_scene."

    static let fields: [AgentField] = {
        var f: [AgentField] = [
            // --- params: Layer 1, the engine's ---
            .init("params.filmStock", .film, "The negative (or slide) film. A slide film is scanned, not printed."),
            .init("params.printStock", .paper, "The paper. Refused while the film is a slide film."),
            .init("params.exposureCompensationEV", .number(-4...4), "Film Exposure, stops, added to the meter."),
            .init("params.autoExposureMethod", .choice(ExposureMethod.allCases.map(\.rawValue)),
                  "The meter's intent while autoExposure is on."),
            .init("params.blueOverride", .bool, "Optional per-photo digital intermediate blue correction.",
                  readOnly: "Captured at import. Legacy photos follow their original preference."),
            .init("params.cropScaleOverride", .bool, "Optional per-photo crop effect scaling.",
                  readOnly: "Captured at import. Legacy photos follow their original preference."),
            .init("params.simulateCapture", .bool, "Enable pre-film metering, exposure compensation, scene placement and scene curve. Off passes the decoded exposure through."),
            .init("params.autoExposure", .bool, "Metering. Off is the Custom method: Film Exposure alone, from the linearized frame."),
            .init("params.filmFormatMM", .number(4...200), "The frame's long edge on the wire.",
                  readOnly: "Derived from filmFrame, filmSide, sideLengthMM and the photograph's aspect."),
            .init("params.filmFrame", .choice(FilmFrame.all.map(\.id)), "Film Type: sets the grain, halation and diffusion scale."),
            .init("params.filmSide", .choice(FilmSide.allCases.map(\.rawValue)), "Which side sideLengthMM measures."),
            .init("params.sideLengthMM", .number(1...500), "Side Length. Setting it makes filmFrame Custom, as typing it does."),
            .init("params.grainActive", .bool, "Grain."),
            .init("params.halationActive", .bool, "Halation."),
            .init("params.printBrightnessStops", .number(-3...3), "Enlarger exposure, stops; positive prints brighter."),
            .init("params.yFilterShift", .number(-1...1), "Enlarger yellow filter offset from the solved neutral (yellow ↔ blue)."),
            .init("params.mFilterShift", .number(-1...1), "Enlarger magenta filter offset from the solved neutral (magenta ↔ green)."),
            .init("params.glareActive", .bool, "The print's veiling glare."),
            .init("params.scanFilm", .bool, "No print: scan the developed film. Always true for a slide film."),
            .init("params.digitalIntermediate", .bool, "Digital Intermediate (RFC-028): the negative de-masked and reversed on its own neutral curve, as Cineon log, in place of the paper. Scene Placement does not apply to it. Ignored while scanFilm and for a slide film."),
            .init("params.extendedDynamicRange", .bool, "Keep the print's extended range (ignored while scanFilm or digitalIntermediate)."),
            .init("params.preflashExposure", .number(0...0.03), "Pre-flash, as a fraction of the light through clear base."),
            .init("params.printEffects", .bool, "Off keeps only the paper's colour transform: no glare or pre-flash."),
            .init("params.contrastMask.active", .bool, "Tone Mask (RFC-024)."),
            .init("params.contrastMask.highlights", .number(0...3), "Tone Mask: stops the print's highlights are raised."),
            .init("params.contrastMask.shadows", .number(0...3), "Tone Mask: stops the print's shadows are lowered."),
            .init("params.contrastMask.core", .number(0...3), "Tone Mask: half-width of the untouched core, stops."),
            .init("params.contrastMask.scale", .number(ContrastMaskSettings.scaleRange), "Tone Mask radius, fraction of the long edge."),
            .init("params.contrastMask.scheme", .choice(["gaussian"]), "The mask's extractor.",
                  readOnly: "gaussian is the only product scheme."),
            .init("params.effects.grain", .number(EffectStrengths.grainRange), "Grain strength, × the film's own."),
            .init("params.effects.grainLayered", .bool, "Three-sub-layer grain model."),
            .init("params.effects.grainParticleAreaUM2", .number(EffectStrengths.grainParticleAreaRange), "Spektrafilm particle area in µm²; changes size and grain statistics."),
            .init("params.effects.grainBlur", .number(EffectStrengths.grainBlurRange), "Spektrafilm grain-stage Gaussian sigma in pixels; also softens density detail."),
            .init("params.effects.halation", .number(EffectStrengths.halationRange), "Halation strength, × the film's own."),
            .init("params.effects.antihalationRemoved", .bool, "The film without its anti-halation layer (a cine negative with the remjet removed)."),
            .init("params.effects.highlightBoost", .number(EffectStrengths.highlightBoostRange), "Stops added to the highlights before the halo is drawn; 0 is off."),
            .init("params.effects.highlightHeadroom", .number(EffectStrengths.highlightHeadroomRange), "On a film with no anti-halation layer (CineStill 800T): stops a clipped highlight is taken to have been above what the camera recorded; 0 is the recorded frame. Other films ignore it."),
            .init("params.effects.scatter", .number(EffectStrengths.scatterRange), "In-emulsion scatter weight."),
            .init("params.effects.couplersActive", .bool, "DIR couplers."),
            .init("params.effects.couplers", .number(EffectStrengths.couplersRange), "DIR coupler strength."),
            .init("params.effects.glare", .number(EffectStrengths.glareRange), "Glare strength, × the paper's own."),
        ]
        // RFC-032's film edge and RFC-031's date back (API-SPEC §13). Shoot
        // layer: every edit re-develops. What the session resolves for the
        // engine is listed and cannot be written.
        let resolved = "Resolved by the app from the frame, its EXIF and its stock."
        f += [
            .init("params.filmEdge.independentLetteringHalation", .bool, "Opt-in independent factory-lettering exposure and halation. Off preserves the original optical path. Dates remain in the scene path."),
            .init("params.diffusion.active", .bool, "Enable the camera diffusion filter."),
            .init("params.diffusion.family", .choice(["black_pro_mist", "pro_mist", "glimmerglass", "cinebloom"]), "Diffusion filter family."),
            .init("params.diffusion.strength", .number(0...1), "Diffusion strength."),
            .init("params.diffusion.scale", .number(0.25...4), "Diffusion spatial scale."),
            .init("params.doubleExposure.path", .choice([]), "The second photo selected in the file chooser.", readOnly: "Choose the second photograph in the Double Exposure panel."),
            .init("params.doubleExposure.active", .bool, "Enable the second linear exposure."),
            .init("params.doubleExposure.balance", .number(0.1...0.9), "Second exposure share of the combined light."),
            .init("params.doubleExposure.scale", .number(1...4), "Second exposure scale."),
            .init("params.doubleExposure.x", .number(-1...1), "Horizontal placement."),
            .init("params.doubleExposure.y", .number(-1...1), "Vertical placement."),
            .init("params.doubleExposure.turns", .integer(0...3), "Clockwise quarter turns."),
            .init("params.doubleExposure.flipped", .bool, "Horizontal reflection."),
            .init("params.filmEdge.active", .bool, "Film Edge: the film around the frame. On, the crop is held at the gate's aspect and the result is the film canvas, larger than the picture."),
            .init("params.filmEdge.format", .choice(FilmEdgeFormat.allCases.filter(\.isAvailable).map(\.rawValue)), "The film and its gate."),
            .init("params.filmEdge.view", .choice(FilmEdgeView.allCases.map(\.rawValue)), "The whole film width, or a filed carrier's sliver of rebate."),
            .init("params.filmEdge.gate", .choice(FilmEdgeGate.allCases.map(\.rawValue)), "Auto combines measured still-photo edges using frameSeed; explicit families preserve legacy shapes."),
            .init("params.filmEdge.gateDepth", .number(1...4), "Continuous gate depth multiplier, 1 to 4; leaves the saved random contour unchanged."),
            .init("params.filmEdge.gateSampleDivisor", .integer(1...4), "Measured gate sample length: 1 full,2 half,3 third,4 quarter. Set a new gateSeed to redraw."),
            .init("params.filmEdge.gateSeed", .integer(FilmEdgeSettings.seedRange), "Saved gate-only random seed; zero uses frameSeed. Reprint and export never redraw."),
            .init("params.filmEdge.slitFilmPerforations", .bool, "KS perforations on 120 film cut from 65 mm camera stock."),
            .init("params.filmEdge.holes", .choice(FilmEdgeHoles.allCases.map(\.rawValue)), "What shows through the perforations."),
            .init("params.filmEdge.cameraSeed", .integer(FilmEdgeSettings.seedRange), "The camera body: gate, margins, holes, fog."),
            .init("params.filmEdge.frameSeed", .integer(FilmEdgeSettings.seedRange), "This frame's advance and scan: weave, leaks."),
            .init("params.filmEdge.rollOffset", .integer(FilmEdgeSettings.rollOffsetRange), "Saved offset of 135 factory marks along the perforation grid, in whole holes."),
            .init("params.filmEdge.frameNumber", .integer(FilmEdgeSettings.frameNumberRange), "The nominal number used to lay out edge markings; 0 is the seed's draw. The 135 roll offset can bring neighbouring numbers into view."),
            .init("params.filmEdge.fog", .number(FilmEdgeSettings.fogRange), "Edge fog strength; 0 is none."),
            .init("params.filmEdge.leaks", .number(FilmEdgeSettings.leaksRange), "Spool light leaks; 0 is none."),
            .init("params.filmEdge.edgeText", .choice([]), "The stock's edge print.", readOnly: resolved),
            .init("params.filmEdge.fNumber", .number(0...64), "The lens f-number, from EXIF; 0 is unknown.", readOnly: resolved),
            .init("params.filmEdge.framing", .choice([]), "The crop the engine's frame was cut with.", readOnly: resolved),
            .init("params.filmEdge.seeded", .bool, "Whether the frame has been given its seeds.", readOnly: resolved),
            .init("params.filmEdge.pair", .bool, "Whether this is a half-frame pair: two frames on one strip.", readOnly: resolved),
            .init("params.lightLeaks.active", .bool, "Master light-leak switch. Perforation and wide light have separate sub-switches."),
            .init("params.lightLeaks.perforationActive", .bool, "Perforation light sub-switch; requires 135 Film Edge."),
            .init("params.lightLeaks.wideActive", .bool, "Wide texture light sub-switch; works without Film Edge; unavailable in DI."),
            .init("params.lightLeaks.wideMaterial", .choice(WideLeakMaterial.allCases.map(\.rawValue)), "41 local choices, grouped into material pools. Assets must exist locally."),
            .init("params.lightLeaks.wideDirection", .integer(0...3), "Entry edge: 0 left,1 right,2 top,3 bottom."),
            .init("params.lightLeaks.wideFlip", .integer(0...3), "Onetake flip: 0 original,1 horizontal,2 vertical,3 both; saved per edit."),
            .init("params.lightLeaks.wideScale", .number(0.5...3), "Uniform texture scale; default 1.2."),
            .init("params.lightLeaks.wideSeed", .integer(ScratchSettings.seedRange), "Stable wide-light placement seed, independent of perforations and wear."),
            .init("params.lightLeaks.wideStrength", .number(ScratchSettings.amountRange), "wideStrength, default 0.7. Natural Screen through 0.7; above 0.7 progressively washes the light core to white."),
            .init("params.lightLeaks.wideDepth", .number(ScratchSettings.amountRange), "wideDepth, 0–1. High strength deliberately washes the light core to white."),
            .init("params.lightLeaks.wideSoftness", .number(ScratchSettings.amountRange), "wideSoftness, 0–1. High strength deliberately washes the light core to white."),
            .init("params.lightLeaks.style", .choice(LightLeakStyle.allCases.map(\.rawValue)), "rim or halo; each remembers its own controls and seed."),
            .init("params.lightLeaks.rimStrength", .number(ScratchSettings.amountRange), "Saved rimStrength, 0–1."),
            .init("params.lightLeaks.rimCoverage", .number(ScratchSettings.amountRange), "Saved rimCoverage, 0–1."),
            .init("params.lightLeaks.rimSoftness", .number(ScratchSettings.amountRange), "Saved rimSoftness, 0–1."),
            .init("params.lightLeaks.rimSpread", .number(ScratchSettings.amountRange), "Saved rimSpread, 0–1."),
            .init("params.lightLeaks.haloStrength", .number(ScratchSettings.amountRange), "Saved haloStrength, 0–1."),
            .init("params.lightLeaks.haloSpread", .number(ScratchSettings.amountRange), "Saved haloSpread, 0–1."),
            .init("params.lightLeaks.rimSeed", .integer(ScratchSettings.seedRange), "Saved rimSeed; independent of wear and the other light style."),
            .init("params.lightLeaks.haloSeed", .integer(ScratchSettings.seedRange), "Saved haloSeed; independent of wear and the other light style."),
            .init("params.agingTextures.active", .bool, "Independent whole-frame aging switch; unavailable in DI."),
            .init("params.agingTextures.borderOnly", .bool, "Restrict aging to unexposed film rebate; no effect without Film Edge."),
            .init("params.agingTextures.material", .choice(AgingTextureMaterial.allCases.map(\.rawValue)), "Five local Onetake aging textures."),
            .init("params.agingTextures.strength", .number(0...1), "Linear Screen contribution, default 0.5; no light-leak washout curve."),
            .init("params.agingTextures.rotation", .integer(0...3), "Clockwise quarter-turns after portrait alignment."),
            .init("params.agingTextures.flip", .integer(0...3), "0 original,1 horizontal,2 vertical,3 both, in source-canvas coordinates."),
            .init("params.scratches.active", .bool, "Film-border wear, only with 135/full, half-frame or full-width Film Edge."),
            .init("params.scratches.longLines", .number(ScratchSettings.amountRange), "Density of fine parallel scratches, 0–1."),
            .init("params.scratches.strength", .number(ScratchSettings.amountRange), "Border wear contrast, 0–1; default .35."),
            .init("params.scratches.edgeMarks", .number(ScratchSettings.amountRange), "Left short-edge-centred pull burrs/notches and absorptive base-colour marks, 0–1; default .35; shares the scratch seed."),
            .init("params.scratches.leakStyle", .choice(PerforationAppearance.allCases.map(\.rawValue)), "Perforation appearance: rim (default), halo, shadow, band, streak, burn. Shadow attenuates scene exposure; others add light.", readOnly: "Legacy migration data; edit params.lightLeaks instead."),
            .init("params.scratches.leakStrength", .number(ScratchSettings.amountRange), "Perforation appearance strength, 0–1; default 0 (off). New styles have deliberately strong maxima.", readOnly: "Legacy migration data; edit params.lightLeaks instead."),
            .init("params.scratches.leakSpread", .number(ScratchSettings.amountRange), "Style-dependent width, 0–1; may reach the picture; default .5.", readOnly: "Legacy migration data; edit params.lightLeaks instead."),
            .init("params.scratches.leakSoftness", .number(ScratchSettings.amountRange), "Fine rim only: 0 preserves the sharp rim (default); 1 adds wide soft light around a retained bright core. Separate from halo spread.", readOnly: "Legacy migration data; edit params.lightLeaks instead."),
            .init("params.scratches.leakCoverage", .number(ScratchSettings.amountRange), "Fine rim only: 0 keeps the one-sided arc (default), 1 extends around the hole while retaining directional bias; brightness is separate.", readOnly: "Legacy migration data; edit params.lightLeaks instead."),
            .init("params.scratches.dustAmount", .number(0...4), "Negative-scan dust amount, 0–4; default 0. Values through 1 retain the original density."),
            .init("params.scratches.dustSize", .number(ScratchSettings.amountRange), "Negative-scan dust size, 0–1; default .5."),
            .init("params.scratches.dustStrength", .number(ScratchSettings.amountRange), "Negative-scan dust strength, 0–1; default .5."),
            .init("params.scratches.dustFiberRatio", .number(ScratchSettings.amountRange), "Fraction of dust candidates that are fibers, 0–1; default .25. Fibers mix 80% short and 20% long samples."),
            .init("params.scratches.dustFullFrame", .bool, "Dust covers the whole film when true, border only otherwise; default false."),
            .init("params.scratches.seed", .integer(ScratchSettings.seedRange), "Saved scratch pattern seed, independent of Film Edge."),
            .init("params.dateBack.active", .bool, "Date Back: a date or the shooting data exposed onto the film."),
            .init("params.dateBack.face", .choice(DateBackFace.allCases.map(\.rawValue)), "Seven segments, a 5×7 dot matrix, or shooting data."),
            .init("params.dateBack.fieldGapH", .number(DateBackSettings.fieldGapRange), "DSEG LCD styles only: date-field gap in digit heights; default 1.20H, including a centered time colon. Digit tracking is fixed at +0.20H."),
            .init("params.dateBack.lcdStyle", .choice(DateBackLCDStyle.selectableCases.map(\.rawValue)), "style2: DSEG7 Classic Mini Bold Italic; classicMiniItalic: DSEG7 Classic Mini Italic; classicMiniRegular: DSEG7 Classic Mini Regular; classicRegular: DSEG7 Classic Regular. Legacy style1 is read for saved edits only."),
            .init("params.dateBack.marginPercent", .number(DateBackSettings.marginRange), "135 picture corner to center, 0–100; null preserves legacy insets."),
            .init("params.dateBack.customDateTime", .choice([]), "Manual local wall time, yyyy:MM:dd HH:mm:ss.", readOnly: "Set the date and time with Date Back's picker."),
            .init("params.dateBack.order", .choice(DateBackOrder.selectableCases.map(\.rawValue)), "Date/time field order; dateTimeSeconds prints only between frames on 135 and needs Film Edge."),
            .init("params.dateBack.timeMark", .choice(DateBackTimeMark.allCases.map(\.rawValue)), "Day/hour/minute only: colon or short underlines beneath hour and minute; default colon."),
            .init("params.dateBack.placement", .choice(DateBackPlacement.allCases.map(\.rawValue)), "In the frame, or between frames (needs Film Edge)."),
            .init("params.dateBack.corner", .choice(DateBackCorner.allCases.map(\.rawValue)), "The corner, in the camera's frame held level."),
            .init("params.dateBack.insetXMM", .number(DateBackSettings.insetRange), "mm from the gate's side."),
            .init("params.dateBack.insetYMM", .number(DateBackSettings.insetRange), "mm from the gate's top or bottom."),
            .init("params.dateBack.size", .number(DateBackSettings.sizeRange), "A scale on the face's own height."),
            .init("params.dateBack.brightnessEV", .number(DateBackSettings.brightnessRange), "The lamp's exposure, stops over 18 % grey."),
            .init("params.dateBack.text", .choice([]), "What is printed: the EXIF date, or the shooting data.", readOnly: resolved),
            .init("params.dateBack.customText", .choice([]), "The user's own text, in place of the resolved one.",
                  readOnly: "Free text has no schema type yet; set it in the Date Back section."),
            .init("params.dateBack.camera", .choice([FilmEdgeFormat.f135, .f135Half, .f645].map(\.rawValue)),
                  "The camera printing the date with no film edge, from Film Format.", readOnly: resolved),
            .init("params.dateBack.textB", .choice([]), "A half-frame pair's second frame's date.", readOnly: resolved),
            .init("params.dateBack.withData", .bool, "Print the shooting data beside the frame as well as the date (needs Film Edge)."),
            .init("params.dateBack.dataText", .choice([]), "The shooting data that prints beside the frame.", readOnly: resolved),
            .init("params.dateBack.framing", .choice([]),
                  "The crop the engine's frame is cut with for the date alone; empty for the whole frame.", readOnly: resolved),
            .init("params.dateBack.frameScale", .number(0...1),
                  "The cut frame's long edge over the photograph's.", readOnly: resolved),
        ]
        for (name, doc) in [("highlightPullBack", "Stops the scene's top is pulled back."),
                            ("shadowPullBack", "Stops the scene's bottom is pulled up."),
                            ("shadowPercentile", "The robust shadow extreme the Fit targets."),
                            ("highlightPercentile", "The robust highlight extreme the Fit targets."),
                            ("active", "Whether a solved placement curve is rendered."),
                            ("norm", "The curve's norm."),
                            ("highlightKnee", "Solved."), ("highlightRoom", "Solved."),
                            ("shadowKnee", "Solved."), ("shadowRoom", "Solved."),
                            ("rolloff", "Solved."), ("maxLift", "Solved.")] {
            f.append(.init("params.sceneLatitude.\(name)", name == "active" ? .bool
                           : name == "norm" ? .choice(["power"]) : .number(-20...20),
                           "Scene Placement: \(doc)", readOnly: viaPlace))
            f.append(.init("params.sceneLatitudeOther.\(name)", name == "active" ? .bool
                           : name == "norm" ? .choice(["power"]) : .number(-20...20),
                           "Scene Placement of a half-frame pair's other frame: \(doc)", readOnly: resolved))
        }
        f += [
            .init("params.placementIsRight", .bool,
                  "On a half-frame pair, whether sceneLatitude is the second frame's.", readOnly: resolved),
            .init("params.pairSplit", .number(0...1),
                  "Where a half-frame pair's second frame starts along the piece; 0 for a frame.", readOnly: resolved),
        ]

        // --- adjustments: Layer 2, the grade on the finished print ---
        f += [
            .init("adjustments.enabled", .bool, "The whole grade on or off."),
            .init("adjustments.temperature", .number(-100...100), "Print white balance, blue ↔ amber."),
            .init("adjustments.tint", .number(-100...100), "Print white balance, green ↔ magenta."),
            .init("adjustments.exposure", .number(-3...3), "Exposure on the scan, stops."),
            .init("adjustments.contrast", .number(-50...50), "Contrast."),
            .init("adjustments.brightness", .number(-50...50), "Brightness."),
            .init("adjustments.saturation", .number(-100...100), "Saturation."),
            .init("adjustments.highlights", .number(-100...100), "Highlight recovery."),
            .init("adjustments.shadows", .number(-100...100), "Shadow recovery."),
            .init("adjustments.blackPoint", .number(0...50), "Black point."),
            .init("adjustments.whitePoint", .number(0...50), "White point."),
            .init("adjustments.vignette.amount", .number(-100...100), "Vignetting; negative darkens the corners."),
            .init("adjustments.vignette.midpoint", .number(0...100), "Where the vignette starts."),
        ]
        f.append(.init("decode.manualInput.exposure", .number(-5...5), "Linear input exposure in stops before film."))
        for name in ["contrast", "brightness"] {
            f.append(.init("decode.manualInput." + name, .number(-50...50), "Pre-film " + name + " in direct mode."))
        }
        for name in ["highlights", "shadows", "saturation"] {
            f.append(.init("decode.manualInput." + name, .number(-100...100), "Pre-film " + name + " in direct mode."))
        }
        for path in ["decode.manualInput.balance", "decode.inputBalance", "adjustments.shadowBalance", "adjustments.highlightBalance"] {
            f.append(.init(path + ".warmth", .number(-100...100), "Relative warmth, blue to amber."))
            f.append(.init(path + ".tint", .number(-100...100), "Relative tint, green to magenta."))
        }
        f.append(.init("adjustments.colorBalanceAmount", .number(0...100), "Combined strength of all colour wheels, percent."))
        f.append(.init("adjustments.clarity", .number(-100...100), "Midtone local contrast."))
        f.append(.init("adjustments.texture", .number(-100...100), "Fine local detail."))
        f.append(.init("adjustments.pointColor", .pointColor,
                       "Full object or null to clear. sample [R,G,B] in encoded working RGB 0…1, hueWidth 5…180°, saturationWidth and lightnessWidth 5…100, shift {hue ±30°, saturation and lightness ±100}."))
        f.append(.init("adjustments.vibrance", .number(-100...100), "Post-print vibrance; protects already saturated colours."))
        for output in ["red", "green", "blue"] {
            for input in ["red", "green", "blue"] {
                f.append(.init("adjustments.channelMixer.\(output).\(input)", .number(-100...100), "Channel mixer offset from identity, percent."))
            }
        }
        for c in ["rgb", "luma", "red", "green", "blue"] {
            f.append(.init("params.sceneCurve.\(c).points", .points, "Pre-film scene curve: log2 exposure −8…8 stops, after Scene Placement; coordinates include Film Exposure compensation."))
            f.append(.init("adjustments.curves.\(c).points", .points,
                           "The \(c) curve: [[x, y], …] from x = 0 to x = 1."))
        }
        for z in ["master", "shadows", "midtones", "highlights"] {
            f += [
                .init("adjustments.colorBalance.\(z).hue", .number(0...360), "Color Balance \(z): hue, degrees."),
                .init("adjustments.colorBalance.\(z).saturation", .number(0...1), "Color Balance \(z): amount."),
                .init("adjustments.colorBalance.\(z).luminance", .number(-1...1), "Color Balance \(z): lightness."),
            ]
        }

        for band in HSLAdjustments.names {
            f += [
                .init("adjustments.hsl.\(band).hue", .number(-30...30), "Post-print ProPhoto HSL: hue shift in degrees."),
                .init("adjustments.hsl.\(band).saturation", .number(-100...100), "Post-print HSL saturation, percent."),
                .init("adjustments.hsl.\(band).lightness", .number(-100...100), "Post-print HSL lightness, percent."),
            ]
        }

        // --- geometry ---
        f += [
            .init("geometry.crop.x", .number(0...1), "Crop left, normalised, before rotation."),
            .init("geometry.crop.y", .number(0...1), "Crop top."),
            .init("geometry.crop.width", .number(0...1), "Crop width."),
            .init("geometry.crop.height", .number(0...1), "Crop height."),
            .init("geometry.angle", .number(-Geometry.maxAngle...Geometry.maxAngle), "Straighten, degrees, clockwise."),
            .init("geometry.quarterTurns", .integer(0...3), "Rotation in 90° steps."),
            .init("geometry.flipH", .bool, "Flip horizontally."),
            .init("geometry.flipV", .bool, "Flip vertically."),
            .init("geometry.aspect", .choice(CropAspect.allCases.map(\.rawValue)), "The crop's aspect lock."),
            .init("geometry.lockedRatio", .number(0.1...10), "The custom crop ratio or film gate ratio, before quarter turns.",
                  readOnly: "Set in Crop or by the Film Edge format."),
            .init("geometry.intendedSize", .size, "The size a crop was last set to by hand.",
                  readOnly: "Kept by crop edits, as a drag keeps it."),
        ]

        // --- decode: the source image before the film ---
        f += [
            .init("decode.perspective.vertical", .number(-30...30), "Single-photo vertical perspective in degrees before film."),
            .init("decode.perspective.horizontal", .number(-30...30), "Single-photo horizontal perspective in degrees before film."),
            .init("decode.perspective.aspect", .number(-100...100), "Change width-to-height ratio. +100 doubles it, -100 halves it."),
            .init("decode.perspective.scale", .number(50...150), "Magnification in percent. Constrained framing uses at least 100%."),
            .init("decode.perspective.offsetX", .number(-50...50), "Horizontal image shift in percent of width, positive right."),
            .init("decode.perspective.offsetY", .number(-50...50), "Vertical image shift in percent of height, positive down."),
            .init("decode.perspective.constrain", .bool, "Magnify automatically to avoid empty edges after perspective and shift."),
            .init("decode.rawInterpretation", .choice(DecodeSettings.RAWInterpretation.allCases.map(\.rawValue)),
                  "Versioned RAW shadow interpretation; independent of metering. Legacy preserves the original decoder behavior."),
            .init("decode.whiteBalance", .choice(DecodeSettings.WhiteBalance.allCases.map(\.rawValue)),
                  "Decode white balance. A preset sets temperature itself."),
            .init("decode.temperature", .number(2000...12000), "Decode Kelvin (makes whiteBalance Custom)."),
            .init("decode.tint", .number(-150...150), "Decode tint (makes whiteBalance Custom)."),
            .init("decode.lensCorrection", .bool, "The RAW's own lens correction. RAW files that carry one only."),
        ]
        // The Tone Mask is withdrawn behind its flag, and off the wire with it:
        // its fields stay listed (they are stored) but cannot be written, so an
        // agent is told why rather than setting a control that changes nothing.
        if !FeatureFlags.toneMask {
            f = f.map {
                $0.path.hasPrefix("params.contrastMask.")
                    ? AgentField($0.path, $0.kind, $0.doc,
                                 readOnly: "The Tone Mask is withdrawn in this version and does not render.")
                    : $0
            }
        }
        return f
    }()

    static let byPath: [String: AgentField] = Dictionary(uniqueKeysWithValues: fields.map { ($0.path, $0) })

    /// Every prefix that has fields under it, so the walk can tell "go
    /// deeper" from "no such key".
    static let branches: Set<String> = {
        var s = Set<String>()
        for f in fields {
            var parts = f.path.split(separator: ".").map(String.init)
            while parts.count > 1 { parts.removeLast(); s.insert(parts.joined(separator: ".")) }
        }
        return s
    }()

    @MainActor
    static var json: JSONValue {
        [
            "document": "An edit is a JSON merge patch over {params, adjustments, geometry, decode}. Unknown keys, nulls, read-only fields and values outside a range are refused and nothing is written.",
            "fields": .array(fields.map(\.json)),
        ]
    }
}

// MARK: - the document and the patch

/// The four sections, as a value.
struct AgentDocument: Equatable {
    var params: FilmParams
    var adjustments: Adjustments
    var geometry: Geometry
    var decode: DecodeSettings

    init(params: FilmParams, adjustments: Adjustments, geometry: Geometry, decode: DecodeSettings) {
        self.params = params; self.adjustments = adjustments; self.geometry = geometry; self.decode = decode
    }

    init(_ sidecar: Sidecar) {
        self.init(params: sidecar.params, adjustments: sidecar.adjustments,
                  geometry: sidecar.geometry, decode: sidecar.decode)
    }

    var json: JSONValue {
        get throws {
            [
                "params": try .from(params),
                "adjustments": try JSONValue.from(adjustments).merged(with: [
                    "shadowBalance": .from(adjustments.shadowBalance),
                    "highlightBalance": .from(adjustments.highlightBalance),
                    "colorBalanceAmount": .number(adjustments.colorBalanceAmount),
                    "clarity": .number(adjustments.clarity),
                    "texture": .number(adjustments.texture),
                    "pointColor": .from(adjustments.pointColor),
                    "vibrance": .number(adjustments.vibrance),
                    "channelMixer": .from(adjustments.channelMixer)
                ]),
                "geometry": try .from(geometry),
                "decode": try .from(decode),
            ]
        }
    }

    /// Check a patch against the schema and return the leaf paths it writes.
    /// Throws `.refused` naming the first path that is wrong; nothing is
    /// applied by this, so a refusal leaves the frame untouched.
    @MainActor
    static func validate(_ patch: JSONValue) throws -> [String] {
        guard let top = patch.object else { throw AgentError.refused("An edit must be a JSON object.") }
        var leaves: [String] = []
        func walk(_ value: JSONValue, _ path: String) throws {
            if let field = AgentSchema.byPath[path] {
                if let why = field.readOnly { throw AgentError.refused("\(path) is read-only: \(why)") }
                try check(value, field)
                leaves.append(path)
                return
            }
            guard AgentSchema.branches.contains(path) else {
                throw AgentError.refused("\(path) is not an editable field. `schema` lists them.")
            }
            guard let o = value.object else { throw AgentError.refused("\(path) must be an object.") }
            for (k, v) in o.sorted(by: { $0.key < $1.key }) { try walk(v, "\(path).\(k)") }
        }
        for (k, v) in top.sorted(by: { $0.key < $1.key }) {
            guard AgentSchema.sections.contains(k) else {
                throw AgentError.refused("\(k) is not a section. The sections are \(AgentSchema.sections.joined(separator: ", ")).")
            }
            try walk(v, k)
        }
        return leaves
    }

    @MainActor
    private static func check(_ v: JSONValue, _ f: AgentField) throws {
        func no(_ want: String) -> AgentError { .refused("\(f.path) must be \(want); got \(v.text()).") }
        switch f.kind {
        case .number(let r):
            guard let d = v.number, d.isFinite else { throw no("a number") }
            guard r.contains(d) else { throw no("within \(r.lowerBound)…\(r.upperBound)") }
        case .integer(let r):
            guard let d = v.number, d == d.rounded(), r.contains(Int(d)) else {
                throw no("an integer within \(r.lowerBound)…\(r.upperBound)")
            }
        case .bool:
            guard v.bool != nil else { throw no("true or false") }
        case .choice(let c):
            guard let s = v.string, c.contains(s) else { throw no("one of \(c.joined(separator: ", "))") }
        case .film:
            guard let s = v.string, StockCatalog.shared.stock(s)?.isFilm == true else {
                throw no("a film id (`stocks` lists them)")
            }
        case .paper:
            guard let s = v.string, StockCatalog.shared.stock(s)?.isPaper == true else {
                throw no("a paper id (`stocks` lists them)")
            }
        case .pointColor:
            if case .null = v { return }
            guard let point = try? v.decode(PointColor.self),
                  v.object?.count == 5, v["shift"]?.object?.count == 3,
                  point.sample.min() >= 0, point.sample.max() <= 1,
                  (5...180).contains(point.hueWidth),
                  (5...100).contains(point.saturationWidth),
                  (5...100).contains(point.lightnessWidth),
                  abs(point.shift.hue) <= 30, abs(point.shift.saturation) <= 100,
                  abs(point.shift.lightness) <= 100 else { throw no("a complete point color in range or null") }
        case .points:
            guard case .array(let a) = v, a.count >= 2 else { throw no("at least two [x, y] points") }
            var xs: [Double] = []
            for p in a {
                guard case .array(let xy) = p, xy.count == 2, let x = xy[0].number, let y = xy[1].number,
                      (0...1).contains(x), (0...1).contains(y) else { throw no("[x, y] pairs within 0…1") }
                xs.append(x)
            }
            guard xs.first == 0, xs.last == 1, zip(xs, xs.dropFirst()).allSatisfy({ $0 < $1 }) else {
                throw no("points with x strictly ascending from 0 to 1")
            }
        case .size:
            throw no("left alone")
        }
    }

    /// The document with `patch` merged in. Validate first.
    func merged(with patch: JSONValue) throws -> AgentDocument {
        let m = try json.merged(with: patch)
        do {
            return AgentDocument(params: try m["params"]!.decode(FilmParams.self),
                                 adjustments: try m["adjustments"]!.decode(Adjustments.self),
                                 geometry: try m["geometry"]!.decode(Geometry.self),
                                 decode: try m["decode"]!.decode(DecodeSettings.self))
        } catch {
            throw AgentError.refused("The edit does not describe a frame: \(error)")
        }
    }
}

// MARK: - applying it to a session

extension Session {
    /// The document for the frame on the canvas.
    var agentDocument: AgentDocument { AgentDocument(sidecar) }

    /// Apply a merge patch the way the interface would have made each change:
    /// a film goes through the stage rule, a paper through its gate, the frame
    /// fields through the setters that derive `film_format_mm`, and a crop is
    /// fitted inside the frame. Validates everything before touching anything.
    /// Returns the leaf paths written.
    @discardableResult
    func applyAgentEdit(_ patch: JSONValue) throws -> [String] {
        let leaves = try AgentDocument.validate(patch)
        let now = agentDocument
        let want = try now.merged(with: patch)
        let touched = Set(leaves)
        func has(_ prefix: String) -> Bool { touched.contains { $0 == prefix || $0.hasPrefix(prefix + ".") } }

        // The rules the interface enforces by greying a control, checked on
        // the edit's own end state so an order of keys cannot slip past them.
        let positive = catalog.stock(want.params.filmStock)?.isPositive ?? false
        if positive, has("params.printStock") {
            throw AgentError.refused("\(want.params.filmStock) is a slide film; it is scanned, and takes no paper.")
        }
        if positive, touched.contains("params.scanFilm"), !want.params.scanFilm {
            throw AgentError.refused("\(want.params.filmStock) is a slide film; scanFilm must stay true.")
        }
        if has("decode.perspective"), !canCorrectPerspective, !want.decode.perspective.isNeutral {
            throw AgentError.refused("Perspective correction requires a single loaded photograph.")
        }
        if has("decode.lensCorrection"), want.decode.lensCorrection, !lensCorrectionEnabled {
            throw AgentError.refused(lensCorrectionReason)
        }
        if has("geometry.crop"), want.geometry.crop.width <= 0.01 || want.geometry.crop.height <= 0.01 {
            throw AgentError.refused("The crop must be larger than 1 % of the frame on each side.")
        }

        // Decode first: it reopens the frame, and everything after renders on it.
        if has("decode") {
            var d = want.decode
            if (has("decode.temperature") || has("decode.tint")), !has("decode.whiteBalance") {
                d.whiteBalance = .custom
            } else if has("decode.whiteBalance"), let k = d.whiteBalance.kelvin, !has("decode.temperature") {
                d.temperature = k
            }
            decode = d
        }

        // Layer 1. The plain fields in one assignment, then the fields whose
        // setters carry a rule, so each rule sees the rest already in place.
        var p = want.params
        p.filmStock = now.params.filmStock
        p.printStock = now.params.printStock
        p.filmFrame = now.params.filmFrame
        p.filmSide = now.params.filmSide
        p.sideLengthMM = now.params.sideLengthMM
        p.filmFormatMM = now.params.filmFormatMM
        if p != params { params = p }
        if has("params.autoExposure") || has("params.autoExposureMethod") {
            aeMethod = AEMethod.of(want.params)   // retargets the reported EV, as the pill does
        }
        // The film list's rule: a film brings its declared paper, a slide film
        // is scanned. A paper named in the same edit wins over the declared one.
        if has("params.filmStock") { selectFilmStock(want.params.filmStock) }
        if has("params.printStock") { selectPrintStock(want.params.printStock) }
        if has("params.filmFrame") { setFilmFrame(FilmFrame.named(want.params.filmFrame)) }
        if has("params.filmSide") { setFilmSide(FilmSide(rawValue: want.params.filmSide) ?? .short) }
        if has("params.sideLengthMM") { setSideLengthMM(want.params.sideLengthMM) }

        if has("adjustments") { adjustments = want.adjustments }

        if has("geometry") {
            var g = want.geometry
            if has("geometry.crop") {
                g.intendedSize = CGSize(width: g.crop.width, height: g.crop.height)
            }
            let size = sourceImageSize
            geometry = size.width > 0 ? g.fitted(in: size) : g
        }
        return leaves
    }
}
