import Foundation
import os.log

/// Finds a full-length stream for a track its own platform will not play.
/// 所有内置音源与用户导入的 JS 音源按「设置 → 音源顺序」中的统一顺序严格依次尝试；
/// 一个音源失败或返回的 CDN 链接失效时，立即换下一个，全部试完才报告播放失败。
enum UnblockResolver {
    enum Purpose {
        case playback
        /// Prefetch skips Qishui, which downloads the whole file up front.
        case prefetch
    }

    struct Resolution {
        let source: ResolvedAudioSource?
        /// Sources that were tried and failed, plus the one returned.
        let attemptedSources: Set<AudioSourceID>
    }

    static let sourceTimeout: TimeInterval = 14
    /// The LX Music parsing services can be slower than the platform APIs and
    /// may retry one transient gateway failure internally.
    static let lxMusicTimeout: TimeInterval = 20
    /// 自定义 JS 脚本需在本地执行并发起多次网络请求，给足超时避免误判失败。
    static let customTimeout: TimeInterval = 24
    /// Generous enough that a slow first source never consumes the budget for
    /// the remaining sources; playback still starts as soon as one succeeds.
    static let totalTimeout: TimeInterval = 180
    /// Qishui needs time to fetch and decrypt.
    static let qishuiTimeout: TimeInterval = 24

    private static let log = Logger(subsystem: "wow.caicai.coda", category: "audio-source")
    private static let builtInSources: [AudioSourceID: any UnblockSource] = [
        .pyncmd: PyncmdUnblockSource(),
        .lxMusic: LXMusicUnblockSource(),
        .netease: NeteaseUnblockSource(),
        .qq: QQUnblockSource(),
        .kugou: KugouUnblockSource(),
        .qishui: QishuiUnblockSource(),
    ]

    static func resolve(
        _ track: Track,
        quality: AudioQuality,
        excluding excluded: Set<AudioSourceID> = [],
        purpose: Purpose = .playback,
        onAttempt: ((AudioSourceID) -> Void)? = nil
    ) async -> Resolution {
        let query = UnblockQuery(track: track)
        let origin = AudioSourceID(platform: query.origin)
        let snapshot = CustomJSSourceStore.snapshot()
        let customByID: [AudioSourceID: CustomJSSourceAdapter] = Dictionary(
            uniqueKeysWithValues: snapshot.sources.map { entry in
                let id = AudioSourceID.custom(entry.id)
                return (id, CustomJSSourceAdapter(id: id, entry: entry))
            }
        )
        // 严格按用户设置的统一顺序尝试，不再把镜像/自定义强行提到最前。
        let candidates: [any UnblockSource] = snapshot.order.compactMap { raw -> (any UnblockSource)? in
            guard let id = AudioSourceID(rawValue: raw) else { return nil }
            if case .custom = id {
                guard let adapter = customByID[id], adapter.entry.enabled else { return nil }
                return adapter
            }
            return builtInSources[id]
        }
        let usable = candidates.filter {
            $0.id != origin
                && !excluded.contains($0.id)
                && (purpose == .playback || $0.id != .qishui)
        }

        var attempted = Set<AudioSourceID>()
        guard !usable.isEmpty else { return Resolution(source: nil, attemptedSources: attempted) }
        let (winner, failed) = await race(usable, query: query, quality: quality, onAttempt: onAttempt)
        attempted.formUnion(failed)
        if let winner {
            attempted.insert(winner.id)
            return Resolution(source: winner, attemptedSources: attempted)
        }
        return Resolution(source: nil, attemptedSources: attempted)
    }

    /// The tiers the source serving a gray track offers, for the quality menu.
    static func qualityOptions(for track: Track, source id: AudioSourceID) async -> [AudioQualityOption] {
        let source: (any UnblockSource)?
        switch id {
        case .custom(let scriptID):
            source = CustomJSSourceStore.snapshot().sources.first(where: { $0.id == scriptID })
                .map { CustomJSSourceAdapter(id: id, entry: $0) }
        default:
            source = builtInSources[id]
        }
        guard let source else { return [] }
        let options = (try? await source.qualityOptions(UnblockQuery(track: track))) ?? []
        return AudioQualityOption.unified(options)
    }

    private static func timeout(for id: AudioSourceID) -> TimeInterval {
        switch id {
        case .lxMusic: return lxMusicTimeout
        case .qishui: return qishuiTimeout
        case .custom: return customTimeout
        default: return sourceTimeout
        }
    }

    /// Try sources strictly in the user's priority order. A slow or temporarily
    /// failing source is never preempted by a lower-priority one, and a URL the
    /// CDN rejects is skipped before the playback engine ever sees it.
    private static func race(
        _ sources: [any UnblockSource],
        query: UnblockQuery,
        quality: AudioQuality,
        onAttempt: ((AudioSourceID) -> Void)?
    ) async -> (ResolvedAudioSource?, Set<AudioSourceID>) {
        var failed = Set<AudioSourceID>()
        let budget = sources.reduce(0.0) { $0 + timeout(for: $1.id) }
        let deadline = Date().addingTimeInterval(max(totalTimeout, budget + 15))
        for source in sources {
            guard !Task.isCancelled, Date() < deadline else { break }
            onAttempt?(source.id)
            let timeout = Self.timeout(for: source.id)
            guard let stream = await attempt(source, query: query, quality: quality, timeout: timeout),
                  await isPlayable(stream.url) else {
                failed.insert(source.id)
                continue
            }
            return (ResolvedAudioSource(id: source.id, url: stream.url, quality: stream.quality,
                                        bitrate: stream.bitrate, title: stream.title), failed)
        }
        return (nil, failed)
    }

    /// A HEAD probe only rejects links that are definitively gone (404/410).
    /// Many CDNs reject a bare HEAD with 403 because the real playback request
    /// carries Referer/Cookie headers, so treating 403 as dead threw away
    /// working streams. 405/501, timeouts and transport errors all fall
    /// through to the playback engine's own fallback.
    private static func isPlayable(_ url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 3
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return true }
            return !isDefinitelyDeadProbeStatus(http.statusCode)
        } catch {
            return true
        }
    }

    static func isDefinitelyDeadProbeStatus(_ status: Int) -> Bool {
        status == 404 || status == 410
    }

    /// One source's answer; failures are logged and read as "no stream".
    private static func attempt(
        _ source: any UnblockSource,
        query: UnblockQuery,
        quality: AudioQuality,
        timeout: TimeInterval
    ) async -> UnblockStream? {
        if await UnblockFailureMemory.shared.remembersMiss(source.id, query) { return nil }
        do {
            let stream = try await withTimeout(timeout) { try await source.resolve(query, quality: quality) }
            if stream == nil, !Task.isCancelled {
                await UnblockFailureMemory.shared.rememberMiss(source.id, query)
            }
            return stream
        } catch {
            if !Task.isCancelled {
                log.error("source=\(source.id.rawValue, privacy: .public) operation=resolve error=\(error.localizedDescription, privacy: .public)")
            }
            return nil
        }
    }

    private struct TimeoutError: LocalizedError {
        var errorDescription: String? { "Audio-source lookup timed out" }
    }

    private static func withTimeout<T>(
        _ seconds: TimeInterval,
        _ operation: @escaping @Sendable () async throws -> T?
    ) async throws -> T? {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TimeoutError()
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { return nil }
            return result
        }
    }
}

/// Remembers, for a short while, that a platform has no copy of a song, so
/// skipping back and forth does not search every platform again.
actor UnblockFailureMemory {
    static let shared = UnblockFailureMemory()
    /// Short enough that a transient gateway miss doesn't lock a platform
    /// out while a retry could still succeed.
    static let lifetime: TimeInterval = 8

    private struct Key: Hashable {
        let source: AudioSourceID
        let query: UnblockQuery
    }

    private var misses: [Key: Date] = [:]

    func remembersMiss(_ source: AudioSourceID, _ query: UnblockQuery) -> Bool {
        let key = Key(source: source, query: query)
        guard let expiry = misses[key] else { return false }
        if expiry > Date() { return true }
        misses[key] = nil
        return false
    }

    func rememberMiss(_ source: AudioSourceID, _ query: UnblockQuery) {
        if case .custom = source { return }
        guard source != .lxMusic, source != .pyncmd else { return }
        let now = Date()
        if misses.count > 500 { misses = misses.filter { $0.value > now } }
        misses[Key(source: source, query: query)] = now.addingTimeInterval(Self.lifetime)
    }

    func removeAll() {
        misses.removeAll()
    }
}
