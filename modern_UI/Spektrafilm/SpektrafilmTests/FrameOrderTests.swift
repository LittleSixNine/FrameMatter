//  FrameOrderTests.swift — dragging a thumbnail along the filmstrip.
//
//  The defect these pin: a thumbnail dragged to a new place in the strip was
//  taken by the window's own file drop, which opened it as a file handed to
//  the app — and the folder was replaced by that one frame.

import XCTest

@MainActor
final class FrameOrderTests: XCTestCase {
    private func folder(_ names: [String]) throws -> (Session, [URL]) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "spk-order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: FrameOrder.url(for: dir))
        }
        for n in names { try Data().write(to: dir.appending(path: n)) }
        let suite = "spk-order-defaults-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let session = Session(clipboardDefaults: defaults)
        session.open(urls: [dir])
        return (session, session.frames.map(\.id))
    }

    private func names(_ session: Session) -> [String] { session.frames.map(\.id.lastPathComponent) }

    func testAThumbnailLetGoOverTheWindowDoesNotReplaceTheFolder() throws {
        let (session, urls) = try folder(["a.png", "b.png", "c.png", "d.png"])
        XCTAssertEqual(session.frames.count, 4)
        // The strip's own drag, dropped on the window (the canvas, a rail).
        session.draggedFrame = urls[2]
        session.dropped(files: [urls[2]])
        XCTAssertEqual(session.frames.count, 4, "the folder is still open")
        XCTAssertNil(session.selection, "and nothing was put on the canvas by it")
        XCTAssertNil(session.draggedFrame)
        // The same file from Finder: on the canvas, the folder still around it.
        session.dropped(files: [urls[2]])
        XCTAssertEqual(session.frames.count, 4)
        XCTAssertEqual(session.selection, urls[2])
        addTeardownBlock { Sidecar.remove(for: urls[2]) }
        // An external file is appended and opens without removing the folder.
        let other = FileManager.default.temporaryDirectory.appending(path: "spk-order-\(UUID().uuidString).png")
        try Data().write(to: other)
        addTeardownBlock { try? FileManager.default.removeItem(at: other) }
        session.dropped(files: [other])
        XCTAssertEqual(names(session), ["a.png", "b.png", "c.png", "d.png", other.lastPathComponent])
        XCTAssertEqual(session.selection, other)
        session.dropped(files: [other])
        XCTAssertEqual(session.frames.count, 5)
    }

    func testRepeatedImportsAppendInOrderAndPreserveEdits() throws {
        let (session, urls) = try folder(["a.png", "b.png", "c.png", "d.png"])
        defer { urls.forEach { Sidecar.remove(for: $0) } }
        session.open(urls: [urls[2]])
        session.sidecar.adjustments.contrast = 17
        session.dropped(files: [urls[0]])
        XCTAssertEqual(session.filmstripFrames.map(\.id), [urls[2], urls[0]])
        XCTAssertEqual(session.selection, urls[0])
        XCTAssertEqual(Sidecar.load(for: urls[2])?.adjustments.contrast, 17)
        var saved = Sidecar()
        saved.state = .processed
        saved.geometry.quarterTurns = 1
        try saved.save(for: urls[3])
        session.dropped(files: [urls[0], urls[3], urls[3], urls[1]])
        XCTAssertEqual(session.filmstripFrames.map(\.id), [urls[2], urls[0], urls[3], urls[1]])
        XCTAssertEqual(session.selection, urls[0])
        XCTAssertEqual(session.frameStates[urls[3]], .processed)
        XCTAssertEqual(session.savedGeometry[urls[3]], saved.geometry)
        session.dropped(files: [urls[2]])
        XCTAssertEqual(session.sidecar.adjustments.contrast, 17)
        XCTAssertEqual(session.frames.count, 4)
    }

    func testQueueAcceptsSameNamesInDifferentFoldersAndSkipsDuplicates() throws {
        let (session, urls) = try folder(["a.png", "b.png"])
        let (_, other) = try folder(["a.png"])
        defer { (urls + other).forEach { Sidecar.remove(for: $0) } }
        session.click(urls[0])
        session.filmstripFilter = .processed
        session.batchExporting = true
        session.addToQueue(other)
        XCTAssertEqual(session.frames.map(\.id), urls)
        session.batchExporting = false
        session.addToQueue(other)
        XCTAssertEqual(session.filmstripFrames.map(\.id), urls + other)
        XCTAssertEqual(session.selection, other[0])
        session.addToQueue([other[0].deletingLastPathComponent().appendingPathComponent("./a.png")])
        XCTAssertEqual(session.frames.map(\.id), urls + other)
    }

    func testAddingFolderPreservesVisibleOrderAndMultiSelection() throws {
        let (session, urls) = try folder(["a.png", "b.png", "c.png", "d.png"])
        defer { urls.forEach { Sidecar.remove(for: $0) } }
        session.open(urls: Array(urls.prefix(2)))
        session.filmstripSort = .fileNameDescending
        session.selectAllFrames()
        let selected = session.selectedFrames
        let source = session.selection
        session.dropped(files: [urls[0].deletingLastPathComponent()])
        XCTAssertEqual(names(session), ["b.png", "a.png", "c.png", "d.png"])
        XCTAssertEqual(session.selectedFrames, selected)
        XCTAssertEqual(session.selection, source)
        session.open(urls: [urls[0]])
        XCTAssertEqual(names(session), ["a.png"])
    }

    func testADragAlongTheStripMovesTheFrameAndTheFolderKeepsTheOrder() throws {
        let (session, urls) = try folder(["a.png", "b.png", "c.png", "d.png"])
        let dir = urls[0].deletingLastPathComponent()
        // Right: the dragged cell takes the place of the one it is over.
        session.moveFrame(urls[0], onto: urls[2])
        XCTAssertEqual(names(session), ["b.png", "c.png", "a.png", "d.png"])
        // Left.
        session.moveFrame(urls[3], onto: urls[1])
        XCTAssertEqual(names(session), ["d.png", "b.png", "c.png", "a.png"])
        session.frameOrderChanged()

        // Opened again — with a frame added to the folder since.
        try Data().write(to: dir.appending(path: "bb.png"))
        let suite = "spk-order-defaults-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let again = Session(clipboardDefaults: defaults)
        again.open(urls: [dir])
        // The new frame follows the frame it follows by name (b).
        XCTAssertEqual(names(again), ["d.png", "b.png", "bb.png", "c.png", "a.png"])
    }

    func testAnOrderNamesOnlyWhatItKnows() {
        func frames(_ n: [String]) -> [Frame] { n.map { Frame(id: URL(fileURLWithPath: "/tmp/x/\($0)")) } }
        let listed = frames(["a", "b", "c", "d"])
        XCTAssertEqual(FrameOrder.ordered(listed, by: ["c", "a"]).map(\.id.lastPathComponent), ["c", "d", "a", "b"])
        XCTAssertEqual(FrameOrder.ordered(listed, by: []).map(\.id.lastPathComponent), ["a", "b", "c", "d"])
        XCTAssertEqual(FrameOrder.ordered(listed, by: ["gone", "d", "d", "a"]).map(\.id.lastPathComponent),
                       ["d", "a", "b", "c"])
        // Frames from two folders have no one order.
        XCTAssertNil(FrameOrder.folder(of: [URL(fileURLWithPath: "/tmp/x/a"), URL(fileURLWithPath: "/tmp/y/b")]))
    }

    func testFilmstripSortControlsNavigationAndPreservesTheManualOrder() throws {
        let (session, urls) = try folder(["a.png", "b.png", "c.png", "d.png"])
        session.moveFrame(urls[0], onto: urls[2])
        session.frameOrderChanged()
        let manual = [urls[1], urls[2], urls[0], urls[3]]
        XCTAssertEqual(session.filmstripSort, .manual)

        session.filmstripSort = .fileNameDescending
        XCTAssertEqual(session.filmstripFrames.map(\.id), Array(urls.reversed()))
        session.click(urls[3])
        session.selectRelative(1)
        XCTAssertEqual(session.selection, urls[2])
        session.selectAllFrames()
        XCTAssertEqual(session.selectedFrames, Array(urls.reversed()))

        session.filmstripSort = .manual
        XCTAssertEqual(session.filmstripFrames.map(\.id), manual)
        XCTAssertEqual(session.selectedFrames, manual)
    }

    func testFilterKeepsExistingPicksAndSelectAllUsesOnlyTheVisibleFrames() throws {
        let (session, urls) = try folder(["a.png", "b.png", "c.png", "d.png"])
        addTeardownBlock { urls.forEach { Sidecar.remove(for: $0) } }
        var saved = Sidecar()
        saved.state = .processed
        try saved.save(for: urls[1])
        try saved.save(for: urls[3])
        saved.state = .stale
        try saved.save(for: urls[2])
        for url in urls { session.refreshState(for: url) }

        session.click(urls[0])
        session.click(urls[1], command: true)
        session.filmstripFilter = .processed
        XCTAssertEqual(session.filmstripFrames.map(\.id), [urls[1], urls[3]])
        XCTAssertEqual(session.selectedFrames, [urls[0], urls[1]])
        XCTAssertEqual(session.selection, urls[0])
        session.selectAllFrames()
        XCTAssertEqual(session.selectedFrames, [urls[1], urls[3]])
        XCTAssertEqual(session.selection, urls[1])
        session.selectRelative(1)
        XCTAssertEqual(session.selection, urls[3])

        session.filmstripFilter = .pending
        XCTAssertEqual(session.filmstripFrames.map(\.id), [urls[0], urls[2]])
    }
}
