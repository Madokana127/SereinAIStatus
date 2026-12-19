import SwiftUI
import XCTest
@testable import SereinAIStatus

private struct GlassFixture: View {
    @Namespace private var namespace
    let expanded: Bool
    let scheme: ColorScheme

    var body: some View {
        AdaptiveGlassContainer(spacing: 8) {
            if expanded {
                VStack(spacing: 8) { cards }
            } else {
                HStack(spacing: 8) { cards }
            }
        }
        .frame(width: 316)
        .environment(\.colorScheme, scheme)
    }

    private var cards: some View {
        ForEach(["one", "two"], id: \.self) { id in
            AgentGlassCapsule(
                item: AgentStatusItem(id: id, kind: .codex, name: "Codex", state: .idle),
                showSession: true, expanded: expanded, morphNS: namespace
            ) {}
        }
    }
}

final class ConsoleGlassTests: XCTestCase {
    @MainActor
    func testAgentStackSizesAfterMorph() async throws {
        for scheme in [ColorScheme.light, .dark] {
            let host = NSHostingView(rootView: GlassFixture(expanded: true, scheme: scheme))
            XCTAssertEqual(host.fittingSize, CGSize(width: 316, height: 120))
            for expanded in [false, true] {
                withAnimation(.linear(duration: 0.1)) {
                    host.rootView = GlassFixture(expanded: expanded, scheme: scheme)
                }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(200))
                XCTAssertEqual(host.fittingSize, CGSize(width: 316, height: expanded ? 120 : 44))
            }
        }
    }
}
