import Foundation
import AppKit

/// What sits in the disk space macOS uses but doesn't show as files.
/// No app can open this space; Sweeply can only measure it and, for local
/// Time Machine snapshots, ask macOS to delete them.
struct HiddenSpaceInfo: Sendable, Codable {
    var snapshotCount = 0
    var swapBytes: Int64 = 0
    var purgeableBytes: Int64 = 0
}

enum HiddenSpace {
    static let lockedNote = "macOS keeps this space to itself, so no app can open it or move it to the Trash. Open this slice to see what's in it and what can be freed."

    /// Builds the read-only "System & hidden space" slice with a breakdown inside.
    static func makeNode(gap: Int64, volume: URL) -> (DiskNode, HiddenSpaceInfo) {
        var info = HiddenSpaceInfo()
        info.snapshotCount = localSnapshots(volume).count
        info.swapBytes = swapUsed()
        if let v = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
           let free = v.volumeAvailableCapacity, let important = v.volumeAvailableCapacityForImportantUsage {
            info.purgeableBytes = max(0, important - Int64(free))
        }

        var parts: [(String, Int64, String)] = []
        for vol in otherVolumes(of: volume) where vol.used > 0 {
            parts.append((vol.label, vol.used, vol.note))
        }
        let accounted = parts.reduce(Int64(0)) { $0 + $1.1 }
        var rest = max(0, gap - accounted)
        let purgeable = min(info.purgeableBytes, rest)
        if purgeable > 0 {
            parts.append(("Purgeable space", purgeable,
                          "Files macOS can remove by itself when space runs low, such as cached iCloud downloads. It frees this automatically."))
            rest -= purgeable
        }
        if rest > 0 {
            if info.snapshotCount > 0 {
                parts.append(("Snapshots & protected folders", rest,
                              "Local Time Machine snapshots (\(info.snapshotCount)), plus folders macOS keeps closed to every app. Snapshots can be cleared from this view."))
            } else {
                parts.append(("Protected folders & overhead", rest,
                              "Folders macOS keeps closed to every app, plus file system bookkeeping."))
            }
        }
        // Keep the slices adding up to exactly the gap, so the rings stay true.
        let sum = parts.reduce(Int64(0)) { $0 + $1.1 }
        let scale = sum > gap && sum > 0 ? Double(gap) / Double(sum) : 1

        let node = DiskNode(name: "System & hidden space", url: nil, isDirectory: true, size: gap)
        node.isHidden = true
        node.note = lockedNote
        node.children = parts
            .map { name, size, note -> DiskNode in
                let child = DiskNode(name: name, url: nil, isDirectory: false, size: Int64(Double(size) * scale))
                child.isHidden = true
                child.note = note
                child.parent = node
                return child
            }
            .sorted { $0.size > $1.size }
        return (node, info)
    }

    // MARK: Measurements

    /// Local Time Machine snapshot names on the volume, e.g. com.apple.TimeMachine.2026-12-10-101500.local
    static func localSnapshots(_ volume: URL) -> [String] {
        guard let data = run("/usr/bin/tmutil", ["listlocalsnapshots", volume.path]),
              let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init).filter { $0.hasPrefix("com.apple.TimeMachine.") }
    }

    static func swapUsed() -> Int64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return 0 }
        return Int64(usage.xsu_used)
    }

    struct Volume { let label: String; let used: Int64; let note: String }

    /// The hidden helper volumes that share the startup disk (Preboot, Recovery,
    /// VM, Update). Their space counts as used but none of it shows up as files.
    static func otherVolumes(of volume: URL) -> [Volume] {
        guard let infoData = run("/usr/sbin/diskutil", ["info", "-plist", volume.path]),
              let info = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
              let container = info["APFSContainerReference"] as? String,
              let listData = run("/usr/sbin/diskutil", ["apfs", "list", "-plist", container]),
              let list = try? PropertyListSerialization.propertyList(from: listData, format: nil) as? [String: Any],
              let containers = list["Containers"] as? [[String: Any]] else { return [] }

        var out: [Volume] = []
        for c in containers where (c["ContainerReference"] as? String) == container {
            for v in c["Volumes"] as? [[String: Any]] ?? [] {
                let roles = v["Roles"] as? [String] ?? []
                if roles.contains("System") || roles.contains("Data") { continue }   // already mapped as files
                let used = (v["CapacityInUse"] as? NSNumber)?.int64Value ?? 0
                let name = v["Name"] as? String ?? "Volume"
                let label: String, note: String
                switch roles.first {
                case "VM":
                    label = "Swap & sleep image"
                    note = "Memory macOS has moved to disk (swap) and the copy of memory kept for sleep. Restarting your Mac clears the swap."
                case "Preboot":
                    label = "Startup files (Preboot)"
                    note = "Files your Mac needs to start up. macOS manages these."
                case "Recovery":
                    label = "Recovery"
                    note = "macOS Recovery, used to repair or reinstall macOS. Keep it."
                case "Update":
                    label = "macOS update files"
                    note = "Leftovers from macOS updates. macOS clears these after updates finish."
                default:
                    label = name
                    note = "A hidden helper volume that macOS manages."
                }
                out.append(Volume(label: label, used: used, note: note))
            }
        }
        return out
    }

    // MARK: Actions

    /// Asks, then deletes local Time Machine snapshots on the startup disk.
    /// Returns a message for the map's status line, or nil if cancelled.
    @MainActor
    static func clearLocalSnapshots(count: Int) -> (String, Bool)? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete \(count) local Time Machine snapshot\(count == 1 ? "" : "s")?"
        alert.informativeText = "Time Machine keeps these on your Mac as quick backups between full backups. Deleting them can't be undone. Backups on your Time Machine disk aren't affected.\n\nmacOS will ask for your password."
        alert.addButton(withTitle: "Delete Snapshots")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        let script = NSAppleScript(source: "do shell script \"/usr/bin/tmutil deletelocalsnapshots /\" with administrator privileges")
        var error: NSDictionary?
        script?.executeAndReturnError(&error)
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int
            return (code == -128 ? "Clearing snapshots was cancelled." : "Couldn't clear snapshots: \(error[NSAppleScript.errorMessage] as? String ?? "unknown error")", false)
        }
        return ("Cleared local snapshots. macOS can take a minute to hand the space back.", true)
    }

    @discardableResult
    private static func run(_ tool: String, _ args: [String]) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? data : nil
    }
}
