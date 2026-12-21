// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

import XCTest
import SwiftUI
import AppKit

@MainActor
final class ExportProgressTests: XCTestCase {
    func testFastCompletionStaysSuccessAndNonWritesAreNotSuccess() {
        var status = ExportRunStatus(total: 1)
        XCTAssertEqual(status.phase, .working)
        status.written = 1; status.processed = 1; status.finished = true
        XCTAssertEqual(status.phase, .success)
        status.hasWarning = true
        XCTAssertEqual(status.phase, .attention)
        status.hasWarning = false; status.written = 0; status.skipped = 1
        XCTAssertEqual(status.phase, .attention)
        status.skipped = 0; status.failed = 1
        XCTAssertEqual(status.phase, .failure)
        status.cancelled = true
        XCTAssertEqual(status.phase, .cancelled)
        let cancelled = status.title
        status.cancelled = false
        status.stoppedOnError = true
        XCTAssertEqual(status.phase, .failure)
        XCTAssertNotEqual(status.title, cancelled)
        status.written = 1
        XCTAssertEqual(status.phase, .attention)
    }
    func testWorkingSuccessAndFailureWindowsFitBothLanguages() throws {
        let old = Localization.shared.language
        defer { Localization.shared.language = old }
        for lang in [LanguageSetting.english, .simplifiedChinese] {
            Localization.shared.language = lang
            for state in ["working", "success", "failure", "cancelled", "stopped", "partial"] {
                var status = ExportRunStatus(total: 1, currentFile: "photo.jpg")
                if state != "working" {status.finished = true; status.processed = 1}
                if state == "success" {status.written = 1;status.detail = "photo_kodak_portra_400.jpg"}
                if state == "failure" {status.failed = 1;status.detail = "Could not write the file."}
                if state == "cancelled" { status.cancelled = true }
                if state == "stopped" { status.failed = 1; status.stoppedOnError = true }
                if state == "partial" { status.total = 2; status.processed = 2; status.written = 1; status.failed = 1 }
                let host = NSHostingController(rootView: ExportProgressSheet(status: status, stop: {}, done: {}, failures: status.failed, remaining: state == "stopped" ? 2 : 0, retry: {}, resume: {}))
                let size = host.sizeThatFits(in: CGSize(width: 600, height: 1000))
                XCTAssertLessThanOrEqual(size.width, 520)
                XCTAssertGreaterThan(size.height, 180)
                if let dir = ProcessInfo.processInfo.environment["SPK_EXPORT_CHECKS"] {
                    let view = host.view;view.appearance = NSAppearance(named: .darkAqua)
                    view.frame = CGRect(origin: .zero, size: size);view.layoutSubtreeIfNeeded()
                    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to:
                        URL(fileURLWithPath: dir).appendingPathComponent("\(state)-\(lang).png"))
                }
            }
        }
    }
}
