//
//  MagpieCollector.swift
//  SereinAIStatus
//
//  Stage 2A: Collects quota, usage and configured-model data from Magpie.
//

import Darwin
import Foundation

public final class MagpieCollector: MagpieCollectorProtocol, Sendable {

    // MARK: - Configuration

    public let configDirectory: URL
    public let gatewayHost: String
    public let gatewayPort: UInt16
    public let cliPath: String
    public let lsCacheTTL: TimeInterval
    public let gatewayTimeout: TimeInterval

    private let metadataOnly: Bool
    private let lsCache = LockedLSCache()

    /// `~/.config/magpie/quotas.json`
    public var quotasFileURL: URL {
        configDirectory.appendingPathComponent("quotas.json")
    }

    /// `~/.config/magpie/usage.jsonl`
    public var usageFileURL: URL {
        configDirectory.appendingPathComponent("usage.jsonl")
    }

    public init(
        configDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("magpie", isDirectory: true),
        gatewayHost: String = "127.0.0.1",
        gatewayPort: UInt16 = 3425,
        cliPath: String = "/Applications/magpie.app/Contents/MacOS/magpie",
        lsCacheTTL: TimeInterval = 30,
        gatewayTimeout: TimeInterval = 0.3,
        metadataOnly: Bool = false
    ) {
        self.metadataOnly = metadataOnly
        self.configDirectory = configDirectory
        self.gatewayHost = gatewayHost
        self.gatewayPort = gatewayPort
        self.cliPath = cliPath
        self.lsCacheTTL = lsCacheTTL
        self.gatewayTimeout = gatewayTimeout
    }

    // MARK: - Collection

    private struct DailyUsage: Decodable {
        let period: String
        let input: Int
        let output: Int
    }

    private func collectMetadata() async -> MagpieSnapshot {
        let quotas = parseQuotas(data: (try? Data(contentsOf: quotasFileURL)) ?? Data())
        var snapshot = MagpieSnapshot(quotas: quotas)
        if let url = URL(string: "http://\(gatewayHost):\(gatewayPort)/v1/magpie/usage?period=today"),
           let (data, _) = try? await URLSession.shared.data(for: URLRequest(
               url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: gatewayTimeout
           )) {
            snapshot.online = true
            if let usage = try? JSONDecoder().decode(DailyUsage.self, from: data), usage.period == "today" {
                snapshot.totalTokensToday = usage.input + usage.output
            }
        } else {
            snapshot.online = await gatewayReachable()
        }
        return snapshot
    }

    public func collect() async -> MagpieSnapshot {
        if metadataOnly { return await collectMetadata() }
        let now = Date()

        // File reads + JSON parsing can be expensive (large usage.jsonl), so run
        // them off the caller's executor and concurrently with the other probes.
        let quotasURL = quotasFileURL
        let usageURL = usageFileURL
        let parseTask = Task.detached(priority: .utility) { [self] () -> (
            quotas: [MagpieQuotaSummary],
            recent: [MagpieUsageEvent],
            tokensByAgent: [AgentKind: AgentTokenTotals],
            lastByAgent: [AgentKind: MagpieUsageEvent]
        ) in
            let quotasData = (try? Data(contentsOf: quotasURL)) ?? Data()
            let quotas = parseQuotas(data: quotasData)

            let usageContent = ((try? Data(contentsOf: usageURL))
                .flatMap { String(data: $0, encoding: .utf8) }) ?? ""
            let usage = parseUsageLines(usageContent, now: now)
            return (quotas, usage.recent, usage.tokensByAgent, usage.lastByAgent)
        }

        let configured = await loadConfiguredModels(now: now)
        let online = await gatewayReachable()
        let parsed = await parseTask.value

        return MagpieSnapshot(
            online: online,
            configuredModels: configured,
            quotas: parsed.quotas,
            recentEvents: parsed.recent,
            tokensByAgent: parsed.tokensByAgent,
            lastEventByAgent: parsed.lastByAgent
        )
    }

    /// Runs `magpie ls` at most once per `lsCacheTTL` seconds. Failures (missing
    /// CLI, timeout) are cached as an empty mapping so we don't spawn a
    /// subprocess every refresh tick.
    private func loadConfiguredModels(now: Date) async -> [AgentKind: String] {
        if let cached = lsCache.models(freshWithin: lsCacheTTL, now: now) {
            return cached
        }
        let executable = cliPath
        let output = await Task.detached(priority: .utility) { [executable] in
            Self.runProcess(executable: executable, arguments: ["ls"], timeout: 1.5)
        }.value
        let models = output.map { parseMagpieLS($0) } ?? [:]
        lsCache.store(models, at: Date())
        return models
    }

    private func gatewayReachable() async -> Bool {
        let host = gatewayHost
        let port = gatewayPort
        let timeout = gatewayTimeout
        return await Task.detached(priority: .utility) {
            Self.canConnect(host: host, port: port, timeout: timeout)
        }.value
    }

    // MARK: - Quotas parsing

    /// Parses `~/.config/magpie/quotas.json`.
    ///
    /// Schema: a dictionary keyed by account key (e.g. `"copilot/rainyangty"`),
    /// each value containing `at` and a `quota` object with provider/name/plan/
    /// balance/windows/readAt. Missing or unknown fields are tolerated.
    public func parseQuotas(data: Data) -> [MagpieQuotaSummary] {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data),
              let dictionary = root as? [String: Any] else {
            return []
        }

        let dateParser = DateParser()
        var summaries: [MagpieQuotaSummary] = []

        for (accountKey, rawValue) in dictionary {
            guard let entry = rawValue as? [String: Any] else { continue }
            // The real schema nests the quota under "quota"; tolerate flat entries too.
            let quota = (entry["quota"] as? [String: Any]) ?? entry

            let provider = Self.stringValue(quota["provider"]) ?? Self.providerPrefix(of: accountKey) ?? "unknown"
            let accountName = Self.stringValue(quota["name"])
                ?? Self.stringValue(quota["user"])
                ?? Self.accountSuffix(of: accountKey)
                ?? accountKey
            let plan = Self.stringValue(quota["plan"])
            let balanceText = Self.stringValue(quota["balance"]) ?? Self.stringValue(quota["balanceText"])

            var windows: [QuotaWindow] = []
            if let rawWindows = quota["windows"] as? [Any] {
                for (index, rawWindow) in rawWindows.enumerated() {
                    guard let windowDict = rawWindow as? [String: Any] else { continue }
                    let name = Self.stringValue(windowDict["name"])
                        ?? Self.stringValue(windowDict["id"])
                        ?? "Window \(index + 1)"
                    windows.append(
                        QuotaWindow(
                            id: "\(accountKey)#\(index)",
                            name: name,
                            used: Self.doubleValue(windowDict["used"]),
                            resetsAt: Self.stringValue(windowDict["resetsAt"]),
                            display: Self.stringValue(windowDict["display"])
                        )
                    )
                }
            }

            let updatedAt = dateParser.parse(entry["at"])
                ?? dateParser.parse(entry["updatedAt"])
                ?? dateParser.parse(quota["readAt"])

            summaries.append(
                MagpieQuotaSummary(
                    id: accountKey,
                    provider: provider,
                    accountName: accountName,
                    plan: plan,
                    balanceText: balanceText,
                    windows: windows,
                    updatedAt: updatedAt
                )
            )
        }

        return summaries.sorted { $0.id < $1.id }
    }

    // MARK: - Usage parsing

    /// Parses `~/.config/magpie/usage.jsonl`.
    ///
    /// - Aggregates tokens for events on the same calendar day as `now`.
    /// - Returns the newest `maxRecent` events (newest first) in `recent`.
    /// - Tracks the most recent event per agent (regardless of day) in `lastByAgent`.
    public func parseUsageLines(
        _ content: String,
        now: Date,
        maxRecent: Int = 25
    ) -> (recent: [MagpieUsageEvent], tokensByAgent: [AgentKind: AgentTokenTotals], lastByAgent: [AgentKind: MagpieUsageEvent]) {
        let dateParser = DateParser()
        let calendar = Calendar.current
        var events: [MagpieUsageEvent] = []
        var lineNumber = 0

        for rawLine in content.split(whereSeparator: \.isNewline) {
            lineNumber += 1
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            guard let lineData = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: lineData),
                  let dict = object as? [String: Any] else {
                continue
            }
            guard let timestamp = dateParser.parse(dict["t"] ?? dict["timestamp"] ?? dict["time"]) else {
                continue
            }

            let rawAgent = Self.stringValue(dict["agent"]) ?? "other"
            let provider = Self.stringValue(dict["provider"]) ?? ""
            let model = Self.stringValue(dict["model"]) ?? ""
            let tokensIn = Self.intValue(dict["in"] ?? dict["tokensIn"] ?? dict["tokens_in"]) ?? 0
            let tokensOut = Self.intValue(dict["out"] ?? dict["tokensOut"] ?? dict["tokens_out"]) ?? 0
            let cacheRead = Self.intValue(dict["cache_read"] ?? dict["cacheRead"]) ?? 0
            let latencyMs = Self.intValue(dict["ms"] ?? dict["latencyMs"] ?? dict["latency_ms"]) ?? 0
            let statusCode = Self.intValue(dict["status"] ?? dict["statusCode"] ?? dict["status_code"]) ?? 200
            let error = Self.stringValue(dict["err"] ?? dict["error"])

            let millis = Int64((timestamp.timeIntervalSince1970 * 1000).rounded())
            let event = MagpieUsageEvent(
                id: "\(millis)-\(lineNumber)",
                timestamp: timestamp,
                agent: rawAgent,
                provider: provider,
                model: model,
                tokensIn: tokensIn,
                tokensOut: tokensOut,
                cacheRead: cacheRead,
                latencyMs: latencyMs,
                statusCode: statusCode,
                error: error
            )
            events.append(event)
        }

        var tokensByAgent: [AgentKind: AgentTokenTotals] = [:]
        var lastByAgent: [AgentKind: MagpieUsageEvent] = [:]

        for event in events {
            let kind = AgentKind.from(rawAgent: event.agent)
            if calendar.isDate(event.timestamp, inSameDayAs: now) {
                var totals = tokensByAgent[kind] ?? AgentTokenTotals()
                totals.tokensIn += event.tokensIn
                totals.tokensOut += event.tokensOut
                tokensByAgent[kind] = totals
            }
            if let existing = lastByAgent[kind] {
                if event.timestamp >= existing.timestamp {
                    lastByAgent[kind] = event
                }
            } else {
                lastByAgent[kind] = event
            }
        }

        // Newest first; later lines win ties so append order is respected.
        let ordered = events.enumerated().sorted { lhs, rhs in
            if lhs.element.timestamp != rhs.element.timestamp {
                return lhs.element.timestamp > rhs.element.timestamp
            }
            return lhs.offset > rhs.offset
        }.map(\.element)
        let recent = Array(ordered.prefix(max(0, maxRecent)))

        return (recent: recent, tokensByAgent: tokensByAgent, lastByAgent: lastByAgent)
    }

    // MARK: - `magpie ls` parsing

    /// Parses the output of `/Applications/magpie.app/Contents/MacOS/magpie ls`.
    /// Example line:
    /// `  Codex             gpt-6.3-astra  ·  effort low    ~/.codex/config.toml`
    public func parseMagpieLS(_ output: String) -> [AgentKind: String] {
        var result: [AgentKind: String] = [:]

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            // Skip separator/box drawing lines.
            if line.allSatisfy({ "─━-—=_~ ".contains($0) }) { continue }

            // Everything before the "·" metadata separator holds "<agent> <model>".
            let head: String
            if let dotRange = line.range(of: "·") {
                head = String(line[..<dotRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            } else {
                head = line
            }
            guard !head.isEmpty else { continue }

            guard let (kind, remainder) = Self.matchAgentLabel(in: head) else { continue }
            let modelToken = remainder
                .split(whereSeparator: { $0 == " " || $0 == "\t" })
                .first
                .map(String.init) ?? ""
            guard let model = Self.normalizedModelName(modelToken) else { continue }
            result[kind] = model
        }

        return result
    }

    // MARK: - Gateway connectivity

    /// Quick non-blocking TCP connect check against the Magpie gateway.
    public func isGatewayReachable(timeout: TimeInterval? = nil) -> Bool {
        Self.canConnect(host: gatewayHost, port: gatewayPort, timeout: timeout ?? gatewayTimeout)
    }

    /// Non-blocking TCP connect with a hard timeout, safe to call from any thread.
    public static func canConnect(host: String, port: UInt16, timeout: TimeInterval = 0.3) -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP

        var results: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &results) == 0, results != nil else {
            return false
        }
        defer { freeaddrinfo(results) }

        var current = results
        while let info = current {
            let fd = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            if fd >= 0 {
                let flags = fcntl(fd, F_GETFL, 0)
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

                let rc = connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
                if rc == 0 {
                    close(fd)
                    return true
                }
                if errno == EINPROGRESS {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let millis = Int32(max(0.001, timeout) * 1000)
                    let pollResult = poll(&pfd, 1, millis)
                    if pollResult > 0 {
                        var socketError: Int32 = 0
                        var length = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0,
                           socketError == 0 {
                            close(fd)
                            return true
                        }
                    }
                }
                close(fd)
            }
            current = info.pointee.ai_next
        }
        return false
    }
}

// MARK: - Private helpers

private extension MagpieCollector {

    // MARK: JSON value coercion

    static func stringValue(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let number = value as? NSNumber {
            return number.stringValue
        }
        return nil
    }

    static func intValue(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber {
            return number.intValue
        }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let intValue = Int(trimmed) { return intValue }
            if let doubleValue = Double(trimmed) { return Int(doubleValue) }
        }
        return nil
    }

    static func doubleValue(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        if let number = value as? NSNumber {
            return number.doubleValue
        }
        if let string = value as? String {
            var trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasSuffix("%") { trimmed.removeLast() }
            return Double(trimmed)
        }
        return nil
    }

    static func providerPrefix(of accountKey: String) -> String? {
        guard let slash = accountKey.firstIndex(of: "/") else { return nil }
        let prefix = String(accountKey[..<slash]).trimmingCharacters(in: .whitespaces)
        return prefix.isEmpty ? nil : prefix
    }

    static func accountSuffix(of accountKey: String) -> String? {
        guard let slash = accountKey.firstIndex(of: "/") else { return nil }
        let suffix = String(accountKey[accountKey.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
        return suffix.isEmpty ? nil : suffix
    }

    // MARK: magpie ls label matching

    /// Longest labels first so "Claude Code" wins over "Claude".
    static let lsLabels: [(label: String, kind: AgentKind)] = [
        ("visual studio code", .vscode),
        ("deepseek harness", .deepseekHarness),
        ("claude code", .claudeCode),
        ("antigravity", .antigravity),
        ("open code", .opencode),
        ("opencode", .opencode),
        ("vs code", .vscode),
        ("vscode", .vscode),
        ("deepseek", .deepseekHarness),
        ("claude", .claudeCode),
        ("codex", .codex),
        ("dsh", .deepseekHarness),
        ("rex", .rex),
        ("magpie", .magpie)
    ]

    static func matchAgentLabel(in head: String) -> (AgentKind, String)? {
        let lowered = head.lowercased()
        for (label, kind) in lsLabels where lowered.hasPrefix(label) {
            let loweredAfter = lowered.index(lowered.startIndex, offsetBy: label.count)
            // Require a word boundary after the label.
            if loweredAfter < lowered.endIndex {
                let next = lowered[loweredAfter]
                guard next == " " || next == "\t" else { continue }
            }
            let headAfter = head.index(head.startIndex, offsetBy: label.count)
            let remainder = String(head[headAfter...]).trimmingCharacters(in: .whitespaces)
            return (kind, remainder)
        }
        return nil
    }

    static func normalizedModelName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()
        let emptyMarkers: Set<String> = [
            "—", "–", "-", "--", "none", "null", "nil", "n/a", "na",
            "unconfigured", "notconfigured", "not-configured", "unknown"
        ]
        if emptyMarkers.contains(lowered) { return nil }
        // Paths are never model names.
        if trimmed.hasPrefix("~") || trimmed.hasPrefix("/") { return nil }
        return trimmed
    }

    // MARK: Subprocess execution

    static func runProcess(executable: String, arguments: [String], timeout: TimeInterval) -> String? {
        let fileManager = FileManager.default
        guard fileManager.isExecutableFile(atPath: executable) else { return nil }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let box = LockedDataBox()
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            box.set(data)
            process.waitUntilExit()
            semaphore.signal()
        }

        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = semaphore.wait(timeout: .now() + 0.2)
            guard let data = box.get(), !data.isEmpty else { return nil }
            return String(data: data, encoding: .utf8)
        }

        guard let data = box.get() else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Supporting types

/// Thread-safe 30s cache for the `magpie ls` result.
private final class LockedLSCache: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (models: [AgentKind: String], fetchedAt: Date)?

    func models(freshWithin ttl: TimeInterval, now: Date) -> [AgentKind: String]? {
        lock.lock()
        defer { lock.unlock() }
        guard let value else { return nil }
        let age = now.timeIntervalSince(value.fetchedAt)
        guard age >= 0, age < ttl else { return nil }
        return value.models
    }

    func store(_ models: [AgentKind: String], at date: Date) {
        lock.lock()
        value = (models, date)
        lock.unlock()
    }
}

private final class LockedDataBox: @unchecked Sendable {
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

/// Parses the ISO-8601 / epoch timestamps used throughout Magpie's JSON files.
private struct DateParser {
    private let withFraction: ISO8601DateFormatter
    private let plain: ISO8601DateFormatter

    init() {
        withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
    }

    func parse(_ value: Any?) -> Date? {
        guard let value, !(value is NSNull) else { return nil }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let date = withFraction.date(from: trimmed) ?? plain.date(from: trimmed) {
                return date
            }
            if let numeric = Double(trimmed) {
                return Self.date(fromEpoch: numeric)
            }
            return nil
        }
        if let number = value as? NSNumber {
            return Self.date(fromEpoch: number.doubleValue)
        }
        return nil
    }

    private static func date(fromEpoch value: Double) -> Date {
        // Heuristic: values greater than 1e12 are milliseconds.
        if value > 1_000_000_000_000 {
            return Date(timeIntervalSince1970: value / 1000.0)
        }
        return Date(timeIntervalSince1970: value)
    }
}
