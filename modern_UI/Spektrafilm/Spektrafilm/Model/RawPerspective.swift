// SPDX-FileCopyrightText: 2026 Hanze Qiu (Keystone projection)
// SPDX-FileCopyrightText: 2026 LittleSixNine (FrameMatter integration)
// SPDX-License-Identifier: GPL-3.0-or-later
// Keystone math adapted from SpektraLab 2.2.0, commit 243d3a362a6443db34109a93b622230699596d68.

import CoreImage
import simd

/// Single-photo correction in upright source pixels, before the crop, film and borders.
/// The historical type name is also used by older projects' perspective controls.
struct RawPerspective: Codable, Equatable, Hashable, Sendable {
    var vertical: Double = 0
    var horizontal: Double = 0
    var aspect: Double = 0
    var scale: Double = 100
    var offsetX: Double = 0
    var offsetY: Double = 0
    var constrain = true
    static let maxAngle: Double = 30
    var isNeutral: Bool {
        vertical == 0 && horizontal == 0 && aspect == 0 && offsetX == 0 && offsetY == 0
            && (scale == 100 || (constrain && scale < 100))
    }

    func map(in size: CGSize) -> Keystone {
        Keystone.make(vertical: vertical.isFinite ? vertical : 0, horizontal: horizontal.isFinite ? horizontal : 0,
                      size: size, aspect: aspect.isFinite ? aspect : 0, scale: scale.isFinite ? scale : 100,
                      offsetX: offsetX.isFinite ? offsetX : 0, offsetY: offsetY.isFinite ? offsetY : 0,
                      constrain: constrain)
    }

    func applying(to image: CIImage) throws -> CIImage {
        guard !isNeutral else { return image }
        let extent = image.extent.integral, size = extent.size
        let map = map(in: size)
        let source = image.transformed(by: .init(translationX: -extent.minX, y: -extent.minY))
        func up(_ p: CGPoint) -> CIVector { CIVector(x:p.x,y:size.height-p.y) }
        guard let filter = CIFilter(name:"CIPerspectiveTransform") else { throw Failure.unavailable }
        filter.setValue(source,forKey:kCIInputImageKey)
        filter.setValue(up(map.corrected(CGPoint(x:0,y:0))),forKey:"inputTopLeft")
        filter.setValue(up(map.corrected(CGPoint(x:size.width,y:0))),forKey:"inputTopRight")
        filter.setValue(up(map.corrected(CGPoint(x:size.width,y:size.height))),forKey:"inputBottomRight")
        filter.setValue(up(map.corrected(CGPoint(x:0,y:size.height))),forKey:"inputBottomLeft")
        guard let made = filter.outputImage else { throw Failure.unavailable }
        let frame = CGRect(origin: .zero, size: size)
        // An unconstrained projection can leave part of the output empty. Do
        // not smear its last row or column into the gap.
        return constrain ? made.clampedToExtent().cropped(to: frame)
                         : made.composited(over: CIImage(color: .black).cropped(to: frame)).cropped(to: frame)
    }
    enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? { "Perspective correction could not be constructed." }
    }
}

extension RawPerspective {
    // Earlier sidecars and presets only store vertical and horizontal.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vertical = try c.decodeIfPresent(Double.self, forKey: .vertical) ?? vertical
        horizontal = try c.decodeIfPresent(Double.self, forKey: .horizontal) ?? horizontal
        aspect = try c.decodeIfPresent(Double.self, forKey: .aspect) ?? aspect
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? scale
        offsetX = try c.decodeIfPresent(Double.self, forKey: .offsetX) ?? offsetX
        offsetY = try c.decodeIfPresent(Double.self, forKey: .offsetY) ?? offsetY
        constrain = try c.decodeIfPresent(Bool.self, forKey: .constrain) ?? constrain
    }
}

struct Keystone: Equatable, Sendable {
    /// Source pixels → corrected pixels.
    var forward: simd_double3x3
    /// Corrected pixels → source pixels.
    var inverse: simd_double3x3
    /// How much the corrected frame is of the re-projected picture (≤ 1).
    var fill: Double

    static let identity = Keystone(forward: matrix_identity_double3x3, inverse: matrix_identity_double3x3, fill: 1)
    var isIdentity: Bool { fill == 1 && forward == matrix_identity_double3x3 }

    static func apply(_ m: simd_double3x3, _ p: CGPoint) -> CGPoint {
        let v = m * SIMD3<Double>(Double(p.x), Double(p.y), 1)
        let w = abs(v.z) < 1e-12 ? 1e-12 : v.z
        return CGPoint(x: v.x / w, y: v.y / w)
    }

    func corrected(_ source: CGPoint) -> CGPoint { Self.apply(forward, source) }
    func source(_ corrected: CGPoint) -> CGPoint { Self.apply(inverse, corrected) }

    /// The keystone of a frame `size` pixels large, `vertical` and
    /// `horizontal` degrees of the camera's turn.
    static func make(vertical: Double, horizontal: Double, size: CGSize, aspect: Double = 0,
                     scale: Double = 100, offsetX: Double = 0, offsetY: Double = 0,
                     constrain: Bool = true) -> Keystone {
        let zoom = scale.clamped(to: (constrain ? 100 : 50)...150) / 100
        guard vertical != 0 || horizontal != 0 || aspect != 0 || zoom != 1 || offsetX != 0 || offsetY != 0 else {
            return .identity
        }
        let w = max(Double(size.width), 1), h = max(Double(size.height), 1)
        let f = max(w, h), cx = w / 2, cy = h / 2
        let k = simd_double3x3(rows: [SIMD3(f, 0, cx), SIMD3(0, f, cy), SIMD3(0, 0, 1)])
        let a = vertical.clamped(to: -RawPerspective.maxAngle...RawPerspective.maxAngle) * .pi / 180
        let b = horizontal.clamped(to: -RawPerspective.maxAngle...RawPerspective.maxAngle) * .pi / 180
        let rx = simd_double3x3(rows: [SIMD3(1, 0, 0), SIMD3(0, cos(a), -sin(a)), SIMD3(0, sin(a), cos(a))])
        let ry = simd_double3x3(rows: [SIMD3(cos(b), 0, sin(b)), SIMD3(0, 1, 0), SIMD3(-sin(b), 0, cos(b))])
        let turned = k * rx * ry * k.inverse
        // The centre back to the centre.
        let c = apply(turned, CGPoint(x: cx, y: cy))
        let back = simd_double3x3(rows: [SIMD3(1, 0, cx - Double(c.x)), SIMD3(0, 1, cy - Double(c.y)), SIMD3(0, 0, 1)])
        // Change aspect around the centre at constant area. ±100 doubles
        // or halves the ratio. Positive shifts move the image right/down.
        let sx = exp2(aspect.clamped(to: -100...100) / 200)
        let stretch = simd_double3x3(rows: [SIMD3(sx, 0, cx * (1 - sx)),
                                            SIMD3(0, 1 / sx, cy * (1 - 1 / sx)), SIMD3(0, 0, 1)])
        let projected = stretch * (back * turned)
        let dx = w * offsetX.clamped(to: -50...50) / 100
        let dy = h * offsetY.clamped(to: -50...50) / 100
        let toSource = projected.inverse
        // Fit all four output corners *after* shifting. The translated
        // centre stays in the output, so extra magnification preserves fit.
        func inside(_ s: Double) -> Bool {
            for (x, y) in [(0.0, 0.0), (w, 0.0), (w, h), (0.0, h)] {
                let v = toSource * SIMD3(cx + s * (x - cx - dx), cy + s * (y - cy - dy), 1)
                guard v.z > 1e-9 else { return false }
                let px = v.x / v.z, py = v.y / v.z
                if px < -1e-6 || py < -1e-6 || px > w + 1e-6 || py > h + 1e-6 { return false }
            }
            return true
        }
        var fill = 1.0
        if constrain && !inside(1) {
            var lo = 0.0, hi = 1.0
            for _ in 0..<48 {
                let mid = (lo + hi) / 2
                if inside(mid) { lo = mid } else { hi = mid }
            }
            fill = max(lo, 1e-3)
        }
        let m = zoom / fill
        let reposition = simd_double3x3(rows: [SIMD3(m, 0, cx + dx - m * cx),
                                               SIMD3(0, m, cy + dy - m * cy), SIMD3(0, 0, 1)])
        let forward = reposition * projected
        return Keystone(forward: forward, inverse: forward.inverse, fill: fill)
    }
}
