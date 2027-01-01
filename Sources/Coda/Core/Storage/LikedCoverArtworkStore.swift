import Foundation
import SwiftUI

struct LikedCoverContext: Hashable, Sendable {
    let authentication: String?
    let trackIDs: Set<Int>
}

/// 从用户红心收藏的歌曲中采样若干首，提供随机专辑封面。
/// 用于「我的收藏 / 我喜欢的音乐」页面主视觉，取代默认的爱心占位图。
@MainActor
final class LikedCoverArtworkStore: ObservableObject {
    static let shared = LikedCoverArtworkStore()

    @Published private(set) var tracks: [Track] = []
    private var loadedContext: LikedCoverContext?
    private var requestID = UUID()

    private init() {}

    func context(for account: AccountStore) -> LikedCoverContext {
        LikedCoverContext(authentication: MusicProviderContext.shared.authenticationKey,
                          trackIDs: account.isLoggedIn ? account.likedTrackIDs : [])
    }

    func refresh(account: AccountStore, force: Bool = false) async {
        let ctx = context(for: account)
        if !force, loadedContext == ctx { return }
        let request = UUID()
        requestID = request
        loadedContext = ctx
        guard !ctx.trackIDs.isEmpty else {
            tracks = []
            return
        }
        // 采样整个收藏库的一部分，避免为拿到封面而拉取全部歌曲详情。
        let ids = Array(ctx.trackIDs.shuffled().prefix(24))
        guard let response = try? await NeteaseAPI.songDetails(ids: ids),
              !Task.isCancelled, requestID == request,
              context(for: account) == ctx
        else { return }
        tracks = response.songs.filter { $0.album.picUrl?.isEmpty == false }
    }

    /// 随机挑一首收藏歌曲的专辑封面；可避开当前封面方便换一张。
    func randomCoverURL(avoiding current: String? = nil) -> String? {
        let candidates = tracks.compactMap { $0.album.picUrl }.filter { !$0.isEmpty }
        guard !candidates.isEmpty else { return nil }
        let alternates = current.flatMap { avoid in candidates.filter { $0 != avoid } } ?? []
        let pool = alternates.isEmpty ? candidates : alternates
        return pool.randomElement()
    }
}
