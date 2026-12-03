import AppKit
import Combine
import Foundation
import OSLog

@MainActor
final class SystemMonitor: ObservableObject {
    enum Panel {
        case dashboard, network, cpu, memory
    }

    @Published private(set) var snapshot = MetricSnapshot()

    private enum Job: CaseIterable {
        case fast, memory, storage, temperature, processes, networkProcesses

        var interval: Duration {
            switch self {
            case .fast: .seconds(1)
            case .memory: .seconds(2)
            case .storage: .seconds(30)
            case .temperature, .processes: .seconds(5)
            case .networkProcesses: .seconds(7)
            }
        }
    }

    private let log = Logger(subsystem: "com.silfoxs.silbar", category: "sampling")
    private let system = FastSystemSampler()
    private let temperature = CPUTemperatureSampler()
    private let processes = ProcessSampler()
    private let networkProcesses = ProcessNetworkSampler()
    private var timer: Timer?
    private var workspaceEvents: Set<AnyCancellable> = []
    private var inFlight: Set<Job> = []
    private var nextSample: [Job: ContinuousClock.Instant] = [:]
    private var generation = UUID()
    private var processGeneration = UUID()
    private var networkProcessGeneration = UUID()
    private var sleeping = false
    private var visiblePanel: Panel?
    private var dashboardShowsMetrics = true

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        let notifications = NSWorkspace.shared.notificationCenter
        notifications.publisher(for: NSWorkspace.willSleepNotification).sink { [weak self] _ in
            Task { @MainActor in
                self?.sleeping = true
                self?.resetBaselines()
            }
        }.store(in: &workspaceEvents)
        notifications.publisher(for: NSWorkspace.didWakeNotification).sink { [weak self] _ in
            Task { @MainActor in
                self?.sleeping = false
                self?.resetBaselines()
                self?.refresh()
            }
        }.store(in: &workspaceEvents)
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        workspaceEvents.removeAll()
        sleeping = false
        resetBaselines()
    }

    func setVisiblePanel(_ panel: Panel?) {
        updateRankingDemand { visiblePanel = panel }
    }

    func setDashboardShowsMetrics(_ showsMetrics: Bool) {
        updateRankingDemand { dashboardShowsMetrics = showsMetrics }
    }

    private func wants(_ job: Job) -> Bool {
        let dashboard = visiblePanel == .dashboard && dashboardShowsMetrics
        switch job {
        case .processes: return dashboard || visiblePanel == .cpu || visiblePanel == .memory
        case .networkProcesses: return dashboard || visiblePanel == .network
        default: return true
        }
    }

    private func updateRankingDemand(_ change: () -> Void) {
        let hadProcesses = wants(.processes)
        let hadNetwork = wants(.networkProcesses)
        change()
        if hadProcesses != wants(.processes) {
            processGeneration = UUID()
            nextSample[.processes] = nil
        }
        if hadNetwork != wants(.networkProcesses) {
            networkProcessGeneration = UUID()
            nextSample[.networkProcesses] = nil
        }
        refresh()
    }

    private func resetBaselines() {
        generation = UUID()
        processGeneration = UUID()
        networkProcessGeneration = UUID()
        nextSample.removeAll()
    }

    private func refresh() {
        guard timer != nil, !sleeping else { return }
        let now = ContinuousClock.now
        for job in Job.allCases where wants(job) && !inFlight.contains(job) {
            if let next = nextSample[job], now + .milliseconds(125) < next { continue }
            nextSample[job] = now + job.interval
            inFlight.insert(job)
            Task { await sample(job) }
        }
    }

    private func sample(_ job: Job) async {
        defer { inFlight.remove(job) }
        guard timer != nil, !sleeping, wants(job) else { return }
        let generation = self.generation
        let processGeneration = self.processGeneration
        let networkProcessGeneration = self.networkProcessGeneration
        switch job {
        case .fast:
            let result = await system.sample(generation: generation)
            guard generation == self.generation else { return }
            var updated = snapshot
            updated.cpu.record(result.cpu, warmingUp: result.warmingUp)
            updated.network.record(result.network, warmingUp: result.warmingUp)
            let now = Date.now
            updated.networkHistory.removeAll { now.timeIntervalSince($0.timestamp) > 36 }
            if let speed = result.network {
                updated.networkHistory.append(.init(timestamp: now, uploadBytesPerSecond: speed.upload,
                                                    downloadBytesPerSecond: speed.download))
                if updated.networkHistory.count > 36 { updated.networkHistory.removeFirst() }
            }
            snapshot = updated
        case .memory:
            let value = await system.memoryPercent()
            guard generation == self.generation else { return }
            snapshot.memory.record(value)
        case .storage:
            let value = await Task.detached(priority: .utility) { SystemStatsProvider().storagePercent() }.value
            guard generation == self.generation else { return }
            snapshot.storage.record(value)
        case .temperature:
            let value = await temperature.sampleCelsius()
            guard generation == self.generation else { return }
            if value == nil {
                if !snapshot.temperature.unavailable { log.debug("CPU temperature unavailable") }
                nextSample[.temperature] = ContinuousClock.now + .seconds(60)
            }
            snapshot.temperature.record(value)
        case .processes:
            let result = await processes.sample(generation: processGeneration)
            guard processGeneration == self.processGeneration else { return }
            var updated = snapshot
            updated.cpuProcesses.record(result.cpu, warmingUp: result.cpuWarmingUp)
            updated.memoryProcesses.record(result.memory)
            snapshot = updated
            if result.cpuWarmingUp { nextSample[job] = ContinuousClock.now + .seconds(1) }
        case .networkProcesses:
            let result = await networkProcesses.sample(generation: networkProcessGeneration)
            guard networkProcessGeneration == self.networkProcessGeneration else { return }
            snapshot.networkProcesses.record(result.rows, warmingUp: result.warmingUp)
            if result.warmingUp { nextSample[job] = ContinuousClock.now + .seconds(1) }
        }
    }
}

private actor FastSystemSampler {
    private var stats = SystemStatsProvider()
    private var network = NetworkInterfaceSampler()
    private var generation: UUID?

    func sample(generation: UUID) -> (cpu: SystemStatsProvider.CPUUsage?, network: InterfaceBytes?, warmingUp: Bool) {
        let warmingUp = self.generation != generation
        if warmingUp {
            self.generation = generation
            stats = SystemStatsProvider()
            network = NetworkInterfaceSampler()
        }
        return (stats.cpuUsage(), network.sampleSpeed(), warmingUp)
    }

    func memoryPercent() -> Double? { stats.memoryPercent() }
}
