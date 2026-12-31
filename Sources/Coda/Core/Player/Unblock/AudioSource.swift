import Foundation

/// Where a gray track's replacement audio can come from: the pyncmd mirror of
/// NetEase, the LX Music parsing services, or one of the app's own platforms
/// other than the track's own.
enum AudioSourceID: Hashable, Sendable {
    case pyncmd
    case lxMusic
    case netease
    case qq
    case kugou
    case qishui
    /// 用户导入的洛雪格式 JS 自定义音源，关联值为 CustomJSSource.id。
    case custom(String)

    static let builtInCases: [AudioSourceID] = [.pyncmd, .lxMusic, .netease, .qq, .kugou, .qishui]

    var rawValue: String {
        switch self {
        case .pyncmd: return "pyncmd"
        case .lxMusic: return "lxmusic"
        case .netease: return "netease"
        case .qq: return "qq"
        case .kugou: return "kugou"
        case .qishui: return "qishui"
        case .custom(let id): return "custom:\(id)"
        }
    }

    init?(rawValue: String) {
        switch rawValue {
        case "pyncmd": self = .pyncmd
        case "lxmusic": self = .lxMusic
        case "netease": self = .netease
        case "qq": self = .qq
        case "kugou": self = .kugou
        case "qishui": self = .qishui
        default:
            guard rawValue.hasPrefix("custom:") else { return nil }
            self = .custom(String(rawValue.dropFirst("custom:".count)))
        }
    }

    init(platform: MusicProvider) {
        switch platform {
        case .netease: self = .netease
        case .qq: self = .qq
        case .kugou: self = .kugou
        case .qishui: self = .qishui
        }
    }

    var platform: MusicProvider? {
        switch self {
        case .pyncmd, .lxMusic, .custom: return nil
        case .netease: return .netease
        case .qq: return .qq
        case .kugou: return .kugou
        case .qishui: return .qishui
        }
    }

    var displayName: String {
        switch self {
        case .pyncmd: return "pyncmd"
        case .lxMusic: return "洛雪音源"
        case .custom(let id):
            if let data = UserDefaults.standard.data(forKey: CustomJSSourceStore.sourcesKey),
               let list = try? JSONDecoder().decode([CustomJSSource].self, from: data),
               let found = list.first(where: { $0.id == id }) { return found.name }
            return "自定义音源"
        default: return platform?.name ?? rawValue
        }
    }

    /// 设置页统一排序列表中的类型标记。
    var isCustom: Bool {
        if case .custom = self { return true }
        return false
    }

    /// Mirrors and parsing services: no account, tried before the platforms.
    var isMirror: Bool { platform == nil }
}

extension AudioSourceID: CaseIterable {
    /// 只列出软件自带音源；自定义音源由用户数据动态提供。
    static var allCases: [AudioSourceID] { builtInCases }
}

/// 把用户导入的 JS 脚本适配成统一音源协议。
struct CustomJSSourceAdapter: UnblockSource {
    let id: AudioSourceID
    let entry: CustomJSSource

    func isAvailable() async -> Bool { entry.enabled }
    func isSignedIn() async -> Bool { false }

    func resolve(_ query: UnblockQuery, quality: AudioQuality) async throws -> UnblockStream? {
        guard let string = await CustomJSSourceRuntime.shared.resolveURL(
            scriptID: entry.id, script: entry.script, query: query, quality: quality
        ), let url = URL(string: string) else { return nil }
        return UnblockStream(url: url, quality: nil)
    }

    func qualityOptions(_ query: UnblockQuery) async throws -> [AudioQualityOption] { [] }
}

/// A playable stream and the tier it actually serves, when known.
struct UnblockStream: Sendable, Equatable {
    let url: URL
    let quality: AudioQuality?
    /// Bits per second, when the source reports it.
    var bitrate: Int? = nil
    /// The unified quality title, with the reported or estimated bitrate.
    var title: String? = nil
}

struct ResolvedAudioSource: Sendable {
    let id: AudioSourceID
    let url: URL
    let quality: AudioQuality?
    /// Bits per second, when the source reports it.
    let bitrate: Int?
    /// The unified quality title, with the reported or estimated bitrate.
    let title: String?

    var displayName: String { id.displayName }
}

/// The platform-neutral description of the song being looked for.
struct UnblockQuery: Sendable, Hashable {
    let origin: MusicProvider
    let title: String
    let artists: [String]
    let album: String
    let durationMS: Int
    /// The NetEase song ID when the track itself comes from NetEase.
    let neteaseID: Int?
    /// 原平台歌曲标识（网易数字 ID / QQ songmid / 酷狗 hash / 汽水 trackID）。
    /// 洛雪格式 JS 音源依赖该字段生成签名与取链，不能用歌名模糊匹配代替。
    let platformID: String?
    /// QQ 音乐 media_mid（部分洛雪音源取链需要）。
    let qqMediaMid: String?

    init(track: Track) {
        let song = track.platformSong
        let platform = song.map { MusicProvider(rawValue: $0.source.rawValue) ?? .netease } ?? .netease
        origin = platform
        title = track.name
        artists = track.artists.map(\.name).filter { !$0.isEmpty }
        album = track.album.name
        durationMS = track.durationMS
        neteaseID = platform == .netease && track.id > 0 ? track.id : nil
        if let song {
            switch song.source {
            case .netease: platformID = song.id > 0 ? String(song.id) : nil
            case .qq: platformID = song.qqMid ?? (song.id > 0 ? String(song.id) : nil)
            case .kugou: platformID = song.kugouHash ?? song.kugouAlbumAudioId
            case .qishui: platformID = song.qishui?.trackID
            }
            qqMediaMid = song.qqMediaMid
        } else {
            platformID = track.id > 0 ? String(track.id) : nil
            qqMediaMid = nil
        }
    }

    init(origin: MusicProvider, title: String, artists: [String], album: String, durationMS: Int,
         neteaseID: Int? = nil, platformID: String? = nil, qqMediaMid: String? = nil) {
        self.origin = origin
        self.title = title
        self.artists = artists
        self.album = album
        self.durationMS = durationMS
        self.neteaseID = neteaseID
        self.platformID = platformID ?? neteaseID.map(String.init)
        self.qqMediaMid = qqMediaMid
    }

    /// 洛雪 `musicInfo` 的主 ID：优先原平台 songmid/hash，再回退网易 ID。
    var primaryID: String? {
        if let platformID, !platformID.isEmpty { return platformID }
        return neteaseID.map(String.init)
    }

    var keyword: String {
        "\(title) \(artists.first ?? "")".trimmingCharacters(in: .whitespaces)
    }
}

/// One search hit on another platform, reduced to what matching needs.
struct UnblockCandidate<Payload> {
    let title: String
    let artist: String
    let album: String
    let durationMS: Int
    let payload: Payload
}

protocol UnblockSource: Sendable {
    var id: AudioSourceID { get }
    /// Whether the source can be tried at all right now (e.g. has an account).
    func isAvailable() async -> Bool
    /// Whether a signed-in account backs this source; signed-in sources go first.
    func isSignedIn() async -> Bool
    /// A full-length stream of the same recording, or nil when there is none.
    func resolve(_ query: UnblockQuery, quality: AudioQuality) async throws -> UnblockStream?
    /// Every tier this source serves for the recording, titled like the platform menus.
    func qualityOptions(_ query: UnblockQuery) async throws -> [AudioQualityOption]
}

enum AudioSourceProviderError: LocalizedError {
    case invalidResponse
    case invalidURL
    case missingBitrate
    case missingStreamURL

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "Invalid audio-source response"
        case .invalidURL: return "Invalid audio-source URL"
        case .missingBitrate: return "Audio-source response has no bitrate"
        case .missingStreamURL: return "Audio-source response has no stream URL"
        }
    }
}
