import AppKit
import XCTest
@testable import SereinAIStatus

final class MenuBarRingRendererTests: XCTestCase {
    @MainActor
    func testCompletedRingFlashesSolidGreenAtTwoHertz() throws {
        XCTAssertEqual(MenuBarRingRenderer.frameInterval, 1.0 / 24)
        let item = AgentStatusItem(id: "a", kind: .codex, name: "A", state: .completed)
        for (time, alpha) in [(0.125, 1.0), (0.375, 0.22), (0.625, 1.0)] {
            let image = MenuBarRingRenderer.image(agents: [item], lowQuotaWarning: false, time: time)
            // Draw into explicit sRGB to avoid TIFF device-profile conversions.
            let context = try XCTUnwrap(CGContext(data: nil, width: 68, height: 56, bitsPerComponent: 8,
                                                  bytesPerRow: 68 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: CGRect(x: 0, y: 0, width: 68, height: 56))
            NSGraphicsContext.restoreGraphicsState()
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            // The left midpoint lies on the arc, away from the monochrome center.
            let offset = (28 * 68 + 9) * 4
            for (channel, value) in [34.0, 197, 94, 255].enumerated() {
                XCTAssertEqual(Double(bytes[offset + channel]), value * alpha, accuracy: 2)
            }
        }
    }

    @MainActor
    func testNativeImageRendererProducesNonEmptyExpectedSize() throws {
        let states: [AgentRunState] = [.delegating, .waitingApproval, .running]
        for count in 0...3 {
            let agents = (0..<count).map { index in
                AgentStatusItem(
                    id: "agent-\(index)",
                    kind: AgentKind.allCases[index % AgentKind.allCases.count],
                    name: "Agent \(index)",
                    state: count == 0 ? .idle : states[(index + count - 1) % states.count]
                )
            }
            let image = MenuBarRingRenderer.image(
                agents: agents,
                lowQuotaWarning: count == 0,
                time: 1.25
            )
            XCTAssertTrue(image.isValid)
            XCTAssertEqual(image.size, NSSize(width: 34, height: 28))
            XCTAssertGreaterThan(try XCTUnwrap(image.tiffRepresentation).count, 0)
        }
    }

    @MainActor
    func testCompleteCenterArtworkDuringRotationAndAlertLock() throws {
        func center(_ items: [AgentStatusItem], at time: Double) throws -> [UInt8] {
            let image = MenuBarRingRenderer.image(agents: items, lowQuotaWarning: false, time: time)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(image.tiffRepresentation)))
            var alpha: [UInt8] = []
            for y in (7 * bitmap.pixelsHigh / 28)..<(21 * bitmap.pixelsHigh / 28) {
                for x in (10 * bitmap.pixelsWide / 34)..<(24 * bitmap.pixelsWide / 34) {
                    let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y))
                    alpha.append(UInt8((color.alphaComponent * 255).rounded()))
                }
            }
            return alpha
        }

        let first = AgentStatusItem(id: "a", kind: .codex, name: "A", state: .running)
        let second = AgentStatusItem(id: "b", kind: .claudeCode, name: "B", state: .delegating)
        let alert = AgentStatusItem(id: "c", kind: .rex, name: "C", state: .error)
        let a = try center([first], at: 0)
        let b = try center([second], at: 0)
        let c = try center([alert], at: 0)
        for artwork in [a, b, c] { XCTAssertTrue(artwork.contains { $0 > 0 }) }
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(try center([first, second], at: 0), a)
        XCTAssertEqual(try center([first, second], at: 2.4), b)
        let midpoint = try center([first, second], at: 2.26)
        XCTAssertNotEqual(midpoint, a)
        XCTAssertNotEqual(midpoint, b)
        XCTAssertEqual(try center([first, second, alert], at: 2.26), c)
        XCTAssertEqual(try center([first, second, alert], at: 4.79), c)
    }
}
