import XCTest
@testable import SereinAIStatus

final class HookOnlyTests: XCTestCase {
    func testHookOnlyModeIgnoresProcessesAndMagpieUsage() {
        let now = Date()
        let event = MagpieUsageEvent(id: "1", timestamp: now, agent: "codex", provider: "", model: "")
        let magpie = MagpieSnapshot(online: true, quotas: [
            .init(id: "quota", provider: "", accountName: "", windows: [.init(id: "day", name: "", used: 95)])
        ], recentEvents: [event], tokensByAgent: [.codex: .init(tokensIn: 42)], lastEventByAgent: [.codex: event])
        let snapshot = StatusMerger().merge(magpie: magpie, processes: [
            .init(kind: .antigravity, pid: 1, isActive: true)
        ], hooks: [], now: now, hookOnly: true)
        XCTAssertTrue(snapshot.agents.isEmpty)
        XCTAssertTrue(snapshot.lowQuotaWarning)
        XCTAssertTrue(snapshot.magpieOnline)
        XCTAssertEqual(snapshot.totalTokensToday, 42)
        XCTAssertEqual(snapshot.recentEvents, [event])
    }

    func testUniversalParentTagDelegationForAnyAgentPair() async {
        let now = Date()
        let pairs: [(AgentKind, AgentKind)] = [(.antigravity, .codex), (.codex, .antigravity),
                                              (.antigravity, .antigravity), (.claudeCode, .deepseekHarness)]
        for (parent, child) in pairs {
            let server = HookServer()
            await server.ingest(payload: .init(agent: parent.rawValue, state: "Stop", sessionId: "parent"), now: now)
            var payload = HookEventPayload(agent: child.rawValue, state: "running", sessionId: "child",
                                           parentAgent: parent.rawValue, parentSessionId: " parent ")
            await server.ingest(payload: payload, now: now)
            let active = await server.activeEventRecords(now: now)
            XCTAssertEqual(active.count, 2)
            payload.state = "Stop"
            await server.ingest(payload: payload, now: now)
            let finished = await server.activeEventRecords(now: now)
            for hookOnly in [true, false] {
                func items(_ records: [HookEventRecord]) -> [AgentStatusItem] {
                    StatusMerger().merge(magpie: .empty, processes: [], hooks: records,
                                         now: now, hookOnly: hookOnly).agents
                }
                XCTAssertEqual(items(active).map(\.id), ["\(parent.rawValue):parent"])
                XCTAssertEqual(items(active).map(\.state), [.delegating])
                XCTAssertEqual(items(finished).map(\.state), [.idle])
                var tracker = CompletionFlashTracker()
                _ = tracker.update(items(active), now: now)
                XCTAssertEqual(tracker.update(items(finished), now: now).first?.state, .completed)
                XCTAssertEqual(tracker.update(items(finished), now: now.addingTimeInterval(10)).first?.state, .idle)
            }
        }
    }

    func testSameSessionChildAndApprovalAfterParentExpiry() async {
        let server = HookServer()
        let now = Date()
        await server.ingest(payload: .init(agent: "codex", state: "idle", sessionId: "same"), now: now)
        for (session, state) in [("same", "running"), ("other", "waiting_approval")] {
            await server.ingest(payload: .init(agent: "codex", state: state, sessionId: session,
                                               parentAgent: "codex", parentSessionId: "same"), now: now)
        }
        let records = await server.activeEventRecords(now: now)
        XCTAssertEqual(records.count, 3)
        let later = now.addingTimeInterval(16)
        let result = StatusMerger().merge(magpie: .empty, processes: [], hooks: records, now: later, hookOnly: true)
        XCTAssertEqual(result.agents.map(\.state), [.waitingApproval])
        XCTAssertEqual(result.agents.first?.id, "codex:same")
    }
}
