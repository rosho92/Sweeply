import Foundation
import AppKit

/// One kind of clutter Sweeply can clean, e.g. "App caches".
struct CleanCategory: Identifiable {
    enum Action { case delete, moveToTrash }

    let id: String
    let title: String
    let detail: String
    let action: Action
    var items: [URL] = []
    var bytes: Int64 = 0
    var blockedByPrivacy = false
    var selected: Bool
}

@MainActor
final class DiskCleaner: ObservableObject {
    @Published var categories: [CleanCategory] = []
    @Published var isScanning = false
    @Published var isCleaning = false
    @Published var lastResult: String?

    // Settings. Downloads is off by default because it holds personal files.
    @Published var includeDownloads = false
    @Published var downloadDays = 90
    @Published var logDays = 7

    private let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL

    /// Caches never touched: iCloud, keychain and account sync data, plus all
    /// com.apple.* caches (macOS manages those itself).
    private let protectedCacheNames: Set<String> = [
        "com.apple.bird", "com.apple.CloudKit", "CloudKit", "com.apple.cloudd",
        "com.apple.HomeKit", "com.apple.homed", "FamilyCircle", "com.apple.akd",
    ]

    private var lastScan: Date?

    /// Caches, old logs and developer leftovers (everything except Trash and Downloads).
    var junkBytes: Int64 {
        categories.filter { !["trash", "downloads"].contains($0.id) }.reduce(0) { $0 + $1.bytes }
    }
    var trashBytes: Int64 { categories.first { $0.id == "trash" }?.bytes ?? 0 }
    var trashBlocked: Bool { categories.first { $0.id == "trash" }?.blockedByPrivacy ?? false }
    var hasScanned: Bool { lastScan != nil }

    /// Rescans when the panel opens, at most once a minute.
    func scanIfStale() {
        if let last = lastScan, Date().timeIntervalSince(last) < 60 { return }
        scan()
    }

    var selectedBytes: Int64 {
        categories.filter { $0.selected && !$0.items.isEmpty }.reduce(0) { $0 + $1.bytes }
    }

    // MARK: Scanning

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        let home = self.home
        let protected = protectedCacheNames
        let includeDownloads = self.includeDownloads
        let downloadDays = self.downloadDays
        let logDays = self.logDays

        Task.detached(priority: .userInitiated) {
            let result = FileScanner(home: home, protectedCaches: protected)
                .scanAll(includeDownloads: includeDownloads, downloadDays: downloadDays, logDays: logDays)
            await MainActor.run {
                self.categories = result
                self.isScanning = false
                self.lastScan = Date()
            }
        }
    }

    // MARK: Cleaning

    func cleanSelected() {
        let chosen = categories.filter { $0.selected && !$0.items.isEmpty }
        guard !chosen.isEmpty, !isCleaning else { return }

        let alert = NSAlert()
        alert.messageText = "Clean \(formatBytes(selectedBytes))?"
        alert.informativeText = chosen.map { cat in
            let verb = cat.action == .moveToTrash ? "move to Trash" : "delete"
            return "• \(cat.title): \(verb) \(cat.items.count) items (\(formatBytes(cat.bytes)))"
        }.joined(separator: "\n") + "\n\nQuit browsers and other big apps first so their caches aren't in use."
        alert.addButton(withTitle: "Clean")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        isCleaning = true
        let home = self.home
        Task.detached(priority: .userInitiated) {
            var freed: Int64 = 0, trashed: Int64 = 0, skipped = 0
            let fm = FileManager.default
            for cat in chosen {
                for url in cat.items {
                    guard FileScanner.isSafe(url, home: home) else { skipped += 1; continue }
                    let size = FileScanner.allocatedSize(of: url)
                    do {
                        if cat.action == .moveToTrash {
                            try fm.trashItem(at: url, resultingItemURL: nil)
                            trashed += size
                        } else {
                            try fm.removeItem(at: url)   // removes symlinks themselves, never their targets
                            freed += size
                        }
                    } catch {
                        skipped += 1                       // in use, locked or protected
                    }
                }
            }
            var msg = "Freed \(formatBytes(freed))."
            if trashed > 0 { msg += " Moved \(formatBytes(trashed)) to the Trash." }
            if skipped > 0 { msg += " \(skipped) items were in use and left alone." }
            let summary = msg
            await MainActor.run {
                self.isCleaning = false
                self.lastResult = summary
                self.lastScan = nil
                self.scan()
            }
        }
    }

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// File-system work, kept off the main thread.
struct FileScanner {
    let home: URL
    let protectedCaches: Set<String>
    private var fm: FileManager { .default }

    /// Only these folders (inside the home folder) may ever be cleaned.
    static func allowedRoots(home: URL) -> [String] {
        [
            "Library/Caches", "Library/Logs", ".Trash", "Downloads",
            "Library/Developer/Xcode/DerivedData", "Library/Developer/CoreSimulator/Caches",
            ".npm/_cacache",
        ].map { home.appendingPathComponent($0).path + "/" }
    }

    static func isSafe(_ url: URL, home: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if path.contains("/../") { return false }
        return allowedRoots(home: home).contains { root in
            path.hasPrefix(root) && path.count > root.count
        }
    }

    func scanAll(includeDownloads: Bool, downloadDays: Int, logDays: Int) -> [CleanCategory] {
        var cats: [CleanCategory] = []

        cats.append(fill(CleanCategory(id: "caches", title: "App caches",
                                       detail: "Apps rebuild these. Apple and iCloud caches are skipped.",
                                       action: .delete, selected: true),
                         dir: "Library/Caches") { url in
            let name = url.lastPathComponent
            return !protectedCaches.contains(name) && !name.hasPrefix("com.apple.") && !name.hasPrefix("Apple")
        })

        let logCutoff = Date().addingTimeInterval(-Double(logDays) * 86_400)
        cats.append(fillFiles(CleanCategory(id: "logs", title: "Logs older than \(logDays) days",
                                            detail: "App logs and crash reports.",
                                            action: .delete, selected: true),
                              dir: "Library/Logs", olderThan: logCutoff))

        cats.append(fill(CleanCategory(id: "trash", title: "Trash",
                                       detail: "Empties your Trash.", action: .delete, selected: true),
                         dir: ".Trash") { _ in true })

        cats.append(fill(CleanCategory(id: "xcode", title: "Xcode build data",
                                       detail: "DerivedData; Xcode rebuilds it.", action: .delete, selected: true),
                         dir: "Library/Developer/Xcode/DerivedData") { _ in true })
        cats.append(fill(CleanCategory(id: "sim", title: "Simulator caches",
                                       detail: "iOS Simulator caches.", action: .delete, selected: true),
                         dir: "Library/Developer/CoreSimulator/Caches") { _ in true })
        cats.append(fill(CleanCategory(id: "npm", title: "npm download cache",
                                       detail: "npm re-downloads as needed.", action: .delete, selected: true),
                         dir: ".npm/_cacache") { _ in true })

        if includeDownloads {
            let cutoff = Date().addingTimeInterval(-Double(downloadDays) * 86_400)
            cats.append(fill(CleanCategory(id: "downloads", title: "Downloads untouched \(downloadDays)+ days",
                                           detail: "Moved to the Trash, not deleted.",
                                           action: .moveToTrash, selected: false),
                             dir: "Downloads") { url in
                let name = url.lastPathComponent
                guard name != ".DS_Store", name != ".localized" else { return false }
                return (modified(url) ?? Date()) < cutoff
            })
        }
        return cats
    }

    /// Top-level entries of a folder that pass `include`.
    private func fill(_ cat: CleanCategory, dir: String, include: (URL) -> Bool) -> CleanCategory {
        var cat = cat
        let folder = home.appendingPathComponent(dir)
        guard fm.fileExists(atPath: folder.path) else { return cat }
        do {
            let children = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [])
            for url in children where include(url) {
                cat.items.append(url)
                cat.bytes += FileScanner.allocatedSize(of: url)
            }
        } catch {
            cat.blockedByPrivacy = true   // usually macOS privacy (needs Full Disk Access)
            cat.selected = false
        }
        return cat
    }

    /// Individual files anywhere under a folder, older than a date.
    private func fillFiles(_ cat: CleanCategory, dir: String, olderThan cutoff: Date) -> CleanCategory {
        var cat = cat
        let folder = home.appendingPathComponent(dir)
        guard fm.fileExists(atPath: folder.path) else { return cat }
        guard (try? fm.contentsOfDirectory(atPath: folder.path)) != nil else {
            cat.blockedByPrivacy = true; cat.selected = false; return cat
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .totalFileAllocatedSizeKey]
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: keys) else { return cat }
        for case let url as URL in walker {
            guard let v = try? url.resourceValues(forKeys: Set(keys)),
                  v.isRegularFile == true,
                  let date = v.contentModificationDate, date < cutoff else { continue }
            cat.items.append(url)
            cat.bytes += Int64(v.totalFileAllocatedSize ?? 0)
        }
        return cat
    }

    private func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// Disk space used by a file or folder (does not follow symlinks).
    static func allocatedSize(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey]
        guard let v = try? url.resourceValues(forKeys: keys) else { return 0 }
        if v.isSymbolicLink == true { return 0 }
        if v.isDirectory != true { return Int64(v.totalFileAllocatedSize ?? 0) }
        var total: Int64 = 0
        if let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) {
            for case let child as URL in walker {
                if let cv = try? child.resourceValues(forKeys: keys), cv.isSymbolicLink != true {
                    total += Int64(cv.totalFileAllocatedSize ?? 0)
                }
            }
        }
        return total
    }
}
