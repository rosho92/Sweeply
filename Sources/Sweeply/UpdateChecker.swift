import Foundation
import AppKit

/// Asks GitHub once a day whether a newer Sweeply has been released. This is the
/// only internet connection Sweeply makes. It only reads the public release
/// page's version number: it sends nothing about this Mac, and it never
/// downloads or installs anything itself.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    /// The newer version, such as "0.5", or nil when this copy is up to date.
    @Published private(set) var newVersion: String?
    @Published private(set) var isChecking = false
    @Published private(set) var isAutomatic: Bool

    static let downloadPage = URL(string: "https://github.com/rosho92/Sweeply/releases/latest")!
    private static let latestRelease = URL(string: "https://api.github.com/repos/rosho92/Sweeply/releases/latest")!

    private static let automaticKey = "checksForUpdates"
    private static let lastCheckKey = "lastUpdateCheck"
    private static let latestKey = "latestKnownVersion"
    private static let day: TimeInterval = 24 * 60 * 60

    private let defaults = UserDefaults.standard
    private var timer: Timer?

    /// Nil when run outside the app bundle, where there is no version to compare.
    private let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String

    private init() {
        isAutomatic = defaults.object(forKey: Self.automaticKey) as? Bool ?? true
        // Remember an update found before the last quit, until it's installed.
        if let latest = defaults.string(forKey: Self.latestKey) { note(latest) }
    }

    /// Call once at launch. Looks every hour whether a day has passed, which
    /// also catches up after the Mac has been asleep or offline.
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { _ in
            Task { @MainActor in await UpdateChecker.shared.checkIfDue() }
        }
        Task { await checkIfDue() }
    }

    func setAutomatic(_ on: Bool) {
        isAutomatic = on
        defaults.set(on, forKey: Self.automaticKey)
        if on { Task { await checkIfDue() } }
    }

    func openDownloadPage() {
        NSWorkspace.shared.open(Self.downloadPage)
    }

    /// The gear menu's "Check for Updates…": always checks, and says what it found.
    func checkNow() {
        guard !isChecking else { return }
        Task {
            let succeeded = await check()
            showResult(succeeded: succeeded)
        }
    }

    private func checkIfDue() async {
        guard isAutomatic, !isChecking else { return }
        if let last = defaults.object(forKey: Self.lastCheckKey) as? Date {
            let elapsed = Date().timeIntervalSince(last)
            // A negative gap means the clock was moved back; check again.
            if elapsed >= 0 && elapsed < Self.day { return }
        }
        _ = await check()   // stay quiet on failure; the next hourly look retries
    }

    private struct Release: Decodable {
        let tag_name: String
    }

    /// Returns false if GitHub couldn't be reached or gave an unusable answer.
    private func check() async -> Bool {
        guard currentVersion != nil else { return false }
        isChecking = true
        defer { isChecking = false }

        var request = URLRequest(url: Self.latestRelease, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Sweeply", forHTTPHeaderField: "User-Agent")   // GitHub requires one

        // Ephemeral: no cookies or cache are kept.
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let release = try? JSONDecoder().decode(Release.self, from: data),
              Self.numbers(release.tag_name) != nil
        else { return false }

        defaults.set(Date(), forKey: Self.lastCheckKey)
        defaults.set(release.tag_name, forKey: Self.latestKey)
        note(release.tag_name)
        return true
    }

    private func note(_ latest: String) {
        guard let currentVersion, Self.isNewer(latest, than: currentVersion) else {
            newVersion = nil
            return
        }
        newVersion = Self.numbers(latest)?.map(String.init).joined(separator: ".")
    }

    private func showResult(succeeded: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        if !succeeded {
            alert.messageText = "Couldn't check for updates"
            alert.informativeText = "Sweeply couldn't get an answer from GitHub. Check your internet connection and try again."
            alert.runModal()
        } else if let newVersion {
            alert.messageText = "Sweeply \(newVersion) is available"
            alert.informativeText = "You have \(currentVersion ?? "an older version"). To update, download the new version, quit Sweeply, and replace the copy in Applications."
            alert.addButton(withTitle: "Open Download Page")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn { openDownloadPage() }
        } else {
            alert.messageText = "Sweeply is up to date"
            alert.informativeText = "You have version \(currentVersion ?? "")."
            alert.runModal()
        }
    }

    // MARK: comparing versions

    /// "v0.10.1" -> [0, 10, 1]; nil if it isn't a plain dotted version.
    nonisolated static func numbers(_ version: String) -> [Int]? {
        let text = version.hasPrefix("v") ? version.dropFirst() : Substring(version)
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !parts.contains(where: { $0 == nil || $0! < 0 }) else { return nil }
        return parts.compactMap { $0 }
    }

    /// Compares number by number, so 0.10 is newer than 0.9 and 1.0 equals 1.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        guard let a = numbers(a), let b = numbers(b) else { return false }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
