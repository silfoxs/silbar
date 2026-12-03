import Foundation

struct MetricReading<Value: Sendable>: Sendable {
    private(set) var value: Value?
    private(set) var sampledAt: Date?
    private(set) var unavailable = false

    var isStale: Bool { unavailable && value != nil }
    var statusText: String? {
        if isStale { return "数据暂未更新" }
        if unavailable { return "暂不可用" }
        return value == nil ? "采样中" : nil
    }

    mutating func record(_ value: Value?, warmingUp: Bool = false) {
        if let value {
            self.value = value
            sampledAt = .now
            unavailable = false
        } else {
            unavailable = !warmingUp || self.value != nil
        }
    }
}

struct MetricSnapshot: Sendable {
    var cpu = MetricReading<SystemStatsProvider.CPUUsage>()
    var temperature = MetricReading<Double>()
    var memory = MetricReading<Double>()
    var storage = MetricReading<Double>()
    var network = MetricReading<InterfaceBytes>()
    var networkHistory: [NetworkSample] = []
    var networkProcesses = MetricReading<[ProcessNetworkUsage]>()
    var memoryProcesses = MetricReading<[ProcessMemoryUsage]>()
    var cpuProcesses = MetricReading<[ProcessCPUUsage]>()

    var cpuPercent: Double? { cpu.value?.overall }
    var cpuTemperatureCelsius: Double? { temperature.value }
    var memoryPercent: Double? { memory.value }
    var storagePercent: Double? { storage.value }
    var uploadBytesPerSecond: UInt64? { network.value?.upload }
    var downloadBytesPerSecond: UInt64? { network.value?.download }
    var topNetworkApps: [ProcessNetworkUsage] { networkProcesses.value ?? [] }
    var topMemoryApps: [ProcessMemoryUsage] { memoryProcesses.value ?? [] }
    var topCPUApps: [ProcessCPUUsage] { cpuProcesses.value ?? [] }
    var coreUsages: [Double] { cpu.value?.cores ?? [] }
}

struct NetworkSample: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let uploadBytesPerSecond: UInt64
    let downloadBytesPerSecond: UInt64
}

struct ProcessNetworkUsage: Sendable {
    let pid: Int32?
    let name: String
    let uploadBytesPerSecond: UInt64
    let downloadBytesPerSecond: UInt64
    var identity: String? = nil

    var totalBytesPerSecond: UInt64 {
        uploadBytesPerSecond + downloadBytesPerSecond
    }
}

struct ProcessMemoryUsage: Sendable {
    let pid: Int32?
    let name: String
    let memoryBytes: UInt64
    var identity: String? = nil
}

struct ProcessCPUUsage: Sendable {
    let pid: Int32?
    let name: String
    let cpuPercent: Double
}
