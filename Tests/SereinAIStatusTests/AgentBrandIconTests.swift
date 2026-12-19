import AppKit
import SwiftUI
import XCTest
@testable import SereinAIStatus

final class AgentBrandIconTests: XCTestCase {
    @MainActor
    func testMonochromeRendering() throws {
        try checkTint(.black, expected: 0)
        try checkTint(.white, expected: 1)
    }

    @MainActor
    private func checkTint(_ tint: Color, expected: CGFloat) throws {
        for kind in AgentKind.allCases {
            let icon = AgentBrandIcon(kind: kind, size: 13.5, monochromeColor: tint)
            let renderer = ImageRenderer(content: icon)
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            var visible = 0
            for row in 0..<bitmap.pixelsHigh {
                for column in 0..<bitmap.pixelsWide {
                    let pixel = try XCTUnwrap(bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB))
                    guard pixel.alphaComponent > 0.5 else { continue }
                    visible += 1
                    let components = [pixel.redComponent, pixel.greenComponent, pixel.blueComponent]
                    guard components.allSatisfy({ abs($0 - expected) < 0.02 }) else {
                        return XCTFail("Unexpected tint for \(kind) at \(column), \(row): \(pixel)")
                    }
                }
            }
            XCTAssertGreaterThan(visible, 0, kind.rawValue)
        }
    }

    @MainActor
    func testSVGTemplates() throws {
        for template in [AgentBrandIcon.codex, AgentBrandIcon.antigravity, AgentBrandIcon.clawd, AgentBrandIcon.deepSeek] {
            let image = try XCTUnwrap(template)
            XCTAssertTrue(image.isValid)
            XCTAssertTrue(image.isTemplate)
            XCTAssertEqual(image.size, NSSize(width: 24, height: 24))
        }

        for tint in [Color.black, nil] {
            let renderer = ImageRenderer(content: AgentBrandIcon(kind: .codex, size: 95, monochromeColor: tint))
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            func pixel(_ x: CGFloat, _ y: CGFloat) throws -> NSColor {
                let color = bitmap.colorAt(x: Int((x - 2) * 9.5), y: Int((y - 2) * 9.5))
                return try XCTUnwrap(color?.usingColorSpace(.sRGB))
            }
            XCTAssertEqual(try pixel(4, 4).alphaComponent, 0)
            XCTAssertEqual(try pixel(12, 8).alphaComponent, 0)
            XCTAssertGreaterThan(try pixel(10.1, 12).alphaComponent, 0.95)
            XCTAssertGreaterThan(try pixel(14, 14.5).alphaComponent, 0.95)
            let top = try pixel(11, 3)
            let bottom = try pixel(13, 21)
            XCTAssertGreaterThan(top.alphaComponent, 0.95)
            XCTAssertGreaterThan(bottom.alphaComponent, 0.95)
            if tint == nil {
                XCTAssertGreaterThan(top.redComponent, bottom.redComponent)
                XCTAssertGreaterThan(bottom.blueComponent, 0.95)
            }
        }
    }
}
