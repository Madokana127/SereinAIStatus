import XCTest
@testable import SereinAIStatus

final class MenuBarRingCarouselTests: XCTestCase {
    private func agents(_ states: [AgentRunState]) -> [AgentStatusItem] {
        states.enumerated().map { index, state in
            AgentStatusItem(id: "a\(index)", kind: AgentKind.allCases[index],
                            name: "Agent \(index)", state: state)
        }
    }

    func testApprovalFocusTransfersOnlyBetweenUrgentArcs() throws {
        for third in [AgentRunState.running, .completed, .error, .waitingApproval] {
            let items = agents([.waitingApproval, .waitingApproval, third])
            let count = third == .error || third == .waitingApproval ? 3 : 2
            for cycle in 0..<12 {
                let start = Double(cycle) * 2.4
                let current = cycle % count
                let next = (cycle + 1) % count
                let frame = try XCTUnwrap(MenuBarRingCarousel.resolve(agents: items, time: start))
                XCTAssertTrue(frame.isAlertLocked)
                XCTAssertEqual(frame.primaryIndex, current)
                let fade = try XCTUnwrap(MenuBarRingCarousel.resolve(agents: items, time: start + 2.26))
                XCTAssertEqual(fade.secondaryIndex, next)
                for index in items.indices {
                    XCTAssertEqual(frame.lineWidth(at: index, count: 3), index == current ? 2.65 : 1.85, accuracy: 0.001)
                    XCTAssertEqual(fade.lineWidth(at: index, count: 3),
                                   index == current || index == next ? 2.25 : 1.85, accuracy: 0.001)
                }
            }
        }
    }

    func testEmptyAndSingleAgent() {
        XCTAssertNil(MenuBarRingCarousel.resolve(agents: [], time: 0))
        for state: AgentRunState in [.running, .waitingApproval, .error] {
            XCTAssertEqual(MenuBarRingCarousel.resolve(agents: agents([state]), time: 2.26),
                           .init(primaryIndex: 0, secondaryIndex: nil, crossfadeProgress: 0,
                                 isAlertLocked: state != .running))
        }
    }

    func testHoldsAndSmoothlyTransfersFocusIncludingWraparound() throws {
        let items = agents([.running, .toolCalling, .delegating])
        for (index, start) in [0.0, 2.4, 4.8, 7.2].enumerated() {
            let current = index % 3
            let next = (index + 1) % 3
            for offset in [0.0, 1.2, 2.12] {
                XCTAssertEqual(MenuBarRingCarousel.resolve(agents: items, time: start + offset),
                               .init(primaryIndex: current, secondaryIndex: nil,
                                     crossfadeProgress: 0, isAlertLocked: false))
            }
            for (offset, progress) in [(2.19, 0.15625), (2.26, 0.5), (2.33, 0.84375)] {
                let frame = try XCTUnwrap(MenuBarRingCarousel.resolve(agents: items, time: start + offset))
                XCTAssertFalse(frame.isAlertLocked)
                XCTAssertEqual(frame.primaryIndex, current)
                XCTAssertEqual(frame.secondaryIndex, next)
                XCTAssertEqual(frame.crossfadeProgress, progress, accuracy: 1e-10)
                XCTAssertEqual(frame.focusWeight(at: current), 1 - progress, accuracy: 1e-10)
                XCTAssertEqual(frame.focusWeight(at: next), progress, accuracy: 1e-10)
                XCTAssertEqual(frame.focusWeight(at: (next + 1) % 3), 0)
            }
        }
    }

    func testSingleAlertNeverFades() {
        for alert: AgentRunState in [.waitingApproval, .error] {
            let items = agents([.running, .delegating, alert])
            for time in [-1.0, 0, 2.26, 2.4, 4.79, 7.2, 812_345_678.9] {
                XCTAssertEqual(MenuBarRingCarousel.resolve(agents: items, time: time),
                               .init(primaryIndex: 2, secondaryIndex: nil,
                                     crossfadeProgress: 0, isAlertLocked: true))
            }
        }
    }

    func testMultipleAlertsOnlyRotateBetweenUrgentIndices() throws {
        for alert: AgentRunState in [.waitingApproval, .error] {
            let items = agents([.waitingApproval, .running, alert])
            for (cycle, current) in [0, 2, 0, 2].enumerated() {
                let start = Double(cycle) * 2.4
                XCTAssertEqual(MenuBarRingCarousel.resolve(agents: items, time: start),
                               .init(primaryIndex: current, secondaryIndex: nil,
                                     crossfadeProgress: 0, isAlertLocked: true))
                let fade = try XCTUnwrap(MenuBarRingCarousel.resolve(agents: items, time: start + 2.26))
                XCTAssertTrue(fade.isAlertLocked)
                XCTAssertEqual(fade.primaryIndex, current)
                XCTAssertEqual(fade.secondaryIndex, 2 - current)
                XCTAssertEqual(fade.crossfadeProgress, 0.5, accuracy: 1e-10)
            }
        }
    }

    func testCustomTimingAndDisabledFade() {
        let items = agents([.running, .running])
        XCTAssertEqual(MenuBarRingCarousel.resolve(agents: items, time: 1.75, cycleDuration: 1, fadeDuration: 0.5),
                       .init(primaryIndex: 1, secondaryIndex: 0, crossfadeProgress: 0.5, isAlertLocked: false))
        XCTAssertEqual(MenuBarRingCarousel.resolve(agents: items, time: 1.99, cycleDuration: 1, fadeDuration: 0),
                       .init(primaryIndex: 1, secondaryIndex: nil, crossfadeProgress: 0, isAlertLocked: false))
    }
}
