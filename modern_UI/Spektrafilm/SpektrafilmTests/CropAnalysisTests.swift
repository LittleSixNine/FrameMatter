// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import XCTest

final class CropAnalysisTests: XCTestCase {
    typealias Guide = CropAnalysis.Guide
    private let size = CGSize(width: 800, height: 600)

    /// Draw an upright rectangle back through the application's existing forward
    /// render contract. Alternating endpoint order simulates dragging up or down.
    private func facade(_ correction: RawPerspective, roll: Double) -> [Guide] {
        let map = correction.map(in: size)
        func source(_ x: Double, _ y: Double) -> CGPoint {
            let a = roll * .pi / 180
            let u = (x - 0.5) * size.width, v = (y - 0.5) * size.height
            let p = map.source(CGPoint(x: size.width / 2 + u * cos(a) - v * sin(a),
                                       y: size.height / 2 + u * sin(a) + v * cos(a)))
            return CGPoint(x: p.x / size.width, y: p.y / size.height)
        }
        let tl = source(0.18, 0.12), tr = source(0.82, 0.12)
        let bl = source(0.18, 0.88), br = source(0.82, 0.88)
        return [Guide(from: tl, to: bl), Guide(from: br, to: tr),
                Guide(from: tr, to: tl), Guide(from: bl, to: br)]
    }

    private func photo(_ lines: [Guide]) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.setFillColor(gray: 0.1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setStrokeColor(gray: 0.9, alpha: 1)
        context.setLineWidth(4)
        func pixel(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x * size.width, y: (1 - p.y) * size.height)
        }
        for line in lines {
            context.move(to: pixel(line.from))
            context.addLine(to: pixel(line.to))
            context.strokePath()
        }
        return try XCTUnwrap(context.makeImage())
    }

    func testGuidesRecoverBothAxesAndKeepFraming() throws {
        let correction = RawPerspective(vertical: 15, horizontal: -11, scale: 115, offsetX: 4, offsetY: -2)
        let lines = facade(correction, roll: 4)
        let start = RawPerspective(scale: 115, offsetX: 4, offsetY: -2)
        let result = try XCTUnwrap(CropAnalysis.guided(lines, size: size, perspective: start))
        XCTAssertEqual(result.perspective.vertical, 15, accuracy: 1e-7)
        XCTAssertEqual(result.perspective.horizontal, -11, accuracy: 1e-7)
        XCTAssertEqual(result.angle, 4, accuracy: 1e-7)
        XCTAssertEqual(result.perspective.scale, 115)
        XCTAssertEqual(result.perspective.offsetX, 4)
        XCTAssertEqual(result.perspective.offsetY, -2)
    }

    func testOnePairOnlySolvesTheRequestedAxis() throws {
        let lines = facade(.init(vertical: -13, horizontal: 7), roll: -5)
        let v = try XCTUnwrap(CropAnalysis.guided(Array(lines.prefix(2)), size: size,
                                                   perspective: .init(horizontal: 7)))
        XCTAssertEqual(v.perspective.vertical, -13, accuracy: 1e-7)
        XCTAssertEqual(v.perspective.horizontal, 7)
        let h = try XCTUnwrap(CropAnalysis.guided(Array(lines.suffix(2)), size: size,
                                                   perspective: .init(vertical: -13)))
        XCTAssertEqual(h.perspective.vertical, -13)
        XCTAssertEqual(h.perspective.horizontal, 7, accuracy: 1e-7)
        XCTAssertEqual(h.angle, -5, accuracy: 1e-7)
    }

    func testInvalidOrAmbiguousGuidesAreNotEdits() {
        let lines = facade(.init(), roll: 0)
        let bad = Guide(from: .zero, to: CGPoint(x: Double.nan, y: 0.4))
        let short = Guide(from: .zero, to: CGPoint(x: 0, y: 0.02))
        for guides in [[lines[0]], [lines[0], lines[0]], [lines[0], lines[2]], [lines[0], bad], [lines[0], short]] {
            XCTAssertNil(CropAnalysis.guided(guides, size: size, perspective: .init()))
        }
    }

    func testAutomaticCorrectionFromPhotoPixels() throws {
        let lines = facade(.init(vertical: 15, horizontal: -11), roll: 4)
        let result = try XCTUnwrap(CropAnalysis.automatic(photo(lines), perspective: .init()))
        XCTAssertEqual(result.perspective.vertical, 15, accuracy: 0.8)
        XCTAssertEqual(result.perspective.horizontal, -11, accuracy: 0.8)
        XCTAssertEqual(result.angle, 4, accuracy: 0.25)
    }

    func testAutoLevelUsesTheDisplayedHorizontalAfterATurn() throws {
        let horizon = Guide(from: CGPoint(x: 0, y: 0.2), to: CGPoint(x: 1, y: 0.8))
        let pole = Guide(from: CGPoint(x: 0.4, y: 0), to: CGPoint(x: 0.6, y: 1))
        let photo = try photo([horizon, pole])
        let normal = try XCTUnwrap(CropAnalysis.straighten(photo, perspective: .init()))
        XCTAssertEqual(normal, atan(0.6 * 600 / 800) * 180 / .pi, accuracy: 0.15)
        let turned = try XCTUnwrap(CropAnalysis.straighten(photo, perspective: .init(), quarterTurns: -1))
        XCTAssertEqual(turned, -atan(0.2 * 800 / 600) * 180 / .pi, accuracy: 0.15)
    }

    func testInsufficientEvidenceDoesNotResetACrop() throws {
        let blank = try photo([])
        XCTAssertNil(CropAnalysis.automatic(blank, perspective: .init(vertical: 7)))
        XCTAssertNil(CropAnalysis.straighten(blank, perspective: .init()))
        let line = Guide(from: CGPoint(x: 0, y: 0.2), to: CGPoint(x: 1, y: 0.4))
        XCTAssertNil(CropAnalysis.automatic(try photo([line]), perspective: .init()))
    }
}
