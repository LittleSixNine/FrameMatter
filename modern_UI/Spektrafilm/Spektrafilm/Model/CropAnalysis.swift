// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import Vision

/// Analyse the upright decode before perspective or crop. The angles returned here are
/// absolute, in Geometry's source coordinates. A failed measurement never means "reset".
enum CropAnalysis {
    struct Guide: Equatable, Sendable {
        var from: CGPoint
        var to: CGPoint
    }

    struct Solution: Equatable, Sendable {
        var perspective: RawPerspective
        var angle: Double
    }

    /// Solve for the vanishing line of a plane. In camera coordinates a family
    /// x = a y + b has a common vanishing direction (a₀, 1, −s) iff a = a₀ + s b.
    /// The horizontal family is its transpose. Making both vanish at infinity
    /// fixes the last row (p, q, 1) of Keystone's Rx Ry, up to scale. One family
    /// alone constrains one axis, so leave the other slider where the user set it.
    static func guided(_ guides: [Guide], size: CGSize, perspective: RawPerspective) -> Solution? {
        let w = size.width, h = size.height, f = max(w, h)
        guard guides.count >= 2, w.isFinite, h.isFinite, min(w, h) >= 2 else { return nil }
        var vertical: [CGPoint] = [], horizontal: [CGPoint] = []
        for guide in guides {
            let u = guide.from, v = guide.to
            guard [u.x, u.y, v.x, v.y].allSatisfy({ (0...1).contains($0) }) else { return nil }
            let dx = w * (v.x - u.x), dy = h * (v.y - u.y)
            guard hypot(v.x - u.x, v.y - u.y) > 0.05 else { return nil }
            let x = w * (u.x - 0.5) / f, y = h * (u.y - 0.5) / f
            if abs(dy) > abs(dx) {
                let a = dx / dy
                vertical.append(CGPoint(x: x - a * y, y: a))
            } else {
                let a = dy / dx
                horizontal.append(CGPoint(x: y - a * x, y: a))
            }
        }
        func fit(_ lines: [CGPoint], across: Double) -> (a: Double, s: Double)? {
            guard let lo = lines.map(\.x).min(), let hi = lines.map(\.x).max(),
                  hi - lo >= 0.08 * across / f else { return nil }
            let x = lines.reduce(0) { $0 + $1.x } / Double(lines.count)
            let y = lines.reduce(0) { $0 + $1.y } / Double(lines.count)
            let variance = lines.reduce(0) { $0 + ($1.x - x) * ($1.x - x) }
            let s = lines.reduce(0) { $0 + ($1.x - x) * ($1.y - y) } / variance
            return (y - s * x, s)
        }
        let v = fit(vertical, across: w), hFit = fit(horizontal, across: h)
        let radians = Double.pi / 180
        var alpha = perspective.vertical * radians, beta = perspective.horizontal * radians
        switch (v, hFit) {
        case let (v?, u?):
            let p = (u.s - u.a * v.s) / (1 - u.a * v.a)
            beta = -atan(p)
            alpha = atan((v.s - p * v.a) * cos(beta))
        case let (v?, nil):
            alpha = atan(v.s * cos(beta) + v.a * sin(beta))
        case let (nil, u?):
            beta = asin(u.a * tan(alpha) / hypot(1, u.s)) - atan(u.s)
        default: return nil
        }
        let limit = RawPerspective.maxAngle
        guard abs(alpha) <= (limit + 0.5) * radians, abs(beta) <= (limit + 0.5) * radians else { return nil }
        var result = perspective
        if v != nil { result.vertical = (alpha / radians).clamped(to: -limit...limit) }
        if hFit != nil { result.horizontal = (beta / radians).clamped(to: -limit...limit) }
        let map = result.map(in: size)
        let rolls = guides.map { $0.roll(after: map, size: size) }
        let angle = rolls.reduce(0, +) / Double(rolls.count)
        guard rolls.allSatisfy({ abs($0 - angle) <= 1.5 }) else { return nil }
        return Solution(perspective: result, angle: angle)
    }

    static func automatic(_ image: CGImage, perspective: RawPerspective) -> Solution? {
        guard let scan = Scan(image) else { return nil }
        var guides: [Guide] = []
        for vertical in [true, false] {
            let lines = scan.lines(vertical: vertical)
            guard let best = lines.first, best.span >= 0.5 else { continue }
            let candidates = lines.filter { $0.strength >= 0.43 * best.strength }
            guard let lo = candidates.map(\.position).min(), let hi = candidates.map(\.position).max(),
                  hi - lo >= 0.2 else { continue }
            guides += candidates.map(\.guide)
        }
        guard !Task.isCancelled,
              let result = guided(guides, size: scan.size, perspective: perspective),
              abs(result.angle) <= 30 else { return nil }
        return result
    }

    static func straighten(_ image: CGImage, perspective: RawPerspective, quarterTurns: Int = 0) -> Double? {
        guard let scan = Scan(image) else { return nil }
        let map = perspective.map(in: scan.size)
        let turn = (quarterTurns % 4 + 4) % 4
        let lines = scan.lines(vertical: turn % 2 == 1).filter { (0.08...0.92).contains($0.position) }
        guard !Task.isCancelled else { return nil }
        // A continuous, unambiguous horizon is measurable even on a featureless
        // sea/sky split, where Vision may not recognise the scene at all.
        if let best = lines.first, best.span > 0.66 {
            let angle = best.guide.roll(after: map, size: scan.size)
            guard lines.dropFirst().allSatisfy({
                $0.strength < best.strength * 0.72 ||
                    abs($0.guide.roll(after: map, size: scan.size) - angle) < 2
            }) else { return nil }
            return angle
        }
        // Vision gives a slope, not a location. Do not remap an invented
        // intercept through a perspective correction.
        guard perspective.isNeutral else { return nil }
        let request = VNDetectHorizonRequest()
        let orientations: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientations[turn])
        guard (try? handler.perform([request])) != nil,
              let horizon = request.results?.first, horizon.confidence >= 0.8 else { return nil }
        let angle = horizon.angle * 180 / .pi
        return abs(angle) <= 35 ? angle : nil
    }
}

private extension CropAnalysis.Guide {
    func roll(after map: Keystone, size: CGSize) -> Double {
        func point(_ p: CGPoint) -> CGPoint {
            map.corrected(CGPoint(x: p.x * size.width, y: p.y * size.height))
        }
        let a = point(from), b = point(to)
        let degrees = atan2(b.y - a.y, b.x - a.x) * 180 / .pi
        return degrees - 90 * (degrees / 90).rounded()
    }
}

private extension CropAnalysis {
    struct Line {
        let guide: Guide
        let position: Double
        let span: Double
        let strength: Double
    }

    /// A small directional Hough transform. Votes only propose candidate lines.
    /// The final fit requires continuous support across a substantial part of
    /// the frame, so a texture, noise or a few aligned dots cannot move the crop.
    struct Scan {
        let size: CGSize
        let width: Int, height: Int
        let pixels: [UInt8]

        init?(_ image: CGImage) {
            size = CGSize(width: image.width, height: image.height)
            let scale = min(1, 480 / max(size.width, size.height))
            width = Int((size.width * scale).rounded())
            height = Int((size.height * scale).rounded())
            guard min(width, height) >= 48, !Task.isCancelled,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue),
                  let buffer = context.data else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            pixels = Array(UnsafeBufferPointer(start: buffer.assumingMemoryBound(to: UInt8.self), count: width * height))
            guard let low = pixels.min(), let high = pixels.max(), high - low >= 18 else { return nil }
        }

        struct Edge {
            let position: Double
            let contrast: Int
            let rising: Bool
        }

        func lines(vertical: Bool) -> [Line] {
            // Scan across the normal to the edge, transposing for horizontal lines.
            let n = vertical ? height : width, m = vertical ? width : height
            let step = vertical ? 1 : width, row = vertical ? width : 1
            var rows = [[Edge]](repeating: [], count: n)
            for i in 1..<(n - 1) {
                var edges: [Edge] = []
                func gradient(_ j: Int) -> Int {
                    let k = i * row + j * step
                    return abs(Int(pixels[k + step]) - Int(pixels[k - step]))
                }
                for j in 2..<(m - 2) {
                    let gradientHere = gradient(j)
                    if gradientHere >= 18, gradientHere > gradient(j - 1), gradientHere >= gradient(j + 1) {
                        let k = i * row + j * step
                        let left = gradient(j - 1), right = gradient(j + 1)
                        let fraction = Double(right - left) / Double(2 * (2 * gradientHere - left - right))
                        edges.append(Edge(position: Double(j) + 0.5 + fraction, contrast: gradientHere,
                                          rising: pixels[k + step] > pixels[k - step]))
                    }
                }
                edges.sort { $0.contrast > $1.contrast }
                rows[i] = Array(edges.prefix(12))
            }
            let center = Double(n) * 0.5
            // Keep opposite edges of a narrow railing or stripe separate. Fitting
            // alternating edges would bias a long, precisely straight line.
            let bins = m / 3 + 1
            var peaks: [(votes: Int, slope: Double, offset: Double, rising: Bool)] = []
            for halfDegrees in -70...70 {
                guard !Task.isCancelled else { return [] }
                let slope = tan(Double(halfDegrees) * .pi / 360)
                var votes = [Int](repeating: 0, count: 2 * bins)
                for (i, edges) in rows.enumerated() {
                    let shift = slope * (Double(i) + 0.5 - center)
                    for edge in edges {
                        let bin = Int(((edge.position - shift) / 3).rounded())
                        if bin >= 0, bin < bins { votes[bin + (edge.rising ? bins : 0)] += min(edge.contrast, 80) }
                    }
                }
                for (bin, count) in votes.enumerated() where count > n * 7 {
                    peaks.append((count, slope, Double((bin % bins) * 3), bin >= bins))
                }
            }
            peaks.sort { $0.votes > $1.votes }
            var found: [Line] = []
            for peak in peaks.prefix(64) {
                guard !Task.isCancelled else { return [] }
                let offset = peak.offset / Double(m)
                guard (0.035...0.965).contains(offset),
                      !found.contains(where: { abs($0.position - offset) < 0.03 }) else { continue }
                var run: [CGPoint] = [], best: [CGPoint] = []
                for (i, edges) in rows.enumerated() {
                    let x = Double(i) + 0.5 - center
                    let expected = peak.slope * x + peak.offset
                    guard let edge = edges.first(where: { $0.rising == peak.rising && abs($0.position - expected) < 2.8 }) else { continue }
                    if let last = run.last, x - last.x > max(3, Double(n) * 0.018) {
                        if run.count > best.count { best = run }
                        run = []
                    }
                    run.append(CGPoint(x: x, y: edge.position))
                }
                if run.count > best.count { best = run }
                guard let first = best.first, let last = best.last, best.count >= n / 4,
                      Double(best.count) >= (last.x - first.x) * 0.72 else { continue }
                let x = best.reduce(0) { $0 + $1.x } / Double(best.count)
                let y = best.reduce(0) { $0 + $1.y } / Double(best.count)
                let variance = best.reduce(0) { $0 + ($1.x - x) * ($1.x - x) }
                let slope = best.reduce(0) { $0 + ($1.x - x) * ($1.y - y) } / variance
                let intercept = y - slope * x
                let error = best.reduce(0) { $0 + abs($1.y - slope * $1.x - intercept) } / Double(best.count)
                guard error < 0.85 else { continue }
                func point(_ t: Double) -> CGPoint {
                    let along = (t + center) / Double(n), across = (slope * t + intercept) / Double(m)
                    return vertical ? CGPoint(x: across, y: along) : CGPoint(x: along, y: across)
                }
                let span = (last.x - first.x) / Double(n)
                let strength = span * Double(best.count) * Double(peak.votes)
                found.append(Line(guide: Guide(from: point(first.x), to: point(last.x)),
                                  position: intercept / Double(m), span: span, strength: strength))
                if found.count >= 10 { break }
            }
            return found.sorted { $0.strength > $1.strength }
        }
    }
}
