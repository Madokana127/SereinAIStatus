//
//  ProcessProbe.swift
//  SereinAIStatus
//
//  Stage 2A: Detects locally running AI agent processes via `ps`.
//

import Darwin
import Foundation
import SQLite3

public final class ProcessProbe: ProcessProbeProtocol, Sendable {

    // MARK: - Configuration

    public let psPath: String
    public let psTimeout: TimeInterval
    public let bridgeCPUThreshold: Double
    public let stateRecencyWindow: TimeInterval

    /// State roots or individual activity files, keyed by agent.
    private let statePaths: [AgentKind: [URL]]

    public init(
        psPath: String = "/bin/ps",
        psTimeout: TimeInterval = 2.0,
        bridgeCPUThreshold: Double = 8.0,
        stateRecencyWindow: TimeInterval = 12.0,
        statePaths: [AgentKind: [URL]]? = nil
    ) {
        self.psPath = psPath
        self.psTimeout = psTimeout
        self.bridgeCPUThreshold = bridgeCPUThreshold
        self.stateRecencyWindow = stateRecencyWindow
        self.statePaths = statePaths ?? Self.defaultStatePaths()
    }

    static func defaultStatePaths(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [AgentKind: [URL]] {
        [
            .claudeCode: [home.appendingPathComponent(".claude/projects", isDirectory: true)],
            .codex: [home.appendingPathComponent(".codex/sessions", isDirectory: true)],
            .antigravity: [
                home.appendingPathComponent(".gemini/antigravity/conversations", isDirectory: true),
                home.appendingPathComponent(".gemini/antigravity/brain", isDirectory: true)
            ]
        ]
    }

    // MARK: - Probing

    public func probe() async -> [ProcessAgentObservation] {
        let psPath = self.psPath
        let timeout = self.psTimeout
        let output = await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.executePS(psPath: psPath, timeout: timeout))
            }
        }
        return parsePSOutput(output)
    }

    // MARK: - Parsing

    public func parsePSOutput(_ output: String) -> [ProcessAgentObservation] {
        let now = Date()
        let selfPID = getpid()

        let hasPPID = output.prefix(100).split(whereSeparator: \.isWhitespace).dropFirst().first == "PPID"
        var parents: [Int32: Int32] = [:]
        var bridges = Set<Int32>()
        var busyBridges = Set<Int32>()
        var rexClients = Set<Int32>()
        var rexServers = Set<Int32>()
        var rows: [DetectedRow] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            guard let parsed = Self.parsePSLine(line, hasPPID: hasPPID) else { continue }
            guard parsed.pid != selfPID else { continue }
            parents[parsed.pid] = parsed.parent
            let names = Self.candidateExecutableNames(comm: parsed.comm, args: parsed.args)
            if names.contains(where: { name in
                ["coding-mcp-server", "codex-mcp-server", "coding-bridge", "codex-bridge"].contains {
                    name == $0 || name.hasPrefix($0 + ".")
                }
            }) {
                bridges.insert(parsed.pid)
                if parsed.cpu > bridgeCPUThreshold { busyBridges.insert(parsed.pid) }
                continue
            }
            if names.contains("rex"), parsed.args.contains(" run ") {
                rexClients.insert(parsed.pid)
                continue
            }
            guard let detected = Self.detectKind(comm: parsed.comm, args: parsed.args, names: names) else { continue }
            if detected.kind == .rex, parsed.args.lowercased().contains("rex server.app/") {
                rexServers.insert(parsed.pid)
            }
            let args = parsed.args.split(whereSeparator: \.isWhitespace)
            let headless = args.contains("--subagent") || args.contains { $0.hasPrefix("--subagent=") }
                || (detected.kind == .claudeCode && (args.contains("-p") || args.contains("--print")))
                || (detected.kind == .codex && args.contains("exec"))
            rows.append(
                DetectedRow(
                    pid: parsed.pid,
                    cpu: parsed.cpu,
                    rssKB: parsed.rssKB,
                    comm: parsed.comm,
                    args: parsed.args,
                    kind: detected.kind,
                    isClaudeMCPHelper: detected.isClaudeMCPHelper,
                    isSubagent: headless
                )
            )
        }

        // `claude-mcp` helpers are noise when a standalone Claude CLI is running,
        // but are treated as Claude if they are all we see.
        if rows.contains(where: { $0.kind == .claudeCode && !$0.isClaudeMCPHelper }) {
            rows.removeAll { $0.kind == .claudeCode && $0.isClaudeMCPHelper }
        }

        // Walk through shells/interpreters to the nearest identifiable parent.
        func ancestors(of pid: Int32) -> [Int32] {
            var chain: [Int32] = []
            var current = pid
            while let next = parents[current], next > 1, !chain.contains(next) {
                chain.append(next)
                current = next
            }
            return chain
        }

        let headlessPIDs = Set(rows.filter(\.isSubagent).map(\.pid))
        let childRoots = bridges.union(headlessPIDs)
        var groups: [ProcessGroup: [DetectedRow]] = [:]
        var roots: [Int32: AgentKind] = [:]
        var workers = busyBridges
        for row in rows {
            let child = row.isSubagent || ancestors(of: row.pid).contains(where: childRoots.contains)
            if child { workers.insert(row.pid) } else { roots[row.pid] = row.kind }
            groups[ProcessGroup(kind: row.kind, child: child), default: []].append(row)
        }
        // State paths are shared by interactive sessions and headless jobs.
        let childKinds = Set(groups.keys.filter(\.child).map(\.kind))
        var recent = Set<AgentKind>()
        var conversations: [Conversation] = []
        var candidates = Set<AgentKind>()
        for (group, members) in groups where !group.child {
            let daemonOnly = group.kind == .codex &&
                members.allSatisfy { $0.args.contains("app-server") || $0.args.contains("pid-update-loop") }
            if daemonOnly && childKinds.contains(.codex) { continue }
            if !daemonOnly && group.kind != .rex && group.kind != .magpie {
                candidates.insert(group.kind)
            }
            let paths = statePaths[group.kind] ?? []
            if group.kind == .antigravity {
                conversations = Self.antigravityConversations(paths: paths, now: now)
                if !conversations.isEmpty {
                    if conversations.contains(where: { !$0.child && $0.state.isActive }) { recent.insert(group.kind) }
                    continue
                }
            }
            if Self.hasRecentState(for: group.kind, paths: paths, window: stateRecencyWindow, now: now) {
                recent.insert(group.kind)
            }
        }

        // Rex crosses a socket boundary. The client has the caller's ancestry,
        // while the server is only the terminal host for the worker.
        var delegating = Set<AgentKind>()
        var hostedWorker = false
        for pid in workers {
            guard let parent = ancestors(of: pid).first(where: { roots[$0] != nil }),
                  let kind = roots[parent] else { continue }
            if rexServers.contains(parent), headlessPIDs.contains(pid) || !rexClients.isEmpty {
                hostedWorker = true
            } else {
                delegating.insert(kind)
            }
        }
        let callers = rexClients.compactMap { pid in
            ancestors(of: pid).compactMap { roots[$0] }.first { $0 != .rex && $0 != .magpie }
        }
        delegating.formUnion(callers)
        if callers.isEmpty, hostedWorker || !rexClients.isEmpty {
            let idlePeers = candidates.contains(.antigravity) && candidates.isDisjoint(with: recent)
            if recent.contains(.antigravity) || candidates == [.antigravity] || (!rexClients.isEmpty && idlePeers) {
                delegating.insert(.antigravity)
            }
        }

        var observations: [ProcessAgentObservation] = []
        for (group, kindRows) in groups {
            let kind = group.kind
            let totalCPU = kindRows.reduce(0.0) { $0 + $1.cpu }
            let totalRSSKB = kindRows.reduce(0.0) { $0 + $1.rssKB }
            let primary = kindRows.max { lhs, rhs in
                let left = Self.primarySortKey(lhs)
                let right = Self.primarySortKey(rhs)
                if left.isMain != right.isMain { return left.isMain == false }
                if left.cpu != right.cpu { return left.cpu < right.cpu }
                return left.pid > right.pid
            } ?? kindRows[0]

            let hasWorker = !group.child && kind != .magpie && delegating.contains(kind)
            let hasDatabases = kind == .antigravity && !group.child && !conversations.isEmpty
            let observed: AgentRunState? = hasDatabases ? (hasWorker ? .delegating : .idle) : nil
            let active = observed?.isActive ?? (kind != .magpie && (group.child || hasWorker || recent.contains(kind)))
            let cpuPercent = ((totalCPU * 100).rounded()) / 100
            let memoryMB = ((totalRSSKB / 1024.0) * 10).rounded() / 10

            let base = ProcessAgentObservation(
                kind: kind, pid: primary.pid, cpuPercent: cpuPercent, memoryMB: memoryMB,
                command: primary.args.isEmpty ? primary.comm : primary.args,
                isActive: active, isSubagent: group.child, hasActiveSubagent: hasWorker,
                observedState: observed
            )
            let sessions = hasDatabases ? conversations.filter { $0.state.isActive } : []
            if sessions.isEmpty {
                observations.append(base)
            } else {
                for session in sessions {
                    var row = base
                    row.sessionId = session.id
                    row.observedState = session.state
                    row.isActive = true
                    row.isSubagent = session.child
                    row.detail = session.state == .waitingApproval ? "等待批准" : nil
                    observations.append(row)
                }
            }
        }

        return observations.sorted { lhs, rhs in
            if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
            if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
            return (lhs.sessionId ?? "") < (rhs.sessionId ?? "")
        }
    }
}

extension ProcessProbe {
    private struct Conversation {
        let id: String
        let state: AgentRunState
        let child: Bool
    }

    private static func conversation(dbURL: URL) -> Conversation? {
        var db: OpaquePointer?
        let result = sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close(db) }
        guard result == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 50)

        let id = dbURL.deletingPathExtension().lastPathComponent
        let child = hasConfirmedParent(db, id: id, directory: dbURL.deletingLastPathComponent())
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = "SELECT status FROM steps ORDER BY idx DESC LIMIT 8"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        var state: AgentRunState?
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                switch sqlite3_column_int(statement, 0) {
                case 9: return Conversation(id: id, state: .waitingApproval, child: child)
                case 1, 2: state = .running
                default: if state == nil { state = .idle }
                }
            case SQLITE_DONE: return state.map { Conversation(id: id, state: $0, child: child) }
            default: return nil
            }
        }
    }

    private static func hasConfirmedParent(_ db: OpaquePointer?, id: String, directory: URL) -> Bool {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        // Older databases store a plain parent ID instead of serialized data.
        guard sqlite3_prepare_v2(db, "SELECT data FROM parent_references", -1, &statement, nil) == SQLITE_OK
            || sqlite3_prepare_v2(db, "SELECT id FROM parent_references", -1, &statement, nil) == SQLITE_OK
        else { return false }

        var references = Set<String>()
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let bytes = sqlite3_column_blob(statement, 0) else { continue }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
                let text = String(decoding: data, as: UTF8.self)
                // Compacted roots can also have a parent. Self wins across all rows.
                if text.range(of: id, options: .caseInsensitive) != nil { return false }

                if !text.isEmpty, text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) {
                    references.insert(text)
                    continue
                }
                // Protobuf parent (field 1) and root (field 6) are length-prefixed UUIDs.
                for index in data.indices where data[index] == 0x0a || data[index] == 0x32 {
                    guard index + 38 <= data.count, data[index + 1] == 36 else { continue }
                    let ref = String(decoding: data[(index + 2)..<(index + 38)], as: UTF8.self)
                    if UUID(uuidString: ref) != nil { references.insert(ref) }
                }
            case SQLITE_DONE:
                return references.contains { ref in
                    FileManager.default.fileExists(atPath: directory.appendingPathComponent(ref + ".db").path)
                }
            default:
                return false
            }
        }
    }

    private static func antigravityConversations(paths: [URL], now: Date) -> [Conversation] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        var databases = Set<URL>()
        let cutoff = now.addingTimeInterval(-600)
        for root in paths {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: Array(keys)
            )) ?? [root]
            for file in files where file.pathExtension == "db" || file.pathExtension == "db-wal" {
                guard let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                      let date = info.contentModificationDate, date >= cutoff else { continue }
                let database = file.pathExtension == "db" ? file : file.deletingPathExtension().appendingPathExtension("db")
                guard FileManager.default.fileExists(atPath: database.path) else { continue }
                databases.insert(database)
            }
        }
        return databases.compactMap { conversation(dbURL: $0) }
    }
}

// MARK: - Row model & parsing helpers

private struct ProcessGroup: Hashable {
    let kind: AgentKind
    let child: Bool
}

private struct DetectedRow {
    let pid: Int32
    let cpu: Double
    let rssKB: Double
    let comm: String
    let args: String
    let kind: AgentKind
    let isClaudeMCPHelper: Bool
    let isSubagent: Bool
}

private struct PSRow {
    let parent: Int32
    let pid: Int32
    let cpu: Double
    let rssKB: Double
    let comm: String
    let args: String
}

private extension ProcessProbe {

    static func parsePSLine(_ line: String, hasPPID: Bool) -> PSRow? {
        var remainder = Substring(line)

        func nextField() -> String? {
            remainder = remainder.drop(while: { $0 == " " || $0 == "\t" })
            guard !remainder.isEmpty else { return nil }
            let end = remainder.firstIndex(where: { $0 == " " || $0 == "\t" }) ?? remainder.endIndex
            let field = String(remainder[..<end])
            remainder = remainder[end...]
            return field
        }

        guard let pidField = nextField(), let pid = Int32(pidField) else { return nil }
        let parent = hasPPID ? Int32(nextField() ?? "") ?? 0 : 0
        guard let cpuField = nextField(), let cpu = Double(cpuField),
              let rssField = nextField(), let rss = Double(rssField) else {
            return nil
        }

        let rest = String(remainder.drop(while: { $0 == " " || $0 == "\t" }))
        guard !rest.isEmpty else { return nil }
        let (comm, args) = splitCommAndArgs(rest)
        return PSRow(parent: parent, pid: pid, cpu: cpu, rssKB: rss, comm: comm, args: args)
    }

    /// macOS `ps` prints a 16-character `comm` column followed by a space and
    /// then the full `args` string. Hand-written fixtures with shorter spacing
    /// fall back to splitting on the first whitespace.
    static func splitCommAndArgs(_ remainder: String) -> (comm: String, args: String) {
        if remainder.count > 16 {
            let boundary = remainder.index(remainder.startIndex, offsetBy: 16)
            if remainder[boundary] == " " || remainder[boundary] == "\t" {
                let comm = remainder[..<boundary].trimmingCharacters(in: .whitespaces)
                let args = remainder[boundary...].trimmingCharacters(in: .whitespaces)
                if !comm.isEmpty && !comm.contains(where: \.isWhitespace) {
                    return (comm, args.isEmpty ? comm : args)
                }
            }
        }

        if let spaceIndex = remainder.firstIndex(where: { $0 == " " || $0 == "\t" }) {
            let comm = String(remainder[..<spaceIndex])
            let args = remainder[spaceIndex...].trimmingCharacters(in: .whitespaces)
            return (comm, args.isEmpty ? comm : args)
        }
        return (remainder, remainder)
    }

    static func detectKind(comm: String, args: String, names: [String]) -> (kind: AgentKind, isClaudeMCPHelper: Bool)? {
        let allLower = (comm + " " + args).lowercased()

        // App bundles (main process + helpers).
        if allLower.contains("visual studio code.app/") { return (.vscode, false) }
        if allLower.contains("antigravity.app/") || names.contains("antigravity")
            || names.contains("language_server_macos") || names.contains("language_server_macos_arm") {
            return (.antigravity, false)
        }
        if allLower.contains("opencode.app/") { return (.opencode, false) }
        if allLower.contains("rex server.app/") { return (.rex, false) }
        if allLower.contains("rex.app/") { return (.rex, false) }
        if allLower.contains("magpie.app/") { return (.magpie, false) }

        if names.contains("claude-mcp") { return (.claudeCode, true) }
        if names.contains("claude") || names.contains("claude-code") { return (.claudeCode, false) }
        if names.contains("codex") { return (.codex, false) }
        if names.contains("opencode") { return (.opencode, false) }
        if names.contains("dsh") || names.contains("cordis") || names.contains("deepseek-harness") {
            return (.deepseekHarness, false)
        }
        if names.contains("rex") { return (.rex, false) }
        if names.contains("magpie") { return (.magpie, false) }

        return nil
    }

    static let interpreterNames: Set<String> = [
        "node", "bun", "deno", "python", "python3", "sh", "bash", "zsh", "env", "ruby", "perl"
    ]

    static func candidateExecutableNames(comm: String, args: String) -> [String] {
        var names: [String] = []
        let tokens = args.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        if tokens.first?.hasPrefix("-") == true {
            return [basename(comm).lowercased()]
        }
        if let first = tokens.first {
            let firstBase = basename(first).lowercased()
            if !firstBase.isEmpty { names.append(firstBase) }
            if interpreterNames.contains(firstBase), tokens.count > 1 {
                let secondBase = basename(tokens[1]).lowercased()
                if !secondBase.isEmpty { names.append(secondBase) }
            }
        } else {
            let commBase = basename(comm).lowercased()
            if !commBase.isEmpty { names.append(commBase) }
        }
        return names
    }

    static func basename(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        let after = path[path.index(after: slash)...]
        return after.isEmpty ? path : String(after)
    }

    static func primarySortKey(_ row: DetectedRow) -> (isMain: Bool, cpu: Double, pid: Int32) {
        let lowered = row.args.lowercased()
        let looksLikeHelper = lowered.contains("helper") || lowered.contains("--type=")
        return (isMain: !looksLikeHelper, cpu: row.cpu, pid: row.pid)
    }

    // MARK: State recency

    static func hasRecentState(for kind: AgentKind, paths: [URL], window: TimeInterval, now: Date) -> Bool {
        guard [.claudeCode, .codex, .antigravity].contains(kind) else { return false }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        func isRecent(_ date: Date) -> Bool {
            let age = now.timeIntervalSince(date)
            return age >= 0 && age <= window
        }

        func isConversationFile(_ file: URL) -> Bool {
            ["db-wal", "db", "pb"].contains(file.pathExtension)
        }

        func isActivityFile(_ file: URL) -> Bool {
            if kind == .antigravity {
                return file.lastPathComponent == "transcript.jsonl" || isConversationFile(file)
            }
            return file.pathExtension == "jsonl"
        }

        func isRecentFile(_ file: URL) -> Bool {
            guard let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true, let date = values.contentModificationDate else { return false }
            return isRecent(date)
        }

        let manager = FileManager.default
        for root in paths {
            var directory: ObjCBool = false
            guard manager.fileExists(atPath: root.path, isDirectory: &directory) else { continue }
            if !directory.boolValue {
                if isActivityFile(root) && isRecentFile(root) { return true }
                continue
            }
            if kind == .antigravity {
                let entries = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? []
                if root.lastPathComponent == "conversations" {
                    if entries.contains(where: { isConversationFile($0) && isRecentFile($0) }) { return true }
                    continue
                }
                for conversation in entries {
                    let generated = conversation.appendingPathComponent(".system_generated")
                    if isRecentFile(generated.appendingPathComponent("logs/transcript.jsonl")) { return true }

                    let steps = generated.appendingPathComponent("steps")
                    guard let info = try? steps.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
                          info.isDirectory == true else { continue }
                    if let date = info.contentModificationDate, isRecent(date) { return true }
                    let children = (try? manager.contentsOfDirectory(at: steps, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                    let newest = children.lazy.compactMap {
                        try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    }.max()
                    if let newest, isRecent(newest) { return true }
                }
                continue
            }
            guard let files = manager.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                 options: [.skipsHiddenFiles]) else { continue }
            for case let file as URL in files {
                if kind == .claudeCode && files.level >= 2 { files.skipDescendants() }
                if isActivityFile(file) && isRecentFile(file) { return true }
            }
        }
        return false
    }

    // MARK: ps subprocess

    static func executePS(psPath: String, timeout: TimeInterval) -> String {
        guard FileManager.default.isExecutableFile(atPath: psPath) else { return "" }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: psPath)
        process.arguments = ["-eo", "pid,ppid,pcpu,rss,comm,args"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return ""
        }

        let box = PSLockedDataBox()
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            box.set(data)
            process.waitUntilExit()
            semaphore.signal()
        }

        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = semaphore.wait(timeout: .now() + 0.2)
        }

        guard let data = box.get() else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

private final class PSLockedDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?

    func set(_ data: Data) {
        lock.lock()
        self.data = data
        lock.unlock()
    }

    func get() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
