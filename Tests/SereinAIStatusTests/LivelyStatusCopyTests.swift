import XCTest
@testable import SereinAIStatus

final class LivelyStatusCopyTests: XCTestCase {
    func testEveryStateHasStableNonemptyCopy() {
        for state in AgentRunState.allCases {
            var item = AgentStatusItem(id: "codex:123", kind: .codex, name: "Codex", state: state)
            let copy = LivelyStatusCopy(item)
            XCTAssertFalse(copy.phrase.isEmpty, state.rawValue)
            XCTAssertNil(copy.metadata)
            item.lastActiveAt = Date()
            item.tokensInToday += 10
            XCTAssertEqual(copy, LivelyStatusCopy(item))
        }
    }

    func testMetadataPriorityAndFallbacks() {
        var item = AgentStatusItem(id: "a", kind: .codex, name: "Codex", state: .running,
                                   model: " GPT ", detail: "Tool: Bash")
        XCTAssertEqual(LivelyStatusCopy(item).metadata, "GPT")
        item.model = " "
        XCTAssertEqual(LivelyStatusCopy(item).metadata, "Tool: Bash")
        item.state = .toolCalling
        XCTAssertEqual(LivelyStatusCopy(item).metadata, "Tool: Bash")
        item.detail = "Calling tool"
        XCTAssertNil(LivelyStatusCopy(item).metadata)
        item.state = .completed
        item.detail = "done"
        XCTAssertNil(LivelyStatusCopy(item).metadata)
    }
}
