// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Metal
import XCTest

@MainActor
final class HSLTests: XCTestCase {
    private func pixels(_ colors: [[Float]], _ adjustments: Adjustments, maskCount: Int = 0) throws -> [UInt16] {
        let gpu = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let renderer = try XCTUnwrap(Renderer(device: gpu))
        renderer.masks = Array(repeating: MaskUniform(), count: maskCount)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float,
            width: colors.count, height: 1, mipmapped: false)
        d.storageMode = .shared; d.usage = [.shaderRead, .shaderWrite]
        let input = try XCTUnwrap(gpu.makeTexture(descriptor: d))
        let data: [Float] = colors.flatMap { $0 + [1] }
        data.withUnsafeBytes { input.replace(region: MTLRegionMake2D(0, 0, colors.count, 1), mipmapLevel: 0,
            withBytes: $0.baseAddress!, bytesPerRow: colors.count * 16) }
        let output = try XCTUnwrap(renderer.applyAdjustments(adjustments, to: input))
        var result = [UInt16](repeating: 0, count: colors.count * 4)
        output.getBytes(&result, bytesPerRow: colors.count * 8,
            from: MTLRegionMake2D(0, 0, colors.count, 1), mipmapLevel: 0)
        return result
    }

    func testPointColorSeamLightnessAndNearGreys() throws {
        let colors: [[Float]] = [[0.8,0.2,0.201],[0.8,0.201,0.2],[0.4,0.1,0.1],[0.5,0.501,0.5],[0.1,0.3,0.9]]
        var a = Adjustments()
        let base = try pixels(colors, a)
        a.pointColor = PointColor(sample: SIMD3(0.8, 0.2, 0.2), lightnessWidth: 15)
        XCTAssertEqual(try pixels(colors, a), base)
        a.pointColor?.shift.saturation = -80
        let result = try pixels(colors, a)
        XCTAssertLessThan(result[0], base[0])
        XCTAssertLessThan(abs(Int(result[0])-Int(result[4])), 10)
        XCTAssertEqual(result[8...], base[8...])
        a.enabled = false
        XCTAssertEqual(try pixels(colors, a), try pixels(colors, Adjustments(enabled: false)))
    }

    func testDetailPreservesFlatsAndSeparatesScales() throws {
        let flat = Array(repeating: [Float(0.5),0.5,0.5], count: 2000)
        var a = Adjustments()
        a.clarity = 100
        let base = try pixels(flat, Adjustments())
        XCTAssertEqual(try pixels(flat, a), base)
        var patch = flat
        for i in 994...1006 { patch[i] = [0.55,0.55,0.55] }
        let original = try pixels(patch, Adjustments())
        XCTAssertGreaterThan(try pixels(patch, a)[4000], original[4000])
        a.clarity = -100
        XCTAssertLessThan(try pixels(patch, a)[4000], original[4000])
        a.clarity = 0
        a.texture = 100
        let fine = try pixels(patch, a)
        XCTAssertEqual(fine[4000], original[4000])
        XCTAssertGreaterThan(fine[4024], original[4024])
    }

    func testPickerSamplesBeforeHSLAndRangeNeverReachesOutput() throws {
        let renderer = try XCTUnwrap(Renderer(device: XCTUnwrap(MTLCreateSystemDefaultDevice())))
        let src = try XCTUnwrap(renderer.store.makeWritable(width: 12, height: 3))
        let data: [UInt16] = (0..<36).flatMap { i -> [UInt16] in
            i % 12 < 6 ? [40000,20000,12000,65535] : [15000,17000,20000,65535]
        }
        data.withUnsafeBytes { src.replace(region: MTLRegionMake2D(0,0,12,3), mipmapLevel: 0,
            withBytes: $0.baseAddress!, bytesPerRow: 96) }
        renderer.setLive(src)
        var a = Adjustments()
        a.exposure = 0.5
        renderer.layer2 = a.uniforms
        let p = CGPoint(x: 0.25, y: 0.5)
        let rgb = try XCTUnwrap(renderer.pointSample(at: p))
        XCTAssertGreaterThan(rgb.x, 0.65)
        a.pointColor = PointColor(sample: rgb)
        a.pointColor?.shift.hue = 25
        renderer.hsl = a.colorUniforms
        XCTAssertEqual(renderer.pointSample(at: p), rgb)
        let plain = try XCTUnwrap(renderer.applyLayer2(to: src)).rgba16Bytes()
        renderer.showPointRange = true
        XCTAssertEqual(try XCTUnwrap(renderer.applyLayer2(to: src)).rgba16Bytes(), plain)
        var range = a.colorUniforms
        range.mode = 1
        let mask = try XCTUnwrap(renderer.applyLayer2(to: src, hsl: range))
        XCTAssertEqual(Session.sample(mask, at: p)?.x, 1)
        XCTAssertEqual(Session.sample(mask, at: CGPoint(x: 0.8, y: 0.5))?.x, 0)
        var output = HSLUniforms()
        output.mode = 3
        output.detail.z = 1
        let sharp = try XCTUnwrap(renderer.applyLayer2(to: src, hsl: output))
        XCTAssertEqual(Session.sample(sharp, at: p), Session.sample(src, at: p))
        XCTAssertNotEqual(sharp.rgba16Bytes(), src.rgba16Bytes())
    }

    func testSplitWhiteBalanceAndWheelStrength() throws {
        let card: [[Float]] = [[0.12,0.12,0.12],[0.3857,0.3857,0.3857],[0.78,0.78,0.78]]
        var grade = Adjustments()
        let plain = try pixels(card, grade)
        grade.shadowBalance.warmth = 50
        let shadow = try pixels(card, grade)
        XCTAssertGreaterThan(shadow[0], shadow[2])
        XCTAssertEqual(shadow[4...], plain[4...])
        grade.highlightBalance.tint = 50
        let split = try pixels(card, grade)
        XCTAssertEqual(split[0..<8], shadow[0..<8])
        XCTAssertGreaterThan(split[8], split[9])
        grade.colorBalance.master.saturation = 0.25
        grade.colorBalance.highlights.luminance = -0.2
        let full = try pixels(card, grade)
        grade.colorBalanceAmount = 0
        XCTAssertEqual(try pixels(card, grade), split)
        grade.colorBalanceAmount = 50
        let half = try pixels(card, grade)
        XCTAssertGreaterThan(half[0], split[0])
        XCTAssertLessThan(half[0], full[0])
        grade.enabled = false
        XCTAssertEqual(try pixels(card, grade), plain)
    }

    func testBrightRampDoesNotReverseUnderHighlightRecovery() throws {
        let ramp: [[Float]] = (0...128).map { i in
            let v = Float(i) / 128
            return [v, v, v]
        }
        var a = Adjustments()
        a.exposure = 3
        a.highlights = -100
        let output = try pixels(ramp, a)
        let red = stride(from: 0, to: output.count, by: 4).map { output[$0] }
        XCTAssertTrue(zip(red, red.dropFirst()).allSatisfy { $0 <= $1 })
        XCTAssertEqual(red.last, 65535)
    }

    func testNearlyNeutralGradientCannotAcquireAHueEdge() throws {
        // Cross grey from cyan to red in 16-bit increments, including grain-sized offsets.
        for grey: Float in [0.01, 0.5, 0.99] {
            let colors: [[Float]] = (-128...128).map { [grey + Float($0) / 65535, grey, grey] }
            let baseline = try pixels(colors, Adjustments())
            for (sat, light) in [(10.0, 0.0), (0, 10), (0, -10), (100, 100), (-100, -100)] {
                var a = Adjustments()
                a.hsl.red.saturation = sat
                a.hsl.red.lightness = light
                let result = try pixels(colors, a)
                let maxStep = zip(result, result.dropFirst(4)).map { abs(Int($0) - Int($1)) }.max()!
                XCTAssertLessThanOrEqual(maxStep, 5)
                XCTAssertEqual(result[512...514], baseline[512...514])
            }
        }
    }

    func testBlueSkyRampAndGrainStayContinuous() throws {
        var colors = [[Float]]()
        for i in 0...1024 {
            let t = Float(i) / 1024
            // A pale horizon grading into blue with alternating fine chroma noise.
            let grain: Float = i.isMultiple(of: 2) ? 0.0005 : -0.0005
            colors.append([0.92 - 0.56*t + grain, 0.92 - 0.32*t, 0.92 - 0.09*t - grain])
        }
        var a = Adjustments()
        a.hsl.blue.saturation = 45
        a.hsl.blue.lightness = -35
        a.hsl.aqua.lightness = 15
        let result = try pixels(colors, a)
        let maxStep = zip(result, result.dropFirst(4)).map { abs(Int($0) - Int($1)) }.max()!
        XCTAssertLessThan(maxStep, 300)
        XCTAssertLessThan(result[result.count - 4], 23_000)
    }

    func testLightnessAndSaturationStillMoveSkinWithoutClipping() throws {
        let colors: [[Float]] = [[0.7,0.5,0.3], [0.999,0.997,0.995], [0.005,0.003,0.001]]
        let base = try pixels(colors, Adjustments())
        var a = Adjustments()
        a.hsl.orange.saturation = 30
        let saturated = try pixels(colors, a)
        XCTAssertGreaterThan(saturated[0], base[0])
        XCTAssertLessThan(saturated[2], base[2])
        a.hsl.orange.saturation = 0
        for sign in [-1.0, 1.0] {
            a.hsl.orange.lightness = sign * 30
            let result = try pixels(colors, a)
            XCTAssertGreaterThan(Double(Int(result[1]) - Int(base[1])) * sign, 500)
            XCTAssertLessThan(result[4], 65535)
            XCTAssertGreaterThan(result[10], 0)
        }
    }

    func testOldSidecarAndNewRoundtrip() throws {
        var a = Adjustments(); a.exposure = 0.7
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as? [String: Any])
        json.removeValue(forKey: "hsl")
        let old = try JSONDecoder().decode(Adjustments.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(old, a)
        a.clarity = -22
        a.texture = 13
        a.pointColor = PointColor(sample: SIMD3(0.1,0.6,0.9))
        a.pointColor?.shift.hue = 15
        a.hsl.orange.hue = 15; a.hsl.blue.saturation = -40; a.hsl.red.lightness = 12
        XCTAssertEqual(try JSONDecoder().decode(Adjustments.self, from: JSONEncoder().encode(a)), a)
        var sidecar = Sidecar(); sidecar.adjustments = a
        XCTAssertEqual(try JSONDecoder().decode(Sidecar.self, from: JSONEncoder().encode(sidecar)).adjustments, a)
    }

    func testPointGradeSchemaAndClipboard() throws {
        var a = Adjustments()
        a.pointColor = PointColor(sample: SIMD3(0.8, 0.2, 0.1))
        a.pointColor?.shift.hue = 15
        a.clarity = 13
        a.texture = -7
        let patch: JSONValue = ["adjustments": ["pointColor": try .from(a.pointColor), "clarity": 13, "texture": -7]]
        _ = try AgentDocument.validate(patch)
        let doc = try AgentDocument(Sidecar()).merged(with: patch)
        XCTAssertEqual(doc.adjustments, a)
        var source = Sidecar()
        source.adjustments = a
        let clip = SettingsClip(groups: [.postDev], settings: source, sourceName: "sample")
        XCTAssertEqual(clip.applied(to: Sidecar()).adjustments, a)
        XCTAssertThrowsError(try AgentDocument.validate(["adjustments": ["pointColor": ["hueWidth": -1]]]))
        let clear: JSONValue = ["adjustments": ["pointColor": .null]]
        _ = try AgentDocument.validate(clear)
        XCTAssertNil(try doc.merged(with: clear).adjustments.pointColor)
    }

    func testSchemaReadbackAndWholePatchRefusal() throws {
        let before = AgentDocument(Sidecar())
        let after = try before.merged(with: ["adjustments": ["hsl": ["orange": ["hue": 15, "lightness": -20]]]])
        XCTAssertEqual(after.adjustments.hsl.orange.hue, 15)
        XCTAssertEqual(try after.json["adjustments"]?["hsl"]?["orange"]?["hue"], .number(15))
        XCTAssertThrowsError(try AgentDocument.validate( ["adjustments": ["exposure": 1, "hsl": ["red": ["hue": 31]]]]))
        XCTAssertThrowsError(try AgentDocument.validate( ["adjustments": ["hsl": ["red": ["lightness": .null]]]]))
        XCTAssertEqual(before.adjustments, Adjustments())
    }

    func testPostDevCopyIsExplicitAndDoesNotCopyGeometry() {
        var source = Sidecar(); source.adjustments.hsl.green.saturation = -70
        source.adjustments.exposure = 1; source.geometry.angle = 5
        let target = Sidecar()
        XCTAssertEqual(SettingsClip(groups: [.filmAndPaper], settings: source, sourceName: "source").applied(to: target).adjustments, target.adjustments)
        let pasted = SettingsClip(groups: [.postDev], settings: source, sourceName: "source").applied(to: target)
        XCTAssertEqual(pasted.adjustments, source.adjustments)
        XCTAssertEqual(pasted.geometry, target.geometry)
    }

    func testNeutralAndDisabledAreExactAndGreyIsUntouched() throws {
        let colors: [[Float]] = [[0,0,0],[0.18,0.18,0.18],[0.7,0.7,0.7],[1,1,1],[0.7,0.45,0.3],[1,0,0],[0,0,1]]
        let baseline = try pixels(colors, Adjustments())
        var a = Adjustments(); XCTAssertEqual(a.hsl.uniforms.active, 0)
        XCTAssertEqual(try pixels(colors, a), baseline)
        a.hsl.red.hue = 30; a.hsl.red.lightness = 30
        let changed = try pixels(colors, a)
        XCTAssertEqual(Array(changed.prefix(16)), Array(baseline.prefix(16)))
        a.enabled = false
        XCTAssertEqual(try pixels(colors, a), baseline)
    }

    func testTargetSkinSaturatedColorsAndCircularSeam() throws {
        let colors: [[Float]] = [[0.7,0.45,0.3],[0,0,1],[1,0.001,0],[1,0,0.001]]
        let baseline = try pixels(colors, Adjustments())
        var a = Adjustments(); a.hsl.orange.saturation = 50; a.hsl.red.hue = 20
        let result = try pixels(colors, a)
        XCTAssertNotEqual(Array(result.prefix(3)), Array(baseline.prefix(3)))
        XCTAssertEqual(Array(result[4..<7]), Array(baseline[4..<7]), "non-target blue moved")
        for channel in 0..<3 { XCTAssertLessThan(abs(Int(result[8+channel])-Int(result[12+channel])), 250) }
        XCTAssertGreaterThan(result[8], 65000); XCTAssertGreaterThan(result[9], 18000)
    }
    func testFourAndEightMasksKeepTheirGPUBufferValid() throws {
        let colors: [[Float]] = [[0.8,0.2,0.1],[0.2,0.4,0.9]]
        var a = Adjustments(); a.hsl.red.hue = 10
        let baseline = try pixels(colors, a)
        XCTAssertEqual(baseline[3], 65535)
        for count in [4,8] { XCTAssertEqual(try pixels(colors, a, maskCount: count), baseline) }
        XCTAssertEqual(MemoryLayout<Layer2Uniforms>.stride, 224)
        XCTAssertEqual(MemoryLayout<HSLUniforms>.stride, 272)
    }

    func testTinyHSLDoesNotClipExposureBeforeTheVignette() throws {
        let colors = Array(repeating: [Float(0.7),0.3,0.1], count:64)
        var a = Adjustments(); a.exposure = 1; a.vignette.amount = -100; a.vignette.midpoint = 0
        let before = try pixels(colors, a)
        a.hsl.red.hue = 0.0001
        let after = try pixels(colors, a)
        for (x,y) in zip(before, after) { XCTAssertLessThan(abs(Int(x)-Int(y)), 5) }
    }

    func testEveryAnchorChangesOnlyItsOwnCenteredColor() throws {
        let colors: [[Float]] = [[1,0,0],[1,0.5,0],[1,1,0],[0,1,0],[0,1,1],[0,0,1],[0.5,0,1],[1,0,1]]
        let neutral=try pixels(colors,Adjustments())
        for band in 0..<8 {
            var a=Adjustments();a.hsl[keyPath:HSLAdjustments.keys[band]].hue=10
            let changed=try pixels(colors,a)
            for color in 0..<8 {
                let range=(color*4)..<(color*4+3)
                if color == band {XCTAssertNotEqual(Array(changed[range]),Array(neutral[range]))}
                else {XCTAssertEqual(Array(changed[range]),Array(neutral[range]))}
            }
        }
    }

}
