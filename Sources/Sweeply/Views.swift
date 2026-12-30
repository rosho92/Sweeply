import SwiftUI
import AppKit

// MARK: - Menu bar dashboard

struct DashboardView: View {
    @EnvironmentObject var disk: DiskCleaner
    @EnvironmentObject var system: SystemMonitor
    @EnvironmentObject var startup: StartupItems
    @EnvironmentObject var map: DiskMap
    @StateObject private var loginItem = LoginItem()
    @ObservedObject private var updates = UpdateChecker.shared

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                diskCard.frame(width: 300)
                Tile(icon: "trash.slash.fill", title: "Junk",
                     value: disk.hasScanned ? formatBytes(disk.junkBytes) : "…", tint: Theme.accent) { openCleaner() }
                Tile(icon: "trash.fill", title: "Trash",
                     value: disk.trashBlocked ? "Locked" : (disk.hasScanned ? formatBytes(disk.trashBytes) : "…"),
                     tint: Theme.accent2) { openCleaner() }
                Tile(icon: "memorychip.fill", title: "RAM Rinse",
                     value: "\(Int(system.memoryUsedFraction * 100))% · \(system.pressure.rawValue)",
                     tint: system.pressureColor) { openMemory() }
            }
            .frame(height: 128)

            HStack(spacing: 12) {
                startupCard
                appsCard
            }
            .frame(height: 196)

            ZStack {
                Button("Cache Crusher…") { openCleaner() }.buttonStyle(PrimaryButtonStyle())
                HStack {
                    Text("Sweeply").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
                    if let version = updates.newVersion {
                        Button("Get \(version)") { updates.openDownloadPage() }
                            .buttonStyle(OutlineButtonStyle())
                            .help("Sweeply \(version) is available. Opens the download page.")
                    }
                    Spacer()
                    Menu {
                        Button("Drive Diver…") { openMap() }
                        Button("RAM Rinse…") { openMemory() }
                        Button("Purge Disk Cache…") { system.purge() }
                        Divider()
                        Toggle("Launch at Login", isOn: Binding(
                            get: { loginItem.isEnabled },
                            set: { loginItem.set($0) }))
                        Divider()
                        Button(updates.isChecking ? "Checking for Updates…" : "Check for Updates…") { updates.checkNow() }
                            .disabled(updates.isChecking)
                        Toggle("Check for Updates Automatically", isOn: Binding(
                            get: { updates.isAutomatic },
                            set: { updates.setAutomatic($0) }))
                        Divider()
                        Button("Quit Sweeply") { NSApp.terminate(nil) }
                    } label: {
                        Image(systemName: "gearshape.fill").font(.system(size: 16)).foregroundStyle(Theme.accent)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
        }
        .padding(16)
        .frame(width: 640)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .onAppear {
            disk.scanIfStale()
            startup.refresh()
            system.refresh()
            loginItem.refresh()
        }
    }

    // MARK: cards

    private var diskCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Image(systemName: "internaldrive.fill").font(.system(size: 18)).foregroundStyle(Theme.dim)
                    Text(system.volumeName).font(.system(size: 19, weight: .semibold)).lineLimit(1)
                    Spacer()
                    Button("Drive Diver") { openMap() }.buttonStyle(OutlineButtonStyle())
                        .fixedSize().help("See what's taking up space on your disk")
                }
                UsageBar(fraction: system.diskUsedFraction)
                Text("\(formatBytes(system.volumeFree)) available of \(formatBytes(system.volumeTotal))")
                    .font(.system(size: 14)).foregroundStyle(.white.opacity(0.85))
            }
        }
    }

    private var startupCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Launch Lineup").font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Button("Manage") { startup.openLoginItemsSettings() }.buttonStyle(OutlineButtonStyle())
                }
                if startup.items.isEmpty {
                    Text("Nothing extra starts with your Mac.").font(.callout).foregroundStyle(Theme.dim)
                } else {
                    ForEach(startup.items.prefix(4)) { item in
                        HStack(spacing: 10) {
                            AppIcon(image: item.icon, fallback: "gearshape.2.fill")
                            Text(item.name).lineLimit(1)
                            Spacer()
                            Circle().fill(item.enabled ? Theme.accent : Color.gray).frame(width: 8, height: 8)
                        }
                        .font(.system(size: 13))
                        .help(item.label)
                    }
                    if startup.items.count > 4 {
                        Text("+ \(startup.items.count - 4) more").font(.caption).foregroundStyle(Theme.dim)
                    }
                }
            }
        }
    }

    private var appsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Busiest Apps").font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Text("CPU").font(.caption).foregroundStyle(Theme.dim).frame(width: 46, alignment: .trailing)
                    Text("Memory").font(.caption).foregroundStyle(Theme.dim).frame(width: 64, alignment: .trailing)
                }
                ForEach(system.topApps.prefix(5)) { app in
                    HStack(spacing: 10) {
                        AppIcon(image: app.icon, fallback: "app.fill")
                        Text(app.name).lineLimit(1)
                        Spacer()
                        Text(String(format: "%.1f%%", app.cpu)).monospacedDigit()
                            .foregroundStyle(app.cpu > 50 ? Theme.coral : .white.opacity(0.85))
                            .frame(width: 52, alignment: .trailing)
                        Text(formatBytes(app.bytes)).monospacedDigit().foregroundStyle(Theme.dim)
                            .frame(width: 64, alignment: .trailing)
                    }
                    .font(.system(size: 13))
                    .contentShape(Rectangle())
                    .contextMenu { Button("Quit \(app.name)") { system.quit(app) } }
                }
            }
        }
    }

    // MARK: windows

    private func openCleaner() {
        Windows.show("cleaner", title: "Sweeply Cache Crusher", size: CGSize(width: 560, height: 620)) {
            CleanerView().environmentObject(disk)
        }
    }

    private func openMemory() {
        Windows.show("memory", title: "Sweeply RAM Rinse", size: CGSize(width: 520, height: 600)) {
            MemoryDetailView().environmentObject(system)
        }
    }

    private func openMap() {
        map.windowOpened()   // show the saved map at once and refresh it, even when the window is reused
        Windows.show("map", title: "Sweeply Drive Diver", size: CGSize(width: 1040, height: 680)) {
            DiskMapView().environmentObject(map)
        }
    }
}

// MARK: - Small building blocks

struct Tile: View {
    let icon: String
    let title: String
    let value: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Card(padding: 10) {
                VStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Image(systemName: icon).font(.system(size: 26)).foregroundStyle(tint)
                    Text(title).font(.system(size: 14, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Text(value).font(.system(size: 13)).foregroundStyle(Theme.dim)
                        .lineLimit(1).minimumScaleFactor(0.7).monospacedDigit()
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.plain)
    }
}

struct UsageBar: View {
    let fraction: Double
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule()
                    .fill(LinearGradient(colors: [Theme.accent, Theme.accent2, fraction > 0.9 ? Theme.coral : Theme.accent2],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(height, geo.size.width * fraction))
            }
        }
        .frame(height: height)
    }
}

struct AppIcon: View {
    let image: NSImage?
    let fallback: String

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: fallback).resizable().scaledToFit().padding(2).foregroundStyle(Theme.dim)
            }
        }
        .frame(width: 20, height: 20)
    }
}

struct Ring: View {
    let fraction: Double
    let color: Color
    var lineWidth: CGFloat = 14

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.1), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(AngularGradient(colors: [color.opacity(0.6), color], center: .center),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

// MARK: - Cache Crusher window

struct CleanerView: View {
    @EnvironmentObject var disk: DiskCleaner

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cache Crusher").font(.system(size: 26, weight: .bold))
                    Text("Tick what to clean. Nothing is removed until you confirm.")
                        .font(.callout).foregroundStyle(Theme.dim)
                }
                Spacer()
                Button(disk.isScanning ? "Scanning…" : "Rescan") { disk.scan() }
                    .buttonStyle(OutlineButtonStyle())
                    .disabled(disk.isScanning || disk.isCleaning)
            }

            ScrollView {
                VStack(spacing: 8) {
                    ForEach($disk.categories) { $cat in
                        CategoryRow(cat: $cat) { disk.openFullDiskAccessSettings() }
                    }
                }
            }

            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Include old Downloads (moved to Trash, not deleted)", isOn: $disk.includeDownloads)
                    Stepper("Downloads older than \(disk.downloadDays) days", value: $disk.downloadDays, in: 30...720, step: 30)
                        .disabled(!disk.includeDownloads)
                    Stepper("Logs older than \(disk.logDays) days", value: $disk.logDays, in: 1...365)
                    Text("Changes apply on the next Rescan.").font(.caption).foregroundStyle(Theme.dim)
                }
                .font(.callout)
            }
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                if let msg = disk.lastResult {
                    Label(msg, systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(Theme.accent)
                }
                Spacer()
                Button(disk.isCleaning ? "Cleaning…" : "Clean \(formatBytes(disk.selectedBytes))") {
                    disk.cleanSelected()
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(disk.selectedBytes == 0 || disk.isScanning || disk.isCleaning)
                .opacity(disk.selectedBytes == 0 ? 0.5 : 1)
            }
        }
        .padding(.horizontal, 22).padding(.bottom, 20).padding(.top, 36)
        .frame(minWidth: 520, minHeight: 560)
        .background(Theme.background)
        .onAppear { disk.scanIfStale() }
    }
}

private struct CategoryRow: View {
    @Binding var cat: CleanCategory
    let openSettings: () -> Void

    private var icon: String {
        switch cat.id {
        case "caches": return "archivebox.fill"
        case "logs": return "doc.text.fill"
        case "trash": return "trash.fill"
        case "xcode", "sim": return "hammer.fill"
        case "npm": return "shippingbox.fill"
        case "downloads": return "arrow.down.circle.fill"
        default: return "folder.fill"
        }
    }

    var body: some View {
        Card(padding: 12) {
            HStack(spacing: 12) {
                Toggle("", isOn: $cat.selected)
                    .toggleStyle(.checkbox).labelsHidden()
                    .disabled(cat.items.isEmpty || cat.blockedByPrivacy)
                Image(systemName: icon).font(.system(size: 18)).foregroundStyle(Theme.accent).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(cat.title).font(.system(size: 14, weight: .semibold))
                    if cat.blockedByPrivacy {
                        Button("Needs Full Disk Access…", action: openSettings)
                            .buttonStyle(.link).font(.caption)
                    } else {
                        Text(cat.detail).font(.caption).foregroundStyle(Theme.dim)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(cat.items.isEmpty ? "—" : formatBytes(cat.bytes))
                        .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(cat.items.isEmpty ? Theme.dim : Theme.sizeColor(cat.bytes))
                    if !cat.items.isEmpty {
                        Text("\(cat.items.count) items").font(.caption2).foregroundStyle(Theme.dim)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - RAM Rinse window

struct MemoryDetailView: View {
    @EnvironmentObject var system: SystemMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("RAM Rinse").font(.system(size: 26, weight: .bold))

            HStack(spacing: 22) {
                ZStack {
                    Ring(fraction: system.memoryUsedFraction, color: system.pressureColor)
                    VStack(spacing: 2) {
                        Text("\(Int(system.memoryUsedFraction * 100))%").font(.system(size: 26, weight: .bold)).monospacedDigit()
                        Text("in use").font(.caption).foregroundStyle(Theme.dim)
                    }
                }
                .frame(width: 130, height: 130)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Circle().fill(system.pressureColor).frame(width: 9, height: 9)
                        Text("Pressure: \(system.pressure.rawValue)").font(.system(size: 14, weight: .semibold))
                    }
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                        GridRow { Text("Apps").foregroundStyle(Theme.dim); Text(formatBytes(system.appMemory)) }
                        GridRow { Text("Wired").foregroundStyle(Theme.dim); Text(formatBytes(system.wired)) }
                        GridRow { Text("Compressed").foregroundStyle(Theme.dim); Text(formatBytes(system.compressed)) }
                        GridRow { Text("Cached files").foregroundStyle(Theme.dim); Text(formatBytes(system.cached)) }
                        GridRow { Text("Swap used").foregroundStyle(Theme.dim); Text(formatBytes(system.swapUsed)) }
                        GridRow { Text("Total").foregroundStyle(Theme.dim); Text(formatBytes(system.total)) }
                    }
                    .font(.system(size: 13)).monospacedDigit()
                }
            }

            Text(system.pressure == .normal
                 ? "Your Mac has enough memory right now. Cached files are reused instantly and don't need clearing."
                 : "Memory is tight. Quitting a heavy app below is the most effective fix.")
                .font(.callout).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)

            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Apps using the most memory").font(.system(size: 15, weight: .semibold))
                    ForEach(system.topByMemory.prefix(8)) { app in
                        HStack(spacing: 10) {
                            AppIcon(image: app.icon, fallback: "app.fill")
                            Text(app.name).lineLimit(1)
                            Spacer()
                            Text(formatBytes(app.bytes)).monospacedDigit().foregroundStyle(Theme.sizeColor(app.bytes))
                            Button("Quit") { system.quit(app) }.buttonStyle(OutlineButtonStyle())
                        }
                        .font(.system(size: 13))
                    }
                }
            }

            HStack {
                Button("Purge Disk Cache…") { system.purge() }
                    .buttonStyle(OutlineButtonStyle())
                    .help("Runs macOS's purge command. Needs your password. Rarely needed.")
                if let msg = system.purgeMessage {
                    Text(msg).font(.caption).foregroundStyle(Theme.dim)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 22).padding(.bottom, 20).padding(.top, 36)
        .frame(minWidth: 480, minHeight: 560, alignment: .topLeading)
        .background(Theme.background)
    }
}
