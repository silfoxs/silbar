import AppKit
import Combine
import SwiftUI

@MainActor
final class MenuBarGlassPanelController {
    private let panel: FloatingGlassPanel
    private let glassView: NSGlassEffectView
    private let hostingView: NSHostingView<AnyView>
    private let layoutState: PanelLayoutState
    private let panelWidth: CGFloat
    private let fixedHeight: CGFloat?
    private weak var anchorButton: NSStatusBarButton?
    private var anchoredOriginX: CGFloat?
    private var anchoredTopY: CGFloat?
    private var measuredContentHeight: CGFloat?
    private var isUpdatingFrame = false
    private var isPendingReveal = false
    private var pendingRevealAnimated = true
    private var pendingSizeUpdate = false
    private var visibilityGeneration = 0

    var isShown: Bool {
        panel.isVisible
    }

    var window: NSWindow {
        panel
    }

    var onClose: (() -> Void)?

    init<Content: View>(
        width: CGFloat = 430,
        fixedHeight: CGFloat? = nil,
        cornerRadius: CGFloat = 24,
        managesScroll: Bool = false,
        rootView: Content
    ) {
        self.panelWidth = width
        self.fixedHeight = fixedHeight

        let initialMaxHeight = Self.maxAllowedHeight(for: NSScreen.main)
        let layoutState = PanelLayoutState(maxHeight: initialMaxHeight, width: width)
        self.layoutState = layoutState

        let initialHeight = fixedHeight ?? min(480, initialMaxHeight)
        let initialRect = NSRect(x: 0, y: 0, width: width, height: initialHeight)

        let panel = FloatingGlassPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.animationBehavior = .none

        let contentFrame = NSRect(origin: .zero, size: initialRect.size)
        let contentView = NSView(frame: contentFrame)
        contentView.wantsLayer = true
        contentView.layer?.cornerRadius = cornerRadius
        contentView.layer?.cornerCurve = .continuous
        contentView.layer?.masksToBounds = true

        let glassView = NSGlassEffectView(frame: contentFrame)
        glassView.style = .regular
        glassView.cornerRadius = cornerRadius
        glassView.autoresizingMask = [.width, .height]
        contentView.addSubview(glassView)

        let hostingView = NSHostingView(rootView: AnyView(EmptyView()))
        hostingView.sizingOptions = []
        hostingView.frame = contentFrame
        hostingView.autoresizingMask = [.width, .height]
        contentView.addSubview(hostingView)
        panel.contentView = contentView

        self.panel = panel
        self.glassView = glassView
        self.hostingView = hostingView

        let content: AnyView
        if let fixedHeight {
            content = AnyView(
                FixedPanelContainer(height: fixedHeight, layoutState: layoutState, content: rootView)
            )
        } else if managesScroll {
            content = AnyView(
                SelfManagedPanelContainer(
                    layoutState: layoutState,
                    content: rootView,
                    dismiss: { [weak self] in self?.close(animated: true) }
                ) { [weak self] contentHeight in
                    self?.handleContentHeightChange(contentHeight)
                }
            )
        } else {
            content = AnyView(
                AutoSizedScrollContainer(
                    layoutState: layoutState,
                    content: rootView
                ) { [weak self] contentHeight in
                    self?.handleContentHeightChange(contentHeight)
                }
            )
        }
        hostingView.rootView = AnyView(
            content
                .foregroundStyle(Color.primary, Color.primary.opacity(0.84))
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        )

        panel.onCancel = { [weak self] in
            self?.close(animated: true)
        }
    }

    func show(relativeTo button: NSStatusBarButton, animated: Bool = true) {
        anchorButton = button
        visibilityGeneration += 1
        let expectedGeneration = visibilityGeneration
        glassView.alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 0.94

        let screen = button.window?.screen ?? NSScreen.main
        updateLayoutLimits(for: screen)
        updateAnchorOrigin(relativeTo: button, screen: screen)

        if fixedHeight == nil, measuredContentHeight == nil {
            isPendingReveal = true
            pendingRevealAnimated = animated
            panel.alphaValue = 0
            panel.setFrame(computedFrame(for: screen), display: false)
            panel.orderFrontRegardless()
            hostingView.layoutSubtreeIfNeeded()

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, self.isPendingReveal, self.visibilityGeneration == expectedGeneration else {
                    return
                }
                self.revealPendingPanel()
            }
            return
        }

        isPendingReveal = false
        revealPanel(for: screen, animated: animated)
    }

    func close(animated: Bool = true) {
        isPendingReveal = false
        guard panel.isVisible else {
            return
        }

        visibilityGeneration += 1
        let expectedGeneration = visibilityGeneration

        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.1
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                panel.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, self.visibilityGeneration == expectedGeneration else {
                        return
                    }
                    self.panel.orderOut(nil)
                    self.panel.alphaValue = 1
                    self.onClose?()
                }
            }
        } else {
            panel.orderOut(nil)
            panel.alphaValue = 1
            onClose?()
        }
    }

    private func revealPendingPanel() {
        guard isPendingReveal else { return }
        isPendingReveal = false
        let screen = anchorButton?.window?.screen ?? panel.screen ?? NSScreen.main
        revealPanel(for: screen, animated: pendingRevealAnimated)
    }

    private func revealPanel(for screen: NSScreen?, animated: Bool) {
        let targetFrame = computedFrame(for: screen)
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = 0
            panel.setFrame(targetFrame, display: true)
            panel.orderFrontRegardless()

            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.11
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.setFrame(targetFrame, display: true)
            panel.orderFrontRegardless()
        }
        panel.makeKey()
    }

    private func handleContentHeightChange(_ newHeight: CGFloat) {
        let roundedHeight = ceil(newHeight)
        guard roundedHeight > 0 else {
            return
        }

        if let previous = measuredContentHeight, abs(previous - roundedHeight) < 1 {
            if isPendingReveal {
                revealPendingPanel()
            }
            return
        }

        measuredContentHeight = roundedHeight
        if isPendingReveal {
            revealPendingPanel()
            return
        }
        if panel.isVisible {
            scheduleSizeUpdate()
        }
    }

    private func scheduleSizeUpdate() {
        guard !pendingSizeUpdate else {
            return
        }

        pendingSizeUpdate = true
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }
            self.pendingSizeUpdate = false
            self.updateSizeIfNeeded()
        }
    }

    private func updateSizeIfNeeded() {
        guard panel.isVisible, !isPendingReveal, !isUpdatingFrame else {
            return
        }

        let screen = anchorButton?.window?.screen ?? panel.screen ?? NSScreen.main
        updateLayoutLimits(for: screen)

        let updatedFrame = computedFrame(for: screen)
        guard updatedFrame != panel.frame else { return }

        isUpdatingFrame = true
        defer { isUpdatingFrame = false }

        panel.setFrame(updatedFrame, display: true)
    }

    func repositionForScreenChange() {
        guard panel.isVisible else { return }
        let screen = anchorButton?.window?.screen ?? panel.screen ?? NSScreen.main
        updateLayoutLimits(for: screen)
        if let anchorButton {
            updateAnchorOrigin(relativeTo: anchorButton, screen: screen)
        }
        updateSizeIfNeeded()
    }

    private func updateLayoutLimits(for screen: NSScreen?) {
        let maxHeight = Self.maxAllowedHeight(for: screen)
        if layoutState.maxHeight != maxHeight { layoutState.maxHeight = maxHeight }
        let width = min(panelWidth, (screen?.visibleFrame.width ?? panelWidth + 16) - Self.screenEdgeMargin * 2)
        if layoutState.width != width { layoutState.width = width }
    }

    private func updateAnchorOrigin(relativeTo button: NSStatusBarButton, screen: NSScreen?) {
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelWidth = layoutState.width

        guard let statusWindow = button.window else {
            anchoredOriginX = (visibleFrame.maxX - panelWidth - 12).rounded()
            anchoredTopY = (visibleFrame.maxY - Self.menuBarGap).rounded()
            return
        }

        let buttonFrameInWindow = button.convert(button.bounds, to: nil)
        let buttonFrameOnScreen = statusWindow.convertToScreen(buttonFrameInWindow)

        let rawX = buttonFrameOnScreen.midX - panelWidth / 2
        let clampedX = min(
            max(rawX, visibleFrame.minX + Self.screenEdgeMargin),
            visibleFrame.maxX - panelWidth - Self.screenEdgeMargin
        )

        anchoredOriginX = clampedX.rounded()
        anchoredTopY = (min(buttonFrameOnScreen.minY, visibleFrame.maxY) - Self.menuBarGap).rounded()
    }

    private func computedFrame(for screen: NSScreen?) -> NSRect {
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let height = resolvedHeight(for: screen)
        let panelWidth = layoutState.width

        let originX = anchoredOriginX ?? (visibleFrame.maxX - panelWidth - 12).rounded()
        let topY = anchoredTopY ?? (visibleFrame.maxY - Self.menuBarGap).rounded()
        let clampedX = min(
            max(originX, visibleFrame.minX + Self.screenEdgeMargin),
            visibleFrame.maxX - panelWidth - Self.screenEdgeMargin
        )
        let clampedY = max(visibleFrame.minY + Self.screenEdgeMargin, topY - height)

        return NSRect(
            x: clampedX.rounded(),
            y: clampedY.rounded(),
            width: panelWidth,
            height: height
        )
    }

    private func resolvedHeight(for screen: NSScreen?) -> CGFloat {
        let maxHeight = Self.maxAllowedHeight(for: screen)
        if let fixedHeight {
            return min(fixedHeight, maxHeight)
        }

        if let measuredContentHeight {
            return min(max(measuredContentHeight, Self.minimumHeight), maxHeight)
        }

        hostingView.layoutSubtreeIfNeeded()
        let fallback = ceil(hostingView.fittingSize.height)
        return min(max(fallback, Self.minimumHeight), maxHeight)
    }

    private static func maxAllowedHeight(for screen: NSScreen?) -> CGFloat {
        let visibleHeight = screen?.visibleFrame.height ?? 860
        return max(240, (visibleHeight - menuBarGap - screenEdgeMargin * 2).rounded(.down))
    }

    private static let minimumHeight: CGFloat = 120
    private static let menuBarGap: CGFloat = 6
    private static let screenEdgeMargin: CGFloat = 8
}

@MainActor
private final class PanelLayoutState: ObservableObject {
    @Published var maxHeight: CGFloat
    @Published var width: CGFloat

    init(maxHeight: CGFloat, width: CGFloat) {
        self.maxHeight = maxHeight
        self.width = width
    }
}

private struct PanelMaxHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 820
}

private struct ReportPanelContentHeightKey: EnvironmentKey {
    static let defaultValue: @MainActor (CGFloat) -> Void = { _ in }
}

private struct DismissPanelKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

extension EnvironmentValues {
    var panelMaxHeight: CGFloat {
        get { self[PanelMaxHeightKey.self] }
        set { self[PanelMaxHeightKey.self] = newValue }
    }

    var reportPanelContentHeight: @MainActor (CGFloat) -> Void {
        get { self[ReportPanelContentHeightKey.self] }
        set { self[ReportPanelContentHeightKey.self] = newValue }
    }

    var dismissPanel: @MainActor () -> Void {
        get { self[DismissPanelKey.self] }
        set { self[DismissPanelKey.self] = newValue }
    }
}

private struct FixedPanelContainer<Content: View>: View {
    let height: CGFloat
    @ObservedObject var layoutState: PanelLayoutState
    let content: Content

    var body: some View {
        content
            .frame(width: layoutState.width, height: min(height, layoutState.maxHeight), alignment: .top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .containerBackground(.clear, for: .window)
    }
}

private struct SelfManagedPanelContainer<Content: View>: View {
    @ObservedObject var layoutState: PanelLayoutState
    let content: Content
    let dismiss: @MainActor () -> Void
    let onContentHeightChange: @MainActor (CGFloat) -> Void

    var body: some View {
        content
            .frame(width: layoutState.width, alignment: .top)
            .frame(maxHeight: .infinity, alignment: .top)
            .environment(\.panelMaxHeight, layoutState.maxHeight)
            .environment(\.reportPanelContentHeight, onContentHeightChange)
            .environment(\.dismissPanel, dismiss)
            .containerBackground(.clear, for: .window)
    }
}

private struct AutoSizedScrollContainer<Content: View>: View {
    @ObservedObject var layoutState: PanelLayoutState
    let content: Content
    let onContentHeightChange: (CGFloat) -> Void

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            content
                .frame(width: layoutState.width, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    onContentHeightChange(newHeight)
                }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .frame(width: layoutState.width, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .containerBackground(.clear, for: .window)
    }
}

private final class FloatingGlassPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}
