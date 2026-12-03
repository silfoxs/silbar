import AppKit
import SwiftUI

struct DashboardView: View {
    let monitor: SystemMonitor
    @Environment(\.reportPanelContentHeight) private var reportPanelContentHeight
    @Environment(\.dismissPanel) private var dismissPanel
    @State private var page: DashboardPage = .metrics
    @StateObject private var updateManager = UpdateManager()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassEffectContainer(spacing: 14) {
            ZStack(alignment: .top) {
                ScrollView(.vertical, showsIndicators: false) {
                    pageContent
                        .padding(.horizontal, 14)
                        .padding(.top, Self.toolbarClearance)
                        .padding(.bottom, 14)
                        .frame(maxWidth: .infinity, alignment: .top)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { newHeight in
                            if newHeight > 0 {
                                reportPanelContentHeight(newHeight)
                            }
                        }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .vertical)
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .black.opacity(0.22), location: 0.42),
                                .init(color: .black.opacity(0.72), location: 0.76),
                                .init(color: .black, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: Self.toolbarClearance)

                        Rectangle()
                            .fill(.black)
                    }
                }

                panelToolbar
                    .padding(.horizontal, 14)
                    .padding(.top, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onChange(of: page) { _, page in
            monitor.setDashboardShowsMetrics(page == .metrics)
        }
    }

    private static let toolbarClearance: CGFloat = 56

    private var panelToolbar: some View {
        HStack {
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(PanelIconButtonStyle(tint: .red))
            .help("退出")
            .accessibilityLabel("退出 SilBar")

            Spacer()

            Button {
                withAnimation(reduceMotion ? nil : Self.pageAnimation) {
                    page = page == .settings ? .metrics : .settings
                }
            } label: {
                Image(systemName: page == .settings ? "chevron.left" : "gearshape")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(PanelIconButtonStyle(tint: .primary))
            .help(page == .settings ? "返回" : "设置")
            .accessibilityLabel(page == .settings ? "返回仪表盘" : "设置")

            Button {
                dismissPanel()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(PanelIconButtonStyle(tint: .primary))
            .help("关闭面板")
            .accessibilityLabel("关闭面板")
            .keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .metrics:
            MetricsPage(monitor: monitor)
                .transition(Self.pageTransition)
        case .settings:
            SettingsView(updateManager: updateManager)
                .transition(Self.pageTransition)
        }
    }

    private static let pageAnimation = Animation.easeOut(duration: 0.14)
    private static let pageTransition = AnyTransition.opacity.combined(
        with: .offset(x: 0, y: 6)
    )
}

private enum DashboardPage {
    case metrics
    case settings
}

private struct MetricsPage: View {
    @ObservedObject var monitor: SystemMonitor

    var body: some View {
        VStack(spacing: 14) {
            metricStrip
            NetworkChartCard(snapshot: monitor.snapshot)
            ProcessListCard(
                title: "网络占用",
                systemImage: "arrow.up.arrow.down",
                rows: monitor.snapshot.topNetworkApps.prefix(5).map {
                    ProcessRow(
                        pid: $0.pid,
                        name: $0.name,
                        primary: ByteFormatter.speed($0.totalBytesPerSecond),
                        identity: $0.identity,
                        detailItems: [
                            ProcessRowDetail(
                                systemImage: "arrow.down",
                                text: ByteFormatter.speed($0.downloadBytesPerSecond)
                            ),
                            ProcessRowDetail(
                                systemImage: "arrow.up",
                                text: ByteFormatter.speed($0.uploadBytesPerSecond)
                            )
                        ]
                    )
                },
                sampleStatus: monitor.snapshot.networkProcesses.statusText
            )
            ProcessListCard(
                title: "内存占用",
                systemImage: "memorychip",
                rows: monitor.snapshot.topMemoryApps.prefix(5).map {
                    ProcessRow(
                        pid: $0.pid,
                        name: $0.name,
                        primary: ByteFormatter.size($0.memoryBytes),
                        identity: $0.identity
                    )
                },
                sampleStatus: monitor.snapshot.memoryProcesses.statusText
            )
        }
        .transaction { transaction in
            transaction.animation = nil
        }
    }

    private var metricStrip: some View {
        HStack(spacing: 8) {
            MetricCircle(
                title: "网速",
                value: ByteFormatter.speed(monitor.snapshot.downloadBytesPerSecond),
                status: monitor.snapshot.network.statusText,
                percent: nil,
                tint: .cyan
            )
            MetricCircle(
                title: "TEMP",
                value: monitor.snapshot.cpuTemperatureCelsius.map { "\(Int($0.rounded()))°" } ?? "-%",
                percent: nil,
                tint: .red
            )
            MetricCircle(
                title: "CPU",
                value: StatusBarMetricPresentation.percent(monitor.snapshot.cpuPercent),
                status: monitor.snapshot.cpu.statusText,
                percent: monitor.snapshot.cpuPercent,
                tint: .orange
            )
            MetricCircle(
                title: "内存",
                value: StatusBarMetricPresentation.percent(monitor.snapshot.memoryPercent),
                status: monitor.snapshot.memory.statusText,
                percent: monitor.snapshot.memoryPercent,
                tint: .green
            )
            MetricCircle(
                title: "存储",
                value: StatusBarMetricPresentation.percent(monitor.snapshot.storagePercent),
                status: monitor.snapshot.storage.statusText,
                percent: monitor.snapshot.storagePercent,
                tint: .purple
            )
        }
    }
}

private struct SettingsView: View {
    @ObservedObject var updateManager: UpdateManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(StatusBarPreferences.showNetworkTransfer) private var showNetworkTransfer = true
    @AppStorage(StatusBarPreferences.showCPUUsage) private var showCPUUsage = true
    @AppStorage(StatusBarPreferences.showCPUTemperature) private var showCPUTemperature = false
    @AppStorage(StatusBarPreferences.showMemoryUsage) private var showMemoryUsage = true
    @AppStorage(StatusBarPreferences.showStorageUsage) private var showStorageUsage = true
    @AppStorage(StatusBarPreferences.showClipboardHistory) private var showClipboardHistory = true
    @State private var metricOrder = StatusBarPreferences.orderedMetricKinds()
    @State private var draggedKind: StatusBarMetricKind?
    @State private var dragStartIndex: Int?
    @State private var dragTargetIndex: Int?
    @State private var dragTranslation: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                Label("状态栏", systemImage: "menubar.rectangle")
                    .font(.headline)

                VStack(spacing: Self.rowSpacing) {
                    ForEach(metricOrder) { kind in
                        metricRow(for: kind)
                            .offset(y: offset(for: kind))
                            .zIndex(draggedKind == kind ? 1 : 0)
                            .animation(reduceMotion || draggedKind == kind ? nil : .snappy(duration: 0.16),
                                       value: dragTargetIndex)
                    }

                    SettingsToggleRow(
                        title: "剪贴板历史",
                        systemImage: "clipboard",
                        isOn: $showClipboardHistory
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            updateSection
        }
        .overlay {
            if let release = updateManager.pendingRelease {
                updateConfirmation(for: release)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: updateManager.pendingRelease?.id)
    }

    private func updateConfirmation(for release: UpdateManager.Release) -> some View {
        ZStack {
            Color.black.opacity(0.12)
                .contentShape(Rectangle())

            VStack(spacing: 12) {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.blue)

                Text("发现新版本 \(release.version)")
                    .font(.headline)

                Text("当前版本为 \(updateManager.currentVersion)。是否立即下载并更新？")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                HStack(spacing: 10) {
                    Button("稍后") {
                        updateManager.pendingRelease = nil
                    }
                    .buttonStyle(.bordered)

                    Button("更新") {
                        updateManager.downloadAndInstall(release)
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(maxWidth: 300)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.16), radius: 18, y: 8)
            .padding(24)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var updateSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label("软件更新", systemImage: "arrow.triangle.2.circlepath")
                    .font(.callout.weight(.medium))

                Spacer()

                Text("v\(updateManager.currentVersion)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button {
                    Task {
                        await updateManager.checkForUpdates()
                    }
                } label: {
                    if updateManager.phase == .checking {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("检查更新")
                    }
                }
                .buttonStyle(PanelActionButtonStyle())
                .disabled(updateManager.isBusy)

                if updateManager.phase == .downloading {
                    Button("取消") {
                        updateManager.cancelDownload()
                    }
                    .buttonStyle(PanelActionButtonStyle())
                }
            }

            if updateManager.phase == .downloading {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: updateManager.downloadProgress)
                    Text("下载进度 \(Int((updateManager.downloadProgress * 100).rounded()))%")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if updateManager.phase == .installing {
                ProgressView(updateManager.statusMessage ?? "正在安装…")
                    .font(.caption)
            } else if let statusMessage = updateManager.statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(updateManager.phase == .failed ? .red : .secondary)
                if let url = updateManager.manualInstallURL {
                    Link("下载 DMG 手动安装", destination: url)
                        .font(.caption)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoverableLightBackground()
    }

    private func binding(for kind: StatusBarMetricKind) -> Binding<Bool> {
        switch kind {
        case .network:
            $showNetworkTransfer
        case .cpu:
            $showCPUUsage
        case .temp:
            $showCPUTemperature
        case .memory:
            $showMemoryUsage
        case .storage:
            $showStorageUsage
        }
    }

    private func metricRow(for kind: StatusBarMetricKind) -> some View {
        let isDragging = draggedKind == kind

        return HStack(spacing: 10) {
            reorderHandle(for: kind)

            Label(kind.title, systemImage: kind.systemImage)
                .font(.callout.weight(.medium))

            Spacer(minLength: 12)

            Toggle(kind.title, isOn: binding(for: kind))
                .labelsHidden()
                .toggleStyle(.switch)
                .frame(width: 54, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(height: Self.rowHeight)
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.primary.opacity(isDragging ? 0.16 : 0.05))
        }
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .gesture(reorderGesture(for: kind))
        .help("拖动调整顺序")
    }

    private func reorderHandle(for kind: StatusBarMetricKind) -> some View {
        let position = metricOrder.firstIndex(of: kind).map { $0 + 1 } ?? 1

        return VStack(spacing: 3) {
            ForEach(0..<3) { _ in
                HStack(spacing: 3) {
                    ForEach(0..<2) { _ in
                        Circle()
                            .fill(Color(nsColor: .labelColor))
                            .frame(width: 3, height: 3)
                    }
                }
            }
        }
        .frame(width: 24, height: 28)
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.upArrow) {
            move(kind, by: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            move(kind, by: 1)
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("调整\(kind.title)顺序")
        .accessibilityHint("第 \(position) 项，共 \(metricOrder.count) 项")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: move(kind, by: 1)
            case .decrement: move(kind, by: -1)
            @unknown default: break
            }
        }
    }

    private func move(_ kind: StatusBarMetricKind, by offset: Int) {
        guard draggedKind == nil, let index = metricOrder.firstIndex(of: kind) else { return }
        move(from: index, to: index + offset)
    }

    private func move(from source: Int, to destination: Int) {
        guard source != destination, metricOrder.indices.contains(destination) else { return }
        let kind = metricOrder.remove(at: source)
        metricOrder.insert(kind, at: destination)
        StatusBarPreferences.setMetricOrder(metricOrder)
    }

    private func reorderGesture(for kind: StatusBarMetricKind) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .onChanged { value in
                if draggedKind == nil {
                    draggedKind = kind
                    dragStartIndex = metricOrder.firstIndex(of: kind)
                    dragTargetIndex = dragStartIndex
                }

                guard
                    draggedKind == kind,
                    let startIndex = dragStartIndex
                else {
                    return
                }

                let targetIndex = targetIndex(startIndex: startIndex, translation: value.translation.height)
                dragTranslation = value.translation.height
                if dragTargetIndex != targetIndex {
                    dragTargetIndex = targetIndex
                }
            }
            .onEnded { value in
                defer {
                    draggedKind = nil
                    dragStartIndex = nil
                    dragTargetIndex = nil
                    dragTranslation = 0
                }

                guard
                    draggedKind == kind,
                    let startIndex = dragStartIndex,
                    let currentIndex = metricOrder.firstIndex(of: kind)
                else {
                    return
                }

                move(from: currentIndex, to: targetIndex(startIndex: startIndex, translation: value.translation.height))
            }
    }

    private func offset(for kind: StatusBarMetricKind) -> CGFloat {
        guard
            let draggedKind,
            let startIndex = dragStartIndex,
            let targetIndex = dragTargetIndex,
            let index = metricOrder.firstIndex(of: kind)
        else {
            return 0
        }

        if kind == draggedKind {
            return dragTranslation
        }

        if targetIndex > startIndex, index > startIndex, index <= targetIndex {
            return -Self.rowStride
        }

        if targetIndex < startIndex, index >= targetIndex, index < startIndex {
            return Self.rowStride
        }

        return 0
    }

    private func targetIndex(startIndex: Int, translation: CGFloat) -> Int {
        let offset = Int((translation / Self.rowStride).rounded())
        return min(max(startIndex + offset, 0), metricOrder.count - 1)
    }

    private static let rowHeight: CGFloat = 38
    private static let rowSpacing: CGFloat = 8
    private static var rowStride: CGFloat { rowHeight + rowSpacing }
}

private struct SettingsToggleRow: View {
    let title: String
    let systemImage: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            Label(title, systemImage: systemImage)
                .font(.callout.weight(.medium))

            Spacer(minLength: 12)

            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .frame(width: 54, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .lightBackground(cornerRadius: 14)
    }
}

private struct PanelIconButtonStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(tint)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .glassEffect(.regular.interactive(), in: Circle())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

private struct MetricCircle: View {
    let title: String
    let value: String
    var status: String? = nil
    let percent: Double?
    let tint: Color

    var body: some View {
        ZStack {
            Circle()
                .stroke(.primary.opacity(0.12), lineWidth: 6)

            if let percent {
                Circle()
                    .trim(from: 0, to: min(max(percent / 100, 0), 1))
                    .stroke(tint.gradient, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else {
                Circle()
                    .stroke(tint.opacity(0.35), style: StrokeStyle(lineWidth: 6, lineCap: .round, dash: [7, 9]))
            }

            VStack(spacing: 1) {
                Text(value)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(8)
        }
        .opacity(status == nil ? 1 : 0.65)
        .frame(width: 72, height: 72)
        .frame(maxWidth: .infinity)
        .help(accessibilityValue)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        status.map { "\(value)，\($0)" } ?? value
    }
}
