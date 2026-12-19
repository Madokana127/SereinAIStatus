import Foundation

struct CompletionFlashTracker {
    private var previousActive: [String: AgentStatusItem] = [:]
    private var completedEntries: [String: (item: AgentStatusItem, expiresAt: Date)] = [:]

    var nextExpiry: Date? { completedEntries.values.map(\.expiresAt).min() }

    mutating func update(_ agents: [AgentStatusItem], now: Date) -> [AgentStatusItem] {
        let current = Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0) })
        for (id, previous) in previousActive {
            let state = current[id]?.state ?? .offline
            guard state == .idle || state == .offline else { continue }
            var item = previous
            item.state = .completed
            item.detail = item.state.consoleLabel
            completedEntries[id] = (item, now.addingTimeInterval(10))
        }
        previousActive = current.filter { $0.value.state.isActive }
        completedEntries = completedEntries.filter { id, entry in
            entry.expiresAt > now && previousActive[id] == nil && current[id]?.state != .error
        }

        var result = agents.map { completedEntries[$0.id]?.item ?? $0 }
        for id in completedEntries.keys.sorted() where current[id] == nil {
            if let entry = completedEntries[id] { result.append(entry.item) }
        }
        return result
    }
}
