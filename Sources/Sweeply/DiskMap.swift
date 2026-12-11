import SwiftUI
import AppKit

// MARK: - Model

/// One folder or file in the disk map. Small items are grouped into "Other".
final class DiskNode: Identifiable {
    let id = UUID()
    let name: String
    let url: URL?
    let isDirectory: Bool
    let isOther: Bool
    var size: Int64
    var children: [DiskNode] = []
    weak var parent: DiskNode?
    /// Set on slices that can't be acted on, to explain why (e.g. space macOS keeps hidden).
    var note: String?
    /// True when macOS wouldn't let Sweeply list this folder.
    var unreadable = false
    /// Part of the "System & hidden space" slice: drawn hatched and locked.
    var isHidden = false

    init(name: String, url: URL?, isDirectory: Bool, size: Int64 = 0, isOther: Bool = false) {
        self.name = name; self.url = url; self.isDirectory = isDirectory
        self.size = size; self.isOther = isOther
    }

    var canOpen: Bool { isDirectory && !children.isEmpty }
}

/// A coloured slice of the sunburst.
struct Segment: Identifiable {
    var id: UUID { node.id }
    let node: DiskNode
    let depth: Int          // 1 = innermost ring
    let start: Double       // radians, 0 = 12 o'clock, clockwise
    let end: Double
    let color: Color
}

/// What the disk map is looking at.
enum MapScope: Equatable {
    case disk, home, folder
}

/// Full Disk Access is the macOS privacy switch that lets an app read other
/// apps' data (Mail, Messages, Safari, other users' caches…). Sweeply can't
/// turn it on itself; it can only notice it's off and open the right page.
enum FullDiskAccess {
    /// Tries to read places macOS only opens to apps with Full Disk Access.
    /// Granted if any of them can be read; not granted only if every one that
    /// exists is refused. Never triggers a permission prompt.
    static func isGranted() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let probes = [
            home + "/Library/Safari",
            home + "/Library/Mail",
            home + "/Library/Messages",
            home + "/Library/Application Support/com.apple.TCC/TCC.db",
            "/Library/Application Support/com.apple.TCC/TCC.db",
        ]
        var refused = false
        for path in probes {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil { return true }
            } else {
                let fd = open(path, O_RDONLY)
                if fd >= 0 { close(fd); return true }
            }
            refused = true
        }
        return !refused   // nothing to test against: assume it's fine
    }

    static func openSettings() {
        let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        if let url = URL(string: pane) { NSWorkspace.shared.open(url) }
    }
}

@MainActor
final class DiskMap: ObservableObject {
    @Published private(set) var root: DiskNode?
    @Published private(set) var focus: DiskNode?
    @Published private(set) var segments: [Segment] = []
    @Published var hovered: DiskNode?
    @Published private(set) var isScanning = false
    @Published private(set) var scannedCount = 0
    @Published private(set) var scanningPath = ""
    @Published private(set) var scope: MapScope = .disk
    @Published private(set) var rootURL = URL(fileURLWithPath: "/")
    @Published private(set) var message: (text: String, ok: Bool)?
    @Published private(set) var hasFullDiskAccess = FullDiskAccess.isGranted()
    /// Folders macOS wouldn't let Sweeply list in the last scan.
    @Published private(set) var unreadableCount = 0
    /// Snapshots, swap and purgeable figures from the last whole-disk scan.
    @Published private(set) var hiddenInfo: HiddenSpaceInfo?
    /// When the map on screen was made. Nil until there is one.
    @Published private(set) var lastScanned: Date?
    /// Items the previous scan looked at, so a refresh can show how far along it is.
    @Published private(set) var expectedCount = 0

    nonisolated static let ringCount = 5
    private var task: Task<Void, Never>?
    /// Bumped by every scan or load, so results from one that was replaced are dropped.
    private var scanID = 0
    /// Items moved to the Trash while a refresh was running, so the refreshed
    /// map doesn't bring them back.
    private var trashedDuringScan: [String] = []

    /// True while a fresh scan runs behind a map that's already on screen.
    var isRefreshing: Bool { isScanning && root != nil }

    /// The name shown for the scanned root, e.g. "Macintosh HD" for the whole disk.
    var rootName: String { Self.displayName(for: rootURL) }

    nonisolated static func displayName(for url: URL) -> String {
        if url.path == "/" {
            return (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName ?? "Macintosh HD"
        }
        return url.lastPathComponent
    }

    /// Called each time the Drive Diver window is shown. Puts the last saved
    /// map on screen straight away (if there is one), then refreshes it in
    /// the background with a visible "Refreshing…" bar.
    func windowOpened() {
        refreshAccess()
        if isScanning { return }
        if root == nil {
            loadSavedThenScan()
        } else if let last = lastScanned, Date().timeIntervalSince(last) < 60 {
            return   // scanned moments ago, nothing new to find
        } else {
            scan()
        }
    }

    func setScope(_ newScope: MapScope) {
        guard newScope != scope || newScope == .folder else { return }
        switch newScope {
        case .disk: rootURL = URL(fileURLWithPath: "/")
        case .home: rootURL = FileManager.default.homeDirectoryForCurrentUser
        case .folder: chooseFolder(); return
        }
        scope = newScope
        clearMap()
        loadSavedThenScan()
    }

    private func clearMap() {
        root = nil
        hiddenInfo = nil
        unreadableCount = 0
        lastScanned = nil
        expectedCount = 0
        setFocus(nil)
    }

    /// Reads the saved map for this scope off the main thread, shows it, then
    /// starts a fresh scan. With no saved map, this is just a normal scan.
    private func loadSavedThenScan() {
        task?.cancel()
        scanID += 1
        let id = scanID
        isScanning = true
        scannedCount = 0
        scanningPath = ""
        let scope = self.scope
        let path = rootURL.path
        task = Task.detached(priority: .userInitiated) {
            let saved = MapStore.load(scope, rootPath: path)
            let tree = saved?.tree.makeNode()
            await MainActor.run { [weak self] in
                guard let self, id == self.scanID else { return }
                if let saved, let tree {
                    self.root = tree
                    self.hiddenInfo = saved.hiddenInfo
                    self.unreadableCount = saved.unreadableCount
                    self.lastScanned = saved.scannedAt
                    self.expectedCount = saved.itemCount
                    self.setFocus(tree)
                }
                self.scan()
            }
        }
    }

    /// Quietly re-reads the Full Disk Access state (it can change while Sweeply runs).
    func refreshAccess() {
        hasFullDiskAccess = FullDiskAccess.isGranted()
    }

    /// Looks again after the person has changed the switch in System Settings.
    func recheckAccess() {
        let was = hasFullDiskAccess
        hasFullDiskAccess = FullDiskAccess.isGranted()
        if hasFullDiskAccess && !was {
            scan()
        } else if !hasFullDiskAccess {
            message = ("Still off. If you just turned it on, quit and reopen Sweeply.", false)
        }
    }

    /// Maps the folder again. If a map is already on screen it stays there,
    /// usable, until the new one is ready, and the scan runs at a lower
    /// priority so the Mac stays responsive.
    func scan() {
        task?.cancel()
        scanID += 1
        let id = scanID
        hasFullDiskAccess = FullDiskAccess.isGranted()
        isScanning = true
        scannedCount = 0
        scanningPath = ""
        trashedDuringScan = []
        message = nil
        let url = rootURL
        let scope = self.scope
        let wholeDisk = scope == .disk
        let inBackground = root != nil
        let progress: @Sendable (Int, String) -> Void = { [weak self] count, path in
            Task { @MainActor in
                guard let self, self.scanID == id else { return }
                self.scannedCount = count
                self.scanningPath = path
            }
        }
        task = Task.detached(priority: inBackground ? .utility : .userInitiated) {
            var builder = TreeBuilder(report: progress)
            let tree = builder.build(url, name: Self.displayName(for: url))
            if Task.isCancelled { return }
            let info = wholeDisk ? Self.addHiddenSpace(to: tree, volume: url) : nil
            let unreadable = builder.unreadable
            let count = builder.count
            let now = Date()
            // Copy the tree for saving here, before the main thread can change it.
            let saved: SavedMap? = scope == .folder ? nil
                : SavedMap(rootPath: url.path, scannedAt: now, itemCount: count,
                           unreadableCount: unreadable, hiddenInfo: info, tree: SavedNode(tree))
            await MainActor.run { [weak self] in
                guard let self, id == self.scanID else { return }
                self.install(tree, info: info, unreadable: unreadable, count: count, at: now, saved: saved)
            }
        }
    }

    /// Swaps in a finished scan, keeping the person in the folder they had open.
    private func install(_ tree: DiskNode, info: HiddenSpaceInfo?, unreadable: Int, count: Int, at date: Date, saved: SavedMap?) {
        let openPath = breadcrumb.dropFirst().map(\.name)
        root = tree
        hiddenInfo = info
        unreadableCount = unreadable
        lastScanned = date
        expectedCount = count
        isScanning = false
        var target = tree
        for name in openPath {
            guard let next = target.children.first(where: { $0.name == name }), next.canOpen else { break }
            target = next
        }
        setFocus(target)

        let trashed = trashedDuringScan
        trashedDuringScan = []
        for path in trashed {
            if let node = Self.find(path, in: tree) { removeFromTree(node) }
        }
        if trashed.isEmpty, let saved {
            MapStore.saveInBackground(saved, scope: scope)
        } else {
            saveCurrentMap()
        }
    }

    /// Saves the map on screen, e.g. after something was moved to the Trash.
    private func saveCurrentMap() {
        guard scope != .folder, let root, let lastScanned else { return }
        let saved = SavedMap(rootPath: rootURL.path, scannedAt: lastScanned, itemCount: expectedCount,
                             unreadableCount: unreadableCount, hiddenInfo: hiddenInfo, tree: SavedNode(root))
        MapStore.saveInBackground(saved, scope: scope)
    }

    /// The node for a cleaned path, following only the branch that leads to it.
    private static func find(_ path: String, in tree: DiskNode) -> DiskNode? {
        var node = tree
        while true {
            var match: DiskNode?
            var exact = false
            for child in node.children {
                guard let url = child.url else { continue }
                let p = TreeBuilder.cleanPath(url)
                if p == path { match = child; exact = true; break }
                if path.hasPrefix(p + "/") { match = child; break }
            }
            guard let next = match else { return nil }
            if exact { return next }
            node = next
        }
    }

    /// The disk's "used" figure includes things no folder listing can show:
    /// APFS snapshots (e.g. Time Machine local snapshots), the hidden system
    /// volumes (Preboot, Recovery, VM swap) and folders even Full Disk Access
    /// can't open. Show that gap as one locked slice, with a breakdown inside,
    /// so the map adds up.
    nonisolated static func addHiddenSpace(to tree: DiskNode, volume: URL) -> HiddenSpaceInfo? {
        guard let v = try? volume.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacity else { return nil }
        let used = Int64(total - free)
        let gap = used - tree.size
        guard gap > used / 100 else { return nil }   // ignore rounding noise
        let (node, info) = HiddenSpace.makeNode(gap: gap, volume: volume)
        node.parent = tree
        tree.children.append(node)
        tree.children.sort { $0.size > $1.size }
        tree.size += gap
        return info
    }

    /// Deletes local Time Machine snapshots after asking, then maps again.
    func clearSnapshots() {
        guard let count = hiddenInfo?.snapshotCount, count > 0 else { return }
        guard let result = HiddenSpace.clearLocalSnapshots(count: count) else { return }
        if result.1 {
            scan()
        }
        message = (result.0, result.1)
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = rootURL
        panel.prompt = "Analyze"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            rootURL = url
            scope = url.path == "/" ? .disk
                : (url.standardizedFileURL == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL ? .home : .folder)
            clearMap()
            loadSavedThenScan()
        }
    }

    func open(_ node: DiskNode) {
        if node.canOpen { setFocus(node) }
    }

    func goUp() {
        if let parent = focus?.parent { setFocus(parent) }
    }

    var breadcrumb: [DiskNode] {
        var chain: [DiskNode] = []
        var n = focus
        while let node = n { chain.insert(node, at: 0); n = node.parent }
        return chain
    }

    func reveal(_ node: DiskNode) {
        if let url = node.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    // MARK: Move to Trash

    /// Why an item can't be moved to the Trash from the map, or nil if it can.
    func blockReason(_ node: DiskNode) -> String? {
        if let note = node.note { return note }
        guard let url = node.url, !node.isOther else { return "This slice groups many small items, so it can't be moved as one." }
        if node === root { return "This is the folder being mapped." }
        let fm = FileManager.default
        let home = TreeBuilder.cleanPath(fm.homeDirectoryForCurrentUser.standardizedFileURL)
        let path = TreeBuilder.cleanPath(url.standardizedFileURL)
        if path == home { return "This is your home folder. Open it and remove what's inside instead." }
        guard path.hasPrefix(home + "/") else {
            return "This is outside your home folder, so it's read-only in the map. Sweeply only moves items inside your home folder to the Trash."
        }
        let parts = path.dropFirst(home.count + 1).split(separator: "/").map(String.init)
        if parts.count == 1 {
            return "“\(parts[0])” is one of your main home folders, so Sweeply won't remove it. Open it and remove what's inside instead."
        }
        if parts[0] == "Library" && parts.count == 2 {
            return "“\(parts[1])” is a system folder inside Library. Open it and remove what's inside instead."
        }
        if parts[0] == ".Trash" { return "This is already in the Trash." }
        let protected = ["Library/Keychains", "Library/Mobile Documents", "Library/CloudStorage",
                         "Library/Mail", "Library/Messages", "Library/Safari", "Library/Group Containers/group.com.apple.notes"]
        if protected.contains(where: { path.hasPrefix(home + "/" + $0 + "/") || path == home + "/" + $0 }) {
            return "This holds passwords, mail, messages or iCloud data, so Sweeply won't touch it."
        }
        return nil
    }

    /// Moves a file or folder to the Trash after asking. It can be put back
    /// from the Trash until the Trash is emptied.
    func moveToTrash(_ node: DiskNode) {
        NSApp.activate(ignoringOtherApps: true)
        if let reason = blockReason(node) {
            let alert = NSAlert()
            alert.messageText = "Sweeply can't move “\(node.name)” to the Trash"
            alert.informativeText = reason
            alert.runModal()
            return
        }
        guard let url = node.url else { return }
        let home = TreeBuilder.cleanPath(FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL)
        let shortPath = TreeBuilder.cleanPath(url.standardizedFileURL).replacingOccurrences(of: home, with: "~")

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move “\(node.name)” to the Trash?"
        var info = "\(formatBytes(node.size)) at \(shortPath)\n\nYou can put it back from the Trash until you empty it."
        if shortPath.hasPrefix("~/Library/") && !shortPath.hasPrefix("~/Library/Caches/") {
            info += "\n\nThis is app data. The app that uses it may lose its settings or stop working."
        }
        alert.informativeText = info
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            removeFromTree(node)
            if isScanning {
                trashedDuringScan.append(TreeBuilder.cleanPath(url))
            } else {
                saveCurrentMap()
            }
            message = ("Moved “\(node.name)” (\(formatBytes(node.size))) to the Trash.", true)
        } catch {
            message = ("Couldn't move “\(node.name)”: \(error.localizedDescription)", false)
        }
    }

    private func removeFromTree(_ node: DiskNode) {
        guard let parent = node.parent else { return }
        parent.children.removeAll { $0 === node }
        var ancestor: DiskNode? = parent
        while let n = ancestor { n.size -= node.size; ancestor = n.parent }
        if hovered === node { hovered = nil }
        // If the open folder was inside what got removed, step back out to the parent.
        var f = focus
        while let n = f, n !== parent { if n === node { setFocus(parent); return }; f = n.parent }
        segments = focus.map { Self.makeSegments(for: $0) } ?? []
    }

    private func setFocus(_ node: DiskNode?) {
        focus = node
        hovered = nil
        segments = node.map { Self.makeSegments(for: $0) } ?? []
    }

    /// Lays out rings: each child gets an arc proportional to its size.
    /// Top-level slices get a hue around the colour wheel; deeper rings keep
    /// their parent's hue and get lighter.
    static func makeSegments(for focus: DiskNode) -> [Segment] {
        var out: [Segment] = []
        func walk(_ node: DiskNode, depth: Int, start: Double, end: Double, hue: Double?) {
            guard depth <= ringCount, node.size > 0 else { return }
            var angle = start
            for child in node.children {
                let span = (end - start) * Double(child.size) / Double(node.size)
                defer { angle += span }
                if span < 0.006 { continue }
                let mid = (angle + span / 2) / (2 * .pi)
                let h: Double
                if let hue { h = hue + (mid - (start + end) / 4 / .pi) * 0.08 } else { h = (0.47 + mid * 0.9).truncatingRemainder(dividingBy: 1) }
                let color: Color = child.isHidden
                    ? Color(red: 0.20, green: 0.27, blue: 0.33)
                    : child.isOther
                    ? Color.white.opacity(0.18)
                    : Color(hue: (h + 1).truncatingRemainder(dividingBy: 1),
                            saturation: max(0.25, 0.78 - Double(depth - 1) * 0.11),
                            brightness: min(1.0, 0.82 + Double(depth - 1) * 0.04))
                out.append(Segment(node: child, depth: depth, start: angle, end: angle + span, color: color))
                if child.isDirectory {
                    walk(child, depth: depth + 1, start: angle, end: angle + span, hue: hue ?? h)
                }
            }
        }
        walk(focus, depth: 1, start: 0, end: 2 * .pi, hue: nil)
        return out
    }
}

/// Walks a folder tree off the main thread and adds up allocated sizes.
/// Never follows symlinks and never crosses into another disk. Folders it
/// can't read count as empty and are tallied in `unreadable`.
struct TreeBuilder {
    let report: (Int, String) -> Void
    private(set) var count = 0
    private(set) var unreadable = 0
    private let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isVolumeKey, .totalFileAllocatedSizeKey]

    /// Paths that would double-count or aren't real storage when scanning from "/".
    /// /System/Volumes/Data is already reached through /Users, /Applications etc.
    /// (macOS "firmlinks"), /Volumes holds other disks, /dev is devices, and
    /// /.nofollow and /.resolve are synthetic views of the whole disk.
    static let skipped: Set<String> = [
        "/System/Volumes", "/Volumes", "/dev", "/Network", "/net", "/home",
        "/.nofollow", "/.resolve", "/.vol",
    ]

    private struct FolderID: Hashable { let dev: Int64; let ino: UInt64 }
    private var seen = Set<FolderID>()

    init(report: @escaping (Int, String) -> Void) { self.report = report }

    /// "/", "//.nofollow" and "/.nofollow/" all become one plain form.
    static func cleanPath(_ url: URL) -> String {
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        return "/" + parts.joined(separator: "/")
    }

    mutating func build(_ url: URL, name: String) -> DiskNode {
        let node = DiskNode(name: name, url: url, isDirectory: true)
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [])
        } catch {
            node.unreadable = true
            unreadable += 1
            return node
        }

        let isTop = Self.cleanPath(url) == "/"
        var children: [DiskNode] = []
        var total: Int64 = 0
        for entry in entries {
            if Task.isCancelled { break }
            guard let v = try? entry.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true else { continue }
            if v.isDirectory == true {
                // Children of "/" can come back as "//name", so match on a cleaned path
                // and, at the top, on the bare name too.
                if Self.skipped.contains(Self.cleanPath(entry)) { continue }
                if isTop && Self.skipped.contains("/" + entry.lastPathComponent) { continue }
                // A mount point deeper down (disk image, network share): don't wander onto it.
                // Children of "/" are left alone because macOS firmlinks can look like volumes.
                if v.isVolume == true && !isTop { continue }
                // Safety net against any other alias path: never count the same folder twice.
                var st = stat()
                if lstat(entry.path, &st) == 0 {
                    let id = FolderID(dev: Int64(st.st_dev), ino: UInt64(st.st_ino))
                    if seen.contains(id) { continue }
                    seen.insert(id)
                }
            }
            count += 1
            if count % 3000 == 0 { report(count, entry.path) }
            let child: DiskNode
            if v.isDirectory == true {
                child = build(entry, name: entry.lastPathComponent)
            } else {
                child = DiskNode(name: entry.lastPathComponent, url: entry, isDirectory: false,
                                 size: Int64(v.totalFileAllocatedSize ?? 0))
            }
            total += child.size
            children.append(child)
        }
        node.size = total
        node.children = Self.prune(children, parentSize: total)
        for child in node.children { child.parent = node }
        return node
    }

    /// Keeps the biggest items and groups the long tail into one "Other" slice.
    static func prune(_ items: [DiskNode], parentSize: Int64) -> [DiskNode] {
        let sorted = items.filter { $0.size > 0 }.sorted { $0.size > $1.size }
        var kept: [DiskNode] = []
        var restSize: Int64 = 0, restCount = 0
        for (i, item) in sorted.enumerated() {
            if i < 40 && (i < 8 || item.size * 400 >= parentSize) {
                kept.append(item)
            } else {
                restSize += item.size; restCount += 1
            }
        }
        if restSize > 0 {
            kept.append(DiskNode(name: "\(restCount) smaller items", url: nil, isDirectory: false,
                                 size: restSize, isOther: true))
        }
        return kept
    }
}

// MARK: - Views

struct DiskMapView: View {
    @EnvironmentObject var map: DiskMap

    var body: some View {
        VStack(spacing: 0) {
            header
            if map.root != nil { statusBar }
            if !map.hasFullDiskAccess && map.scope != .folder {
                accessBanner
            } else if map.unreadableCount > 0 && map.root != nil {
                Text("\(map.unreadableCount.formatted()) protected system folders couldn't be read. macOS keeps some folders closed to every app, so their space is counted under “System & hidden space”.")
                    .font(.caption).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            Divider().overlay(Theme.stroke)
            if let focus = map.focus {
                HStack(spacing: 0) {
                    ItemList(focus: focus)
                        .frame(width: 320)
                    Divider().overlay(Theme.stroke)
                    Sunburst()
                        .padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                scanningView
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .background(Theme.background)
        .onAppear { map.windowOpened() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            map.refreshAccess()   // e.g. coming back from System Settings
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { map.goUp() } label: { Image(systemName: "chevron.left") }
                .buttonStyle(OutlineButtonStyle())
                .disabled(map.focus?.parent == nil)
            HStack(spacing: 4) {
                ForEach(Array(map.breadcrumb.enumerated()), id: \.element.id) { index, node in
                    if index > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Theme.dim) }
                    Button(node.name) { map.open(node) }
                        .buttonStyle(.plain)
                        .foregroundStyle(index == map.breadcrumb.count - 1 ? Color.white : Theme.dim)
                }
            }
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            Spacer()
            if let msg = map.message {
                Label(msg.text, systemImage: msg.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(msg.ok ? Theme.accent : Theme.coral).lineLimit(1)
            }
            Picker("", selection: Binding(get: { map.scope }, set: { map.setScope($0) })) {
                Text("Whole Disk").tag(MapScope.disk)
                Text("Home").tag(MapScope.home)
                if map.scope == .folder { Text(map.rootName).tag(MapScope.folder) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button("Choose Folder…") { map.chooseFolder() }.buttonStyle(OutlineButtonStyle())
            Button("Rescan") { map.scan() }.buttonStyle(OutlineButtonStyle()).disabled(map.isScanning)
        }
        .padding(.horizontal, 16)
        .padding(.top, 34)      // room for the transparent title bar
        .padding(.bottom, 12)
    }

    /// When the map on screen was made, and whether a fresh one is on its way.
    private var statusBar: some View {
        HStack(spacing: 10) {
            if map.isRefreshing {
                ProgressView().controlSize(.small)
                Text("Refreshing…").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                if map.expectedCount > 0 {
                    ProgressView(value: min(0.99, Double(map.scannedCount) / Double(map.expectedCount)))
                        .tint(Theme.accent)
                        .frame(width: 160)
                }
                Text("\(map.scannedCount.formatted()) items checked").foregroundStyle(Theme.dim).monospacedDigit()
                Spacer()
                if let date = map.lastScanned {
                    Text("Showing the map from \(Text(date, style: .relative)) ago until this finishes")
                        .foregroundStyle(Theme.dim).lineLimit(1)
                }
            } else if let date = map.lastScanned {
                Image(systemName: "clock").foregroundStyle(Theme.dim)
                Text("Scanned \(Text(date, style: .relative)) ago").foregroundStyle(Theme.dim)
                Spacer()
            }
        }
        .font(.caption)
        .padding(.horizontal, 16).padding(.vertical, 7)
        .background(map.isRefreshing ? Theme.accent.opacity(0.10) : Color.clear)
    }

    private var accessBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield.fill").font(.title2).foregroundStyle(Theme.coral)
            VStack(alignment: .leading, spacing: 3) {
                Text("Sweeply can't see everything yet").font(.system(size: 13, weight: .semibold))
                Text("Turn on Full Disk Access to include Mail, Messages, Safari and other apps' data. In Settings, click +, pick Sweeply from Applications and switch it on, then come back and click Check Again.")
                    .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Open Settings") { FullDiskAccess.openSettings() }.buttonStyle(OutlineButtonStyle())
            Button("Check Again") { map.recheckAccess() }.buttonStyle(OutlineButtonStyle())
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.coral.opacity(0.12)))
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    private var scanningView: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text("Mapping \(map.rootName)…").font(.title3.weight(.semibold))
            Text("\(map.scannedCount.formatted()) items so far").foregroundStyle(Theme.dim).monospacedDigit()
            Text(map.scanningPath.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))
                .font(.caption).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 520)
            Text(map.scope == .disk
                 ? "Mapping the whole disk can take a few minutes. Nothing is changed while it looks. Next time, Drive Diver opens straight away with this map and refreshes it in the background."
                 : "macOS may ask whether Sweeply can read folders like Documents or Desktop. Allow it to include them in the map.")
                .font(.caption).foregroundStyle(Theme.dim).multilineTextAlignment(.center).frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ItemList: View {
    @EnvironmentObject var map: DiskMap
    let focus: DiskNode

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                if focus.isHidden { HiddenSpaceCard() }
                ForEach(focus.children) { node in
                    let color = map.segments.first { $0.node === node }?.color ?? Color.white.opacity(0.18)
                    let lockedReason = map.blockReason(node)
                    HStack(spacing: 6) {
                        Button { map.open(node) } label: {
                            HStack(spacing: 10) {
                                RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 10, height: 10)
                                Image(systemName: node.isHidden ? "lock.fill" : (node.isOther ? "ellipsis.circle" : (node.isDirectory ? "folder.fill" : "doc.fill")))
                                    .foregroundStyle(Theme.dim).frame(width: 16)
                                Text(node.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(formatBytes(node.size)).monospacedDigit().foregroundStyle(Theme.sizeColor(node.size))
                                Image(systemName: "chevron.right").font(.caption2)
                                    .foregroundStyle(Theme.dim).opacity(node.canOpen ? 1 : 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if let lockedReason {
                            // Read-only: system paths, protected folders and summary slices.
                            Image(systemName: "lock.fill").foregroundStyle(Theme.dim)
                                .frame(width: 16)
                                .help(lockedReason)
                                .opacity(map.hovered === node ? 1 : 0)
                        } else {
                            Button { map.moveToTrash(node) } label: {
                                Image(systemName: "trash").foregroundStyle(Theme.coral)
                            }
                            .buttonStyle(.plain)
                            .frame(width: 16)
                            .help("Move to Trash…")
                            .opacity(map.hovered === node ? 1 : 0)
                        }
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8)
                        .fill(map.hovered === node ? Color.white.opacity(0.10) : Color.clear))
                    .onHover { inside in
                        if inside { map.hovered = node } else if map.hovered === node { map.hovered = nil }
                    }
                    .contextMenu {
                        if node.url != nil {
                            Button("Reveal in Finder") { map.reveal(node) }
                            if lockedReason == nil {
                                Divider()
                                Button("Move to Trash…") { map.moveToTrash(node) }
                            }
                        }
                    }
                }
            }
            .padding(10)
        }
    }
}

/// Shown above the breakdown of "System & hidden space": what it is and
/// the few things that can actually free some of it.
private struct HiddenSpaceCard: View {
    @EnvironmentObject var map: DiskMap

    var body: some View {
        let info = map.hiddenInfo ?? HiddenSpaceInfo()
        VStack(alignment: .leading, spacing: 10) {
            Label("Locked by macOS", systemImage: "lock.fill").font(.system(size: 13, weight: .semibold))
            Text("No app can open this space or move it to the Trash, not even with Full Disk Access. Here's what can free some of it:")
                .font(.caption).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 3) {
                Text("Local snapshots: \(info.snapshotCount)").font(.system(size: 12, weight: .medium))
                Text(info.snapshotCount > 0 ? "Time Machine's quick backups on this Mac." : "None on this Mac right now.")
                    .font(.caption).foregroundStyle(Theme.dim)
                Button("Clear Local Snapshots…") { map.clearSnapshots() }
                    .buttonStyle(OutlineButtonStyle())
                    .disabled(info.snapshotCount == 0)
                    .padding(.top, 2)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Swap in use: \(formatBytes(info.swapBytes))").font(.system(size: 12, weight: .medium))
                Text("Restart your Mac to clear it.").font(.caption).foregroundStyle(Theme.dim)
            }
            if info.purgeableBytes > 0 {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Purgeable: \(formatBytes(info.purgeableBytes))").font(.system(size: 12, weight: .medium))
                    Text("macOS frees this by itself when space runs low.").font(.caption).foregroundStyle(Theme.dim)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.accent.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .padding(.bottom, 8)
    }
}

private struct Sunburst: View {
    @EnvironmentObject var map: DiskMap

    var body: some View {
        GeometryReader { geo in
            let g = RingGeometry(size: geo.size)
            ZStack {
                // soft glow behind the chart
                Circle().fill(Theme.accent.opacity(0.08)).frame(width: g.outer * 2.1, height: g.outer * 2.1).blur(radius: 30)

                Canvas { ctx, _ in
                    for seg in map.segments {
                        let path = g.path(for: seg)
                        ctx.fill(path, with: .color(seg.color))
                        if seg.node.isHidden {
                            g.drawLocked(seg, path: path, in: ctx)
                        } else {
                            ctx.stroke(path, with: .color(Theme.bgTop.opacity(0.9)), lineWidth: 0.8)
                        }
                    }
                    if let h = map.hovered, let seg = map.segments.first(where: { $0.node === h }) {
                        ctx.stroke(g.path(for: seg), with: .color(.white), lineWidth: 2.5)
                    }
                }

                // centre disc: shows what you're pointing at, click to go up
                let shown = map.hovered ?? map.focus
                VStack(spacing: 4) {
                    Text(shown?.name ?? "").font(.system(size: 15, weight: .semibold)).lineLimit(2)
                        .multilineTextAlignment(.center)
                    Text(formatBytes(shown?.size ?? 0)).font(.system(size: 13)).foregroundStyle(Theme.dim).monospacedDigit()
                    if map.hovered == nil && map.focus?.parent != nil {
                        Text("Click to go up").font(.caption2).foregroundStyle(Theme.accent)
                    }
                }
                .padding(18)
                .frame(width: g.inner * 2, height: g.inner * 2)
                .background(Circle().fill(Color(red: 0.10, green: 0.16, blue: 0.26)))
                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1.5))
                .allowsHitTesting(false)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): map.hovered = g.hit(p, in: map.segments)
                case .ended: map.hovered = nil
                }
            }
            .onTapGesture { location in
                if g.isCenter(location) {
                    map.goUp()
                } else if let node = g.hit(location, in: map.segments) {
                    map.open(node)
                }
            }
            .contextMenu {
                if let node = map.hovered, node.url != nil {
                    Button("Reveal “\(node.name)” in Finder") { map.reveal(node) }
                    if map.blockReason(node) == nil {
                        Divider()
                        Button("Move “\(node.name)” to Trash…") { map.moveToTrash(node) }
                    }
                }
            }
        }
    }
}

/// Ring sizes and hit-testing for the sunburst.
private struct RingGeometry {
    let center: CGPoint
    let inner: CGFloat
    let outer: CGFloat
    var ring: CGFloat { (outer - inner) / CGFloat(DiskMap.ringCount) }

    init(size: CGSize) {
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        outer = max(60, min(size.width, size.height) / 2 - 6)
        inner = outer * 0.30
    }

    func radii(_ depth: Int) -> (CGFloat, CGFloat) {
        let r0 = inner + CGFloat(depth - 1) * ring + 2
        return (r0, r0 + ring - 2)
    }

    func path(for seg: Segment) -> Path {
        let (r0, r1) = radii(seg.depth)
        let a0 = Angle.radians(seg.start - .pi / 2)
        let a1 = Angle.radians(seg.end - .pi / 2)
        var p = Path()
        p.addArc(center: center, radius: r1, startAngle: a0, endAngle: a1, clockwise: false)
        p.addArc(center: center, radius: r0, startAngle: a1, endAngle: a0, clockwise: true)
        p.closeSubpath()
        return p
    }

    /// Hatching, a dashed outline and a lock, so hidden space reads as a
    /// closed-off section rather than missing data.
    func drawLocked(_ seg: Segment, path: Path, in ctx: GraphicsContext) {
        var c = ctx
        c.clip(to: path)
        let b = path.boundingRect
        var stripes = Path()
        var x = b.minX - b.height
        while x < b.maxX {
            stripes.move(to: CGPoint(x: x, y: b.maxY))
            stripes.addLine(to: CGPoint(x: x + b.height, y: b.minY))
            x += 8
        }
        c.stroke(stripes, with: .color(Color.white.opacity(0.13)), lineWidth: 2.5)
        ctx.stroke(path, with: .color(Theme.accent.opacity(0.55)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))

        let (r0, r1) = radii(seg.depth)
        let r = (r0 + r1) / 2
        let mid = (seg.start + seg.end) / 2 - .pi / 2
        guard CGFloat(seg.end - seg.start) * r > 26 else { return }
        let pt = CGPoint(x: center.x + r * CGFloat(cos(mid)), y: center.y + r * CGFloat(sin(mid)))
        ctx.draw(Text(Image(systemName: "lock.fill")).font(.system(size: 12)).foregroundColor(Color.white.opacity(0.75)), at: pt)
    }

    func isCenter(_ p: CGPoint) -> Bool {
        hypot(p.x - center.x, p.y - center.y) < inner
    }

    func hit(_ p: CGPoint, in segments: [Segment]) -> DiskNode? {
        let dx = p.x - center.x, dy = p.y - center.y
        let r = hypot(dx, dy)
        guard r >= inner, r <= outer else { return nil }
        let depth = Int((r - inner) / ring) + 1
        var angle = Double(atan2(dy, dx)) + .pi / 2
        if angle < 0 { angle += 2 * .pi }
        return segments.first { $0.depth == depth && angle >= $0.start && angle < $0.end }?.node
    }
}
