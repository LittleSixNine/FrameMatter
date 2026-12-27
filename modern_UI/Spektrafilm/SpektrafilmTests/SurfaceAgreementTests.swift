// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

//  SurfaceAgreementTests.swift — every surface that shows the frame shows
//  the frame the canvas shows.
//
//  The defect class this file exists for is the one the navigator had until
//  2f6e460: it compiled, every suite was green, and after a crop it showed the
//  whole uncropped photograph. Nothing was *wrong* with any unit — the
//  thumbnail was a correct thumbnail and the geometry was correct geometry —
//  the surface simply read its picture from a different source than the
//  canvas does. No component test can see that; only a test that puts a
//  non-identity geometry on the frame and then asks each surface what it
//  shows can.
//
//  So every test here does the same three things: give the frame a crop (and
//  a quarter turn where the surface could get the orientation wrong), read a
//  surface, and compare it with what the canvas holds. A new surface that
//  shows the frame — a panel, a readout, a file, an agent tool — belongs here.
//
//  Known defects are pinned with `XCTExpectFailure(strict: true)`: the suite
//  stays green while the defect stands, and goes red the day it is fixed, so
//  the marker cannot outlive the bug.

import AppKit
import ImageIO
import Metal
import XCTest

@MainActor
final class SurfaceAgreementTests: XCTestCase {

    func testClippingPreviewFlagsOnlyEndpointsAndNeverOriginalOrExport() throws {
        let r = try XCTUnwrap(Renderer())
        let size = CGSize(width: 64, height: 32)
        r.viewport.backingScale = 1
        for value: UInt16 in [0, 12000, 65535] {
            let card = try solid(r, red: value, green: value, blue: value, width: 64, height: 32)
            r.setLive(card)
            r.original = card
            r.viewport.resize(viewport: size, image: size)
            r.viewport.fit()
            func centre() throws -> (Double, Double, Double) {
                let image = try XCTUnwrap(r.renderOffscreen(size: size, backingScale: 1)?.makeCGImage())
                return try rgb(image, x: 32, y: 16)
            }
            r.showClipping = false
            let before = try centre()
            r.showClipping = true
            let marked = try centre()
            if value == 0 { XCTAssertGreaterThan(marked.2, marked.0 + 0.5) }
            else if value == 65535 { XCTAssertGreaterThan(marked.0, marked.2 + 0.5) }
            else { XCTAssertEqual(marked.0, before.0) }
            r.showOriginal = true
            let original = try centre()
            XCTAssertEqual(original.0, before.0)
            XCTAssertEqual(original.2, before.2)
            r.showOriginal = false
            XCTAssertEqual(try XCTUnwrap(r.applyAdjustments(Adjustments(), to: card)).rgba16Bytes(), card.rgba16Bytes())
        }
    }

    // MARK: - the histogram (GPU, no fixture)

    /// The canvas histogram describes the picture the canvas shows: after a
    /// crop to the red half of a red | blue frame, there is no blue in it.
    ///
    func testTheHistogramDescribesTheCroppedPicture() throws {
        let renderer = try XCTUnwrap(Renderer())
        let card = try halves(renderer, width: 64, height: 32)
        var bins: [Float] = []
        renderer.onHistogram = { bins = $0 }
        renderer.setLive(card)
        renderer.viewport.backingScale = 1

        // Uncropped: both halves are counted. This is the control — without
        // it, a histogram that never published would pass the assertion below.
        renderer.viewport.resize(viewport: CGSize(width: 64, height: 32), image: CGSize(width: 64, height: 32))
        _ = try XCTUnwrap(renderer.renderOffscreen(size: CGSize(width: 64, height: 32), backingScale: 1))
        XCTAssertEqual(bins.count, 1024, "the histogram did not publish")
        XCTAssertGreaterThan(bins[512 + 255], 0.5, "the control frame has no blue in its histogram")

        var g = Geometry()
        g.crop = CropRect(x: 0, y: 0, width: 0.5, height: 1)
        renderer.geometry = g
        let out = g.outputSize(for: CGSize(width: 64, height: 32))
        renderer.viewport.resize(viewport: out, image: out)
        bins = []
        _ = try XCTUnwrap(renderer.renderOffscreen(size: out, backingScale: 1))
        XCTAssertEqual(bins.count, 1024, "the histogram did not publish")
        XCTAssertEqual(bins[512 + 255], 0, "the histogram counts blue the crop removed")
        XCTAssertGreaterThan(bins[255], 0.5)
        renderer.editingCrop = true
        renderer.cropInput = card
        renderer.cropProjection.columns.2.x = 0.5
        _ = try XCTUnwrap(renderer.renderOffscreen(size: out, backingScale: 1))
        XCTAssertGreaterThan(bins[512 + 255], 0.5)
        XCTAssertEqual(bins[255], 0, "the draft projection moved the crop off the red half")
    }

    /// The histogram follows the picture on screen: pressing Original (or
    /// holding Space) swaps the canvas to the decode, and the plot has to
    /// describe the decode rather than the print it replaced.
    ///
    /// The regression this pins: `draw` published the histogram only while
    /// `!showOriginal`, so the plot froze on the print's bins for the whole
    /// time the decode was on the canvas.
    func testTheHistogramFollowsTheOriginal() throws {
        let renderer = try XCTUnwrap(Renderer())
        let print = try solid(renderer, red: 0, green: 0, blue: 65535, width: 32, height: 16)
        let decode = try solid(renderer, red: 65535, green: 0, blue: 0, width: 32, height: 16)
        var bins: [Float] = []
        renderer.onHistogram = { bins = $0 }
        renderer.setLive(print)
        renderer.original = decode
        renderer.viewport.backingScale = 1
        renderer.viewport.resize(viewport: CGSize(width: 32, height: 16),
                                 image: CGSize(width: 32, height: 16))

        _ = try XCTUnwrap(renderer.renderOffscreen(size: CGSize(width: 32, height: 16), backingScale: 1))
        XCTAssertEqual(bins.count, 1024, "the print's histogram did not publish")
        guard bins.count == 1024 else { return }
        XCTAssertGreaterThan(bins[512 + 255], 0.5, "the print's histogram has no blue")

        renderer.showOriginal = true
        bins = []
        _ = try XCTUnwrap(renderer.renderOffscreen(size: CGSize(width: 32, height: 16), backingScale: 1))
        XCTAssertEqual(bins.count, 1024, "the original's histogram did not publish")
        guard bins.count == 1024 else { return }
        XCTAssertGreaterThan(bins[255], 0.5, "the histogram does not describe the original")
        XCTAssertEqual(bins[512 + 255], 0, "the histogram still counts the print")
    }

    /// The decision behind the #35 follow-up: `ensureAdjusted` reuses one
    /// texture, so a Layer 2 edit changes its contents without changing its
    /// identity. `gradeChanged` is what forces the new pass; without it the
    /// plot freezes on the first post-dev grade.
    func testALayer2EditNeedsANewHistogramPass() throws {
        let renderer = try XCTUnwrap(Renderer())
        let card = try solid(renderer, red: 24_000, green: 24_000, blue: 24_000,
                             width: 32, height: 16)
        renderer.histogramSource = ObjectIdentifier(card)

        XCTAssertFalse(renderer.histogramNeedsEncoding(card, gradeChanged: false),
                       "an unchanged grade on the same texture must not re-encode")
        XCTAssertTrue(renderer.histogramNeedsEncoding(card, gradeChanged: true),
                      "a Layer 2 edit rewrites the same texture and must re-encode")

        let other = try solid(renderer, red: 0, green: 0, blue: 0, width: 32, height: 16)
        XCTAssertTrue(renderer.histogramNeedsEncoding(other, gradeChanged: false),
                      "a different texture must re-encode")
    }

    /// The same edit, landing while the previous pass is still on the GPU. It
    /// cannot encode then, and nothing brings it back: the draw that skipped
    /// cleared `layer2Dirty`, and the texture is the same object. The draw the
    /// in-flight pass's completion asks for has to encode it anyway, or the
    /// last step of a slider drag leaves the plot one grade behind.
    func testALayer2EditDuringAPassIsEncodedByTheNextDraw() throws {
        let renderer = try XCTUnwrap(Renderer())
        let card = try solid(renderer, red: 24_000, green: 24_000, blue: 24_000,
                             width: 32, height: 16)
        renderer.histogramSource = ObjectIdentifier(card)
        renderer.histogramInFlight = true

        XCTAssertFalse(renderer.beginHistogramPass(for: card, gradeChanged: true),
                       "the premise: a second pass must not start while one is in flight")

        // The in-flight pass completes; its follow-up draw sees no grade change.
        renderer.histogramInFlight = false
        XCTAssertTrue(renderer.beginHistogramPass(for: card, gradeChanged: false),
                      "the edit deferred by the in-flight pass never reached the plot")
        XCTAssertFalse(renderer.beginHistogramPass(for: card, gradeChanged: false),
                       "once encoded, an unchanged grade must not encode again")
    }

    // MARK: - the exported file (camera fixture: it has EXIF to carry)

    /// The written file is the frame the canvas shows: a cropped, quarter-
    /// turned frame exports at the canvas's aspect and orientation, and the
    /// EXIF carried from the source (ef1ae0c) describes the file's pixels,
    /// not the camera's.
    func testACroppedTurnedExportIsTheCanvasFrame() async throws {
        let (session, url) = try await developedSession(try cameraFrame())
        var g = Geometry()
        g.crop = CropRect(x: 0.1, y: 0.2, width: 0.5, height: 0.6)
        g.quarterTurns = 1
        session.geometry = g
        let canvas = session.renderer.logicalSize(forSource: session.sourceImageSize)
        XCTAssertLessThan(canvas.width, canvas.height,
                          "the fixture's landscape crop turned once should be portrait on the canvas")
        XCTAssertNotNil(session.decoded?.sourceEXIF, "the fixture carries no EXIF, so this test proves nothing")

        let dir = FileManager.default.temporaryDirectory.appending(path: "spk-agree-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        var recipe = ExportRecipe()
        recipe.format = .jpeg
        recipe.folder = .fixed(path: dir.path)
        recipe.subfolder = ""
        recipe.outputSize = .longEdge(1024)
        let file = try await export(session, url, recipe)

        let (pixels, exif) = try properties(of: file)
        XCTAssertEqual(pixels.width / pixels.height, canvas.width / canvas.height, accuracy: 0.01,
                       "the file's aspect is not the canvas's")
        XCTAssertEqual(max(pixels.width, pixels.height), 1024, accuracy: 1)
        XCTAssertEqual(exif?.width, pixels.width, "the EXIF width describes the camera, not the file")
        XCTAssertEqual(exif?.height, pixels.height, "the EXIF height describes the camera, not the file")
    }

    func testFullWidth135TurnedExportMatchesTheCanvasWithoutCameraFixtures() async throws {
        let savedBody = UserDefaults.standard.object(forKey: FilmEdgeSettings.bodySeedKey)
        defer { UserDefaults.standard.set(savedBody, forKey: FilmEdgeSettings.bodySeedKey) }
        UserDefaults.standard.set(19, forKey: FilmEdgeSettings.bodySeedKey)
        let dir = FileManager.default.temporaryDirectory.appending(path: "spk-fullwidth-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "halves.png")
        let image = try halvesImage(width: 600, height: 400)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination,image,nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let suite = "fullwidth-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let session = Session(clipboardDefaults:defaults)
        session.open(urls:[url])
        try await waitUntil("synthetic frame decode",timeout:30) { session.decoded != nil }
        var p = FilmParams.default
        p.grainActive = false; p.glareActive = false
        p.filmEdge.active = true; p.filmEdge.format = .f135FullWidth
        p.filmEdge.cameraSeed = 19; p.filmEdge.frameSeed = 5
        session.params = p
        var grade = session.adjustments; grade.vibrance = 45; grade.channelMixer.red.green = 20
        session.adjustments = grade
        var geometry = session.geometry
        geometry.quarterTurns = 1
        geometry.crop = CropRect(x: 0.05, y: 0.1, width: 0.8, height: 0.7)
        session.geometry = geometry
        session.requestPrint()
        try await waitUntil("full-width print",timeout:60) {
            session.serviceSessionIDForExport != nil && session.frameStates[url] == .processed && !session.busy
        }
        let canvas = session.renderer.logicalSize(forSource: try XCTUnwrap(session.renderer.sourceSize))
        XCTAssertLessThan(canvas.width,canvas.height)
        // The live print can arrive again while the user is composing. It is
        // wider than the negative and must never be used as the photo size.
        let render = session.renderer
        let film = try XCTUnwrap(render.live)
        let saved = session.sidecar.geometry
        render.viewport.resize(viewport: CGSize(width: 908, height: 764))
        session.showInspector(.crop)
        session.geometry = saved.straightened(to: 26.6, in: session.sourceImageSize)
        session.geometry.flipH.toggle()
        render.setLive(film, logical: canvas)
        let source = CGSize(width: 600, height: 400)
        XCTAssertEqual(render.sourceSize, source)
        XCTAssertEqual(render.viewport.image, CGSize(width: 400, height: 600))
        let fit = render.viewport
        let anchor = CGPoint(x: 420, y: 343)
        render.toggleCropDetail(at: anchor)
        XCTAssertGreaterThan(render.viewport.scale, fit.scale)
        let after = render.viewport.imagePoint(atView: anchor)
        XCTAssertEqual(after.x, fit.imagePoint(atView: anchor).x, accuracy: 0.001)
        XCTAssertEqual(after.y, fit.imagePoint(atView: anchor).y, accuracy: 0.001)
        render.toggleCropDetail(at: anchor)
        XCTAssertEqual(render.viewport.scale, fit.scale)
        XCTAssertTrue(session.thumbnailGeometry(for: url).isIdentity)
        XCTAssertEqual(session.sidecar.geometry, saved)
        try await waitUntil("mask of the printed gate",timeout:3) { session.cropVisit?.gate != nil }
        session.previewCrop(true, edge: true)
        XCTAssertNotNil(render.cropGate)
        func cropOnScreen() -> CGRect {
            let r = session.geometry.editCropRect(pivot: render.cropPivot, in: source)
            let size = render.viewport.image
            let scale = render.viewport.scale
            return CGRect(origin: render.viewport.viewPoint(atImage: CGPoint(x: r.minX * size.width, y: r.minY * size.height)),
                          size: CGSize(width: r.width * size.width * scale, height: r.height * size.height * scale))
        }
        let fixed = cropOnScreen()
        session.scaleCrop(by: 1.25)
        let centre = session.geometry.centre
        session.nudgeCrop(dx: 1, dy: -10)
        XCTAssertNotEqual(session.geometry.centre, centre)
        let nudged = cropOnScreen()
        XCTAssertEqual(nudged.minX, fixed.minX, accuracy: 0.01)
        XCTAssertEqual(nudged.minY, fixed.minY, accuracy: 0.01)
        XCTAssertEqual(nudged.width, fixed.width, accuracy: 0.01)
        XCTAssertEqual(nudged.height, fixed.height, accuracy: 0.01)
        XCTAssertNotNil(render.renderOffscreen(size: render.viewport.viewport, backingScale: 1))
        session.cancelCrop()
        XCTAssertEqual(session.geometry, saved)
        XCTAssertNil(render.cropGate)
        XCTAssertEqual(render.logicalSize(forSource: try XCTUnwrap(render.sourceSize)), canvas)
        var recipe = ExportRecipe()
        recipe.format = .jpeg; recipe.folder = .fixed(path:dir.path)
        recipe.subfolder = ""; recipe.outputSize = .longEdge(512)
        let file = try await export(session,url,recipe)
        let (pixels,_) = try properties(of:file)
        XCTAssertEqual(pixels.width / pixels.height,canvas.width / canvas.height,accuracy:0.01)
        XCTAssertEqual(max(pixels.width,pixels.height),512,accuracy:1)
    }

    func testAnotherFrameWithPerforationLightSurvivesReopenAndTIFFExport() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "spk-roll-offset-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "strip.png")
        addTeardownBlock {
            Sidecar.remove(for: url)
            try? FileManager.default.removeItem(at: dir)
        }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try halvesImage(width: 900, height: 600), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        var sidecar = Sidecar()
        sidecar.params.grainActive = false
        sidecar.params.glareActive = false
        sidecar.params.autoExposure = false
        sidecar.params.filmEdge.active = true
        sidecar.params.filmEdge.seeded = true
        sidecar.params.filmEdge.cameraSeed = 19
        sidecar.params.filmEdge.frameNumber = 6
        sidecar.params.lightLeaks.active = true
        sidecar.params.lightLeaks.rimStrength = 0.9
        sidecar.params.lightLeaks.rimCoverage = 1
        try sidecar.save(for: url)

        let (session, _) = try await developedSession(url)
        let previousPrint = try XCTUnwrap(session.renderer.live)
        var p = session.params
        p.filmEdge.randomizeFrame()
        session.params = p
        try await waitUntil("the new roll alignment to develop", timeout: 60) {
            session.renderer.live != nil && session.renderer.live !== previousPrint
                && !session.busy && !session.scheduler.pending
        }
        session.flushSave()
        XCTAssertNotEqual(p.filmEdge.rollOffset, 0)
        XCTAssertEqual(Sidecar.load(for: url)?.params.filmEdge.rollOffset, p.filmEdge.rollOffset)
        XCTAssertEqual(session.params.lightLeaks, sidecar.params.lightLeaks)

        var recipe = ExportRecipe()
        recipe.format = .tiff
        recipe.colorSpace = .sRGB
        recipe.folder = .fixed(path: dir.appending(path: "out").path)
        recipe.subfolder = ""
        recipe.outputSize = .longEdge(720)
        let proof = await session.softProof(recipe: recipe)
        let expected = try pixels(XCTUnwrap(proof).image)
        await session.client.stop()

        let reopened = Session()
        reopened.open(urls: [url])
        let reopenedID = await reopened.ensureDeveloped()
        XCTAssertNotNil(reopenedID, reopened.status)
        XCTAssertEqual(reopened.params.filmEdge.rollOffset, p.filmEdge.rollOffset)
        let reopenedProof = await reopened.softProof(recipe: recipe)
        XCTAssertEqual(try pixels(XCTUnwrap(reopenedProof).image), expected)
        let file = try await export(reopened, url, recipe)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        let exported = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(try pixels(exported), expected)
        await reopened.client.stop()
    }

    func testSharedSceneCurveOnPairSurvivesSelectionAndMatchesProofExport() async throws {
        let dir=FileManager.default.temporaryDirectory.appending(path:"spk-pair-tools-\(UUID())")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        addTeardownBlock { try? FileManager.default.removeItem(at:dir) }
        let files=[dir.appending(path:"a.png"),dir.appending(path:"b.png")]
        var look=Sidecar();look.params.grainActive=false;look.params.glareActive=false
        for file in files {
            let dst=try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL,"public.png" as CFString,1,nil))
            CGImageDestinationAddImage(dst,try halvesImage(width:360,height:240),nil);XCTAssertTrue(CGImageDestinationFinalize(dst));try look.save(for:file)
        }
        let session=Session();session.open(urls:files)
        session.makePair(first:files[0],second:files[1],look:look,turned:false)
        let url=try XCTUnwrap(session.selection)
        addTeardownBlock { Sidecar.remove(for:url);files.forEach {Sidecar.remove(for:$0)} }
        XCTAssertTrue(session.params.sceneCurve.isIdentity)
        _ = await session.ensureDeveloped()
        try await waitUntil("pair baseline",timeout:60) { session.serviceSessionIDForExport != nil && !session.busy && !session.scheduler.pending }
        var recipe=ExportRecipe();recipe.format = .tiff;recipe.colorSpace = .sRGB
        recipe.folder = .fixed(path:dir.appending(path:"out").path);recipe.subfolder="";recipe.outputSize = .longEdge(512)
        let neutralProof = await session.softProof(recipe:recipe)
        let neutralBytes=try pixels(XCTUnwrap(neutralProof).image)
        try session.applyAgentEdit(["params":["sceneCurve":["luma":["points":[[0,0],[0.5,0.55],[1,1]]]]],"adjustments":["vibrance":40,"channelMixer":["red":["green":20]]]])
        let curve=session.params.sceneCurve
        session.pairLayer = .left;XCTAssertEqual(session.params.sceneCurve,curve)
        session.pairLayer = .right;XCTAssertEqual(session.params.sceneCurve,curve)
        session.pairLayer = .film
        // The shared curve is submitted after selection metadata has settled.
        var p=session.params;p.sceneCurve.luma.points[1].y=0.56;session.params=p
        try await waitUntil("pair curve",timeout:60) { session.scheduler.sent == session.params && !session.busy && !session.scheduler.pending }
        let changedProof=await session.softProof(recipe:recipe)
        let proof=try XCTUnwrap(changedProof)
        XCTAssertNotEqual(try pixels(proof.image),neutralBytes)
        let file=try await export(session,url,recipe)
        let source=try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL,nil)),image=try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
        XCTAssertEqual(try pixels(image),try pixels(proof.image),"pair proof/export must use the same shared scene curve and colour tools")
        await session.client.stop()
    }

    // MARK: - the agent's preview (RFC-026, camera fixture)

    /// What an agent is shown is what the person would be shown: the
    /// `preview` tool's picture of a cropped frame has the crop's aspect.
    func testTheAgentPreviewIsTheCroppedFrame() async throws {
        let url = try cameraFrame()
        let ws = AgentWorkspace()
        try await ws.open(url.path)
        let s = ws.session
        try s.applyAgentEdit(["geometry": ["crop": ["x": 0.25, "y": 0, "width": 0.5, "height": 1]]])
        let canvas = s.renderer.logicalSize(forSource: s.sourceImageSize)
        let preview = try await ws.preview(longEdge: 512)
        addTeardownBlock { try? FileManager.default.removeItem(at: preview) }
        let (pixels, _) = try properties(of: preview)
        XCTAssertEqual(max(pixels.width, pixels.height), 512, accuracy: 1)
        XCTAssertEqual(pixels.width / pixels.height, canvas.width / canvas.height, accuracy: 0.01,
                       "the agent is shown a different picture from the canvas")
    }

    // MARK: - the filmstrip and export cells (Capture One's mask)

    /// A thumbnail shows the whole photograph with the outside of the crop
    /// masked dark: on a red | blue frame cropped to the red half, the red is
    /// untouched and the blue is still there, but nearly black.
    func testAThumbnailMasksWhatTheCropRemoves() throws {
        let image = try halvesImage(width: 200, height: 100)
        XCTAssertTrue(CropMask.masked(image, by: .default) === image, "an identity geometry should not redraw")

        var g = Geometry()
        g.crop = CropRect(x: 0, y: 0, width: 0.5, height: 1)
        let m = CropMask.masked(image, by: g)
        XCTAssertEqual(m.width, 200, "the thumbnail is the whole picture, not the crop")
        let inside = try rgb(m, x: 50, y: 50), outside = try rgb(m, x: 150, y: 50)
        XCTAssertEqual(inside.r, 1, accuracy: 0.02, "the crop is masked")
        XCTAssertEqual(outside.b, 1 - CropMask.opacity, accuracy: 0.03,
                       "the outside of the crop is not under the mask")
    }

    /// The thumbnail is turned and flipped the way the canvas is.
    func testAThumbnailIsTurnedAsTheCanvasIs() throws {
        let image = try halvesImage(width: 200, height: 100)
        var g = Geometry()
        g.quarterTurns = 1
        let m = CropMask.masked(image, by: g)
        XCTAssertEqual(m.width, 100); XCTAssertEqual(m.height, 200)
        // Turned clockwise, the red left half is now the top.
        XCTAssertEqual(try rgb(m, x: 50, y: 20).r, 1, accuracy: 0.02)
        XCTAssertEqual(try rgb(m, x: 50, y: 180).b, 1, accuracy: 0.02)
    }

    /// Each cell is drawn with *its own* frame's geometry: the open frame's
    /// live one, and every other frame's saved one — which survives moving
    /// to another frame, and is what a fresh session reads back.
    func testEachThumbnailUsesItsOwnFramesGeometry() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "spk-thumb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        for i in 0..<2 { try Data().write(to: dir.appending(path: "frame-\(i).png")) }
        let session = Session()
        session.open(urls: [dir])
        let urls = session.frames.map(\.id)
        XCTAssertEqual(urls.count, 2)

        session.click(urls[0])
        var g = Geometry()
        g.crop = CropRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        session.geometry = g
        XCTAssertEqual(session.thumbnailGeometry(for: urls[0]), g, "the open frame's cell does not follow the crop")
        XCTAssertEqual(session.thumbnailGeometry(for: urls[1]), .default)

        session.click(urls[1])
        XCTAssertEqual(session.thumbnailGeometry(for: urls[0]), g, "leaving a frame lost its crop from the strip")
        XCTAssertEqual(session.thumbnailGeometry(for: urls[1]), .default)

        let reopened = Session()
        reopened.open(urls: [dir])
        XCTAssertEqual(reopened.thumbnailGeometry(for: urls[0]), g, "a new session does not read the saved crop")
    }

    func testFourPaperBordersMatchCanvasAndExport() async throws {
        let (session, url) = try await developedSession(try copied("tests/Test_image/_smoke_1mp.tif"))
        session.noFilm = true
        var crop = Geometry()
        crop.crop = CropRect(x: 0.1, y: 0.1, width: 0.7, height: 0.65)
        crop.quarterTurns = 1
        session.geometry = crop
        let renderer = session.renderer
        var recipe = ExportRecipe()
        recipe.colorSpace = .builtIn(CGColorSpace.rommrgb as String)
        recipe.format = .tiff
        recipe.outputSize = .longEdge(320)
        recipe.folder = .fixed(path: url.deletingLastPathComponent().path)
        renderer.viewport.backingScale = 1
        for style in PaperBorder.allCases {
            session.paperBorder = style
            recipe.subfolder = style.rawValue
            let file = try await export(session, url, recipe)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
            let written = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let page = CGSize(width: written.width, height: written.height)
            XCTAssertEqual(max(page.width, page.height), 320)
            let native = try XCTUnwrap(renderer.logicalImageSize)
            XCTAssertEqual(page.width / page.height, native.width / native.height, accuracy: 0.005)
            // Compare at the file's exact pixel grid. Fitting an independently rounded native
            // aspect into a 320-pixel rectangle can shift fine paper grain by half a texel.
            renderer.viewport.resize(viewport: page, image: page)
            renderer.viewport.fit()
            let screen = try XCTUnwrap(renderer.renderOffscreen(size: page, backingScale: 1)?.makeCGImage())
            for (x, y) in [(0.5, 0.45), (0.35, 0.65), (0.5, 0.86), (0.75, 0.86), (0.01, 0.03)] {
                let col = Int(x * page.width), row = Int(y * page.height)
                let a = try rgb(screen, x: col, y: row), b = try rgb(written, x: col, y: row)
                XCTAssertEqual(a.r, b.r, accuracy: 0.025, style.title)
                XCTAssertEqual(a.g, b.g, accuracy: 0.025, style.title)
                XCTAssertEqual(a.b, b.b, accuracy: 0.025, style.title)
            }
            let paper = try rgb(written, x: written.width / 2, y: Int(page.height * 0.86))
            XCTAssertGreaterThan(min(paper.r, paper.g, paper.b), 0.75, style.title)
            let corner = try rgb(written, x: 2, y: 2)
            if style == .sg120 { XCTAssertLessThan(corner.r, 0.2) } else { XCTAssertGreaterThan(corner.r, 0.8) }
            let saved = try JSONDecoder().decode(Sidecar.self, from: JSONEncoder().encode(session.sidecar))
            XCTAssertEqual(saved.paperBorder, style)
        }
        session.paperBorder = nil
        XCTAssertEqual(renderer.logicalImageSize, crop.outputSize(for: try XCTUnwrap(renderer.sourceSize)))
        XCTAssertNil(try JSONDecoder().decode(Sidecar.self, from: Data("{}".utf8)).paperBorder)

        // Reopen a developed print, including the normal film pipeline and output soft proof.
        session.noFilm = false
        var params = session.params
        params.grainActive = false
        params.glareActive = false
        session.params = params
        session.paperBorder = .sg120
        session.flushSave()
        await session.client.stop()
        let reopened = Session()
        reopened.open(urls: [url])
        let reopenedID = await reopened.ensureDeveloped()
        XCTAssertNotNil(reopenedID, reopened.status)
        XCTAssertEqual(reopened.paperBorder, .sg120)
        XCTAssertEqual(reopened.renderer.displayedPaper, .sg120)
        let result = await reopened.softProof(recipe: recipe)
        let proof = try XCTUnwrap(result)
        recipe.subfolder = "reopened"
        let file = try await export(reopened, url, recipe)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        let written = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(written.width, written.height)
        XCTAssertEqual(try pixels(written), try pixels(proof.image))
        XCTAssertLessThan(try rgb(proof.image, x: 2, y: 2).r, 0.2)
        await reopened.client.stop()
    }

    // MARK: - fixtures and helpers

    private func pixels(_ image: CGImage) throws -> Data {
        let space = try XCTUnwrap(image.colorSpace)
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                                              bitsPerComponent: 16, bytesPerRow: image.width * 8, space: space,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                                                | CGBitmapInfo.byteOrder16Little.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let values = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt16.self)
        for i in stride(from: 3, to: image.width * image.height * 4, by: 4) { values[i] = 0 }
        return Data(bytes: values, count: image.width * image.height * 8)
    }

    /// A frame whose left half is pure red and right half pure blue.
    private func halves(_ renderer: Renderer, width w: Int, height h: Int) throws -> MTLTexture {
        let tex = try XCTUnwrap(renderer.store.makeWritable(width: w, height: h))
        let M: UInt16 = 65535
        var px: [UInt16] = []
        px.reserveCapacity(w * h * 4)
        for _ in 0..<h {
            for x in 0..<w { px += x < w / 2 ? [M, 0, 0, M] : [0, 0, M, M] }
        }
        px.withUnsafeBytes {
            tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                        withBytes: $0.baseAddress!, bytesPerRow: w * 8)
        }
        return tex
    }

    /// A frame of one encoded colour, 16-bit, as the working-space textures are.
    private func solid(_ renderer: Renderer, red: UInt16, green: UInt16, blue: UInt16,
                       width w: Int, height h: Int) throws -> MTLTexture {
        let tex = try XCTUnwrap(renderer.store.makeWritable(width: w, height: h))
        var px = [UInt16](repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: px.count, by: 4) {
            px[i] = red; px[i + 1] = green; px[i + 2] = blue; px[i + 3] = 65535
        }
        px.withUnsafeBytes {
            tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                        withBytes: $0.baseAddress!, bytesPerRow: w * 8)
        }
        return tex
    }

    private func halvesImage(width w: Int, height h: Int) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h))
        ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: w / 2, y: 0, width: w / 2, height: h))
        return try XCTUnwrap(ctx.makeImage())
    }

    /// One pixel, top-left origin, 0…1.
    private func rgb(_ image: CGImage, x: Int, y: Int) throws -> (r: Double, g: Double, b: Double) {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let i = (y * w + x) * 4
        return (Double(px[i]) / 255, Double(px[i + 1]) / 255, Double(px[i + 2]) / 255)
    }

    private func checkout() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // …/SpektrafilmTests
            .deletingLastPathComponent()   // …/Spektrafilm
            .deletingLastPathComponent()   // …/modern_UI
            .deletingLastPathComponent()   // the checkout
    }

    /// A copy, never the fixture itself: a develop writes a sidecar beside
    /// the frame it opens.
    private func copied(_ relative: String) throws -> URL {
        let source = checkout().appending(path: relative)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: source.path),
                          "\(relative) is not in this checkout")
        let dir = FileManager.default.temporaryDirectory.appending(path: "spk-agree-frame-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: url)
        return url
    }

    private func cameraFrame() throws -> URL { try copied("tests/Test_image/A7m3/DSC03710.ARW") }

    private func developedSession(_ url: URL) async throws -> (Session, URL) {
        let session = Session()
        session.open(urls: [url])
        try await waitUntil("the frame to decode", timeout: 90) { session.decoded != nil }
        session.requestPrint()
        try await waitUntil("the print to land", timeout: 120) {
            session.serviceSessionIDForExport != nil && session.frameStates[url] == .processed
                && !session.busy
        }
        return (session, url)
    }

    private func export(_ session: Session, _ url: URL, _ recipe: ExportRecipe) async throws -> URL {
        let sid = try XCTUnwrap(session.serviceSessionIDForExport)
        let context = NamingRule.Context(
            originalName: url.deletingPathExtension().lastPathComponent,
            filmStock: session.params.filmStock, printStock: session.params.printStock,
            pixelSize: session.decoded?.pixelSize ?? .zero, counter: 1, date: Date())
        let outcome = try await Exporter.export(session: session, recipe: recipe,
                                                context: context, sessionID: sid)
        guard case .wrote(let urls, _, _) = outcome else {
            XCTFail("the export was skipped: \(outcome)")
            throw XCTSkip("no file")
        }
        return try XCTUnwrap(urls.first)
    }

    /// The file's own pixel size, and the EXIF pixel dimensions it carries.
    private func properties(of file: URL) throws
        -> (pixels: CGSize, exif: (width: CGFloat, height: CGFloat)?) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        let p = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let w = try XCTUnwrap(p[kCGImagePropertyPixelWidth] as? CGFloat)
        let h = try XCTUnwrap(p[kCGImagePropertyPixelHeight] as? CGFloat)
        let e = p[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let exif = (e?[kCGImagePropertyExifPixelXDimension] as? CGFloat).flatMap { ew in
            (e?[kCGImagePropertyExifPixelYDimension] as? CGFloat).map { (ew, $0) }
        }
        return (CGSize(width: w, height: h), exif)
    }

    private func waitUntil(_ what: String, timeout: Double = 30,
                           _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out waiting for \(what)")
    }
}
