/// Preserve holes internally even when the visible layout shrinks to one or two arcs.
public struct ActiveSlotAllocator: Sendable {
    private var slots: [String?] = []

    public init() {}

    public mutating func allocate(liveAgents: [AgentStatusItem], maxSlots: Int = 3) -> [AgentStatusItem] {
        let capacity = min(3, max(0, maxSlots))
        let eligible = liveAgents.filter { !$0.isSubagent && $0.state.isRingVisible }
        let live = Dictionary(eligible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        slots = (0..<capacity).map { index in
            guard index < slots.count, let id = slots[index], live[id] != nil else { return nil }
            return id
        }
        for agent in eligible where !slots.contains(agent.id) {
            guard let index = slots.firstIndex(of: nil) else { break }
            slots[index] = agent.id
        }
        return slots.compactMap { $0.flatMap { live[$0] } }
    }
}
