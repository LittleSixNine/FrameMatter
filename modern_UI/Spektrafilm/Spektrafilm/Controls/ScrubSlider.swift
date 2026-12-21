// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

//  ScrubSlider.swift — the one slider. Label | track with a pill knob | value.
//
//  Built once and used everywhere. Drag anywhere on the track, ⌥ for ×0.25
//  sensitivity, ⇧ snaps to `snap`, double-click resets to `zero`, and the
//  value column is an editable field. `onCommit` fires on release; continuous
//  updates go through the binding while dragging.

import SwiftUI

/// Report the existing gestures to the editor without adding another
/// recognizer. A cancelled gesture or a removed control releases the flag.
struct AdjustmentDragKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let next = nextValue()
        value = value || next
    }
}

/// The numbers a slider is drawn with. A default-constructed one is the
/// editor's rails, which is what every caller but the export page wants; the
/// export page's drawing has a narrower label column, a thinner track and a
/// shorter row. The knob is not here because both drawings agree on it.
private struct RailSliderMetricsKey: EnvironmentKey { static let defaultValue = SliderMetrics() }

extension EnvironmentValues {
    /// The slider grid of the rail a slider sits on. The Parameters rail sets
    /// `.parameters`; everything else keeps the default.
    var railSliderMetrics: SliderMetrics {
        get { self[RailSliderMetricsKey.self] }
        set { self[RailSliderMetricsKey.self] = newValue }
    }
}

struct SliderMetrics {
    /// The rails' default: an 84 pt label column at 10.5 pt.
    static let rail = SliderMetrics()
    /// **Camera's own.** v3 sets its labels at 9 pt in a 70 pt column — the
    /// section's rows are the densest in the interface and the drawing gives
    /// them less room than Film's, not the same room in a smaller face.
    static let camera = SliderMetrics(labelWidth: Theme.Metric.cameraLabelWidth,
                                      labelFont: Theme.Font.cameraLabel)
    /// **The Parameters rail's one grid** (v4). Every slider on the right rail
    /// — Camera's, Film Format's strengths, Scene Placement, the Tone Mask and
    /// the Post-Dev grade — shares this label column, so their tracks start
    /// on one line and their values end on another. v4's drawing had two
    /// (Camera at 9 pt in 70, Film Format at 10.5 pt pushed out by "Halation
    /// Strength"), which is what made the strength rows look off-grid.
    @MainActor static var parameters: SliderMetrics { SliderMetrics(labelWidth: Theme.Metric.parameterLabelWidth) }

    var labelIndent: CGFloat = 0
    var labelWidth: CGFloat = Theme.Metric.sliderLabelWidth
    var valueWidth: CGFloat = Theme.Metric.sliderValueWidth
    var rowHeight: CGFloat = Theme.Metric.rowHeight
    var trackHeight: CGFloat = Theme.Metric.trackHeight
    var labelFont: Font = Theme.Font.label
    var valueFont: Font = Theme.Font.value
    /// Whether the value is drawn **in a pill** (the 2026-09-17 drawing: a
    /// `.st13` rounded rectangle at `rx 8.5`, every slider) or as bare text
    /// (the export page's drawing, which has one slider and no pill).
    var valueInPill: Bool = true
    var exportStyle = false
}

/// Both directions use the same response around the reset value. Each side
/// keeps its original share of the track, even for a camera-specific neutral.
struct ScrubScale {
    let range: ClosedRange<Double>
    let zero: Double
    let fine: Bool

    private var span: Double { range.upperBound - range.lowerBound }
    private var pivot: Double { ((zero - range.lowerBound) / span).clamped(to: 0...1) }

    private func map(_ unit: Double, inverse: Bool) -> Double {
        let x = unit.clamped(to: 0...1)
        guard fine, x != pivot, x > 0, x < 1 else { return x }
        let side = x < pivot ? -pivot : 1 - pivot
        let t = (x - pivot) / side
        let mapped = inverse ? 3 * t / (1 + 2 * t) : t / (3 - 2 * t)
        return pivot + side * mapped
    }

    func fraction(_ value: Double) -> Double {
        guard span > 0 else { return 0 }
        return map((value - range.lowerBound) / span, inverse: true)
    }

    func value(_ fraction: Double) -> Double {
        guard span > 0 else { return range.lowerBound }
        return range.lowerBound + span * map(fraction, inverse: false)
    }
}

struct ScrubSlider: View {
    @GestureState private var adjusting = false
    let label: String
    var sublabel: String? = nil
    /// A second label line that is a *view* rather than text — the white
    /// balance rows put their "As Shot" checkbox there. Alternative to
    /// `sublabel`, and it wins when both are set.
    var sublabelView: AnyView? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    var zero: Double = 0
    var fine = false
    var snap: Double = 0.5
    var format: (Double) -> String = { String(format: "%.1f", $0) }
    var parse: (String) -> Double? = { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "°%")).replacingOccurrences(of: ",", with: ".")) }
    var trackGradient: [Color]? = nil
    /// The part of the range the value can rest on, when that is not all of
    /// it (Scene Placement's pull-backs the Fit takes). Drawn as a band around
    /// the track, so where the knob can go is visible before anyone drags:
    /// the band is the usable part, bare track is not. 1.3.1 drew the band
    /// on the refused part, and it read the other way round.
    var usable: [ClosedRange<Double>] = []
    var disabled = false
    /// See `SliderMetrics`. Nil takes the rail's (`\.railSliderMetrics`), which
    /// is how every slider on the Parameters rail lands on one grid without
    /// each call site having to say so.
    var metrics: SliderMetrics? = nil
    var onDragBegin: (() -> Void)? = nil
    var onDragCancel: (() -> Void)? = nil
    var onCommit: () -> Void = {}
    @Environment(\.editorSections) private var editor
    @Environment(\.railSliderMetrics) private var railMetrics
    private var m: SliderMetrics { metrics ?? railMetrics }

    @State private var dragStart: Double?
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    @State private var trackHovered = false
    @State private var valueHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var interfaceScale: CGFloat { InterfaceScaleStore.shared.scale.factor }
    private var valueFont: Font {
        editor ? .system(size: 10 * interfaceScale, weight: .medium).monospacedDigit() : m.valueFont
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if editor {
                HStack(spacing: 6) {
                    Text(label)
                        .font(Theme.inspectorLabel)
                        .foregroundStyle(Theme.Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { resetValue() }
                        .help(L("Double-click to reset", zh: "双击恢复默认值"))
                    valueField.frame(width: max(52, 45 * interfaceScale))
                }
                .padding(.leading, m.labelIndent)
                track.padding(.leading, m.labelIndent)
            } else {
                HStack(spacing: 0) {
                    Text(label)
                        .font(m.labelFont)
                        .foregroundStyle(Theme.Ink.secondary)
                        // A column, not a cage (2026-09-28): the label is at least
                        // the column wide and grows past it rather than truncate.
                        .fixedSize()
                        .padding(.trailing, 6)
                        .padding(.leading, m.labelIndent)
                        .frame(minWidth: m.labelWidth, alignment: .leading)
                    track
                        .padding(.trailing, Theme.Metric.sliderValueGap)
                    valueField
                        .frame(width: m.valueWidth)
                }
                .frame(height: m.rowHeight)
            }
            // The second line is the drawing's own: "As Shot" and its box sit
            // **under the label**, not beside the value, so they line up with
            // the label column rather than floating in the middle of the row.
            if let sublabelView {
                sublabelView.padding(.leading, m.labelIndent)
                    .frame(height: Theme.Metric.subRowHeight, alignment: .leading)
            } else if let sublabel {
                // Wraps, never widens the row (1.2.2). This line carries
                // messages as well as units — Scene Placement's refusal is a
                // sentence — and a `.fixedSize()` sentence made the whole
                // Parameters rail wider than the window, pushing every value
                // off its right edge (reported from Xiaohongshu, 2026-09-30).
                Text(sublabel).font(Theme.Font.sublabel).foregroundStyle(Theme.Ink.tertiary)
                    .padding(.leading, m.labelIndent)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: Theme.Metric.subRowHeight, alignment: .leading)
            }
        }
        .rowEnabled(!disabled)
        .onChange(of: adjusting) { _, active in if !active { cancelIncompleteDrag() } }
        .onDisappear { cancelIncompleteDrag() }
    }

    private func cancelIncompleteDrag() {
        guard dragStart != nil else { return }
        dragStart = nil
        onDragCancel?()
    }

    private var scale: ScrubScale { ScrubScale(range: range, zero: zero, fine: fine) }
    private var fraction: CGFloat { scale.fraction(value) }
    private var zeroFraction: CGFloat { scale.fraction(zero) }

    private func resetValue() {
        editing = false
        value = zero.clamped(to: range)
        onCommit()
    }

    // The number scrubs relative to its starting value. It never jumps to the
    // click position. Both gestures use the same exposure preview lifecycle.
    private func scrub(width: CGFloat, knob: CGFloat = 0, relative: Bool = false) -> some Gesture {
        DragGesture(minimumDistance: relative ? 3 : 0)
            .updating($adjusting) { _, active, _ in active = true }
            .onChanged { g in
                let travel = max(width - knob, 1)
                if dragStart == nil {
                    onDragBegin?()
                    let press = ((g.startLocation.x - knob / 2) / travel).clamped(to: 0...1)
                    dragStart = relative || abs(press - fraction) <= 0.03 ? fraction : press
                }
                let mods = NSEvent.modifierFlags
                let delta = g.translation.width / travel * (mods.contains(.option) ? 0.25 : 1)
                var v = scale.value((dragStart ?? fraction) + delta)
                if mods.contains(.shift), snap > 0 { v = (v / snap).rounded() * snap }
                value = v.clamped(to: range)
            }
            .onEnded { _ in dragStart = nil; onCommit() }
    }

    private var track: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let knobW: CGFloat = m.exportStyle ? 14 : (editor ? 10 : Theme.Metric.knobSize.width)
            let x = fraction * (w - knobW) + knobW / 2
            ZStack(alignment: .leading) {
                Group {
                    if m.exportStyle {
                        Capsule().fill(Color(hex: 0x585859))
                            .overlay(alignment: .leading) {
                                Capsule().fill(Theme.secondaryText)
                                    .frame(width: max(0, x - knobW / 2))
                            }
                    } else if let g = trackGradient {
                        Capsule().fill(LinearGradient(colors: g, startPoint: .leading, endPoint: .trailing))
                    } else {
                        Capsule().fill(editor ? Color.white.opacity(0.28) : Theme.ground)
                    }
                }
                .frame(height: editor ? 2 : m.trackHeight)
                .padding(.horizontal, knobW / 2)
                if editor, trackGradient == nil, usable.isEmpty {
                    let origin = zeroFraction * (w - knobW) + knobW / 2
                    Capsule().fill(Theme.accent)
                        .frame(width: abs(x - origin), height: 2)
                        .offset(x: min(origin, x))
                }
                ForEach(Array(usable.enumerated()), id: \.offset) { _, usable in
                    let lo = scale.fraction(usable.lowerBound)
                    let hi = scale.fraction(usable.upperBound)
                    Capsule().fill(Theme.Ink.tertiary.opacity(0.35))
                        .frame(width: max((hi - lo) * (w - knobW), 3), height: 5)
                        .offset(x: lo * (w - knobW) + knobW / 2)
                        .allowsHitTesting(false)
                }
                // Zero tick, only when zero is not at an end.
                if zeroFraction > 0.001 && zeroFraction < 0.999 && abs(fraction - zeroFraction) > 0.02 {
                    Rectangle().fill(Theme.text.opacity(0.55)).frame(width: 1, height: 6)
                        .offset(x: zeroFraction * (w - knobW) + knobW / 2 - 0.5)
                }
                RoundedRectangle(cornerRadius: editor || m.exportStyle ? 7 : Theme.Metric.knobRadius, style: .continuous)
                    .fill(Theme.knob)
                    .frame(width: knobW, height: editor || m.exportStyle ? knobW : Theme.Metric.knobSize.height)
                    .scaleEffect(editor && (trackHovered || adjusting) ? 1.2 : 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: trackHovered)
                    .offset(x: x - knobW / 2)
            }
            .frame(height: geo.size.height)
            .contentShape(Rectangle())
            .onHover { if editor { trackHovered = $0 } }
            .gesture(scrub(width: w, knob: knobW))
            .preference(key: AdjustmentDragKey.self, value: adjusting)
            .simultaneousGesture(TapGesture(count: 2).onEnded { resetValue() })
        }
        .frame(height: editor ? 19 : m.rowHeight)
    }

    private var valueField: some View {
        Group {
            if editing {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .font(valueFont)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.text)
                    .focused($focused)
                    .onAppear { focused = true }
                    .onExitCommand { editing = false }
                    .onSubmit { commitText() }
                    .onChange(of: focused) { _, f in if !f { commitText() } }
            } else if editor {
                Text(format(value))
                    .font(valueFont)
                    .foregroundStyle(abs(value - zero) > 0.000001 ? Theme.accent : Theme.text)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(scrub(width: 520, relative: true).exclusively(before:
                        TapGesture().onEnded { text = format(value); editing = true }))
                    .preference(key: AdjustmentDragKey.self, value: adjusting)
                    .help(L("Click to type, drag to fine-tune", zh: "单击输入，左右拖动微调"))
            } else {
                Text(format(value))
                    .font(valueFont)
                    .foregroundStyle(Theme.text)
                    .contentShape(Rectangle())
                    .onTapGesture { text = format(value); editing = true; focused = true }
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .onHover { if editor { valueHovered = $0 } }
        .frame(height: editor ? max(22, 17 * interfaceScale) : m.valueInPill ? (m.exportStyle ? m.rowHeight : Theme.Metric.controlHeight) : nil)
        .background {
            if editor {
                RoundedRectangle(cornerRadius: 5)
                    .fill(editing ? Color.black.opacity(0.3) : Color.white.opacity(valueHovered ? 0.1 : 0))
                    .overlay { if editing { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.accent) } }
            } else if m.valueInPill {
                RoundedRectangle(cornerRadius: m.exportStyle ? 7 : Theme.Metric.fieldRadius, style: .continuous)
                    .fill(m.exportStyle ? Theme.exportField : Theme.pill)
            }
        }
    }

    private func commitText() {
        guard editing else { return }
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if input != format(value), let v = parse(input), v.isFinite {
            value = v.clamped(to: range)
            onCommit()
        }
        editing = false
    }
}

/// The checkbox: a small square with a 1 pt border, filled with the accent
/// when it is on.
///
/// The reference drawing's 5 pt square inside a 16 pt target was not readable
/// or reliably clickable on a laptop. Both values now come from product
/// accessibility tokens: 10 pt of visible state inside a 28 pt target.
struct CheckBox: View {
    @Environment(\.editorSections) private var editor
    @Binding var isOn: Bool
    var body: some View {
        Button { isOn.toggle() } label: {
            if editor {
                SelectionMark(checked: isOn).frame(width: 24, height: 22).contentShape(Rectangle())
            } else {
                ZStack {
                    // Off, this is an empty box; drawn in `text` it was a bright
                    // white square and the loudest mark in its row, which put
                    // more emphasis on an unchecked option than on the label
                    // naming it. The accent still carries "on" — the empty state
                    // is metadata and is inked like it.
                    RoundedRectangle(cornerRadius: 1)
                        .stroke(isOn ? Theme.accent : Theme.Ink.tertiary, lineWidth: 1)
                    if isOn { RoundedRectangle(cornerRadius: 0.5).fill(Theme.accent).padding(1.6) }
                }
                .frame(width: Theme.Metric.checkbox, height: Theme.Metric.checkbox)
                .frame(width: Theme.Metric.controlHitTarget, height: Theme.Metric.controlHitTarget)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }
}

/// Label at the left, checkbox at the right — Grain, Halation, Glare and Lens
/// Correction.
///
/// `enabled` is the PRD's "if one option is non-selectable, both the text and
/// the input pill is greyed across the app", and it is one modifier on the
/// row rather than a colour each half has to remember (`View.rowEnabled(_:)`).
struct ToggleRow: View {
    @Environment(\.editorSections) private var editor
    let label: String
    @Binding var isOn: Bool
    /// Which of the two v3 densities this row is in: Film's 10.5 (the
    /// default, and the EDR row's) or Camera's 9.
    var labelFont: Font = Theme.Font.label
    var enabled = true
    var reason: String = ""
    /// One line under the label, in the metadata ink, for a switch whose
    /// **scope** is not guessable from where it sits.
    ///
    /// A checkbox on a panel implies "this changes what the panel is about",
    /// and most of them do. The ones that do not — a switch that changes the
    /// render everywhere rather than only the thing above it — read as
    /// view settings and get used as if they were. Saying so costs a 9.5 pt
    /// line and is the difference between a control and a guess.
    var sublabel: String = ""
    /// What it does, for the hover. Distinct from `reason`, which is why it
    /// cannot be used right now.
    var help: String = ""

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(editor ? Theme.inspectorLabel : labelFont).foregroundStyle(Theme.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !sublabel.isEmpty {
                    Text(sublabel).font(Theme.Font.sublabel).foregroundStyle(Theme.Ink.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            // The box's target is wider than its ink, so it is pulled back
            // to put the *square* on the row's trailing inset rather than
            // the padding around it.
            CheckBox(isOn: $isOn)
                .padding(.trailing, editor ? -4 : -(Theme.Metric.controlHitTarget - Theme.Metric.checkbox) / 2)
        }
        // A row with a sublabel is two lines and sizes itself; one without is
        // the drawing's fixed row, unchanged.
        .frame(height: sublabel.isEmpty ? Theme.Metric.toggleRowHeight : nil)
        .frame(minHeight: sublabel.isEmpty ? nil : Theme.Metric.toggleRowHeight)
        .rowEnabled(enabled, because: reason)
        .help(help)
    }
}
