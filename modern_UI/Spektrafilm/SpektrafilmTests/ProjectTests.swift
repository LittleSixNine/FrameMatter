import XCTest

@MainActor
final class ProjectTests: XCTestCase {
    private func fixture() throws -> (Session, ProjectLibrary, [URL]) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let photos = try ["A.png", "B.png", "C.png"].map { name in
            let url = root.appending(path: name)
            try Data(name.utf8).write(to: url)
            return url
        }
        let session = Session()
        let library = ProjectLibrary(root: root.appending(path: "Projects"))
        session.projects = library
        return (session, library, photos)
    }

    func testSameOriginalIndependentEditsAndResume() throws {
        let (s, library, photos) = try fixture()
        let photo = photos[0]
        var legacy = Sidecar.newPhoto
        legacy.decode.manualInput.exposure = 0.25
        try legacy.save(for: photo)
        defer { Sidecar.remove(for: photo) }
        s.addToQueue([photo])
        XCTAssertEqual(s.manualInput.exposure, 0.25)
        let a = try XCTUnwrap(library.active?.id)
        s.manualInput.exposure = 1.5
        s.geometry.quarterTurns = 1
        s.addToQueue([photos[1], photos[2]])
        s.click(photos[1], command: true)
        s.filmstripSort = .fileNameDescending
        s.filmstripFilter = .pending
        XCTAssertTrue(s.leaveProject())
        XCTAssertFalse(s.canUndo)
        s.createProject([photo])
        XCTAssertEqual(s.manualInput.exposure, 0.25)
        XCTAssertEqual(s.geometry.quarterTurns, 0)
        s.manualInput.exposure = -2
        XCTAssertTrue(s.leaveProject())
        let reopened = ProjectLibrary(root: library.root)
        let second = Session()
        second.projects = reopened
        second.enterProject(try XCTUnwrap(reopened.recent.first { $0.id == a }))
        XCTAssertEqual(second.frames.map(\.id), photos)
        XCTAssertEqual(second.selection, photo)
        XCTAssertEqual(second.picked, Set(photos.prefix(2)))
        XCTAssertEqual(second.filmstripSort, .fileNameDescending)
        XCTAssertEqual(second.filmstripFilter, .pending)
        XCTAssertEqual(second.manualInput.exposure, 1.5)
        XCTAssertEqual(second.geometry.quarterTurns, 1)
        XCTAssertTrue(second.leaveProject())
        second.enterProject(try XCTUnwrap(reopened.recent.first { $0.id != a }))
        XCTAssertEqual(second.manualInput.exposure, -2)
        XCTAssertEqual(Sidecar.load(for: photo)?.decode.manualInput.exposure, 0.25)
        XCTAssertEqual(try Data(contentsOf: photo), Data("A.png".utf8))
        XCTAssertTrue(second.leaveProject())
    }

    func testDuplicateRenameRelinkRemoveAndReopen() throws {
        let (s, library, photos) = try fixture()
        s.createProject(photos)
        s.click(photos[1])
        s.manualInput.exposure = 2
        library.active?.cover = photos[1]
        s.remove(photos[0])
        XCTAssertTrue(s.leaveProject())
        let original = try XCTUnwrap(library.recent.first)
        library.duplicate(original)
        let copy = try XCTUnwrap(library.recent.first { $0.id != original.id })
        library.rename(copy, to: "Second")
        let moved = photos[1].deletingLastPathComponent().appending(path: "Moved.png")
        try FileManager.default.moveItem(at: photos[1], to: moved)
        s.enterProject(try XCTUnwrap(library.recent.first { $0.name == "Second" }))
        XCTAssertEqual(library.missing, [photos[1]])
        s.relink(photos[1], to: moved)
        XCTAssertEqual(s.selection, moved)
        XCTAssertEqual(s.manualInput.exposure, 2)
        XCTAssertEqual(library.active?.cover, moved)
        XCTAssertTrue(library.missing.isEmpty)
        s.manualInput.exposure = -1
        XCTAssertTrue(s.leaveProject())
        s.enterProject(original)
        XCTAssertEqual(s.loadEdit(for: photos[1])?.decode.manualInput.exposure, 2)
        XCTAssertEqual(s.frames.map(\.id), Array(photos.dropFirst()))
        XCTAssertTrue(FileManager.default.fileExists(atPath: photos[0].path))
        XCTAssertTrue(s.leaveProject())
        XCTAssertNil(library.message)
    }

    func testCopiedPairBelongsToCopyAndExportGuardsSwitching() throws {
        let (s, library, photos) = try fixture()
        s.createProject(photos)
        s.click(photos[0])
        s.click(photos[1], command: true)
        s.newPair()
        let originalPair = try XCTUnwrap(s.selection)
        XCTAssertTrue(HalfFramePair.isPair(originalPair))
        let output = try ExportRecipe().checkedDirectory(for: originalPair)
        XCTAssertEqual(output.path, photos[0].deletingLastPathComponent().appending(path: "_prints").path)
        XCTAssertNoThrow(try Exporter.validateOutput(output.appending(path: "pair.tif"), session: s))
        s.batchExporting = true
        XCTAssertFalse(s.leaveProject())
        s.batchExporting = false
        XCTAssertTrue(s.leaveProject())
        let original = try XCTUnwrap(library.recent.first)
        library.duplicate(original)
        s.enterProject(try XCTUnwrap(library.recent.first { $0.id != original.id }))
        let pair = try XCTUnwrap(s.selection)
        XCTAssertNotEqual(pair, originalPair)
        s.setHoleExposure(.left, 1)
        XCTAssertEqual(HalfFramePair.load(pair)?.left?.exposureEV, 1)
        XCTAssertEqual(HalfFramePair.load(originalPair)?.left?.exposureEV, 0)
        XCTAssertTrue(s.leaveProject())
    }
}

extension ProjectTests {
    func testAutosaveAndOfflineSyncAreScopedToActiveProject() async throws {
        let (session, library, photos) = try fixture()
        session.createProject(photos)
        session.click(photos[0])
        session.adjustments.exposure = 0.5
        session.sidecar.params.printBrightnessStops = 2
        let old = session.syncItems
        defer { session.syncItems = old }
        session.syncItems = [.printLight]
        session.click(photos[1], command: true)
        session.syncSettings()
        session.moveFrame(photos[2], onto: photos[0])
        session.frameOrderChanged()
        try await Task.sleep(for: .milliseconds(1050))
        let snapshot = ProjectLibrary(root: library.root)
        let project = try XCTUnwrap(snapshot.recent.first)
        XCTAssertEqual(project.current, photos[0])
        XCTAssertEqual(project.files, [photos[2], photos[0], photos[1]])
        XCTAssertEqual(project.edited, 2)
        XCTAssertEqual(session.loadEdit(for: photos[0])?.adjustments.exposure, 0.5)
        XCTAssertEqual(session.loadEdit(for: photos[1])?.params.printBrightnessStops, 2)
        XCTAssertNil(Sidecar.load(for: photos[1]))
        XCTAssertTrue(session.leaveProject())
        session.createProject(photos)
        XCTAssertNil(session.loadEdit(for: photos[1]))
        XCTAssertEqual(session.frames.map(\.id), photos)
        XCTAssertTrue(session.leaveProject())
    }
}

extension ProjectTests {
    func testViewingAloneDoesNotCountAsAnEdit() throws {
        let (s, library, photos) = try fixture()
        s.createProject([photos[0]])
        XCTAssertTrue(s.leaveProject())
        let first = try XCTUnwrap(library.recent.first)
        XCTAssertEqual(first.edited, 0)
        s.enterProject(first)
        XCTAssertTrue(s.leaveProject())
        XCTAssertEqual(library.recent.first?.edited, 0)
    }

    func testEmptyProjectCanReceivePhotosWithoutCreatingAnotherProject() throws {
        let (s, library, photos) = try fixture()
        s.createProject([photos[0]])
        let id = try XCTUnwrap(library.active?.id)
        s.remove(photos[0])
        XCTAssertTrue(s.leaveProject())
        s.enterProject(try XCTUnwrap(library.recent.first))
        s.addToQueue([photos[1]])
        XCTAssertEqual(library.active?.id, id)
        XCTAssertEqual(s.selection, photos[1])
        XCTAssertTrue(s.leaveProject())
        XCTAssertEqual(library.recent.count, 1)
        XCTAssertEqual(library.recent.first?.files, [photos[1]])
    }
}

extension ProjectTests {
    func testDefaultProjectsDirectoryAndLegacyPairImport() throws {
        let paths = FrameMatterPaths(library: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let support = paths.library.appending(path: "Application Support")
        defer { try? FileManager.default.removeItem(at: paths.library) }
        let old = ProjectLibrary(root: support.appending(path: "SpektraLab/Projects"))
        var p = PhotoProject(name: "Existing")
        let image = support.appending(path: "a.png")
        let pair = old.pairs(p.id).appending(path: "A.spektrapair")
        try HalfFramePair(folder: support.path).save(to: pair)
        p.files = [image, pair]
        p.picked = Set(p.files)
        p.current = pair
        p.cover = pair
        var edit = Sidecar.newPhoto
        edit.adjustments.exposure = 1.25
        try edit.save(for: image, destination: old.editURL(image, in: p.id))
        try old.write(p)
        var steps: [MigrationProgress] = []
        try paths.migrate { steps.append($0) }
        XCTAssertTrue(steps.contains { $0.stage == .projects })
        let library = ProjectLibrary(root: paths.support.appending(path: "Projects"))
        XCTAssertEqual(library.root.path, support.appending(path: "FrameMatter/Projects").path)
        let migrated = try XCTUnwrap(library.recent.first)
        let newPair = library.pairs(p.id).appending(path: pair.lastPathComponent)
        XCTAssertEqual(migrated.files, [image, newPair])
        XCTAssertEqual(migrated.cover, newPair)
        XCTAssertEqual(migrated.current, newPair)
        XCTAssertEqual(migrated.picked, Set(migrated.files))
        XCTAssertNotNil(HalfFramePair.load(newPair))
        XCTAssertNotNil(HalfFramePair.load(pair))
        let data = try Data(contentsOf: library.editURL(image, in: p.id))
        XCTAssertEqual(try JSONDecoder().decode(Sidecar.self, from: data).adjustments.exposure, 1.25)
        library.rename(migrated, to: "Updated")
        try paths.migrate()
        let next = ProjectLibrary(root: paths.support.appending(path: "Projects"))
        XCTAssertEqual(next.recent.map(\.name), ["Updated"])
    }
}

extension ProjectTests {
    func testHomeArtworkRendersOnceWithGrainAndLowRedCrest() async throws {
        let first = await ProjectHomeArtwork.image.value
        let image = try XCTUnwrap(first)
        let next = await ProjectHomeArtwork.image.value
        XCTAssertTrue(image === next)
        XCTAssertEqual(image.width, 5120)
        XCTAssertEqual(image.height, 2560)
        let data = try XCTUnwrap(image.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        func reds(x: Int, y: Int) -> [UInt8] {
            (0..<128).map { bytes[y * image.bytesPerRow + (x + $0) * 4] }
        }
        for (x, crest) in [(1200, 2475), (4800, 2215)] {
            let band = reds(x: x, y: crest)
            XCTAssertGreaterThan(Set(band).count, 15)
            XCTAssertGreaterThan(band.map(Int.init).reduce(0, +) / band.count, 55)
            XCTAssertLessThan(reds(x: x, y: 1900).max() ?? 255, 20)
        }
    }
}

extension ProjectTests {
    func testSettingsPagesAreAvailable() {
        for name in ["projects", "presets", "export", "storage", "shortcuts"] {
            XCTAssertNotNil(SettingsPage(rawValue: name))
        }
    }
}

extension ProjectTests {
    func testArchiveRoundTripAndMalformedRollback() throws {
        let (session, library, photos) = try fixture()
        session.createProject(photos)
        session.click(photos[0])
        session.manualInput.exposure = 1.25
        session.click(photos[1], command: true)
        session.newPair()
        let pair = try XCTUnwrap(session.selection)
        XCTAssertTrue(session.leaveProject())
        let original = try XCTUnwrap(library.recent.first)
        let archive = try ProjectArchive.snapshot([original], root: library.root)
        let data = try JSONEncoder().encode(archive)
        let read = try JSONDecoder().decode(ProjectArchive.self, from: data)
        let copy = try XCTUnwrap(read.restore(into: library.root, suffix: " copy").first)
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertNotEqual(copy.current, pair)
        XCTAssertEqual(HalfFramePair.load(try XCTUnwrap(copy.current)), HalfFramePair.load(pair))
        session.enterProject(copy)
        XCTAssertEqual(session.loadEdit(for: photos[0])?.decode.manualInput.exposure, 1.25)
        XCTAssertTrue(session.leaveProject())
        var invalid = read
        invalid.entries.append(read.entries[0])
        invalid.entries[1].edits[-1] = .newPhoto
        XCTAssertThrowsError(try invalid.restore(into: library.root, suffix: " bad"))
        library.refresh()
        XCTAssertEqual(library.recent.count, 2)
        XCTAssertEqual(try Data(contentsOf: photos[0]), Data("A.png".utf8))
    }

    func testFreshImportSettingsAndExistingEdits() throws {
        let (_, library, photos) = try fixture()
        var options = WorkflowOptions.Edit()
        options.simulate = true
        options.mapCrop = true
        options.blue = false
        var source = Sidecar.newPhoto
        source.adjustments.exposure = 0.75
        let preset = DevelopPreset(name: "test", source: source, items: [.exposure])
        options.preset = preset.id
        let id = UUID()
        let frames = [Frame(id: photos[0])]
        _ = try library.imported(frames, into: id, options: options, presets: [preset])
        _ = try library.imported(frames, into: id, options: .init())
        let edit = try JSONDecoder().decode(Sidecar.self, from: Data(contentsOf: library.editURL(photos[0], in: id)))
        XCTAssertEqual(edit.params.cropScaleOverride, true)
        XCTAssertEqual(edit.params.blueOverride, false)
        XCTAssertTrue(edit.params.simulateCapture)
        XCTAssertEqual(edit.adjustments.exposure, 0.75)
        XCTAssertEqual(edit.state, .stale)
    }

    func testWorkflowValidationShortcutsAndAccess() throws {
        let name = "workflow-tests-" + UUID().uuidString
        let store = UserDefaults(suiteName: name)!
        defer { store.removePersistentDomain(forName: name) }
        let prefs = WorkflowPreferences(defaults: store)
        prefs.value.display.thumb = 80
        prefs.value.shortcuts = ["add": "⌘K"]
        XCTAssertEqual(WorkflowPreferences(defaults: store).value, try prefs.value.validated())
        XCTAssertFalse(EditorShortcut.valid(["add":"⌘E"]))
        XCTAssertFalse(EditorShortcut.valid(["export":"⌘W"]))
        XCTAssertFalse(WorkflowOptions.validFolder("../other"))
        store.set(true, forKey: AgentAccess.denyEdits)
        store.set(true, forKey: AgentAccess.denyExports)
        for name in ["edit_image","export_image","place_scene","reset_edit","process_image"] {
            XCTAssertFalse(AgentAccess.permits(name, writesPreview: false, defaults: store))
        }
        XCTAssertFalse(AgentAccess.permits("preview_image", writesPreview: true, defaults: store))
        XCTAssertTrue(AgentAccess.permits("get_edit", writesPreview: false, defaults: store))
    }

    func testRecursiveImportAndBatchRelink() throws {
        let (session, library, photos) = try fixture()
        let folder = library.root.deletingLastPathComponent().appending(path: "moved")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        session.createProject(photos)
        session.click(photos[0])
        session.manualInput.exposure = 1
        XCTAssertTrue(session.leaveProject())
        var changes: [URL:URL] = [:]
        for url in photos.prefix(2) {
            let new = folder.appending(path: url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: new)
            changes[url] = new
        }
        XCTAssertEqual(Library.frames(from: [folder.deletingLastPathComponent()], recursive: true).count, 3)
        session.enterProject(try XCTUnwrap(library.recent.first))
        session.relinkBatch(changes)
        XCTAssertTrue(library.missing.isEmpty)
        XCTAssertEqual(session.loadEdit(for: try XCTUnwrap(changes[photos[0]]))?.decode.manualInput.exposure, 1)
        XCTAssertTrue(session.leaveProject())
    }
}


extension ProjectTests {
    func testBackupRotationKeepsLatestAndUnrelatedFiles() throws {
        let (_, library, photos) = try fixture()
        var project = PhotoProject(name: "backup")
        project.files = photos
        let root = library.root
        let dir = root.deletingLastPathComponent().appending(path: "ProjectBackups").appending(path: project.id.uuidString)
        try ProjectArchive.rotate(project, root: root, keep: 1)
        let manual = dir.appending(path: "manual.fmbackup")
        try Data("manual".utf8).write(to: manual)
        for index in 1...3 {
            project.name = "copy \(index)"
            try ProjectArchive.rotate(project, root: root, keep: 1)
        }
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(try Data(contentsOf: manual), Data("manual".utf8))
        let auto = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("auto-") })
        let archive = try JSONDecoder().decode(ProjectArchive.self, from: Data(contentsOf: auto))
        XCTAssertEqual(archive.entries.first?.project.name, "copy 3")
    }

    func testReadOnlySessionLeavesSidecarUnchanged() throws {
        let (session, _, photos) = try fixture()
        let original = photos[0]
        let file = Sidecar.url(for: original)
        try Sidecar.newPhoto.save(for: original)
        defer { Sidecar.remove(for: original) }
        let bytes = try Data(contentsOf: file)
        session.agentReadOnly = true
        session.selection = original
        session.manualInput.exposure = 1
        session.flushSave()
        session.removeEdit(for: original)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}


extension ProjectTests {
    func testReimportDoesNotSeedAnExistingPhoto() throws {
        let (session, library, photos) = try fixture()
        let prefs = WorkflowPreferences.shared
        let before = prefs.value
        defer { prefs.value = before }
        prefs.value.editing = .init()
        prefs.value.imports.selectNew = false
        session.createProject(photos)
        let id = try XCTUnwrap(library.active?.id)
        XCTAssertNil(session.selection)
        prefs.value.editing.simulate = true
        session.addToQueue([photos[0]])
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.editURL(photos[0], in: id).path))
        XCTAssertEqual(session.frames.count, 3)
        XCTAssertTrue(session.leaveProject())
    }
}


extension ProjectTests {
    func testMissingOrCorruptEditsPreserveManifestAndLastRestorableBackup() throws {
        let (session, library, photos) = try fixture()
        session.createProject(photos)
        session.manualInput.exposure = 1.25
        XCTAssertTrue(session.leaveProject())
        var project = try XCTUnwrap(library.recent.first)
        let root = library.root
        let edit = library.editURL(photos[0], in: project.id)
        let original = try Data(contentsOf: edit)
        try ProjectArchive.rotate(project, root: root, keep: 1)
        let dir = root.deletingLastPathComponent().appending(path: "ProjectBackups").appending(path: project.id.uuidString)
        let backup = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        let good = try Data(contentsOf: backup)
        let manifest = library.directory(project.id).appending(path: "project.json")
        let before = try Data(contentsOf: manifest)
        for content: Data? in [nil, Data("{".utf8), Data("{}".utf8)] {
            if let content { try content.write(to: edit) }
            else { try FileManager.default.removeItem(at: edit) }
            session.enterProject(project)
            XCTAssertNil(library.active)
            XCTAssertNotNil(library.message)
            XCTAssertTrue(session.leaveProject())
            XCTAssertThrowsError(try ProjectArchive.rotate(project, root: root, keep: 1))
            XCTAssertEqual(try? Data(contentsOf: edit), content)
            XCTAssertEqual(try Data(contentsOf: manifest), before)
            XCTAssertEqual(try Data(contentsOf: backup), good)
        }
        try original.write(to: edit)
        project.current = root.appending(path: "outside.jpg")
        XCTAssertThrowsError(try ProjectArchive.rotate(project, root: root, keep: 1))
        let saved = try JSONDecoder().decode(ProjectArchive.self, from: Data(contentsOf: backup))
        let restored = try XCTUnwrap(saved.restore(into: root, suffix: " copy").first)
        XCTAssertEqual(try restored.readEdit(photos[0], root: root)?.decode.manualInput.exposure, 1.25)
    }

    func testSamePathSubstitutionDoesNotInheritOrOverwriteEdits() throws {
        let (session, library, photos) = try fixture()
        session.createProject(photos)
        session.manualInput.exposure = 1.25
        XCTAssertTrue(session.leaveProject())
        let project = try XCTUnwrap(library.recent.first)
        let url = library.editURL(photos[0], in: project.id)
        let original = try Data(contentsOf: url)
        try Data("X.png".utf8).write(to: photos[0])
        session.enterProject(project)
        XCTAssertNil(session.selection)
        XCTAssertNotNil(library.message)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testLongFilenameAndRemovedEditRoundTrip() throws {
        let (session, library, photos) = try fixture()
        let photo = photos[0].deletingLastPathComponent().appending(path: String(repeating: "a", count: 234) + ".tif")
        try Data("original".utf8).write(to: photo)
        session.createProject([photo])
        session.manualInput.exposure = -1.25
        XCTAssertTrue(session.flushSave())
        session.remove(photo)
        XCTAssertTrue(session.leaveProject())
        let archive = try ProjectArchive.snapshot(library.recent, root: library.root)
        let project = try XCTUnwrap(archive.restore(into: library.root, suffix: " copy").first)
        XCTAssertTrue(project.files.isEmpty)
        session.enterProject(project)
        session.addToQueue([photo])
        XCTAssertEqual(session.manualInput.exposure, -1.25)
        XCTAssertTrue(session.leaveProject())
    }

    func testFirstAndOfflineRedirectNeverGrowSelection() throws {
        let (session, library, photos) = try fixture()
        let prefs = WorkflowPreferences.shared
        let previous = prefs.value
        defer { prefs.value = previous }
        session.createProject(photos)
        session.click(photos[2])
        XCTAssertTrue(session.leaveProject())
        let project = try XCTUnwrap(library.recent.first)
        for first in [true, false] {
            prefs.value.imports.first = first
            if !first { try FileManager.default.removeItem(at: photos[2]) }
            session.enterProject(project)
            XCTAssertEqual(session.selection, photos[0])
            XCTAssertEqual(session.picked, [photos[0]])
            XCTAssertTrue(session.leaveProject())
        }
    }

    func testDirectoryWithPhotoExtensionAndPartialRelinkFailure() throws {
        let (session, library, photos) = try fixture()
        let parent = photos[0].deletingLastPathComponent()
        let folder = parent.appending(path: "folder.jpg")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for recursive in [false, true] {
            XCTAssertEqual(Library.frames(from: [parent], recursive: recursive).count, 3)
        }
        session.createProject(photos)
        session.manualInput.exposure = 1.25
        session.click(photos[1])
        session.manualInput.exposure = 0.5
        XCTAssertTrue(session.leaveProject())
        let project = try XCTUnwrap(library.recent.first)
        let a = parent.appending(path: "new-a.png"), b = parent.appending(path: "new-b.png")
        try FileManager.default.moveItem(at: photos[0], to: a)
        try FileManager.default.moveItem(at: photos[1], to: b)
        session.enterProject(project)
        let conflict = library.editURL(b, in: project.id)
        try Data("reserved".utf8).write(to: conflict)
        let moves = [photos[0]: a, photos[1]: b]
        session.relinkBatch(moves)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.editURL(a, in: project.id).path))
        XCTAssertEqual(try Data(contentsOf: conflict), Data("reserved".utf8))
        XCTAssertEqual(library.active?.files, project.files)
        try FileManager.default.removeItem(at: conflict)
        session.relinkBatch(moves)
        XCTAssertEqual(session.loadEdit(for: a)?.decode.manualInput.exposure, 1.25)
        XCTAssertEqual(session.loadEdit(for: b)?.decode.manualInput.exposure, 0.5)
        XCTAssertTrue(session.leaveProject())
    }
}

extension ProjectTests {
    func testOutputCannotReplaceQueueSourcesLinksOrDirectories() throws {
        let (session, _, photos) = try fixture()
        session.createProject(photos)
        let dir = photos[0].deletingLastPathComponent()
        let hard = dir.appending(path: "alias.jpg")
        let soft = dir.appending(path: "symbolic.png")
        try FileManager.default.linkItem(at: photos[1], to: hard)
        try FileManager.default.createSymbolicLink(at: soft, withDestinationURL: photos[1])
        XCTAssertEqual(Library.frames(at: soft).first?.id, soft)
        let workspace = AgentWorkspace(session: session)
        for url in photos + [hard, soft, dir] {
            XCTAssertThrowsError(try workspace.savePreview(photos[0], to: url))
        }
        let preview = dir.appending(path: "preview.jpg")
        try workspace.savePreview(photos[0], to: preview)
        try workspace.savePreview(photos[1], to: preview)
        XCTAssertEqual(try Data(contentsOf: preview), try Data(contentsOf: photos[1]))
        XCTAssertTrue(session.leaveProject())
    }

    func testLegacyArchiveIncludesPreviouslyRemovedEdit() throws {
        let (session, library, photos) = try fixture()
        session.createProject(photos)
        session.manualInput.exposure = -0.75
        session.remove(photos[0])
        XCTAssertTrue(session.leaveProject())
        var legacy = try XCTUnwrap(library.recent.first)
        legacy.recorded = nil
        try library.write(legacy)
        let archive = try ProjectArchive.snapshot([legacy], root: library.root)
        XCTAssertEqual(archive.version, 2)
        let copy = try XCTUnwrap(archive.restore(into: library.root, suffix: " copy").first)
        XCTAssertFalse(copy.files.contains(photos[0]))
        XCTAssertEqual(try copy.readEdit(photos[0], root: library.root)?.decode.manualInput.exposure, -0.75)
    }
}

extension ProjectTests {
    func testIntegrityCheckReportsMissingOriginalWithoutTouchingEdits() throws {
        let (session, library, photos) = try fixture()
        session.createProject(photos)
        session.manualInput.exposure = 1.5
        XCTAssertTrue(session.leaveProject())
        let p = try XCTUnwrap(library.recent.first)
        let manifest = library.directory(p.id).appending(path: "project.json")
        let edit = library.editURL(photos[0], in: p.id)
        let before = try [manifest, edit].map { try Data(contentsOf: $0) }
        XCTAssertEqual(try ProjectArchive.check([p], root: library.root), 0)
        try FileManager.default.removeItem(at: photos[0])
        XCTAssertEqual(try ProjectArchive.check([p], root: library.root), 1)
        XCTAssertEqual(try [manifest, edit].map { try Data(contentsOf: $0) }, before)
        try FileManager.default.removeItem(at: edit)
        XCTAssertThrowsError(try ProjectArchive.check([p], root: library.root))
    }
}

extension ProjectTests {
    func testOutputCannotOverwriteProjectData() throws {
        let (session, library, files) = try fixture()
        session.createProject(files)
        let project = try XCTUnwrap(library.active)
        let manifest = library.directory(project.id).appending(path: "project.json")
        let data = try Data(contentsOf: manifest)
        XCTAssertThrowsError(try Exporter.validateOutput(manifest, session: session))
        XCTAssertThrowsError(try Exporter.validateOutput(library.edits(project.id).appending(path: "new.json"), session: session))
        XCTAssertEqual(try Data(contentsOf: manifest), data)
        XCTAssertTrue(session.leaveProject())
    }

    func testQuitRejectsFailedSaveUntilRetryOrExplicitDiscard() throws {
        let (session, library, files) = try fixture()
        let fm = FileManager.default
        session.createProject(files)
        let project = try XCTUnwrap(library.active)
        session.manualInput.exposure = 1.5
        XCTAssertTrue(session.flushSave() && session.saveProject())
        let edit = library.editURL(files[0], in: project.id)
        let good = try Data(contentsOf: edit)
        try Data("bad".utf8).write(to: edit)
        session.manualInput.exposure = 2
        XCTAssertFalse(session.prepareToQuit { _ in .cancel })
        XCTAssertEqual(session.manualInput.exposure, 2)
        XCTAssertTrue(session.prepareToQuit { _ in .discard })
        XCTAssertEqual(try Data(contentsOf: edit), Data("bad".utf8))
        var retries = 0
        XCTAssertTrue(session.prepareToQuit { _ in
            retries += 1
            guard retries == 1 else { return .cancel }
            do { try good.write(to: edit) } catch { return .cancel }
            return .retry
        })
        XCTAssertEqual(retries, 1)
        XCTAssertEqual(try library.active?.readEdit(files[0], root: library.root)?.decode.manualInput.exposure, 2)
        session.batchExporting = true
        XCTAssertFalse(session.prepareToQuit { _ in .discard })
        session.batchExporting = false
        let manifest = library.directory(project.id).appending(path: "project.json")
        try fm.moveItem(at: manifest, to: manifest.appendingPathExtension("saved"))
        try fm.createDirectory(at: manifest, withIntermediateDirectories: false)
        XCTAssertFalse(session.prepareToQuit { _ in .cancel })
        try fm.removeItem(at: manifest)
        XCTAssertTrue(session.leaveProject())
    }

    func testManualDocumentProtectionAndMatchingOverwrite() throws {
        let (s, l, files) = try fixture()
        s.createProject(files)
        XCTAssertTrue(s.flushSave() && s.saveProject())
        let base = files[0].deletingLastPathComponent()
        let alias = base.appending(path: "hard.json")
        try FileManager.default.linkItem(at: files[1], to: alias)
        let prefs = base.appending(path: "prefs.json")
        let archive = base.appending(path: "test.fmbackup")
        let unknown = base.appending(path: "unknown.json")
        try Data("{}".utf8).write(to: unknown)
        let original = try Data(contentsOf: files[1])
        for kind in [Exporter.DocumentKind.presets, .preferences, .backup] {
            for target in [files[1], alias, unknown, l.root.appending(path: "private.json")] {
                XCTAssertThrowsError(try Exporter.validateDocument(target, kind: kind, session: s))
            }
        }
        XCTAssertEqual(try Data(contentsOf: files[1]), original)
        try Exporter.validateDocument(prefs, kind: .preferences, session: s)
        try JSONEncoder().encode(WorkflowOptions()).write(to: prefs)
        try Exporter.validateDocument(prefs, kind: .preferences, session: s)
        XCTAssertThrowsError(try Exporter.validateDocument(prefs, kind: .presets, session: s))
        let presets = base.appending(path: "presets.json")
        try JSONEncoder().encode([DevelopPreset(name: "A", source: .newPhoto)]).write(to: presets)
        try Exporter.validateDocument(presets, kind: .presets, session: s)
        XCTAssertThrowsError(try Exporter.validateDocument(presets, kind: .preferences, session: s))
        try ProjectArchive.snapshot([XCTUnwrap(l.active)], root: l.root).write(to: archive)
        try Exporter.validateDocument(archive, kind: .backup, session: s)
        XCTAssertTrue(s.leaveProject())
    }

    func testPageSizes() throws {
        let (_, _, photos) = try fixture()
        let root = photos[0].deletingLastPathComponent().appending(path: "sizes")
        let child = root.appending(path: "inner")
        let missing = root.appending(path: "missing")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        XCTAssertEqual(StoragePreferences.sizesOf([root])[root], 0)
        try Data(repeating: 1, count: 123).write(to: child.appending(path: "1"))
        try Data(repeating: 2, count: 987).write(to: root.appending(path: ".hidden"))
        let sizes = StoragePreferences.sizesOf([root, missing])
        XCTAssertEqual(sizes[root], 1110)
        XCTAssertNil(sizes[missing])
    }
}
