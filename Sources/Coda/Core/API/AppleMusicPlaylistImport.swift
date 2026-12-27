import Foundation

/// One song parsed from a public Apple Music playlist page.
struct AppleMusicPlaylistSong: Sendable, Hashable {
    let title: String
    let artist: String
    let album: String
    let durationMS: Int
}

struct AppleMusicPlaylist: Sendable {
    let title: String
    let songs: [AppleMusicPlaylistSong]
}

enum AppleMusicPlaylistImportError: LocalizedError {
    case invalidLink
    case loadFailed
    case playlistNotFound
    case noSongs
    case notLoggedIn(MusicProvider)
    case nothingMatched(Int)

    var errorDescription: String? {
        switch self {
        case .invalidLink: return "链接不是 Apple Music 歌单页，请粘贴 music.apple.com 的歌单链接"
        case .loadFailed: return "打不开这个 Apple Music 歌单链接，请检查网络后重试"
        case .playlistNotFound: return "找不到这个 Apple Music 歌单，它可能已下架或设为不公开"
        case .noSongs: return "这个歌单里没有解析到歌曲"
        case .notLoggedIn(let provider): return "请先登录\(provider.name)，再导入歌单"
        case .nothingMatched(let count): return "歌单里的 \(count) 首歌在已登录的平台上一首都没找到"
        }
    }
}

/// Reads a public Apple Music playlist page (no sign-in) and pulls out its
/// songs. Primary source is the page's `serialized-server-data` blob
/// (title + artist + album + duration in milliseconds); the schema.org
/// JSON-LD block is the fallback (title + duration only, no artist).
enum AppleMusicPlaylistParser {
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    static func fetch(url: URL) async throws -> AppleMusicPlaylist {
        guard url.host?.lowercased() == "music.apple.com",
              url.pathComponents.contains("playlist") else { throw AppleMusicPlaylistImportError.invalidLink }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw AppleMusicPlaylistImportError.loadFailed
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let html = String(data: data, encoding: .utf8), !html.isEmpty else {
            throw AppleMusicPlaylistImportError.playlistNotFound
        }
        return try parse(html: html)
    }

    static func parse(html: String) throws -> AppleMusicPlaylist {
        if let serialized = extractScript(html, containing: "serialized-server-data"),
           let playlist = parseSerializedServerData(serialized) {
            return playlist
        }
        if let schema = extractScript(html, containing: "schema:music-playlist"),
           let playlist = parseSchemaPlaylist(schema) {
            return playlist
        }
        throw AppleMusicPlaylistImportError.noSongs
    }

    private static func extractScript(_ html: String, containing marker: String) -> String? {
        let pattern = "<script[^>]*" + NSRegularExpression.escapedPattern(for: marker) + "[^>]*>(.*?)</script>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: html) else { return nil }
        return String(html[range])
    }

    /// `data[0].data.sections`: the track section is the one whose items carry
    /// both a title and a duration; the first section's first item is the playlist.
    static func parseSerializedServerData(_ text: String) -> AppleMusicPlaylist? {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataArray = root["data"] as? [[String: Any]],
              let first = dataArray.first,
              let page = first["data"] as? [String: Any],
              let sections = page["sections"] as? [[String: Any]] else { return nil }
        var title = ""
        if let firstSection = sections.first,
           let items = firstSection["items"] as? [[String: Any]],
           let firstItem = items.first,
           let name = firstItem["title"] as? String, !name.isEmpty {
            title = name
        }
        var bestItems: [[String: Any]] = []
        for section in sections {
            guard let items = section["items"] as? [[String: Any]] else { continue }
            let tracks = items.filter { $0["title"] is String && $0["duration"] is NSNumber }
            if tracks.count > bestItems.count { bestItems = tracks }
        }
        guard !bestItems.isEmpty else { return nil }
        let songs: [AppleMusicPlaylistSong] = bestItems.compactMap { item in
            guard let name = item["title"] as? String, !name.isEmpty,
                  let duration = item["duration"] as? NSNumber else { return nil }
            let artist = (item["subtitleLinks"] as? [[String: Any]])?.first?["title"] as? String ?? ""
            let album = (item["tertiaryLinks"] as? [[String: Any]])?.first?["title"] as? String ?? ""
            return AppleMusicPlaylistSong(title: name, artist: artist, album: album, durationMS: duration.intValue)
        }
        guard !songs.isEmpty else { return nil }
        return AppleMusicPlaylist(title: title, songs: songs)
    }

    /// schema.org `MusicPlaylist`: `track` entries carry `name` and an ISO 8601
    /// `duration` ("PT2M24S"); no artist is published here.
    static func parseSchemaPlaylist(_ text: String) -> AppleMusicPlaylist? {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tracks = root["track"] as? [[String: Any]] else { return nil }
        let songs: [AppleMusicPlaylistSong] = tracks.compactMap { item in
            guard let name = item["name"] as? String, !name.isEmpty else { return nil }
            let durationMS = (item["duration"] as? String).map(parseISODuration) ?? 0
            return AppleMusicPlaylistSong(title: name, artist: "", album: "", durationMS: durationMS)
        }
        guard !songs.isEmpty else { return nil }
        return AppleMusicPlaylist(title: (root["name"] as? String) ?? "", songs: songs)
    }

    /// "PT2M24S" / "PT1H3M12S" / "PT45S" -> milliseconds.
    static func parseISODuration(_ value: String) -> Int {
        guard value.hasPrefix("PT") else { return 0 }
        var total = 0.0
        var number = ""
        for ch in value.dropFirst(2) {
            if ch.isNumber || ch == "." {
                number.append(ch)
            } else if ch == "H" {
                total += (Double(number) ?? 0) * 3600; number = ""
            } else if ch == "M" {
                total += (Double(number) ?? 0) * 60; number = ""
            } else if ch == "S" {
                total += Double(number) ?? 0; number = ""
            } else {
                number = ""
            }
        }
        return Int(total * 1000)
    }
}

/// Minimal, pure description of how to like a matched song on its own
/// platform. Kept outside the @MainActor importer so the mapping is testable
/// without network access or actor isolation.
struct AppleMusicFavoriteTarget: Sendable, Equatable {
    let provider: MusicProvider
    /// NetEase song ID; nil on other platforms.
    let neteaseTrackID: Int?
    /// Original provider song for QQ / KuGou / Qishui; nil on NetEase.
    let providerSong: ProviderSong?
}

enum AppleMusicFavoriteMapping {
    /// Names Coda / KuGou use for the account's liked-songs list.
    static let likedListNames = ["我喜欢", "我的喜欢", "我喜欢的音乐", "喜欢的音乐"]

    static func isLikedListName(_ name: String) -> Bool {
        likedListNames.contains(name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func target(provider: MusicProvider, track: Track,
                       providerSong: ProviderSong?) -> AppleMusicFavoriteTarget? {
        switch provider {
        case .netease:
            guard track.id > 0,
                  track.platformSong == nil || track.platformSong?.source == .netease else { return nil }
            return AppleMusicFavoriteTarget(provider: .netease, neteaseTrackID: track.id, providerSong: nil)
        case .qq:
            guard let song = providerSong, song.source == .qq,
                  let mid = song.qqMid, !mid.isEmpty else { return nil }
            return AppleMusicFavoriteTarget(provider: .qq, neteaseTrackID: nil, providerSong: song)
        case .kugou:
            guard let song = providerSong, song.source == .kugou else { return nil }
            return AppleMusicFavoriteTarget(provider: .kugou, neteaseTrackID: nil, providerSong: song)
        case .qishui:
            guard let song = providerSong, song.source == .qishui,
                  let ref = song.qishui, !ref.trackID.isEmpty else { return nil }
            return AppleMusicFavoriteTarget(provider: .qishui, neteaseTrackID: nil, providerSong: song)
        }
    }
}

/// Imports an Apple Music playlist across every signed-in platform: parses
/// the shared link, then searches each song on the preferred platform first
/// and on the other logged-in platforms after it, with the same strict
/// matcher the gray-track unlock uses. Matched songs are added to their own
/// platform's 「我喜欢的音乐」 (favorites), so no separate local playlist is
/// created and each song lands in the collection of the platform it came from.
/// Every platform uses its own saved account (UnblockSessionPool), so the
/// active account, the current platform and playback are never touched.
@MainActor
final class AppleMusicPlaylistImporter: ObservableObject {
    private static let searchLimit = 10

    struct Outcome {
        let playlistTitle: String
        let preferredProvider: MusicProvider
        /// How many imported songs came from each platform.
        let countsByProvider: [MusicProvider: Int]
        let imported: Int
        /// Songs successfully added to their platform's 「我喜欢的音乐」.
        let favorited: Int
        /// Human-readable reasons for songs that matched but could not be liked.
        let favoriteFailures: [String]
        let missing: [AppleMusicPlaylistSong]
    }

    private struct MatchedSong {
        let track: Track
        let provider: MusicProvider
        let providerSong: ProviderSong?
        var favoriteTarget: AppleMusicFavoriteTarget? {
            AppleMusicFavoriteMapping.target(provider: provider, track: track, providerSong: providerSong)
        }
    }

    func loggedInProviders() -> [MusicProvider] {
        MusicProvider.allCases.filter { UnblockSessionPool.shared.hasAccount($0) }
    }

    func importPlaylist(from url: URL, preferredProvider: MusicProvider,
                        onProgress: @escaping @MainActor (Int, Int) -> Void) async throws -> Outcome {
        guard UnblockSessionPool.shared.hasAccount(preferredProvider) else {
            throw AppleMusicPlaylistImportError.notLoggedIn(preferredProvider)
        }
        let playlist = try await AppleMusicPlaylistParser.fetch(url: url)
        guard !playlist.songs.isEmpty else { throw AppleMusicPlaylistImportError.noSongs }
        // Preferred platform first, then every other logged-in platform.
        // A platform the user has not logged in to is skipped silently.
        let providers = [preferredProvider] + loggedInProviders().filter { $0 != preferredProvider }
        var matched: [MatchedSong] = []
        var missing: [AppleMusicPlaylistSong] = []
        var favoriteFailures: [String] = []
        var seenTrackIDs = Set<Int>()
        for (index, song) in playlist.songs.enumerated() {
            try Task.checkCancellation()
            var found: MatchedSong?
            for provider in providers {
                if let hit = await match(song, on: provider) {
                    found = hit
                    break
                }
            }
            if let found, seenTrackIDs.insert(found.track.id).inserted {
                matched.append(found)
                if let target = found.favoriteTarget {
                    do {
                        try await favorite(target)
                    } catch {
                        favoriteFailures.append("\(song.title)：\(error.localizedDescription)")
                    }
                } else {
                    favoriteFailures.append("\(song.title)：该平台不支持自动收藏")
                }
            } else {
                missing.append(song)
            }
            onProgress(index + 1, playlist.songs.count)
        }
        guard !matched.isEmpty else { throw AppleMusicPlaylistImportError.nothingMatched(playlist.songs.count) }
        let tracks = matched.map(\.track)
        let counts = Dictionary(grouping: tracks, by: { MusicProvider(rawValue: $0.platformSong?.source.rawValue ?? "netease") ?? .netease }).mapValues(\.count)
        let favorited = matched.count - favoriteFailures.count
        // 让当前页面的「我喜欢的音乐」与红心状态立刻反映刚写入的收藏。
        await AccountStore.shared.refreshLibrary(force: true)
        NowPlayingManager.shared.refreshLikeState()
        return Outcome(playlistTitle: playlist.title, preferredProvider: preferredProvider,
                       countsByProvider: counts, imported: matched.count,
                       favorited: favorited, favoriteFailures: favoriteFailures, missing: missing)
    }

    /// Adds one matched song to the favorites list of the platform it came
    /// from, using that platform's own saved account rather than the active one.
    private func favorite(_ target: AppleMusicFavoriteTarget) async throws {
        switch target.provider {
        case .netease:
            guard let id = target.neteaseTrackID, id > 0 else { return }
            let client = UnblockSessionPool.shared.neteaseClient()
            let data = try await client.eapi("/radio/like",
                ["alg": "itembased", "trackId": String(id), "like": "true", "time": "3"])
            struct CodeOnly: Decodable { let code: Int }
            let result = try client.decoded(CodeOnly.self, from: data)
            guard result.code == 200 else { throw ProviderRequestError.unknown("网易云返回 \(result.code)") }
        case .qq:
            guard let song = target.providerSong, let mid = song.qqMid else { return }
            try await UnblockSessionPool.shared.qqAPI().like(songID: song.id, songmid: mid, liked: true)
        case .kugou:
            guard let song = target.providerSong else { return }
            let api = UnblockSessionPool.shared.kugouAPI()
            let lists = try await api.userPlaylists()
            guard let liked = lists.first(where: { AppleMusicFavoriteMapping.isLikedListName($0.name) }) else {
                throw ProviderRequestError.unknown("未找到酷狗「我喜欢」歌单")
            }
            try await api.addSongs(listID: liked.id, songs: [song])
        case .qishui:
            guard let song = target.providerSong, let trackID = song.qishui?.trackID else { return }
            guard let api = UnblockSessionPool.shared.qishuiAPI() else {
                throw ProviderRequestError.unknown("汽水音乐登录已失效")
            }
            try await api.setLiked(trackID: trackID, liked: true)
        }
    }

    // MARK: - Matching

    private func match(_ song: AppleMusicPlaylistSong, on provider: MusicProvider) async -> MatchedSong? {
        let query = UnblockQuery(origin: provider, title: song.title,
                                 artists: song.artist.isEmpty ? [] : [song.artist],
                                 album: song.album, durationMS: song.durationMS)
        do {
            switch provider {
            case .netease:
                let client = UnblockSessionPool.shared.neteaseClient()
                let data = try await client.eapi("/cloudsearch/pc", [
                    "s": query.keyword, "type": NeteaseAPI.SearchType.songs.rawValue,
                    "limit": Self.searchLimit, "offset": 0, "total": true,
                ])
                let songs = try client.decoded(NeteaseAPI.SearchResponse.self, from: data).result?.songs ?? []
                let candidates = songs.map {
                    UnblockCandidate(title: $0.name, artist: $0.artistNames, album: $0.album.name,
                                     durationMS: $0.durationMS, payload: $0)
                }
                guard let best = pick(query, song: song, candidates: candidates) else { return nil }
                return MatchedSong(track: best, provider: .netease, providerSong: nil)
            case .qq:
                let songs = try await UnblockSessionPool.shared.qqAPI().searchSongs(keyword: query.keyword, limit: Self.searchLimit)
                return try await matchProviderSongs(song, query: query, songs: songs, provider: .qq)
            case .kugou:
                let songs = try await UnblockSessionPool.shared.kugouAPI().searchSongs(keyword: query.keyword, limit: Self.searchLimit)
                return try await matchProviderSongs(song, query: query, songs: songs, provider: .kugou)
            case .qishui:
                guard let api = UnblockSessionPool.shared.qishuiAPI() else { return nil }
                let page = try await api.search(keyword: query.keyword, type: .songs, limit: Self.searchLimit, offset: 0)
                return try await matchProviderSongs(song, query: query, songs: page.songs, provider: .qishui)
            }
        } catch {
            // A failed search counts as "not found", never as a fatal error.
            return nil
        }
    }

    private func matchProviderSongs(_ song: AppleMusicPlaylistSong, query: UnblockQuery,
                                    songs: [ProviderSong], provider: MusicProvider) async throws -> MatchedSong? {
        let candidates = songs.map {
            UnblockCandidate(title: $0.name, artist: $0.artists, album: $0.album,
                             durationMS: Int($0.duration * 1000), payload: $0)
        }
        guard let best = pick(query, song: song, candidates: candidates) else { return nil }
        guard let track = try PlatformMusicAPI.shared.tracks([best]).first else { return nil }
        return MatchedSong(track: track, provider: provider, providerSong: best)
    }

    /// Strict title + artist + duration match first. Only when the Apple page
    /// gave no artist at all does title + duration decide, so a wrong version
    /// never sneaks into the playlist on a known artist.
    private func pick<Payload>(_ query: UnblockQuery, song: AppleMusicPlaylistSong,
                               candidates: [UnblockCandidate<Payload>]) -> Payload? {
        if let best = AudioSourceTrackMatcher.best(query, in: candidates) { return best }
        guard song.artist.isEmpty else { return nil }
        let wanted = AudioSourceTrackMatcher.normalized(song.title)
        let wantedStripped = AudioSourceTrackMatcher.normalized(AudioSourceTrackMatcher.stripped(song.title))
        return candidates
            .filter {
                let title = AudioSourceTrackMatcher.normalized($0.title)
                let stripped = AudioSourceTrackMatcher.normalized(AudioSourceTrackMatcher.stripped($0.title))
                return title == wanted || stripped == wantedStripped
            }
            .filter { abs($0.durationMS - song.durationMS) <= AudioSourceTrackMatcher.maximumDurationDifferenceMS }
            .min { abs($0.durationMS - song.durationMS) < abs($1.durationMS - song.durationMS) }?.payload
    }
}
