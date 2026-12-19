//
//  MenuBarController.swift
//  SereinAIStatus
//
//  DuoBar-style menu bar controller: compact status ring plus a fully
//  transparent floating NSPanel hosting the Liquid Glass capsule stack.
//

import AppKit
import Combine
import QuartzCore
import SwiftUI

// MARK: - Menu bar status text helpers

@MainActor
enum MenuBarStatusText {
    static func tooltip(for appState: AppState) -> String {
        let agents = appState.displayedRingAgents
        var parts = agents.map { "\($0.name) · \($0.state.displayLabel)" }
        if parts.isEmpty { parts.append("No active agents") }
        if let lowest = appState.snapshot.lowestRemainingPercent {
            let label = appState.snapshot.lowQuotaWarning ? "Low quota" : "Lowest quota"
            parts.append("\(label) · \(PercentFormatter.remaining(lowest)) remaining")
        }
        return (["Serein AI Status"] + parts).joined(separator: "\n")
    }
}

// MARK: - MenuBarLabelView

/// Live SwiftUI ring hosted inside the `NSStatusItem` button.
@MainActor
struct MenuBarLabelView: View {
    @ObservedObject var appState: AppState

    static let fixedWidth: CGFloat = 40

    var body: some View {
        MenuBarRingView(appState: appState)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(MenuBarStatusText.tooltip(for: appState))
    }
}

// MARK: - Floating console panel

/// Borderless, fully transparent panel that hosts individual floating capsules.
/// Never becomes main; can become key so Escape is delivered to our monitor.
private final class ConsolePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Hosting view that accepts the very first click inside a non-activating panel.
private final class ConsoleHostingView: NSHostingView<DashboardView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct ConsoleReopenGuard {
    private var lastExternalDismissAt: Date?

    mutating func recordDismissal(at time: Date = Date()) {
        lastExternalDismissAt = time
    }

    mutating func consumeClick(at time: Date = Date()) -> Bool {
        guard let dismissedAt = lastExternalDismissAt else { return false }
        lastExternalDismissAt = nil
        return (0..<0.25).contains(time.timeIntervalSince(dismissedAt))
    }
}

// MARK: - MenuBarController

@MainActor
public final class MenuBarController: NSObject {
    private static let panelWidth = DashboardView.panelWidth

    private let appState: AppState
    private let statusItem: NSStatusItem
    private let panel: ConsolePanel

    private var cancellables = Set<AnyCancellable>()
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var ringAnimationTimer: Timer?

    private var isConfigured = false
    private var transitionGeneration = 0
    private var isConsoleVisible = false
    private var reopenGuard = ConsoleReopenGuard()
    private var contentHeight: CGFloat = 0
    private var currentFrame: NSRect = .zero

    public init(appState: AppState) {
        self.appState = appState
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.panel = ConsolePanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 420),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        configureConsole()
        configureStatusItem()
        observeState()
    }

    deinit {
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
    }

    // MARK: Setup

    private func configureConsole() {
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.acceptsMouseMovedEvents = true
        panel.animationBehavior = .none
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isExcludedFromWindowsMenu = true
        panel.appearance = nil

        let root = DashboardView(appState: appState) { [weak self] height in
            self?.handleContentHeight(height)
        }
        let view = ConsoleHostingView(rootView: root)
        view.frame = NSRect(x: 0, y: 0, width: Self.panelWidth, height: 420)
        view.sizingOptions = []
        view.autoresizingMask = [.width, .height]
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.layer?.isOpaque = false
        view.shadow = nil
        view.layer?.shadowOpacity = 0
        panel.contentView = view
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }

        button.image = MenuBarRingRenderer.image(agents: appState.displayedRingAgents,
                                                  lowQuotaWarning: appState.snapshot.lowQuotaWarning)
        button.title = ""
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.toolTip = MenuBarStatusText.tooltip(for: appState)
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])

        isConfigured = true
        refreshChrome()
    }

    private func observeState() {
        appState.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshChrome()
                }
            }
            .store(in: &cancellables)

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopover(external: true)
            }
        }
    }

    private func refreshChrome() {
        guard isConfigured else { return }
        statusItem.length = 38
        guard let button = statusItem.button else { return }
        button.toolTip = MenuBarStatusText.tooltip(for: appState)
        button.image = MenuBarRingRenderer.image(agents: appState.displayedRingAgents,
                                                  lowQuotaWarning: appState.snapshot.lowQuotaWarning)
        updateRingAnimationTimer()
    }

    private func updateRingAnimationTimer() {
        let shouldAnimate = !appState.displayedRingAgents.isEmpty || appState.snapshot.lowQuotaWarning
        if shouldAnimate {
            guard ringAnimationTimer == nil else { return }
            let timer = Timer(timeInterval: MenuBarRingRenderer.frameInterval, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.statusItem.button?.image = MenuBarRingRenderer.image(
                        agents: self.appState.displayedRingAgents,
                        lowQuotaWarning: self.appState.snapshot.lowQuotaWarning
                    )
                }
            }
            ringAnimationTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            ringAnimationTimer?.invalidate()
            ringAnimationTimer = nil
        }
    }

    // MARK: Click handling

    @objc private func handleStatusItemClick(_ sender: Any?) {
        let event = NSApp.currentEvent
        let isSecondaryClick = event?.type == .rightMouseDown
            || event?.modifierFlags.contains(.control) == true

        if isSecondaryClick {
            closePopover()
            showContextMenu()
        } else if isConsoleVisible || !reopenGuard.consumeClick() {
            togglePopover()
        }
    }

    // MARK: Console presentation

    public var isPopoverShown: Bool { isConsoleVisible }

    public func togglePopover() {
        if isConsoleVisible {
            closePopover()
        } else {
            showPopover()
        }
    }

    public func showPopover() {
        guard let button = statusItem.button, let buttonWindow = button.window else { return }
        let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }

        let height = contentHeight > 0 ? contentHeight : 420
        guard let target = consoleFrame(
            height: height,
            button: button,
            buttonWindow: buttonWindow,
            screen: screen
        ) else { return }

        transitionGeneration += 1
        isConsoleVisible = true
        reopenGuard = ConsoleReopenGuard()
        currentFrame = target
        let startFrame = target.offsetBy(dx: 0, dy: 12)
        panel.ignoresMouseEvents = false
        panel.alphaValue = 0
        panel.setFrame(startFrame, display: true)
        panel.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKey()

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.setFrame(target, display: true)
            panel.alphaValue = 1
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(target, display: true)
            }
        }

        installMonitors()
        appState.refreshNow()
    }

    public func closePopover() {
        closePopover(external: false)
    }

    private func closePopover(external: Bool) {
        removeMonitors()
        guard isConsoleVisible else { return }
        transitionGeneration += 1
        let generation = transitionGeneration
        isConsoleVisible = false
        if external { reopenGuard.recordDismissal() }
        panel.ignoresMouseEvents = true

        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.orderOut(nil)
            return
        }
        let endFrame = currentFrame.offsetBy(dx: 0, dy: 12)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(endFrame, display: true)
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.transitionGeneration == generation, !self.isConsoleVisible else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
            }
        })
    }

    // MARK: Dynamic height & positioning

    private func handleContentHeight(_ height: CGFloat) {
        let clamped = ceil(height)
        guard clamped > 0, abs(clamped - contentHeight) > 0.5 else { return }
        contentHeight = clamped
        if isConsoleVisible {
            repositionConsole()
        }
    }

    private func repositionConsole() {
        guard isConsoleVisible,
              let button = statusItem.button,
              let buttonWindow = button.window else { return }
        let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        guard let target = consoleFrame(
            height: contentHeight,
            button: button,
            buttonWindow: buttonWindow,
            screen: screen
        ) else { return }
        guard target != currentFrame else { return }
        currentFrame = target

        // SwiftUI already interpolates this height. A second animation would lag behind.
        panel.setFrame(target, display: false)
    }

    private func consoleFrame(
        height: CGFloat,
        button: NSStatusBarButton,
        buttonWindow: NSWindow,
        screen: NSScreen
    ) -> NSRect? {
        let buttonRectInWindow = button.convert(button.bounds, to: nil)
        let buttonFrame = buttonWindow.convertToScreen(buttonRectInWindow)
        let visible = screen.visibleFrame
        let width = Self.panelWidth
        let maxHeight = max(120, visible.height - 12)
        let clampedHeight = min(max(height, 80), maxHeight)

        var x = buttonFrame.midX - width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - width - 8)

        let topY = min(buttonFrame.minY - 6, visible.maxY)
        let y = max(visible.minY + 6, topY - clampedHeight)

        return NSRect(x: x.rounded(), y: y.rounded(), width: width, height: clampedHeight.rounded())
    }

    // MARK: Dismiss monitors

    private func isPointInsideStatusItem(_ screenPoint: NSPoint) -> Bool {
        guard let button = statusItem.button, let window = button.window else { return false }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        return frame.insetBy(dx: -2, dy: -2).contains(screenPoint)
    }

    private func installMonitors() {
        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isPointInsideStatusItem(NSEvent.mouseLocation) else { return }
                    self.closePopover(external: true)
                }
            }
        }

        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] event in
                let shouldClose: Bool = MainActor.assumeIsolated {
                    guard let self else { return false }
                    let window = event.window
                    return window !== self.panel && window !== self.statusItem.button?.window
                        && !self.isPointInsideStatusItem(NSEvent.mouseLocation)
                }
                if shouldClose {
                    Task { @MainActor [weak self] in
                        self?.closePopover(external: true)
                    }
                }
                return event
            }
        }

        if localKeyMonitor == nil {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                Task { @MainActor [weak self] in
                    self?.closePopover()
                }
                return nil
            }
        }
    }

    private func removeMonitors() {
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
        globalMouseMonitor = nil

        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
        }
        localMouseMonitor = nil

        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
        }
        localKeyMonitor = nil
    }

    // MARK: Context menu

    private func showContextMenu() {
        guard let button = statusItem.button else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false

        let refresh = NSMenuItem(title: "Refresh Now", action: #selector(menuRefresh), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)
        menu.addItem(withTitle: "Reset Ring Colors", action: #selector(menuResetColors), keyEquivalent: "").target = self

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit SereinAIStatus", action: #selector(menuQuit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: button.bounds.height + 4),
            in: button
        )
    }

    @objc private func menuResetColors() {
        appState.resetRingSectorColors()
    }

    @objc private func menuRefresh() {
        appState.refreshNow()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    /// Cleans up monitors and the status item. Call before releasing the controller.
    public func invalidate() {
        removeMonitors()
        ringAnimationTimer?.invalidate()
        ringAnimationTimer = nil
        closePopover()
        cancellables.removeAll()
        panel.orderOut(nil)
        panel.contentView = nil
        NSStatusBar.system.removeStatusItem(statusItem)
    }
}
