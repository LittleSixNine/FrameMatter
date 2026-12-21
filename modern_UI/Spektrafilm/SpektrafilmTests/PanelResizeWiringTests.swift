//  PanelResizeWiringTests.swift — the editor's end of the resizable panels.
//
//  `Controls/PanelResize.swift` owns the range and the grip and is tested by
//  whoever owns it; what this pins is the *editor's* use of it, which is the
//  half that can silently disagree:
//
//  * the bounds the editor ships, and that the standard is still the drawing's
//    width — a fresh install has to measure what every snapshot before the
//    panels were resizable measured;
//  * the relationship between a panel's width and the width the colour balance
//    triangle sizes itself against, which is a *derived* number and was a
//    constant until it had to stop being one.

import SwiftUI
import XCTest

@MainActor
final class PanelResizeWiringTests: XCTestCase {

    func testLongSliderTrackValueDragAndTitleReset() async throws {
        let session = Session()
        var begins = 0, commits = 0
        let binding = Binding<Double>(get: { session.params.effects.grain },
                                      set: { session.params.effects.grain = $0 })
        binding.wrappedValue = 1
        let slider = ScrubSlider(label: "Grain", value: binding, range: 0...2, zero: 1,
                                 onDragBegin: { begins += 1 }, onCommit: { commits += 1 })
            .environment(\.editorSections, true)
            .frame(width: 280, height: 100, alignment: .top)
        let host = NSHostingView(rootView: slider)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 280, height: 100),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ count: Int = 1) throws {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1)))
        }
        try send(.leftMouseDown, 32, 68)
        try send(.leftMouseUp, 32, 68)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(binding.wrappedValue, 0.2, accuracy: 0.02)
        try send(.leftMouseDown, 240, 89)
        try send(.leftMouseDragged, 266, 89)
        try send(.leftMouseUp, 266, 89)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(binding.wrappedValue, 0.3, accuracy: 0.02)
        XCTAssertEqual(begins, 2)
        XCTAssertEqual(commits, 2)
        for count in 1...2 {
            try send(.leftMouseDown, 14, 89, count)
            try send(.leftMouseUp, 14, 89, count)
        }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(binding.wrappedValue, 1)
        XCTAssertEqual(commits, 3)
    }

    func testEditorHeaderButtonsDoNotDiscloseTheSection() async throws {
        let suite = "header-" + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let key = Session.uiKey + "section." + GrainSection.key
        prefs.set(false, forKey: key)
        let session = Session()
        session.params.effects.grain = 1.5
        func panel<V: View>(_ content: V) -> AnyView {
            AnyView(content.environment(\.editorSections, true)
                .defaultAppStorage(prefs)
                .frame(width: 280, height: 240, alignment: .top))
        }
        let host = NSHostingView(rootView: panel(GrainSection(session: session)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 280, height: 240),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        func click(_ x: CGFloat) async throws {
            host.layoutSubtreeIfNeeded()
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 222),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(80))
        }
        try await click(204) // toggle
        XCTAssertFalse(session.params.grainActive)
        XCTAssertFalse(prefs.bool(forKey: key))
        try await click(232) // reset
        XCTAssertTrue(session.params.grainActive)
        XCTAssertEqual(session.params.effects.grain, 1)
        XCTAssertFalse(prefs.bool(forKey: key))
        try await click(148) // empty title area
        XCTAssertTrue(prefs.bool(forKey: key))
        try await click(204) // toggle stays put after reset disappears
        XCTAssertFalse(session.params.grainActive)
        XCTAssertTrue(prefs.bool(forKey: key))

        let edgeKey = Session.uiKey + "section." + FilmEdgeSection.key
        prefs.set(false, forKey: edgeKey)
        session.params.filmEdge.frameNumber = 17
        session.params.filmEdge.frameSeed = 736
        host.rootView = panel(FilmEdgeSection(session: session))
        try await click(232)
        XCTAssertTrue(session.params.filmEdge.active)
        XCTAssertFalse(prefs.bool(forKey: edgeKey))
        try await click(260)
        XCTAssertFalse(session.params.filmEdge.active)
        XCTAssertEqual(session.params.filmEdge.frameNumber, 17)
        XCTAssertEqual(session.params.filmEdge.frameSeed, 736)
        XCTAssertFalse(prefs.bool(forKey: edgeKey))

        let dateKey = Session.uiKey + "section." + DateBackSection.key
        prefs.set(false, forKey: dateKey)
        host.rootView = panel(DateBackSection(session: session))
        try await click(232)
        XCTAssertTrue(session.params.dateBack.active)
        XCTAssertFalse(prefs.bool(forKey: dateKey))
    }

    func testEditorSummaryAddsOneLineAndLeavesRoomAtMinimumWidth() {
        let width = Theme.Metric.rightPanelRange.narrowest
        let scale = InterfaceScaleStore.shared.scale
        defer { InterfaceScaleStore.shared.scale = scale }
        for current in InterfaceScale.allCases {
            InterfaceScaleStore.shared.scale = current
            func measure(_ note: String?) -> CGSize {
                let section = PanelSection("Film", key: "test.editorHeader", initiallyExpanded: false,
                    action: SectionAction(help: "Reset") {}, menu: { AnyView(Text("More")) },
                    note: note) { EmptyView() }.environment(\.editorSections, true)
                return NSHostingController(rootView: section).sizeThatFits(in: CGSize(width: width, height: 200))
            }
            let single = measure(nil)
            let summary = measure("Kodak Professional Portra Endura")
            XCTAssertLessThanOrEqual(summary.width, width + 0.5)
            XCTAssertGreaterThanOrEqual(single.height, 32)
            XCTAssertGreaterThan(summary.height, single.height + 12)
        }
    }

    /// The standard is the drawing's own width, and the bounds contain it.
    ///
    /// `PanelWidthRange` clamps a standard that falls outside its own bounds,
    /// so a range written the wrong way round would not fail here — it would
    /// come back with a different standard. This asserts all three.
    func testTheRangesKeepTheDrawingAsTheStandard() {
        let left = Theme.Metric.leftPanelRange
        XCTAssertEqual(left.standard, Theme.Metric.leftPanelWidth)
        XCTAssertLessThan(left.narrowest, left.standard)
        XCTAssertGreaterThan(left.widest, left.standard)

        let right = Theme.Metric.rightPanelRange
        XCTAssertEqual(right.standard, Theme.Metric.rightPanelWidth)
        XCTAssertLessThan(right.narrowest, right.standard)
        XCTAssertGreaterThan(right.widest, right.standard)
    }

    /// The floors the captures found, so a later edit cannot quietly go below
    /// them.
    ///
    /// **These are measured, not chosen.** Both rails' narrow ends are set by
    /// one control each, and each was found by capturing at a series of
    /// widths: the left by the AE Method pill, whose longest value is
    /// `center-weighted (legacy)`; the right by the colour balance tab row,
    /// which ellipsized at 276 and fit at 286. The test asserts the *bounds*,
    /// not the strings — what it protects is that a narrowest which truncates
    /// never ships again.
    ///
    /// The left figure changed with the 2026-09-17 drawing and had to: the old
    /// 316 was measured on a 328 pt panel whose rows were inset 9 and whose
    /// labels were 70 pt of 11 pt semibold. The new rail is 254 with an 18 pt
    /// inset and a 74 pt label column, so the pill's own floor is
    /// `rowInset × 2 + sliderLabelWidth` plus the longest string — 110 pt of
    /// it at 10.5 pt — and 232 is that with air.
    func testTheBoundsStayAboveWhatTheContentMeasured() {
        let aeFloor = 2 * Theme.Metric.rowInset + Theme.Metric.sliderLabelWidth + 110
        XCTAssertGreaterThanOrEqual(Theme.Metric.leftPanelRange.narrowest, aeFloor,
                                    "the AE Method pill truncates below \(aeFloor)")
        // The right rail's floor is Film Format's pill rows at the largest
        // interface scale, which nothing in them can give back.
        let pillFloor = 2 * Theme.Metric.rowInset + 96 * InterfaceScale.large.factor + Theme.Metric.pickerWidth
        XCTAssertGreaterThanOrEqual(Theme.Metric.rightPanelRange.narrowest, pillFloor,
                                    "Film Format's pill rows are wider than the rail below \(pillFloor)")
        XCTAssertGreaterThanOrEqual(Theme.Metric.rightPanelRange.narrowest, 280,
                                    "the colour balance tab row is past what 0.85 scale covers")
        // And the widest ends stay where the controls stop growing, rather than
        // drifting into "as wide as the window".
        XCTAssertLessThanOrEqual(Theme.Metric.leftPanelRange.widest, 420)
        XCTAssertLessThanOrEqual(Theme.Metric.rightPanelRange.widest, 364)
    }

    /// The colour balance wheels and the panel they sit in are the same
    /// number, arrived at from one place.
    ///
    /// `assumedWidth` is the fallback for a caller with no panel width to give,
    /// and it has to *be* the editor's own panel — otherwise a test, or the
    /// export page, would check the triangle against a well the editor never
    /// draws. The editor passes `interior(panelWidth:)` with its live width.
    func testTheColourBalanceWidthFollowsThePanel() {
        XCTAssertEqual(ColorBalanceLayout.assumedWidth,
                       ColorBalanceLayout.interior(panelWidth: Theme.Metric.rightPanelWidth),
                       "the wheels' fallback is not what the drawing's panel gives them")
        // 288 − 2 × 12: the 2026-09-17 drawing's rail, less the inset the
        // section pads with. The triangle is not in a well any more — the
        // drawing keeps two wells in the whole interface and both are on the
        // left rail.
        XCTAssertEqual(ColorBalanceLayout.assumedWidth, 264, accuracy: 0.001)

        // It has to actually move with the panel, and a narrower panel must
        // give the wheels less room — a `max()` anywhere in there would make
        // the narrow end silently stop working.
        let narrow = ColorBalanceLayout.interior(panelWidth: Theme.Metric.rightPanelRange.narrowest)
        let wide = ColorBalanceLayout.interior(panelWidth: Theme.Metric.rightPanelRange.widest)
        XCTAssertLessThan(narrow, ColorBalanceLayout.assumedWidth)
        XCTAssertGreaterThan(wide, ColorBalanceLayout.assumedWidth)

        // And the triangle has to report that it still fits at the narrow end,
        // which is the wheels' own floor and not the tab row's.
        XCTAssertTrue(ColorBalanceLayout.threeWay(width: narrow).fits,
                      "the triangle does not fit at the panel's narrowest")
    }

    /// Nothing the Parameters rail shows is wider than the rail's narrowest.
    ///
    /// Reported 2026-10-09: dragged narrow, the rail's hairlines and its
    /// divider stopped agreeing with its edge. A rail is a `.frame(width:)`
    /// around its content, and a frame **centres** a child that will not
    /// shrink to it: Film Format's "Set by Film Edge" row was three
    /// `.fixedSize()` texts, 286 pt of them at the default scale and 317 at
    /// 130 %, so below that the card and every rule in it were wider than the
    /// frame the divider is drawn on, by half the excess on each side.
    ///
    /// Every section open, the strengths shown, each film edge format, both
    /// languages, the three interface scales: the rail's **least** width,
    /// which is what a fixed-size row raises.
    func testNothingOnTheParametersRailIsWiderThanItsNarrowest() {
        let s = Session()
        let d = UserDefaults.standard
        let open = ["latitude", "camera", "filmFormat", "scenePlacement", "wb2", "exposure2", "curve", "colorbalance"]
            .map { Session.uiKey + "section." + $0 } + [Session.decoupleEffectsKey]
        let keys = open
        let saved = keys.map { d.object(forKey: $0) }
        let language = Localization.shared.language
        let scale = InterfaceScaleStore.shared.scale
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { d.set(value, forKey: key) } else { d.removeObject(forKey: key) }
            }
            Localization.shared.language = language
            InterfaceScaleStore.shared.scale = scale
        }
        for key in open { d.set(true, forKey: key) }

        let narrowest = Theme.Metric.rightPanelRange.narrowest
        for scale in InterfaceScale.allCases {
            InterfaceScaleStore.shared.scale = scale
            for setting in [LanguageSetting.english, .simplifiedChinese] {
                Localization.shared.language = setting
                for tab in ParametersTab.allCases {
                    s.showInspector(tab)
                    // Off, then on in each format: the row names the format.
                    let edges: [FilmEdgeFormat?] = tab == .preDev ? [nil] + FilmEdgeFormat.allCases.map { $0 } : [nil]
                    for format in edges {
                        var p = s.params
                        p.filmEdge.active = format != nil
                        p.filmEdge.format = format ?? .f135
                        s.params = p
                        let least = NSHostingController(rootView: RightPanel(session: s))
                            .sizeThatFits(in: CGSize(width: 1, height: 4000)).width
                        XCTAssertLessThanOrEqual(
                            least, narrowest + 0.5,
                            "\(scale.label) \(setting) \(tab) film edge \(format?.rawValue ?? "off"): "
                                + "the rail needs \(least) pt and may be \(narrowest)")
                    }
                }
            }
        }
    }

    func testPresetLibraryUsesTheRemainingPanelHeightWithOneScrollView() async throws {
        let suite = "preset-layout-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = Session(clipboardDefaults: defaults)
        for i in 0..<12 {
            try session.storeDevelopPreset(DevelopPreset(name: "Preset " + String(i), source: Sidecar()))
        }
        session.showInspector(.presets)
        let host = NSHostingView(rootView: RightPanel(session: session))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 900),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        func scrolls(in view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrolls(in: $0) }
        }
        let views = scrolls(in: host)
        XCTAssertEqual(views.count, 1, "the preset page must not nest a capped grid inside another scroll view")
        let library = try XCTUnwrap(views.last)
        XCTAssertGreaterThan(library.frame.height, 600, "the candidate library must fill the remaining inspector height")
        window.setContentSize(CGSize(width: 320, height: 680))
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(library.frame.height, 380)
        XCTAssertLessThan(library.frame.height, 600)
    }

    func testInspectorRestoresScrollAfterSwitchingTabs() async throws {
        let session = Session()
        session.showInspector(.postDev)
        let host = NSHostingView(rootView: RightPanel(session: session))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 160),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        func page(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.compactMap { page(in: $0) }.first
        }
        try await Task.sleep(for: .milliseconds(200))
        let scroll = try XCTUnwrap(page(in: host))
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 120))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(100))
        let before = scroll.contentView.bounds.minY
        XCTAssertGreaterThan(before, 80)
        session.showInspector(.effects)
        try await Task.sleep(for: .milliseconds(100))
        session.showInspector(.postDev)
        try await Task.sleep(for: .milliseconds(200))
        let reopened = try XCTUnwrap(page(in: host))
        XCTAssertEqual(reopened.contentView.bounds.minY, before, accuracy: 1)
    }

    /// Everything about the store, on a **throwaway suite**.
    ///
    /// Its `defaults:` parameter is a real injection — it reads *and* writes
    /// through it — so this never touches the user's own preferences, which is
    /// the whole point of the parameter and the hazard trap 24 is about. (It
    /// was not, for one round: the `didSet` wrote to `UserDefaults.standard`
    /// whatever suite it was handed, so a test that injected one to stay away
    /// from the real store wrote to it anyway. Found here by a test failing for
    /// the right reason, and fixed in `Controls/PanelResize.swift`.)
    func testStoredWidthsRoundTripAndAreClamped() throws {
        let suite = "panel-resize-wiring-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let range = Theme.Metric.leftPanelRange

        // Nothing stored: the drawing's width.
        XCTAssertEqual(PanelWidthStore(name: "t.fresh", range: range, defaults: defaults).width,
                       range.standard)

        // A width the user sets survives a relaunch, under the store's key.
        let store = PanelWidthStore(name: "t.round", range: range, defaults: defaults)
        store.width = range.narrowest + 7
        XCTAssertEqual(PanelWidthStore(name: "t.round", range: range, defaults: defaults).width,
                       range.narrowest + 7,
                       "the width did not come back — the app would reopen at a width nobody chose")

        // Stored past either bound: clamped, because a bound is a bound — a
        // range tightened in a later build must not resurrect an old width.
        defaults.set(Double(range.widest + 500), forKey: "ui.panelWidth.t.over")
        XCTAssertEqual(PanelWidthStore(name: "t.over", range: range, defaults: defaults).width, range.widest)
        defaults.set(Double(range.narrowest - 500), forKey: "ui.panelWidth.t.under")
        XCTAssertEqual(PanelWidthStore(name: "t.under", range: range, defaults: defaults).width,
                       range.narrowest)

        // The right rail's floor rose from 268 to 280 (2026-10-09): a width
        // an older build stored comes back as the new floor, not as itself.
        let right = Theme.Metric.rightPanelRange
        defaults.set(268.0, forKey: "ui.panelWidth.t.right")
        XCTAssertEqual(PanelWidthStore(name: "t.right", range: right, defaults: defaults).width, right.narrowest)

        // And the write goes through the *injected* suite, which is what makes
        // the test above safe to run at all.
        //
        // Cleared first, and cleaned up after: an earlier version of this test
        // ran against the pre-fix store, which wrote through
        // `UserDefaults.standard` regardless of the suite — so the process-wide
        // domain on this machine still holds what it leaked. Removing the key
        // makes this assertion about *this* run rather than about that one.
        let escaped = "ui.panelWidth.t.round"
        UserDefaults.standard.removeObject(forKey: escaped)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: escaped) }
        XCTAssertEqual(defaults.object(forKey: escaped) as? Double, Double(range.narrowest + 7))
        XCTAssertNil(UserDefaults.standard.object(forKey: escaped),
                     "the store wrote to the process-wide preferences despite being handed a suite")
    }
}
