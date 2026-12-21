//  SectionHeader.swift — disclosure triangle, title, "•••" — the row every
//  section in both rails starts with, and the well a list sits in.
//
//  The editor uses one scaled title size. Export can supply its own font.
//  Camera and Film can also show a reset action beside the menu.
//  It is `action`, an explicit title-and-handler pair rather than a Boolean,
//  because handoff §8.3 leaves reset *scope* unresolved: a bare arrow that
//  might reset a slider or might reset a whole section is the ellipsis
//  problem again, so a caller that wants one has to say in words what it
//  resets, and that sentence becomes the tooltip.
//
import SwiftUI

extension EnvironmentValues {
    @Entry var editorSections = false
}

/// The disclosure button owns the header, with independent actions above it.
/// Only the title line needs to leave space for the trailing controls.
private struct EditorSectionHeader: View {
    let title: String
    let systemImage: String?
    let key: String
    @Binding var expanded: Bool
    let note: String?
    let headerPreview: AnyView?
    let action: SectionAction?
    let menu: (() -> AnyView)?
    let toggle: Binding<Bool>?
    let toggleHelp: String
    let height: CGFloat
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var reservesReset: Bool { action?.enabled == true || (toggle != nil && action != nil) }

    private var trailing: CGFloat {
        6 + (menu == nil ? 0 : 28) + (toggle == nil ? 0 : 28)
            + (reservesReset ? 28 : 0)
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            Button {
                let duration = expanded ? 0.18 : 0.23
                withAnimation(reduceMotion ? nil : .easeInOut(duration: duration)) { expanded.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .medium))
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            if let systemImage { Image(systemName: systemImage) }
                            Text(title).lineLimit(1).minimumScaleFactor(0.85)
                        }
                        .font(.system(size: 11 * InterfaceScaleStore.shared.scale.factor, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .padding(.trailing, headerPreview == nil ? trailing : 0)
                        if let note {
                            Text(note).lineLimit(1).truncationMode(.middle)
                                .font(.system(size: 10 * InterfaceScaleStore.shared.scale.factor))
                                .foregroundStyle(Theme.secondaryText)
                                .help(note)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let headerPreview {
                        headerPreview
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .padding(.trailing, trailing)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 9)
                .frame(height: height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("section.\(key).disclosure")
            .accessibilityValue(expanded ? L("Expanded", zh: "已展开") : L("Collapsed", zh: "已折叠"))

            HStack(spacing: 0) {
                if let toggle {
                    Button { toggle.wrappedValue.toggle() } label: {
                        SelectionMark(checked: toggle.wrappedValue)
                            .frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(toggleHelp)
                    .accessibilityRepresentation {
                        Toggle(title, isOn: toggle).toggleStyle(.checkbox)
                            .accessibilityIdentifier("section.\(key).toggle")
                    }
                }
                if let action, action.enabled {
                    Button(action: action.perform) {
                        Image(systemName: action.systemImage).font(.system(size: 12, weight: .medium))
                            .frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(action.help).accessibilityLabel(action.help)
                    .accessibilityIdentifier("section.\(key).reset")
                } else if reservesReset {
                    Color.clear.frame(width: 28, height: 28).allowsHitTesting(false)
                }
                if let menu {
                    Menu { menu() } label: {
                        Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold))
                            .frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L("More", zh: "更多") + " · " + title)
                    .accessibilityIdentifier("section.\(key).menu")
                }
            }
            .foregroundStyle(Theme.secondaryText)
            .padding(.trailing, 6)
            .frame(height: height)
            .offset(y: note == nil || headerPreview != nil ? 0 : -8.5)
        }
        .frame(height: height)
        .background(Color.white.opacity(hovered ? 0.055 : 0))
        .overlay(alignment: .leading) {
            if expanded {
                Capsule().fill(Theme.accent).frame(width: 2.5)
                    .padding(.vertical, 8).allowsHitTesting(false)
            }
        }
        .onHover { hovered = $0 }
    }
}

struct SectionMetrics {
    var headerHeight: CGFloat = Theme.Metric.headerHeight
    /// Air between the header and the content under it. **Zero on the
    /// editor's rails**: `headerHeight` was measured from one hairline to the
    /// content below it, so the gap is already inside it.
    var headerToWell: CGFloat = 0
    /// Air under the content, before the next hairline.
    var wellToHeader: CGFloat = Theme.Metric.sectionBottom
    var titleFont: Font? = nil
    var exportStyle = false
}

/// A direct affordance on a section header, beside its menu. v3 draws one on
/// Camera and Film; `help` is required and is what makes the arrow legible —
/// see the note at the top of this file about §8.3.
struct SectionAction {
    let systemImage: String
    let help: String
    let enabled: Bool
    let perform: () -> Void

    init(systemImage: String = "arrow.counterclockwise", help: String,
         enabled: Bool = true, perform: @escaping () -> Void) {
        self.systemImage = systemImage; self.help = help
        self.enabled = enabled; self.perform = perform
    }
}

struct SectionHeader: View {
    let title: String
    var systemImage: String? = nil
    @Binding var expanded: Bool
    var action: SectionAction? = nil
    var menu: (() -> AnyView)? = nil
    var metrics = SectionMetrics()
    /// Metadata at the header's trailing end, before its buttons — what a
    /// measurement was taken on (Latitude's film and paper).
    var note: String? = nil
    /// **The section's own switch**, as a checkbox at the trailing end: Film
    /// Edge and Date Back (2026-10-01 drawings), each of which is a thing the
    /// frame has or has not, and whose rows mean nothing while it has not.
    var toggle: Binding<Bool>? = nil
    var toggleHelp: String = ""

    var body: some View {
        HStack(spacing: 0) {
            Button { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } } label: {
                Group {
                    if metrics.exportStyle {
                        Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.secondaryText)
                    } else {
                        Triangle()
                            .stroke(Theme.text, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
                            .frame(width: Theme.Metric.disclosure.width, height: Theme.Metric.disclosure.height)
                    }
                }
                    .rotationEffect(.degrees(expanded ? 0 : -90))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, metrics.exportStyle ? 17 : Theme.Metric.headerLeading)
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(Theme.text)
                    .frame(width: Theme.Metric.sectionIcon + 4, height: Theme.Metric.sectionIcon)
                    .padding(.leading, 8)
            }
            Text(title)
                .font(metrics.titleFont ?? Theme.Font.sectionTitle)
                .foregroundStyle(Theme.text)
                .padding(.leading, Theme.Metric.headerTitleGap)
                .fixedSize()
            Spacer(minLength: 4)
            if let note {
                if metrics.exportStyle {
                    Text(note).font(Theme.Font.Export.pill).foregroundStyle(Theme.secondaryText)
                        .lineLimit(1).truncationMode(.tail).help(note)
                        .padding(.trailing, action == nil && menu == nil && toggle == nil ? 20 : 2)
                } else {
                    FittingLine(text: note, size: 9, color: Theme.Ink.tertiary, alignment: .trailing)
                        .padding(.trailing, action == nil && menu == nil && toggle == nil ? Theme.Metric.headerTrailing : 2)
                        .layoutPriority(1)
                }
            }
            if let toggle {
                // The box's ink sits on the rows' trailing inset, so it lines
                // up with every checkbox in the section under it; its target
                // is wider than its ink, which is the pull-back.
                CheckBox(isOn: toggle)
                    .help(toggleHelp)
                    .padding(.trailing, action == nil && menu == nil
                             ? Theme.Metric.rowInset - (Theme.Metric.controlHitTarget - Theme.Metric.checkbox) / 2
                             : 0)
            }
            if let action {
                Button(action: action.perform) {
                    Image(systemName: action.systemImage)
                        .font(.system(size: Theme.Metric.resetIcon, weight: .regular))
                        .foregroundStyle(Theme.text)
                        // 9 pt of ink inside a 26 pt target: §3 and §6 both
                        // require the hit region to be independent of how
                        // small the drawing sets the glyph.
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .rowEnabled(action.enabled)
                .help(action.help)
            }
            if let menu {
                Menu { menu() } label: {
                    EllipsisGlyph().frame(width: 15, height: 3).padding(8).contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.trailing, metrics.exportStyle ? 12 : Theme.Metric.headerTrailing - 8)
            }
            // **No menu, no glyph.** There used to be an inert `EllipsisGlyph`
            // here for a section that passes none, because the drawing draws
            // "..." on every header it has. But it is pixel-for-pixel the live
            // one, so the only way to learn which is which is to click both —
            // the same trap as the dotted circle that came off the grade
            // rail's header, and the user's question about that one was "I
            // still have no idea what it can do and why it exists". A section
            // with nothing to put in a menu is better off saying so by being
            // quiet.
        }
        .frame(height: metrics.headerHeight + CGFloat(WorkflowPreferences.shared.value.display.density) * 4)
        .contentShape(Rectangle())
    }
}

struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

struct EllipsisGlyph: View {
    var body: some View {
        HStack(spacing: 3) { ForEach(0..<3, id: \.self) { _ in Circle().fill(Theme.text).frame(width: 3, height: 3) } }
    }
}

/// The rounded well a list sits in.
///
/// On the editor's rails there are exactly two of these — the film list and
/// the print list — and everything else sits directly on the rail. That is
/// the drawing: a well is now what holds a *choice from a set*, not what
/// holds a group of controls.
///
/// `inset` is how far the well is held off the rail's own edges, and it is a
/// parameter rather than a constant because the two drawings disagree: the
/// editor's wells are 4 pt in and the export page's are its own
/// `Export.wellInset`. It used to be `Theme.Metric.wellInset` for both, which
/// meant the export page silently followed the editor's number.
struct Well<Content: View>: View {
    var padding: CGFloat = Theme.Metric.wellPadding
    var vertical: CGFloat = 10
    var inset: CGFloat = Theme.Metric.wellInset
    var radius: CGFloat = Theme.Metric.wellRadius
    /// Whether the plate is drawn at all.
    ///
    /// A well means "these rows are a *list*, and the plate is its edge" — a
    /// film catalogue, a recipe list. It does not mean "these rows belong to
    /// the same section", which is what the hairline above them already says.
    /// The export page had a plate under every group, so Location, Naming,
    /// Format and Summary each read as a grey block rather than as rows, and
    /// four blocks in a column read as one. Its drawing puts a plate under
    /// the recipe list and nothing else; `fill: false` is the rest.
    var fill: Bool = true
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .padding(.horizontal, padding)
            .padding(.vertical, vertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if fill {
                    RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.well)
                }
            }
            .padding(.horizontal, inset)
    }
}

/// A section: header + collapsible well. `expanded` persists per key.
struct PanelSection<Content: View>: View {
    let title: String
    var systemImage: String? = nil
    let key: String
    var initiallyExpanded = true
    var action: SectionAction? = nil
    var menu: (() -> AnyView)? = nil
    /// See `SectionMetrics` — the editor's panels unless a page says otherwise.
    var metrics = SectionMetrics()
    var note: String? = nil
    /// What the header says **while the section is folded**: the one-line
    /// summary a switched section folds to (`135 · Strip`, `LCD · ’26 10 1`).
    /// `note` wins when both are set.
    var foldedNote: String? = nil
    let headerPreview: AnyView?
    var toggle: Binding<Bool>? = nil
    var toggleHelp: String = ""
    @ViewBuilder var content: () -> Content
    @AppStorage private var savedExpansion: Bool
    // AppStorage notifications can arrive outside the click's animation
    // transaction. Drive the disclosure locally and persist the same value.
    @State private var localExpansion: Bool?
    private var expanded: Bool { localExpansion ?? savedExpansion }
    private var disclosure: Binding<Bool> {
        Binding(get: { expanded }, set: { value in
            localExpansion = value
            savedExpansion = value
        })
    }
    @Environment(\.editorSections) private var editor

    init(_ title: String, systemImage: String? = nil, key: String, initiallyExpanded: Bool = true,
         action: SectionAction? = nil,
         menu: (() -> AnyView)? = nil, metrics: SectionMetrics = SectionMetrics(),
         note: String? = nil, foldedNote: String? = nil, headerPreview: AnyView? = nil,
         toggle: Binding<Bool>? = nil, toggleHelp: String = "",
         @ViewBuilder content: @escaping () -> Content) {
        self.note = note
        self.foldedNote = foldedNote
        self.headerPreview = headerPreview
        self.toggle = toggle; self.toggleHelp = toggleHelp
        self.title = title; self.systemImage = systemImage; self.key = key
        self.initiallyExpanded = initiallyExpanded; self.action = action
        self.menu = menu; self.metrics = metrics
        self.content = content
        _savedExpansion = AppStorage(wrappedValue: initiallyExpanded, Session.uiKey + "section.\(key)")
    }

    var body: some View {
        let summary = note ?? (expanded ? nil : foldedNote)
        let density = WorkflowPreferences.shared.value.display.density
        let base: CGFloat = editor ? (summary == nil ? 36 : 53) : metrics.headerHeight
        let height = base + CGFloat(density) * 4
        VStack(spacing: 0) {
            if editor {
                EditorSectionHeader(title: title, systemImage: systemImage, key: key, expanded: disclosure,
                                    note: summary, headerPreview: headerPreview, action: action, menu: menu, toggle: toggle,
                                    toggleHelp: toggleHelp, height: height)
            } else {
                SectionHeader(title: title, systemImage: systemImage, expanded: disclosure,
                              action: action, menu: menu, metrics: metrics, note: summary,
                              toggle: toggle, toggleHelp: toggleHelp)
            }
            if expanded {
                // The user's height when a divider has been dragged
                // (`SectionLayout.swift`); intrinsic, and measured, otherwise.
                content()
                    .padding(.top, metrics.headerToWell)
                    .padding(.bottom, metrics.wellToHeader)
                    .sectionSized(key, header: height) { total in
                        SectionLayoutStore.shared.measured[key] = total
                    }
                    .transition(editor ? .modifier(active: SectionReveal(progress: 0),
                                                   identity: SectionReveal(progress: 1)) : .opacity)
            }
        }
        .background(Color.white.opacity(editor && expanded ? 0.025 : 0))
        .onChange(of: savedExpansion) { _, value in
            if localExpansion != value { localExpansion = nil }
        }
    }
}

// Reveal at natural size so controls don't stretch or reflow during disclosure.
private struct SectionReveal: ViewModifier {
    let progress: CGFloat
    func body(content: Content) -> some View {
        content
            .mask { Rectangle().scaleEffect(x: 1, y: progress, anchor: .top) }
            .opacity(0.45 + 0.55 * progress)
    }
}


/// One line of `·`-separated parts that is never clipped (2026-09-28).
///
/// The parts come in falling order of importance — a file, then its size,
/// colour and render time; a film, then its paper — so when there is not
/// room for all of them the line drops parts from the end, whole parts and
/// never letters, down to nothing. The whole line is always the tooltip.
///
/// The choice is made **in the layout pass** (`LongestThatFits`), against the
/// width actually offered. Two earlier versions did not hold: `ViewThatFits`
/// kept choosing a shorter line than the space allowed, and a measured
/// `@State` width chose one layout pass late, so the bar settled on the
/// shortest line.
struct FittingLine: View {
    let text: String
    /// The role's size before the interface scale, as `Theme.Font` declares it.
    var size: CGFloat = 9
    let color: Color
    var alignment: Alignment = .leading

    static func candidates(_ text: String) -> [String] {
        let parts = text.components(separatedBy: " · ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard parts.count > 1 else { return [text] }
        return (1...parts.count).reversed().map { parts.prefix($0).joined(separator: "  ·  ") }
    }

    var body: some View {
        LongestThatFits(alignment: alignment) {
            ForEach(Array(Self.candidates(text).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: size * InterfaceScaleStore.shared.scale.factor, weight: .bold))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .clipped()
        .help(text)
    }
}

/// Shows the first subview whose ideal width fits the width it is offered,
/// or none. Takes all the width it is offered; the rest are parked outside
/// its bounds, where the `.clipped()` of its user hides them.
struct LongestThatFits: Layout {
    var alignment: Alignment = .leading

    private func chosen(_ subviews: Subviews, width: CGFloat) -> Int? {
        subviews.indices.first { subviews[$0].sizeThatFits(.unspecified).width <= width + 0.5 }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        // Flexible: whatever it is offered, and nothing when asked its ideal.
        return CGSize(width: proposal.width ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let pick = chosen(subviews, width: bounds.width)
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            guard index == pick else {
                subviews[index].place(at: CGPoint(x: bounds.maxX + 10_000, y: bounds.minY),
                                      proposal: ProposedViewSize(size))
                continue
            }
            let x: CGFloat = switch alignment.horizontal {
            case .trailing: bounds.maxX - size.width
            case .center: bounds.midX - size.width / 2
            default: bounds.minX
            }
            subviews[index].place(at: CGPoint(x: x, y: bounds.midY - size.height / 2),
                                  proposal: ProposedViewSize(size))
        }
    }
}

struct SelectionMark: View {
    let checked: Bool
    var thumbnail = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: thumbnail ? 4.7 : 4, style: .continuous)
        let fill = checked ? Theme.exportAccent : Color(hex: 0x282829).opacity(0.9)
        let edge = checked ? Theme.exportAccent : Color.white.opacity(thumbnail ? 0.82 : 0.34)
        shape.fill(fill)
            .overlay(shape.strokeBorder(edge, lineWidth: thumbnail ? 1.3 : 1))
            .overlay {
                if checked {
                    Path { path in
                        path.move(to: CGPoint(x: 0.75, y: 3.5))
                        path.addLine(to: CGPoint(x: 3.8, y: 6.55))
                        path.addLine(to: CGPoint(x: 9.25, y: 0.35))
                    }.stroke(Color(hex: 0x282625), style: StrokeStyle(lineWidth: 1.85, lineCap: .round, lineJoin: .round))
                        .frame(width: 10, height: 7)
                }
            }
            .frame(width: thumbnail ? 18 : 16, height: thumbnail ? 18 : 16)
            .background(shape.fill(Color.black.opacity(thumbnail ? 0.38 : 0)).padding(-1))
            .accessibilityHidden(true)
    }
}
