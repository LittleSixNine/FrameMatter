// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

//  UpdateCheckTests.swift — RFC-021's failure paths, and the two success paths.

import XCTest

final class UpdateCheckTests: XCTestCase {
    private struct StubTransport: UpdateTransport {
        let response: UpdateHTTPResponse
        let error: URLError?

        init(status: Int, headers: [String: String] = [:], body: String,
             error: URLError? = nil) {
            response = UpdateHTTPResponse(status: status, headers: headers,
                                          body: Data(body.utf8))
            self.error = error
        }

        init(error: URLError) {
            response = UpdateHTTPResponse(status: 0, headers: [:], body: Data())
            self.error = error
        }

        func latestRelease(from url: URL) async throws -> UpdateHTTPResponse {
            if let error { throw error }
            return response
        }
    }

    private func release(_ tag: String, url: String = "https://github.com/LittleSixNine/FrameMatter/releases/tag/build-4") -> String {
        """
        [{"tag_name":"\(tag)","html_url":"\(url)"}]
        """
    }

    func testTheCheckUsesTheFrameMatterReleaseEndpoint() {
        XCTAssertEqual(
            UpdateCheck.releasesURL.absoluteString,
            "https://api.github.com/repos/LittleSixNine/FrameMatter/releases?per_page=100")
    }

    func testMixedReleasesPickTheHighestStableMacBuild() async {
        let stub = StubTransport(status: 200, body: #"""
        [{"tag_name":"windows-v0.1.1","html_url":"https://github.com/LittleSixNine/FrameMatter/releases/tag/windows-v0.1.1"},
         {"tag_name":"build-11","prerelease":true,"html_url":"https://github.com/LittleSixNine/FrameMatter/releases/tag/build-11"},
         {"tag_name":"build-12","draft":true,"html_url":"https://github.com/LittleSixNine/FrameMatter/releases/tag/build-12"},
         {"tag_name":"build-9","html_url":"https://github.com/LittleSixNine/FrameMatter/releases/tag/build-9"},
         {"tag_name":"build-10","html_url":"https://github.com/LittleSixNine/FrameMatter/releases/tag/build-10"}]
        """#)
        let result = await UpdateCheck.check(currentVersion: "10", transport: stub)
        XCTAssertEqual(result, .upToDate(version: "Build 10"))
    }

    func testANewerBuildIsComparedNumerically() async {
        let stub = StubTransport(status: 200, body: release("build-10"))
        let status = await UpdateCheck.check(currentVersion: "9", transport: stub)
        guard case .updateAvailable(let offer) = status else {
            return XCTFail("expected an update, got \(status)")
        }
        XCTAssertEqual(offer.version, "Build 10")
        XCTAssertFalse(offer.hasInstaller)
        XCTAssertEqual(offer.page.absoluteString,
                       "https://github.com/LittleSixNine/FrameMatter/releases/tag/build-10")
    }

    func testTheLatestReleaseIsReportedAsCurrent() async {
        let stub = StubTransport(status: 200, body: release("build-3"))
        let status = await UpdateCheck.check(currentVersion: "3", transport: stub)
        XCTAssertEqual(status, .upToDate(version: "Build 3"))
    }

    func testAnOlderReleaseDoesNotOfferADowngrade() async {
        let status = await UpdateCheck.check(currentVersion: "10", transport:
            StubTransport(status: 200, body: release("build-9")))
        XCTAssertEqual(status, .upToDate(version: "Build 9"))
    }

    func testLocalRevisionUsesItsParentReleaseBuild() async {
        let old = await UpdateCheck.check(currentVersion: "1.1", transport:
            StubTransport(status: 200, body: release("build-1")))
        XCTAssertEqual(old, .upToDate(version: "Build 1"))
        let next = await UpdateCheck.check(currentVersion: "1.1", transport:
            StubTransport(status: 200, body: release("build-2")))
        guard case .updateAvailable = next else { return XCTFail("expected Build 2, got \(next)") }
        for version in ["1.", "1.bad", "1..1", "1.-1", "1.1.1.1"] {
            let result = await UpdateCheck.check(currentVersion: version, transport:
                StubTransport(status: 200, body: release("build-2")))
            guard case .failed = result else { return XCTFail("accepted invalid local version: \(version)") }
        }
    }

    func testOnlyPositiveIntegerReleaseTagsAreAccepted() async {
        for tag in ["build-0", "build--1", "build-1.2", "build-+2", "build-2beta", "build- 2"] {
            let status = await UpdateCheck.check(currentVersion: "1", transport:
                StubTransport(status: 200, body: release(tag)))
            guard case .failed = status else { return XCTFail("accepted invalid tag: \(tag)") }
        }
    }

    func testARateLimitNeverLooksLikeUpToDate() async {
        let stub = StubTransport(status: 403, headers: ["x-ratelimit-remaining": "0"],
                                 body: #"{"message":"API rate limit exceeded"}"#)
        let status = await UpdateCheck.check(currentVersion: "3", transport: stub)
        guard case .failed(let reason) = status else {
            return XCTFail("a rate limit became \(status)")
        }
        XCTAssertTrue(reason.localizedCaseInsensitiveContains("rate limit"), reason)
    }

    func testAnUnparseableTagNeverLooksLikeUpToDate() async {
        let stub = StubTransport(status: 200, body: release("build-next"))
        let status = await UpdateCheck.check(currentVersion: "3", transport: stub)
        guard case .failed(let reason) = status else {
            return XCTFail("an unparseable tag became \(status)")
        }
        XCTAssertTrue(reason.contains("build-next"), reason)
    }

    func testNoReleaseNeverLooksLikeUpToDate() async {
        let stub = StubTransport(status: 404, body: #"{"message":"Not Found"}"#)
        let status = await UpdateCheck.check(currentVersion: "3", transport: stub)
        guard case .failed(let reason) = status else {
            return XCTFail("a missing release became \(status)")
        }
        XCTAssertTrue(reason.localizedCaseInsensitiveContains("no published"), reason)
    }

    func testANetworkFailureNeverLooksLikeUpToDate() async {
        let stub = StubTransport(error: URLError(.notConnectedToInternet))
        let status = await UpdateCheck.check(currentVersion: "3", transport: stub)
        guard case .failed(let reason) = status else {
            return XCTFail("an offline Mac became \(status)")
        }
        XCTAssertTrue(reason.localizedCaseInsensitiveContains("offline"), reason)
    }

    func testATimeoutNeverLooksLikeUpToDate() async {
        let stub = StubTransport(error: URLError(.timedOut))
        let status = await UpdateCheck.check(currentVersion: "3", transport: stub)
        guard case .failed(let reason) = status else {
            return XCTFail("a timeout became \(status)")
        }
        XCTAssertTrue(reason.localizedCaseInsensitiveContains("five seconds"), reason)
    }
    @MainActor
    func testRelaunchChecksImmediatelyWhileReminderStaysPaused() async throws {
        let suite = "update-check-\(UUID())"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let app = AppUpdates(defaults: store, current: "4", transport: StubTransport(status: 200, body: release("build-5")))
        XCTAssertTrue(app.automatic)
        await app.checkOnLaunch(now: time)
        XCTAssertTrue(app.badge)
        app.remindLater(now: time)
        let next = AppUpdates(defaults: store, current: "4", transport: StubTransport(status: 200, body: release("build-5")))
        XCTAssertFalse(next.badge)
        await next.checkOnLaunch(now: time.addingTimeInterval(1))
        XCTAssertEqual(next.lastSuccess, time.addingTimeInterval(1))
        XCTAssertFalse(next.badge)
        await next.checkOnLaunch(now: time.addingTimeInterval(86400))
        XCTAssertEqual(next.lastSuccess, time.addingTimeInterval(1))
        let tomorrow = AppUpdates(defaults: store, current: "4", transport: StubTransport(status: 200, body: release("build-5")))
        await tomorrow.checkOnLaunch(now: time.addingTimeInterval(86400))
        XCTAssertTrue(tomorrow.badge)
        tomorrow.skip(5)
        let newer = AppUpdates(defaults: store, current: "4", transport: StubTransport(status: 200, body: release("build-6")))
        XCTAssertFalse(newer.badge)
        newer.automatic = false
        await newer.checkOnLaunch(now: time.addingTimeInterval(172800))
        XCTAssertEqual(newer.available?.build, 5)
        await newer.checkManually(now: time.addingTimeInterval(172801))
        XCTAssertEqual(newer.available?.build, 6)
        XCTAssertFalse(newer.badge)
        newer.automatic = true
        XCTAssertTrue(newer.badge)
        XCTAssertFalse(AppUpdates(defaults: store, current: "6").badge)
    }

    @MainActor
    func testAutomaticFailureIsQuietAndKeepsKnownRelease() async throws {
        let suite = "update-check-\(UUID())"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let now = Date()
        let offer = StubTransport(status: 200, body: #"""
        [{"tag_name":"build-5","body":"New tools","assets":[
        {"browser_download_url":"https://github.com/LittleSixNine/FrameMatter/releases/download/build-5/FrameMatter-Build-5-arm64.dmg"}]}]
        """#)
        let first = AppUpdates(defaults: store, current: "4", transport: offer)
        await first.checkManually(now: now)
        XCTAssertEqual(first.available?.notes, "New tools")
        XCTAssertEqual(first.available?.hasInstaller, true)
        let offline = AppUpdates(defaults: store, current: "4", transport: StubTransport(error: URLError(.timedOut)))
        await offline.checkOnLaunch(now: now.addingTimeInterval(86400))
        XCTAssertEqual(first.status, offline.status)
        XCTAssertEqual(offline.lastSuccess, now)
        await offline.checkManually()
        guard case .failed = offline.status else { return XCTFail("Expected a visible manual failure") }
        XCTAssertTrue(offline.badge)
    }

    func testForeignURLDoesNotBecomeAnInstaller() async {
        let stub = StubTransport(status: 200, body: #"""
        [{"tag_name":"build-8","assets":[{"browser_download_url":"https://example.org/FrameMatter-Build-8-arm64.dmg"}]}]
        """#)
        let status = await UpdateCheck.check(currentVersion: "4", transport: stub)
        guard case .updateAvailable(let offer) = status else { return XCTFail("Missing release") }
        XCTAssertFalse(offer.hasInstaller)
    }
}
