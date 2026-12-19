import XCTest
@testable import SereinAIStatus

final class ConsoleReopenGuardTests: XCTestCase {
    func testExternalDismissalConsumesOnlyOneClick() {
        var guardState = ConsoleReopenGuard()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        XCTAssertFalse(guardState.consumeClick(at: start))
        guardState.recordDismissal(at: start)
        XCTAssertTrue(guardState.consumeClick(at: start.addingTimeInterval(0.01)))
        XCTAssertFalse(guardState.consumeClick(at: start.addingTimeInterval(0.02)))
    }

    func testClickAllowedAtQuarterSecondBoundary() {
        var guardState = ConsoleReopenGuard()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        guardState.recordDismissal(at: start)
        XCTAssertFalse(guardState.consumeClick(at: start.addingTimeInterval(0.25)))
    }
}
