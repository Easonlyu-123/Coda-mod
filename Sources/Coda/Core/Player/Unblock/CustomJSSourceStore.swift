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

/// 旧版二选一优先级，仅用于迁移到统一音源顺序；设置页不再显示该选项。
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

/// 持久化 JS 自定义音源列表与「内置 + 自定义」统一播放顺序。
/// `orderedIDs` 中每一项都是 `AudioSourceID.rawValue`，顺序即真实尝试顺序。
@MainActor
final class CustomJSSourceStore: ObservableObject {
    static let shared = CustomJSSourceStore()

    static let sourcesKey = "coda.customJSSources.v1"
    private static let priorityKey = "coda.customSourcePriority.v1"
    static let orderKey = "coda.audioSourceOrder.v1"

    @Published var sources: [CustomJSSource] = []
    @Published private(set) var orderedIDs: [String] = AudioSourceID.builtInCases.map(\.rawValue)

    private init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.sourcesKey),
           let decoded = try? JSONDecoder().decode([CustomJSSource].self, from: data) {
            sources = decoded
        }
        let priority = defaults.string(forKey: Self.priorityKey)
            .flatMap(CustomSourcePriority.init(rawValue:)) ?? .builtInFirst
        let stored = defaults.array(ofStringForKey: Self.orderKey)
        orderedIDs = Self.normalizedOrder(stored: stored, customSources: sources, legacyPriority: priority)
        if stored == nil { defaults.set(orderedIDs, forKey: Self.orderKey) }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(sources) {
            UserDefaults.standard.set(data, forKey: Self.sourcesKey)
        }
        UserDefaults.standard.set(orderedIDs, forKey: Self.orderKey)
    }

    var enabledSources: [CustomJSSource] {
        sources.filter(\.enabled)
    }

    /// 非隔离读取，供音源解析链在任意上下文中获取最新配置与统一顺序。
    nonisolated static func snapshot() -> (sources: [CustomJSSource], order: [String]) {
        let defaults = UserDefaults.standard
        let sources = defaults.data(forKey: sourcesKey)
            .flatMap { try? JSONDecoder().decode([CustomJSSource].self, from: $0) } ?? []
        let priority = defaults.string(forKey: priorityKey)
            .flatMap(CustomSourcePriority.init(rawValue:)) ?? .builtInFirst
        let order = normalizedOrder(
            stored: defaults.array(ofStringForKey: orderKey),
            customSources: sources,
            legacyPriority: priority
        )
        return (sources, order)
    }

    /// 补齐新增内置/自定义音源、剔除已删除音源，保证每个可用音源恰好出现一次。
    nonisolated static func normalizedOrder(
        stored: [String]?,
        customSources: [CustomJSSource],
        legacyPriority: CustomSourcePriority
    ) -> [String] {
        let builtIn = AudioSourceID.builtInCases.map(\.rawValue)
        let custom = customSources.map { AudioSourceID.custom($0.id).rawValue }
        let valid = Set(builtIn + custom)
        var result: [String] = []
        if let stored {
            for id in stored where valid.contains(id) && !result.contains(id) {
                result.append(id)
            }
        } else {
            // 从旧的二选一优先级平滑迁移，保留用户此前对自定义音源的偏好。
            result = legacyPriority == .customFirst ? (custom + builtIn) : (builtIn + custom)
        }
        for id in builtIn + custom where !result.contains(id) {
            result.append(id)
        }
        return result
    }

    func add(name: String, script: String) -> CustomJSSource {
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        let info = CustomJSSourceRuntime.scriptInfo(trimmed)
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (info.name ?? String(localized: "自定义音源"))
            : name.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = CustomJSSource(id: UUID().uuidString, name: displayName, script: trimmed, enabled: true)
        sources.append(entry)
        orderedIDs = Self.normalizedOrder(stored: orderedIDs + [AudioSourceID.custom(entry.id).rawValue],
                                          customSources: sources,
                                          legacyPriority: .builtInFirst)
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
        orderedIDs.removeAll { $0 == AudioSourceID.custom(id).rawValue }
        CustomJSSourceRuntime.shared.clearCache(scriptID: id)
        persist()
    }

    /// 在统一顺序列表中移动任意音源（内置或自定义）。
    func moveSource(id: String, to destination: Int) {
        guard let from = orderedIDs.firstIndex(of: id) else { return }
        let target = max(0, min(orderedIDs.count - 1, destination))
        guard target != from else { return }
        orderedIDs.move(fromOffsets: IndexSet(integer: from), toOffset: target > from ? target + 1 : target)
        persist()
    }

    func moveSourceBy(_ id: String, offset: Int) {
        guard let from = orderedIDs.firstIndex(of: id) else { return }
        moveSource(id: id, to: from + offset)
    }

    func makeFirst(id: String) {
        moveSource(id: id, to: 0)
    }

    func resetOrder() {
        orderedIDs = AudioSourceID.builtInCases.map(\.rawValue)
            + sources.map { AudioSourceID.custom($0.id).rawValue }
        persist()
    }
}

private extension UserDefaults {
    func array(ofStringForKey key: String) -> [String]? {
        array(forKey: key)?.compactMap { $0 as? String }
    }
}
