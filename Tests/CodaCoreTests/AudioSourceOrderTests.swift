import Foundation
import Testing
@testable import CodaCore

@Suite("Unified audio source order tests")
struct AudioSourceOrderTests {
    private let customA = CustomJSSource(id: "a", name: "源 A", script: "")
    private let customB = CustomJSSource(id: "b", name: "源 B", script: "")

    @Test func migratesLegacyPriorityIntoExplicitOrder() {
        let builtIn = AudioSourceID.builtInCases.map(\.rawValue)
        let custom = [AudioSourceID.custom("a").rawValue, AudioSourceID.custom("b").rawValue]

        let customFirst = CustomJSSourceStore.normalizedOrder(
            stored: nil, customSources: [customA, customB], legacyPriority: .customFirst)
        #expect(customFirst == custom + builtIn)

        let builtInFirst = CustomJSSourceStore.normalizedOrder(
            stored: nil, customSources: [customA, customB], legacyPriority: .builtInFirst)
        #expect(builtInFirst == builtIn + custom)
    }

    @Test func mixesBuiltInAndCustomSourcesInUserOrder() {
        let stored = ["custom:a", "lxmusic", "custom:b", "pyncmd"]
        let order = CustomJSSourceStore.normalizedOrder(
            stored: stored, customSources: [customA, customB], legacyPriority: .builtInFirst)
        #expect(Array(order.prefix(4)) == stored)
        // 删除的自定义音源被剔除，缺失的内置音源补齐到末尾，且无重复。
        let removed = CustomJSSourceStore.normalizedOrder(
            stored: stored, customSources: [customA], legacyPriority: .builtInFirst)
        #expect(!removed.contains("custom:b"))
        #expect(Set(removed).count == removed.count)
        for id in AudioSourceID.builtInCases.map(\.rawValue) {
            #expect(removed.contains(id))
        }
    }

    @Test func queryKeepsOriginalPlatformSongID() {
        let netease = UnblockQuery(origin: .netease, title: "晴天", artists: ["周杰伦"],
                                   album: "", durationMS: 269_000, neteaseID: 28823037)
        #expect(netease.primaryID == "28823037")
        let qq = UnblockQuery(origin: .qq, title: "晴天", artists: ["周杰伦"],
                              album: "", durationMS: 269_000, platformID: "001abc")
        #expect(qq.primaryID == "001abc")
        let kugou = UnblockQuery(origin: .kugou, title: "晴天", artists: ["周杰伦"],
                                 album: "", durationMS: 269_000, platformID: "A1B2C3D4")
        #expect(kugou.primaryID == "A1B2C3D4")
    }

    @MainActor
    @Test func attemptTrackerIgnoresStaleTokens() {
        let tracker = AudioSourceAttemptTracker.shared
        let old = tracker.begin()
        let current = tracker.begin()
        tracker.attempt(.lxMusic, token: old)
        #expect(tracker.currentName != "正在尝试 洛雪音源")
        tracker.attempt(.custom("a"), token: current)
        #expect(tracker.currentName?.contains("源 A") == true)
        tracker.end(token: old)
        #expect(tracker.isAttempting)
        tracker.end(token: current)
        #expect(!tracker.isAttempting)
        #expect(tracker.currentName == nil)
    }

    @MainActor
    @Test func attemptTrackerShowsEveryParallelSource() {
        let tracker = AudioSourceAttemptTracker.shared
        let token = tracker.begin()
        tracker.attempt([.lxMusic, .pyncmd], token: token)
        #expect(tracker.currentName?.contains("洛雪解析") == true)
        #expect(tracker.currentName?.contains("pyncmd 镜像") == true)
        tracker.end(token: token)
    }
}
