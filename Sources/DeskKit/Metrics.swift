import Darwin
import Foundation

/// Running totals from the kernel.
public struct SystemCounters: Equatable, Sendable {
    public var cpuBusy: UInt64 = 0
    public var cpuTotal: UInt64 = 0
    public var memoryUsed: UInt64 = 0
    public var memoryTotal: UInt64 = 0
    public var received: UInt64 = 0
    public var sent: UInt64 = 0
    public var time: Double = 0
    public init() {}

    public static func read() -> SystemCounters {
        var c = SystemCounters()
        c.time = ProcessInfo.processInfo.systemUptime
        c.memoryTotal = ProcessInfo.processInfo.physicalMemory
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        var load = host_cpu_load_info()
        var n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let r1 = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &n) }
        }
        if r1 == KERN_SUCCESS {
            let t = load.cpu_ticks // user, system, idle, nice
            c.cpuBusy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)
            c.cpuTotal = c.cpuBusy + UInt64(t.2)
        }

        var vm = vm_statistics64()
        n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r2 = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(host, HOST_VM_INFO64, $0, &n) }
        }
        if r2 == KERN_SUCCESS {
            // Activity Monitor's "memory used": app + wired + compressed.
            let app = UInt64(vm.internal_page_count) - min(UInt64(vm.purgeable_count), UInt64(vm.internal_page_count))
            c.memoryUsed = (app + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * UInt64(getpagesize())
        }
        (c.received, c.sent) = network()
        return c
    }

    /// Wi-Fi and Ethernet only, so VPN traffic is not counted twice.
    private static func network() -> (UInt64, UInt64) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return (0, 0) }
        var buf = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buf, &length, nil, 0) == 0 else { return (0, 0) }
        var rx: UInt64 = 0, tx: UInt64 = 0
        buf.withUnsafeBytes { raw in
            var p = 0
            while p + MemoryLayout<if_msghdr>.size <= length {
                let h = raw.loadUnaligned(fromByteOffset: p, as: if_msghdr.self)
                guard h.ifm_msglen > 0 else { break }
                if Int32(h.ifm_type) == RTM_IFINFO2, p + MemoryLayout<if_msghdr2>.size <= length {
                    let m = raw.loadUnaligned(fromByteOffset: p, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(m.ifm_index), &name) != nil, String(cString: name).hasPrefix("en") {
                        rx += m.ifm_data.ifi_ibytes; tx += m.ifm_data.ifi_obytes
                    }
                }
                p += Int(h.ifm_msglen)
            }
        }
        return (rx, tx)
    }
}

public struct SystemMetrics: Equatable, Sendable {
    /// 0...1
    public var cpu: Double = 0
    public var memoryUsed: UInt64 = 0
    public var memoryTotal: UInt64 = 0
    /// Bytes per second.
    public var down: Double = 0
    public var up: Double = 0
    public init() {}

    public init(from a: SystemCounters, to b: SystemCounters) {
        // Counters can wrap or restart: treat a decrease as nothing.
        func delta(_ x: UInt64, _ y: UInt64) -> Double { y >= x ? Double(y - x) : 0 }
        let total = delta(a.cpuTotal, b.cpuTotal), dt = b.time - a.time
        cpu = total > 0 ? min(delta(a.cpuBusy, b.cpuBusy) / total, 1) : 0
        memoryUsed = b.memoryUsed; memoryTotal = b.memoryTotal
        if dt > 0 { down = delta(a.received, b.received) / dt; up = delta(a.sent, b.sent) / dt }
    }

    public static func rate(_ bytesPerSecond: Double) -> String {
        switch bytesPerSecond {
        case ..<1_000: return String(format: "%.0f B/s", bytesPerSecond)
        case ..<1_000_000: return String(format: "%.0f KB/s", bytesPerSecond / 1_000)
        case ..<1_000_000_000: return String(format: "%.1f MB/s", bytesPerSecond / 1_000_000)
        default: return String(format: "%.2f GB/s", bytesPerSecond / 1_000_000_000)
        }
    }
}
