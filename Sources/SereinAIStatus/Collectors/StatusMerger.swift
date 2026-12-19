//
//  StatusMerger.swift
//  SereinAIStatus
//
//  Stage 2A: Deterministic merge of Magpie, process probe and hook data.
//

import Foundation

public struct StatusMerger: StatusMerging, Sendable {

    /// How recent a Magpie usage event must be to imply an agent is running.
    public let recentEventWindow: TimeInterval

    public init(recentEventWindow: TimeInterval = 15) {
        self.recentEventWindow = recentEventWindow
    }

    public func merge(
        magpie: MagpieSnapshot,
        processes: [ProcessAgentObservation],
        hooks: [AgentKind: HookEventRecord],
        now: Date,
        hookOnly: Bool = false
    ) -> DashboardSnapshot {
        merge(magpie: magpie, processes: processes, hooks: Array(hooks.values), now: now, hookOnly: hookOnly)
    }

    private struct Instance: Hashable {
        let kind: AgentKind
        let session: String?

        init(_ kind: AgentKind, _ session: String? = nil) {
            self.kind = kind
            self.session = session?.isEmpty == false ? session : nil
        }

        var id: String { session.map { "\(kind.rawValue):\($0)" } ?? kind.rawValue }
    }

    public func merge(
        magpie: MagpieSnapshot,
        processes: [ProcessAgentObservation],
        hooks: [HookEventRecord],
        now: Date,
        hookOnly: Bool = false
    ) -> DashboardSnapshot {
        let processes = hookOnly ? [] : processes
        let validHooks = hooks.filter { $0.expiresAt > now }
        var children = Set(processes.filter(\.isSubagent).map(\.kind))
        children.formUnion(validHooks.filter(\.isSubagent).map(\.kind))

        let childSessions = Set(processes.filter(\.isSubagent).map { Instance($0.kind, $0.sessionId) }
            .filter { $0.session != nil })
        var activeHooks: [Instance: HookEventRecord] = [:]
        for hook in validHooks where !hook.isSubagent {
            let key = Instance(hook.kind, hook.sessionId)
            if childSessions.contains(key) { continue }
            if let old = activeHooks[key], old.receivedAt > hook.receivedAt { continue }
            activeHooks[key] = hook
        }
        var observations: [Instance: ProcessAgentObservation] = [:]
        for row in processes where !row.isSubagent {
            let key = Instance(row.kind, row.sessionId)
            if let old = observations[key] {
                if old.isActive != row.isActive ? old.isActive : old.cpuPercent >= row.cpuPercent { continue }
            }
            observations[key] = row
        }

        // Kind-wide signals must not create a phantom session alongside named ones.
        var instances = Set(activeHooks.keys).union(observations.keys)
        var kinds = Set(instances.map(\.kind))
        if !hookOnly {
            kinds.formUnion(magpie.configuredModels.keys)
            kinds.formUnion(magpie.tokensByAgent.keys)
            kinds.formUnion(magpie.lastEventByAgent.keys)
        }
        for kind in kinds {
            let generic = Instance(kind)
            let named = instances.filter { $0.kind == kind && $0.session != nil }
            if named.isEmpty {
                instances.insert(generic)
            } else {
                instances.remove(generic)
                // Legacy hooks can be paired unambiguously with a single database.
                if named.count == 1, let key = named.first, activeHooks[key] == nil {
                    activeHooks[key] = activeHooks[generic]
                }
            }
        }

        var delegation: [Instance: AgentRunState] = [:]
        for child in validHooks where child.isSubagent && child.state.isActive {
            guard let parent = child.parentKind else { continue }
            let target: Instance
            if let session = Self.nonEmpty(child.parentSessionId) {
                target = Instance(parent, session)
            } else {
                target = activeHooks.filter { $0.key.kind == parent }
                    .max { $0.value.receivedAt < $1.value.receivedAt }?.key ?? Instance(parent)
            }
            instances.insert(target)
            if delegation[target] != .waitingApproval {
                delegation[target] = child.state == .waitingApproval ? .waitingApproval : .delegating
            }
        }

        var items: [AgentStatusItem] = []
        for key in instances {
            let kind = key.kind
            let hook = activeHooks[key]
            let process = observations[key] ?? observations[Instance(kind)]
            if delegation[key] == nil, children.contains(kind), hook == nil, process == nil { continue }
            let lastEvent = hookOnly ? nil : magpie.lastEventByAgent[kind]
            let tokens = magpie.tokensByAgent[kind] ?? AgentTokenTotals()
            let configuredModel = magpie.configuredModels[kind]

            let recentEvent: MagpieUsageEvent?
            if let lastEvent {
                let age = now.timeIntervalSince(lastEvent.timestamp)
                recentEvent = (age <= recentEventWindow && age >= -recentEventWindow) ? lastEvent : nil
            } else {
                recentEvent = nil
            }

            var state: AgentRunState
            let projectPath: String?
            var detail: String?
            var source: StatusSource
            let lastActiveAt: Date?

            if kind == .magpie {
                // Gateway activity belongs to its clients.
                state = process == nil ? .offline : .idle
                projectPath = nil
                detail = nil
                source = process == nil ? .magpie : .process
                lastActiveAt = nil
            } else if let hook {
                if process?.observedState == .waitingApproval, hook.state.isActive || hook.state == .idle {
                    state = .waitingApproval
                    detail = process?.detail ?? "等待批准"
                } else if hook.state == .idle, process?.hasActiveSubagent == true {
                    state = .delegating
                    detail = process?.detail ?? "等待子任务完成"
                } else {
                    state = hook.state
                    detail = Self.hookDetail(for: hook)
                }
                projectPath = hook.projectPath
                source = process != nil ? .merged : .hook
                lastActiveAt = hook.receivedAt
            } else if let process, let observed = process.observedState {
                state = observed == .idle && process.hasActiveSubagent ? .delegating : observed
                projectPath = nil
                detail = process.detail
                source = .process
                lastActiveAt = state.isActive ? now : nil
            } else if delegation[key] != nil {
                state = .idle
                projectPath = nil
                detail = nil
                source = .hook
                lastActiveAt = nil
            } else if let recentEvent, !children.contains(kind) || process?.isActive == true {
                // A child's usage cannot independently activate an idle host of the same kind.
                // Rule 2: very recent Magpie usage implies running / error.
                state = recentEvent.statusCode >= 400 ? .error : .running
                projectPath = nil
                if recentEvent.statusCode >= 400 {
                    detail = recentEvent.error ?? "HTTP \(recentEvent.statusCode)"
                } else {
                    detail = nil
                }
                source = process != nil ? .merged : .magpie
                lastActiveAt = recentEvent.timestamp
            } else if let process {
                // Rule 3: process presence.
                state = process.isActive ? .running : .idle
                projectPath = nil
                detail = process.detail
                source = .process
                lastActiveAt = process.isActive ? now : nil
            } else if configuredModel != nil || magpie.tokensByAgent[kind] != nil {
                // Rule 4: configured in Magpie or used today, but nothing running.
                state = .offline
                projectPath = nil
                detail = nil
                source = .magpie
                lastActiveAt = lastEvent?.timestamp
            } else {
                continue
            }

            if process?.hasActiveSubagent == true, state == .running || state == .toolCalling {
                state = .delegating
            }
            if let delegated = delegation[key], state != .waitingApproval {
                state = delegated
                detail = state == .waitingApproval ? "等待批准" : "等待子任务完成"
                source = process == nil ? .hook : .merged
            }
            let model = configuredModel ?? Self.nonEmpty(lastEvent?.model)

            items.append(
                AgentStatusItem(
                    id: key.id,
                    kind: kind,
                    name: kind.displayName,
                    state: state,
                    model: model,
                    projectPath: projectPath,
                    detail: detail,
                    pid: process?.pid,
                    cpuPercent: process?.cpuPercent,
                    memoryMB: process?.memoryMB,
                    tokensInToday: tokens.tokensIn,
                    tokensOutToday: tokens.tokensOut,
                    lastActiveAt: lastActiveAt,
                    source: source
                )
            )
        }

        items.sort { lhs, rhs in
            if lhs.state.priority != rhs.state.priority {
                return lhs.state.priority > rhs.state.priority
            }
            let lhsTokens = lhs.tokensInToday + lhs.tokensOutToday
            let rhsTokens = rhs.tokensInToday + rhs.tokensOutToday
            if lhsTokens != rhsTokens {
                return lhsTokens > rhsTokens
            }
            if lhs.kind.displayName != rhs.kind.displayName {
                return lhs.kind.displayName < rhs.kind.displayName
            }
            return lhs.id < rhs.id
        }

        let totalTokens = magpie.tokensByAgent.values.reduce(0) { partial, totals in
            partial + totals.tokensIn + totals.tokensOut
        }

        let quotaHealth = Self.evaluateQuotaHealth(magpie.quotas)

        return DashboardSnapshot(
            agents: items,
            quotas: magpie.quotas,
            recentEvents: magpie.recentEvents,
            totalTokensToday: magpie.totalTokensToday ?? totalTokens,
            activeCount: items.filter { $0.state.isActive }.count,
            waitingCount: items.filter { $0.state == .waitingApproval }.count,
            errorCount: items.filter { $0.state == .error }.count,
            magpieOnline: magpie.online,
            lastUpdatedAt: now,
            lowQuotaWarning: quotaHealth.lowQuotaWarning,
            lowestRemainingPercent: quotaHealth.lowestRemainingPercent
        )
    }

    // MARK: - Quota health

    /// Percentage remaining at or below which the menu bar ring turns yellow.
    public static let lowQuotaThreshold: Double = 5.0

    /// Evaluates every `QuotaWindow.used` across all quotas and reports whether
    /// any window has `lowQuotaThreshold` percent or less remaining, plus the
    /// smallest remaining percentage (0...100) found.
    public static func evaluateQuotaHealth(
        _ quotas: [MagpieQuotaSummary]
    ) -> (lowQuotaWarning: Bool, lowestRemainingPercent: Double?) {
        var lowest: Double?
        for quota in quotas {
            for window in quota.windows {
                guard let used = window.used else { continue }
                let usedPercent = normalizedUsedPercent(used: used, display: window.display)
                let remaining = roundToHundredths(max(0, min(100, 100.0 - usedPercent)))
                if lowest == nil || remaining < lowest! {
                    lowest = remaining
                }
            }
        }
        guard let lowest else { return (false, nil) }
        return (lowest <= lowQuotaThreshold, lowest)
    }

    /// Normalizes a `QuotaWindow.used` value to a 0...100 percentage.
    ///
    /// Magpie's `quotas.json` is inconsistent across providers: some write a
    /// 0...100 percentage (e.g. `96`), others a 0...1 fraction (e.g. `0.96`).
    /// Rules, in order:
    /// - `used <= 0` → `0%`.
    /// - `used > 1` → already a percentage, clamped to `0...100`.
    /// - `0 < used < 1` → a fraction (`0.96` → `96%`), clamped to `100`.
    /// - `used == 1` → ambiguous between "1%" and "100%". If `display` carries a
    ///   percentage, trust the number it shows (`"1%"` → 1, `"100%"` → 100);
    ///   otherwise treat it as 1% so we never raise a false low-quota warning.
    public static func normalizedUsedPercent(used: Double, display: String?) -> Double {
        if used <= 0 { return 0 }
        if used > 1 { return roundToHundredths(min(100, used)) }

        if used < 1 {
            return roundToHundredths(min(100, used * 100))
        }

        // used == 1.0
        if let display, display.contains("%"), let shown = firstNumber(in: display) {
            return roundToHundredths(min(100, max(0, shown)))
        }
        return 1.0
    }

    /// First numeric token in `text`, e.g. `"96%"` → 96, `"remaining 4.5%"` → 4.5.
    private static func firstNumber(in text: String) -> Double? {
        var buffer = ""
        var seenDot = false
        for character in text {
            if character.isNumber {
                buffer.append(character)
            } else if character == ".", !buffer.isEmpty, !seenDot {
                buffer.append(character)
                seenDot = true
            } else if !buffer.isEmpty {
                break
            }
        }
        return Double(buffer)
    }

    private static func roundToHundredths(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    // MARK: - Detail helpers

    private static func hookDetail(for hook: HookEventRecord) -> String? {
        if let detail = nonEmpty(hook.detail) {
            return detail
        }
        if let tool = nonEmpty(hook.toolName) {
            return "Tool: \(tool)"
        }
        switch hook.state {
        case .waitingApproval: return "Waiting approval"
        case .delegating: return "Delegating"
        case .toolCalling: return "Calling tool"
        case .running: return "Running"
        case .error: return "Error"
        case .completed: return "Completed"
        case .idle: return "Idle"
        case .offline: return "Offline"
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
