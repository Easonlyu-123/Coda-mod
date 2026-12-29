import SwiftUI
#if os(iOS)
import AVFoundation
import Speech
import UIKit

/// 长按搜索圆球触发的语音搜歌：识别中文语音，把结果交给系统搜索框并可选自动播放。
@MainActor
final class VoiceSearchController: ObservableObject {
    @Published private(set) var isPanelVisible = false
    @Published private(set) var isListening = false
    @Published private(set) var transcript = ""
    @Published private(set) var statusMessage = ""
    @Published private(set) var audioLevel: CGFloat = 0
    /// 新 Siri 液态玻璃球的状态，驱动 .siriGlass 修饰器。
    @Published var siriState: SiriGlassState = .idle
    /// 把同一个麦克风缓冲区送给 Siri 液态玻璃球，驱动红绿声波。
    let voiceFeed = SiriGlassAudio.Feed()

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var onFinish: ((String) -> Void)?

    /// 去掉「播放」「搜一下」等口语前缀，保留真正的搜索词。
    static func cleanQuery(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = [
            "帮我播放", "给我播放", "播放一下", "放一首", "放个", "播放",
            "帮我搜一下", "帮我搜", "搜一下", "搜索一下", "搜索", "查一下", "找一下"
        ]
        for prefix in prefixes where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "，。！？,."))
    }

    static func isPlayCommand(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["播放", "放一首", "放个", "帮我播放", "给我播放"].contains { text.hasPrefix($0) }
    }

    func start(onFinish: @escaping (String) -> Void) {
        guard !isPanelVisible else { return }
        self.onFinish = onFinish
        transcript = ""
        statusMessage = "正在聆听…"
        isPanelVisible = true
        siriState = .listening

        guard recognizer?.isAvailable == true else {
            statusMessage = "当前设备暂不支持语音识别"
            return
        }
        SFSpeechRecognizer.requestAuthorization { [weak self] auth in
            Task { @MainActor in
                guard let self, self.isPanelVisible else { return }
                guard auth == .authorized else {
                    self.statusMessage = "请在「设置」中允许语音识别"
                    return
                }
                self.beginRecording()
            }
        }
    }

    func stop(commit: Bool) {
        let wasVisible = isPanelVisible
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        isListening = false
        isPanelVisible = false
        audioLevel = 0
        siriState = .idle

        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let handler = onFinish
        onFinish = nil
        if commit && wasVisible && !text.isEmpty {
            handler?(text)
        }
    }

    private func beginRecording() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            recognitionRequest = request

            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                request.append(buffer)
                self?.voiceFeed.send(buffer)
                guard let self else { return }
                let level = Self.rmsLevel(buffer)
                Task { @MainActor in
                    // 快起慢落，让波形跟真实人声起伏而不是匀速摆动。
                    self.audioLevel = min(1, max(level, self.audioLevel * 0.78))
                }
            }
            audioEngine.prepare()
            try audioEngine.start()
            isListening = true

            recognitionTask = recognizer?.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor in
                    guard let self, self.isPanelVisible else { return }
                    if let result {
                        self.transcript = result.bestTranscription.formattedString
                        self.statusMessage = result.isFinal ? "已识别" : "正在聆听…"
                        if result.isFinal {
                            self.stop(commit: true)
                        }
                    } else if error != nil {
                        self.statusMessage = self.transcript.isEmpty ? "没有听清，请再试一次" : "已识别"
                        self.stop(commit: !self.transcript.isEmpty)
                    }
                }
            }
        } catch {
            statusMessage = "无法启动麦克风，请检查权限"
            stop(commit: false)
        }
    }

    /// 计算麦克风缓冲区的 RMS 电平并归一化到 0...1，用于驱动 Siri 波形。
    private static func rmsLevel(_ buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let channelData = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        let samples = channelData[0]
        var sum: Float = 0
        for i in 0..<count {
            let sample = samples[i]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(count))
        return CGFloat(min(1, max(0, (rms - 0.004) * 9)))
    }
}

/// 把长按手势装到 window 上而不是覆盖视图：不会拦截系统搜索圆球的普通点击，
/// 只有按住超过 0.4 秒才触发语音面板。
struct VoiceSearchLongPressInjector: UIViewRepresentable {
    let onPressStart: () -> Void
    let onPressEnd: () -> Void
    /// 语音搜歌后搜索框处于隐藏态，此时短按搜索圆球需要重新唤起输入框。
    let onSearchTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPressStart: onPressStart, onPressEnd: onPressEnd, onSearchTap: onSearchTap)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        DispatchQueue.main.async {
            guard let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap({ $0.windows })
                .first(where: { $0.isKeyWindow }) else { return }
            let gesture = UILongPressGestureRecognizer(
                target: context.coordinator,
                action: #selector(Coordinator.handle(_:))
            )
            gesture.minimumPressDuration = 0.4
            gesture.cancelsTouchesInView = false
            gesture.delaysTouchesBegan = false
            gesture.delegate = context.coordinator
            window.addGestureRecognizer(gesture)
            let tap = UITapGestureRecognizer(
                target: context.coordinator,
                action: #selector(Coordinator.handleTap(_:))
            )
            tap.cancelsTouchesInView = false
            tap.delegate = context.coordinator
            window.addGestureRecognizer(tap)
            context.coordinator.installedTap = tap
            context.coordinator.installedGesture = gesture
            context.coordinator.installedWindow = window
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onPressStart = onPressStart
        context.coordinator.onPressEnd = onPressEnd
        context.coordinator.onSearchTap = onSearchTap
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        if let gesture = coordinator.installedGesture {
            coordinator.installedWindow?.removeGestureRecognizer(gesture)
        }
        if let tap = coordinator.installedTap {
            coordinator.installedWindow?.removeGestureRecognizer(tap)
        }
        coordinator.installedTap = nil
        coordinator.installedGesture = nil
        coordinator.installedWindow = nil
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onPressStart: () -> Void
        var onPressEnd: () -> Void
        var onSearchTap: () -> Void
        weak var installedWindow: UIWindow?
        weak var installedGesture: UILongPressGestureRecognizer?
        weak var installedTap: UITapGestureRecognizer?

        init(onPressStart: @escaping () -> Void, onPressEnd: @escaping () -> Void, onSearchTap: @escaping () -> Void) {
            self.onPressStart = onPressStart
            self.onPressEnd = onPressEnd
            self.onSearchTap = onSearchTap
        }

        @objc func handle(_ gesture: UILongPressGestureRecognizer) {
            guard let window = installedWindow else { return }
            let point = gesture.location(in: window)
            guard Self.isSearchButtonArea(point, in: window) else { return }
            switch gesture.state {
            case .began: onPressStart()
            case .ended, .cancelled: onPressEnd()
            default: break
            }
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let window = installedWindow else { return }
            let point = gesture.location(in: window)
            guard Self.isSearchButtonArea(point, in: window) else { return }
            onSearchTap()
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool { true }

        private static func isSearchButtonArea(_ point: CGPoint, in window: UIWindow) -> Bool {
            let width = window.bounds.width
            let height = window.bounds.height
            let bottom = window.safeAreaInsets.bottom
            let centerY = height - bottom - 30
            // 收起态：最右侧独立搜索圆球
            let trailing = CGPoint(x: width - 34, y: centerY)
            if hypot(point.x - trailing.x, point.y - trailing.y) <= 32 { return true }
            // 展开态：三键 Dock 中最右的「搜索」
            let expanded = CGPoint(x: width - width / 6, y: centerY)
            return hypot(point.x - expanded.x, point.y - expanded.y) <= 32
        }
    }
}
#endif
