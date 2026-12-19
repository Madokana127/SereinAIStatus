//
//  CollectorProtocols.swift
//  SereinAIStatus
//
//  Stage 1: Collector / probe / hook / merger contracts shared between stages.
//

import Foundation

// MARK: - AgentTokenTotals

public struct AgentTokenTotals: Equatable, Sendable {
    public var tokensIn: Int
    public var tokensOut: Int

    public init(tokensIn: Int = 0, tokensOut: Int = 0) {
        self.tokensIn = tokensIn
        self.tokensOut = tokensOut
    }

    public var total: Int { tokensIn + tokensOut }
}

// MARK: - MagpieSnapshot

public struct MagpieSnapshot: Equatable, Sendable {
    public var totalTokensToday: Int? = nil
    public var online: Bool
    /// Model configured for each agent according to Magpie, e.g. [.claudeCode: "claude-sonnet-4"].
    public var configuredModels: [AgentKind: String]
    public var quotas: [MagpieQuotaSummary]
    public var recentEvents: [MagpieUsageEvent]
    public var tokensByAgent: [AgentKind: AgentTokenTotals]
    public var lastEventByAgent: [AgentKind: MagpieUsageEvent]

    public init(
        online: Bool = false,
        configuredModels: [AgentKind: String] = [:],
        quotas: [MagpieQuotaSummary] = [],
        recentEvents: [MagpieUsageEvent] = [],
        tokensByAgent: [AgentKind: AgentTokenTotals] = [:],
        lastEventByAgent: [AgentKind: MagpieUsageEvent] = [:]
    ) {
        self.online = online
        self.configuredModels = configuredModels
        self.quotas = quotas
        self.recentEvents = recentEvents
        self.tokensByAgent = tokensByAgent
        self.lastEventByAgent = lastEventByAgent
    }

    public static let empty = MagpieSnapshot(
        online: false,
        configuredModels: [:],
        quotas: [],
        recentEvents: [],
        tokensByAgent: [:],
        lastEventByAgent: [:]
    )
}

// MARK: - ProcessAgentObservation

public struct ProcessAgentObservation: Codable, Equatable, Sendable {
    public var kind: AgentKind
    public var sessionId: String?
    public var pid: Int32
    public var cpuPercent: Double
    public var memoryMB: Double
    public var command: String
    public var isActive: Bool
    public var detail: String?
    @DefaultFalse public var isSubagent: Bool
    @DefaultFalse public var hasActiveSubagent: Bool
    public var observedState: AgentRunState?

    public init(
        kind: AgentKind,
        pid: Int32,
        cpuPercent: Double = 0,
        memoryMB: Double = 0,
        command: String = "",
        isActive: Bool = false,
        detail: String? = nil,
        isSubagent: Bool = false,
        hasActiveSubagent: Bool = false,
        observedState: AgentRunState? = nil,
        sessionId: String? = nil
    ) {
        self.kind = kind
        self.sessionId = sessionId
        self.pid = pid
        self.cpuPercent = cpuPercent
        self.memoryMB = memoryMB
        self.command = command
        self.isActive = isActive
        self.detail = detail
        self.isSubagent = isSubagent
        self.hasActiveSubagent = hasActiveSubagent
        self.observedState = observedState
    }
}

// MARK: - HookEventRecord

public struct HookEventRecord: Codable, Equatable, Sendable {
    public var kind: AgentKind
    public var sessionId: String?
    public var parentKind: AgentKind?
    public var parentSessionId: String?
    public var state: AgentRunState
    public var projectPath: String?
    public var toolName: String?
    public var detail: String?
    public var receivedAt: Date
    public var expiresAt: Date
    @DefaultFalse public var isSubagent: Bool

    public init(
        kind: AgentKind,
        state: AgentRunState,
        projectPath: String? = nil,
        toolName: String? = nil,
        detail: String? = nil,
        receivedAt: Date = Date(),
        expiresAt: Date,
        isSubagent: Bool = false,
        sessionId: String? = nil,
        parentKind: AgentKind? = nil,
        parentSessionId: String? = nil
    ) {
        self.kind = kind
        self.sessionId = sessionId
        self.parentKind = parentKind
        self.parentSessionId = parentSessionId
        self.state = state
        self.projectPath = projectPath
        self.toolName = toolName
        self.detail = detail
        self.receivedAt = receivedAt
        self.expiresAt = expiresAt
        self.isSubagent = isSubagent
    }
}

// MARK: - Collector Protocols

public protocol MagpieCollectorProtocol: Sendable {
    func collect() async -> MagpieSnapshot
}

public protocol ProcessProbeProtocol: Sendable {
    func probe() async -> [ProcessAgentObservation]
}

public protocol HookServerProtocol: Sendable {
    var port: UInt16 { get }
    func start() async throws
    func stop() async
    func activeEventRecords(now: Date) async -> [HookEventRecord]
    func setOnEvent(_ handler: (@Sendable () -> Void)?) async
}

public protocol StatusMerging: Sendable {
    func merge(
        magpie: MagpieSnapshot,
        processes: [ProcessAgentObservation],
        hooks: [HookEventRecord],
        now: Date,
        hookOnly: Bool
    ) -> DashboardSnapshot
}
