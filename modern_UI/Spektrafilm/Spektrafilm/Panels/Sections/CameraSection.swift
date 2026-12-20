// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

//  CameraSection.swift — how the photograph enters the film: Metering, Film
//  Exposure, Temperature, Tint, Lens Correction.
//
//  **v3 (2026-09-18) renamed three things and added one.** The section is
//  **Input / Camera**; `AE Method` is **Metering**. Both are visual renames
//  only — `session.aeMethod` keeps its name, its offered values and its
//  legacy restoration, which handoff §7 requires. The addition is a **reset
//  arrow on the header**, beside the "•••". Its scope is left open by §8.3,
//  so it is wired to the one reset this section already had a name for —
//  film exposure — and the tooltip says exactly that rather than implying it
//  resets the section.
//
//  **v4 moved it to the Parameters rail** (Pre-Dev), and its rows onto that
//  rail's one grid: the 9 pt labels in a 70 pt column that v3 gave Camera
//  alone are gone, so Film Exposure's track starts where every other
//  slider's on the rail does (`SliderMetrics.parameters`).
//
//  The 2026-09-17 drawing's first section, and every row of it is a row of
//  the drawing. No well: controls sit directly on the rail, which is what
//  changed across the whole interface — a well now holds a *choice from a
//  set* (the film and print lists) and nothing else.
//
//  **Metering** (`auto_exposure` + `auto_exposure_method`, and the pill is
//  wired to `Session.aeMethod`). The four intents are what the engine's meter
//  follows: overall correctness (`balanced`), a subject in the middle
//  (`center`), the brightest part kept (`protect highlights`), the darkest
//  kept (`protect shadows`). `Custom` is the meter **off** — the PRD's
//  "linearized baseline as the +0.0 baseline" — and it needed no new field,
//  because `camera.auto_exposure` has been in the schema all along.
//
//  **Film Exposure** (`exposure_compensation_ev`) sits directly under it, as
//  the PRD asks, because the two are one decision read in two lines: the
//  method chooses a baseline and the slider offsets it. It is **film
//  placement, not print brightness** — the print gain is taken from a mid-grey
//  exposed at this offset (`printing.cpp`), so the print re-normalises what
//  the slider moves: measured on the smoke frame, a 4 EV sweep moves the mean
//  print luminance by 2.4 %, downward, while the contrast rises. What it buys
//  is where the scene sits on the film curve: grain, latitude, saturation.
//
//  **Temperature and Tint** are unchanged, as the PRD says ("How Temperature
//  and Tint is wired remain unchanged") — decode-side white balance, with the
//  "As Shot" box each axis has always had (`WhiteBalanceRows`).
//
//  **Lens Correction** is decode-side too, and the one row in this section
//  that can be non-selectable — see `Session.lensCorrectionEnabled`.

import SwiftUI

struct ManualInputSection: View {
    @Bindable var session: Session

    private func inputSlider(_ label: String, _ value: Binding<Double>, limit: Double = 100) -> some View {
        ScrubSlider(label: label, value: value, range: -limit...limit, fine: true, snap: 1,
                    format: { String(format: "%+.0f", $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("Adjust input manually", zh: "手动调整输入"))
                    .font(Theme.Font.railTitle)
                Spacer()
                Button { session.manualInput = ManualInput() } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.plain)
                .help(L("Reset manual adjustments", zh: "重置手动调整"))
                .accessibilityLabel(L(.helpReset))
                .disabled(session.manualInput.isNeutral)
            }
            .padding(.horizontal, Theme.Metric.rowInset)
            RailRows {
                ScrubSlider(label: L("Exposure (EV)", zh: "曝光 (EV)"), value: $session.manualInput.exposure,
                            range: -5...5, fine: true, snap: 0.1, format: { String(format: "%+.2f", $0) })
                inputSlider(L(.exposureContrast), $session.manualInput.contrast, limit: 50)
                inputSlider(L(.exposureBrightness), $session.manualInput.brightness, limit: 50)
                Hairline().padding(.vertical, 2)
                inputSlider(L(.exposureHighlights), $session.manualInput.highlights)
                inputSlider(L(.exposureShadows), $session.manualInput.shadows)
                Hairline().padding(.vertical, 2)
                ScrubSlider(label: L("Warmth", zh: "冷暖"), value: $session.manualInput.balance.warmth,
                            range: -100...100, fine: true, snap: 1, format: { String(format: "%+.1f", $0) },
                            trackGradient: [.blue, .gray, .orange])
                ScrubSlider(label: L("Tint", zh: "色调"), value: $session.manualInput.balance.tint,
                            range: -100...100, fine: true, snap: 1, format: { String(format: "%+.1f", $0) },
                            trackGradient: [.green, .gray, .pink])
                inputSlider(L(.exposureSaturation), $session.manualInput.saturation)
                if session.pair != nil {
                    Text(L("Applies to both frames.", zh: "同时调整两格照片。")).font(Theme.Font.caption)
                }
            }
            if session.shotIsRAW {
                RailRows {
                    ToggleRow(label: L(.cameraLensCorrection),
                              isOn: Binding(get: { session.decode.lensCorrection },
                                            set: { session.setLensCorrection($0) }),
                              enabled: session.lensCorrectionEnabled,
                              reason: session.lensCorrectionReason)
                }
            }
        }
        .padding(.vertical, 12)
        .disabled(session.selection == nil || session.batchExporting || session.noFilm)
    }
}

struct CameraSection: View {
    @Bindable var session: Session

    var body: some View {
        PanelSection(session.simulatesCapture ? L("Input & Latitude", zh: "输入与宽容度") : L("Input", zh: "输入"),
                     key: "inputLatitude",
                     action: session.simulatesCapture ? SectionAction(help: L(.helpResetFilmExposure)) { session.filmExposure = 0 } : nil,
                     menu: { AnyView(menu) }, note: pairNote) {
            RailRows {
                if session.simulatesCapture {
                    exposureRows
                    Hairline().padding(.vertical, 3)
                }
                InputBalanceRows(session: session)
                if session.shotIsRAW {
                    Hairline().padding(.vertical, 3)
                    PillMenu(label: L("RAW Input", zh: "RAW 输入"),
                             options: DecodeSettings.RAWInterpretation.allCases,
                             title: { $0 == .legacy ? L("Legacy", zh: "旧版") : L("Neutral Shadows", zh: "中性阴影") },
                             selection: Binding(get: { session.decode.rawInterpretation },
                                                set: { var d = session.decode; d.rawInterpretation = $0; session.decode = d }),
                             labelWidth: Theme.Metric.parameterLabelWidth)
                    WhiteBalanceRows(session: session)
                    ToggleRow(label: L(.cameraLensCorrection),
                              isOn: Binding(get: { session.decode.lensCorrection },
                                            set: { session.setLensCorrection($0) }),
                              enabled: session.lensCorrectionEnabled,
                              reason: session.lensCorrectionReason)
                }
            }
        }
    }

    @ViewBuilder private var exposureRows: some View {
        LatitudeSection(session: session)
        PillMenu(label: L(.cameraMetering),
                 options: AEMethod.offered + (session.aeMethod == .legacy ? [.legacy] : []),
                 title: { L($0.key) },
                 selection: Binding(get: { session.aeMethod },
                                    set: { session.aeMethod = $0 }),
                 labelWidth: Theme.Metric.parameterLabelWidth,
                 selectionTitle: session.latitudeExposureHint.map { L(AEMethod.metered($0).key) })
        ScrubSlider(label: L(.cameraFilmExposure),
                    sublabelView: asShotLine,
                    value: Binding(get: { session.latitudeExposureValue }, set: { session.editFilmExposure($0) }),
                    range: Session.filmExposureRange, fine: true, snap: 1 / 3, format: { String(format: "%+.1f", $0) },
                    onDragBegin: { _ = session.beginLatitudeExposureDrag() },
                    onDragCancel: { session.endLatitudeExposureDrag(commit: false) },
                    onCommit: { session.endLatitudeExposureDrag(commit: true) })
        // A frame of a pair: whether the film around it follows its
        // exposure (answers B1–B3).
        if session.focusSide != nil {
            PillSwitchRow(label: L("Applies to", zh: "作用于"), options: HalfFramePair.Scope.allCases,
                          selection: Binding(get: { session.exposureScope }, set: { session.exposureScope = $0 }),
                          title: { $0 == .frame ? L("Frame", zh: "仅画面") : L("+ Film", zh: "含片基") })
        }
    }

    /// On a pair: which frame this section is about.
    private var pairNote: String? {
        guard let side = session.focusSide, let pair = session.pair else { return nil }
        let first = side == .left
        return pair.turned ? (first ? L("Top frame", zh: "上格") : L("Bottom frame", zh: "下格"))
                           : (first ? L("Left frame", zh: "左格") : L("Right frame", zh: "右格"))
    }

    /// "As Shot ☐" under Film Exposure — the line the drawing puts under the
    /// first three sliders. What it means and what clicking it does are
    /// `Session.filmExposureIsAsShot` and `setFilmExposureAsShot(_:)`; this is
    /// only the two views.
    private var asShotLine: AnyView {
        AnyView(AsShotLine(isOn: Binding(get: { session.filmExposureIsAsShot },
                                         set: { session.setFilmExposureAsShot($0) }),
                           enabled: true))
    }

    private var menu: some View {
        Group {
            if session.simulatesCapture {
                Button(L(.helpResetFilmExposure)) { session.filmExposure = 0 }
                Divider()
            }
            Button(L("Reset input white balance", zh: "重置输入白平衡")) {
                session.cancelBalanceMeasurement()
                var d = session.decode
                d.inputBalance = BalanceShift()
                d.whiteBalance = .asShot
                d.temperature = session.asShotWhiteBalance?.temperature ?? 5500
                d.tint = session.asShotWhiteBalance?.tint ?? 0
                session.decode = d
            }
            // The presets are not in the spec's tables, and their names are
            // closest to profile names — which stay as they are. They are the
            // only rows in this section left in English.
            Menu(L(.helpWhiteBalancePreset)) {
                ForEach(DecodeSettings.WhiteBalance.allCases.filter { $0 != .custom }, id: \.self) { wb in
                    Button {
                        session.setWhiteBalance(wb)
                    } label: {
                        if session.decode.whiteBalance == wb { Label(wb.rawValue, systemImage: "checkmark") }
                        else { Text(wb.rawValue) }
                    }
                }
            }.disabled(!session.shotIsRAW)
        }
    }
}

/// "As Shot" and its box, on the second line of a slider row.
///
/// The box's own padding is a hit area rather than layout (it is drawn 8 pt),
/// so the negative vertical padding keeps the line from growing to suit it.
///
/// **One view, three rows.** It draws the line under Film Exposure here and
/// under Temperature and Tint in `WhiteBalanceRows`, so its label is one
/// string in all three places: the two white-balance rows cannot say "As
/// Shot" while this one says 拍摄时设置 without a `label:` parameter, which
/// would be a shape change this pass was told not to make. The spec lists
/// "As Shot" once, next to Film Exposure.
struct AsShotLine: View {
    @Binding var isOn: Bool
    var enabled: Bool
    var body: some View {
        HStack(spacing: 3) {
            Text(L(.cameraFilmExposureAsShot)).font(Theme.Font.sublabel).foregroundStyle(Theme.Ink.tertiary)
            CheckBox(isOn: $isOn)
            Spacer(minLength: 0)
        }
        .rowEnabled(enabled)
    }
}

/// The rows of a section, inset and spaced the way the drawing insets and
/// spaces them: 18 pt from both edges of the rail, 5 pt apart.
///
/// One container rather than a modifier on each row, because the inset is a
/// property of the *column* — a row that forgot it would not look wrong on
/// its own, only out of line with the four above it, which is exactly the
/// kind of drift a capture catches late.
struct RailRows<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metric.rowSpacing) {
            content()
        }
        .padding(.horizontal, Theme.Metric.rowInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Indent child labels while retaining the rail's track and value columns.
struct RailSubgroup<Content: View>: View {
    @Environment(\.railSliderMetrics) private var metrics
    @ViewBuilder var content: () -> Content
    var body: some View {
        var nested = metrics
        nested.labelIndent += Theme.Metric.subrowIndent
        return Group { content() }
            .environment(\.railSliderMetrics, nested)
    }
}
