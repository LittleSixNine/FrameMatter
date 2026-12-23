import CoreImage
import Metal
import XCTest

@MainActor
final class AdaptiveInputTests: XCTestCase {
    func testManualInputRampAndExtendedRange() throws {
        let greys = (0...256).map { Float(0.18 * exp2(Double($0-128)/16)) }
        var rgba = greys.flatMap { [$0,$0,$0,Float(1)] }
        rgba += [0.54,0.21,0.08,1]
        let n = greys.count + 1
        let size = CGSize(width: n, height: 1)
        let image = CIImage(bitmapData: rgba.withUnsafeBytes { Data($0) }, bytesPerRow: n*16,
                            size: size, format: .RGBAf, colorSpace: ImageDecoder.linearP3)
        let frame = DecodedImage(linear: image, display: image, pixelSize: size, isRAW: false,
                                 sourceURL: URL(fileURLWithPath: "/unused"), asShotTemperature: nil, asShotTint: nil)
        func sample(_ input: ManualInput) throws -> [Float] {
            let result = try frame.adjustingInput(input)
            var data = [Float](repeating: 0, count: n*4)
            ImageDecoder.context.render(result.linear, toBitmap: &data, rowBytes: n*16, bounds: image.extent,
                                        format: .RGBAf, colorSpace: ImageDecoder.linearP3)
            return data
        }
        XCTAssertTrue(try frame.adjustingInput(ManualInput()).linear === image)
        let base = try sample(ManualInput())
        XCTAssertEqual(try sample(ManualInput(exposure: 5))[512], base[512]*32, accuracy: 0.01)
        XCTAssertEqual(try sample(ManualInput(exposure: -5))[512], base[512]/32, accuracy: 0.0001)
        for sign in [-1.0, 1.0] {
            let p = try sample(ManualInput(contrast: sign*50, brightness: -sign*50,
                                           highlights: sign*100, shadows: -sign*100))
            for i in 1...256 {
                XCTAssertTrue(p[4*i].isFinite)
                XCTAssertGreaterThanOrEqual(p[4*i], p[4*i-4])
                XCTAssertEqual(p[4*i], p[4*i+2], accuracy: 0.001)
            }
            XCTAssertGreaterThan(p[1024], 1)
        }
        let h = try sample(ManualInput(highlights: -75))
        XCTAssertEqual(h[256], base[256])
        XCTAssertLessThan(h[768], base[768])
        let s = try sample(ManualInput(shadows: 75))
        XCTAssertGreaterThan(s[256], base[256])
        XCTAssertEqual(s[768], base[768])
        XCTAssertGreaterThan(try sample(ManualInput(brightness: 50))[512], base[512])
        XCTAssertEqual(try sample(ManualInput(contrast: 50))[512], base[512], accuracy: 0.001)
        let mono = try sample(ManualInput(saturation: -100))
        XCTAssertEqual(mono[1028], mono[1030], accuracy: 0.0002)
        let color = try sample(ManualInput(saturation: 100))
        XCTAssertGreaterThan(color[1028]-color[1030], base[1028]-base[1030])
    }

    func testOldManualInputsDoNotReactivateDisabledValues() throws {
        let disabled = Data(#"{"enabled":false,"exposure":2.0}"#.utf8)
        let enabled = Data(#"{"enabled":true,"exposure":2.0}"#.utf8)
        XCTAssertTrue(try JSONDecoder().decode(ManualInput.self, from: disabled).isNeutral)
        XCTAssertEqual(try JSONDecoder().decode(ManualInput.self, from: enabled), ManualInput(exposure: 2))
        var source = Sidecar.newPhoto
        source.decode.manualInput = ManualInput(exposure: -4, contrast: 20, brightness: 15,
            highlights: -80, shadows: 55, balance: BalanceShift(warmth: 30, tint: -5), saturation: 20)
        let copied = DevelopPreset(name: "Input", source: source, items: PresetItem.full).applied(to: Sidecar())
        XCTAssertEqual(copied.renderDecode.manualInput, source.decode.manualInput)
        XCTAssertTrue(copied.adjustments.isNeutral)
        XCTAssertEqual(try JSONDecoder().decode(Sidecar.self, from: JSONEncoder().encode(source)), source)
    }

    func testManualInputSchemaAllowsFiveStopsAndTonalControls() throws {
        let patch: JSONValue = ["decode": ["manualInput": ["exposure": 5, "contrast": -50,
            "brightness": 50, "highlights": -100, "shadows": 100, "saturation": 100]]]
        XCTAssertNoThrow(try AgentDocument.validate(patch))
        XCTAssertThrowsError(try AgentDocument.validate(["decode": ["manualInput": ["exposure": 5.1]]]))
    }

    func testNewPhotoDefaultsAndLegacyMissingFieldsRemainSeparate() throws {
        XCTAssertEqual(Sidecar.newPhoto.params.fullDelta["auto_exposure"], .bool(false))
        XCTAssertFalse(Sidecar.newPhoto.params.needsFaceEvidence)
        XCTAssertEqual(Sidecar.newPhoto.params.autoExposureMethod, "adaptive")
        XCTAssertEqual(Sidecar.newPhoto.decode.rawInterpretation, .shadowNeutralV1)
        let old = try JSONDecoder().decode(Sidecar.self, from: Data("{}".utf8))
        XCTAssertEqual(old.decode.rawInterpretation, .legacy)
        XCTAssertEqual(old.params.autoExposureMethod, "balanced")
        let legacyDecode = Data(#"{"whiteBalance":"As Shot","temperature":5500,"tint":0,"lensCorrection":false}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(DecodeSettings.self, from: legacyDecode).rawInterpretation, .legacy)
        let fresh = Sidecar.newPhoto
        XCTAssertEqual(try JSONDecoder().decode(Sidecar.self, from: JSONEncoder().encode(fresh)), fresh)
        let document = String(decoding: try JSONEncoder().encode(fresh), as: UTF8.self)
        XCTAssertFalse(document.contains("faces"))
        XCTAssertFalse(document.contains(FrameFaceDetector.identity))
    }

    func testDirectExposureKeepsDormantEditsAndLegacyCapture() throws {
        var p = FilmParams.newPhoto
        p.exposureCompensationEV = -2
        p.sceneCurve.luma.points = [.zero, CGPoint(x: 0.5, y: 0.7), CGPoint(x: 1, y: 1)]
        p.sceneLatitude.active = true
        p.sceneLatitudeOther.active = true
        p.pairSplit = 0.5
        let off = p.fullDelta
        XCTAssertEqual(off["auto_exposure"], .bool(false))
        XCTAssertEqual(off["exposure_compensation_ev"], .double(0))
        XCTAssertEqual(off["scene_curve"], .string(""))
        XCTAssertEqual(off["scene_latitude_active"], .bool(false))
        XCTAssertEqual(off["scene_latitude_b_active"], .bool(false))
        var captured = p
        captured.simulateCapture = true
        XCTAssertTrue(captured.needsFaceEvidence)
        XCTAssertEqual(captured.fullDelta["scene_latitude_b_active"], .bool(true))
        XCTAssertEqual(captured.fullDelta["exposure_compensation_ev"], .double(-2))
        XCTAssertNotEqual(captured.fullDelta["scene_curve"], .string(""))
        XCTAssertTrue(p.delta(from: captured).layers.contains(.shoot))
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as? [String: Any])
        old.removeValue(forKey: "simulateCapture")
        XCTAssertEqual(try JSONDecoder().decode(FilmParams.self, from: JSONSerialization.data(withJSONObject: old)), captured)
        var source = Sidecar.newPhoto
        source.params = p
        XCTAssertFalse(DevelopPreset(name: "direct", source: source, items: PresetItem.full).applied(to: Sidecar()).params.simulateCapture)
        XCTAssertTrue(SettingsClip(groups: [.postDev], settings: source, sourceName: "grade")
            .applied(to: Sidecar()).params.simulateCapture)
    }

    func testDecodeCacheKeepsLegacyBytesAndSeparatesNeutral() throws {
        let legacy = DecodeSettings()
        let expected = #"{"lensCorrection":false,"temperature":5500,"tint":0,"whiteBalance":"As Shot"}"#
        XCTAssertEqual(CacheKey.decodeConfiguration(legacy), expected)
        var neutral = legacy
        neutral.rawInterpretation = .shadowNeutralV1
        XCTAssertNotEqual(CacheKey.decodeConfiguration(legacy), CacheKey.decodeConfiguration(neutral))
        let url = URL(fileURLWithPath: "/tmp/adaptive-input-cache.ARW")
        let a = Session.printCacheKey(url: url, params: .default, settings: legacy,
                                     tier: .live, previewLongEdge: 2560, engineVersion: "test")
        let b = Session.printCacheKey(url: url, params: .newPhoto, settings: neutral,
                                     tier: .live, previewLongEdge: 2560, engineVersion: "test")
        XCTAssertNotEqual(a, b)
        XCTAssertFalse(b.configuration.contains(FrameFaceDetector.identity))
        var captured = FilmParams.newPhoto
        captured.simulateCapture = true
        let metered = Session.printCacheKey(url: url, params: captured, settings: neutral,
                                           tier: .live, previewLongEdge: 2560, engineVersion: "test")
        XCTAssertTrue(metered.configuration.contains(FrameFaceDetector.identity))
        XCTAssertNotEqual(metered, b)
        XCTAssertFalse(a.configuration.contains(FrameFaceDetector.identity))
    }

    func testCopyExposureDoesNotCopyDecodeAndRAWGroupIsExplicit() {
        let source = Sidecar.newPhoto, target = Sidecar()
        let exposure = SettingsClip(groups: [.exposure], settings: source, sourceName: "source").applied(to: target)
        XCTAssertEqual(exposure.params.autoExposureMethod, "adaptive")
        XCTAssertEqual(exposure.decode.rawInterpretation, .legacy)
        let clip = SettingsClip(groups: [.rawInterpretation], settings: source, sourceName: "source")
        let copied = clip.applied(to: target)
        XCTAssertEqual(copied.decode.rawInterpretation, .shadowNeutralV1)
        XCTAssertEqual(copied.params, target.params)
        XCTAssertEqual(clip.applied(to: target, perspectiveAllowed: false), target)
    }

    func testAgentPatchKeepsMeterAndDecodeIndependentAndRejectsFaceEdits() throws {
        let before = AgentDocument(params: .default, adjustments: .default, geometry: .default, decode: DecodeSettings())
        let changed = try before.merged(with: ["params": ["autoExposureMethod": "adaptive"]])
        XCTAssertEqual(changed.decode.rawInterpretation, .legacy)
        let decoded = try before.merged(with: ["decode": ["rawInterpretation": "shadowNeutralV1"]])
        XCTAssertEqual(decoded.params, before.params)
        XCTAssertThrowsError(try AgentDocument.validate(["decode": ["rawInterpretation": "unknown"]]))
        XCTAssertThrowsError(try AgentDocument.validate(["decode": ["faces": []]]))
    }

    func testFaceExtentRejectsNonfiniteEmptyAndOverflowBeforeConversion() throws {
        XCTAssertEqual(try FrameFaceDetector.sourceSize(CGRect(x: 0, y: 0, width: 1600, height: 1067)).width, 1600)
        for extent in [CGRect.zero, CGRect.infinite,
                       CGRect(x: 0, y: 0, width: Double(Int.max), height: 2),
                       CGRect(x: 0, y: 0, width: 1e10, height: 1e10)] {
            XCTAssertThrowsError(try FrameFaceDetector.sourceSize(extent))
        }
    }

    func testNewRAWClipboardGroupStartsOff() throws {
        let name = "adaptive-clipboard-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let session = Session(clipboardDefaults: defaults)
        XCTAssertFalse(session.clipboardGroups.contains(.rawInterpretation))
        session.clipboardGroups.insert(.rawInterpretation)
        XCTAssertTrue(Session(clipboardDefaults: defaults).clipboardGroups.contains(.rawInterpretation))
    }

    func testCancelledDevelopStopsBeforeVisionAndFullFrame() async throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            // A cancelled stage must stop before it even inspects the image.
            XCTAssertThrowsError(try DecodeLifetime().faceEvidence(display: .empty(), key: "cancel")) {
                XCTAssertTrue($0 is CancellationError)
            }
            XCTAssertThrowsError(try ImageDecoder.engineFrame(from: CIImage.empty(), device: device)) {
                XCTAssertTrue($0 is CancellationError)
            }
        }
        try await task.value
    }

    func testFaceReuseRequiresSameFileDecodeDetectorCropAndDisplayExtent() throws {
        let cache = FaceEvidenceCache()
        var calls = 0
        let url = URL(fileURLWithPath: "/test/a.arw")
        func meter(_ source: String = "version1", settings: DecodeSettings = DecodeSettings(),
                   domain: String = "vision1;whole", width: Int = 64, file: URL? = nil) throws {
            let decode = DecodeKey(url: file ?? url, settings: settings)
            let rect = CGRect(x: 0, y: 0, width: width, height: 48)
            _ = try cache.evidence(for: decode, source: source, domain: domain, extent: rect) {
                calls += 1
                return FrameFaceDetector.Evidence(width: width, height: 48, faces: [])
            }
        }
        try meter()
        try meter()
        XCTAssertEqual(calls, 1, "a successful no-face result is reusable too")
        var custom = DecodeSettings()
        custom.whiteBalance = .custom
        try meter(settings: custom)
        try meter("version2")
        try meter(domain: "vision2;whole")
        try meter(domain: "vision1;crop")
        try meter(width: 48)
        try meter(file: url.deletingLastPathComponent().appending(path: "b.arw"))
        XCTAssertEqual(calls, 7)
        try meter(url.path)
        try meter(url.path)
        let pair = url.appendingPathExtension(HalfFramePair.fileExtension)
        try meter(file: pair)
        try meter(file: pair)
        XCTAssertEqual(calls, 11, "unversioned files and composites must bypass the cache")
    }

    func testFailedFaceDetectionCannotReplaceAValidRetry() throws {
        let cache = FaceEvidenceCache()
        let decode = DecodeKey(url: URL(fileURLWithPath: "/test/a.arw"), settings: DecodeSettings())
        let extent = CGRect(x: 0, y: 0, width: 64, height: 48)
        XCTAssertThrowsError(try cache.evidence(for: decode, source: "v1", domain: "whole", extent: extent) {
            throw CancellationError()
        })
        let result = try cache.evidence(for: decode, source: "v1", domain: "whole", extent: extent) {
            FrameFaceDetector.Evidence(width: 64, height: 48, faces: [])
        }
        XCTAssertEqual(result.width, 64)
    }

    func testSuccessfulNoFaceEvidenceAndPerDecodeCache() throws {
        let solid = CIImage(color: CIColor(red: 0.2, green: 0.2, blue: 0.2))
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 48))
        let lifetime = DecodeLifetime()
        let evidence = try lifetime.faceEvidence(display: solid, key: "same-domain")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(evidence.utf8)) as? [String: Any])
        XCTAssertEqual(json["width"] as? Int, 64)
        XCTAssertEqual(json["height"] as? Int, 48)
        XCTAssertEqual(json["detector"] as? String, FrameFaceDetector.identity)
        XCTAssertEqual((json["faces"] as? [[String: Any]])?.count, 0)
        // A hit must not invoke Vision or try to render another image.
        XCTAssertEqual(try lifetime.faceEvidence(display: CIImage.empty(), key: "same-domain"), evidence)
        // A preset using the same crop only needs dimensions for the smaller
        // engine input. Empty display would fail if it tried to run Vision again.
        let preview = try lifetime.faceEvidence(display: CIImage.empty(), key: "same-domain",
                                                frameExtent: CGRect(x: 0, y: 0, width: 32, height: 24))
        let small = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(preview.utf8)) as? [String: Any])
        XCTAssertEqual(small["width"] as? Int, 32)
        XCTAssertEqual(small["height"] as? Int, 24)
        XCTAssertEqual((small["faces"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual(try lifetime.faceEvidence(display: CIImage.empty(), key: "same-domain"), evidence)
        XCTAssertThrowsError(try lifetime.faceEvidence(display: CIImage.empty(), key: "changed-domain"))
        XCTAssertThrowsError(try DecodeLifetime().faceEvidence(display: CIImage.empty(), key: "same-domain"))
    }

    func testTileGeometryUsesActualIntegerRectsAndBottomLeftMapping() {
        let rects = FrameFaceDetector.tileRects(width: 1600, height: 1067)
        XCTAssertEqual(rects, [CGRect(x: 0, y: 426, width: 960, height: 641),
                             CGRect(x: 640, y: 426, width: 960, height: 641),
                             CGRect(x: 0, y: 0, width: 960, height: 641),
                             CGRect(x: 640, y: 0, width: 960, height: 641)])
        let bottom = FrameFaceDetector.normalizedROI(rects[0], width: 1600, height: 1067)
        let top = FrameFaceDetector.normalizedROI(rects[2], width: 1600, height: 1067)
        XCTAssertEqual(bottom.minY, 0)
        XCTAssertEqual(top.maxY, 1)
        XCTAssertEqual(bottom.width, 0.6)
        XCTAssertEqual(bottom.height, 641.0 / 1067)
        let portrait = FrameFaceDetector.tileRects(width: 1067, height: 1600)
        XCTAssertEqual(portrait[0].width, 641)
        XCTAssertEqual(portrait[0].height, 960)
    }

    func testNeutralRAWOnlyChangesShadowInterpretation() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let standard = root.appending(path: "tests/Test_image/Nikon Z7ii/_DSC2439.NEF")
        let privateRAW = root.appending(path: "pravite/02-研究与实验/相对测光候选v2-20261109/16/C/2026.11.01.140334.ILCE-7CM2.ARW")
        let url = FileManager.default.fileExists(atPath: standard.path) ? standard : privateRAW
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "RAW fixture unavailable")
        var neutral = DecodeSettings()
        neutral.rawInterpretation = .shadowNeutralV1
        for look in [ImageDecoder.RAWLook.linear, .display] {
            let legacy = try ImageDecoder.rawFilter(url, look: look, settings: DecodeSettings()).filter
            let current = try ImageDecoder.rawFilter(url, look: look, settings: neutral).filter
            XCTAssertEqual(current.shadowBias, 0)
            XCTAssertEqual(current.baselineExposure, legacy.baselineExposure)
            XCTAssertEqual(current.exposure, legacy.exposure)
            XCTAssertEqual(current.neutralTemperature, legacy.neutralTemperature)
            XCTAssertEqual(current.neutralTint, legacy.neutralTint)
            XCTAssertEqual(current.boostAmount, legacy.boostAmount)
            XCTAssertEqual(current.boostShadowAmount, legacy.boostShadowAmount)
            XCTAssertEqual(current.outputImage?.extent, legacy.outputImage?.extent)
        }
    }
}
