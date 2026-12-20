//
//  AppState.swift
//  SereinBar
//
//  Stage 3: Application state container wired to the real collectors,
//  with dependency-injection initializer kept for tests.
//

import AppKit
import SwiftUI
import Combine
import Foundation
import UserNotifications

// MARK: - AppState

@MainActor
public final class AppState: ObservableObject {

    // MARK: Defaults keys

    private enum DefaultsKey {
        static let notificationsEnabled = "SereinBar.notificationsEnabled"
        static let sectorColors = "SereinBar.sectorColors"
    }

    // MARK: Published state

    @Published public var snapshot: DashboardSnapshot = .empty {
        didSet { displayedRingAgents = allocator.allocate(liveAgents: snapshot.agents) }
    }

    private var allocator = ActiveSlotAllocator()
    @Published public private(set) var displayedRingAgents: [AgentStatusItem] = []

    /// Persisted in `UserDefaults.standard`.
    @Published public var notificationsEnabled: Bool {
        didSet {
            guard notificationsEnabled != oldValue else { return }
            UserDefaults.standard.set(notificationsEnabled, forKey: DefaultsKey.notificationsEnabled)
        }
    }

    @Published public var refreshInterval: TimeInterval = 1.0
    @Published public var hookServerRunning: Bool = false
    @Published public var hookPort: UInt16 = 47321
    @Published public var lastError: String?

    @Published public var customSectorColors: [AgentKind: String] {
        didSet {
            let colors = Dictionary(uniqueKeysWithValues: customSectorColors.map { ($0.key.rawValue, $0.value) })
            UserDefaults.standard.set(colors, forKey: DefaultsKey.sectorColors)
        }
    }

    public func ringSectorColorHex(for kind: AgentKind) -> String {
        customSectorColors[kind] ?? kind.defaultRingSectorHex
    }

    public func ringSectorColor(for kind: AgentKind) -> Color {
        Color(hex: ringSectorColorHex(for: kind))
    }

    public func setRingSectorColor(_ hex: String, for kind: AgentKind) {
        customSectorColors[kind] = hex
    }

    public func resetRingSectorColors() {
        customSectorColors = [:]
    }

    // MARK: Dependencies

    private let magpieCollector: any MagpieCollectorProtocol
    private let hookServer: any HookServerProtocol
    private let merger: any StatusMerging

    // MARK: Private state

    private var monitorTask: Task<Void, Never>?
    private var isRefreshing = false
    private var needsFollowUpRefresh = false
    private var lastMagpie: MagpieSnapshot = .empty
    private var didAttemptHookStart = false
    private var didRequestNotificationAuthorization = false

    // MARK: Init

    /// Designated initializer with real production defaults; tests may inject mocks.
    public init(
        magpieCollector: any MagpieCollectorProtocol = MagpieCollector(metadataOnly: true),
        hookServer: any HookServerProtocol = HookServer(port: 47321),
        merger: any StatusMerging = StatusMerger()
    ) {
        let defaults = UserDefaults.standard
        self.notificationsEnabled = defaults.object(forKey: DefaultsKey.notificationsEnabled) as? Bool ?? true
        let saved = defaults.dictionary(forKey: DefaultsKey.sectorColors) as? [String: String] ?? [:]
        self.customSectorColors = Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in
            AgentKind(rawValue: key).map { ($0, value) }
        })
        self.magpieCollector = magpieCollector
        self.hookServer = hookServer
        self.merger = merger
        self.hookPort = hookServer.port
    }

    // MARK: Monitoring lifecycle

    /// Starts the hook server (once) and begins the periodic refresh loop.
    public func startMonitoring() {
        guard monitorTask == nil else { return }

        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.startHookServerIfNeeded()
                await self.performRefresh()
                let delay = max(0.25, self.refreshInterval)
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
    }

    /// Cancels the refresh loop and stops the hook server.
    public func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
        Task { [weak self] in
            guard let self else { return }
            await self.hookServer.stop()
            self.hookServerRunning = false
            self.didAttemptHookStart = false
        }
    }

    /// Triggers an immediate collection cycle without waiting for the timer.
    public func refreshNow() {
        Task { [weak self] in
            await self?.performRefresh()
        }
    }

    private func startHookServerIfNeeded() async {
        guard !hookServerRunning, !didAttemptHookStart else { return }
        didAttemptHookStart = true
        do {
            await hookServer.setOnEvent { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.applyHooksImmediately()
                }
            }
            try await hookServer.start()
            hookServerRunning = true
            hookPort = hookServer.port
            if let message = lastError, message.hasPrefix("Hook server failed to start") {
                lastError = nil
            }
        } catch {
            hookServerRunning = false
            lastError = "Hook server failed to start on port \(hookServer.port): \(error.localizedDescription)"
        }
    }

    private var completionTracker = CompletionFlashTracker()
    private var expiryTask: Task<Void, Never>?
    private var mergeGeneration = 0

    private func applyHooksImmediately() async {
        mergeGeneration += 1
        let generation = mergeGeneration
        let hooks = await hookServer.activeEventRecords(now: Date())
        guard generation == mergeGeneration else { return }
        let now = Date()
        let merged = merger.merge(magpie: lastMagpie, processes: [], hooks: hooks, now: now, hookOnly: true)
        let previous = snapshot
        publish(merged, now: now)
        notifyIfNeeded(previous: previous, current: snapshot)
    }

    private func publish(_ merged: DashboardSnapshot, now: Date) {
        var displayed = merged
        displayed.agents = completionTracker.update(merged.agents, now: now)
        snapshot = displayed
        expiryTask?.cancel()
        expiryTask = nil
        guard let deadline = completionTracker.nextExpiry else { return }
        expiryTask = Task { [weak self] in
            let delay = max(0, deadline.timeIntervalSinceNow)
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.publish(merged, now: Date())
        }
    }

    private func performRefresh() async {
        if isRefreshing {
            needsFollowUpRefresh = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }

        repeat {
            needsFollowUpRefresh = false
            lastMagpie = await magpieCollector.collect()
            await applyHooksImmediately()
        } while needsFollowUpRefresh
    }

    // MARK: Agent activation

    /// Best-effort activation of the agent: focuses its macOS app when available,
    /// otherwise reveals the project directory in Finder.
    public func activateAgent(_ item: AgentStatusItem) {
        let workspace = NSWorkspace.shared

        if let bundleID = item.kind.bundleIdentifier,
           let appURL = workspace.urlForApplication(withBundleIdentifier: bundleID) {
            openApplication(at: appURL, named: item.name)
            return
        }

        if let appName = item.kind.appName, !appName.isEmpty,
           let appURL = Self.locatedApplicationURL(named: appName) {
            openApplication(at: appURL, named: item.name)
            return
        }

        if let projectPath = item.projectPath, !projectPath.isEmpty {
            let url = URL(fileURLWithPath: projectPath)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: projectPath, isDirectory: &isDirectory) {
                if isDirectory.boolValue {
                    workspace.activateFileViewerSelecting([url])
                } else {
                    workspace.activateFileViewerSelecting([url.deletingLastPathComponent()])
                }
                return
            }
        }

        lastError = "No activatable application or project path for \(item.name)."
    }

    private func openApplication(at appURL: URL, named name: String) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor [weak self] in
                self?.lastError = "Failed to activate \(name): \(error.localizedDescription)"
            }
        }
    }

    /// Locates `<appName>.app` in the standard application folders.
    private static func locatedApplicationURL(named appName: String) -> URL? {
        let candidates = [
            "/Applications/\(appName).app",
            "\(NSHomeDirectory())/Applications/\(appName).app",
            "/System/Applications/\(appName).app"
        ]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    // MARK: Notifications

    /// Compares the previous and current snapshots and posts a user notification for
    /// agents that newly entered `waitingApproval` or `error`.
    public func notifyIfNeeded(previous: DashboardSnapshot, current: DashboardSnapshot) {
        guard notificationsEnabled else { return }

        var previousStates: [String: AgentRunState] = [:]
        for agent in previous.agents {
            previousStates[agent.id] = agent.state
        }

        var alerts: [AgentStatusItem] = []
        for agent in current.agents {
            let oldState = previousStates[agent.id]
            switch agent.state {
            case .waitingApproval, .error:
                if oldState != agent.state {
                    alerts.append(agent)
                }
            default:
                break
            }
        }

        guard !alerts.isEmpty else { return }
        deliver(alerts)
    }

    /// `UNUserNotificationCenter.current()` traps in processes without a bundle
    /// (e.g. `swift run` from a bare executable), so both checks must pass.
    private var canUseUserNotifications: Bool {
        guard let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty else {
            return false
        }
        return Bundle.main.bundleURL.pathExtension.lowercased() == "app"
    }

    private func deliver(_ alerts: [AgentStatusItem]) {
        guard canUseUserNotifications else { return }

        let center = UNUserNotificationCenter.current()
        if !didRequestNotificationAuthorization {
            didRequestNotificationAuthorization = true
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }

        for agent in alerts {
            let content = UNMutableNotificationContent()
            switch agent.state {
            case .waitingApproval:
                content.title = "SereinBar — \(agent.name) needs approval"
                content.body = agent.detail ?? "Waiting for your approval to continue."
            case .error:
                content.title = "SereinBar — \(agent.name) hit an error"
                content.body = agent.detail ?? "The agent reported an error."
            default:
                continue
            }
            content.sound = .default

            let identifier = "SereinBar.\(agent.id).\(agent.state.rawValue)"
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
            center.add(request) { _ in }
        }
    }
}
