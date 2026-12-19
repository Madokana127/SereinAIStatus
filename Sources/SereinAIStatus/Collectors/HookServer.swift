//
//  HookServer.swift
//  SereinAIStatus
//
//  Stage 2A: Loopback-only HTTP listener for agent lifecycle hooks.
//

import Foundation
import Network

public actor HookServer: HookServerProtocol {

    public nonisolated let port: UInt16

    private var listener: NWListener?
    private var events: [String: HookEventRecord] = [:]
    private var onEvent: (@Sendable () -> Void)?

    private nonisolated let queue = DispatchQueue(
        label: "com.serein.SereinAIStatus.HookServer",
        qos: .userInitiated
    )

    public init(port: UInt16 = 47321) {
        self.port = port
    }

    // MARK: - Lifecycle

    public func start() async throws {
        guard listener == nil else { return }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw HookServerError.invalidPort
        }

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        // Bind strictly to the IPv4 loopback interface.
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)

        let newListener = try NWListener(using: parameters)
        let callbackQueue = queue

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = ContinuationGate(continuation)
            newListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    newListener.stateUpdateHandler = nil
                    gate.resume()
                case .failed(let error):
                    newListener.stateUpdateHandler = nil
                    newListener.cancel()
                    gate.fail(error)
                case .cancelled:
                    gate.fail(HookServerError.cancelled)
                default:
                    break
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                connection.start(queue: callbackQueue)
                Task { [weak self] in
                    await self?.handle(connection)
                }
            }
            newListener.start(queue: callbackQueue)
        }

        self.listener = newListener
    }

    public func stop() async {
        listener?.cancel()
        listener = nil
    }

    public func setOnEvent(_ handler: (@Sendable () -> Void)?) async {
        onEvent = handler
    }

    // MARK: - Events

    public func activeEvents(now: Date) async -> [AgentKind: HookEventRecord] {
        prune(now: now)
        return Dictionary(events.values.map { ($0.kind, $0) },
                          uniquingKeysWith: { $0.receivedAt > $1.receivedAt ? $0 : $1 })
    }

    public func activeEventRecords(now: Date) async -> [HookEventRecord] {
        prune(now: now)
        return Array(events.values)
    }

    /// Stores a hook payload and notifies the `onEvent` callback. Internal so
    /// tests can exercise TTL/pruning without opening a socket.
    func ingest(payload: HookEventPayload, now: Date) {
        let kind = AgentKind.from(rawAgent: payload.agent)
        var state = Self.mapState(payload.state)
        if state == .running || state == .toolCalling,
           let tool = payload.toolName?.lowercased(),
           ["coding_agent", "subagent", "swarm", "codex_"].contains(where: tool.contains) {
            state = .delegating
        }
        let parentKind = payload.parentAgent.flatMap {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : AgentKind.from(rawAgent: $0)
        }
        let parentSession = payload.parentSessionId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let receivedAt = payload.timestamp ?? now
        let record = HookEventRecord(
            kind: kind,
            state: state,
            projectPath: payload.projectPath,
            toolName: payload.toolName,
            detail: payload.detail,
            receivedAt: receivedAt,
            expiresAt: receivedAt.addingTimeInterval(Self.ttl(for: state)),
            isSubagent: payload.isSubagent || parentKind != nil,
            sessionId: payload.sessionId,
            parentKind: parentKind,
            parentSessionId: parentSession?.isEmpty == false ? parentSession : nil
        )
        let session = payload.sessionId.flatMap { $0.isEmpty ? nil : $0 }
        let key: String
        if record.isSubagent {
            let identifier = session ?? parentKind?.rawValue ?? "default"
            key = "child::\(kind.rawValue)::\(identifier)::\(record.parentSessionId ?? "")"
        } else {
            key = session.map { "\(kind.rawValue)::\($0)" } ?? kind.rawValue
        }
        events[key] = record
        prune(now: receivedAt)
        if let onEvent {
            onEvent()
        }
    }

    private func prune(now: Date) {
        events = events.filter { $0.value.expiresAt > now }
    }

    // MARK: - Connection handling

    private func handle(_ connection: NWConnection) async {
        let timeoutItem = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + 5.0, execute: timeoutItem)

        var buffer = Data()
        for _ in 0..<32 {
            let chunk = await Self.receiveChunk(from: connection)
            if let data = chunk.data, !data.isEmpty {
                buffer.append(data)
            }
            if let request = Self.parseHTTPRequest(buffer) {
                let response = await responseData(for: request)
                await Self.sendResponse(response, on: connection)
                timeoutItem.cancel()
                return
            }
            if chunk.isComplete || chunk.error != nil { break }
            if buffer.count > 1_048_576 { break }
        }

        timeoutItem.cancel()
        connection.cancel()
    }

    private func responseData(for request: (method: String, path: String, body: Data)) async -> Data {
        switch (request.method.uppercased(), request.path) {
        case ("GET", "/health"):
            return Self.httpResponse(
                status: 200,
                reason: "OK",
                json: #"{"ok":true,"service":"SereinAIStatus"}"#
            )
        case ("POST", "/event"):
            guard let payload = Self.decodePayload(request.body) else {
                return Self.httpResponse(
                    status: 400,
                    reason: "Bad Request",
                    json: #"{"ok":false,"error":"invalid payload"}"#
                )
            }
            ingest(payload: payload, now: Date())
            return Self.httpResponse(status: 200, reason: "OK", json: #"{"ok":true}"#)
        default:
            return Self.httpResponse(
                status: 404,
                reason: "Not Found",
                json: #"{"ok":false,"error":"not found"}"#
            )
        }
    }

    private static func receiveChunk(from connection: NWConnection) async -> (data: Data?, isComplete: Bool, error: NWError?) {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                continuation.resume(returning: (data, isComplete, error))
            }
        }
    }

    private static func sendResponse(_ data: Data, on connection: NWConnection) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            connection.send(content: data, completion: .contentProcessed { _ in
                connection.cancel()
                continuation.resume()
            })
        }
    }

    // MARK: - HTTP parsing

    /// Minimal HTTP/1.1 request parser for loopback hook traffic.
    /// Returns `nil` when the request is incomplete or malformed.
    public static func parseHTTPRequest(_ data: Data) -> (method: String, path: String, body: Data)? {
        guard !data.isEmpty else { return nil }

        let crlfSeparator = Data([0x0D, 0x0A, 0x0D, 0x0A])
        let lfSeparator = Data([0x0A, 0x0A])
        guard let separatorRange = data.range(of: crlfSeparator) ?? data.range(of: lfSeparator) else {
            return nil
        }

        let headerData = data.subdata(in: data.startIndex..<separatorRange.lowerBound)
        guard let headerString = String(data: headerData, encoding: .utf8)
            ?? String(data: headerData, encoding: .isoLatin1) else {
            return nil
        }

        let lines = headerString
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let requestLine = lines.first else { return nil }

        let parts = requestLine.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard parts.count >= 2 else { return nil }

        let method = parts[0].uppercased()
        var path = parts[1]
        if let queryIndex = path.firstIndex(of: "?") {
            path = String(path[..<queryIndex])
        }
        if let fragmentIndex = path.firstIndex(of: "#") {
            path = String(path[..<fragmentIndex])
        }
        if path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }

        var contentLength: Int?
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "content-length" {
                contentLength = Int(value)
            }
        }

        var body = data.subdata(in: separatorRange.upperBound..<data.endIndex)
        if let contentLength {
            guard contentLength >= 0 else { return nil }
            guard body.count >= contentLength else { return nil }
            if body.count > contentLength {
                let end = body.index(body.startIndex, offsetBy: contentLength)
                body = body.subdata(in: body.startIndex..<end)
            }
        }

        return (method: method, path: path, body: body)
    }

    public static func httpResponse(status: Int, reason: String, json: String) -> Data {
        let body = Data(json.utf8)
        var header = "HTTP/1.1 \(status) \(reason)\r\n"
        header += "Content-Type: application/json; charset=utf-8\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "\r\n"
        var data = Data(header.utf8)
        data.append(body)
        return data
    }

    // MARK: - Payload decoding & mapping

    public static func decodePayload(_ data: Data) -> HookEventPayload? {
        guard !data.isEmpty else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) {
                return dateFromEpoch(seconds)
            }
            if let string = try? container.decode(String.self) {
                if let date = parseISO8601Date(string) { return date }
                if let seconds = Double(string) { return dateFromEpoch(seconds) }
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported date format"
            )
        }
        return try? decoder.decode(HookEventPayload.self, from: data)
    }

    private static func dateFromEpoch(_ value: Double) -> Date {
        if value > 1_000_000_000_000 {
            return Date(timeIntervalSince1970: value / 1000.0)
        }
        return Date(timeIntervalSince1970: value)
    }

    static func parseISO8601Date(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: trimmed) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: trimmed)
    }

    /// Maps hook state strings to `AgentRunState`.
    public static func mapState(_ raw: String) -> AgentRunState {
        let compact = raw.lowercased().filter { $0.isLetter || $0.isNumber }
        switch compact {
        case "waitingapproval", "waiting", "approval", "needsapproval",
             "permission", "permissionrequest", "permissionprompt", "notification":
            return .waitingApproval
        case "delegating", "delegate", "subagent", "swarm", "callingagent", "agentcall":
            return .delegating
        case "tool", "toolcalling", "toolcall", "tooluse",
             "pretooluse", "posttooluse", "pretool", "posttool":
            return .toolCalling
        case "running", "thinking", "start", "started", "sessionstart",
             "begin", "busy", "working":
            return .running
        case "error", "failed", "failure", "errored":
            return .error
        case "idle", "stop", "stopped", "done", "complete", "completed",
             "finish", "finished", "sessionend", "end":
            return .idle
        default:
            if compact.contains("wait") || compact.contains("approval") || compact.contains("permission") {
                return .waitingApproval
            }
            if compact.contains("tool") { return .toolCalling }
            if compact.contains("error") || compact.contains("fail") { return .error }
            if compact.contains("run") || compact.contains("think") || compact.contains("start") {
                return .running
            }
            if compact.contains("idle") || compact.contains("stop") || compact.contains("done")
                || compact.contains("complete") {
                return .idle
            }
            return .idle
        }
    }

    public static func ttl(for state: AgentRunState) -> TimeInterval {
        switch state {
        case .waitingApproval, .running, .toolCalling, .delegating: return 600
        case .error: return 60
        case .completed, .idle: return 15
        case .offline: return 15
        }
    }
}

// MARK: - Supporting types

public enum HookServerError: Error, LocalizedError {
    case invalidPort
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidPort:
            return "Invalid hook server port."
        case .cancelled:
            return "Hook server was cancelled before it became ready."
        }
    }
}

/// Ensures a checked continuation is resumed exactly once from Network callbacks.
private final class ContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    func resume() {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume()
    }

    func fail(_ error: Error) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(throwing: error)
    }
}
