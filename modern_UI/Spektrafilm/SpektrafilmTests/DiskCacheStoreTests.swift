import XCTest

final class DiskCacheStoreTests: XCTestCase {
    private func root() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "FrameMatter-disk-cache-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func key(_ suffix: String, version: Int = CacheKey.formatVersion) -> CacheKey {
        CacheKey(kind: .source, sourceIdentity: "source-a",
                 configuration: suffix, engineVersion: "engine-a",
                 version: version)
    }

    func testStoreAndLoadRestoresTheExactBytes() async throws {
        let store = try DiskCacheStore(root: root())
        let bytes = Data((0..<8).map(UInt8.init))
        let key = key("roundtrip")
        try await store.store(key: key, data: bytes, width: 1, height: 1,
                              format: "rgba16Unorm", costMs: 25)

        let loaded = try await store.load(key)
        let payload = try XCTUnwrap(loaded)
        XCTAssertEqual(payload.data, bytes)
        XCTAssertEqual(payload.width, 1)
        XCTAssertEqual(payload.height, 1)
        XCTAssertEqual(payload.sourceWidth, 1)
        XCTAssertEqual(payload.sourceHeight, 1)
        XCTAssertEqual(payload.format, "rgba16Unorm")
        XCTAssertEqual(payload.kind, .source)
        XCTAssertEqual(payload.hits, 1)
    }

    func testVersionAndConfigurationPerturbationsMiss() async throws {
        let store = try DiskCacheStore(root: root())
        let original = key("one")
        try await store.store(key: original, data: Data(repeating: 1, count: 8),
                              width: 1, height: 1, format: "rgba16Unorm", costMs: 1)

        let differentConfiguration = try await store.load(key("two"))
        let differentVersion = try await store.load(
            key("one", version: CacheKey.formatVersion + 1)
        )
        XCTAssertNil(differentConfiguration)
        XCTAssertNil(differentVersion)
    }

    func testSourceDimensionsSurviveARoundTrip() async throws {
        let store = try DiskCacheStore(root: root())
        let key = key("source-size")
        try await store.store(key: key, data: Data(repeating: 1, count: 8),
                              width: 1, height: 1,
                              sourceWidth: 5_504, sourceHeight: 8_256,
                              format: "rgba16Unorm", costMs: 1)

        let loaded = try await store.load(key)
        let payload = try XCTUnwrap(loaded)
        XCTAssertEqual(payload.width, 1)
        XCTAssertEqual(payload.height, 1)
        XCTAssertEqual(payload.sourceWidth, 5_504)
        XCTAssertEqual(payload.sourceHeight, 8_256)
    }

    func testCorruptEntryIsRemovedAndReportedAsAMiss() async throws {
        let root = root()
        let store = try DiskCacheStore(root: root)
        let key = key("corrupt")
        try await store.store(key: key, data: Data(repeating: 7, count: 8),
                              width: 1, height: 1, format: "rgba16Unorm", costMs: 1)
        let file = try XCTUnwrap(
            FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }
                .first { $0.pathExtension == "bin" })
        try Data([0]).write(to: file)

        let loaded = try await store.load(key)
        let total = try await store.totalBytes()
        XCTAssertNil(loaded)
        XCTAssertEqual(total, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testGDSFEvictionShedsTheLowerValueEntry() async throws {
        let store = try DiskCacheStore(root: root(), capBytes: 8)
        let expensive = key("expensive")
        let cheap = key("cheap")
        try await store.store(key: expensive, data: Data(repeating: 1, count: 8),
                              width: 1, height: 1, format: "rgba16Unorm", costMs: 100)
        try await store.store(key: cheap, data: Data(repeating: 2, count: 8),
                              width: 1, height: 1, format: "rgba16Unorm", costMs: 1)

        let expensivePayload = try await store.load(expensive)
        let cheapPayload = try await store.load(cheap)
        let total = try await store.totalBytes()
        XCTAssertNotNil(expensivePayload)
        XCTAssertNil(cheapPayload)
        XCTAssertEqual(total, 8)
    }

    /// The Settings row's whole point: lowering the cap has to take effect now,
    /// not at the next `store`. Three 8-byte entries, then a cap of 8.
    func testLoweringTheCapEvictsImmediately() async throws {
        let store = try DiskCacheStore(root: root())
        for (i, name) in ["a", "b", "c"].enumerated() {
            try await store.store(key: key(name), data: Data(repeating: UInt8(i), count: 8),
                                  width: 1, height: 1, format: "rgba16Unorm",
                                  costMs: Double(100 - i))
        }
        let before = try await store.totalBytes()
        XCTAssertEqual(before, 24)

        try await store.setCapBytes(8)
        let after = try await store.totalBytes()
        XCTAssertEqual(after, 8)
        let cap = await store.capBytes
        XCTAssertEqual(cap, 8)
    }

    /// The launch case: a store reopened against a lower cap than the one its
    /// contents were written under. Nothing writes at launch, so without the
    /// explicit trim the cache stays over its limit until the next cached
    /// render — which on a machine that is only ever opened and closed is
    /// never. Written over a *reopened* root rather than a fresh one so it is
    /// the real sequence and not a rearrangement of it.
    func testTrimToCapEvictsAStoreReopenedUnderALowerCap() async throws {
        let root = root()
        do {
            let generous = try DiskCacheStore(root: root, capBytes: 1_000)
            for (i, name) in ["a", "b", "c"].enumerated() {
                try await generous.store(key: key(name), data: Data(repeating: UInt8(i), count: 8),
                                         width: 1, height: 1, format: "rgba16Unorm",
                                         costMs: Double(100 - i))
            }
            let held = try await generous.totalBytes()
            XCTAssertEqual(held, 24)
        }

        let reopened = try DiskCacheStore(root: root, capBytes: 8)
        // The gap this test pins: construction alone evicts nothing.
        let beforeTrim = try await reopened.totalBytes()
        XCTAssertEqual(beforeTrim, 24,
                       "if construction already evicted, the assertion below cannot fail and proves nothing")
        try await reopened.trimToCap()
        let afterTrim = try await reopened.totalBytes()
        XCTAssertEqual(afterTrim, 8)
    }

    /// Raising it evicts nothing — the other direction has to be free, since
    /// the Settings stepper sends one call per press.
    func testRaisingTheCapKeepsEverything() async throws {
        let store = try DiskCacheStore(root: root(), capBytes: 16)
        try await store.store(key: key("a"), data: Data(repeating: 1, count: 8),
                              width: 1, height: 1, format: "rgba16Unorm", costMs: 10)
        try await store.setCapBytes(32)
        let total = try await store.totalBytes()
        XCTAssertEqual(total, 8)
    }

    /// "Empty cache now" takes the index rows and the files both, and leaves a
    /// store that still works afterwards.
    func testClearAllRemovesEveryEntryAndItsFile() async throws {
        let root = root()
        let store = try DiskCacheStore(root: root)
        try await store.store(key: key("a"), data: Data(repeating: 1, count: 8),
                              width: 1, height: 1, format: "rgba16Unorm", costMs: 10)
        try await store.store(key: key("b"), data: Data(repeating: 2, count: 8),
                              width: 1, height: 1, format: "rgba16Unorm", costMs: 10)

        try await store.clearAll()
        let total = try await store.totalBytes()
        XCTAssertEqual(total, 0)
        let gone = try await store.load(key("a"))
        XCTAssertNil(gone)

        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        var binaries = 0
        while let file = files?.nextObject() as? URL {
            if file.pathExtension == "bin" { binaries += 1 }
        }
        XCTAssertEqual(binaries, 0)

        // Still usable: the directory and the index survived.
        try await store.store(key: key("c"), data: Data(repeating: 3, count: 8),
                              width: 1, height: 1, format: "rgba16Unorm", costMs: 10)
        let again = try await store.load(key("c"))
        XCTAssertNotNil(again)
    }

    func testGarbageCollectionDropsAFileWithoutAnIndexRow() async throws {
        let root = root()
        let store = try DiskCacheStore(root: root)
        let orphanDir = root.appending(path: "aa")
        try FileManager.default.createDirectory(at: orphanDir, withIntermediateDirectories: true)
        let orphan = orphanDir.appending(path: "orphan.bin")
        try Data([1, 2, 3]).write(to: orphan)
        let temporary = orphanDir.appending(path: "unfinished.tmp")
        try Data([4, 5, 6]).write(to: temporary)

        try await store.garbageCollect()
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    }

    func testGarbageCollectionOnlyReclaimsAbandonedHiddenWrites() async throws {
        let root = root()
        let store = try DiskCacheStore(root: root)
        let folder = root.appending(path: "aa")
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let digest = String(repeating: "a", count: 64)
        func staging() -> URL {
            folder.appending(path: ".\(digest).bin.\(UUID().uuidString).tmp")
        }
        let stale = staging(), recent = staging(), directory = staging()
        let unrelated = folder.appending(path: ".other.tmp")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([1]).write(to: directory.appending(path: "keep.bin"))
        try Data([2]).write(to: recent)
        for file in [stale, unrelated] {
            try Data([3]).write(to: file)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -172_800)],
                                 ofItemAtPath: file.path)
        }
        try await store.garbageCollect()
        XCTAssertFalse(fm.fileExists(atPath: stale.path))
        for file in [recent, unrelated, directory.appending(path: "keep.bin")] {
            XCTAssertTrue(fm.fileExists(atPath: file.path))
        }
    }
}

extension DiskCacheStoreTests {
    func testCacheMigrationPreservesIndexedBytesAfterCollection() async throws {
        let paths = FrameMatterPaths(library: root())
        let key = key("migrated")
        let data = Data((0..<8).map(UInt8.init))
        do {
            let old = try DiskCacheStore(root: paths.legacyCache.appending(path: "store"))
            try await old.store(key: key, data: data, width: 1, height: 1, format: "rgba16Unorm", costMs: 2)
        }
        try paths.migrate()
        let new = try DiskCacheStore(root: paths.cache.appending(path: "store"))
        try await new.garbageCollect()
        let loaded = try await new.load(key)
        XCTAssertEqual(loaded?.data, data)
        try paths.migrate()
        let reopened = try DiskCacheStore(root: paths.cache.appending(path: "store"))
        let second = try await reopened.load(key)
        XCTAssertEqual(second?.hits, 2)
    }

    func testMigratesSidecarsPairKeysOrderAndLogsOnce() throws {
        let paths = FrameMatterPaths(library: root())
        let fm = FileManager.default
        let old = paths.legacySupport.appending(path: "Sidecars")
        let new = paths.support.appending(path: "Sidecars")
        let pair = old.appending(path: "Pairs/a.spektrapair")
        let target = new.appending(path: "Pairs/a.spektrapair")
        try HalfFramePair(folder: paths.library.path).save(to: pair)
        var edit = Sidecar.newPhoto
        edit.adjustments.exposure = 1
        try edit.save(for: pair, destination: old.appending(path: Sidecar.key(for: pair)))
        let file = paths.library.appending(path: "a.jpg")
        try edit.save(for: file, destination: old.appending(path: Sidecar.key(for: file)))
        func put(_ url: URL, _ text: String) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try put(old.appending(path: "Order/a.order.json"), "saved-order")
        try put(paths.legacyLogs.appending(path: "spektralab-1.jsonl"), "old log")
        try put(paths.legacyLogs.appending(path: "other.txt"), "unrelated")
        try put(paths.legacySupport.appending(path: "export-recipes.json"), "old recipes")
        try put(paths.support.appending(path: "export-recipes.json"), "new recipes")
        try paths.migrate()
        XCTAssertEqual(try Data(contentsOf: paths.support.appending(path: "export-recipes.json")), Data("new recipes".utf8))
        XCTAssertEqual(try Data(contentsOf: new.appending(path: "Order/a.order.json")), Data("saved-order".utf8))
        XCTAssertEqual(LogCleanup.logFiles(in: paths.logs).map(\.lastPathComponent), ["FrameMatter-1.jsonl"])
        XCTAssertFalse(fm.fileExists(atPath: paths.logs.appending(path: "other.txt").path))
        XCTAssertNotNil(HalfFramePair.load(target))
        let moved = try JSONDecoder().decode(Sidecar.self, from: Data(contentsOf: new.appending(path: Sidecar.key(for: target))))
        XCTAssertEqual(moved.adjustments.exposure, 1)
        XCTAssertEqual(moved.source?.path, target.standardizedFileURL.path)
        let setting = new.appending(path: Sidecar.key(for: file))
        XCTAssertTrue(fm.contentsEqual(atPath: setting.path, andPath: old.appending(path: Sidecar.key(for: file)).path))
        try fm.removeItem(at: setting)
        try paths.migrate()
        XCTAssertFalse(fm.fileExists(atPath: setting.path))
    }

    @MainActor func testCustomLogDestinationIsPreserved() throws {
        let suite = "FrameMatter-logs-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(FrameMatterPaths.current.legacyLogs.path, forKey: "diag.logDirectory")
        XCTAssertEqual(Diagnostics(defaults: defaults).logDirectory.path, FrameMatterPaths.current.logs.path)
        defaults.set("/tmp/custom-diagnostics", forKey: "diag.logDirectory")
        XCTAssertEqual(Diagnostics(defaults: defaults).logDirectory.path, "/tmp/custom-diagnostics")
        XCTAssertEqual(LogCleanup.sessionPrefix, "FrameMatter-")
        XCTAssertTrue(ExportRecipeStore.url.path.hasSuffix("/FrameMatter/export-recipes.json"))
    }
}

extension DiskCacheStoreTests {
    func testMigrationProgressAndRetryKeepFinishedFiles() throws {
        let fm = FileManager.default
        let paths = FrameMatterPaths(library: root())
        let from = paths.legacySupport.appending(path: "Sidecars")
        let to = paths.support.appending(path: "Sidecars")
        try fm.createDirectory(at: from, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.support, withIntermediateDirectories: true)
        try Data("recipe".utf8).write(to: paths.legacySupport.appending(path: "export-recipes.json"))
        for i in 1...3 {
            try Data("edit".utf8).write(to: from.appending(path: "\(i).spektra.json"))
        }
        // A file blocking creation of the directory is a recoverable user error.
        try Data().write(to: to)
        var events: [MigrationProgress] = []
        XCTAssertThrowsError(try paths.migrate { events.append($0) })
        XCTAssertEqual(events.last?.stage, .edits)
        XCTAssertEqual(events.last?.completed, 1)
        try fm.removeItem(at: to)
        let recipe = paths.support.appending(path: "export-recipes.json")
        try Data("keep".utf8).write(to: recipe)
        events = []
        try paths.migrate { events.append($0) }
        XCTAssertEqual(events.first?.stage, .checking)
        XCTAssertEqual(events.filter { $0.stage == .edits }.map(\.completed), [0, 1, 2])
        XCTAssertEqual(events.last?.completed, events.last?.total)
        XCTAssertEqual(try Data(contentsOf: recipe), Data("keep".utf8))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: to.path).count, 3)
        try paths.migrate { _ in XCTFail("Completed migrations should not run again") }
    }

    func testFreshInstallDoesNotShowMigration() throws {
        let paths = FrameMatterPaths(library: root())
        try paths.migrate { _ in XCTFail("No previous data") }
    }
}

extension DiskCacheStoreTests {
    func testPresetBudgetAdaptsWithinUserCeiling() {
        XCTAssertEqual(PresetCardDisk.defaultGB, 2)
        XCTAssertEqual(PresetCardDisk.budget(limit: 0, available: nil, used: 0), 1_000_000_000)
        XCTAssertEqual(PresetCardDisk.budget(limit: 12, available: nil, used: 0), 10_000_000_000)
        XCTAssertEqual(PresetCardDisk.budget(limit: 2, available: 9_000_000_000, used: 1_000_000_000), 1_000_000_000)
        XCTAssertEqual(PresetCardDisk.budget(limit: 2, available: 30_000_000_000, used: 0), 2_000_000_000)
    }

    func testPresetCardReopensLosslesslyAndRejectsCorruption() async throws {
        let folder = root()
        let bytes = Data((0..<(360 * 270 * 8)).map { UInt8(truncatingIfNeeded: $0) })
        let image = try XCTUnwrap(CGImage(width: 360, height: 270, bitsPerComponent: 16, bitsPerPixel: 64,
            bytesPerRow: 360 * 8, space: ImageDecoder.workingSpace ?? ImageDecoder.displayP3,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
            provider: CGDataProvider(data: bytes as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        await PresetCardDisk(root: folder).save(image, for: "original")
        let reopened = PresetCardDisk(root: folder)
        let hit = await reopened.load("original")
        XCTAssertEqual(hit?.bitsPerComponent, 16)
        XCTAssertEqual(hit?.colorSpace, image.colorSpace)
        XCTAssertEqual(hit?.bitmapInfo, image.bitmapInfo)
        XCTAssertEqual(hit?.dataProvider?.data as Data?, bytes)
        let miss = await reopened.load("changed")
        XCTAssertNil(miss)
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)!
        let file = try XCTUnwrap((files.allObjects as? [URL])?.first { $0.pathExtension == "bin" })
        var damaged = try Data(contentsOf: file)
        damaged[damaged.count - 1] ^= 1
        try damaged.write(to: file)
        let corrupt = await reopened.load("original")
        XCTAssertNil(corrupt)
        await reopened.save(image, for: "original")
        let cleared = try await reopened.clear()
        XCTAssertEqual(cleared, UInt64(bytes.count))
        let empty = await reopened.load("original")
        XCTAssertNil(empty)
    }
}
