import AppKit
import XCTest

@MainActor
final class SessionDisplayCacheTests: XCTestCase {
    private func smokeFrame() throws -> URL {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "tests/Test_image/_smoke_1mp.tif")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: source.path),
                          "the 1 MP smoke frame is not in this checkout")
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "spk-display-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: url)
        // These tests pin legacy metering/cache behavior; new-photo defaults have separate coverage.
        try Sidecar().save(for: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return url
    }

    private func freshDiagnostics() throws -> Diagnostics {
        let name = "spk-display-defaults-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return Diagnostics(defaults: defaults)
    }

    private func cacheRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "spk-display-store-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func waitUntil(_ what: String, timeout: Double = 10,
                           _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("timed out waiting for \(what)")
    }

    func testDisplayHitRestoresRGBAWithoutBecomingLinearDecodeData() async throws {
        let url = try smokeFrame()
        let diagnostics = try freshDiagnostics()
        let store = try DiskCacheStore(root: cacheRoot())
        let session = Session(diagnostics: diagnostics, diskCache: store)
        // Every disk-cache key carries the engine version, and warm-up
        // publishes it from a detached task. Wait for the real one rather than
        // planting a stub and racing it: a stub only survived while the lookup
        // beat warm-up, so this test passed on a cold process and failed once
        // enough earlier tests had warmed the engine. See `Session.awaitBoot`.
        try await waitUntil("warm-up to publish the engine version") {
            diagnostics.engineVersion != nil
        }
        let engineVersion = try XCTUnwrap(diagnostics.engineVersion)

        let pixels = Data([
            0x00, 0x00, 0x80, 0xff, 0x00, 0x00, 0xff, 0xff,
            0x00, 0x00, 0xff, 0x00, 0x00, 0x00, 0x80, 0x80,
        ])
        let key = Session.displayCacheKey(
            url: url,
            settings: DecodeSettings(),
            previewLongEdge: session.previewLongEdge,
            engineVersion: engineVersion
        )
        try await store.store(
            key: key,
            data: pixels,
            width: 2,
            height: 1,
            sourceWidth: 5_504,
            sourceHeight: 8_256,
            format: "rgba16Unorm",
            costMs: 485
        )

        session.open(urls: [url])
        try await waitUntil("the display cache to land") {
            session.displayCacheHitCount == 1
        }
        XCTAssertNil(session.lastDisplayCacheMiss,
                     "the open did not use the planted entry; the lookup stopped at this step")

        let texture = try XCTUnwrap(session.renderer.store.source(for: url))
        XCTAssertEqual(texture.width, 2)
        XCTAssertEqual(texture.height, 1)
        XCTAssertEqual(texture.rgba16Bytes(), pixels)
        XCTAssertEqual(session.sourceLongEdge, 8_256)
        XCTAssertNil(session.decoded,
                     "an RGBA display entry must not satisfy the linear decode contract")
        XCTAssertEqual(session.decodeCount, 0,
                       "a display-cache hit constructed a CIRAWFilter and decoded the frame")

        session.requestPrint()
        try await waitUntil("the linear decode on demand", timeout: 30) {
            session.decodeCount == 1 && session.decoded != nil
        }
    }
}

extension SessionDisplayCacheTests {
    func testHotClickDrawsTheNewFrameBeforeReturning() async throws {
        let a = try smokeFrame(), b = try smokeFrame()
        let session = Session(diagnostics: try freshDiagnostics(),
                              diskCache: try DiskCacheStore(root: cacheRoot()))
        let view = CanvasNSView.configured(host: session)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        session.open(urls: [a, b])
        session.click(a)
        try await waitUntil("first preview") { session.renderer.live != nil }
        let preview = try XCTUnwrap(session.renderer.store.source(for: a))
        session.click(b)
        try await waitUntil("second preview") { session.renderer.live != nil }
        let before = session.renderer.drawCount
        session.click(a)
        XCTAssertTrue(session.renderer.live === preview)
        XCTAssertTrue(session.renderer.original === preview)
        XCTAssertEqual(session.renderer.drawCount, before + 1)

        // A replaced file must never trigger eager presentation of old pixels.
        try Data(contentsOf: a).write(to: b, options: .atomic)
        let after = session.renderer.drawCount
        session.click(b)
        XCTAssertNil(session.renderer.live)
        XCTAssertEqual(session.renderer.drawCount, after)
        try await waitUntil("replacement") { session.renderer.live != nil }
    }

    func testHotReturnAndLinearDecodeKeepTheSamePreview() async throws {
        let a = try smokeFrame(), b = try smokeFrame()
        let store = try DiskCacheStore(root: cacheRoot())
        let session = Session(diagnostics: try freshDiagnostics(), diskCache: store)
        session.open(urls: [a, b])
        session.select(a)
        try await waitUntil("first decode") { session.decoded != nil }
        let preview = try XCTUnwrap(session.renderer.store.source(for: a))
        let size = session.decoded?.pixelSize
        session.select(b)
        try await waitUntil("second decode") { session.decoded != nil }
        session.select(a)
        try await waitUntil("hot return") { session.displayCacheHitCount == 1 }
        XCTAssertTrue(session.renderer.original === preview)
        XCTAssertEqual(session.renderer.sourceSize, size)
        XCTAssertNil(session.decoded)
        let decoded = await session.ensureDecoded()
        XCTAssertNotNil(decoded)
        XCTAssertTrue(session.renderer.store.source(for: a) === preview)
        session.select(b)
        try Data(contentsOf: b).write(to: a, options: .atomic)
        session.select(a)
        XCTAssertNil(session.renderer.original, "replaced source must not flash a stale preview")
        var edit = Sidecar()
        edit.decode.whiteBalance = .custom
        edit.decode.temperature = 3100
        try edit.save(for: b)
        session.select(b)
        XCTAssertNil(session.renderer.original, "a different white balance needs a new preview")
        try await waitUntil("replacement decode") { session.decoded != nil }
    }

    func testLeavingProjectReleasesNativeResourcesAndCanReopen() async throws {
        let url = try smokeFrame()
        let root = cacheRoot()
        let store = try DiskCacheStore(root: root.appending(path: "cache"))
        let session = Session(diagnostics: try freshDiagnostics(), diskCache: store)
        let projects = ProjectLibrary(root: root.appending(path: "projects"))
        session.projects = projects
        session.createProject([url])
        let id = await session.ensureDeveloped()
        let sid = try XCTUnwrap(id)
        let r = session.renderer
        XCTAssertNotNil(r.renderOffscreen(size: CGSize(width: 32, height: 32), backingScale: 1))
        XCTAssertTrue(r.arena.breakdown().contains { $0.kind == "adjusted" })
        let key = Session.printCacheKey(url: url, params: session.params, tier: .full,
                                        previewLongEdge: session.previewLongEdge,
                                        engineVersion: try XCTUnwrap(session.diagnostics.engineVersion))
        let live = try XCTUnwrap(r.live)
        r.store.setFullRender(live, stamp: "test", cacheKey: key, for: url)
        XCTAssertTrue(session.leaveProject())
        XCTAssertFalse(r.arena.breakdown().contains { $0.kind == "adjusted" })
        try await Task.sleep(for: .seconds(1))
        let old = await session.client.linearSource(sessionID: sid)
        XCTAssertNil(old)
        let unused = try await store.load(key)
        XCTAssertNil(unused?.data.count)
        session.enterProject(try XCTUnwrap(projects.recent.first))
        let reopened = await session.ensureDeveloped()
        XCTAssertNotNil(reopened)
        XCTAssertTrue(session.leaveProject())
        session.enterProject(try XCTUnwrap(projects.recent.first))
        let fast = await session.ensureDeveloped()
        XCTAssertNotNil(fast)
    }
}
