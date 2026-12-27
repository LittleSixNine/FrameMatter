// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
import CoreImage
import ImageIO
import XCTest

@MainActor
final class PerspectiveTests: XCTestCase {
    func testLegacyProjectionAndConstrainedShiftOnBothOrientations() throws {
        let old = try JSONDecoder().decode(RawPerspective.self, from: Data(#"{"vertical":12,"horizontal":-10}"#.utf8))
        XCTAssertEqual(old, RawPerspective(vertical: 12, horizontal: -10))
        for size in [CGSize(width: 6000, height: 4000), CGSize(width: 4000, height: 6000)] {
            for direction in [-1.0, 1.0] {
                for scale in [50.0, 100, 150] {
                    let p = RawPerspective(vertical: 30, horizontal: -30, aspect: 100 * direction,
                                           scale: scale, offsetX: -50 * direction, offsetY: 48 * direction)
                    let map = p.map(in: size)
                    let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -0.0001, dy: -0.0001)
                    for x in [0.0, size.width] {
                        for y in [0.0, size.height] {
                            let source = map.source(CGPoint(x: x, y: y))
                            XCTAssertTrue(bounds.contains(source))
                            XCTAssertEqual(map.corrected(source).x, x, accuracy: 1e-7)
                            XCTAssertEqual(map.corrected(source).y, y, accuracy: 1e-7)
                        }
                    }
                }
            }
        }
        let size = CGSize(width: 600, height: 400)
        let m = RawPerspective(aspect: 100, scale: 75, offsetX: 25, offsetY: -10, constrain: false).map(in: size)
        let c = m.corrected(CGPoint(x: 300, y: 200))
        XCTAssertEqual(c.x, 450, accuracy: 1e-7)
        XCTAssertEqual(c.y, 160, accuracy: 1e-7)
        let diagonal = m.corrected(CGPoint(x: 310, y: 210))
        XCTAssertEqual((diagonal.x - c.x) / (diagonal.y - c.y), 2, accuracy: 1e-7)
        XCTAssertLessThan(m.source(.zero).x, 0)
    }

    func testOrientedFlatImagesApplyTheProjectionOnceToBothDecodes() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "flat-perspective-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let w = 160, h = 96
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                                             space: color, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        bitmap.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: w, height: h))
        bitmap.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: w, height: h / 2))
        let card = try XCTUnwrap(bitmap.makeImage())
        let context = CIContext(options: [.workingColorSpace: color])
        func pixels(_ image: CIImage) -> [UInt8] {
            let stride = Int(image.extent.width) * 4
            var rgb = [UInt8](repeating: 0, count: stride * Int(image.extent.height))
            context.render(image, toBitmap: &rgb, rowBytes: stride, bounds: image.extent, format: .RGBA8, colorSpace: color)
            return rgb
        }
        for type in ["jpeg", "tiff", "heic", "png"] {
            let url = folder.appending(path: "chart." + type)
            let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, ("public." + type) as CFString, 1, nil))
            CGImageDestinationAddImage(writer, card, [kCGImagePropertyOrientation: 6] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(writer), type)
            let plain = try ImageDecoder.decode(url, settings: DecodeSettings())
            var d = DecodeSettings()
            d.perspective = RawPerspective(vertical: 15, horizontal: -8, aspect: -25, scale: 110, offsetX: 15, offsetY: -10)
            let corrected = try ImageDecoder.decode(url, settings: d)
            XCTAssertFalse(corrected.isRAW)
            XCTAssertEqual(corrected.pixelSize, plain.pixelSize)
            if type == "jpeg" { XCTAssertEqual(plain.pixelSize, CGSize(width: h, height: w)) }
            let expected = pixels(try d.perspective.applying(to: plain.display))
            XCTAssertNotEqual(expected, pixels(plain.display), type)
            XCTAssertEqual(pixels(corrected.linear), expected, type)
            XCTAssertEqual(pixels(corrected.display), expected, type)
        }
    }

    func testConstrainFillsFrameAndUnconstrainedZoomOutLeavesOpaqueBlack() throws {
        let w = 160, h = 100
        let card = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = CIContext(options: [.workingColorSpace: color])
        func pixels(_ correction: RawPerspective) throws -> [UInt8] {
            let image = try correction.applying(to: card)
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            context.render(image, toBitmap: &bytes, rowBytes: w * 4, bounds: card.extent, format: .RGBA8, colorSpace: color)
            return bytes
        }
        let full = try pixels(RawPerspective(vertical: 30, horizontal: -30, aspect: 100, offsetX: 50, offsetY: 50))
        XCTAssertGreaterThanOrEqual(full.min() ?? 0, 254)
        let reduced = try pixels(RawPerspective(scale: 50, constrain: false))
        XCTAssertEqual(Array(reduced.prefix(4)), [0, 0, 0, 255])
        XCTAssertGreaterThanOrEqual(reduced[((h / 2) * w + w / 2) * 4], 254)
    }

    func testFlatPresetAndCopyPreserveRAWSettingsAndValidateAllAxes() throws {
        var s = Sidecar()
        s.decode.perspective = RawPerspective(vertical: -12, horizontal: 20, aspect: 33, scale: 90,
                                              offsetX: -12, offsetY: 10, constrain: false)
        s.decode.rawInterpretation = .shadowNeutralV1
        let clip = SettingsClip(groups: [.perspective, .rawInterpretation], settings: s, sourceName: "input")
        let output = clip.applied(to: Sidecar(), rawAllowed: false)
        XCTAssertEqual(output.decode.perspective, s.decode.perspective)
        XCTAssertEqual(output.decode.rawInterpretation, .legacy)
        let preset = DevelopPreset(name: "copy", source: s, items: [.perspective, .rawInput])
        XCTAssertEqual(preset.applied(to: Sidecar(), rawAllowed: false), output)
        let after = try AgentDocument(Sidecar()).merged(with: ["decode": ["perspective": [
            "vertical": -12, "horizontal": 20, "aspect": 33, "scale": 90, "offsetX": -12, "offsetY": 10, "constrain": false
        ]]])
        XCTAssertEqual(after.decode.perspective, s.decode.perspective)
        XCTAssertThrowsError(try AgentDocument.validate(["decode": ["perspective": ["offsetY": 51]]]))
        XCTAssertThrowsError(try AgentDocument.validate(["decode": ["perspective": ["scale": 49]]]))
    }

    func testIdentityCornersAndInverseAcrossBothAxes() {
        let size=CGSize(width:6000,height:4000)
        XCTAssertTrue(RawPerspective().map(in:size).isIdentity)
        for v in [-30.0,-10,0,10,30] { for h in [-30.0,-10,0,10,30] {
            let map=RawPerspective(vertical:v,horizontal:h).map(in:size)
            for point in [CGPoint(x:0,y:0),CGPoint(x:6000,y:0),CGPoint(x:6000,y:4000),CGPoint(x:0,y:4000),CGPoint(x:3000,y:2000)] {
                let source=map.source(point), back=map.corrected(source)
                XCTAssertGreaterThanOrEqual(source.x,-0.0001);XCTAssertLessThanOrEqual(source.x,6000.0001)
                XCTAssertGreaterThanOrEqual(source.y,-0.0001);XCTAssertLessThanOrEqual(source.y,4000.0001)
                XCTAssertEqual(back.x,point.x,accuracy:1e-7);XCTAssertEqual(back.y,point.y,accuracy:1e-7)
            }
            XCTAssertEqual(map.corrected(CGPoint(x:3000,y:2000)).x,3000,accuracy:1e-7)
            XCTAssertEqual(map.corrected(CGPoint(x:3000,y:2000)).y,2000,accuracy:1e-7)
        } }
    }

    func testCoreImageProjectionMatchesTheCoordinateMapAndKeepsTheFrame() throws {
        let w=96,h=64
        let pixels:[Float]=(0..<h).flatMap { y in (0..<w).flatMap { x in [Float(x)/Float(w),Float(y)/Float(h),Float(0.4),Float(1)] } }
        let image=CIImage(bitmapData:pixels.withUnsafeBytes { Data($0) },bytesPerRow:w*16,size:CGSize(width:w,height:h),format:.RGBAf,colorSpace:ImageDecoder.linearProPhoto)
        XCTAssertTrue(try RawPerspective().applying(to:image) === image)
        let perspective=RawPerspective(vertical:18,horizontal:-12)
        let corrected=try perspective.applying(to:image)
        XCTAssertEqual(corrected.extent,image.extent)
        let context=CIContext(options:[.workingColorSpace:ImageDecoder.linearProPhoto])
        var output=[Float](repeating:0,count:w*h*4)
        context.render(corrected,toBitmap:&output,rowBytes:w*16,bounds:image.extent,format:.RGBAf,colorSpace:ImageDecoder.linearProPhoto)
        let map=perspective.map(in:image.extent.size)
        for (x,y) in [(4,4),(w-5,4),(w-5,h-5),(4,h-5),(w/2,h/2)] {
            // Bitmap rows and the coordinate target both use a top-left origin.
            let source=map.source(CGPoint(x:Double(x)+0.5,y:Double(y)+0.5))
            XCTAssertEqual(Double(output[(y*w+x)*4]),(source.x-0.5)/Double(w),accuracy:0.025)
            XCTAssertEqual(Double(output[(y*w+x)*4+1]),(source.y-0.5)/Double(h),accuracy:0.025)
            XCTAssertEqual(output[(y*w+x)*4+3],1,accuracy:0.001)
        }
    }

    func testOldDecodeRoundtripAndCacheInvalidation() throws {
        var settings=DecodeSettings()
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(settings)) as? [String:Any])
        json.removeValue(forKey:"perspective")
        XCTAssertEqual(try JSONDecoder().decode(DecodeSettings.self,from:JSONSerialization.data(withJSONObject:json)),settings)
        let url=URL(fileURLWithPath:"/tmp/perspective.ARW")
        let oldDecode=Session.displayCacheKey(url:url,settings:settings,previewLongEdge:2560,engineVersion:"test")
        let oldPrint=Session.printCacheKey(url:url,params:FilmParams(),settings:settings,tier:.full,previewLongEdge:2560,engineVersion:"test")
        settings.perspective = RawPerspective(constrain: false)
        XCTAssertEqual(Session.displayCacheKey(url: url, settings: settings, previewLongEdge: 2560, engineVersion: "test"), oldDecode)
        settings.perspective = RawPerspective(scale: 75)
        XCTAssertEqual(Session.printCacheKey(url: url, params: FilmParams(), settings: settings, tier: .full,
                                             previewLongEdge: 2560, engineVersion: "test"), oldPrint)
        settings.perspective=RawPerspective(vertical:12,horizontal:-7)
        XCTAssertEqual(try JSONDecoder().decode(DecodeSettings.self,from:JSONEncoder().encode(settings)),settings)
        XCTAssertNotEqual(oldDecode,Session.displayCacheKey(url:url,settings:settings,previewLongEdge:2560,engineVersion:"test"))
        XCTAssertNotEqual(oldPrint,Session.printCacheKey(url:url,params:FilmParams(),settings:settings,tier:.full,previewLongEdge:2560,engineVersion:"test"))
        XCTAssertNotEqual(DecodeKey(url:url,settings:DecodeSettings()),DecodeKey(url:url,settings:settings))
    }

    func testOptionalCopyAndSchemaValidation() throws {
        var source=Sidecar();source.decode.perspective=RawPerspective(vertical:10,horizontal:-5)
        let target=Sidecar(), clip=SettingsClip(groups:[.perspective],settings:source,sourceName:"source")
        XCTAssertEqual(clip.applied(to:target).decode.perspective,source.decode.perspective)
        XCTAssertEqual(clip.applied(to:target,perspectiveAllowed:false),target)
        XCTAssertEqual(SettingsClip(groups:[.whiteBalance],settings:source,sourceName:"source").applied(to:target),target)
        XCTAssertThrowsError(try AgentDocument.validate(["decode":["perspective":["vertical":31]]]))
        let before=AgentDocument(target)
        let after=try before.merged(with:["decode":["perspective":["vertical":10]]])
        XCTAssertEqual(after.decode.perspective.vertical,10);XCTAssertEqual(after.geometry,before.geometry)
        let session=Session()
        XCTAssertThrowsError(try session.applyAgentEdit(["adjustments":["exposure":1],"decode":["perspective":["vertical":5]]]))
        XCTAssertEqual(session.adjustments.exposure,0)
        let name = "perspective-defaults-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let cleanSession = Session(clipboardDefaults: defaults)
        XCTAssertFalse(cleanSession.clipboardGroups.contains(.perspective))
    }
    func testPairIgnoresPerspectiveWithoutErasingTheSingleFrameSetting() {
        var hole=HalfFramePair.Hole(url:URL(fileURLWithPath:"/tmp/source.ARW"))
        hole.decode.perspective=RawPerspective(vertical:15,horizontal:-10)
        XCTAssertTrue(PairComposer.decodeSettings(for:hole).perspective.isNeutral)
        XCTAssertEqual(hole.decode.perspective.vertical,15)
        let before=PairComposer.renderKey(hole,size:CGSize(width:6000,height:4000),hole:CGSize(width:1800,height:2400),aspect:0.75)
        hole.decode.perspective=RawPerspective()
        XCTAssertEqual(before,PairComposer.renderKey(hole,size:CGSize(width:6000,height:4000),hole:CGSize(width:1800,height:2400),aspect:0.75))
    }

    private struct LegacyDecode: Encodable {
        var whiteBalance = DecodeSettings.WhiteBalance.asShot
        var temperature: Double = 5500
        var tint: Double = 0
        var lensCorrection = false
    }

    func testNeutralPerspectiveKeepsTheHistoricalDisplayAndPrintKeys() {
        let url=URL(fileURLWithPath:"/tmp/legacy-neutral.ARW"),settings=DecodeSettings()
        let legacy=LegacyDecode()
        let display=Session.displayCacheKey(url:url,settings:settings,previewLongEdge:2560,engineVersion:"test")
        XCTAssertEqual(display.configuration,CacheKey.encodedConfiguration(legacy))
        var effective=legacy;effective.temperature=0;effective.tint=0
        for tier in [CacheTier.live,.full] {
            let print=Session.printCacheKey(url:url,params:.default,settings:settings,tier:tier,previewLongEdge:2560,engineVersion:"test")
            XCTAssertEqual(print.configuration,"single-print-3;rgba16Unorm;"+CacheKey.encodedConfiguration(effective)+";"+Session.printStamp(.default))
        }
        var corrected=settings;corrected.perspective.vertical=10
        let key=Session.displayCacheKey(url:url,settings:corrected,previewLongEdge:2560,engineVersion:"test")
        XCTAssertTrue(key.configuration.contains("\"horizontal\":0"));XCTAssertTrue(key.configuration.contains("\"vertical\":10"))
    }

    func testNeutralPerspectiveReadsHistoricalDisplayAndOrdinaryPrintCacheValues() async throws {
        let root=FileManager.default.temporaryDirectory.appending(path:"legacy-perspective-cache-\(UUID())")
        defer {try? FileManager.default.removeItem(at:root)}
        let store=try DiskCacheStore(root:root),url=root.appending(path:"source.ARW")
        let source=CacheKey.sourceIdentity(for:url),legacy=LegacyDecode(),data=Data(repeating:123,count:8)
        var normalized=legacy;normalized.temperature=0;normalized.tint=0
        let oldDisplay=CacheKey(kind:.decode,sourceIdentity:source,configuration:CacheKey.encodedConfiguration(legacy),previewLongEdge:2560,engineVersion:"test")
        let oldPrint=CacheKey(kind:.printLive,sourceIdentity:source,configuration:"single-print-3;rgba16Unorm;"+CacheKey.encodedConfiguration(normalized)+";"+Session.printStamp(.default),tier:.live,previewLongEdge:2560,engineVersion:"test")
        let newDisplay=Session.displayCacheKey(url:url,settings:DecodeSettings(),previewLongEdge:2560,engineVersion:"test")
        let newPrint=Session.printCacheKey(url:url,params:.default,tier:.live,previewLongEdge:2560,engineVersion:"test")
        for (old,new) in [(oldDisplay,newDisplay),(oldPrint,newPrint)] {
            try await store.store(key:old,data:data,width:1,height:1,format:"rgba16Unorm",costMs:1)
            let restored=try await store.load(new)
            XCTAssertEqual(restored?.data,data)
        }
    }

}
