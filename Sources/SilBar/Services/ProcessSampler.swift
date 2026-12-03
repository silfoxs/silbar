import Darwin
import Foundation
import OSLog

struct ProcessUsageSample: Sendable {
    var cpu: [ProcessCPUUsage]?
    var memory: [ProcessMemoryUsage]?
    var cpuWarmingUp: Bool
}

actor ProcessSampler {
    private var previous: (time: ContinuousClock.Instant, counters: [pid_t: ProcessCounter])?
    private var generation: UUID?

    func sample(generation: UUID) -> ProcessUsageSample {
        if self.generation != generation {
            self.generation = generation
            previous = nil
        }
        let now = ContinuousClock.now
        var current: [pid_t: ProcessCounter] = [:]
        var cpu: [(pid_t, Double)] = []
        var memory: [String: ProcessMemoryUsage] = [:]
        var representativeSize: [String: UInt64] = [:]
        let interval = previous.map { seconds($0.time.duration(to: now)) }

        for pid in Self.listPIDs() where pid > 0 {
            var info = proc_taskallinfo()
            let size = Int32(MemoryLayout<proc_taskallinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size else { continue }

            let counter = ProcessCounter(startSeconds: info.pbsd.pbi_start_tvsec,
                                         startMicroseconds: info.pbsd.pbi_start_tvusec,
                                         cpuTime: info.ptinfo.pti_total_user + info.ptinfo.pti_total_system)
            current[pid] = counter
            if let old = previous?.counters[pid], let interval, interval >= 0.1,
               counter.startSeconds == old.startSeconds, counter.startMicroseconds == old.startMicroseconds,
               counter.cpuTime >= old.cpuTime {
                let percent = Double(counter.cpuTime - old.cpuTime) / (interval * 1e9) * 100
                if percent > 0.1 { cpu.append((pid, percent)) }
            }

            let bytes = info.ptinfo.pti_resident_size
            guard bytes > 0 else { continue }
            let identity = processIdentity(pid: pid)
            let representative = bytes > representativeSize[identity.key, default: 0] ? pid : memory[identity.key]?.pid
            memory[identity.key] = ProcessMemoryUsage(pid: representative, name: identity.name,
                                                     memoryBytes: (memory[identity.key]?.memoryBytes ?? 0) + bytes,
                                                     identity: identity.key)
            representativeSize[identity.key] = max(bytes, representativeSize[identity.key, default: 0])
        }

        let cpuWarmingUp = previous == nil && !current.isEmpty
        let cpuRows: [ProcessCPUUsage]? = previous == nil || current.isEmpty ? nil : cpu.sorted { $0.1 > $1.1 }.prefix(10).map {
            ProcessCPUUsage(pid: $0.0, name: processIdentity(pid: $0.0).name, cpuPercent: $0.1)
        }
        if !current.isEmpty { previous = (now, current) }

        let memoryRows = Array(memory.values.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(15))
        return ProcessUsageSample(cpu: cpuRows, memory: memoryRows.isEmpty ? Self.memoryFromPS() : memoryRows,
                                  cpuWarmingUp: cpuWarmingUp)
    }

    private static func listPIDs() -> [pid_t] {
        let size = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard size > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(size) / MemoryLayout<pid_t>.stride + 32)
        let used = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_ALL_PIDS), 0, $0.baseAddress, Int32($0.count))
        }
        return Array(pids.prefix(max(0, Int(used)) / MemoryLayout<pid_t>.stride))
    }

    private static func memoryFromPS() -> [ProcessMemoryUsage]? {
        guard let data = try? LocalCommand.run("/bin/ps", arguments: ["-axo", "pid=,rss=,comm="], timeout: .seconds(2)) else {
            return nil
        }
        let rows = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line -> ProcessMemoryUsage? in
            let fields = line.split(maxSplits: 2, whereSeparator: \.isWhitespace)
            guard fields.count == 3, let pid = pid_t(fields[0]), let rss = UInt64(fields[1]) else { return nil }
            return ProcessMemoryUsage(pid: pid, name: URL(fileURLWithPath: String(fields[2])).lastPathComponent,
                                      memoryBytes: rss * 1_024)
        }
        return rows.isEmpty ? nil : Array(rows.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(15))
    }
}

actor ProcessNetworkSampler {
    private static let log = Logger(subsystem: "com.silfoxs.silbar", category: "process-network")
    private var previous: (time: ContinuousClock.Instant, counters: [String: InterfaceBytes])?
    private var generation: UUID?

    func sample(generation: UUID) -> (rows: [ProcessNetworkUsage]?, warmingUp: Bool) {
        if self.generation != generation {
            self.generation = generation
            previous = nil
        }
        let data: Data
        do {
            data = try LocalCommand.run("/usr/bin/nettop", arguments: ["-P", "-L", "1", "-x", "-n"], timeout: .seconds(2))
        } catch {
            Self.log.error("nettop failed: \(String(describing: error), privacy: .public)")
            return (nil, false)
        }
        let now = ContinuousClock.now
        var current: [String: InterfaceBytes] = [:]
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        for line in lines {
            let columns = line.split(separator: ",", omittingEmptySubsequences: false)
            guard columns.count >= 6,
                  let received = UInt64(columns[4].trimmingCharacters(in: .whitespaces)),
                  let sent = UInt64(columns[5].trimmingCharacters(in: .whitespaces)) else { continue }
            let name = columns[1].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            current[name, default: .init()].upload += sent
            current[name, default: .init()].download += received
        }
        guard !current.isEmpty else { return (nil, false) }
        defer { previous = (now, current) }
        guard let previous else { return (nil, true) }
        let interval = seconds(previous.time.duration(to: now))
        guard interval >= 0.1 else { return (nil, false) }

        var grouped: [String: ProcessNetworkUsage] = [:]
        for (name, bytes) in current {
            guard let old = previous.counters[name], bytes.upload >= old.upload, bytes.download >= old.download
            else { continue }
            let upload = UInt64(Double(bytes.upload - old.upload) / interval)
            let download = UInt64(Double(bytes.download - old.download) / interval)
            guard upload > 0 || download > 0 else { continue }

            let split = name.lastIndex(of: ".")
            let pid = split.flatMap { pid_t(name[name.index(after: $0)...]) }
            let fallback = pid == nil ? name : split.map { String(name[..<$0]) } ?? name
            let identity = processIdentity(pid: pid, fallback: fallback)
            let existing = grouped[identity.key]
            grouped[identity.key] = ProcessNetworkUsage(
                pid: existing?.pid ?? pid, name: identity.name,
                uploadBytesPerSecond: upload + (existing?.uploadBytesPerSecond ?? 0),
                downloadBytesPerSecond: download + (existing?.downloadBytesPerSecond ?? 0),
                identity: identity.key
            )
        }
        return (Array(grouped.values.sorted { $0.totalBytesPerSecond > $1.totalBytesPerSecond }.prefix(10)), false)
    }
}

private struct ProcessCounter {
    let startSeconds: UInt64
    let startMicroseconds: UInt64
    let cpuTime: UInt64
}

private func seconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
}

private func processIdentity(pid: pid_t?, fallback: String? = nil) -> (key: String, name: String) {
    guard let pid else { return (fallback ?? "", fallback ?? "") }
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
    if length > 0 {
        let path = String(decoding: buffer.prefix(Int(length)).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let url = URL(fileURLWithPath: path)
        let components = url.pathComponents
        if let bundleEnd = components.firstIndex(where: { $0.hasSuffix(".app") }) {
            let bundlePath = NSString.path(withComponents: Array(components[...bundleEnd]))
            return (bundlePath, String(components[bundleEnd].dropLast(4)))
        }
        return (path, url.lastPathComponent)
    }
    if let fallback { return ("pid:\(pid)", fallback) }
    let nameLength = proc_name(pid, &buffer, UInt32(buffer.count))
    let name = nameLength > 0
        ? String(decoding: buffer.prefix(Int(nameLength)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        : String(pid)
    return ("pid:\(pid)", name)
}
