import Foundation
import SwiftUI

/// 用户导入的洛雪格式 JS 自定义音源。
struct CustomJSSource: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var script: String
    var enabled: Bool = true

    var info: CustomJSSourceRuntime.ScriptInfo {
        CustomJSSourceRuntime.scriptInfo(script)
    }

    var subtitle: String {
        let info = self.info
        return [info.description, info.version.map { "v\($0)" }]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

/// 音源优先级：自定义音源优先，或软件自带音源优先。
enum CustomSourcePriority: String, CaseIterable, Identifiable, Sendable {
    case customFirst
    case builtInFirst

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .customFirst: return String(localized: "优先自定义音源")
        case .builtInFirst: return String(localized: "优先软件自带音源")
        }
    }
}

/// 持久化 JS 自定义音源列表与优先级；列表顺序即多个自定义音源之间的尝试顺序。
@MainActor
final class CustomJSSourceStore: ObservableObject {
    static let shared = CustomJSSourceStore()

    static let sourcesKey = "coda.customJSSources.v1"
    private static let priorityKey = "coda.customSourcePriority.v1"

    @Published var sources: [CustomJSSource] = []
    @Published var priority: CustomSourcePriority = .builtInFirst

    private init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.sourcesKey),
           let decoded = try? JSONDecoder().decode([CustomJSSource].self, from: data) {
            sources = decoded
        }
        if let raw = defaults.string(forKey: Self.priorityKey),
           let saved = CustomSourcePriority(rawValue: raw) {
            priority = saved
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(sources) {
            UserDefaults.standard.set(data, forKey: Self.sourcesKey)
        }
        UserDefaults.standard.set(priority.rawValue, forKey: Self.priorityKey)
    }

    var enabledSources: [CustomJSSource] {
        sources.filter(\.enabled)
    }

    /// 非隔离读取，供音源解析链在任意上下文中获取最新配置。
    nonisolated static func snapshot() -> (sources: [CustomJSSource], priority: CustomSourcePriority) {
        let defaults = UserDefaults.standard
        let sources = defaults.data(forKey: sourcesKey)
            .flatMap { try? JSONDecoder().decode([CustomJSSource].self, from: $0) } ?? []
        let priority = defaults.string(forKey: priorityKey)
            .flatMap(CustomSourcePriority.init(rawValue:)) ?? .builtInFirst
        return (sources, priority)
    }

    func add(name: String, script: String) -> CustomJSSource {
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        let info = CustomJSSourceRuntime.scriptInfo(trimmed)
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (info.name ?? String(localized: "自定义音源"))
            : name.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = CustomJSSource(id: UUID().uuidString, name: displayName, script: trimmed, enabled: true)
        sources.append(entry)
        persist()
        return entry
    }

    func update(_ entry: CustomJSSource) {
        guard let idx = sources.firstIndex(where: { $0.id == entry.id }) else { return }
        sources[idx] = entry
        CustomJSSourceRuntime.shared.clearCache(scriptID: entry.id)
        persist()
    }

    func remove(id: String) {
        sources.removeAll { $0.id == id }
        CustomJSSourceRuntime.shared.clearCache(scriptID: id)
        persist()
    }

    func move(id: String, to offset: Int) {
        guard let from = sources.firstIndex(where: { $0.id == id }) else { return }
        let target = max(0, min(sources.count - 1, from + offset))
        guard target != from else { return }
        sources.move(fromOffsets: IndexSet(integer: from), toOffset: target > from ? target + 1 : target)
        persist()
    }

    func makeFirst(id: String) {
        guard let from = sources.firstIndex(where: { $0.id == id }), from > 0 else { return }
        let item = sources.remove(at: from)
        sources.insert(item, at: 0)
        persist()
    }

    func setPriority(_ priority: CustomSourcePriority) {
        self.priority = priority
        persist()
    }
}
