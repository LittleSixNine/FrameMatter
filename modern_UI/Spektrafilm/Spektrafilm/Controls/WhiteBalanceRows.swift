//  WhiteBalanceRows.swift — decode white balance: Temperature and Tint, each
//  with its own "As Shot" line.
//
//  What the boxes mean, and the rules that make them behave, live in
//  `WhiteBalanceBoxes` (`Model/Sidecar.swift`), where they can be tested
//  without a decode, a window or an engine. The short version: a ticked box
//  means "this axis is the camera's", which is `.asShot` *and* a `.custom`
//  setting that happens to hold the camera's value — the same picture, so the
//  same state.
//
//  Relative input correction follows the camera decode and works on flat
//  images too. RAW files additionally expose native temperature and tint.

import SwiftUI

struct InputBalanceRows: View {
    @Bindable var session: Session

    private func binding(_ field: WritableKeyPath<BalanceShift, Double>) -> Binding<Double> {
        Binding(get: { session.decode.inputBalance[keyPath: field] }, set: {
            session.cancelBalanceMeasurement()
            session.decode.inputBalance[keyPath: field] = $0
        })
    }

    var body: some View {
        HStack(spacing: 7) {
            Text(L("Input WB", zh: "输入白平衡")).font(Theme.Font.label)
            Spacer(minLength: 0)
            Button(session.measuringBalance ? L("Reading…", zh: "测量中") : L("Auto", zh: "自动")) {
                session.measureInputBalance()
            }
            .disabled(session.measuringBalance || session.pair != nil)
            .accessibilityIdentifier("wb.auto")
            .help(L("Estimate from neutral midtones before film. Copies use the measured values.",
                    zh: "根据显影前的中性中间调估算。复制时沿用测得的数值。"))
            Button {
                session.curvePickerActive = false
                session.maskColorPick = nil
                session.wbPickerActive.toggle()
            } label: {
                Image(systemName: "eyedropper")
                    .foregroundStyle(session.wbPickerActive ? Theme.accent : Theme.text)
            }
            .disabled(session.filmEdgeShowsFilm || session.pair != nil || session.measuringBalance)
            .accessibilityLabel(L(.helpPickNeutral))
            .accessibilityIdentifier("wb.pick")
            .help(session.filmEdgeShowsFilm ? L("Hide Film Edge to sample", zh: "关闭片边后可取样") : L(.helpPickNeutral))
            Button {
                session.cancelBalanceMeasurement()
                session.decode.inputBalance = BalanceShift()
            } label: { Image(systemName: "arrow.counterclockwise") }
            .help(L("Reset relative input correction", zh: "重置输入冷暖与色调补偿"))
            .accessibilityLabel(L(.helpReset))
        }
        .onDisappear { session.wbPickerActive = false }
        .onChange(of: session.filmEdgeShowsFilm) { _, shown in
            if shown { session.wbPickerActive = false }
        }
        .controlSize(.small)
        .disabled(session.selection == nil || session.batchExporting)
        if session.wbPickerActive || session.balanceMessage != nil || session.pair != nil {
            Text(session.pair != nil ? L("Auto and picker require a single frame.", zh: "自动与取色仅用于单张照片。")
                 : session.wbPickerActive ? L("Click a neutral grey in the image.", zh: "请在画面上点选中性灰。") : session.balanceMessage ?? "")
                .font(Theme.Font.meta).foregroundStyle(Theme.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        ScrubSlider(label: L("Warmth", zh: "冷暖补偿"), value: binding(\.warmth),
                    range: -100...100, fine: true, snap: 5, format: { String(format: "%+.1f", $0) },
                    trackGradient: [.blue, .gray, .orange])
        ScrubSlider(label: L("Tint", zh: "色调补偿"), value: binding(\.tint),
                    range: -100...100, fine: true, snap: 5, format: { String(format: "%+.1f", $0) },
                    trackGradient: [.green, .gray, .pink])
    }
}

struct WhiteBalanceRows: View {
    @Bindable var session: Session

    private var isRAW: Bool { session.shotIsRAW }
    /// Nothing to re-balance, and nothing to explain yet: no frame is open.
    private var enabled: Bool { session.selection == nil || isRAW }
    /// Ticking a box pins an axis to the camera's value, so with no decode
    /// there is nothing to pin to and the boxes are disabled.
    private var asShot: WhiteBalanceBoxes.AsShot? { session.asShotWhiteBalance }
    private var boxes: WhiteBalanceBoxes { session.whiteBalanceBoxes }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metric.rowSpacing) {
            ScrubSlider(label: L(.cameraTemperature),
                        sublabelView: asShotLine(Binding(get: { boxes.temp },
                                                         set: { session.setTempAsShot($0) })),
                        value: Binding(get: { session.decode.temperature },
                                       set: { session.setTemperature($0) }),
                        range: 2000...12000, zero: asShot?.temperature ?? 5500, fine: true, snap: 100,
                        format: { "\(Int($0))" },
                        trackGradient: [Color(hex: 0x005982), Color(hex: 0x8FA83C), Color(hex: 0xFFF100)])

            ScrubSlider(label: L(.cameraTint),
                        sublabelView: asShotLine(Binding(get: { boxes.tint },
                                                         set: { session.setTintAsShot($0) })),
                        value: Binding(get: { session.decode.tint },
                                       set: { session.setTint($0) }),
                        range: -150...150, zero: asShot?.tint ?? 0, fine: true, snap: 5,
                        format: { String(format: "%+.1f", $0) },
                        trackGradient: [Color(hex: 0x00A93A), Color(hex: 0x8AA45E), Color(hex: 0xE4007F)])
        }
        // v3 draws **one** As Shot line under the pair rather than one per
        // axis. Handoff §8.4 is explicit that the two axes stay independent
        // — the app tracks them separately and a single control would need a
        // defined mixed state — so the two lines stay, and the deviation
        // from the drawing is recorded here rather than closed by coupling
        // temperature to tint.
        .rowEnabled(enabled, because: L(.reasonDecodeWBDisabled))
    }

    /// "As Shot ☐" — the second label line, as the drawing has it.
    private func asShotLine(_ isOn: Binding<Bool>) -> AnyView {
        AnyView(AsShotLine(isOn: isOn, enabled: asShot != nil))
    }
}
