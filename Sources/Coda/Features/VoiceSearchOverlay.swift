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
        audioLevel = 0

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

/// 从灵动岛原位膨胀出的新 Siri 胶囊球：顶部与灵动岛齐平，上黑下液态玻璃，红绿声波随人声起伏。
struct VoiceSearchSiriPanel: View {
    @ObservedObject var controller: VoiceSearchController
    let isPresented: Bool
    let onCancel: () -> Void

    var body: some View {
        GeometryReader { geo in
            let panelWidth = min(geo.size.width - 24, 460)
            let panelHeight = min(panelWidth * 0.62, 276)
            // 灵动岛顶部约在安全区上方 48pt 处；面板从这里向下、向两侧膨胀。
            let islandTop = max(8, geo.safeAreaInsets.top - 48)

            ZStack(alignment: .top) {
                if isPresented {
                    Color.black.opacity(0.16)
                        .ignoresSafeArea()
                        .onTapGesture(perform: onCancel)
                        .transition(.opacity)
                }
                siriOrb(width: panelWidth, height: panelHeight, top: islandTop)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(.spring(response: 0.42, dampingFraction: 0.78), value: isPresented)
        }
        .allowsHitTesting(isPresented)
    }

    @ViewBuilder
    private func siriOrb(width: CGFloat, height: CGFloat, top: CGFloat) -> some View {
        let expanded = isPresented
        // 折叠时收回到灵动岛的宽高（约 125×37），顶部保持不动。
        let scaleX: CGFloat = expanded ? 1 : 125 / width
        let scaleY: CGFloat = expanded ? 1 : 37 / height
        orbContent(width: width, height: height)
            .frame(width: width, height: height)
            .scaleEffect(x: scaleX, y: scaleY, anchor: .top)
            .opacity(expanded ? 1 : 0.001)
            .offset(y: top)
            .animation(.spring(response: 0.46, dampingFraction: 0.78), value: expanded)
    }

    @ViewBuilder
    private func orbContent(width: CGFloat, height: CGFloat) -> some View {
        let shape = Capsule(style: .continuous)
        liquidGlassShape(shape)
            .overlay {
                // 黑色只覆盖上半部分并平滑淡出，下半部分保留完整的液态玻璃折射与高光。
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.28),
                        .init(color: Color.black.opacity(0.82), location: 0.42),
                        .init(color: Color.black.opacity(0.0), location: 0.62)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)
            }
            .overlay {
                VStack(spacing: 0) {
                    Spacer(minLength: height * 0.10)
                    SiriWaveformView(
                        audioLevel: controller.audioLevel,
                        isListening: controller.isListening
                    )
                    .frame(width: width * 0.72, height: 54)
                    Spacer(minLength: height * 0.04)

                    Text(controller.transcript.isEmpty ? controller.statusMessage : controller.transcript)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, width * 0.14)
                        .shadow(color: .black.opacity(0.55), radius: 6, y: 1)
                    Spacer(minLength: 0)
                }
                .frame(width: width, height: height)
                .allowsHitTesting(false)
            }
            .frame(width: width, height: height)
            .clipShape(shape)
    }

    /// 底层是真正的 iOS 26 液态玻璃，不用整片磨砂材质，也不把黑色铺满整个球。
    @ViewBuilder
    private func liquidGlassShape(_ shape: Capsule) -> some View {
        let base = shape.fill(Color.white.opacity(0.05))
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            base.glassEffect(.regular, in: shape)
        } else {
            base.background(.ultraThinMaterial).clipShape(shape)
        }
        #else
        base.background(.ultraThinMaterial).clipShape(shape)
        #endif
    }
}

/// 新版 Siri 风格的红绿渐变声波：幅度由麦克风实时 RMS 电平驱动。
private struct SiriWaveformView: View {
    private struct Ribbon {
        let colors: [Color]
        let speed: Double
        let phase: Double
        let width: CGFloat
        let scale: CGFloat
        let offset: CGFloat
    }

    private static let ribbons: [Ribbon] = [
        Ribbon(colors: [Color(red: 1.0, green: 0.22, blue: 0.30), .orange, .red],
               speed: 3.4, phase: 0.0, width: 5.5, scale: 1.00, offset: -3),
        Ribbon(colors: [.red, .orange, Color(red: 1.0, green: 0.74, blue: 0.20)],
               speed: 2.6, phase: 1.3, width: 4.0, scale: 0.76, offset: 2),
        Ribbon(colors: [Color(red: 0.18, green: 0.92, blue: 0.45), .mint, Color(red: 0.08, green: 0.80, blue: 0.70)],
               speed: 3.0, phase: 2.1, width: 5.5, scale: 1.00, offset: 3),
        Ribbon(colors: [.green, Color(red: 0.55, green: 1.0, blue: 0.38), .mint],
               speed: 2.2, phase: 3.5, width: 4.0, scale: 0.70, offset: -2)
    ]

    let audioLevel: CGFloat
    let isListening: Bool

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let energyBase: CGFloat = isListening ? 0.22 : 0.08
                let energy = energyBase + (isListening ? audioLevel * 0.78 : 0)
                let amplitudeBase: CGFloat = isListening ? 7 : 3
                let amplitude = amplitudeBase + energy * min(size.height * 0.42, 22)
                let midY = size.height / 2
                let steps = 48
                for ribbon in Self.ribbons {
                    var path = Path()
                    for step in 0...steps {
                        let x = size.width * CGFloat(step) / CGFloat(steps)
                        let normalized = (x / size.width - 0.5) * 2
                        let bell = max(0, 1 - normalized * normalized)
                        let envelope = pow(bell, 1.3)
                        let angle = Double(normalized) * 5.0 + time * ribbon.speed + ribbon.phase
                        let wave = CGFloat(sin(angle)) * amplitude
                        let displacement = wave * ribbon.scale * envelope
                        let y = midY + ribbon.offset + displacement
                        if step == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                    let gradient = Gradient(colors: ribbon.colors)
                    let shading = GraphicsContext.Shading.linearGradient(
                        gradient,
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: size.width, y: 0)
                    )
                    context.stroke(
                        path,
                        with: shading,
                        lineWidth: ribbon.width,
                        lineCap: .round
                    )
                }
            }
        }
    }
}
#endif
