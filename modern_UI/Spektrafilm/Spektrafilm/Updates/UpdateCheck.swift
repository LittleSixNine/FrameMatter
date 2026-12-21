// SPDX-FileCopyrightText: 2026 LittleSixNine
// SPDX-License-Identifier: GPL-3.0-or-later
// Applies only to FrameMatter contributions; upstream notices are retained. See COPYRIGHT.txt.

// Read only the public release list. No project data, identifiers or
// local versions are sent. Installation remains a user action.
import Observation
import Foundation

/// One HTTP result, shaped for tests without requiring a URL loading system.
struct UpdateHTTPResponse: Sendable {
    let status: Int
    /// Header keys are lowercased by the live transport so lookups are
    /// case-insensitive, as HTTP requires.
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

protocol UpdateTransport: Sendable {
    func latestRelease(from url: URL) async throws -> UpdateHTTPResponse
}

/// The shipping transport. Ephemeral, five seconds, no cache and no cookies.
struct URLSessionUpdateTransport: UpdateTransport {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    func latestRelease(from url: URL) async throws -> UpdateHTTPResponse {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 5)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // GitHub asks API clients to identify themselves. This is the product
        // name, not a machine identifier and not the app version.
        request.setValue("FrameMatter", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        let headers = http.allHeaderFields.reduce(into: [String: String]()) { result, pair in
            result[String(describing: pair.key).lowercased()] = String(describing: pair.value)
        }
        return UpdateHTTPResponse(status: http.statusCode, headers: headers, body: data)
    }
}

enum UpdateCheck {
    static let releasesURL = URL(
        string: "https://api.github.com/repos/LittleSixNine/FrameMatter/releases?per_page=100")!

    enum Status: Equatable, Sendable {
        case idle
        case checking
        case updateAvailable(Release)
        case upToDate(version: String)
        case failed(reason: String)
    }

    struct Release: Codable, Equatable, Sendable {
        let build: Int
        let notes: String
        let hasInstaller: Bool
        var version: String { "Build \(build)" }
        var page: URL { URL(string: "\(base)/tag/build-\(build)")! }
        var installer: URL {
            URL(string: "\(base)/download/build-\(build)/FrameMatter-Build-\(build)-arm64.dmg")!
        }
        private var base: String { "https://github.com/LittleSixNine/FrameMatter/releases" }
    }

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable { let browser_download_url: String }
        let tag_name: String
        let draft: Bool?
        let prerelease: Bool?
        let body: String?
        let assets: [Asset]?
    }

    fileprivate struct Version: Comparable {
        let build: Int
        var display: String { "Build \(build)" }
        static func < (lhs: Version, rhs: Version) -> Bool { lhs.build < rhs.build }
    }

    /// Production entry point. The version comes from the bundle, never a
    /// literal in this file.
    static func check(currentVersion: String = Diagnostics.bundleInfo.build) async -> Status {
        await check(currentVersion: currentVersion, transport: URLSessionUpdateTransport())
    }

    /// Testable entry point. Every transport failure maps to `.failed`, never
    /// `.upToDate`: a check that learned nothing must not look successful.
    static func check(currentVersion: String, transport: any UpdateTransport) async -> Status {
        do {
            let response = try await transport.latestRelease(from: releasesURL)
            guard (200..<300).contains(response.status) else {
                if response.status == 403, response.header("X-RateLimit-Remaining") == "0" {
                    return .failed(reason: "GitHub's unauthenticated rate limit was reached. Try again later.")
                }
                if response.status == 404 {
                    return .failed(reason: "No published FrameMatter release was found.")
                }
                return .failed(reason: "GitHub returned HTTP \(response.status).")
            }

            guard let list = try? JSONDecoder().decode([GitHubRelease].self, from: response.body) else {
                return .failed(reason: "GitHub's release reply could not be read.")
            }
            let candidates = list.compactMap { item -> Release? in
                guard item.draft != true, item.prerelease != true,
                      let build = version(fromTag: item.tag_name)?.build,
                      item.tag_name == "build-\(build)" else { return nil }
                let expected = Release(build: build, notes: "", hasInstaller: false).installer.absoluteString
                return Release(build: build, notes: String((item.body ?? "").prefix(4000)),
                               hasInstaller: item.assets?.contains { $0.browser_download_url == expected } == true)
            }
            guard let release = candidates.max(by: { $0.build < $1.build }) else {
                return .failed(reason: "No published Mac build found (\(list.first?.tag_name ?? "empty list")).")
            }
            let latest = Version(build: release.build)
            guard let installed = installedVersion(currentVersion) else {
                return .failed(reason: "This build's version '\(currentVersion)' could not be read.")
            }

            return latest > installed
                ? .updateAvailable(release)
                : .upToDate(version: latest.display)
        } catch is CancellationError {
            return .failed(reason: "The check was cancelled.")
        } catch {
            return .failed(reason: failureReason(error))
        }
    }

    private static func version(fromTag tag: String) -> Version? {
        let prefix = "build-"
        guard tag.hasPrefix(prefix) else { return nil }
        return version(fromString: String(tag.dropFirst(prefix.count)))
    }

    fileprivate static func installedVersion(_ text: String) -> Version? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) && Int(part) != nil
        }) else { return nil }
        // Local revisions stay on their parent integer release train.
        return version(fromString: String(parts[0]))
    }

    private static func version(fromString text: String) -> Version? {
        guard !text.isEmpty, text.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
              let build = Int(text), build > 0 else { return nil }
        return Version(build: build)
    }

    private static func failureReason(_ error: Error) -> String {
        guard let urlError = error as? URLError else { return error.localizedDescription }
        switch urlError.code {
        case .timedOut:
            return "GitHub did not answer within five seconds."
        case .notConnectedToInternet:
            return "This Mac appears to be offline."
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return "GitHub could not be reached."
        default:
            return urlError.localizedDescription
        }
    }
}

/// One automatic request per GUI process, shared by all windows.
/// Snoozing and skipping affect reminders, never access to release notes.
@MainActor @Observable
final class AppUpdates {
    static let shared = AppUpdates()
    static let day: TimeInterval = 86_400
    private let defaults: UserDefaults
    private let current: String
    private let transport: any UpdateTransport
    private(set) var status: UpdateCheck.Status = .idle
    private(set) var available: UpdateCheck.Release?
    private(set) var lastSuccess: Date?
    private(set) var checking = false
    private(set) var skipped: Int
    private(set) var snoozed: Int
    private(set) var reminderDate: Date?
    @ObservationIgnored private var reminderTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    var automatic: Bool {
        didSet {
            defaults.set(automatic, forKey: "updates.automatic")
        }
    }

    init(defaults: UserDefaults = .standard, current: String = Diagnostics.bundleInfo.build,
         transport: any UpdateTransport = URLSessionUpdateTransport()) {
        self.defaults = defaults
        self.current = current
        self.transport = transport
        automatic = defaults.object(forKey: "updates.automatic") as? Bool ?? true
        skipped = defaults.integer(forKey: "updates.skip")
        snoozed = defaults.integer(forKey: "updates.snooze")
        reminderDate = defaults.object(forKey: "updates.until") as? Date
        lastSuccess = defaults.object(forKey: "updates.success") as? Date
        if let data = defaults.data(forKey: "updates.offer"),
           let offer = try? JSONDecoder().decode(UpdateCheck.Release.self, from: data),
           let installed = UpdateCheck.installedVersion(current), offer.build > installed.build {
            available = offer
            status = .updateAvailable(offer)
        } else if let latest = defaults.string(forKey: "updates.latest"),
                  defaults.string(forKey: "updates.installed") == current {
            status = .upToDate(version: latest)
        }
    }

    var badge: Bool {
        guard automatic, let offer = available else { return false }
        return offer.build != skipped && offer.build != snoozed
    }

    func remindLater(now: Date = Date()) {
        guard let offer = available else { return }
        snoozed = offer.build
        reminderDate = now.addingTimeInterval(Self.day)
        defaults.set(snoozed, forKey: "updates.snooze")
        defaults.set(reminderDate, forKey: "updates.until")
        scheduleReminder(now: now)
    }

    func skip(_ build: Int) {
        skipped = build
        defaults.set(build, forKey: "updates.skip")
        clearSnooze()
        scheduleReminder()
    }

    private func clearSnooze() {
        snoozed = 0
        reminderDate = nil
        defaults.removeObject(forKey: "updates.until")
        defaults.removeObject(forKey: "updates.snooze")
    }

    // Expiring a reminder only restores the badge. It never contacts GitHub.
    private func scheduleReminder(now: Date = Date()) {
        reminderTask?.cancel()
        guard let date = reminderDate else { return }
        let wait = date.timeIntervalSince(now)
        guard wait > 0 else { clearSnooze(); return }
        reminderTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.clearSnooze()
        }
    }

    func checkOnLaunch(now: Date = Date()) async {
        guard !started else { return }
        started = true
        scheduleReminder(now: now)
        if automatic { await check(manual: false, now: now) }
    }

    func checkManually(now: Date = Date()) async {
        await check(manual: true, now: now)
    }

    private func check(manual: Bool, now: Date) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let result = await UpdateCheck.check(currentVersion: current, transport: transport)
        guard manual || automatic else { return }
        switch result {
        case .failed:
            if manual { status = result }
            return
        case .updateAvailable(let offer):
            available = offer
            defaults.set(try? JSONEncoder().encode(offer), forKey: "updates.offer")
            defaults.removeObject(forKey: "updates.latest")
        case .upToDate(let version):
            available = nil
            defaults.removeObject(forKey: "updates.offer")
            defaults.set(version, forKey: "updates.latest")
        default: return
        }
        status = result
        lastSuccess = now
        defaults.set(now, forKey: "updates.success")
        defaults.set(current, forKey: "updates.installed")
    }
}
