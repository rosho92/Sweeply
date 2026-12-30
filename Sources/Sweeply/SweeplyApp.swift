import SwiftUI
import AppKit

// Note: this app avoids SwiftUI's @State. In recent SDKs @State is a macro whose
// plugin ships only with full Xcode, and Sweeply must build with the Command
// Line Tools alone. View-local state lives in small ObservableObjects instead.

@main
struct SweeplyApp: App {
    @StateObject private var disk = DiskCleaner()
    @StateObject private var system = SystemMonitor()
    @StateObject private var startup = StartupItems()
    @StateObject private var map = DiskMap()

    init() {
        // Command-line helpers: `Sweeply --register-login` / `--unregister-login`
        // flip "Launch at Login" without opening the UI, then exit.
        let args = CommandLine.arguments
        if args.contains("--register-login") || args.contains("--unregister-login") {
            let item = LoginItem()
            item.set(args.contains("--register-login"))
            print("Launch at login: \(item.isEnabled ? "on" : "off")")
            exit(item.isEnabled == args.contains("--register-login") ? 0 : 1)
        }
        // Once the app is up, start the daily update check, then offer to set
        // up Full Disk Access if it's off.
        DispatchQueue.main.async {
            UpdateChecker.shared.start()
            AccessPrompt.showIfNeeded()
        }
    }

    var body: some Scene {
        MenuBarExtra {
            DashboardView()
                .environmentObject(disk)
                .environmentObject(system)
                .environmentObject(startup)
                .environmentObject(map)
        } label: {
            Image(systemName: "sparkles")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Asks for Full Disk Access when Sweeply opens without it. macOS doesn't let
/// an app turn it on itself, so the button opens the right Settings page.
@MainActor
enum AccessPrompt {
    private static let declinedKey = "declinedAccessPrompt"

    static func showIfNeeded() {
        guard !FullDiskAccess.isGranted(), !UserDefaults.standard.bool(forKey: declinedKey) else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Give Sweeply Full Disk Access?"
        alert.informativeText = """
        Sweeply needs this to measure your whole disk and empty your Trash. Nothing is removed until you confirm it.

        In the Settings page that opens, switch on Sweeply. If it isn't in the list, click + and pick it from Applications. macOS may then ask to quit and reopen Sweeply.

        Afterwards, look for the sparkles icon in your menu bar.
        """
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Not Now")
        if alert.runModal() == .alertFirstButtonReturn {
            FullDiskAccess.openSettings()
        } else {
            // Don't nag at every login. Drive Diver still offers it.
            UserDefaults.standard.set(true, forKey: declinedKey)
        }
    }
}

// MARK: - Look and feel

/// Sweeply's own palette: deep ocean blues with a mint accent.
enum Theme {
    static let bgTop = Color(red: 0.04, green: 0.13, blue: 0.20)
    static let bgBottom = Color(red: 0.03, green: 0.24, blue: 0.26)
    static let accent = Color(red: 0.24, green: 0.88, blue: 0.70)      // mint
    static let accent2 = Color(red: 0.36, green: 0.70, blue: 0.98)     // sky
    static let amber = Color(red: 0.99, green: 0.74, blue: 0.33)
    static let coral = Color(red: 0.98, green: 0.45, blue: 0.42)
    static let card = Color.white.opacity(0.065)
    static let stroke = Color.white.opacity(0.09)
    static let dim = Color.white.opacity(0.58)

    static var background: LinearGradient {
        LinearGradient(colors: [bgTop, bgBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Colour for a size: big things stand out.
    static func sizeColor(_ bytes: Int64) -> Color {
        if bytes >= 1_000_000_000 { return coral }
        if bytes >= 100_000_000 { return amber }
        return .white.opacity(0.85)
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
    }
}

struct OutlineButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.accent.opacity(configuration.isPressed ? 0.25 : 0.10)))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Theme.accent.opacity(0.55), lineWidth: 1))
            .contentShape(Rectangle())
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.black.opacity(0.8))
            .padding(.horizontal, 22).padding(.vertical, 8)
            .background(
                Capsule().fill(LinearGradient(colors: [Theme.accent, Theme.accent2],
                                              startPoint: .leading, endPoint: .trailing))
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
    }
}

/// Opens Sweeply's own windows (Cache Crusher, RAM Rinse, Drive Diver) from the menu bar panel.
@MainActor
enum Windows {
    private static var open: [String: NSWindow] = [:]

    static func show<V: View>(_ id: String, title: String, size: CGSize, @ViewBuilder content: () -> V) {
        NSApp.activate(ignoringOtherApps: true)
        if let existing = open[id] {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let host = NSHostingController(rootView: content().preferredColorScheme(.dark))
        let window = NSWindow(contentViewController: host)
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0.04, green: 0.13, blue: 0.20, alpha: 1)
        window.setContentSize(size)
        window.center()
        open[id] = window
        window.makeKeyAndOrderFront(nil)
    }
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
