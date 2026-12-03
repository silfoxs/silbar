import AppKit
import Combine
import SwiftUI

@MainActor
final class StatusBarController: NSObject {
    private let monitor: SystemMonitor
    private let clipboardHistory: ClipboardHistoryStore
    private let clipboardStatusItem: NSStatusItem
    private let mainStatusItem: NSStatusItem
    private let mainPanel: MenuBarGlassPanelController
    private let networkPanel: MenuBarGlassPanelController
    private let cpuPanel: MenuBarGlassPanelController
    private let tempPanel: MenuBarGlassPanelController
    private let memoryPanel: MenuBarGlassPanelController
    private let clipboardPanel: MenuBarGlassPanelController
    private let clipboardHostingView: NSHostingView<ClipboardStatusIcon>
    private let mainHostingView: NSHostingView<MainStatusIcon>
    private var metricSlots: [MetricStatusSlot] = []
    private var metricOrder: [StatusBarMetricKind] = []
    private var snapshotCancellable: AnyCancellable?
    private var preferencesCancellable: AnyCancellable?
    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private var screenChangeObserver: NSObjectProtocol?
    private weak var activePanel: MenuBarGlassPanelController?

    var hasMainButton: Bool { mainStatusItem.button != nil }

    init(monitor: SystemMonitor, pasteboard: NSPasteboard = .general) {
        self.monitor = monitor
        let clipboardHistory = ClipboardHistoryStore(pasteboard: pasteboard,
                                                     isEnabled: StatusBarPreferences.isClipboardHistoryEnabled())
        self.clipboardHistory = clipboardHistory
        clipboardStatusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        mainStatusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        clipboardHostingView = NSHostingView(rootView: ClipboardStatusIcon())
        mainHostingView = NSHostingView(rootView: MainStatusIcon())

        mainPanel = MenuBarGlassPanelController(
            width: 430,
            managesScroll: true,
            rootView: DashboardView(monitor: monitor)
        )
        networkPanel = MenuBarGlassPanelController(
            width: 430,
            rootView: NetworkPopoverView(monitor: monitor)
        )
        cpuPanel = MenuBarGlassPanelController(
            width: 430,
            rootView: CPUPopoverView(monitor: monitor)
        )
        tempPanel = MenuBarGlassPanelController(
            width: 430,
            rootView: CPUPopoverView(monitor: monitor)
        )
        memoryPanel = MenuBarGlassPanelController(
            width: 430,
            rootView: MemoryPopoverView(monitor: monitor)
        )
        clipboardPanel = MenuBarGlassPanelController(
            width: 430,
            fixedHeight: 620,
            rootView: ClipboardPopoverView(store: clipboardHistory)
        )

        super.init()

        configurePanelCallbacks()
        configureClipboardStatusButton()
        mainStatusItem.autosaveName = "SilBar.main"
        mainStatusItem.isVisible = true
        configureMainStatusButton()
        createMetricStatusSlots()
        applyPreferences()
        updateStatusItems(with: monitor.snapshot)

        snapshotCancellable = monitor.$snapshot.sink { [weak self] snapshot in
            self?.updateStatusItems(with: snapshot)
        }

        preferencesCancellable = NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification)
            .debounce(for: .milliseconds(120), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else {
                    return
                }
                applyPreferences()
                updateStatusItems(with: monitor.snapshot)
            }
    }

    private var allPanels: [MenuBarGlassPanelController] {
        [mainPanel, networkPanel, cpuPanel, tempPanel, memoryPanel, clipboardPanel]
    }

    private func configurePanelCallbacks() {
        for panel in allPanels {
            panel.onClose = { [weak self, weak panel] in
                guard let self, let panel, self.activePanel === panel else {
                    return
                }
                self.stopCloseObservers()
                self.activePanel = nil
                self.monitor.setVisiblePanel(nil)
            }
        }
    }

    private func configureMainStatusButton() {
        guard let button = mainStatusItem.button else {
            return
        }

        button.title = ""
        button.image = nil
        button.setAccessibilityLabel("SilBar 系统监控")
        button.target = self
        button.action = #selector(toggleMainPanel(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        mainHostingView.translatesAutoresizingMaskIntoConstraints = false
        mainHostingView.setContentHuggingPriority(.required, for: .horizontal)
        mainHostingView.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.addSubview(mainHostingView)

        NSLayoutConstraint.activate([
            mainHostingView.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 4),
            mainHostingView.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -4),
            mainHostingView.centerYAnchor.constraint(equalTo: button.centerYAnchor)
        ])

        mainHostingView.layoutSubtreeIfNeeded()
        mainStatusItem.length = max(28, mainHostingView.fittingSize.width + 8)
    }

    private func configureClipboardStatusButton() {
        clipboardStatusItem.autosaveName = "SilBar.clipboard"
        clipboardStatusItem.isVisible = clipboardHistory.isEnabled

        guard let button = clipboardStatusItem.button else {
            return
        }

        button.title = ""
        button.image = nil
        button.target = self
        button.setAccessibilityLabel("剪贴板历史")
        button.action = #selector(toggleClipboardPanel(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        clipboardHostingView.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(clipboardHostingView)

        NSLayoutConstraint.activate([
            clipboardHostingView.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            clipboardHostingView.centerYAnchor.constraint(equalTo: button.centerYAnchor)
        ])
    }

    private func createMetricStatusSlots() {
        let initialOrder = StatusBarPreferences.orderedMetricKinds()
        metricOrder = initialOrder

        // Create all metric status items once in a single contiguous batch using
        // slot-based autosave names so macOS keeps them grouped together and
        // never reorders them back to stale per-metric positions.
        var created = [MetricStatusSlot?](repeating: nil, count: initialOrder.count)
        for index in initialOrder.indices.reversed() {
            let kind = initialOrder[index]
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = "SilBar.slot.\(index)"
            item.isVisible = true

            let presentation = StatusBarMetricPresentation(kind: kind, snapshot: monitor.snapshot)
            let hostingView = NSHostingView(rootView: StatusBarMetricContent(kind: kind, presentation: presentation))
            guard let button = item.button else {
                continue
            }

            button.title = ""
            button.image = nil
            configureSlotButton(button, for: kind)

            hostingView.translatesAutoresizingMaskIntoConstraints = false
            hostingView.setContentHuggingPriority(.required, for: .horizontal)
            hostingView.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.addSubview(hostingView)

            NSLayoutConstraint.activate([
                hostingView.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 4),
                hostingView.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -4),
                hostingView.centerYAnchor.constraint(equalTo: button.centerYAnchor)
            ])

            created[index] = MetricStatusSlot(item: item, hostingView: hostingView, kind: kind)
        }

        metricSlots = created.compactMap { $0 }
    }

    private func configureSlotButton(_ button: NSStatusBarButton?, for kind: StatusBarMetricKind) {
        guard let button else {
            return
        }

        button.setAccessibilityLabel(kind.title)

        switch kind {
        case .network:
            button.target = self
            button.action = #selector(toggleNetworkPanel(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        case .cpu, .temp:
            button.target = self
            button.action = #selector(toggleCPUPanel(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        case .memory:
            button.target = self
            button.action = #selector(toggleMemoryPanel(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        case .storage:
            button.target = nil
            button.action = nil
        }
    }

    private func applyPreferences() {
        let clipboardEnabled = StatusBarPreferences.isClipboardHistoryEnabled()
        clipboardHistory.setEnabled(clipboardEnabled)
        clipboardStatusItem.isVisible = clipboardEnabled
        if !clipboardEnabled, activePanel === clipboardPanel {
            close(clipboardPanel, animated: false)
        }

        let currentOrder = StatusBarPreferences.orderedMetricKinds()
        metricOrder = currentOrder

        for (index, kind) in currentOrder.enumerated() where index < metricSlots.count {
            if metricSlots[index].kind != kind {
                metricSlots[index].kind = kind
                metricSlots[index].presentation = nil
                configureSlotButton(metricSlots[index].item.button, for: kind)
            }

            let enabled = kind.isEnabled
            if metricSlots[index].item.isVisible != enabled {
                metricSlots[index].item.isVisible = enabled
            }
            if !enabled {
                if metricSlots[index].item.length != 0 {
                    metricSlots[index].item.length = 0
                }
                if let panel = panel(for: kind), activePanel === panel {
                    close(panel, animated: false)
                }
            }
        }
    }

    private func updateStatusItems(with snapshot: MetricSnapshot) {
        for index in metricSlots.indices {
            var slot = metricSlots[index]
            guard slot.item.isVisible else { continue }
            let kind = slot.kind
            let presentation = StatusBarMetricPresentation(kind: kind, snapshot: snapshot)
            guard slot.presentation != presentation || slot.item.length == 0 else { continue }
            let needsMeasurement = slot.presentation?.value != presentation.value
                || slot.presentation?.download != presentation.download || slot.item.length == 0
            slot.presentation = presentation
            metricSlots[index] = slot
            slot.item.button?.setAccessibilityValue(presentation.accessibilityValue)
            slot.hostingView.rootView = StatusBarMetricContent(kind: kind, presentation: presentation)
            if needsMeasurement {
                slot.hostingView.layoutSubtreeIfNeeded()
                let width = max(kind.minimumWidth, slot.hostingView.fittingSize.width + 8)
                if slot.item.length != width { slot.item.length = width }
            }
        }
    }

    private func panel(for kind: StatusBarMetricKind) -> MenuBarGlassPanelController? {
        switch kind {
        case .network: networkPanel
        case .cpu: cpuPanel
        case .temp: tempPanel
        case .memory: memoryPanel
        case .storage: nil
        }
    }

    private func button(for kind: StatusBarMetricKind) -> NSStatusBarButton? {
        metricSlots.first(where: { $0.kind == kind })?.item.button
    }

    @objc private func toggleMainPanel(_ sender: Any?) {
        guard let button = mainStatusItem.button else {
            return
        }

        toggle(mainPanel, relativeTo: button)
    }

    @objc private func toggleNetworkPanel(_ sender: Any?) {
        guard let button = button(for: .network) else {
            return
        }

        toggle(networkPanel, relativeTo: button)
    }

    @objc private func toggleCPUPanel(_ sender: Any?) {
        guard
            let button = sender as? NSStatusBarButton,
            let targetPanel = cpuPanel(for: button)
        else {
            return
        }

        toggle(targetPanel, relativeTo: button)
    }

    @objc private func toggleMemoryPanel(_ sender: Any?) {
        guard let button = button(for: .memory) else {
            return
        }

        toggle(memoryPanel, relativeTo: button)
    }

    @objc private func toggleClipboardPanel(_ sender: Any?) {
        guard let button = clipboardStatusItem.button else {
            return
        }

        if !clipboardPanel.isShown {
            clipboardHistory.prepareForPresentation()
        }
        toggle(clipboardPanel, relativeTo: button)
    }

    private func toggle(_ panel: MenuBarGlassPanelController, relativeTo button: NSStatusBarButton) {
        if panel.isShown {
            close(panel, animated: true)
            return
        }

        let previous = activePanel
        activePanel = panel
        let switchedFromAnotherPanel = closeOtherPanels(except: panel)
        if previous !== panel { monitor.setVisiblePanel(samplingPanel(for: panel)) }
        startCloseObservers()
        panel.show(relativeTo: button, animated: !switchedFromAnotherPanel)
    }

    private func close(_ panel: MenuBarGlassPanelController, animated: Bool) {
        guard panel.isShown else {
            if activePanel === panel {
                stopCloseObservers()
                activePanel = nil
                monitor.setVisiblePanel(nil)
            }
            return
        }

        panel.close(animated: animated)
        if activePanel === panel {
            stopCloseObservers()
            activePanel = nil
            monitor.setVisiblePanel(nil)
        }
    }

    private func samplingPanel(for panel: MenuBarGlassPanelController) -> SystemMonitor.Panel? {
        if panel === mainPanel { return .dashboard }
        if panel === networkPanel { return .network }
        if panel === cpuPanel || panel === tempPanel { return .cpu }
        if panel === memoryPanel { return .memory }
        return nil
    }

    @discardableResult
    private func closeOtherPanels(except targetPanel: MenuBarGlassPanelController?) -> Bool {
        var closedAny = false
        for panel in allPanels where panel !== targetPanel && panel.isShown {
            panel.close(animated: false)
            closedAny = true
        }
        return closedAny
    }

    private func cpuPanel(for button: NSStatusBarButton) -> MenuBarGlassPanelController? {
        guard let kind = metricSlots.first(where: { $0.item.button === button })?.kind else {
            return nil
        }
        if kind == .cpu {
            return cpuPanel
        }
        if kind == .temp {
            return tempPanel
        }
        return nil
    }

    private func startCloseObservers() {
        stopCloseObservers()

        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            if event.type == .keyDown, event.keyCode == 53 {
                Task { @MainActor in
                    self?.closeActivePanel()
                }
                return nil
            }

            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                Task { @MainActor in
                    self?.closeActivePanelIfNeeded(for: event)
                }
            }
            return event
        }

        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.closeActivePanel()
            }
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.closeActivePanel()
            }
        }

        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.activePanel?.repositionForScreenChange() }
        }
    }

    private func stopCloseObservers() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }

        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }

        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
        if let screenChangeObserver {
            NotificationCenter.default.removeObserver(screenChangeObserver)
            self.screenChangeObserver = nil
        }
    }

    private func closeActivePanel() {
        guard let activePanel else {
            stopCloseObservers()
            return
        }

        close(activePanel, animated: true)
    }

    private func closeActivePanelIfNeeded(for event: NSEvent) {
        guard let activePanel, activePanel.isShown else {
            stopCloseObservers()
            self.activePanel = nil
            monitor.setVisiblePanel(nil)
            return
        }

        if event.window === activePanel.window || isEventInsideAnyStatusButton(event) {
            return
        }

        close(activePanel, animated: true)
    }

    private func isEventInsideAnyStatusButton(_ event: NSEvent) -> Bool {
        var buttons: [NSStatusBarButton] = []
        if let mainButton = mainStatusItem.button {
            buttons.append(mainButton)
        }
        if let clipboardButton = clipboardStatusItem.button {
            buttons.append(clipboardButton)
        }
        for slot in metricSlots {
            if let button = slot.item.button {
                buttons.append(button)
            }
        }

        return buttons.contains { button in
            guard event.window === button.window else {
                return false
            }

            let point = button.convert(event.locationInWindow, from: nil)
            return button.bounds.contains(point)
        }
    }
}

private struct MetricStatusSlot {
    let item: NSStatusItem
    let hostingView: NSHostingView<StatusBarMetricContent>
    var kind: StatusBarMetricKind
    var presentation: StatusBarMetricPresentation?
}

private struct ClipboardStatusIcon: View {
    var body: some View {
        Image(systemName: "clipboard")
            .font(.system(size: 13, weight: .semibold))
    }
}

private struct MainStatusIcon: View {
    var body: some View {
        Image(systemName: "circle.hexagongrid.circle")
            .font(.system(size: 13, weight: .semibold))
    }
}
