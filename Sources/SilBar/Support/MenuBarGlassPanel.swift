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
    private var measuredContentHeight: CGFloat?
    private var isUpdatingFrame = false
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
        let layoutState = PanelLayoutState(maxHeight: initialMaxHeight)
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
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.animationBehavior = .none

        let glassView = NSGlassEffectView(frame: NSRect(origin: .zero, size: initialRect.size))
        glassView.style = .clear
        glassView.cornerRadius = cornerRadius
        glassView.autoresizingMask = [.width, .height]

        let hostingView = NSHostingView(rootView: AnyView(EmptyView()))
        hostingView.autoresizingMask = [.width, .height]
        glassView.contentView = hostingView
        panel.contentView = glassView

        self.panel = panel
        self.glassView = glassView
        self.hostingView = hostingView

        if let fixedHeight {
            hostingView.rootView = AnyView(
                rootView
                    .frame(width: width, height: fixedHeight, alignment: .top)
                    .containerBackground(.clear, for: .window)
            )
        } else if managesScroll {
            hostingView.rootView = AnyView(
                SelfManagedPanelContainer(
                    width: width,
                    layoutState: layoutState,
                    content: rootView
                ) { [weak self] contentHeight in
                    self?.handleContentHeightChange(contentHeight)
                }
            )
        } else {
            hostingView.rootView = AnyView(
                AutoSizedScrollContainer(
                    width: width,
                    layoutState: layoutState,
                    content: rootView
                ) { [weak self] contentHeight in
                    self?.handleContentHeightChange(contentHeight)
                }
            )
        }

        panel.onCancel = { [weak self] in
            self?.close(animated: true)
        }
    }

    func show(relativeTo button: NSStatusBarButton, animated: Bool = true) {
        anchorButton = button
        visibilityGeneration += 1

        let screen = button.window?.screen ?? NSScreen.main
        layoutState.maxHeight = Self.maxAllowedHeight(for: screen)

        let targetFrame = computedFrame(relativeTo: button, screen: screen)
        if animated {
            let startFrame = NSRect(
                x: targetFrame.origin.x,
                y: targetFrame.origin.y + 6,
                width: targetFrame.width,
                height: targetFrame.height
            )
            panel.alphaValue = 0
            panel.setFrame(startFrame, display: false)
            panel.orderFrontRegardless()

            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(targetFrame, display: true)
            }
        } else {
            panel.alphaValue = 1
            panel.setFrame(targetFrame, display: true)
            panel.orderFrontRegardless()
        }
    }

    func close(animated: Bool = true) {
        guard panel.isVisible else {
            return
        }

        visibilityGeneration += 1
        let expectedGeneration = visibilityGeneration

        if animated {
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

    private func handleContentHeightChange(_ newHeight: CGFloat) {
        let roundedHeight = ceil(newHeight)
        guard roundedHeight > 0 else {
            return
        }

        if let previous = measuredContentHeight, abs(previous - roundedHeight) < 1 {
            return
        }

        measuredContentHeight = roundedHeight
        scheduleSizeUpdate()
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
            self.updateSizeIfNeeded(animated: true)
        }
    }

    private func updateSizeIfNeeded(animated: Bool) {
        guard panel.isVisible, !isUpdatingFrame else {
            return
        }

        let screen = anchorButton?.window?.screen ?? panel.screen ?? NSScreen.main
        layoutState.maxHeight = Self.maxAllowedHeight(for: screen)

        let targetHeight = resolvedHeight(for: screen)
        let currentFrame = panel.frame
        guard abs(currentFrame.height - targetHeight) >= 1 else {
            return
        }

        isUpdatingFrame = true
        defer { isUpdatingFrame = false }

        let visibleFrame = screen?.visibleFrame
        let minY = (visibleFrame?.minY ?? 0) + Self.screenEdgeMargin
        let newY = max(minY, currentFrame.maxY - targetHeight)
        let updatedFrame = NSRect(
            x: currentFrame.origin.x,
            y: newY.rounded(),
            width: panelWidth,
            height: targetHeight
        )

        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(updatedFrame, display: true)
            }
        } else {
            panel.setFrame(updatedFrame, display: true)
        }
    }

    private func computedFrame(relativeTo button: NSStatusBarButton, screen: NSScreen?) -> NSRect {
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let height = resolvedHeight(for: screen)

        guard let statusWindow = button.window else {
            let x = visibleFrame.maxX - panelWidth - 12
            let y = visibleFrame.maxY - height - Self.menuBarGap
            return NSRect(x: x, y: max(visibleFrame.minY + Self.screenEdgeMargin, y), width: panelWidth, height: height)
        }

        let buttonFrameInWindow = button.convert(button.bounds, to: nil)
        let buttonFrameOnScreen = statusWindow.convertToScreen(buttonFrameInWindow)

        let rawX = buttonFrameOnScreen.midX - panelWidth / 2
        let clampedX = min(
            max(rawX, visibleFrame.minX + Self.screenEdgeMargin),
            visibleFrame.maxX - panelWidth - Self.screenEdgeMargin
        )

        let topY = min(buttonFrameOnScreen.minY, visibleFrame.maxY) - Self.menuBarGap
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

    init(maxHeight: CGFloat) {
        self.maxHeight = maxHeight
    }
}

private struct PanelMaxHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 820
}

private struct ReportPanelContentHeightKey: EnvironmentKey {
    static let defaultValue: @MainActor (CGFloat) -> Void = { _ in }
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
}

private struct SelfManagedPanelContainer<Content: View>: View {
    let width: CGFloat
    @ObservedObject var layoutState: PanelLayoutState
    let content: Content
    let onContentHeightChange: @MainActor (CGFloat) -> Void

    var body: some View {
        content
            .frame(width: width, alignment: .top)
            .environment(\.panelMaxHeight, layoutState.maxHeight)
            .environment(\.reportPanelContentHeight, onContentHeightChange)
            .containerBackground(.clear, for: .window)
    }
}

private struct AutoSizedScrollContainer<Content: View>: View {
    let width: CGFloat
    @ObservedObject var layoutState: PanelLayoutState
    let content: Content
    let onContentHeightChange: (CGFloat) -> Void

    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            content
                .frame(width: width, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    contentHeight = newHeight
                    onContentHeightChange(newHeight)
                }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .frame(
            width: width,
            height: contentHeight > 0 ? min(max(contentHeight, 120), layoutState.maxHeight) : nil,
            alignment: .top
        )
        .frame(maxHeight: layoutState.maxHeight, alignment: .top)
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
