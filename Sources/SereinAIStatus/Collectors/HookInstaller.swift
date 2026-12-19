//
//  HookInstaller.swift
//  SereinAIStatus
//
//  Stage 2A: Generates copy-paste hook snippets for Claude Code and Codex.
//  This type never mutates user configuration files; it only produces snippets.
//

import Foundation

public enum HookInstaller {

    public static let defaultPort: UInt16 = 47321

    // MARK: - Public snippets

    /// Foreground curl command that exercises `POST /event` and prints the reply.
    public static func testCurlCommand(port: UInt16 = defaultPort) -> String {
        foregroundCurl(
            port: port,
            payload: #"{"agent":"claudeCode","state":"waitingApproval","toolName":"Bash","detail":"Test event from SereinAIStatus"}"#
        )
    }

    /// JSON fragment ready to merge into `~/.claude/settings.json` under `"hooks"`.
    public static func claudeSnippet(port: UInt16 = defaultPort) -> String {
        snippet(agent: "claudeCode", port: port, extraEvents: ["Notification", "SessionEnd"])
    }

    public static func codexSnippet(port: UInt16 = defaultPort) -> String {
        snippet(agent: "codex", port: port)
    }

    private static func snippet(agent: String, port: UInt16, extraEvents: [String] = []) -> String {
        let events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"] + extraEvents
        var hooks: [String: Any] = [:]
        for event in events {
            let command = "SEREIN_HOOK_PORT=\(port) python3 ~/.config/serein-ai-status/report_status.py --agent \(agent) --event \(event)"
            hooks[event] = [["hooks": [["type": "command", "command": command]]]]
        }
        return prettyJSON(["hooks": hooks])
    }

    private static func foregroundCurl(port: UInt16, payload: String) -> String {
        "curl -s -X POST http://127.0.0.1:\(port)/event -H 'Content-Type: application/json' -d '\(payload)'"
    }

    // MARK: - JSON serialization

    private static func prettyJSON(_ object: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys]
              ),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        // `JSONSerialization` escapes forward slashes (`\/`). Keep the snippet
        // readable (and greppable) by restoring plain `/` characters.
        return string.replacingOccurrences(of: "\\/", with: "/")
    }
}
