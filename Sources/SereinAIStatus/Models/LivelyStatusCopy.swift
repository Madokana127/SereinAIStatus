import Foundation

struct LivelyStatusCopy: Equatable {
    let phrase: String
    let metadata: String?

    init(_ item: AgentStatusItem) {
        let choices: [String]
        switch item.state {
        case .running: choices = ["全速运转中", "埋头苦干中", "深度思考中", "灵感迸发中", "火力全开中"]
        case .toolCalling: choices = ["挥舞工具中", "正在施法中", "调兵遣将中"]
        case .delegating: choices = ["摇人协作中", "拉起小分队中", "派发子任务中"]
        case .waitingApproval: choices = ["举手等你拍板！", "就差你点头了！", "等你批准放行！"]
        case .completed: choices = ["大功告成！", "完美收工！", "任务搞定啦！"]
        case .error: choices = ["哎呀卡壳了", "遇到点小状况"]
        case .idle: choices = ["摸鱼充电中"]
        case .offline: choices = ["暂时下线啦"]
        }

        // FNV-1a keeps the same choice across launches, unlike Swift's hashValue.
        let hash = item.id.utf8.reduce(UInt64(14695981039346656037)) {
            ($0 ^ UInt64($1)) &* 1099511628211
        }
        phrase = choices[Int(hash % UInt64(choices.count))]

        let candidates = item.state == .running ? [item.model, item.detail] : [item.detail]
        let placeholders = [item.state.consoleLabel, item.state.displayLabel, "Waiting approval", "Calling tool"]
        metadata = item.state == .completed ? nil : candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { value in
                !value.isEmpty && !placeholders.contains { $0.caseInsensitiveCompare(value) == .orderedSame }
            }
    }
}
