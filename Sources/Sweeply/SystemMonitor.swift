import Foundation
import AppKit
import SwiftUI
import Darwin

/// Live system numbers: startup disk space, memory, swap, and the busiest apps.
/// Reads only what macOS itself reports. "Used" memory is not bad on macOS;
/// pressure and swap are the signals that matter.
@MainActor
final class SystemMonitor: ObservableObject {
    enum Pressure: String { case normal = "Normal", warning = "Elevated", critical = "High" }

    struct AppUsage: Identifiable {
        let id: pid_t
        let name: String
        let icon: NSImage?
        let bytes: Int64
        let cpu: Double
        let app: NSRunningApplication
    }

    // Startup disk
    @Published var volumeName = "Macintosh HD"
    @Published var volumeTotal: Int64 = 0
    @Published var volumeFree: Int64 = 0

    // Memory
    @Published var total: Int64 = Int64(ProcessInfo.processInfo.physicalMemory)
    @Published var appMemory: Int64 = 0
    @Published var wired: Int64 = 0
    @Published var compressed: Int64 = 0
    @Published var cached: Int64 = 0
    @Published var swapUsed: Int64 = 0
    @Published var pressure: Pressure = .normal

    // Apps, busiest first
    @Published var topApps: [AppUsage] = []
    @Published var purgeMessage: String?

    private var timer: Timer?
    private var lastCPU: [pid_t: (cpu: UInt64, wall: UInt64)] = [:]

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    var memoryUsedFraction: Double {
        total > 0 ? min(1, Double(appMemory + wired + compressed) / Double(total)) : 0
    }

    var diskUsedFraction: Double {
        volumeTotal > 0 ? min(1, Double(volumeTotal - volumeFree) / Double(volumeTotal)) : 0
    }

    var pressureColor: Color {
        switch pressure {
        case .normal: return Theme.accent
        case .warning: return Theme.amber
        case .critical: return Theme.coral
        }
    }

    func refresh() {
        readVolume()
        readVMStats()
        readSwap()
        readPressure()
        readTopApps()
    }

    private func readVolume() {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeTotalCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys) else { return }
        volumeName = v.volumeLocalizedName ?? "Macintosh HD"
        volumeTotal = Int64(v.volumeTotalCapacity ?? 0)
        volumeFree = v.volumeAvailableCapacityForImportantUsage ?? 0
    }

    private func readVMStats() {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        let page = Int64(vm_kernel_page_size)
        let internalPages = Int64(stats.internal_page_count) - Int64(stats.purgeable_count)
        appMemory = max(0, internalPages) * page
        wired = Int64(stats.wire_count) * page
        compressed = Int64(stats.compressor_page_count) * page
        cached = (Int64(stats.external_page_count) + Int64(stats.purgeable_count)) * page
    }

    private func readSwap() {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            swapUsed = Int64(swap.xsu_used)
        }
    }

    private func readPressure() {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            switch level {
            case 4: pressure = .critical
            case 2: pressure = .warning
            default: pressure = .normal
            }
        }
    }

    /// Memory footprint and CPU share of each visible app's main process.
    /// CPU is measured between two refreshes, so it shows after ~3 seconds.
    /// Helper processes (e.g. browser tabs) are not included yet.
    private func readTopApps() {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular
        }
        let now = mach_absolute_time()
        var usage: [AppUsage] = []
        var seen: [pid_t: (cpu: UInt64, wall: UInt64)] = [:]
        for app in apps {
            let pid = app.processIdentifier
            var info = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            guard ok == 0 else { continue }
            // CPU times and mach_absolute_time share the same tick unit, so the ratio is the CPU share.
            let cpuTicks = info.ri_user_time &+ info.ri_system_time
            var cpu = 0.0
            if let prev = lastCPU[pid], cpuTicks >= prev.cpu, now > prev.wall {
                cpu = Double(cpuTicks - prev.cpu) / Double(now - prev.wall) * 100
            }
            seen[pid] = (cpuTicks, now)
            usage.append(AppUsage(id: pid, name: app.localizedName ?? "Unknown", icon: app.icon,
                                  bytes: Int64(info.ri_phys_footprint), cpu: cpu, app: app))
        }
        lastCPU = seen
        topApps = usage.sorted { ($0.cpu, $0.bytes) > ($1.cpu, $1.bytes) }
    }

    var topByMemory: [AppUsage] { topApps.sorted { $0.bytes > $1.bytes } }

    /// Asks the app to quit normally, so it can save work or ask about unsaved files.
    func quit(_ usage: AppUsage) {
        usage.app.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refresh() }
    }

    /// Runs macOS's own `purge`, which drops the disk cache. Needs an admin
    /// password. Rarely helps: macOS drops that cache itself when needed.
    func purge() {
        let before = cached
        NSApp.activate(ignoringOtherApps: true)
        let script = NSAppleScript(source: "do shell script \"/usr/sbin/purge\" with administrator privileges")
        var error: NSDictionary?
        script?.executeAndReturnError(&error)
        if error != nil {
            purgeMessage = "Purge was cancelled."
        } else {
            refresh()
            purgeMessage = "Dropped about \(formatBytes(max(0, before - cached))) of disk cache."
        }
    }
}
