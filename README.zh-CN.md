[English](README.md) | [简体中文](README.zh-CN.md)

<img src="docs/images/app-icon.png" width="92" alt="SereinAIStatus">

# SereinAIStatus

一款原生 Swift/SwiftUI 编写的 macOS 14+ 菜单栏应用，实时呈现本地 AI 编程代理的运行状态：
一个 DuoBar 风格的**菜单栏环形指示器**，外加一个悬浮的**液态玻璃胶囊控制台**。
支持 Claude Code、Codex、Antigravity、OpenCode、VS Code、DeepSeek Harness、Rex 与 Magpie。

SereinAIStatus 采用**纯 Hook 驱动**架构：各个代理主动将它们自己的生命周期事件
（`running`、`tool_calling`、`delegating`、`waitingApproval`、`idle`、`error`）上报到
本机回环的 HTTP 监听端口，应用只渲染当前活跃的代理。
空闲和离线的代理会被自动省略；当没有任何代理在运行时，控制台显示 sparkles 空状态，
环形指示器也显示同一符号。项目不包含 Notch HUD，也没有任何第三方依赖 —— 仅使用
Foundation、AppKit、SwiftUI、Network 和 UserNotifications。

## 效果预览

![SereinAIStatus 菜单栏圆环状态](docs/images/menubar-states.png)

![SereinAIStatus 悬浮液态玻璃控制台](docs/images/console-preview.png)

## 不知道怎么安装配置？直接交给 AI！

把下面的提示词复制给能在这台 Mac 上运行命令的 Antigravity、Codex、Claude Code 或 DeepSeek 等助手。

```text
请在我的 Mac 上安装并启动 SereinAIStatus，配置我已安装的 AI 工具。

1. 运行 git clone --recursive https://github.com/RainYangty/SereinAIStatus.git
   进入仓库，运行 ./Scripts/build_app.sh --open 构建并启动 SereinAIStatus.app。
   如果已有仓库，先运行 git submodule update --init --recursive。
   Apple 芯片也可从该仓库的 Releases 下载 SereinAIStatus-macos-arm64.zip
   和 SHA256SUMS.txt，校验后解压并启动。仍需获取对应版本的插件子模块。
2. 阅读 Plugins/serein-ai-status/README.md，创建 ~/.config/serein-ai-status/，
   将 Plugins/serein-ai-status/scripts/report_status.py 安装到
   ~/.config/serein-ai-status/report_status.py，权限设为 755。
3. 修改前先备份。将 Antigravity 插件及 hooks.json 合并到
   ~/.gemini/config/plugins/serein-ai-status/，按插件示例把 Codex 和 Claude Code
   的 Hook 分别合并到 ~/.codex/hooks.json 和 ~/.claude/settings.json。
   保留现有设置和 Hook，避免重复注册，遇到冲突先询问我。
4. 提醒我交互式运行一次 codex，检查并批准新 Hook 的信任请求。
5. 访问 http://127.0.0.1:47321/health，确认 ok 为 true 且 service 为
   SereinAIStatus。报告验证结果、改动文件和仍需我操作的步骤。
```

## 克隆仓库

代理上报器位于 `Plugins/serein-ai-status` 子模块中：

```bash
git clone --recursive https://github.com/RainYangty/SereinAIStatus.git
# 或者，在已有的检出目录中：
git submodule update --init --recursive
```

## 构建与运行

每次推送到 `main` 或推送 `v*` 版本标签时，GitHub Actions 都会自动构建 `SereinAIStatus-macos-arm64.zip`。Apple 芯片用户可从 [Releases](https://github.com/RainYangty/SereinAIStatus/releases) 下载正式版或 [main 最新预发布版](https://github.com/RainYangty/SereinAIStatus/releases/tag/latest)。

环境要求：macOS 14+，Xcode 命令行工具（Swift 5.10+）。

```bash
./Scripts/build_app.sh --open   # release build + ad-hoc signed build/SereinAIStatus.app
swift test                      # unit tests
```

`build_app.sh` 会执行 `swift build -c release`，组装 `build/SereinAIStatus.app`
（`LSUIElement = true`，bundle id 为 `com.serein.ai-status`），对其进行 ad-hoc 签名，
并可选地自动打开它。应用只存在于菜单栏中，可通过右键状态栏图标的菜单退出。

开发调试时：

```bash
swift build
swift run SereinAIStatus        # 不生成 .app 包，通知功能关闭
swift test
```

## 工作原理

```
Sources/SereinAIStatus/
├── App/
│   ├── AppState.swift          @MainActor ObservableObject：刷新循环、Hook 接线、合并、通知
│   └── SereinAIStatusApp.swift @main NSApplication (.accessory) + AppDelegate
├── Models/
│   ├── AgentModels.swift       AgentKind、AgentRunState、AgentStatusItem、HookEventPayload、DashboardSnapshot、配额
│   ├── ActiveSlotAllocator.swift、CompletionFlashTracker.swift、LivelyStatusCopy.swift
├── Protocols/
│   └── CollectorProtocols.swift  采集器 / 服务端 / 合并器协议 + 快照 DTO
├── Collectors/
│   ├── HookServer.swift        供代理 Hook 使用的回环 HTTP 服务端（默认 127.0.0.1:47321）
│   ├── StatusMerger.swift      将 Hook 事件与网关元数据合并为 DashboardSnapshot
│   ├── HookInstaller.swift     可复制的 Claude Code / Codex Hook 片段 + curl 测试命令
│   ├── MagpieCollector.swift   仅读取元数据的 Magpie 状态（在线情况、今日 token 数、配额告警）
│   └── ProcessProbe.swift      旧版进程探测逻辑，实时模式下不使用（仅测试使用）
└── UI/
    ├── MenuBarController.swift   NSStatusItem 实时环形指示器、弹出式控制台、右键菜单
    ├── DashboardView.swift       代理控制台 + 设置 / Hook 视图
    └── VisualEffects.swift       玻璃特效、品牌图标、格式化工具
Tests/SereinAIStatusTests/       针对 Hook、合并器、安装器、UI 辅助功能的单元测试
Scripts/build_app.sh             release 构建 + ad-hoc 签名的 .app 包
Plugins/serein-ai-status/        Hook 上报器子模块（Antigravity / Codex / Claude Code / dsh）
```

1. `HookServer` 会保留活跃 Hook 记录 600 秒、错误记录 60 秒、idle/completed 事件 15 秒。`Stop` 会立刻替换掉对应的活跃记录。
2. `StatusMerger` 会隐藏子代理行，并把它们的父代理显示为 delegating，直到所有子代理结束；审批状态具有最高优先级。父会话 ID 能在 Hook 过期或存在并发会话时让同一个父代理保持在同一个槽位上。
3. 刷新每秒执行一次，并在收到 Hook 后立即触发一次。实时模式只读取 Hook 事件以及仅含元数据的 Magpie 状态。
4. `AppState` 发布 `DashboardSnapshot`，环形指示器与控制台随之响应式更新；当以 `.app` 包的形式运行时，进入 `waitingApproval` / `error` 状态的转换会发送一条 UserNotification。

`AppState` 通过初始化器接收其协作对象，以便测试注入 mock。
`notificationsEnabled` 与环形指示器的扇区配色会持久化保存在 `UserDefaults.standard` 中。

## 安装 Hook 上报器

上报器就是 `Plugins/serein-ai-status` 子模块，各代理的详细安装说明见
[`Plugins/serein-ai-status/README.md`](Plugins/serein-ai-status/README.zh-CN.md)。简要步骤如下：

```sh
mkdir -p ~/.config/serein-ai-status
install -m 755 Plugins/serein-ai-status/scripts/report_status.py ~/.config/serein-ai-status/report_status.py
```

- **Antigravity**：把子模块复制到 `~/.gemini/config/plugins/serein-ai-status`，其中的 `hooks.json` 会自动运行随附的脚本。
- **Codex**：把 Codex 片段合并进 `~/.codex/hooks.json`，然后完成一次 Hook 信任确认（见下文）。
- **Claude Code**：把 Claude Code 片段合并进 `~/.claude/settings.json`。
- **DeepSeek（`dsh`）**：在你的 `dsh` Hook 配置中注册同样的命令，并加上 `--agent deepseekHarness`。

### Codex Hook 信任机制

Codex CLI `0.177+` 将 `hooks` 作为 `stable` 功能提供，并移除了 `plugin_hooks`，因此
SereinAIStatus 的 Hook 是注册在 `~/.codex/hooks.json` 中的（不再打包为 Codex 插件）。
新添加的 Hook 需要**一次性信任批准**：先交互式运行一次 `codex` 并接受 Hook 信任提示，
之后 Codex 会把 `trusted_hash` 写入 `~/.codex/config.toml` 的 `[hooks.state]` 下。自那以后，
无论交互式 `codex` 还是非交互式 `codex exec` 都会自动运行这些 Hook，无需额外参数。
若要在交互式信任之前就以自动化方式运行 `codex exec`，请显式传入 `--dangerously-bypass-hook-trust`。

### Antigravity 等待审批监听器

Antigravity 的原生 Hook 没有单独的 `PermissionRequest` 事件，因此
`Plugins/serein-ai-status/scripts/report_status.py` 会在 `PreToolUse` 期间派生出
一个轻量、脱离父进程、只读的监听器。它每 `0.25 s` 轮询一次当前会话的 SQLite 数据库
（`steps.status == 9`），并在 `PostToolUse` / `Stop` 时立刻取消，从而通过 HTTP 上报
`waitingApproval`。因此 macOS 端的 `SereinAIStatus` 应用始终保持 100% 的纯 Hook 接收方定位。

应用的设置视图可以复制 Claude Code 与 Codex 的完整片段，以及用于测试的 `curl` 命令。
对于其他任意代理，只需按
`--agent NAME --event EVENT [--session-id ID]` 的方式调用该脚本即可。

### Hook 服务端 API

服务端只监听 `127.0.0.1:47321`。

```bash
curl -s http://127.0.0.1:47321/health
# {"ok":true,"service":"SereinAIStatus"}

curl -s -X POST http://127.0.0.1:47321/event \
  -H 'Content-Type: application/json' \
  -d '{"agent":"claudeCode","state":"waitingApproval","toolName":"Bash","detail":"Test event"}'
```

请求体字段：`agent`（可用别名：`claude`/`cc`、`codex`、`antigravity`/`agy`、`opencode`/`oc`、
`vscode`/`code`、`deepseek`/`dsh`、`rex`、`magpie`）、`state`（`waitingApproval`、
`toolCalling`、`running`、`error`、`idle`；诸如 `permission_prompt`、`preToolUse`、`start`、
`stop` 等 Hook 变体名称会被自动映射）、可选的 `projectPath`、`toolName`、`detail`、`sessionId`、
`timestamp`，以及委派标记 `parentAgent` / `parentSessionId`。未知路由返回 404，格式错误的请求体返回 400。

### 父级标记委派

为子进程的**整个生命周期**（包括 `Stop` 事件）设置 `SEREIN_PARENT_AGENT`（以及可选的
`SEREIN_PARENT_SESSION`）：

```sh
SEREIN_PARENT_AGENT=antigravity SEREIN_PARENT_SESSION="$conversation_id" codex exec "Review the changes"
```

这样子进程会被上报为父代理的子代理，而不会占用独立槽位。

## Magpie 状态

Magpie 是可选且被动的 —— 无需在 SereinAIStatus 内做任何配置。实时模式下只读取轻量元数据：
网关可达性（`127.0.0.1:3425`）、来自 `GET /v1/magpie/usage?period=today` 的今日 token 总数，
以及来自 `~/.config/magpie/quotas.json` 的配额数据（用于低配额告警横幅）。
若网关不可用，token 总数默认为零。

## 多智能体协作分工

本项目由多个 AI 模型协同设计与开发完成：

- **Gemini Neon**：负责整体架构设计、任务拆解、问题排查与最终验收
- **ChatGPT 6.3（`gpt-6.3-astra`）**：负责 Swift / SwiftUI 客户端、Python 插件核心实现与单元测试
- **DeepSeek V4.1 Flash**：负责工作区整理、双语文档编写与 README 维护

## 开源协议与第三方图标版权声明

- **项目源码**：采用 **GNU Affero General Public License v3.0 or later（`AGPL-3.0-or-later`）** 开源，详见 [LICENSE](LICENSE)。
- **第三方品牌图标与商标**：**明确不受 AGPL-3.0-or-later 协议涵盖与授权。** 本项目中展示或引用的各第三方品牌标识、矢量图标及商标（包括但不限于 Google / Gemini / Antigravity、OpenAI / Codex、Anthropic / Claude、DeepSeek、OpenCode、VS Code、Magpie、Rex 及 Apple SF Symbols）均已有各自明确的版权与商标归属，仍归其各自权利方独有，仅用于状态识别与兼容展示，不代表本项目与上述任何机构存在官方关联或背书。详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
