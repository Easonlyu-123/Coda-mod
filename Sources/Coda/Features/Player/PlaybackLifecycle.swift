import SwiftUI
#if os(iOS)
import UIKit
#endif

struct PlaybackLifecycle: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @StateObject private var player = PlayerService.shared
    #endif

    func body(content: Content) -> some View {
        content
            .task { await SyncService.shared.start() }
            #if os(macOS)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { PlayerService.shared.refreshPlaybackPresentation() }
                PlayerService.shared.checkpointPlayback()
                Task { await SyncService.shared.setForeground(phase == .active) }
            }
            #else
            .onChange(of: scenePhase) { phase in
                if phase == .active { PlayerService.shared.refreshPlaybackPresentation() }
                PlayerService.shared.checkpointPlayback()
                Task { await SyncService.shared.setForeground(phase == .active) }
                updateIdleTimer()
            }
            .onChange(of: player.isPlaying) { _ in updateIdleTimer() }
            .onAppear { updateIdleTimer() }
            #endif
    }

    #if os(iOS)
    /// Keep the display awake while music is playing (including on the
    /// full-screen player / lyrics page), matching Apple Music. Pausing or
    /// leaving the app restores the system auto-lock. No permission required.
    @MainActor private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled =
            scenePhase == .active && player.isPlaying
    }
    #endif
}
