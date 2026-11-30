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
    private var metricItems: [StatusBarMetricKind: MetricStatusItem] = [:]
    private var metricOrder: [StatusBarMetricKind] = []
    private var snapshotCancellable: AnyCancellable?
    private var preferencesCancellable: AnyCancellable?
    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private weak var activePanel: MenuBarGlassPanelController?

    init(monitor: SystemMonitor) {
        self.monitor = monitor
        let clipboardHistory = ClipboardHistoryStore()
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
            rootView: ClipboardPopoverView(store: clipboardHistory) { entry in
                clipboardHistory.copy(entry)
            }
        )

        super.init()

        configurePanelCallbacks()
        configureClipboardStatusButton()
        mainStatusItem.autosaveName = "SilBar.main"
        mainStatusItem.isVisible = true
        configureMainStatusButton()
        rebuildMetricStatusItems()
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
            }
        }
    }

    private func configureMainStatusButton() {
        guard let button = mainStatusItem.button else {
            return
        }

        button.title = ""
        button.image = nil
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
        clipboardStatusItem.isVisible = StatusBarPreferences.isClipboardHistoryEnabled()

        guard let button = clipboardStatusItem.button else {
            return
        }

        button.title = ""
        button.image = nil
        button.target = self
        button.action = #selector(toggleClipboardPanel(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        clipboardHostingView.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(clipboardHostingView)

        NSLayoutConstraint.activate([
            clipboardHostingView.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            clipboardHostingView.centerYAnchor.constraint(equalTo: button.centerYAnchor)
        ])
    }

    private func rebuildMetricStatusItems() {
        for metricItem in metricItems.values {
            NSStatusBar.system.removeStatusItem(metricItem.item)
        }

        metricItems.removeAll()
        metricOrder = StatusBarPreferences.orderedMetricKinds()

        // Keep disabled items alive so enabling one later restores it to the
        // existing SilBar group instead of creating a new item at the end of
        // the menu bar.
        for kind in metricOrder.reversed() {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = "SilBar.metric.\(kind.rawValue)"
            item.isVisible = true

            let hostingView = NSHostingView(rootView: StatusBarMetricContent(kind: kind, snapshot: monitor.snapshot))
            guard let button = item.button else {
                continue
            }

            button.title = ""
            button.image = nil

            if kind == .network {
                button.target = self
                button.action = #selector(toggleNetworkPanel(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            } else if kind == .cpu || kind == .temp {
                button.target = self
                button.action = #selector(toggleCPUPanel(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            } else if kind == .memory {
                button.target = self
                button.action = #selector(toggleMemoryPanel(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }

            hostingView.translatesAutoresizingMaskIntoConstraints = false
            hostingView.setContentHuggingPriority(.required, for: .horizontal)
            hostingView.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.addSubview(hostingView)

            NSLayoutConstraint.activate([
                hostingView.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 4),
                hostingView.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -4),
                hostingView.centerYAnchor.constraint(equalTo: button.centerYAnchor)
            ])

            metricItems[kind] = MetricStatusItem(item: item, hostingView: hostingView)
        }
    }

    private func updateStatusItems(with snapshot: MetricSnapshot) {
        clipboardStatusItem.isVisible = StatusBarPreferences.isClipboardHistoryEnabled()

        let currentOrder = StatusBarPreferences.orderedMetricKinds()
        if currentOrder != metricOrder {
            rebuildMetricStatusItems()
        }

        for kind in metricOrder {
            guard let metricItem = metricItems[kind] else {
                continue
            }

            metricItem.item.isVisible = kind.isEnabled
            guard kind.isEnabled else {
                metricItem.item.length = 0
                continue
            }

            metricItem.hostingView.rootView = StatusBarMetricContent(kind: kind, snapshot: snapshot)
            metricItem.hostingView.layoutSubtreeIfNeeded()

            let fittingWidth = metricItem.hostingView.fittingSize.width
            metricItem.item.length = max(kind.minimumWidth, fittingWidth + 8)
        }
    }

    @objc private func toggleMainPanel(_ sender: Any?) {
        guard let button = mainStatusItem.button else {
            return
        }

        toggle(mainPanel, relativeTo: button)
    }

    @objc private func toggleNetworkPanel(_ sender: Any?) {
        guard let button = metricItems[.network]?.item.button else {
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
        guard let button = metricItems[.memory]?.item.button else {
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

        let switchedFromAnotherPanel = closeOtherPanels(except: panel)
        activePanel = panel
        startCloseObservers()
        panel.show(relativeTo: button, animated: !switchedFromAnotherPanel)
    }

    private func close(_ panel: MenuBarGlassPanelController, animated: Bool) {
        guard panel.isShown else {
            if activePanel === panel {
                stopCloseObservers()
                activePanel = nil
            }
            return
        }

        panel.close(animated: animated)
        if activePanel === panel {
            stopCloseObservers()
            activePanel = nil
        }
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
        if button === metricItems[.cpu]?.item.button {
            return cpuPanel
        }
        if button === metricItems[.temp]?.item.button {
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
        for metricItem in metricItems.values {
            if let button = metricItem.item.button {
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

private struct MetricStatusItem {
    let item: NSStatusItem
    let hostingView: NSHostingView<StatusBarMetricContent>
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
