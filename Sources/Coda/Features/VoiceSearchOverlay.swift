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
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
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
}

/// 把长按手势装到 window 上而不是覆盖视图：不会拦截系统搜索圆球的普通点击，
/// 只有按住超过 0.4 秒才触发语音面板。
struct VoiceSearchLongPressInjector: UIViewRepresentable {
    let onPressStart: () -> Void
    let onPressEnd: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPressStart: onPressStart, onPressEnd: onPressEnd)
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
            context.coordinator.installedGesture = gesture
            context.coordinator.installedWindow = window
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onPressStart = onPressStart
        context.coordinator.onPressEnd = onPressEnd
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        if let gesture = coordinator.installedGesture {
            coordinator.installedWindow?.removeGestureRecognizer(gesture)
        }
        coordinator.installedGesture = nil
        coordinator.installedWindow = nil
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onPressStart: () -> Void
        var onPressEnd: () -> Void
        weak var installedWindow: UIWindow?
        weak var installedGesture: UILongPressGestureRecognizer?

        init(onPressStart: @escaping () -> Void, onPressEnd: @escaping () -> Void) {
            self.onPressStart = onPressStart
            self.onPressEnd = onPressEnd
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

/// 从灵动岛位置展开的新版 Siri 风格面板：上半黑色、下半液态玻璃，自然衔接。
struct VoiceSearchSiriPanel: View {
    @ObservedObject var controller: VoiceSearchController
    let isPresented: Bool
    let onCancel: () -> Void

    var body: some View {
        GeometryReader { geo in
            let panelWidth = min(geo.size.width - 28, 460)
            let panelHeight = min(panelWidth * 0.84, 420)
            ZStack {
                if isPresented {
                    Color.black.opacity(0.24)
                        .ignoresSafeArea()
                        .onTapGesture(perform: onCancel)
                        .transition(.opacity)
                }
                // 面板常驻并通过 scaleEffect/opacity 从灵动岛展开，保证收起也有动画。
                VStack(spacing: 0) {
                    // 灵动岛正下方，收缩态向上收进灵动岛位置再展开。
                    Color.clear.frame(height: geo.safeAreaInsets.top + 52)
                    panel(width: panelWidth, height: panelHeight)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .animation(.spring(response: 0.42, dampingFraction: 0.78), value: isPresented)
        }
        .allowsHitTesting(isPresented)
    }

    @ViewBuilder
    private func panel(width: CGFloat, height: CGFloat) -> some View {
        let expanded = isPresented
        let scale: CGFloat = expanded ? 1 : 0.24
        let offsetY: CGFloat = expanded ? 0 : -41

        glassBackdrop(width: width, height: height)
            .frame(width: width, height: height)
            .scaleEffect(scale, anchor: .top)
            .offset(y: offsetY)
            .opacity(expanded ? 1 : 0)
            .animation(.spring(response: 0.42, dampingFraction: 0.78), value: expanded)
    }

    @ViewBuilder
    private func glassBackdrop(width: CGFloat, height: CGFloat) -> some View {
        let base = RoundedRectangle(cornerRadius: 42, style: .continuous)
            .fill(Color.black.opacity(0.18))
            .overlay {
                LinearGradient(
                    colors: [
                        Color.black,
                        Color.black.opacity(0.98),
                        Color.black.opacity(0.55),
                        Color.black.opacity(0.0)
                    ],
                    startPoint: .top,
                    endPoint: .init(x: 0.5, y: 0.62)
                )
            }
            .overlay {
                VStack(spacing: 14) {
                    HStack(spacing: 6) {
                        ForEach(0..<5, id: \.self) { index in
                            VoiceWaveBar(isListening: controller.isListening, index: index)
                        }
                    }
                    .frame(height: 32)
                    .padding(.top, 28)

                    Text(controller.transcript.isEmpty ? controller.statusMessage : controller.transcript)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .padding(.horizontal, 24)
                        .padding(.top, height * 0.16)

                    Spacer(minLength: 0)

                    Text("松手后搜索并播放")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.bottom, 26)
                }
                .frame(width: width, height: height)
            }
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            base.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 42, style: .continuous))
        } else {
            base.clipShape(RoundedRectangle(cornerRadius: 42, style: .continuous))
        }
        #else
        base.clipShape(RoundedRectangle(cornerRadius: 42, style: .continuous))
        #endif
    }
}

private struct VoiceWaveBar: View {
    let isListening: Bool
    let index: Int
    @State private var phase = false

    var body: some View {
        Capsule()
            .fill(Color.white.opacity(isListening ? 0.92 : 0.45))
            .frame(width: 4, height: height)
            .animation(
                isListening
                    ? .easeInOut(duration: 0.42).repeatForever(autoreverses: true).delay(Double(index) * 0.09)
                    : .default,
                value: phase
            )
            .onAppear { phase = true }
    }

    private var height: CGFloat {
        guard isListening else { return 10 }
        return phase ? 16 + CGFloat((index * 5) % 14) : 8 + CGFloat((index * 3) % 10)
    }
}
#endif
