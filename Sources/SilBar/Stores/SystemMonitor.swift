import Foundation

@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var snapshot = MetricSnapshot()

    private let networkSampler = NetworkInterfaceSampler()
    private let statsProvider = SystemStatsProvider()
    private let temperatureSampler = CPUTemperatureSampler()
    private let processSampler = ProcessSampler()
    private let processSampleInterval: TimeInterval = 3
    private var timer: Timer?
    private var refreshTask: Task<Void, Never>?
    private var lastProcessSampleAt: Date?
    private var refreshGeneration = UUID()

    init() {
        Task { @MainActor in
            start()
        }
    }

    func start() {
        guard timer == nil else {
            return
        }

        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        refreshTask?.cancel()
        refreshTask = nil
        refreshGeneration = UUID()
    }

    private func refresh() {
        guard refreshTask == nil else {
            return
        }

        let previousHistory = snapshot.networkHistory
        let refreshGeneration = self.refreshGeneration
        let cachedTopNetworkApps = snapshot.topNetworkApps
        let cachedTopMemoryApps = snapshot.topMemoryApps
        let cachedTopCPUApps = snapshot.topCPUApps
        let now = Date()
        let shouldSampleProcesses = lastProcessSampleAt.map {
            now.timeIntervalSince($0) >= processSampleInterval
        } ?? true
        if shouldSampleProcesses {
            lastProcessSampleAt = now
        }

        let networkSampler = networkSampler
        let statsProvider = statsProvider
        let temperatureSampler = temperatureSampler
        let processSampler = processSampler

        refreshTask = Task.detached(priority: .utility) {
            let networkSpeed = networkSampler.sampleSpeed()
            let cpuUsage = statsProvider.cpuUsage()
            let cpuTemperatureCelsius = temperatureSampler.sampleCelsius()
            let memoryPercent = statsProvider.memoryPercent()
            let storagePercent = statsProvider.storagePercent()
            let processResults: (
                network: [ProcessNetworkUsage],
                memory: [ProcessMemoryUsage],
                cpu: [ProcessCPUUsage]
            )?
            if shouldSampleProcesses {
                processResults = (
                    network: processSampler.topNetworkApps(),
                    memory: processSampler.topMemoryApps(),
                    cpu: processSampler.topCPUApps()
                )
            } else {
                processResults = nil
            }

            let topNetworkApps = processResults?.network ?? cachedTopNetworkApps
            let topMemoryApps = processResults?.memory ?? cachedTopMemoryApps
            let topCPUApps = processResults?.cpu ?? cachedTopCPUApps
            let sample = NetworkSample(
                timestamp: .now,
                uploadBytesPerSecond: networkSpeed.upload,
                downloadBytesPerSecond: networkSpeed.download
            )

            await MainActor.run {
                guard self.refreshGeneration == refreshGeneration else {
                    return
                }

                var history = previousHistory
                history.append(sample)
                if history.count > 36 {
                    history.removeFirst(history.count - 36)
                }

                self.snapshot = MetricSnapshot(
                    cpuPercent: cpuUsage.overall,
                    cpuTemperatureCelsius: cpuTemperatureCelsius,
                    memoryPercent: memoryPercent,
                    storagePercent: storagePercent,
                    uploadBytesPerSecond: networkSpeed.upload,
                    downloadBytesPerSecond: networkSpeed.download,
                    networkHistory: history,
                    topNetworkApps: topNetworkApps,
                    topMemoryApps: topMemoryApps,
                    topCPUApps: topCPUApps,
                    coreUsages: cpuUsage.cores,
                    updatedAt: .now
                )
                self.refreshTask = nil
            }
        }
    }
}
