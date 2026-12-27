import AVFoundation
import SwiftUI
import UIKit

// MARK: - 主 App 原生按住说话语音采集器（与键盘共享同一条 NBASRClient 语音识别通道）

@MainActor
final class NBAppVoiceCapture: ObservableObject {
    enum Phase: Equatable {
        case idle
        case listening
        case cancelling
        case transcribing
    }

    @Published var phase: Phase = .idle
    @Published var level: Float = 0
    @Published var liveText: String = ""
    @Published var errorMessage: String?

    private let asr = NBASRClient()
    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    private var config: NBConfig = NBConfig.load()
    private var activeTaskId: String?
    private var taskStartTime: TimeInterval = 0
    private var hasAudioInTurn = false
    private var isEngineRunning = false
    private var finalCallback: ((String) -> Void)?
    private var timeoutWork: DispatchWorkItem?
    private var agc = NBAudioPreprocess.SoftAGC()

    func prepare(config: NBConfig) {
        self.config = config
        asr.onResult = { [weak self] taskId, isFinal, text, _, _ in
            Task { @MainActor [weak self] in
                self?.handleASRResult(taskId: taskId, isFinal: isFinal, text: text)
            }
        }
        asr.onInterrupted = { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.failTurn(msg)
            }
        }
        asr.onUnavailable = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.phase == .transcribing else { return }
                self.failTurn("语音识别暂不可用，可改用打字告诉 AI")
            }
        }
        asr.connect(config)
    }

    func teardown() {
        timeoutWork?.cancel()
        timeoutWork = nil
        stopAudioEngine()
        asr.stop()
        activeTaskId = nil
        finalCallback = nil
        phase = .idle
        level = 0
    }

    func startListening(config: NBConfig, onFinal: @escaping (String) -> Void) {
        guard phase == .idle else { return }
        self.config = config
        errorMessage = nil

        switch AVAudioApplication.shared.recordPermission {
        case .denied:
            errorMessage = "请在系统设置中开启麦克风权限，或点左侧打字"
            return
        case .undetermined:
            AVAudioApplication.requestRecordPermission { [weak self] granted in
                Task { @MainActor in
                    if !granted {
                        self?.errorMessage = "未获得麦克风权限，可点左侧打字告诉 AI"
                    }
                }
            }
            return
        case .granted:
            break
        @unknown default:
            break
        }

        asr.connect(config)
        finalCallback = onFinal
        liveText = ""
        hasAudioInTurn = false
        agc.reset()

        let taskId = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        activeTaskId = taskId
        taskStartTime = Date().timeIntervalSince1970

        do {
            try startAudioEngine(taskId: taskId)
            phase = .listening
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        } catch {
            activeTaskId = nil
            finalCallback = nil
            errorMessage = "麦克风启动失败，可改用打字告诉 AI"
        }
    }

    func updateCancelling(_ cancelling: Bool) {
        guard phase == .listening || phase == .cancelling else { return }
        let target: Phase = cancelling ? .cancelling : .listening
        if phase != target {
            phase = target
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    func finishListening() {
        guard phase == .listening || phase == .cancelling else { return }
        let wasCancelling = (phase == .cancelling)
        let taskId = activeTaskId
        let hadAudio = hasAudioInTurn

        stopAudioEngine()
        level = 0

        if wasCancelling || taskId == nil || !hadAudio {
            asr.discardAudio()
            activeTaskId = nil
            finalCallback = nil
            liveText = ""
            phase = .idle
            if !wasCancelling && !hadAudio {
                errorMessage = "按住时间太短，请按住说完再松手"
            }
            return
        }

        phase = .transcribing
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()

        if let taskId {
            asr.sendAudioChunk(
                taskId: taskId,
                samples: [],
                isFinal: true,
                timeStart: taskStartTime,
                context: NBHotwordsStore.hotwords().prefix(40).joined(separator: " "),
                language: config.language
            )
            timeoutWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.activeTaskId == taskId, self.phase == .transcribing else { return }
                self.failTurn("语音识别超时，请再说一次或改用打字")
            }
            timeoutWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 9.0, execute: work)
        }
    }

    func cancel() {
        timeoutWork?.cancel()
        timeoutWork = nil
        stopAudioEngine()
        asr.discardAudio()
        activeTaskId = nil
        finalCallback = nil
        liveText = ""
        level = 0
        phase = .idle
    }

    private func handleASRResult(taskId: String, isFinal: Bool, text: String) {
        guard taskId == activeTaskId else { return }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
            liveText = clean
        }
        guard isFinal else { return }

        timeoutWork?.cancel()
        timeoutWork = nil
        let cb = finalCallback
        activeTaskId = nil
        finalCallback = nil
        phase = .idle

        let result = clean.isEmpty ? liveText : clean
        liveText = ""
        if result.isEmpty {
            errorMessage = "没有听清，请靠近麦克风再试一次"
        } else {
            cb?(result)
        }
    }

    private func failTurn(_ message: String) {
        timeoutWork?.cancel()
        timeoutWork = nil
        stopAudioEngine()
        asr.discardAudio()
        activeTaskId = nil
        finalCallback = nil
        liveText = ""
        level = 0
        phase = .idle
        errorMessage = message
    }

    private func startAudioEngine(taskId: String) throws {
        stopAudioEngine()
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth])
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 else {
            throw NSError(domain: "NBAppVoiceCapture", code: -1)
        }
        converter = AVAudioConverter(from: inputFormat, to: targetFormat)
        let conv = converter
        let outFormat = targetFormat
        let start = taskStartTime
        let lang = config.language
        let hotwordsContext = NBHotwordsStore.hotwords().prefix(40).joined(separator: " ")

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let samples = Self.convertTo16kMono(buffer: buffer, converter: conv, targetFormat: outFormat),
                  !samples.isEmpty else { return }
            var sumSq: Float = 0
            for s in samples { sumSq += s * s }
            let rms = sqrt(sumSq / Float(samples.count))
            let normLevel = min(1, max(0, rms * 8.5))

            DispatchQueue.main.async { [weak self] in
                guard let self, self.activeTaskId == taskId,
                      self.phase == .listening || self.phase == .cancelling else { return }
                let processed = self.agc.process(samples)
                self.hasAudioInTurn = true
                self.level = self.level * 0.45 + normLevel * 0.55
                self.asr.sendAudioChunk(
                    taskId: taskId,
                    samples: processed,
                    isFinal: false,
                    timeStart: start,
                    context: hotwordsContext,
                    language: lang
                )
            }
        }

        engine.prepare()
        try engine.start()
        isEngineRunning = true
    }

    private func stopAudioEngine() {
        if isEngineRunning {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            isEngineRunning = false
        }
        converter = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private nonisolated static func convertTo16kMono(
        buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter?,
        targetFormat: AVAudioFormat
    ) -> [Float]? {
        guard let converter else { return nil }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let outCapacity = max(1, AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64))
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            return nil
        }
        var consumed = false
        var err: NSError?
        converter.convert(to: outBuffer, error: &err) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard err == nil, outBuffer.frameLength > 0, let channel = outBuffer.floatChannelData?[0] else {
            return nil
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(outBuffer.frameLength)))
    }
}

// MARK: - 自然语言「输入习惯」工作台（告别桌面多框表单，像改写一样按住让 AI 直接改策略）

struct NBHabitStrategySheet: View {
    let initialRule: NBSceneRule?
    let config: NBConfig
    let onSave: (NBSceneRule) -> Void
    let onDelete: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var voice = NBAppVoiceCapture()

    @State private var draftRule: NBSceneRule?
    @State private var previousRule: NBSceneRule?
    @State private var changeNote: String = ""
    @State private var errorNotice: String = ""
    @State private var isRefining = false

    @State private var useTextInput = false
    @State private var textPrompt = ""
    @FocusState private var textInputFocused: Bool

    @State private var showAdvancedDetails = false
    @State private var showDeleteAlert = false
    @State private var isHoldingVoice = false
    @State private var isCancellingVoice = false

    private let aiAccent = Color(red: 0.44, green: 0.36, blue: 0.96)

    private let starterIdeas: [(title: String, prompt: String)] = [
        ("日常记账", "以后我说消费或记账时，帮我整理成「日期 | 分类 | 项目 | -金额元」的格式"),
        ("发常用地址", "我说「发我地址」时，帮我自动替换成标准收货地址格式"),
        ("礼貌邮件", "我口述工作英文邮件时，帮我润色成简洁礼貌的商务表达"),
    ]

    init(
        rule: NBSceneRule?,
        config: NBConfig,
        onSave: @escaping (NBSceneRule) -> Void,
        onDelete: (() -> Void)?
    ) {
        self.initialRule = rule
        self.config = config
        self.onSave = onSave
        self.onDelete = onDelete
        _draftRule = State(initialValue: rule)
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        // 变更轻提示（支持一键撤销上一次 AI 修改）
                        if !changeNote.isEmpty {
                            HStack(spacing: 10) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(aiAccent)
                                Text(changeNote)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(NBTheme.primaryInk)
                                Spacer(minLength: 6)
                                if let prev = previousRule {
                                    Button("撤销") {
                                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                            draftRule = prev
                                            previousRule = nil
                                            changeNote = ""
                                        }
                                    }
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(aiAccent)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(aiAccent.opacity(0.09))
                            )
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }

                        if !errorNotice.isEmpty || voice.errorMessage != nil {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .foregroundStyle(NBTheme.amber)
                                Text(errorNotice.isEmpty ? (voice.errorMessage ?? "") : errorNotice)
                                    .font(.subheadline)
                                    .foregroundStyle(NBTheme.primaryInk)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(NBTheme.amber.opacity(0.10))
                            )
                        }

                        if let rule = draftRule {
                            rulePreviewCard(rule)
                            advancedDetailsSection(rule)
                        } else {
                            emptyStarterCanvas
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 132)
                }
                .scrollDismissesKeyboard(.interactively)

                bottomActionDock
            }
            .background(NBTheme.canvas.ignoresSafeArea())
            .navigationTitle(draftRule?.name ?? "新习惯")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if let rule = draftRule {
                        Button("保存") {
                            onSave(rule)
                        }
                        .fontWeight(.semibold)
                        .disabled(isRefining)
                    }
                }
            }
            .alert("删除这条习惯？", isPresented: $showDeleteAlert) {
                Button("删除", role: .destructive) { onDelete?() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删除后，听写时将不再按此策略自动整理。")
            }
            .onAppear {
                voice.prepare(config: config)
            }
            .onDisappear {
                voice.teardown()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    voice.teardown()
                } else if phase == .active {
                    voice.prepare(config: config)
                }
            }
        }
    }

    // MARK: - 空状态自然语言引导画布

    private var emptyStarterCanvas: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(aiAccent)
                    .frame(width: 54, height: 54)
                    .background(Circle().fill(aiAccent.opacity(0.11)))

                Text("用平常说话的方式\n教输入法记住你的习惯")
                    .font(.title2.weight(.bold))
                    .lineSpacing(4)
                    .foregroundStyle(NBTheme.primaryInk)

                Text("按住下方按钮直接说出要求，AI 会自动帮你整理成可用的输入策略。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
            }
            .padding(.top, 12)

            VStack(alignment: .leading, spacing: 12) {
                Text("或者点一个例子试试")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)

                ForEach(starterIdeas, id: \.title) { idea in
                    Button {
                        submitRefinement(idea.prompt)
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(idea.title)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(NBTheme.primaryInk)
                                Text(idea.prompt)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(NBTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(NBTheme.hairline, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isRefining)
                }
            }
        }
    }

    // MARK: - 空气感自然语言策略主卡片

    private func rulePreviewCard(_ rule: NBSceneRule) -> some View {
        NBCard(padding: 22, radius: 24) {
            VStack(alignment: .leading, spacing: 20) {
                // 标题与开关
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(rule.name)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(NBTheme.primaryInk)
                        Text(rule.enabled ? "已开启 · 听写命中自动生效" : "已暂停")
                            .font(.caption)
                            .foregroundStyle(rule.enabled ? NBTheme.mint : .secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { draftRule?.enabled ?? true },
                        set: { draftRule?.enabled = $0 }
                    ))
                    .labelsHidden()
                    .tint(aiAccent)
                }

                Divider().opacity(0.28)

                // 什么时候生效（人话）
                VStack(alignment: .leading, spacing: 6) {
                    Label("什么时候生效", systemImage: "bolt")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(rule.cleanTrigger.isEmpty ? "说到相关内容时" : rule.cleanTrigger)
                        .font(.body.weight(.medium))
                        .foregroundStyle(NBTheme.primaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // 会怎么整理（自然语言）
                VStack(alignment: .leading, spacing: 6) {
                    Label("怎么帮你整理", systemImage: "wand.and.stars")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(rule.instruction)
                        .font(.subheadline)
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // 直观效果预览（说 → 出）
                if !rule.exampleOutput.isEmpty || !rule.exampleInput.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        if !rule.exampleInput.isEmpty {
                            HStack(alignment: .top, spacing: 8) {
                                Text("说")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22, height: 22)
                                    .background(Circle().fill(NBTheme.surfaceSubtle))
                                Text(rule.exampleInput)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if !rule.exampleOutput.isEmpty {
                            HStack(alignment: .top, spacing: 8) {
                                Text("出")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(aiAccent)
                                    .frame(width: 22, height: 22)
                                    .background(Circle().fill(aiAccent.opacity(0.13)))
                                Text(rule.exampleOutput)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NBTheme.primaryInk)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(NBTheme.surfaceSubtle)
                    )
                }
            }
        }
        .opacity(isRefining ? 0.55 : 1.0)
        .overlay {
            if isRefining {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("AI 正在更新策略…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(NBTheme.primaryInk)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(
                    Capsule(style: .continuous)
                        .fill(.ultraThinMaterial)
                        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                )
            }
        }
    }

    // MARK: - 默认收起的微调细节（不把工程表单糊给用户）

    private func advancedDetailsSection(_ rule: NBSceneRule) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showAdvancedDetails.toggle()
                }
            } label: {
                HStack {
                    Text("手动微调细节")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: showAdvancedDetails ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 18)
                .frame(height: 50)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(NBTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(NBTheme.hairline, lineWidth: 0.5)
                )
            }
            .buttonStyle(.plain)

            if showAdvancedDetails {
                NBCard(padding: 18, radius: 20) {
                    VStack(alignment: .leading, spacing: 16) {
                        detailTextField("名称", text: Binding(
                            get: { draftRule?.name ?? "" },
                            set: { draftRule?.name = $0 }
                        ))
                        Divider().opacity(0.28)
                        detailTextField("触发条件", text: Binding(
                            get: { draftRule?.trigger ?? "" },
                            set: { draftRule?.trigger = $0 }
                        ))
                        Divider().opacity(0.28)
                        detailTextField("整理方式", text: Binding(
                            get: { draftRule?.instruction ?? "" },
                            set: { draftRule?.instruction = $0 }
                        ), lines: 2...5)
                        Divider().opacity(0.28)
                        detailTextField("效果范例", text: Binding(
                            get: { draftRule?.exampleOutput ?? "" },
                            set: { draftRule?.exampleOutput = $0 }
                        ), lines: 1...4)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if onDelete != nil {
                Button(role: .destructive) {
                    showDeleteAlert = true
                } label: {
                    Text("删除这条习惯")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .foregroundStyle(.red.opacity(0.85))
                }
                .padding(.top, 4)
            }
        }
    }

    private func detailTextField(_ title: String, text: Binding<String>, lines: ClosedRange<Int> = 1...2) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("", text: text, axis: .vertical)
                .font(.subheadline)
                .lineLimit(lines)
        }
    }

    // MARK: - 底部核心互动坞（按住说话让 AI 改策略 / 轻点切换打字）

    private var bottomActionDock: some View {
        VStack(spacing: 10) {
            if voice.phase == .listening || voice.phase == .cancelling || voice.phase == .transcribing {
                HStack(spacing: 8) {
                    if voice.phase == .transcribing {
                        ProgressView().scaleEffect(0.85)
                        Text("正在识别…")
                            .font(.subheadline.weight(.medium))
                    } else if voice.phase == .cancelling {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.red)
                        Text("松手取消")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                    } else {
                        Circle()
                            .fill(aiAccent)
                            .frame(width: 8, height: 8)
                            .scaleEffect(1.0 + CGFloat(voice.level) * 0.65)
                        Text(voice.liveText.isEmpty ? "正在听你说… 上滑取消" : voice.liveText)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(2)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(
                    Capsule(style: .continuous)
                        .fill(NBTheme.surface)
                        .shadow(color: .black.opacity(0.10), radius: 14, y: 4)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(voice.phase == .cancelling ? Color.red.opacity(0.35) : aiAccent.opacity(0.28), lineWidth: 1)
                )
                .transition(.opacity.combined(with: .scale(scale: 0.95)))
            }

            HStack(spacing: 10) {
                // 语音 / 打字切换圆钮
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        useTextInput.toggle()
                        if useTextInput {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                textInputFocused = true
                            }
                        } else {
                            textInputFocused = false
                        }
                    }
                } label: {
                    Image(systemName: useTextInput ? "mic.fill" : "keyboard")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(NBTheme.primaryInk)
                        .frame(width: 52, height: 52)
                        .background(Circle().fill(NBTheme.surface))
                        .overlay(Circle().strokeBorder(NBTheme.hairline, lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.05), radius: 8, y: 2)
                }
                .buttonStyle(.plain)

                if useTextInput {
                    HStack(spacing: 8) {
                        TextField(
                            draftRule == nil ? "说说想记住的习惯…" : "告诉 AI 怎么改，如：分隔符改斜杠…",
                            text: $textPrompt
                        )
                        .font(.body)
                        .focused($textInputFocused)
                        .submitLabel(.send)
                        .onSubmit {
                            let cmd = textPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !cmd.isEmpty else { return }
                            textPrompt = ""
                            textInputFocused = false
                            submitRefinement(cmd)
                        }

                        Button {
                            let cmd = textPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !cmd.isEmpty else { return }
                            textPrompt = ""
                            textInputFocused = false
                            submitRefinement(cmd)
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(
                                    Circle().fill(
                                        textPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isRefining
                                            ? Color.secondary.opacity(0.35)
                                            : aiAccent
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(textPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isRefining)
                    }
                    .padding(.leading, 18)
                    .padding(.trailing, 8)
                    .frame(height: 54)
                    .background(
                        Capsule(style: .continuous)
                            .fill(NBTheme.surface)
                            .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(NBTheme.hairline, lineWidth: 0.5)
                    )
                } else {
                    holdToSpeakButton
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 12)
        }
        .background(
            LinearGradient(
                colors: [NBTheme.canvas.opacity(0), NBTheme.canvas.opacity(0.95), NBTheme.canvas],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private var holdToSpeakButton: some View {
        let active = voice.phase == .listening || voice.phase == .cancelling
        let cancelling = voice.phase == .cancelling
        let labelText: String = {
            if isRefining { return "AI 正在整理…" }
            if voice.phase == .transcribing { return "识别中…" }
            if cancelling { return "松手取消" }
            if active { return "松手让 AI 改策略" }
            return draftRule == nil ? "按住说出你的习惯" : "按住让 AI 修改策略"
        }()

        return HStack(spacing: 10) {
            Image(systemName: cancelling ? "xmark" : "sparkles")
                .font(.system(size: 16, weight: .semibold))
            Text(labelText)
                .font(.body.weight(.semibold))
        }
        .foregroundStyle((active || cancelling) ? Color.white : NBTheme.primaryButtonFg)
        .frame(maxWidth: .infinity)
        .frame(height: 56)
        .background(
            Capsule(style: .continuous)
                .fill(
                    cancelling
                        ? Color.red
                        : (active ? aiAccent : NBTheme.primaryButtonBg)
                )
                .shadow(
                    color: (cancelling ? Color.red : (active ? aiAccent : Color.black)).opacity(active ? 0.34 : 0.14),
                    radius: active ? 16 : 10,
                    y: active ? 6 : 4
                )
        )
        .scaleEffect(active ? 0.975 : 1.0)
        .animation(.spring(response: 0.22, dampingFraction: 0.78), value: active)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard !isRefining && voice.phase != .transcribing else { return }
                    if !isHoldingVoice {
                        isHoldingVoice = true
                        isCancellingVoice = false
                        errorNotice = ""
                        voice.startListening(config: config) { spoken in
                            submitRefinement(spoken)
                        }
                    }
                    let shouldCancel = value.translation.height < -56
                    if shouldCancel != isCancellingVoice {
                        isCancellingVoice = shouldCancel
                        voice.updateCancelling(shouldCancel)
                    }
                }
                .onEnded { _ in
                    guard isHoldingVoice else { return }
                    isHoldingVoice = false
                    isCancellingVoice = false
                    voice.finishListening()
                }
        )
    }

    private func submitRefinement(_ instruction: String) {
        let clean = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !isRefining else { return }

        errorNotice = ""
        voice.errorMessage = nil
        isRefining = true
        let snapshot = draftRule

        NBAIClient.shared.refineSceneRule(
            existing: snapshot,
            instruction: clean,
            config: config
        ) { result in
            isRefining = false
            switch result {
            case .success(let res):
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    previousRule = snapshot
                    draftRule = res.rule
                    changeNote = res.changeNote
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .failure(let err):
                errorNotice = err.localizedDescription
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
        }
    }
}
