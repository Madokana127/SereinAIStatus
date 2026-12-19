import XCTest
@testable import SereinAIStatus

final class SessionStatusTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1000)

    private func item(_ state: AgentRunState, session: String = "a") -> AgentStatusItem {
        AgentStatusItem(id: "antigravity:\(session)", kind: .antigravity, name: "Antigravity", state: state)
    }

    func testCompletionKeepsSlotUntilExactDeadline() {
        for initial in [AgentRunState.running, .waitingApproval, .toolCalling, .delegating] {
            for end in [[item(.idle)], [item(.offline)], []] {
                var tracker = CompletionFlashTracker()
                var allocator = ActiveSlotAllocator()
                let sibling = item(.running, session: "b")
                let live = tracker.update([item(initial), sibling], now: start)
                let slots = allocator.allocate(liveAgents: live)
                for seconds in [1.0, 5, 10.999] {
                    let displayed = tracker.update([sibling] + end, now: start.addingTimeInterval(seconds))
                    let ring = allocator.allocate(liveAgents: displayed)
                    XCTAssertEqual(ring.map(\.id), slots.map(\.id))
                    XCTAssertEqual(ring.map(\.state), [.completed, .running])
                    XCTAssertEqual(ring.first?.detail, "已完成")
                    XCTAssertEqual(displayed.filter { $0.state.isActive }.count, 1)
                    XCTAssertEqual(tracker.nextExpiry, start.addingTimeInterval(11))
                }
                let expired = tracker.update([sibling] + end, now: start.addingTimeInterval(11))
                XCTAssertEqual(expired, [sibling] + end)
                XCTAssertEqual(allocator.allocate(liveAgents: expired), [sibling])
                XCTAssertNil(tracker.nextExpiry)
            }
        }
    }

    func testNewActivityAndErrorsPreemptCompletionImmediately() {
        for state in [AgentRunState.running, .waitingApproval, .toolCalling, .delegating, .error] {
            var tracker = CompletionFlashTracker()
            _ = tracker.update([item(.running)], now: start)
            XCTAssertEqual(tracker.update([item(.idle)], now: start.addingTimeInterval(1)).first?.state, .completed)
            let resumed = tracker.update([item(state)], now: start.addingTimeInterval(5))
            XCTAssertEqual(resumed, [item(state)])
            XCTAssertNil(tracker.nextExpiry)
            let stopped = tracker.update([], now: start.addingTimeInterval(6))
            XCTAssertEqual(stopped.first?.state, state == .error ? nil : .completed)
        }
    }

    func testSimultaneousHooksAndMatchingProcessUseDistinctStableSlots() async {
        let server = HookServer()
        for (id, state) in [("conv-1", "running"), ("conv-2", "waiting_approval")] {
            await server.ingest(payload: .init(agent: "antigravity", state: state, sessionId: id), now: start)
        }
        let hooks = await server.activeEventRecords(now: start)
        XCTAssertEqual(hooks.count, 2)
        var allocator = ActiveSlotAllocator()
        let merger = StatusMerger()
        let first = merger.merge(magpie: .empty, processes: [], hooks: hooks, now: start)
        let slots = allocator.allocate(liveAgents: first.agents)
        XCTAssertEqual(slots.map(\.id), ["antigravity:conv-2", "antigravity:conv-1"])
        XCTAssertEqual(slots.map(\.state), [.waitingApproval, .running])
        XCTAssertEqual(first.activeCount, 2)
        XCTAssertEqual(first.waitingCount, 1)

        let process = ProcessAgentObservation(kind: .antigravity, pid: 42, isActive: true,
                                              observedState: .waitingApproval, sessionId: "conv-1")
        let merged = merger.merge(magpie: .empty, processes: [process], hooks: hooks, now: start)
        let updated = allocator.allocate(liveAgents: merged.agents)
        XCTAssertEqual(updated.map(\.id), slots.map(\.id))
        XCTAssertEqual(updated.map(\.source), [.hook, .merged])
        XCTAssertEqual(updated.map(\.state), [.waitingApproval, .waitingApproval])
    }
}
