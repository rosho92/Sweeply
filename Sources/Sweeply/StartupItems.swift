import Foundation
import AppKit

/// Background helpers that start automatically: the launch agents and daemons
/// installed by apps. Read-only; changes are made in System Settings.
@MainActor
final class StartupItems: ObservableObject {
    struct Item: Identifiable {
        let id: String          // plist path
        let name: String
        let label: String
        let icon: NSImage?
        let enabled: Bool
    }

    @Published var items: [Item] = []

    init() { refresh() }

    func refresh() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let folders = [home + "/Library/LaunchAgents", "/Library/LaunchAgents", "/Library/LaunchDaemons"]
        var found: [Item] = []

        for folder in folders {
            let files = (try? fm.contentsOfDirectory(atPath: folder)) ?? []
            for file in files where file.hasSuffix(".plist") {
                let path = folder + "/" + file
                guard let plist = NSDictionary(contentsOfFile: path) as? [String: Any] else { continue }
                let label = plist["Label"] as? String ?? String(file.dropLast(6))
                let program = (plist["Program"] as? String)
                    ?? (plist["ProgramArguments"] as? [String])?.first ?? ""
                let disabled = plist["Disabled"] as? Bool ?? false

                var name = Self.prettify(label)
                var icon: NSImage?
                if let range = program.range(of: ".app/") {
                    let appPath = String(program[..<range.lowerBound]) + ".app"
                    if fm.fileExists(atPath: appPath) {
                        name = (fm.displayName(atPath: appPath) as NSString).deletingPathExtension
                        icon = NSWorkspace.shared.icon(forFile: appPath)
                    }
                }
                found.append(Item(id: path, name: name, label: label, icon: icon, enabled: !disabled))
            }
        }
        items = found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// "com.google.keystone.agent" -> "Keystone Agent"
    static func prettify(_ label: String) -> String {
        let parts = label.split(separator: ".").map(String.init)
        let useful = parts.count > 2 ? Array(parts.dropFirst(2)) : parts
        return useful.joined(separator: " ")
            .replacingOccurrences(of: "-", with: " ")
            .capitalized
    }

    func openLoginItemsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
