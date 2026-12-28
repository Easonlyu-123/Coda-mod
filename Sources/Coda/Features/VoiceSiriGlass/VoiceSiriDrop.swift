#if os(iOS)
import SwiftUI

/// 长按搜索键时从灵动岛原位倾倒出的新 Siri 液态玻璃球。
/// 视觉核心移植自 [haplollc/SiriGlass](https://github.com/haplollc/SiriGlass)（MIT，Haplo LLC），
/// 本仓库定制了「初始略窄于灵动岛、随识别文字平滑变长、球内显示文字」。
@available(iOS 17.0, *)
struct VoiceSiriDrop: View {
    @ObservedObject var controller: VoiceSearchController
    let audio: SiriGlassAudio

    @State private var state: SiriGlassState = .idle

    var body: some View {
        GeometryReader { geo in
            let maxHalfWidth = min(geo.size.width / 2 - 12, 190)
            DropView(
                placement: .island,
                binding: $state,
                fixed: state,
                audio: audio,
                transcript: controller.transcript,
                targetHalfWidth: Self.halfWidth(for: controller.transcript, max: maxHalfWidth)
            )
        }
        .allowsHitTesting(false)
        .onChange(of: controller.isPanelVisible) { visible in
            state = visible ? .listening : .idle
        }
    }

    /// 未出文字时保持比灵动岛略窄；出现文字后按字数平滑变长。
    static func halfWidth(for text: String, max maxHalfWidth: Double) -> Double {
        let count = text.trimmingCharacters(in: .whitespacesAndNewlines).count
        guard count > 0 else { return DropGeometry.halfWidth }
        let grown = DropGeometry.halfWidth + Double(count - 1) * 7.5
        return min(max(DropGeometry.halfWidth, grown), maxHalfWidth)
    }
}
#endif
