import Foundation

/// The last Drive Diver map, saved so the window can show it straight away
/// next time while a fresh scan runs in the background.
///
/// It is written only to ~/Library/Application Support/Sweeply/ on this Mac
/// and never leaves it. Only the Whole Disk and Home maps are saved; a map of
/// a folder picked with "Choose Folder…" is not.
struct SavedMap: Codable {
    /// Bump when the format changes, so an old file is ignored instead of misread.
    static let currentVersion = 1

    var version = SavedMap.currentVersion
    var rootPath: String
    var scannedAt: Date
    /// How many items the scan looked at, used to show progress next time.
    var itemCount: Int
    var unreadableCount: Int
    var hiddenInfo: HiddenSpaceInfo?
    var tree: SavedNode
}

/// One `DiskNode`, without the parent link (rebuilt on load).
struct SavedNode: Codable {
    var name: String
    var path: String?
    var dir: Bool
    var size: Int64
    var other: Bool?
    var hidden: Bool?
    var unreadable: Bool?
    var note: String?
    var kids: [SavedNode]?

    init(_ node: DiskNode) {
        name = node.name
        path = node.url?.path
        dir = node.isDirectory
        size = node.size
        other = node.isOther ? true : nil
        hidden = node.isHidden ? true : nil
        unreadable = node.unreadable ? true : nil
        note = node.note
        kids = node.children.isEmpty ? nil : node.children.map { SavedNode($0) }
    }

    func makeNode() -> DiskNode {
        let url = path.map { URL(fileURLWithPath: $0, isDirectory: dir) }
        let node = DiskNode(name: name, url: url, isDirectory: dir, size: size, isOther: other ?? false)
        node.isHidden = hidden ?? false
        node.unreadable = unreadable ?? false
        node.note = note
        node.children = (kids ?? []).map { $0.makeNode() }
        for child in node.children { child.parent = node }
        return node
    }
}

/// Reads and writes saved maps. Writes go through one serial queue so a newer
/// save can never be overtaken by an older one.
enum MapStore {
    private static let queue = DispatchQueue(label: "local.sweeply.mapstore", qos: .utility)

    static func fileURL(for scope: MapScope) -> URL? {
        let name: String
        switch scope {
        case .disk: name = "drive-diver-whole-disk.plist"
        case .home: name = "drive-diver-home.plist"
        case .folder: return nil
        }
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return support.appendingPathComponent("Sweeply", isDirectory: true).appendingPathComponent(name)
    }

    /// The saved map for this scope, or nil if there is none, it's from an
    /// older format, or it was for a different folder.
    static func load(_ scope: MapScope, rootPath: String) -> SavedMap? {
        guard let url = fileURL(for: scope),
              let data = try? Data(contentsOf: url),
              let saved = try? PropertyListDecoder().decode(SavedMap.self, from: data),
              saved.version == SavedMap.currentVersion,
              saved.rootPath == rootPath else { return nil }
        return saved
    }

    static func saveInBackground(_ map: SavedMap, scope: MapScope) {
        guard let url = fileURL(for: scope) else { return }
        queue.async {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            guard let data = try? encoder.encode(map) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: [.atomic])
        }
    }
}
