import Darwin
import Foundation

struct SystemStatsProvider {
    private var previousCPUInfo: [CPUInfo]?

    struct CPUUsage: Sendable {
        let overall: Double
        let cores: [Double]
    }

    mutating func cpuUsage() -> CPUUsage? {
        let current = readCPUInfo()
        guard !current.isEmpty else { return nil }
        defer { previousCPUInfo = current }
        guard let previousCPUInfo else { return nil }
        return Self.usage(from: previousCPUInfo, to: current)
    }

    static func usage(from previous: [CPUInfo], to current: [CPUInfo]) -> CPUUsage? {
        guard previous.count == current.count else { return nil }
        var totalBusy: UInt64 = 0
        var totalTicks: UInt64 = 0
        let cores = zip(previous, current).map { old, new in
            // Mach exposes 32-bit unsigned ticks through integer_t slots.
            let busy = UInt64(new.user &- old.user) + UInt64(new.system &- old.system) + UInt64(new.nice &- old.nice)
            let ticks = busy + UInt64(new.idle &- old.idle)
            totalBusy += busy
            totalTicks += ticks
            return ticks == 0 ? 0 : Double(busy) / Double(ticks) * 100
        }
        guard totalTicks > 0 else { return nil }
        return CPUUsage(overall: Double(totalBusy) / Double(totalTicks) * 100, cores: cores)
    }

    func memoryPercent() -> Double? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)

        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPointer in
                host_statistics64(host, HOST_VM_INFO64, reboundPointer, &count)
            }
        }

        guard result == KERN_SUCCESS else {
            return nil
        }

        var hostPageSize = vm_size_t(0)
        guard host_page_size(host, &hostPageSize) == KERN_SUCCESS else { return nil }
        let pageSize = UInt64(hostPageSize)
        let active = UInt64(stats.active_count) * pageSize
        let wired = UInt64(stats.wire_count) * pageSize
        let compressed = UInt64(stats.compressor_page_count) * pageSize
        let inactive = UInt64(stats.inactive_count) * pageSize
        let speculative = UInt64(stats.speculative_count) * pageSize
        let free = UInt64(stats.free_count) * pageSize

        let used = active + wired + compressed
        let total = used + inactive + speculative + free

        guard total > 0 else {
            return nil
        }

        return Double(used) / Double(total) * 100
    }

    func storagePercent() -> Double? {
        do {
            let values = try URL(fileURLWithPath: NSHomeDirectory())
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
            guard
                let available = values.volumeAvailableCapacityForImportantUsage,
                let total = values.volumeTotalCapacity,
                total > 0
            else {
                return nil
            }

            return min(100, max(0, (Double(total) - Double(available)) / Double(total) * 100))
        } catch {
            return nil
        }
    }

    private func readCPUInfo() -> [CPUInfo] {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var cpuInfo: processor_info_array_t?
        var processorCount: natural_t = 0
        var infoCount: mach_msg_type_number_t = 0

        let result = host_processor_info(
            host,
            PROCESSOR_CPU_LOAD_INFO,
            &processorCount,
            &cpuInfo,
            &infoCount
        )

        guard result == KERN_SUCCESS, let cpuInfo else {
            return []
        }

        defer {
            let size = vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: cpuInfo)), size)
        }

        let buffer = UnsafeBufferPointer(start: cpuInfo, count: Int(infoCount))
        var cpus: [CPUInfo] = []

        for index in 0..<Int(processorCount) {
            let offset = index * Int(CPU_STATE_MAX)
            guard offset + Int(CPU_STATE_MAX) <= buffer.count else {
                continue
            }

            cpus.append(
                CPUInfo(
                    user: UInt32(bitPattern: buffer[offset + Int(CPU_STATE_USER)]),
                    system: UInt32(bitPattern: buffer[offset + Int(CPU_STATE_SYSTEM)]),
                    idle: UInt32(bitPattern: buffer[offset + Int(CPU_STATE_IDLE)]),
                    nice: UInt32(bitPattern: buffer[offset + Int(CPU_STATE_NICE)])
                )
            )
        }

        return cpus
    }
}

struct CPUInfo {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32
}
