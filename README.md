[English](README.md) | [简体中文](README.zh-CN.md)

<img src="docs/images/app-icon.png" width="92" alt="SereinAIStatus">

# SereinAIStatus

A native Swift/SwiftUI macOS 14+ menu bar app that visualizes local AI coding agents in real time:
a DuoBar-style **menu bar ring** plus a floating **Liquid Glass capsule console**.
It supports Claude Code, Codex, Antigravity, OpenCode, VS Code, DeepSeek Harness, Rex and Magpie.

SereinAIStatus is **pure Hook-driven**: agents report their own lifecycle events
(`running`, `tool_calling`, `delegating`, `waitingApproval`, `idle`, `error`) to a
loopback HTTP listener, and the app renders only agents that are currently active.
Idle and offline agents are omitted; when nothing is running the console shows a
sparkles empty state and the ring shows the same symbol. There is no Notch HUD and
no third-party dependencies — only Foundation, AppKit, SwiftUI, Network and UserNotifications.

## Preview

![SereinAIStatus Menu Bar Ring States](docs/images/menubar-states.png)

![SereinAIStatus Floating Liquid Glass Console](docs/images/console-preview.png)

## Don't know how to set it up? Let your AI do it!

Copy this prompt into an agent that can run commands on your Mac, such as Antigravity, Codex, Claude Code or DeepSeek.

```text
Install and launch SereinAIStatus on my Mac and configure my installed AI tools.

1. Run git clone --recursive https://github.com/RainYangty/SereinAIStatus.git
   or run git submodule update --init --recursive in an existing checkout.
   From the repo root, run ./Scripts/build_app.sh --open to build and launch
   SereinAIStatus.app. On Apple silicon you can also download
   SereinAIStatus-macos-arm64.zip and SHA256SUMS.txt from GitHub Releases,
   verify the checksum, unzip and launch. Still fetch the matching plugin submodule.
2. Read Plugins/serein-ai-status/README.md. Create ~/.config/serein-ai-status/
   and install Plugins/serein-ai-status/scripts/report_status.py as
   ~/.config/serein-ai-status/report_status.py with mode 755.
3. Back up files before editing. Merge the Antigravity plugin and hooks.json
   into ~/.gemini/config/plugins/serein-ai-status/. Use the plugin examples
   to merge Codex hooks into ~/.codex/hooks.json and Claude Code hooks into
   ~/.claude/settings.json. Preserve existing hooks and settings, avoid duplicates
   and ask me about conflicts.
4. Remind me to run codex interactively once to review and trust the new hooks.
5. Check http://127.0.0.1:47321/health for ok=true and service=SereinAIStatus.
   Report the result, files changed and any steps I still need to take.
```

## Clone

The agent reporter lives in the `Plugins/serein-ai-status` submodule:

```bash
git clone --recursive https://github.com/RainYangty/SereinAIStatus.git
# or, in an existing checkout:
git submodule update --init --recursive
```

## Build & run

GitHub Actions builds `SereinAIStatus-macos-arm64.zip` on every push to `main` and every `v*` tag. On Apple silicon, download a version from [Releases](https://github.com/RainYangty/SereinAIStatus/releases) or get the [latest main prerelease](https://github.com/RainYangty/SereinAIStatus/releases/tag/latest).

Requirements: macOS 14+, Xcode command line tools (Swift 5.10+).

```bash
./Scripts/build_app.sh --open   # release build + ad-hoc signed build/SereinAIStatus.app
swift test                      # unit tests
```

`build_app.sh` runs `swift build -c release`, assembles `build/SereinAIStatus.app`
(`LSUIElement = true`, bundle id `com.serein.ai-status`), ad-hoc signs it and
optionally opens it. The app lives only in the menu bar; quit it from the
right-click status item menu.

For development:

```bash
swift build
swift run SereinAIStatus        # no .app bundle, notifications disabled
swift test
```

## How it works

```
Sources/SereinAIStatus/
├── App/
│   ├── AppState.swift          @MainActor ObservableObject: refresh loop, hook wiring, merge, notifications
│   └── SereinAIStatusApp.swift @main NSApplication (.accessory) + AppDelegate
├── Models/
│   ├── AgentModels.swift       AgentKind, AgentRunState, AgentStatusItem, HookEventPayload, DashboardSnapshot, quotas
│   ├── ActiveSlotAllocator.swift, CompletionFlashTracker.swift, LivelyStatusCopy.swift
├── Protocols/
│   └── CollectorProtocols.swift  collector / server / merger protocols + snapshot DTOs
├── Collectors/
│   ├── HookServer.swift        loopback HTTP server (default 127.0.0.1:47321) for agent hooks
│   ├── StatusMerger.swift      merges hook events and gateway metadata into a DashboardSnapshot
│   ├── HookInstaller.swift     copy-ready Claude Code / Codex hook snippets + curl test
│   ├── MagpieCollector.swift   metadata-only Magpie status (online, today's tokens, quota warning)
│   └── ProcessProbe.swift      legacy process detection, unused in live mode (tests only)
└── UI/
    ├── MenuBarController.swift   NSStatusItem live ring, popover console, right-click menu
    ├── DashboardView.swift       agent console + settings/hooks views
    └── VisualEffects.swift       glass effects, brand icons, formatters
Tests/SereinAIStatusTests/       unit tests for hooks, merger, installer, UI helpers
Scripts/build_app.sh             release build + ad-hoc signed .app bundle
Plugins/serein-ai-status/        hook reporter submodule (Antigravity / Codex / Claude Code / dsh)
```

1. `HookServer` retains active hooks for 600 s, errors for 60 s and idle/completed events for 15 s. `Stop` replaces the active record immediately.
2. `StatusMerger` hides children and shows their parent as delegating until all children finish. Approval takes priority. A parent session ID keeps the same slot across hook expiry or concurrent sessions.
3. Refresh runs every second and immediately after a hook. Live mode reads only hook events plus metadata-only Magpie status.
4. `AppState` publishes the `DashboardSnapshot`; the ring and console update reactively, and transitions into `waitingApproval` / `error` post a UserNotification when running from a `.app` bundle.

`AppState` takes its collaborators through its initializer so tests can inject mocks.
`notificationsEnabled` and ring sector colors persist in `UserDefaults.standard`.

## Install the hook reporter

The reporter is the `Plugins/serein-ai-status` submodule — see
[`Plugins/serein-ai-status/README.md`](Plugins/serein-ai-status/README.md) for
per-agent instructions. In short:

```sh
mkdir -p ~/.config/serein-ai-status
install -m 755 Plugins/serein-ai-status/scripts/report_status.py ~/.config/serein-ai-status/report_status.py
```

- **Antigravity**: copy the submodule to `~/.gemini/config/plugins/serein-ai-status`; its `hooks.json` runs the bundled script automatically.
- **Codex**: merge the Codex snippet into `~/.codex/hooks.json`, then approve the hooks once (see below).
- **Claude Code**: merge the Claude Code snippet into `~/.claude/settings.json`.
- **DeepSeek (`dsh`)**: register the same command with `--agent deepseekHarness` in your `dsh` hook config.

### Codex hook trust

Codex CLI `0.177+` ships `hooks` as `stable` and has removed `plugin_hooks`, so
SereinAIStatus hooks are registered in `~/.codex/hooks.json` (not packaged as a
Codex plugin). Newly added hooks require a **one-time trust approval**: run
interactive `codex` once and accept the hook trust prompt, after which Codex
writes `trusted_hash` into `~/.codex/config.toml` under `[hooks.state]`. From
then on both interactive `codex` and non-interactive `codex exec` run the hooks
automatically with no extra flags. For automated `codex exec` runs before
interactive trust, pass `--dangerously-bypass-hook-trust` explicitly.

### Antigravity waiting-approval watcher

Antigravity's native hooks include no separate `PermissionRequest` event, so
`Plugins/serein-ai-status/scripts/report_status.py` spawns a lightweight,
detached, read-only watcher during `PreToolUse`. It polls the active
conversation's SQLite database (`steps.status == 9`) every `0.25 s` and is
cancelled immediately on `PostToolUse` / `Stop`, reporting `waitingApproval`
over HTTP. The macOS `SereinAIStatus` app therefore remains a 100% pure Hook
receiver.

The app's Settings view can copy the exact Claude Code and Codex snippets, plus
test `curl` commands. For any other agent, invoke the script with
`--agent NAME --event EVENT [--session-id ID]`.

### Hook server API

The server listens on `127.0.0.1:47321` only.

```bash
curl -s http://127.0.0.1:47321/health
# {"ok":true,"service":"SereinAIStatus"}

curl -s -X POST http://127.0.0.1:47321/event \
  -H 'Content-Type: application/json' \
  -d '{"agent":"claudeCode","state":"waitingApproval","toolName":"Bash","detail":"Test event"}'
```

Payload: `agent` (aliases: `claude`/`cc`, `codex`, `antigravity`/`agy`, `opencode`/`oc`,
`vscode`/`code`, `deepseek`/`dsh`, `rex`, `magpie`), `state` (`waitingApproval`,
`toolCalling`, `running`, `error`, `idle`; hook variants such as `permission_prompt`,
`preToolUse`, `start`, `stop` are mapped automatically), optional `projectPath`,
`toolName`, `detail`, `sessionId`, `timestamp`, and delegation tags `parentAgent` /
`parentSessionId`. Unknown routes return 404; malformed payloads return 400.

### Parent-tag delegation

Set `SEREIN_PARENT_AGENT` (and optionally `SEREIN_PARENT_SESSION`) on a child
process for its entire lifetime, including `Stop`:

```sh
SEREIN_PARENT_AGENT=antigravity SEREIN_PARENT_SESSION="$conversation_id" codex exec "Review the changes"
```

The child is reported as a subagent of the parent instead of taking its own slot.

## Magpie status

Magpie is optional and passive — no configuration is needed inside SereinAIStatus.
In live mode only lightweight metadata is read: gateway reachability
(`127.0.0.1:3425`), today's token total from `GET /v1/magpie/usage?period=today`,
and quota data from `~/.config/magpie/quotas.json` for the low-quota warning banner.
If the gateway is unavailable the total defaults to zero.

## Built with Multi-Agent Collaboration

This project was designed and built through a multi-agent workflow:

- **Gemini Neon** — architecture design, task decomposition, debugging, and final review
- **ChatGPT 6.3 (`gpt-6.3-astra`)** — Swift / SwiftUI & Python implementation and test engineering
- **DeepSeek V4.1 Flash** — repository cleanup, bilingual documentation, and README authoring

## License & Third-Party Trademarks

- **Source Code**: Licensed under the **GNU Affero General Public License v3.0 or later (`AGPL-3.0-or-later`)** — see [LICENSE](LICENSE).
- **Third-Party Brand Icons & Trademarks**: **Explicitly excluded from AGPL-3.0-or-later.** All third-party brand logos, icons, and trademarks rendered or referenced by this project (including Google / Gemini / Antigravity, OpenAI / Codex, Anthropic / Claude, DeepSeek, OpenCode, VS Code, Magpie, Rex, and Apple SF Symbols) already have their own copyright and trademark ownership, remain the sole property of their respective owners, and are used strictly for identification and compatibility purposes. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). This project is not affiliated with or endorsed by any of those entities.
