import Foundation
import os.log

/// Finds a full-length stream for a track its own platform will not play:
/// the LX Music parsing services first, then the pyncmd mirror and the other
/// platforms (signed-in ones first), with Qishui last. Sources are tried
/// strictly in that order, and a URL the CDN rejects is skipped, so a
/// playback error is reported only after every source has been tried.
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
    /// Generous enough that a slow first source never consumes the budget for
    /// the remaining sources; playback still starts as soon as one succeeds.
    static let totalTimeout: TimeInterval = 120
    /// Qishui runs after the others and needs time to fetch and decrypt.
    static let qishuiTimeout: TimeInterval = 24

    private static let log = Logger(subsystem: "wow.caicai.coda", category: "audio-source")
    private static let parallelSources: [any UnblockSource] = [
        LXMusicUnblockSource(), PyncmdUnblockSource(), NeteaseUnblockSource(), QQUnblockSource(), KugouUnblockSource(),
    ]
    private static let lastSource: any UnblockSource = QishuiUnblockSource()

    static func resolve(
        _ track: Track,
        quality: AudioQuality,
        excluding excluded: Set<AudioSourceID> = [],
        purpose: Purpose = .playback
    ) async -> Resolution {
        let query = UnblockQuery(track: track)
        let origin = AudioSourceID(platform: query.origin)
        let snapshot = CustomJSSourceStore.snapshot()
        let customSources: [any UnblockSource] = snapshot.sources
            .filter(\.enabled)
            .map { CustomJSSourceAdapter(id: .custom($0.id), entry: $0) }
        // 优先级决定自定义音源是在内置镜像（洛雪 / pyncmd）之前还是之后尝试；
        // 多个自定义音源之间始终按用户设置的列表顺序依次尝试。
        let candidates: [any UnblockSource] = snapshot.priority == .customFirst
            ? customSources + parallelSources
            : parallelSources + customSources
        let usable = candidates.filter { $0.id != origin && !excluded.contains($0.id) }
        let ordered = await order(usable)

        var attempted = Set<AudioSourceID>()
        if !ordered.isEmpty {
            let (winner, failed) = await race(ordered, query: query, quality: quality)
            attempted.formUnion(failed)
            if let winner {
                attempted.insert(winner.id)
                return Resolution(source: winner, attemptedSources: attempted)
            }
        }

        guard purpose == .playback, lastSource.id != origin, !excluded.contains(lastSource.id),
              !Task.isCancelled, await lastSource.isAvailable()
        else { return Resolution(source: nil, attemptedSources: attempted) }
        attempted.insert(lastSource.id)
        let stream = await attempt(lastSource, query: query, quality: quality, timeout: qishuiTimeout)
        return Resolution(source: stream.map { ResolvedAudioSource(id: lastSource.id, url: $0.url, quality: $0.quality, bitrate: $0.bitrate, title: $0.title) },
                          attemptedSources: attempted)
    }

    /// The tiers the source serving a gray track offers, for the quality menu.
    static func qualityOptions(for track: Track, source id: AudioSourceID) async -> [AudioQualityOption] {
        let source: (any UnblockSource)?
        switch id {
        case .custom(let scriptID):
            source = CustomJSSourceStore.snapshot().sources.first(where: { $0.id == scriptID })
                .map { CustomJSSourceAdapter(id: id, entry: $0) }
        default:
            source = (parallelSources + [lastSource]).first(where: { $0.id == id })
        }
        guard let source else { return [] }
        let options = (try? await source.qualityOptions(UnblockQuery(track: track))) ?? []
        return AudioQualityOption.unified(options)
    }

    /// Mirrors (including custom JS sources) first, in listed order; then
    /// platforms with a saved account before anonymous ones.
    private static func order(_ sources: [any UnblockSource]) async -> [any UnblockSource] {
        var signedIn: [any UnblockSource] = []
        var anonymous: [any UnblockSource] = []
        var mirrors: [any UnblockSource] = []
        for source in sources {
            if source.id.isMirror || isCustom(source.id) {
                mirrors.append(source)
                continue
            }
            if await source.isSignedIn() { signedIn.append(source) } else { anonymous.append(source) }
        }
        return mirrors + signedIn + anonymous
    }

    private static func isCustom(_ id: AudioSourceID) -> Bool {
        if case .custom = id { return true }
        return false
    }

    /// Try sources strictly in priority order. Unlike a parallel race, a
    /// slow or temporarily failing LX Music service is never preempted by a
    /// lower-priority source, and a URL the CDN rejects is skipped before
    /// the playback engine ever sees it.
    private static func race(
        _ sources: [any UnblockSource],
        query: UnblockQuery,
        quality: AudioQuality
    ) async -> (ResolvedAudioSource?, Set<AudioSourceID>) {
        var failed = Set<AudioSourceID>()
        let deadline = Date().addingTimeInterval(max(totalTimeout, Double(sources.count + 1) * 12))
        for source in sources {
            guard !Task.isCancelled, Date() < deadline else { break }
            let timeout = source.id == .lxMusic ? lxMusicTimeout : sourceTimeout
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
/// skipping back and forth does not search every platform again. The LX Music
/// and pyncmd mirrors are never remembered: their misses are usually transient
/// rate limits or timeouts, and they must stay first in line on every try.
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
