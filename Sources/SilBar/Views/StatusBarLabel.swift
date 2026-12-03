import SwiftUI

enum StatusBarMetricKind: String, CaseIterable, Identifiable {
    case network
    case cpu
    case temp
    case memory
    case storage

    var id: Self {
        self
    }

    var title: String {
        switch self {
        case .network:
            "网络上传下载量"
        case .cpu:
            "CPU 占用"
        case .temp:
            "CPU 温度"
        case .memory:
            "内存占用"
        case .storage:
            "硬盘占用"
        }
    }

    var systemImage: String {
        switch self {
        case .network:
            "arrow.up.arrow.down"
        case .cpu:
            "cpu"
        case .temp:
            "thermometer.medium"
        case .memory:
            "memorychip"
        case .storage:
            "internaldrive"
        }
    }

    var preferenceKey: String {
        switch self {
        case .network:
            StatusBarPreferences.showNetworkTransfer
        case .cpu:
            StatusBarPreferences.showCPUUsage
        case .temp:
            StatusBarPreferences.showCPUTemperature
        case .memory:
            StatusBarPreferences.showMemoryUsage
        case .storage:
            StatusBarPreferences.showStorageUsage
        }
    }

    var defaultValue: Bool {
        switch self {
        case .network, .cpu, .memory, .storage:
            true
        case .temp:
            false
        }
    }

    var minimumWidth: CGFloat {
        switch self {
        case .network:
            54
        case .cpu, .temp, .memory, .storage:
            30
        }
    }

    var isEnabled: Bool {
        guard let value = UserDefaults.standard.object(forKey: preferenceKey) as? Bool else {
            return defaultValue
        }
        return value
    }
}

struct StatusBarMetricPresentation: Equatable {
    let value: String
    var download: String? = nil
    let status: String?

    init(kind: StatusBarMetricKind, snapshot: MetricSnapshot) {
        switch kind {
        case .network:
            value = ByteFormatter.speed(snapshot.uploadBytesPerSecond)
            download = ByteFormatter.speed(snapshot.downloadBytesPerSecond)
            status = snapshot.network.statusText
        case .cpu:
            value = Self.percent(snapshot.cpuPercent)
            status = snapshot.cpu.statusText
        case .temp:
            value = snapshot.cpuTemperatureCelsius.map { "\(Int($0.rounded()))°" } ?? "-%"
            status = nil
        case .memory:
            value = Self.percent(snapshot.memoryPercent)
            status = snapshot.memory.statusText
        case .storage:
            value = Self.percent(snapshot.storagePercent)
            status = snapshot.storage.statusText
        }
    }

    static func percent(_ value: Double?) -> String {
        value.map { "\(Int($0.rounded()))%" } ?? "—"
    }

    var accessibilityValue: String {
        let values = download.map { "上传 \(value)，下载 \($0)" } ?? value
        return status.map { "\(values)，\($0)" } ?? values
    }
}

struct StatusBarMetricContent: View {
    let kind: StatusBarMetricKind
    let presentation: StatusBarMetricPresentation

    var body: some View {
        Group {
            switch kind {
            case .network:
                NetworkTransferLabel(upload: presentation.value, download: presentation.download ?? "—")
            case .cpu:
                StatusBarMetric(label: "CPU", value: presentation.value)
            case .temp:
                StatusBarMetric(label: "TEMP", value: presentation.value)
            case .memory:
                StatusBarMetric(label: "MEM", value: presentation.value)
            case .storage:
                StatusBarMetric(label: "SSD", value: presentation.value)
            }
        }
        .opacity(presentation.status == nil ? 1 : 0.65)
        .fixedSize(horizontal: true, vertical: true)
        .accessibilityHidden(true)
    }
}

private struct NetworkTransferLabel: View {
    let upload: String
    let download: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TransferLine(systemImage: "arrow.up", value: upload)
            TransferLine(systemImage: "arrow.down", value: download)
        }
        .frame(height: 20, alignment: .center)
        .font(.system(size: 8.5, weight: .medium))
        .lineLimit(1)
    }
}

private struct TransferLine: View {
    let systemImage: String
    let value: String

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: systemImage)
                .font(.system(size: 7, weight: .bold))
            Text(value)
                .monospacedDigit()
        }
        .frame(height: 10, alignment: .leading)
    }
}

private struct StatusBarMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .center, spacing: 0) {
            Text(label)
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 9, weight: .medium))
                .monospacedDigit()
        }
        .frame(height: 20, alignment: .center)
        .lineLimit(1)
    }
}
