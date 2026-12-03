import Darwin
import Foundation

struct InterfaceBytes: Sendable, Equatable {
    var upload: UInt64 = 0
    var download: UInt64 = 0
}

struct NetworkInterfaceSampler {
    private var previous: (counters: [String: InterfaceBytes], timestamp: ContinuousClock.Instant)?

    mutating func sampleSpeed() -> InterfaceBytes? {
        guard let counters = Self.readCounters() else { return nil }
        let now = ContinuousClock.now
        defer { previous = (counters, now) }
        guard let previous else { return nil }
        return Self.speed(from: previous.counters, to: counters, over: previous.timestamp.duration(to: now))
    }

    static func speed(from previous: [String: InterfaceBytes], to current: [String: InterfaceBytes], over duration: Duration) -> InterfaceBytes? {
        let components = duration.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
        guard seconds >= 0.1 else { return nil }

        var total = InterfaceBytes()
        for (interface, bytes) in current {
            guard let baseline = previous[interface],
                  bytes.upload >= baseline.upload, bytes.download >= baseline.download else { continue }
            total.upload += bytes.upload - baseline.upload
            total.download += bytes.download - baseline.download
        }
        return InterfaceBytes(upload: UInt64(Double(total.upload) / seconds),
                              download: UInt64(Double(total.download) / seconds))
    }

    private static func readCounters() -> [String: InterfaceBytes]? {
        // IFLIST2 exposes 64-bit byte counters, unlike getifaddrs' if_data.
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard bytes.withUnsafeMutableBytes({ sysctl(&mib, u_int(mib.count), $0.baseAddress, &size, nil, 0) }) == 0 else {
            return nil
        }
        return bytes.withUnsafeBytes { buffer in
            var result: [String: InterfaceBytes] = [:]
            var offset = 0
            while offset + 4 <= size {
                let length = Int(buffer.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length >= 4, length <= size - offset else { return nil }
                defer { offset += length }
                guard buffer[offset + 3] == UInt8(RTM_IFINFO2), length >= MemoryLayout<if_msghdr2>.size else { continue }
                let entry = buffer.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                let flags = entry.ifm_flags
                guard flags & (IFF_UP | IFF_RUNNING) == (IFF_UP | IFF_RUNNING),
                      flags & (IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { continue }
                var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                guard if_indextoname(UInt32(entry.ifm_index), &name) != nil else { continue }
                let interface = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                // Include macOS Ethernet/Wi-Fi interfaces and exclude bridges, peer links and tunnels.
                guard interface.hasPrefix("en") else { continue }
                result["\(interface):\(entry.ifm_index)"] = InterfaceBytes(upload: entry.ifm_data.ifi_obytes,
                                                                           download: entry.ifm_data.ifi_ibytes)
            }
            return result
        }
    }
}
