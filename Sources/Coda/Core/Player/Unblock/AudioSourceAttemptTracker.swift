import Foundation
import SwiftUI

/// 播放解析期间实时记录「当前正在尝试哪个音源」，供顶部胶囊提示使用。
/// 每次换源都会立即刷新；整轮结束或切歌后由 token 校验避免旧任务覆盖新任务。
@MainActor
final class AudioSourceAttemptTracker: ObservableObject {
    static let shared = AudioSourceAttemptTracker()

    @Published private(set) var currentName: String?
    @Published private(set) var isAttempting = false

    private var activeToken: UUID?

    private init() {}

    func begin() -> UUID {
        let token = UUID()
        activeToken = token
        currentName = String(localized: "正在准备音源…")
        isAttempting = true
        ToastCenter.shared.setSourceAttempt(currentName)
        return token
    }

    func note(_ message: String, token: UUID) {
        guard activeToken == token else { return }
        currentName = message
        isAttempting = true
        ToastCenter.shared.setSourceAttempt(currentName)
    }

    func attempt(_ id: AudioSourceID, token: UUID) {
        attempt([id], token: token)
    }

    /// 同时尝试多个音源时把它们的名字都显示出来，随分组实时刷新。
    func attempt(_ ids: [AudioSourceID], token: UUID) {
        guard activeToken == token, !ids.isEmpty else { return }
        let names = ids.map(\.displayName)
        let text = names.count == 1
            ? String(localized: "正在尝试 \(names[0])")
            : String(localized: "正在同时尝试 \(names.joined(separator: "、"))")
        currentName = text
        isAttempting = true
        ToastCenter.shared.setSourceAttempt(text)
    }

    func end(token: UUID) {
        guard activeToken == token else { return }
        activeToken = nil
        currentName = nil
        isAttempting = false
        ToastCenter.shared.setSourceAttempt(nil)
    }

    /// 切歌或停止播放时立即清除上一首的提示。
    func invalidate() {
        activeToken = nil
        currentName = nil
        isAttempting = false
        ToastCenter.shared.setSourceAttempt(nil)
    }
}
