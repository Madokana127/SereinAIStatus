//
//  DashboardView.swift
//  SereinAIStatus
//
//  Floating Liquid Glass capsule stack (DuoBar style): each agent, settings
//  section and bottom action is its own frosted capsule,
//  with fully transparent gaps between them.
//

import AppKit
import Combine
import SwiftUI

// MARK: - Console mode

enum ConsoleMode: Equatable {
    case agents
    case settings
}

// MARK: - Height reporting

private struct ConsoleHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// Report the presentation height on each spring tick so AppKit follows SwiftUI.
private struct ConsoleHeightReporter: View, Animatable {
    var height: CGFloat
    var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    var body: some View {
        Color.clear.preference(key: ConsoleHeightKey.self, value: height)
    }
}

// MARK: - DashboardView

@MainActor
final class ConsolePresentationModel: ObservableObject {
    @Published var isPresented = false
    @Published var presentationID = 0
}

private struct ConsoleReveal: ViewModifier {
    let isPresented: Bool
    let index: Int
    let maxIndex: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let hidden = !isPresented && !reduceMotion
        let retractStep = min(0.02, 0.06 / Double(max(1, maxIndex)))
        let animation = isPresented
            ? Animation.spring(response: 0.34, dampingFraction: 0.82).delay(Double(index) * 0.035)
            : Animation.easeIn(duration: 0.18).delay(Double(maxIndex - index) * retractStep)
        content
            .scaleEffect(x: hidden ? 0.96 : 1, y: hidden ? 0.88 : 1, anchor: .top)
            .offset(y: hidden ? -18 - CGFloat(index) * 8 : 0)
            .opacity(isPresented ? 1 : 0)
            .animation(reduceMotion ? nil : animation, value: isPresented)
    }
}

@MainActor
public struct DashboardView: View {
    private static let contentWidth: CGFloat = 316
    private static let outerPadding: CGFloat = 8
    static let panelWidth = contentWidth + 2 * outerPadding

    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var appState: AppState
    public let onHeightChange: (@MainActor (CGFloat) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var morphNS
    @State private var agentsExpanded = true
    @ObservedObject private var presentation: ConsolePresentationModel

    @State private var mode: ConsoleMode = .agents
    @State private var copiedKey: String?

    public init(
        appState: AppState,
        onHeightChange: (@MainActor (CGFloat) -> Void)? = nil
    ) {
        let presentation = ConsolePresentationModel()
        presentation.isPresented = true
        self.init(appState: appState, presentation: presentation, onHeightChange: onHeightChange)
    }

    init(
        appState: AppState,
        presentation: ConsolePresentationModel,
        onHeightChange: (@MainActor (CGFloat) -> Void)? = nil
    ) {
        self.appState = appState
        self.presentation = presentation
        self.onHeightChange = onHeightChange
    }

    private var firstRow: Int { appState.snapshot.lowQuotaWarning ? 1 : 0 }

    private var bottomRow: Int {
        if mode == .settings { return firstRow + 3 }
        return firstRow + (agentsExpanded ? max(1, appState.displayedRingAgents.count) : 1)
    }

    private func reveal(_ index: Int) -> ConsoleReveal {
        ConsoleReveal(isPresented: presentation.isPresented, index: index, maxIndex: bottomRow)
    }

    private var runningTestCurl: String {
        let payload = #"{"agent":"claudeCode","state":"running","toolName":"Bash","detail":"Running from SereinAIStatus"}"#
        return "curl -s -X POST http://127.0.0.1:\(appState.hookPort)/event -H 'Content-Type: application/json' -d '\(payload)'"
    }

    public var body: some View {
        AdaptiveGlassContainer(spacing: 8) {
            VStack(spacing: 8) {
                if appState.snapshot.lowQuotaWarning {
                    lowQuotaCapsule
                        .modifier(reveal(0))
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                switch mode {
                case .agents:
                    agentsStack
                case .settings:
                    settingsStack
                }

                bottomBar
                    .modifier(reveal(bottomRow))
            }
        }
        .frame(width: Self.contentWidth)
        .fixedSize(horizontal: false, vertical: true)
        .padding(Self.outerPadding)
        .background(
            GeometryReader { proxy in
                ConsoleHeightReporter(height: proxy.size.height)
            }
        )
        .onPreferenceChange(ConsoleHeightKey.self) { height in
            guard height > 0 else { return }
            MainActor.assumeIsolated {
                onHeightChange?(height)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: presentation.presentationID) {
            mode = .agents
            agentsExpanded = true
        }
    }

    private func setExpanded(_ expanded: Bool) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.82)) {
            agentsExpanded = expanded
        }
    }

    // MARK: Low-quota capsule

    private var lowQuotaCapsule: some View {
        LiquidGlassCapsule(
            height: 50,
            tint: Color(hex: "#FFCC00"),
            contentPadding: EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 14)
        ) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.orange.opacity(0.22))
                        .frame(width: 32, height: 32)
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.primary)
                }

                Text("额度预警 · 剩余仅 \(PercentFormatter.remaining(appState.snapshot.lowestRemainingPercent))")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Agents stack

    @ViewBuilder
    private var agentsStack: some View {
        let agents = appState.displayedRingAgents

        if agents.isEmpty {
            LiquidGlassCapsule(
                height: 56,
                contentPadding: EdgeInsets(top: 0, leading: 9, bottom: 0, trailing: 10)
            ) {
                HStack(spacing: 9) {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(colorScheme == .light ? 0.88 : 0.14))
                            .overlay { Circle().strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5) }
                        Image(systemName: "sparkles")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(Color.primary.opacity(0.72))
                    }
                    .frame(width: 38, height: 38)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("全员摸鱼中")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.primary)
                        let snapshot = appState.snapshot
                        let connection = snapshot.magpieOnline ? "Magpie 已连接" : "Magpie 离线"
                        ConsoleSubtitle(
                            color: snapshot.magpieOnline ? .green : .gray,
                            text: "LOLLYGAGGING · \(connection) · 今日 \(TokenFormatter.format(snapshot.totalTokensToday)) tok"
                        )
                    }
                    Spacer(minLength: 0)
                }
            }
            .modifier(reveal(firstRow))
        } else if agentsExpanded {
            VStack(spacing: 8) {
                agentCards(agents, expanded: true)
            }
            .transition(.identity)
        } else {
            HStack(spacing: 8) {
                agentCards(agents, expanded: false)
            }
            .transition(.identity)
        }
    }

    private func agentCards(_ agents: [AgentStatusItem], expanded: Bool) -> some View {
        let counts = Dictionary(grouping: agents, by: \.kind).mapValues(\.count)
        return ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
            AgentGlassCapsule(item: agent, showSession: counts[agent.kind, default: 0] > 1,
                              expanded: expanded, morphNS: morphNS) {
                if expanded {
                    appState.activateAgent(agent)
                } else {
                    setExpanded(true)
                }
            }
            .transaction { transaction in
                if !reduceMotion {
                    // Fold the lowest row first so it clears the rising action bar.
                    let order = expanded ? index : agents.count - 1 - index
                    transaction.animation = transaction.animation?.delay(Double(order) * 0.035)
                }
            }
            .modifier(reveal(firstRow + (expanded ? index : 0)))
        }
    }

    private var hooksQuickCopyCapsule: some View {
        LiquidGlassCapsule(
            cornerRadius: 28,
            contentPadding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 12)
        ) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("快速接入 Hooks")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.primary)
                    Spacer(minLength: 0)
                    Text("127.0.0.1:\(String(appState.hookPort))")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.secondary)
                }

                hookRow(
                    key: "claude",
                    kind: .claudeCode,
                    title: "Claude Code",
                    snippet: HookInstaller.claudeSnippet(port: appState.hookPort)
                )
                hookRow(
                    key: "codex",
                    kind: .codex,
                    title: "Codex",
                    snippet: HookInstaller.codexSnippet(port: appState.hookPort)
                )
                hookRow(
                    key: "curl",
                    kind: nil,
                    title: "Test curl · 等待确认",
                    snippet: HookInstaller.testCurlCommand(port: appState.hookPort)
                )
                hookRow(
                    key: "curlRunning",
                    kind: nil,
                    title: "Test curl · 运行中",
                    snippet: runningTestCurl
                )
            }
        }
    }

    private func hookRow(key: String, kind: AgentKind?, title: String, snippet: String) -> some View {
        let copied = copiedKey == key

        return HStack(spacing: 8) {
            if let kind {
                AgentBrandIcon(kind: kind, size: 17)
            } else {
                Image(systemName: "terminal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.secondary)
                    .frame(width: 17, height: 17)
            }

            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Color.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                copyToPasteboard(snippet, key: key)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 9, weight: .bold))
                    Text(copied ? "已复制" : "复制")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(
                        copied ? Color(hex: "#34D399").opacity(0.18) : Color.primary.opacity(colorScheme == .light ? 0.10 : 0.14)
                    )
                )
                .overlay(
                    Capsule().strokeBorder(
                        copied ? Color(hex: "#34D399").opacity(0.4) : Color.primary.opacity(colorScheme == .light ? 0.10 : 0.14),
                        lineWidth: 0.8
                    )
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("复制到剪贴板")
        }
        .padding(.vertical, 3)
    }

    private func copyToPasteboard(_ text: String, key: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        withAnimation(.easeOut(duration: 0.15)) {
            copiedKey = key
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if copiedKey == key {
                withAnimation(.easeOut(duration: 0.15)) {
                    copiedKey = nil
                }
            }
        }
    }

    // MARK: Settings stack

    @ViewBuilder
    private var settingsStack: some View {
        VStack(spacing: 8) {
            LiquidGlassCapsule(
                cornerRadius: 28,
                contentPadding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
            ) {
                Toggle(isOn: $appState.notificationsEnabled) {
                    Label("桌面通知提醒", systemImage: "bell.badge.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.primary)
                }
                .toggleStyle(.switch)
            }
            .modifier(reveal(firstRow))

            LiquidGlassCapsule(
                cornerRadius: 28,
                contentPadding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
            ) {
                VStack(spacing: 8) {
                    statusRow(
                        icon: "bird",
                        title: "Magpie 网关",
                        value: "127.0.0.1:3425",
                        online: appState.snapshot.magpieOnline,
                        onlineText: "在线",
                        offlineText: "离线"
                    )
                    statusRow(
                        icon: "antenna.radiowaves.left.and.right",
                        title: "Hook 纯插件监听模式",
                        value: "127.0.0.1:\(String(appState.hookPort))",
                        online: appState.hookServerRunning,
                        onlineText: "监听中",
                        offlineText: "未监听"
                    )

                    Button {
                        appState.refreshNow()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                            Text("手动刷新")
                                .font(.system(size: 12, weight: .semibold))
                            Spacer(minLength: 0)
                            Text("立即采集")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.secondary)
                        }
                        .foregroundStyle(Color.primary)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(Capsule().fill(Color.primary.opacity(colorScheme == .light ? 0.10 : 0.14)))
                        .overlay(Capsule().strokeBorder(Color.primary.opacity(colorScheme == .light ? 0.10 : 0.14), lineWidth: 0.8))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .modifier(reveal(firstRow + 1))

            hooksQuickCopyCapsule
                .modifier(reveal(firstRow + 2))
        }
    }

    private func statusRow(
        icon: String,
        title: String,
        value: String,
        online: Bool,
        onlineText: String,
        offlineText: String
    ) -> some View {
        let color = online ? Color(hex: "#34D399") : Color(hex: "#8E99AB")

        return HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.primary)
                Text(value)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.secondary)
            }

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
                Text(online ? onlineText : offlineText)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.secondary)
            }
        }
    }

    // MARK: Bottom floating action bar

    private var bottomBar: some View {
        HStack(spacing: 8) {
            Group {
                if mode == .agents {
                    if appState.displayedRingAgents.isEmpty {
                        ConsoleAction(title: "立即刷新", icon: "arrow.clockwise") {
                            appState.refreshNow()
                        }
                    } else {
                        ConsoleAction(
                            title: agentsExpanded ? "收起" : "展开",
                            icon: agentsExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
                        ) {
                            setExpanded(!agentsExpanded)
                        }
                    }
                } else {
                    ConsoleAction(title: "返回状态", icon: "chevron.left") {
                        toggleMode(.agents)
                    }
                }
            }
            .frame(maxWidth: .infinity)

            ConsoleAction(
                icon: "gearshape",
                active: mode == .settings
            ) {
                toggleMode(.settings)
            }

            ConsoleAction(
                icon: "power",
                destructive: true
            ) {
                NSApp.terminate(nil)
            }
        }
    }

    private func toggleMode(_ target: ConsoleMode) {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            mode = (mode == target) ? .agents : target
        }
    }

}

private struct ConsoleAction: View {
    var title: String? = nil
    let icon: String
    var active = false
    var destructive = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let quitting = destructive && hovering
        let foreground = quitting ? Color(hex: "#FF3B30") : (active ? Color.accentColor : .primary)
        Button(action: action) {
            LiquidGlassCapsule(
                height: 38,
                highlighted: active || hovering,
                interactive: true,
                tint: active || quitting ? foreground : nil,
                contentPadding: EdgeInsets()
            ) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                    if let title { Text(title) }
                }
                .font(.system(size: title == nil ? 15 : 13, weight: .medium))
                .foregroundStyle(foreground)
            }
            .frame(maxWidth: title == nil ? nil : .infinity)
            .frame(width: title == nil ? 38 : nil)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title ?? (destructive ? "退出" : "设置"))
        .accessibilityAddTraits(active ? .isSelected : [])
        .scaleEffect(hovering ? 1.025 : 1)
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0 }
    }
}

private struct ConsoleSubtitle: View {
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 11.5).monospacedDigit())
                .minimumScaleFactor(0.75)
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
        }
    }
}

// MARK: - AgentGlassCapsule

@MainActor
struct AgentGlassCapsule: View {
    @Environment(\.colorScheme) private var colorScheme
    let item: AgentStatusItem
    let showSession: Bool
    let expanded: Bool
    let morphNS: Namespace.ID
    let onActivate: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: onActivate) {
            LiquidGlassCapsule(
                height: expanded ? 56 : 44,
                highlighted: hovering,
                interactive: true,
                contentPadding: EdgeInsets()
            ) {
                HStack(spacing: 9) {
                    Circle()
                        .fill(Color.white.opacity(colorScheme == .light ? 0.88 : 0.16))
                        .overlay { AgentBrandIcon(kind: item.kind, size: expanded ? 22 : 19) }
                        .overlay { AgentStatusRing(state: item.state) }
                        .matchedGeometryEffect(id: "icon-\(item.id)", in: morphNS)
                        .frame(width: expanded ? 38 : 32, height: expanded ? 38 : 32)

                    if expanded {
                        details
                            .transition(.opacity.combined(with: .offset(x: 12)))
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, expanded ? 9 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(expanded ? "\(item.name) · \(item.state.consoleLabel)" : "展开 Agent 列表")
        .accessibilityLabel("\(item.name) · \(item.state.consoleLabel)")
    }

    private var details: some View {
        let copy = LivelyStatusCopy(item)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(item.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.primary)
                if showSession {
                    Text(String(item.id.suffix(8)))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(Color.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(colorScheme == .light ? 0.10 : 0.14), in: Capsule())
                        .fixedSize()
                }
            }
            HStack(spacing: 4) {
                Text(copy.phrase)
                    .font(.system(size: 11.5))
                    .tracking(0.2)
                    .foregroundStyle(item.state.consoleColor)
                    .fixedSize()
                if let metadata = copy.metadata {
                    Text("· \(metadata)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.secondary)
                }
            }
        }
        .lineLimit(1)
    }
}

private extension AgentRunState {
    var consoleColor: Color {
        switch self {
        case .waitingApproval, .error: return .red
        case .running, .toolCalling: return Color(hex: "#007AFF")
        case .completed: return .green
        case .delegating: return .purple
        case .idle, .offline: return .gray
        }
    }
}

private struct AgentStatusRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: AgentRunState

    private static let spectrum = AngularGradient(
        colors: [
            Color(hex: "#38BDF8"), Color(hex: "#60A5FA"), Color(hex: "#818CF8"),
            Color(hex: "#C084FC"), Color(hex: "#2DD4BF"), Color(hex: "#38BDF8")
        ],
        center: .center
    )

    var body: some View {
        switch state {
        case .running, .toolCalling:
            spinningGradientRing(color: Color(hex: "#007AFF"), period: 1.5)
        case .waitingApproval:
            spinningGradientRing(color: Color(hex: "#FF3B30"), period: 1.0)
        case .completed:
            spinningGradientRing(color: Color(hex: "#22C55E"), period: 1.2)
        case .error:
            Circle().strokeBorder(Color(hex: "#FF3B30"), lineWidth: 2.2)
        case .delegating:
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
                let seconds = context.date.timeIntervalSinceReferenceDate
                ZStack {
                    Circle()
                        .strokeBorder(Color.purple.opacity(0.14), lineWidth: 2.2)
                    Circle()
                        .strokeBorder(Self.spectrum, lineWidth: 2.2)
                        .rotationEffect(.degrees(reduceMotion ? -45 : (seconds / 4.0) * 360))
                }
            }
        case .idle, .offline:
            Circle().strokeBorder(Color.gray.opacity(0.45), lineWidth: 2.2)
        }
    }

    @ViewBuilder
    private func spinningGradientRing(color: Color, period: Double) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { context in
            let seconds = context.date.timeIntervalSinceReferenceDate
            let gradient = AngularGradient(
                gradient: Gradient(stops: [
                    .init(color: color.opacity(0.02), location: 0.0),
                    .init(color: color.opacity(0.18), location: 0.35),
                    .init(color: color.opacity(0.65), location: 0.72),
                    .init(color: color, location: 0.96),
                    .init(color: color.opacity(0.02), location: 1.0)
                ]),
                center: .center
            )

            ZStack {
                Circle()
                    .strokeBorder(color.opacity(0.14), lineWidth: 2.2)
                Circle()
                    .strokeBorder(gradient, lineWidth: 2.2)
                    .rotationEffect(.degrees(reduceMotion ? -45 : (seconds / period) * 360))
            }
        }
    }
}
