import Foundation
import os.log

/// Finds a full-length stream for a track its own platform will not play.
/// 所有内置音源与用户导入的 JS 音源按「设置 → 音源顺序」中的统一顺序分组尝试；
/// 每组内的音源并行解析，谁先成功就用谁，本组全失败再进入下一组。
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

    /// 单个音源（含解析与直链探活）的超时由「设置 → 音源尝试」自定义，默认 10 秒；
    /// 一轮全部失败后由上层清失败记忆从头再来，应对网络抖动。
    @MainActor static var sourceTimeout: TimeInterval {
        TimeInterval(min(30, max(3, SettingsManager.shared.sourceAttemptSeconds)))
    }
    /// 同时并行尝试的音源个数，默认 2 个；按用户顺序每 N 个一组。
    @MainActor static var parallelCount: Int {
        min(4, max(1, SettingsManager.shared.parallelSources))
    }
    static let totalTimeout: TimeInterval = 180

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
        onAttempt: (([AudioSourceID]) -> Void)? = nil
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
        let (timeout, groupSize) = await MainActor.run { (sourceTimeout, parallelCount) }
        let (winner, failed) = await race(usable, query: query, quality: quality,
                                          timeout: timeout, groupSize: groupSize,
                                          onAttempt: onAttempt)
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

    /// Try sources in the user's priority order, N at a time. Each source gets
    /// the configured hard budget covering both lookup and URL validation; a
    /// slow source is never allowed to stall the round.
    private static func race(
        _ sources: [any UnblockSource],
        query: UnblockQuery,
        quality: AudioQuality,
        timeout: TimeInterval,
        groupSize: Int,
        onAttempt: (([AudioSourceID]) -> Void)?
    ) async -> (ResolvedAudioSource?, Set<AudioSourceID>) {
        var failed = Set<AudioSourceID>()
        let batches = (sources.count + groupSize - 1) / groupSize
        let deadline = Date().addingTimeInterval(max(totalTimeout, Double(batches) * timeout + 15))
        var index = 0
        while index < sources.count {
            guard !Task.isCancelled, Date() < deadline else { break }
            let batch = Array(sources[index..<min(index + groupSize, sources.count)])
            index += batch.count
            onAttempt?(batch.map(\.id))
            if let winner = await raceBatch(batch, query: query, quality: quality, timeout: timeout) {
                return (winner, failed)
            }
            failed.formUnion(batch.map(\.id))
        }
        return (nil, failed)
    }

    /// 同组音源并行解析与探活，先成功者胜出并立即取消其余任务。
    private static func raceBatch(
        _ batch: [any UnblockSource],
        query: UnblockQuery,
        quality: AudioQuality,
        timeout: TimeInterval
    ) async -> ResolvedAudioSource? {
        await withTaskGroup(of: ResolvedAudioSource?.self) { group in
            for source in batch {
                group.addTask {
                    try? await withTimeout(timeout) { () -> ResolvedAudioSource? in
                        guard let stream = await attempt(source, query: query, quality: quality),
                              await isPlayable(stream.url) else { return nil }
                        return ResolvedAudioSource(id: source.id, url: stream.url, quality: stream.quality,
                                                   bitrate: stream.bitrate, title: stream.title)
                    }
                }
            }
            defer { group.cancelAll() }
            while let result = await group.next() {
                if let winner = result { return winner }
            }
            return nil
        }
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
        quality: AudioQuality
    ) async -> UnblockStream? {
        if await UnblockFailureMemory.shared.remembersMiss(source.id, query) { return nil }
        do {
            let stream = try await source.resolve(query, quality: quality)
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
