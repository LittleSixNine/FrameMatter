//  LatitudeSection.swift — how much of the frame this film and paper hold.
//
//  The Pre-Dev tab's first section (v4), and `design/prototypes/latitude-
//  graph-prototype.svg` made live. Read it like Lightroom's depth-of-field
//  bar. Drag the measured window to compensate Film Exposure:
//
//  - the **histogram** is the frame on the stop axis, relative to the metered
//    mid-grey, *after* Scene Placement (the engine's placed histogram), with
//    a square-root height so one bright area cannot flatten the rest;
//  - the **band** under it is the chain's lightness change per stop, over its
//    peak — the model's own toe and shoulder;
//  - the **dashed lines** are the ISO 6846 boundaries the Fit targets;
//  - beyond them the fill dims and its edge turns accent: those pixels print,
//    but flattened.
//
//  Every number is `spk_scene_latitude`'s (`Model/Latitude.swift`). Colour
//  latitude is narrower than tonal and is deliberately not drawn: the probe is
//  neutral, and a boundary it did not measure would mislead.

import SwiftUI

struct LatitudeSection: View {
    @Bindable var session: Session
    var collapse: (() -> Void)? = nil
    @GestureState private var dragging = false
    @State private var editingExposure = false
    @State private var drag: ExposureDrag?
    @FocusState private var focus: FloatControl?

    private enum FloatControl: Hashable { case collapse, exposure }

    private struct ExposureDrag {
        let photo: URL
        let reply: SceneLatitudeResponse
        let measuredExposure: Double
        let startExposure: Double
    }

    /// A fixed axis, so two frames or two papers compare at a glance.
    static let axis: ClosedRange<Double> = -8...8

    private var readout: LatitudeReadout? {
        guard let r = session.latitude.reply, session.latitude.frame == session.selection else { return nil }
        guard session.latitudeExposureEnabled else { return LatitudeReadout(r) }
        if let drag, drag.photo == session.selection {
            return LatitudeReadout(drag.reply, exposureShift: session.latitudeExposureValue - drag.measuredExposure)
        }
        return LatitudeReadout(r, exposureShift: session.filmExposure - session.latitude.measuredExposure)
    }

    /// What the measurement was taken on, as v4 writes it: "Portra 400 ·
    /// Supra Endura". The maker is dropped for the header only — there is one
    /// row to hold both names, and the lists above already carry them whole.
    private var pairNote: String {
        func short(_ id: String) -> String {
            var name = session.catalog.stock(id)?.name ?? id
            for maker in ["Kodak Professional ", "Kodak ", "Fujifilm ", "Fuji "] where name.hasPrefix(maker) {
                name = String(name.dropFirst(maker.count)); break
            }
            return name
        }
        let film = short(session.params.filmStock)
        guard !session.params.scanFilm, !session.filmIsPositive else { return film }
        if session.digitalIntermediateActive { return "\(film) · \(L(.printDigitalIntermediate))" }
        return "\(film) · \(short(session.params.printStock))"
    }

    var body: some View {
        Group {
            if let collapse {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Text(L(.sectionLatitude)).font(Theme.Font.sectionTitle)
                        Spacer(minLength: 0)
                        Text(pairNote).font(Theme.Font.meta).foregroundStyle(Theme.Ink.secondary).lineLimit(1)
                        Button(action: collapse) {
                            Image(systemName: "chevron.down")
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focused($focus, equals: .collapse)
                        .help(L("Collapse latitude", zh: "收起宽容度"))
                        .accessibilityLabel(L("Collapse latitude", zh: "收起宽容度"))
                        .accessibilityIdentifier("canvas.latitude.collapse")
                    }
                    measurement
                    if readout != nil { compactExposure }
                }
                .padding(10)
                .frame(width: 278)
                .background(Theme.card.opacity(0.97), in: RoundedRectangle(cornerRadius: 9))
                .shadow(color: .black.opacity(0.22), radius: 9, y: 3)
                .background(LatitudeHoverRegion(session: session,
                    automaticPhoto: session.latitude.overlay == .automatic ? session.selection : nil))
                .onChange(of: focus) { _, control in if control != nil { session.latitude.keepOverlayOpen() } }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L(.sectionLatitude))
                .accessibilityIdentifier("canvas.latitude.panel")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(pairNote).font(Theme.Font.meta).foregroundStyle(Theme.Ink.secondary)
                        .lineLimit(1).truncationMode(.tail)
                    measurement
                }
                .accessibilityIdentifier("input.latitude")
                .task(id: automaticTarget) {
                    guard let url = automaticTarget else { return }
                    // Let a quick pass through the filmstrip cancel before opening the engine.
                    try? await Task.sleep(for: .milliseconds(160))
                    guard !Task.isCancelled, automaticTarget == url else { return }
                    await session.prepareInputLatitude(for: url)
                }
            }
        }
        .preference(key: AdjustmentDragKey.self, value: editingExposure || drag != nil || dragging)
        .onChange(of: dragging) { _, active in if !active { finishDrag(commit: false) } }
        .onChange(of: session.selection) { drag = nil }
        .onDisappear {
            finishDrag(commit: false)
            if editingExposure { session.endLatitudeExposureDrag(commit: false); editingExposure = false }
        }
    }

    // The collapsed inspector stays mounted at zero width. Only the visible
    // input card can request a first print. The floating panel follows it.
    private var automaticTarget: URL? {
        guard session.simulatesCapture, collapse == nil, session.inspectorTab == .preDev, !session.rightCollapsed,
              session.serviceReady, !session.noFilm, !session.batchExporting,
              let url = session.selection, session.latitude.frame != url else { return nil }
        return url
    }

    @ViewBuilder private var measurement: some View {
        if let readout {
            VStack(alignment: .leading, spacing: 0) {
                plot(readout)
                    .frame(height: Theme.Metric.latitudePlotHeight + Theme.Metric.latitudeBandGap
                           + Theme.Metric.latitudeBandHeight + Theme.Metric.latitudeAxisHeight)
                readouts(readout).padding(.top, Theme.Metric.rowSpacing)
                if collapse == nil, session.filmEdgeHoldsFrame {
                    Text(L(.edgeMeteredOnPicture))
                        .font(Theme.Font.meta).foregroundStyle(Theme.Ink.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 2)
                }
            }
        } else {
            VStack(spacing: 6) {
                if session.noFilm {
                    Text(L("Enable film simulation to measure latitude.", zh: "启用胶片模拟后可查看宽容度。"))
                } else if let url = session.selection, session.latitude.frame == url,
                          let reason = session.latitude.failure {
                    Text(reason)
                    Button(L("Retry", zh: "重试")) { session.latitude.clear() }
                        .controlSize(.small)
                        .disabled(session.batchExporting || !session.serviceReady)
                } else if session.selection == nil {
                    Text(L("Select a photo to see its latitude.", zh: "选择照片后显示宽容度。"))
                } else if let blocked = session.serviceBlocked {
                    Text(blocked)
                } else if session.batchExporting {
                    Text(L("Waiting for export…", zh: "正在等待导出完成…"))
                } else {
                    Text(L(.latitudeEmpty))
                }
            }
            .font(Theme.Font.caption).foregroundStyle(Theme.Ink.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: Theme.Metric.latitudePlotHeight, alignment: .center)
        }
    }

    private var compactExposure: some View {
        let meter = session.latitudeExposureHint.map(AEMethod.metered) ?? session.aeMethod
        return HStack(spacing: 7) {
            Text(L(meter.key)).font(Theme.Font.meta).foregroundStyle(Theme.Ink.secondary)
                .lineLimit(1)
            Slider(value: Binding(get: { session.latitudeExposureValue }, set: { setExposure(($0 * 10).rounded() / 10) }),
                   in: Session.filmExposureRange) {
                Text(L(.cameraFilmExposure))
            } onEditingChanged: { active in
                editingExposure = active
                if active { _ = session.beginLatitudeExposureDrag() }
                else { session.endLatitudeExposureDrag(commit: true) }
            }
            .labelsHidden()
            .controlSize(.small)
            .focused($focus, equals: .exposure)
            Text(String(format: "%+.1f EV", session.latitudeExposureValue)).font(Theme.Font.value)
                .monospacedDigit().fixedSize()
        }
    }

    private func setExposure(_ ev: Double) {
        if collapse != nil { session.latitude.keepOverlayOpen() }
        session.adjustLatitudeExposure(to: ev)
    }

    private func beginDrag() {
        guard drag == nil, let photo = session.selection, let reply = session.latitude.reply,
              session.beginLatitudeExposureDrag() else { return }
        if collapse != nil { session.latitude.keepOverlayOpen() }
        drag = ExposureDrag(photo: photo, reply: reply,
                            measuredExposure: session.latitude.measuredExposure, startExposure: session.filmExposure)
    }

    private func moveDrag(by stops: Double) {
        guard let drag, drag.photo == session.selection else { return }
        session.previewLatitudeExposure((10 * (drag.startExposure - stops)).rounded() / 10)
    }

    private func finishDrag(commit: Bool) {
        guard let drag else { return }
        self.drag = nil
        if drag.photo == session.selection { session.endLatitudeExposureDrag(commit: commit) }
    }

    @ViewBuilder private func plot(_ readout: LatitudeReadout) -> some View {
        if session.latitudeExposureEnabled {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width)
                let axis = Self.axis
                let span = axis.upperBound - axis.lowerBound
                let left = width * ((readout.shadowEV - axis.lowerBound) / span).clamped(to: 0...1)
                let right = width * ((readout.highlightEV - axis.lowerBound) / span).clamped(to: 0...1)
                let bandBottom = Theme.Metric.latitudePlotHeight + Theme.Metric.latitudeBandGap
                    + Theme.Metric.latitudeBandHeight
                LatitudePlot(readout: readout, showsExposureDrag: true)
                    .overlay(alignment: .topLeading) {
                        dragTarget(width: width, span: span)
                            .frame(width: max(0, right - left), height: bandBottom)
                            .help(L("Drag between the dashed lines to adjust film exposure.",
                                    zh: "拖动两条虚线之间的范围来调整胶片曝光。"))
                            .offset(x: left)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L(.cameraFilmExposure))
                    .accessibilityValue(Self.stops(session.latitudeExposureValue) + " EV")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: setExposure(session.filmExposure + 0.1)
                        case .decrement: setExposure(session.filmExposure - 0.1)
                        @unknown default: break
                        }
                    }
            }
        } else {
            LatitudePlot(readout: readout)
        }
    }

    @ViewBuilder private func dragTarget(width: CGFloat, span: Double) -> some View {
        if collapse != nil {
            // The canvas is an MTKView with its own mouse drag handling.
            LatitudeDragTarget(begin: beginDrag,
                               move: { moveDrag(by: Double($0 / width) * span) }, end: { finishDrag(commit: true) })
        } else {
            Color.clear
                .contentShape(Rectangle())
                .pointerStyle(dragging ? .grabActive : .grabIdle)
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .updating($dragging) { _, active, _ in active = true }
                    .onChanged { value in
                        beginDrag()
                        moveDrag(by: Double(value.translation.width / width) * span)
                    }
                    .onEnded { _ in finishDrag(commit: true) })
        }
    }

    private func readouts(_ r: LatitudeReadout) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 0) {
                share(L(.latitudeBelow), r.below, warn: true)
                Spacer(minLength: 4)
                share(L(.latitudeWithin), r.within, warn: false)
                Spacer(minLength: 4)
                share(L(.latitudeAbove), r.above, warn: true)
            }
            if collapse == nil {
                Text(summary(r))
                    .font(Theme.Font.meta).foregroundStyle(Theme.Ink.tertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    /// Label and value as **one run of text with a real space** (1.2.2). They
    /// were two views 3 pt apart, a gap that did not grow with the interface
    /// scale, so at 130 % "Below2.9 %" read as one word. One run also shares
    /// one baseline and wraps rather than truncates on a narrow rail.
    private func share(_ label: String, _ v: Double, warn: Bool) -> some View {
        let value = Text(String(format: "%.1f %%", v * 100))
            .font(Theme.Font.value)
            .foregroundStyle(warn && v >= 0.005 ? Theme.accent : Theme.text)
        return Text("\(Text(label).font(Theme.Font.meta).foregroundStyle(Theme.Ink.tertiary)) \(value)")
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Wraps only at the " · " between its parts (1.2.2). Each part is made
    /// unbreakable — no-break spaces, and a word joiner between characters so
    /// Chinese does not break inside 完整层次 either — so a narrow rail never
    /// leaves "−2.52" on one line and "– +1.79" on the next.
    private func summary(_ r: LatitudeReadout) -> String {
        var parts = [String(format: "%.2f %@", r.highlightEV - r.shadowEV, L(.latitudeHeld)),
                     "\(Self.stops(r.shadowEV)) – \(Self.stops(r.highlightEV))"]
        if let c = r.core {
            parts.append("\(L(.latitudeFullSeparation)) \(Self.stops(c.lowerBound)) – \(Self.stops(c.upperBound))")
        }
        return parts.map(Self.unbreakable).joined(separator: " · ")
    }

    static func unbreakable(_ s: String) -> String {
        s.replacingOccurrences(of: " ", with: "\u{00A0}")
            .map(String.init).joined(separator: "\u{2060}")
    }

    static func stops(_ v: Double) -> String {
        (v > 0 ? "+" : v < 0 ? "\u{2212}" : "") + String(format: "%.2f", abs(v))
    }
}

private struct LatitudeHoverRegion: NSViewRepresentable {
    let session: Session
    let automaticPhoto: URL?

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) {
        view.session = session
        view.schedule(for: automaticPhoto)
    }
    static func dismantleNSView(_ view: Target, coordinator: ()) { view.schedule(for: nil) }

    final class Target: NSView {
        weak var session: Session?
        private var automaticPhoto: URL?
        private var timer: Task<Void, Never>?
        private var mouseMonitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func schedule(for photo: URL?) {
            guard automaticPhoto != photo else { return }
            timer?.cancel()
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
            mouseMonitor = nil
            automaticPhoto = photo
            guard let photo else { return }

            // Track the whole card even where the Metal view gets the mouse event.
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown]) { [weak self] event in
                if let self, let window, event.window === window,
                   bounds.contains(convert(event.locationInWindow, from: nil)) {
                    session?.latitude.keepOverlayOpen()
                }
                return event
            }
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                guard !Task.isCancelled, let self, let session, session.selection == photo, let window else { return }
                let mouse = convert(window.mouseLocationOutsideOfEventStream, from: nil)
                if window.isKeyWindow, bounds.contains(mouse) {
                    session.latitude.keepOverlayOpen()
                } else {
                    session.latitude.collapseIdleOverlay()
                }
            }
        }
    }
}

private struct LatitudeDragTarget: NSViewRepresentable {
    let begin: () -> Void
    let move: (CGFloat) -> Void
    let end: () -> Void

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.input = self }

    final class Target: NSView {
        var input: LatitudeDragTarget?
        private var origin: CGFloat?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) {
            origin = event.locationInWindow.x
            input?.begin()
        }
        override func mouseDragged(with event: NSEvent) {
            if let origin { input?.move(event.locationInWindow.x - origin) }
        }
        override func mouseUp(with event: NSEvent) {
            origin = nil
            input?.end()
        }
    }
}

/// The plot, the band and the axis, drawn as one `Canvas` so the boundaries
/// can run through all three on the same x.
struct LatitudePlot: View {
    let readout: LatitudeReadout
    var showsExposureDrag = false

    var body: some View {
        Canvas { ctx, size in
            let axis = LatitudeSection.axis
            let plotH = Theme.Metric.latitudePlotHeight
            let bandY = plotH + Theme.Metric.latitudeBandGap
            let bandH = Theme.Metric.latitudeBandHeight
            func x(_ ev: Double) -> CGFloat {
                CGFloat((ev - axis.lowerBound) / (axis.upperBound - axis.lowerBound)) * size.width
            }
            let plot = CGRect(x: 0, y: 0, width: size.width, height: plotH)
            ctx.fill(Path(roundedRect: plot, cornerRadius: 2), with: .color(Theme.plot))
            for e in stride(from: axis.lowerBound + 2, to: axis.upperBound, by: 2) {
                var p = Path(); p.move(to: CGPoint(x: x(e), y: 0)); p.addLine(to: CGPoint(x: x(e), y: plotH))
                ctx.stroke(p, with: .color(e == 0 ? Theme.plotMidGrey : Theme.plotGrid), lineWidth: 0.5)
            }

            // The histogram: step outline over the bins on the axis.
            let shown = zip(readout.centres, readout.fractions).filter { axis.contains($0.0) }
            let top = shown.map { $0.1.squareRoot() }.max() ?? 0
            let half = readout.binWidth / 2
            var fill = Path(), edge = Path()
            fill.move(to: CGPoint(x: x(axis.lowerBound), y: plotH))
            var open = false
            for (c, f) in shown {
                let h = top > 0 ? (plotH - 4) * CGFloat(f.squareRoot() / top) : 0
                fill.addLine(to: CGPoint(x: x(c - half), y: plotH - h))
                fill.addLine(to: CGPoint(x: x(c + half), y: plotH - h))
                // The edge only where there are pixels, so an empty floor
                // carries no line — and no accent.
                if f > 1e-5 {
                    if !open { edge.move(to: CGPoint(x: x(c - half), y: plotH)); open = true }
                    edge.addLine(to: CGPoint(x: x(c - half), y: plotH - h))
                    edge.addLine(to: CGPoint(x: x(c + half), y: plotH - h))
                } else if open {
                    edge.addLine(to: CGPoint(x: x(c - half), y: plotH)); open = false
                }
            }
            fill.addLine(to: CGPoint(x: x(axis.upperBound), y: plotH))
            fill.closeSubpath()
            let lo = x(readout.shadowEV), hi = x(readout.highlightEV)
            let regions: [(CGRect, Bool)] = [
                (CGRect(x: 0, y: 0, width: max(lo, 0), height: plotH), false),
                (CGRect(x: lo, y: 0, width: max(hi - lo, 0), height: plotH), true),
                (CGRect(x: hi, y: 0, width: max(size.width - hi, 0), height: plotH), false),
            ]
            for (rect, inside) in regions {
                ctx.drawLayer { l in
                    l.clip(to: Path(rect))
                    l.fill(fill, with: .color(inside ? Theme.latitudeInside.opacity(0.8) : Theme.latitudeBeyond))
                    l.stroke(edge, with: .color(inside ? Theme.latitudeInsideEdge : Theme.accent),
                             style: StrokeStyle(lineWidth: 1, lineJoin: .round))
                }
            }
            if showsExposureDrag {
                let left = max(0, lo), right = min(size.width, hi)
                if right - left > 30 {
                    let window = CGRect(x: left, y: 0, width: right - left, height: plotH)
                    ctx.fill(Path(window), with: .color(Theme.text.opacity(0.06)))
                    ctx.draw(Text("↔").font(Theme.Font.meta).foregroundStyle(Theme.Ink.secondary),
                             at: CGPoint(x: window.midX, y: 4), anchor: .top)
                }
            }
            // Pixels past the axis's ends: a small triangle at that end.
            let under = zip(readout.centres, readout.fractions).filter { $0.0 < axis.lowerBound }.map(\.1).reduce(0, +)
            let over = zip(readout.centres, readout.fractions).filter { $0.0 > axis.upperBound }.map(\.1).reduce(0, +)
            if under > 0.0005 {
                var t = Path(); t.move(to: CGPoint(x: 2, y: 3)); t.addLine(to: CGPoint(x: 7, y: 3)); t.addLine(to: CGPoint(x: 2, y: 8))
                ctx.fill(t, with: .color(Theme.accent))
            }
            if over > 0.0005 {
                var t = Path(); t.move(to: CGPoint(x: size.width - 2, y: 3)); t.addLine(to: CGPoint(x: size.width - 7, y: 3))
                t.addLine(to: CGPoint(x: size.width - 2, y: 8))
                ctx.fill(t, with: .color(Theme.accent))
            }

            // The separation band: its opacity at each stop is the measured
            // lightness change there, over its peak.
            let band = Path(roundedRect: CGRect(x: 0, y: bandY, width: size.width, height: bandH),
                            cornerRadius: bandH / 2)
            ctx.fill(band, with: .color(Theme.plot))
            let stops = stride(from: axis.lowerBound, through: axis.upperBound, by: 0.25).map { ev -> Gradient.Stop in
                let s = Self.strength(at: ev, readout.separation)
                return Gradient.Stop(color: Theme.text.opacity(0.9 * s),
                                     location: CGFloat((ev - axis.lowerBound) / (axis.upperBound - axis.lowerBound)))
            }
            ctx.fill(band, with: .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: 0, y: bandY),
                                                 endPoint: CGPoint(x: size.width, y: bandY)))

            // The ISO 6846 boundaries, through plot and band, labelled at the top.
            for (ev, leading) in [(readout.shadowEV, true), (readout.highlightEV, false)] {
                var p = Path(); p.move(to: CGPoint(x: x(ev), y: 1)); p.addLine(to: CGPoint(x: x(ev), y: bandY + bandH))
                ctx.stroke(p, with: .color(Theme.secondaryText.opacity(0.8)),
                           style: StrokeStyle(lineWidth: 0.75, dash: [2, 1.5]))
                let label = ctx.resolve(Text(LatitudeSection.stops(ev)).font(Theme.Font.meta)
                    .foregroundStyle(Theme.secondaryText))
                // Outside the line, unless that would run past the plot's
                // edge — a boundary near −8 or +8 put "−6.94" half off the
                // rail (1.2.2) — in which case it flips to the line's inside.
                let w = label.measure(in: size).width
                let outside = leading ? x(ev) - 3 - w >= 2 : x(ev) + 3 + w <= size.width - 2
                let before = leading == outside
                ctx.draw(label, at: CGPoint(x: x(ev) + (before ? -3 : 3), y: 2),
                         anchor: before ? .topTrailing : .topLeading)
            }

            // The axis: stops from the metered mid-grey.
            for e in stride(from: axis.lowerBound, through: axis.upperBound, by: 2) {
                let t = e == 0 ? "0" : (e > 0 ? "+" : "\u{2212}") + String(Int(abs(e)))
                let label = ctx.resolve(Text(t).font(Theme.Font.meta).foregroundStyle(Theme.Ink.tertiary))
                let anchor: UnitPoint = e == axis.lowerBound ? .topLeading : e == axis.upperBound ? .topTrailing : .top
                ctx.draw(label, at: CGPoint(x: x(e), y: bandY + bandH + 3), anchor: anchor)
            }
        }
    }

    static func strength(at ev: Double, _ s: [(ev: Double, strength: Double)]) -> Double {
        guard let first = s.first, let last = s.last else { return 0 }
        if ev <= first.ev { return first.strength }
        if ev >= last.ev { return last.strength }
        for i in 0..<(s.count - 1) where s[i].ev <= ev && ev <= s[i + 1].ev {
            let t = (ev - s[i].ev) / max(s[i + 1].ev - s[i].ev, 1e-9)
            return s[i].strength + t * (s[i + 1].strength - s[i].strength)
        }
        return 0
    }
}
