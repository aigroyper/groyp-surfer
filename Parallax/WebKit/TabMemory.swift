import Foundation
import WebKit
import Darwin

/// Reads how much memory a tab's Web Content process uses. WebKit has no public call for the
/// process id, so this asks for `_webProcessIdentifier` when the web view answers to it, and
/// reads the footprint with `proc_pid_rusage`. Either step can be unavailable (an older WebKit,
/// or the sandbox refusing). Callers then show no number. Tabs on one site can share a process,
/// so those tabs show the same figure.
@MainActor
enum TabMemory {
    /// A tab above this (1.5 GB) gets a notice, once per page.
    static let warningBytes: UInt64 = 1_500_000_000

    static func processID(of webView: WKWebView) -> pid_t? {
        let selector = NSSelectorFromString("_webProcessIdentifier")
        guard webView.responds(to: selector),
              let value = webView.value(forKey: "_webProcessIdentifier") as? NSNumber else { return nil }
        let pid = value.int32Value
        return pid > 0 ? pid : nil
    }

    /// Physical footprint in bytes, the number Activity Monitor shows as Memory. The sandbox
    /// refuses that for Web Content processes, so those report resident memory instead.
    nonisolated static func footprint(of pid: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        if result == 0, info.ri_phys_footprint > 0 { return info.ri_phys_footprint }
        // The sandbox can refuse rusage for another process but still answer task info.
        var task = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size, task.pti_resident_size > 0 else { return nil }
        return task.pti_resident_size
    }

    static func footprint(of tab: BrowserTab) -> UInt64? {
        guard !tab.isAsleep, let pid = processID(of: tab.webView) else { return nil }
        return footprint(of: pid)
    }

    /// The browser's own process.
    static var appFootprint: UInt64? { footprint(of: getpid()) }

    static func format(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }
}
