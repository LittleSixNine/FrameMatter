// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

//  BootWindow.swift — the small window the app shows while the engine starts.
//
//  Migration runs before any editor store opens. The engine warm-up
//  deadline starts only once migration succeeds.

import AppKit
import SwiftUI

struct BootWindow: View {
    @Environment(\.openWindow) private var openWindow
    let controller: BootWindowController

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            Image("BootTitle")
                .resizable()
                .frame(width: 180, height: 32)
                .accessibilityLabel("FrameMatter")
            Text("film simulation")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.dim)
                .padding(.top, 2)
            Spacer(minLength: 0)

            Group {
                if let failure = controller.failure {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(L("Migration failed", zh: "旧数据迁移未完成"), systemImage: "exclamationmark.triangle")
                            .font(.headline).foregroundStyle(Theme.accent)
                        Text(failure).font(.system(size: 11)).lineLimit(2).help(failure)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack {
                            Button(L("Quit", zh: "退出")) { NSApp.terminate(nil) }
                            Spacer()
                            Button { controller.retry() } label: {
                                Text(L("Retry", zh: "重试")).font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.black).frame(width: 68, height: 24)
                                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 7))
                            }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L("Retry", zh: "重试"))
                                .keyboardShortcut(.defaultAction)
                                .accessibilityIdentifier("migration.retry")
                        }
                    }
                    .padding(10)
                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                } else if let progress = controller.progress {
                    VStack(spacing: 7) {
                        HStack {
                            Text(progress.stage.title)
                            Spacer()
                            if progress.total > 0 {
                                Text("\(progress.completed) / \(progress.total)").monospacedDigit()
                                Text("\(progress.completed * 100 / progress.total)%")
                                    .monospacedDigit().foregroundStyle(Theme.accent)
                            }
                        }
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.75)
                        if progress.total > 0 {
                            GeometryReader { proxy in
                                Capsule().fill(.white.opacity(0.18))
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(Theme.accent)
                                            .frame(width: proxy.size.width * CGFloat(progress.completed) / CGFloat(progress.total))
                                    }
                            }
                            .frame(height: 5)
                            .accessibilityElement()
                            .accessibilityLabel(progress.stage.title)
                            .accessibilityValue("\(progress.completed * 100 / progress.total)%")
                            .accessibilityIdentifier("migration.progress")
                        } else {
                            ProgressView().progressViewStyle(.linear)
                        }
                    }
                    .padding(10)
                    .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                } else if let session = controller.session {
                    HStack(spacing: 7) {
                        if case .failed = session.bootPhase {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.system(size: 10)).foregroundStyle(Theme.accent)
                        } else {
                            ProgressView().controlSize(.small).scaleEffect(0.55)
                                .frame(width: 12, height: 12)
                        }
                        Text(session.bootPhase.label)
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if let core = session.renderCore {
                            Text(core.uppercased())
                                .font(Theme.Font.caption.monospaced())
                                .foregroundStyle(core == "metal" ? Theme.accent : Theme.dim)
                                .help("The executor the render service started with.")
                        }
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
        }
        .frame(width: BootWindowController.size.width, height: BootWindowController.size.height)
        .background {
            // Overscan the window's transparent title bar on older systems.
            Image("BootBackground")
                .resizable()
                .frame(width: 480, height: 480)
                .offset(x: -60, y: -150)
                .frame(width: BootWindowController.size.width,
                       height: BootWindowController.size.height, alignment: .topLeading)
        }
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
        .onAppear { openWindow(id: "editor") }
    }
}

private extension MigrationProgress.Stage {
    @MainActor var title: String {
        switch self {
        case .checking: L("Checking previous data…", zh: "正在检查旧数据…")
        case .projects: L("Migrating projects…", zh: "正在迁移项目…")
        case .recipes: L("Migrating export recipes…", zh: "正在迁移导出配方…")
        case .order: L("Migrating photo order…", zh: "正在迁移照片排序…")
        case .pairs: L("Migrating half-frame pairs…", zh: "正在迁移半格拼接…")
        case .edits: L("Migrating photo edits…", zh: "正在迁移照片编辑记录…")
        case .logs: L("Migrating logs…", zh: "正在迁移日志…")
        case .cache: L("Migrating cache…", zh: "正在迁移缓存…")
        case .finishing: L("Finishing migration…", zh: "正在完成迁移…")
        }
    }
}

/// Owns the boot window and the handover to the editor.
///
/// The editor window is **ordered out** rather than never created: SwiftUI
/// builds its `Window` scene at launch and there is no supported way to defer
/// that. Hiding it and bringing it forward when boot completes gives the
/// Photoshop shape — small window, then the real one — without fighting the
/// scene system.
@MainActor @Observable
final class BootWindowController {
    static let size = CGSize(width: 360, height: 190)

    private(set) var progress: MigrationProgress?
    private(set) var failure: String?
    private(set) var session: Session?
    private var start: (() -> Session)?
    private var window: NSWindow?
    private var observer: Task<Void, Never>?

    /// The editor scene's window, or nil if SwiftUI has not made it yet.
    ///
    /// Identified by **not being the boot window**, which is the only
    /// discriminator that is actually reliable here. Measured at the
    /// handover: neither window carries an `identifier` (both print `nil`),
    /// both have a `contentView`, and neither is an `NSPanel` — the boot
    /// window is an `NSWindow` we made and the editor is SwiftUI's private
    /// `TUINSWindow`, and matching on that class name would be matching on an
    /// implementation detail. We hold the boot window's reference, so
    /// excluding it by identity is exact and cannot go stale.
    private func editorWindow() -> NSWindow? {
        NSApp.windows.first { $0 !== window && !($0 is NSPanel) && $0.contentView != nil }
    }

    /// Show it, hide the editor, and hand over when the session says it is up.
    func present(start: @escaping () -> Session) {
        self.start = start
        let w = NSWindow(contentRect: CGRect(origin: .zero, size: BootWindowController.size),
                         styleMask: [.titled, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.standardWindowButton(.closeButton)?.isHidden = true
        w.standardWindowButton(.miniaturizeButton)?.isHidden = true
        w.standardWindowButton(.zoomButton)?.isHidden = true
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = NSColor(srgbRed: 0x2C / 255.0, green: 0x2D / 255.0, blue: 0x2B / 255.0, alpha: 1)
        let content = NSHostingView(rootView: BootWindow(controller: self))
        content.sizingOptions = []
        w.contentView = content
        // The full-size content includes the hidden title bar, so size the whole window.
        w.setFrame(CGRect(origin: w.frame.origin, size: Self.size), display: false)
        w.center()
        w.makeKeyAndOrderFront(nil)
        window = w

        retry()
    }

    func hideEditorDuringLaunch() {
        guard window != nil else { return }
        editorWindow()?.orderOut(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func retry() {
        guard observer == nil, let start else { return }
        failure = nil
        progress = nil
        observer = Task { @MainActor [weak self] in
            guard let self else { return }
            hideEditorDuringLaunch()
            // Keep only the freshest count while the main actor draws the bar.
            let events = AsyncThrowingStream<MigrationProgress, Error>(bufferingPolicy: .bufferingNewest(1)) { stream in
                Task.detached(priority: .userInitiated) {
                    do {
                        try FrameMatterPaths.current.migrate { stream.yield($0) }
                        stream.finish()
                    } catch { stream.finish(throwing: error) }
                }
            }
            do {
                for try await step in events { progress = step }
            } catch {
                let nsError = error as NSError
                let reason = nsError.localizedFailureReason ?? nsError.localizedDescription
                failure = reason
                observer = nil
                return
            }
            progress = nil
            self.start = nil
            let session = start()
            self.session = session
            await Task.yield()

            // A hard ceiling, because a boot window that never goes away is
            // the worst outcome of the whole feature — worse than no boot
            // window at all. If warm-up is still running at the deadline the
            // editor comes up anyway and the work continues behind it; the
            // gate in `openInService` still holds, so nothing renders early.
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                if session.booted { break }
                if case .failed = session.bootPhase { break }
                try? await Task.sleep(for: .milliseconds(60))
            }
            self.reveal()
        }
    }

    private func reveal() {
        observer = nil
        // Find the editor **before** letting go of the boot window, and order
        // the boot window out after. The old version nilled `window` first,
        // so its own fallback — "the first window with a content view" —
        // could and did pick the boot window it had just ordered out, and
        // `makeKeyAndOrderFront` brought it straight back. That is what an
        // app stuck on a boot screen with a warmed-up session looked like.
        let target = editorWindow()
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        guard let target else {
            // Nothing to hand over to. Say so rather than leaving a user
            // staring at a desktop wondering whether the app launched: this
            // is unreachable in the normal path, and the log record is how we
            // would find out it had become reachable again.
            Diagnostics.shared.log.error(.app, "the boot window had no editor window to hand over to", [
                .init("windows", NSApp.windows.count),
            ])
            return
        }
        target.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
