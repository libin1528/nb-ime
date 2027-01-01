// 正式识别和可选草稿共用音频流，只有完整结果可以输入。

import AVFoundation
import Cocoa
import ServiceManagement

final class AppController: NSObject, NSApplicationDelegate, SettingsHost {
    private enum Phase { case idle, holding, recording, finishing }
    private var tunnel: Tunnel?
    private var client: ASRClient!            // 正式识别
    private var draft = DictationPreview(enabled: false)
    private var connKey = ""
    private let netWatch = NetWatch()
    private let reconnect = TunnelReconnect()
    /// ssh 报 No route to host：多半是系统设置里没允许 NB 输入法访问本地网络
    private var localNetworkBlocked = false
    private let recorder: MicrophoneCapture
    private let mediaDuck = MediaDuck()
    private var hotkey: Hotkey!
    private let recentRepeat = RecentRepeat()
    private let pasteFlow = PasteFlow()
    private let deliveryOrder = DictationDeliveryOrder()
    private lazy var capsule = Capsule()
    private var menuBar: MenuBar?
    @MainActor private lazy var settingsWindow = SettingsWindow(host: self)
    private lazy var onboarding = Onboarding()
    private let edits = EditWatcher()

    private var phase = Phase.idle { didSet { phaseAt = Date() } }
    private var phaseAt = Date()
    private var taskId = ""
    private var startTime = 0.0
    private var pressedAt: TimeInterval = 0
    private var adaptiveTail = AdaptiveTail()
    private var voiceActivity = AudioPreprocess.VoiceActivity()
    private var softAGC = AudioPreprocess.SoftAGC()
    private var cachedASR: [String]?
    private var inputContext = InputContext.empty { didSet { cachedASR = nil } }
    private var pending: [Float] = []
    private var recordingConnectionLost = false
    private lazy var selectionChannel = SelectionBinding.load().map(SelectionChannel.init)
    private var pendingEdit: UUID?
    private var editChoiceTimer: Timer?
    private var reviewRound: DictationTiming?
    private var pendingProposal: (value: NBAIUnifiedProposal, owner: UUID)?
    private var pendingProposalTimer: Timer?
    private var editShowsComparison = false
    private var peakLevel: Float = 0
    private var heardVoice: Bool { peakLevel > 0 || voiceActivity.hasQuietSpeech }
    private var silenceMessage: String {
        voiceActivity.hasSignal ? "声音太轻，靠近一点说" : "没听到声音"
    }
    private var showingMicWarning = false
    private var switchAfterRelease: InputDevice?
    private var frontApp = ""
    private let previousSentence = PreviousSentence()
    private var frontDestination: PasteFocus?
    private var recordingTiming: DictationTiming?
    private var feedbackOwner: UUID?
    private var taskAudio: [String: [Float]] = [:]
    private var taskMeta: [String: Meta] = [:]
    private var taskContext: [String: InputContext] = [:]
    private var taskASRHotwords: [String: [String]] = [:]
    private typealias Meta = (seconds: Double, app: String, audio: String?, destination: PasteFocus?)
    // 不带热词重认的任务 id → 原任务 id
    private var finalFrames: [String: [String: Any]] = [:]
    private var plainOf: [String: String] = [:]
    private var retryClients: [String: ASRClient] = [:]
    private var releasedAt: [String: DictationTiming] = [:]
    private var polishing = 0                     // 正在润色、还没粘贴的几句
    private var lastPostedText = ""   // 补逗号前仍需核对光标前确有上一句
    static let focusWait = 4.0

    // 流式预览
    private var previewShown = ""
    private var previewStarted = Date()

    private let args = CommandLine.arguments
    private lazy var testFile: String? = arg("--test-file")
    private lazy var testPastePID = arg("--test-paste-host").flatMap(Int32.init)
    private var previewEnabled: Bool {
        if testFile != nil, let value = arg("--preview") { return value == "on" }
        return Settings.current.streamPreview
    }
    private lazy var demo: String? = arg("--demo")
    private lazy var polishTest: String? = arg("--polish-test")
    private func arg(_ name: String) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    init(recorder: MicrophoneCapture = MicrophoneCapture()) {
        self.recorder = recorder
        super.init()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let s = Settings.current
        hotkey = Hotkey(codes: s.hotkeyCodes)
        Log.w("启动 \(Bundle.main.bundleIdentifier ?? "") → \(s.url)，热键 \(Hotkey.describe(s.hotkeyCodes))")
        if let polishTest {
            runPolishTest(polishTest)
            return
        }
        if CommandLine.arguments.contains("--tune-prompt") {   // 打印菜单「和 Agent 一起调优」复制的提示词
            print(Tuning.prompt())
            exit(0)
        }
        if let typed = arg("--edit-test") {
            runEditTest(typed)
            return
        }
        reconnect.isBusy = { [weak self] in
            guard let self, self.tunnel?.hasProcess == true else { return false }
            return self.phase != .idle || !self.releasedAt.isEmpty || self.polishing > 0 || self.pasteFlow.isBusy
        }
        reconnect.perform = { [weak self] rebuild in
            guard let self, let tunnel = self.tunnel else { return }
            if rebuild, tunnel.hasProcess {
                Log.w("换了网络，重开隧道")
                self.connect()
            } else {
                tunnel.start()
            }
        }
        if testFile == nil, demo == nil {
            netWatch.onPath = { [weak self] online in
                self?.reconnect.pathChanged(online: online)
                if self?.client?.usesGateway == true {
                    if online {
                        self?.client.wakeOrPing(force: true)
                    } else {
                        self?.client.pauseForSleep()
                    }
                }
            }
            netWatch.onSleep = { [weak self] in
                if self?.client?.usesGateway == true {
                    self?.client.pauseForSleep()
                }
            }
            netWatch.onWake = { [weak self] in
                // 合盖期间可能漏掉松键。先撤回旧轮开麦许可，再让硬件处理唤醒。
                self?.hotkey.resync()
                self?.recorder.woke()
                self?.reconnect.woke()
                if self?.client?.usesGateway == true {
                    self?.client.wakeOrPing(force: true)
                }
            }
            netWatch.start()
        } else {
            reconnect.pathChanged(online: true)
        }
        connect()
        if let testFile {
            runFileTest(testFile)
            return
        }
        setupMenuBar()
        if demo == nil {
            // 切换前台应用时提前唤醒 Chromium/Electron/Qt/WebKit 辅助功能树，避免首次选区改写读不到选区。
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                               object: nil, queue: .main) { _ in
                Caret.warmUpFrontmostApp()
            }
            Caret.warmUpFrontmostApp()
        }
        if demo == nil, let channel = selectionChannel {
            let warm = {
                if Settings.current.voiceEditing, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.carriez.rustdesk" {
                    channel.connect()
                }
            }
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                               object: nil, queue: .main) { _ in warm() }
            warm()
        }
        recorder.onSamples = { [weak self] in self?.handleSamples($0) }
        recorder.onSilence = { [weak self] device in
            guard let self, self.phase == .recording, !self.heardVoice else { return }
            // 按住期间用户可能在安静思考，绝不打断或弹出阻断式报错；由胶囊静候态图形温和陪伴，仅记日志。
            Log.w("按住期间暂未收到声音 · \(device.name)")
        }
        recorder.onFailure = { [weak self] error in
            guard let self else { return }
            let silentInput = self.phase == .recording && self.recorder.hasSamples && !self.heardVoice ? self.recorder.input : nil
            self.cancelRecording("麦克风恢复失败")
            if let device = silentInput, !device.isBuiltIn { self.showMicWarning(device) }
            else { self.capsule.show(.note("mic.slash", error.localizedDescription), for: 3) }
        }
        InputDevices.watch()
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.hotkey?.cancelFocusReturn()
                self?.dismissPendingProposal()
                self?.cancelPendingEdit()
                if self?.recordingTiming?.voiceEdit != nil { self?.cancelRecording("离开当前空间") }
            }
        }
        hotkey.hitsLocalButton = { [weak self] point in self?.capsule.hitsMicrophoneButton(at: point) == true }
        hotkey.onEditKey = { [weak self] in self?.editKey($0) == true }
        hotkey.onDown = { [weak self] in self?.hotkeyDown() }
        hotkey.onUp = { [weak self] in self?.hotkeyUp() }
        hotkey.tapThreshold = { Settings.current.holdThreshold }
        hotkey.onRepeatPrepare = { [weak self] in
            guard let self else { return }
            guard self.recordingTiming?.voiceEdit?.review.waiting != true, self.phase == .holding || self.phase == .idle else { self.recentRepeat.cancel(); return }
            let destination = self.phase == .holding ? self.frontDestination
                : self.anchored(PasteFocus.capture(app: NSWorkspace.shared.frontmostApplication))
            guard let destination, let element = destination.element else { self.recentRepeat.cancel(); return }
            self.recentRepeat.prepare(expectedPID: destination.target.pid, expectedElement: element, destination: destination)
        }
        hotkey.onRepeat = { [weak self] in self?.repeatRecent() }
        hotkey.onOtherKey = { [weak self] in
            guard let self, self.phase == .holding || self.phase == .recording else { return }
            // 按住热键时又按了别的键 = 在用快捷键，不是在说话
            self.cancelRecording("组合键")
        }
        onboarding.onDone = { [weak self] in self?.refreshStatus() }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) {
            [weak self] _ in self?.refreshStatus()
        }
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.settingsChanged()
        }
        NotificationCenter.default.addObserver(forName: .hotwordsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.cachedASR = nil
        }
        if let demo {
            runDemo(demo)
            return
        }
        if !s.onboarded || !Onboarding.micOK || !Onboarding.accessOK {
            onboarding.show()
        }
        waitForAccessibility(first: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard demo == nil else { return true }
        openWindow(.ai)
        return false
    }

    func applicationWillTerminate(_ n: Notification) {
        selectionChannel?.close()
        cancelPendingEdit()
        Paster.restoreClipboardBeforeExit()
        recorder.shutdown()
        mediaDuck.shutdown()
        releasedAt.removeAll()
        retryClients.values.forEach { $0.stop() }
        tunnel?.stop()
    }

    // MARK: 连接

    /// 测试和截图时用客户端已经开着的隧道，不动它
    private var useExistingTunnel: Bool {
        (testFile != nil || demo != nil) && Self.portOpen(Settings.current.localPort)
    }

    private func connect() {
        reconnect.cancelPending()
        tunnel?.stop()
        client?.stop()
        let s = Settings.current
        connKey = s.connectionKey
        Polish.resetBreaker()
        tunnel = nil
        if !s.usesGateway, !s.tunnelHost.isEmpty, !useExistingTunnel {
            let t = Tunnel(s)
            t.onExit = { [weak self] msg in
                guard let self else { return }
                let blocked = msg.contains("No route to host")
                if blocked != self.localNetworkBlocked { self.localNetworkBlocked = blocked; self.refreshStatus() }
            }
            t.onRetry = { [weak self] in self?.reconnect.retry(after: $0) }
            t.killStale()
            tunnel = t
            if reconnect.online { t.start() }
        }
        client = ASRClient(url: s.url, name: "识别", usesGateway: s.usesGateway)
        client.onState = { [weak self] in
            guard let self else { return }
            if self.client.connected {
                self.localNetworkBlocked = false
            } else {
                self.recognitionDisconnected()
            }
            self.refreshStatus()
            NotificationCenter.default.post(name: .connectionChanged, object: nil)
        }
        client.onResult = { [weak self] id, final, text in self?.handleResult(id, final, text) }
        client.onInterrupted = { [weak self] message in
            guard let self else { return }
            Log.w("V2 传输中断：\(message)")
            if self.phase != .idle { self.cancelRecording(message) }
            self.capsule.show(.note("exclamationmark.triangle", message), for: 3)
        }
        let c = client!
        DispatchQueue.main.asyncAfter(deadline: .now() + (tunnel == nil ? 0 : 1)) {
            c.connect()
        }
    }

    private func recognitionDisconnected() {
        // Voice V2 在 VoiceTurn 中保留 Opus 分片，重连后自动续传，无需触发旧版整句重发。
        guard !client.usesGateway else { return }
        if phase != .idle { recordingConnectionLost = true }
        for id in Array(finalFrames.keys) {
            resendRecording(id, reason: "识别连接中断")
        }
    }

    private static func portOpen(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }

    private func settingsChanged() {
        hotkey.cancelRepeat()
        let s = Settings.current
        if !s.trackEdits { edits.finish() }
        if !s.voiceEditing || s.connectionKey != connKey || hotkey.codes != s.hotkeyCodes {
            cancelPendingEdit()
            if recordingTiming?.voiceEdit != nil { cancelRecording("编辑设置变动") }
        }
        if !s.canReferencePreviousSentence || s.connectionKey != connKey { previousSentence.clear() }
        if s.connectionKey != connKey {
            Log.w("连接设置改了 → \(s.url)")
            connect()
        }
        if hotkey.codes != s.hotkeyCodes {
            hotkey.codes = s.hotkeyCodes
            Log.w("快捷键改成 \(Hotkey.describe(s.hotkeyCodes))")
        }
        if !previewEnabled {
            draft.stop()
            if phase == .recording { capsule.setPreview("") }
        }
        refreshStatus()
    }

    // MARK: 辅助功能权限：监听全局按键、模拟 ⌘V 都要它

    private func waitForAccessibility(first: Bool) {
        if AXIsProcessTrusted() {
            // 运行中途才拿到权限时，事件钩子收不到事件，重启一次才生效
            if !first {
                Log.w("刚拿到辅助功能权限，重启自己")
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                p.arguments = ["-n", Bundle.main.bundlePath]
                reconnect.cancelPending()
                tunnel?.stop()
                tunnel = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    try? p.run()
                    NSApp.terminate(nil)
                }
                return
            }
            installHotkey()
        } else {
            refreshStatus()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.waitForAccessibility(first: false) }
        }
    }

    private func installHotkey() {
        guard hotkey.install() else {
            Log.w("事件钩子建不起来，2 秒后重试")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.installHotkey() }
            return
        }
        Log.w("辅助功能权限已有，开始监听热键（\(Hotkey.describe(hotkey.codes))）")
        if Settings.current.onboarded, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { ok in Log.w("麦克风权限 \(ok)") }
        }
        refreshStatus()
    }

    // MARK: 录音

    private func hotkeyDown() {
        let down = DictationTiming.now
        let pressed = DispatchTime.now()
        // 能走到这里说明快捷键全都松开过，按理应该是空闲。收尾那 0.3 秒里又按下是正常的，别打断；停得比这久就是上次没收好尾，收掉再开始
        if phase != .idle {
            let stuck = Date().timeIntervalSince(phaseAt)
            guard phase != .finishing || stuck > 2 else { Log.w("按下没反应：上一句还在收尾"); return }
            Log.w("按下时上一次还停在 \(phase)（\(String(format: "%.0f", stuck)) 秒了），先收掉")
            cancelRecording("上一次没收尾")
        }
        // 新输入位置仍按新一轮捕获。仅原选区和面板均有效时才继承草稿。
        let continuation = activeReview()?.voiceEdit
        let doubleTapAI = (continuation == nil && hotkey.isDoubleTapHold)
        let holdDelay = continuation != nil ? 0.3 : (doubleTapAI ? min(Settings.current.holdThreshold, 0.22) : Settings.current.holdThreshold)
        let showAt = pressed + holdDelay
        dismissPendingProposal()
        cancelPendingEdit(keepingPanel: continuation != nil)
        guard client.connected || continuation != nil else {
            previousSentence.clear()
            feedbackOwner = nil
            edits.finish()
            let triggered = client.wakeOrPing(force: false)
            Log.w(triggered ? "按下没反应：没连上识别服务，已立即重连" : "按下没反应：没连上识别服务")
            capsule.show(.offline, for: 2.2)
            return
        }
        phase = .holding
        if showingMicWarning { capsule.hide(); showingMicWarning = false }
        switchAfterRelease = nil
        mediaDuck.begin(enabled: Settings.current.pauseMedia)
        edits.finish(forNextDictation: true)   // 又要说下一句了，上一句改成什么样就按现在的记
        let round = beginTiming(pressed: down)
        recordingTiming?.isAIMode = doubleTapAI
        startTime = Date().timeIntervalSince1970
        adaptiveTail.reset()
        voiceActivity.reset()
        softAGC.reset()
        pending = []
        recordingConnectionLost = false
        peakLevel = 0
        let front = NSWorkspace.shared.frontmostApplication
        frontApp = front?.localizedName ?? ""
        Caret.warmUpFrontmostApp()
        recorder.start(id: round)
        if let continuation {
            hotkey.cancelRepeat()
            recentRepeat.cancel()
            recordingTiming?.voiceEdit = continuation
            feedbackOwner = round
        } else {
            frontDestination = anchored(PasteFocus.capture(app: front))
            let unchanged = hotkey.unchangedInput()
            recordingTiming?.voiceEdit = VoiceEdit.capture(frontDestination, unchanged: unchanged)
            if let timing = recordingTiming, let target = frontDestination, target.target.isRustDesk,
               Settings.current.voiceEditing, let channel = selectionChannel, let anchor = channel.binding.anchor(target) {
                if channel.ready {
                    readRemoteSelection(timing, anchor: anchor, unchanged: unchanged, request: channel.request)
                } else { channel.connect() }
            }
        }
        if let timing = recordingTiming, timing.voiceEdit == nil, let destination = frontDestination {
            prepareFocusRecovery(timing, destination)
        }
        beginSentence(round, pressed: down)
        inputContext = InputContext(appName: frontApp, bundleID: front?.bundleIdentifier ?? "")
        let id = taskId
        if recordingTiming?.voiceEdit == nil {
            InputContext.captureAsync(app: front, focus: frontDestination?.element) { [weak self] ctx in
                guard let self, self.taskId == id else { return }
                self.inputContext = ctx
                if !ctx.dynamicTerms.isEmpty {
                    Log.w("上下文 \(ctx.scene.rawValue) 动态词：\(ctx.dynamicTerms.joined(separator: "、"))")
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: showAt) { [weak self] in
            guard let self, self.taskId == id, self.phase == .holding else { return }
            self.feedbackOwner = self.recordingTiming?.id
            self.phase = .recording
            let isAI = self.recordingTiming?.isAIMode == true
            if isAI {
                self.hotkey.cancelRepeat()
                self.recentRepeat.cancel()
                Log.w("进入 AI 模式（双击长按）")
            }
            if self.recordingTiming?.checkingRemoteSelection == true {
                self.capsule.show(.note("waveform", "正在听 · 核对远程选区"), for: nil)
            } else if let edit = self.recordingTiming?.voiceEdit, let text = edit.currentText {
                guard edit.valid(for: Settings.current) else { self.cancelRecording("选区已变"); return }
                let question = !edit.review.options.isEmpty ? "你想选哪一处？" : edit.review.canConfirm ? "还想怎么改？" : "你想怎么改？"
                self.showEditPanel(question, text: text)
            } else {
                self.capsule.showListening(editing: self.recordingTiming?.voiceEdit != nil, aiMode: isAI)
            }
            self.capsule.setLevel(self.voiceActivity.hasQuietSpeech ? max(self.peakLevel, 0.08) : self.peakLevel)
            self.recorder.monitorSilence()
            if !isAI { self.startPreview() }
            self.flush()
            self.mediaDuck.playStartSound { Sounds.start() }
            self.refreshStatus()
        }
    }

    private func beginSentence(_ id: UUID, pressed: TimeInterval) {
        deliveryOrder.begin(id, destination: frontDestination)
        let eligible = recordingTiming?.voiceEdit == nil && Settings.current.canReferencePreviousSentence && !pasteFlow.isBusy
        previousSentence.begin(id, target: eligible ? SentenceTarget.capture(frontDestination) : nil, pressed: pressed)
    }

    private func reference(_ id: UUID, destination: PasteFocus?) -> String? {
        guard Settings.current.canReferencePreviousSentence else { return nil }
        return previousSentence.text(for: id, at: SentenceTarget.capture(destination).flatMap(SentencePosition.read))
    }

    private func hotkeyUp() {
        let releaseUptime = DictationTiming.now
        switch phase {
        case .holding:
            if let timing = recordingTiming, let edit = timing.voiceEdit, edit.review.waiting {
                recorder.stop()
                mediaDuck.end()
                pending = []
                recordingTiming = nil
                phase = .idle
                timing.release(at: releaseUptime)
                let tap = hotkey.canConfirmEdit && releaseUptime - pressedAt < 0.3
                runVoiceEdit(edit, input: tap && edit.review.canConfirm ? .confirm : .resume, timing: timing)
                return
            }
            if let timing = recordingTiming { deliveryOrder.finish(timing.id, .skipped) }
            previousSentence.clear()
            mediaDuck.end()
            recorder.stop()
            recordingTiming = nil
            phase = .idle
            Log.w("按得太短（不到 \(Settings.current.holdThreshold) 秒），不录")
        case .recording:
            recordingTiming?.release(at: releaseUptime)
            let hold = max(0, releaseUptime - pressedAt)
            draft.stop()
            recorder.finish()
            phase = .finishing
            mediaDuck.end(playSound: Settings.current.sounds ? { Sounds.stop() } : nil)
            let id = taskId
            let configuredTail = Settings.current.tailSeconds
            let tail = adaptiveTail.waitDuration(releasedAt: releaseUptime, configuredTail: configuredTail)
            if tail + 0.02 < configuredTail {
                Log.w("自适应尾音 \(String(format: "%.2f", tail))s（原 \(String(format: "%.2f", configuredTail))s）")
            }
            let stopAndFinish = { [weak self] in
                guard let self, self.taskId == id, self.phase == .finishing else { return }
                self.recorder.stop()
                self.mediaDuck.end()
                // 让最后几块转换好的音频先进队列
                DispatchQueue.main.asyncAfter(deadline: .now() + AdaptiveTail.flushDelay) {
                    self.finishTask(id, hold: hold)
                }
            }
            if tail > 0.005 {
                DispatchQueue.main.asyncAfter(deadline: .now() + tail, execute: stopAndFinish)
            } else {
                stopAndFinish()
            }
        default:
            break
        }
    }

    @discardableResult
    private func beginTiming(pressed: TimeInterval) -> UUID {
        Settings.reloadHotwords()
        cachedASR = nil
        let id = UUID()
        taskId = id.uuidString
        pressedAt = pressed
        recordingTiming = DictationTiming(id: id, pressed: pressed, previewEnabled: previewEnabled)
        return id
    }

    private func finishTask(_ id: String, hold: TimeInterval) {
        guard taskId == id, phase == .finishing, let timing = recordingTiming else { return }
        if timing.checkingRemoteSelection {
            // 仅等本轮已发出的请求。未确认选区时不能把修改指令作为正文写出。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in self?.finishTask(id, hold: hold) }
            return
        }
        recordingTiming = nil
        flush()
        phase = .idle
        defer {
            if let source = switchAfterRelease {
                switchAfterRelease = nil
                switchToBuiltIn(from: source)
            }
        }
        let recorded = taskAudio.removeValue(forKey: id) ?? []
        let audio = recorded + pending
        pending = []
        let secs = Double(audio.count) / 16000
        let mic = recorder.input?.name ?? InputDevices.defaultName ?? "麦克风"
        if let edit = timing.voiceEdit, edit.original != nil, recorded.count < 16000 / 5 {
            if !recorded.isEmpty { send(data: "", final: true) }
            finishEmptyEdit(timing, edit)
            return
        }
        let file = testFile == nil && timing.voiceEdit == nil ? Recordings.save(audio, id: id) : nil
        if audio.isEmpty {
            deliveryOrder.finish(timing.id, .skipped)
            previousSentence.clear()
            timing.report("no_samples", console: testFile != nil)
            Log.w("麦克风没有返回采样 \(id.prefix(8)) · \(recorder.startupState.rawValue) · \(mic)")
            if testFile != nil { print("RESULT 没声音"); NSApp.terminate(nil) }
            else { capsule.show(.note("mic.slash", "麦克风未就绪 · 请再按住说话"), for: 3) }
            refreshStatus()
            return
        }
        guard !recorded.isEmpty else {
            deliveryOrder.finish(timing.id, .skipped)
            previousSentence.clear()
            timing.report(voiceActivity.hasSignal ? "low_level" : "no_voice", console: testFile != nil)
            let reason = silenceMessage
            Log.w("\(reason) \(id.prefix(8)) 按压 \(String(format: "%.1f", hold))s 录音 \(String(format: "%.1f", secs))s 麦克风 \(mic)，不送去识别")
            if testFile != nil { print("RESULT 没声音"); NSApp.terminate(nil); return }
            let warn = Recorder.shouldWarnSilenceOnRelease(
                holdSeconds: hold,
                holdThreshold: Settings.current.holdThreshold,
                warnedDuringHold: recorder.warnedAboutSilence
            )
            if warn, let device = recorder.input, !device.isBuiltIn {
                showMicWarning(device)
            } else if warn {
                capsule.show(.note("mic.slash", "\(reason) · \(mic)"), for: 2.6)
            } else {
                capsule.hide()
            }
            refreshStatus()
            return
        }
        if recorded.count < 16000 / 5 {
            deliveryOrder.finish(timing.id, .skipped)
            previousSentence.clear()
            timing.report("too_short", console: testFile != nil)
            if client.usesGateway { client.discardAudio() }
            else { send(data: "", final: true) }
            if testFile != nil { print("RESULT 录音太短"); NSApp.terminate(nil) }
            capsule.hide()
            refreshStatus()
            return
        }
        releasedAt[id] = timing
        taskAudio[id] = audio
        taskMeta[id] = (secs, frontApp, file, frontDestination)
        let ctx = inputContext
        let asrHot = currentASRHotwords()
        taskContext[id] = ctx
        taskASRHotwords[id] = asrHot
        if let edit = timing.voiceEdit, let text = edit.currentText, edit.valid(for: Settings.current) {
            showEditPanel("正在修改…", text: text, processing: true)
        } else if testFile == nil { capsule.showThinking(editing: timing.voiceEdit != nil, aiMode: timing.isAIMode) }
        Log.w("收尾 \(id.prefix(8)) 时长 \(String(format: "%.1f", secs))s 音量峰值 \(String(format: "%.2f", peakLevel)) 麦克风 \(mic)")
        if client.usesGateway {
            client.sendAudioChunk(
                taskId: id, samples: [], isFinal: true, timeStart: startTime,
                context: asrHot.joined(separator: "，"), language: Settings.current.language
            )
            armTimeout(id)
        } else {
            let frame = message(id, "", true, asrHot.joined(separator: "，"))
            finalFrames[id] = frame
            if recordingConnectionLost {
                resendRecording(id, reason: "录音期间识别连接中断")
            } else {
                client.send(frame)
                armTimeout(id)
            }
        }
        refreshStatus()
    }

    @discardableResult
    private func resendRecording(_ id: String, reason: String) -> Bool {
        guard let started = releasedAt[id], let audio = taskAudio[id], !audio.isEmpty,
              let frame = finalFrames.removeValue(forKey: id) else { return false }
        releasedAt[id] = nil
        taskAudio[id] = nil
        Log.w("\(reason) \(id.prefix(8))，新建连接重送录音一次")
        reread(id, started: started, audio: audio, frame: frame)
        return true
    }

    @discardableResult
    private func armTimeout(_ id: String, after seconds: TimeInterval = 20) -> DispatchWorkItem {
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, let timing = self.releasedAt[id] else { return }
            if self.resendRecording(id, reason: "识别等待超时") { return }
            self.releasedAt[id] = nil
            let resume = timing.voiceEdit?.review.waiting == true && self.feedbackOwner == timing.id
            if !resume { self.deliveryOrder.finish(timing.id, .skipped) }
            if self.previousSentence.round == timing.id { self.previousSentence.clear() }
            Log.w("识别超时 \(id.prefix(8))，晚到的结果不再输入")
            self.taskAudio[id] = nil
            self.plainOf[id] = nil
            self.retryClients.removeValue(forKey: id)?.stop()
            self.taskMeta[id] = nil
            self.taskContext[id] = nil
            self.taskASRHotwords[id] = nil
            timing.report("asr_timeout", console: self.testFile != nil)
            if resume, let edit = timing.voiceEdit {
                self.finalFrames[id] = nil
                self.runVoiceEdit(edit, input: .resume, timing: timing)
                self.refreshStatus()
                return
            }
            if self.testFile != nil { exit(2) }
            if self.feedbackOwner == timing.id { self.capsule.show(.note("clock", "识别超时"), for: 2) }
            self.refreshStatus()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timeout)
        return timeout
    }

    private func cancelRecording(_ why: String) {
        if let timing = recordingTiming { deliveryOrder.finish(timing.id, .skipped) }
        previousSentence.clear()
        Log.w("取消录音：\(why)")
        if phase == .recording || phase == .finishing { recordingTiming?.report("recording_cancelled") }
        recordingTiming = nil
        showingMicWarning = false
        switchAfterRelease = nil
        draft.stop()
        mediaDuck.end()
        recorder.stop()
        if phase == .recording || phase == .finishing {
            if client.usesGateway {
                client.discardAudio()
            } else if taskAudio[taskId] != nil {
                send(data: "", final: true)
            }
            taskAudio[taskId] = nil
            pending = []
        }
        phase = .idle
        capsule.hide()
        refreshStatus()
    }

    private func handleSamples(_ samples: [Float]) {
        guard phase != .idle else { return }
        let raw = AudioPreprocess.level(samples)
        let v = voiceActivity.observe(samples, level: raw)
        peakLevel = max(peakLevel, raw)
        let now = DictationTiming.now
        adaptiveTail.observe(level: raw, at: now, quietSpeech: voiceActivity.recentQuietSpeech)
        if v > 0 { recordingTiming?.heardVoice(at: now) }
        if showingMicWarning, v > 0 {
            showingMicWarning = false
            if phase == .recording { capsule.resumeListening() }
            else { capsule.hide() }
        }
        capsule.setLevel(v)
        menuBar?.updateLevel(v, at: now)
        pending += samples
        if phase != .holding, pending.count >= 1600 { flush() }
    }

    private func showMicWarning(_ source: InputDevice, message: String? = nil) {
        showingMicWarning = true
        let id = taskId
        let action: (() -> Void)? = InputDevices.devices.contains(where: \.isBuiltIn) ? { [weak self] in
            guard let self, self.taskId == id, self.showingMicWarning else { return }
            if self.phase == .finishing { self.switchAfterRelease = source }
            else { self.switchToBuiltIn(from: source) }
        } : nil
        capsule.show(.note("mic.slash", message ?? "\(silenceMessage) · \(source.name)"),
                     for: phase == .recording ? nil : 5, switchMicrophone: action)
    }

    private func switchToBuiltIn(from source: InputDevice) {
        showingMicWarning = false
        guard recorder.input?.uid == source.uid, let device = InputDevices.devices.first(where: \.isBuiltIn) else {
            capsule.show(.note("mic.slash", "输入设备已变化"), for: 2)
            return
        }
        let id = taskId
        recorder.switchInput(to: device) { [weak self] result in
            guard let self, self.taskId == id else { return }
            if case .failure(let error) = result {
                Log.w("切到内建麦克风失败：\(error.localizedDescription)")
                self.showMicWarning(source, message: "内建麦克风未能打开")
                return
            }
            var settings = Settings.current
            settings.micUID = device.uid
            settings.micName = device.name
            Settings.current = settings
            if phase == .recording {
                pending.removeAll()  // 只有从未收到声音时才提供切换，旧麦的静音不要发给识别。
                voiceActivity.reset()
                capsule.resumeListening()
            } else { capsule.show(.note("mic", "已切到内建麦克风"), for: 2) }
            Log.w("已切到内建麦克风：\(device.name)")
        }
    }

    /// 保留音频以便重认，有声音了再连前面攒下的一起发。
    private func flush() {
        guard !pending.isEmpty, heardVoice else { return }
        let isFirst = taskAudio[taskId] == nil
        var samples = isFirst
            ? AudioPreprocess.trimLeadingSilence(pending, firstQuietSample: voiceActivity.firstQuietSample)
            : pending
        if isFirst, samples.count < pending.count {
            let cut = Double(pending.count - samples.count) / Double(AudioPreprocess.sampleRate)
            Log.w("裁掉前导静音 \(String(format: "%.2f", cut))s")
        }
        samples = softAGC.process(samples, quietSpeech: voiceActivity.containsQuietSpeech(inLast: samples.count),
                                  beforeOriginalGate: peakLevel == 0)
        taskAudio[taskId, default: []] += samples
        pending = []
        if client.usesGateway {
            client.sendAudioChunk(
                taskId: taskId, samples: samples, isFinal: false, timeStart: startTime,
                context: currentASRHotwords().joined(separator: "，"), language: Settings.current.language
            )
            return
        }
        guard !recordingConnectionLost else { return }
        let b64 = samples.withUnsafeBufferPointer { Data(buffer: $0) }.base64EncodedString()
        let request = phase == .recording ? draft.append(samples, task: taskId) : nil
        send(data: b64, final: false, preview: request)
    }

    private func currentASRHotwords() -> [String] {
        if let cachedASR { return cachedASR }
        let words = InputContext.selectASRHotwords(userHotwords: Settings.hotwordList(), context: inputContext)
        cachedASR = words
        return words
    }

    private func send(data: String, final: Bool, preview: [String: Any]? = nil) {
        guard !recordingConnectionLost else { return }
        var frame = message(taskId, data, final, currentASRHotwords().joined(separator: "，"))
        frame["nb_preview"] = preview
        client.send(frame)
    }

    private func message(_ id: String, _ data: String, _ final: Bool, _ context: String) -> [String: Any] {
        [
            "task_id": id, "source": "mic", "data": data, "is_final": final,
            "time_start": startTime, "seg_duration": 60.0, "seg_overlap": 4.0,
            "context": context, "language": Settings.current.language,
        ]
    }

    // MARK: 流式预览

    private func startPreview() {
        draft = DictationPreview(enabled: previewEnabled)
        previewShown = ""
        previewStarted = Date()
    }

    private func showRemotePreview(_ id: String, _ raw: String) {
        guard phase == .recording, previewEnabled, draft.expects(id) else { return }
        let hotwords = currentASRHotwords()
        let text = PreviewFilter.apply(raw.trimmingCharacters(in: .whitespacesAndNewlines), words: hotwords)
        if text != raw.trimmingCharacters(in: .whitespacesAndNewlines) {
            Log.w("预览去掉热词表回声：\(raw) → \(text)")
        }
        guard let display = draft.accept(id, text: text), display != previewShown else { return }
        previewShown = display
        let t = String(format: "%.1f", Date().timeIntervalSince(previewStarted))
        if testFile != nil { print("PREVIEW \(t)s \(display)") }
        Log.w("预览 \(t)s：\(display)")
        let usable = Hotfix.apply(Replace.apply(display, Settings.replaceRules()).text, hotwords)
        if !usable.isEmpty { recordingTiming?.showedDraft() }
        if recordingTiming?.voiceEdit?.original != nil { capsule.setEditTranscript(usable) }
        else { capsule.setPreview(usable) }
    }

    // MARK: 结果

    /// 另开一条连接重认，服务端按连接缓存音频，避免和下一句录音混在一起。
    private func reread(_ id: String, started: DictationTiming, audio: [Float], frame: [String: Any]? = nil) {
        let rid = UUID().uuidString
        if frame == nil { plainOf[rid] = id }
        taskMeta[rid] = taskMeta.removeValue(forKey: id)
        taskContext[rid] = taskContext.removeValue(forKey: id)
        taskASRHotwords[rid] = taskASRHotwords.removeValue(forKey: id)
        releasedAt[rid] = started
        let retry = ASRClient(url: client.url, name: "重认", usesGateway: client.usesGateway)
        retryClients[rid] = retry
        retry.onResult = { [weak self] id, final, text in self?.handleResult(id, final, text) }
        // 录音重送可能要等 SSH 重连。连接就绪后再开始等待识别结果。
        let connectionTimeout = armTimeout(rid, after: frame == nil ? 20 : 25)
        retry.onState = { [weak self, weak retry] in
            guard let self, let retry, retry.connected, self.releasedAt[rid] != nil else { return }
            retry.onState = nil
            if frame != nil {
                connectionTimeout.cancel()
                self.armTimeout(rid)
            }
            self.sendRecording(audio, id: rid, via: retry, frame: frame)
        }
        retry.connect()
    }

    private func sendRecording(_ audio: [Float], id: String, via retry: ASRClient, frame: [String: Any]?) {
        if retry.usesGateway {
            retry.sendAudioChunk(
                taskId: id, samples: audio, isFinal: true, timeStart: startTime,
                context: frame?["context"] as? String ?? "", language: Settings.current.language
            )
            return
        }
        var packet = frame ?? message(id, "", true, "")
        packet["task_id"] = id
        packet["is_final"] = false
        audio.withUnsafeBufferPointer { samples in
            for offset in stride(from: 0, to: samples.count, by: 16_000) {
                let bytes = UnsafeBufferPointer(rebasing: samples[offset..<min(offset + 16_000, samples.count)])
                packet["data"] = Data(buffer: bytes).base64EncodedString()
                retry.send(packet)
            }
        }
        packet["is_final"] = true
        packet["data"] = ""
        retry.send(packet)
    }

    private func handleResult(_ id: String, _ final: Bool, _ raw: String) {
        if draft.expects(id) {
            if final { showRemotePreview(id, raw) }
            return
        }
        guard final else { return }
        guard let started = releasedAt.removeValue(forKey: id) else { return }
        finalFrames[id] = nil
        retryClients.removeValue(forKey: id)?.stop()
        let audio = taskAudio.removeValue(forKey: id)
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let hot = Settings.hotwordList()
        let asrHot = taskASRHotwords.removeValue(forKey: id) ?? hot
        let ctx = taskContext.removeValue(forKey: id) ?? .empty
        let plain = plainOf.removeValue(forKey: id)
        if testFile != nil {
            print("ASR RAW \(text)")
            replayText("ASR", text)
        }
        if let plain {
            Log.w("重认 \(plain.prefix(8))：不带热词「\(text)」")
        }
        switch HotwordEcho.resolve(text, words: asrHot, retry: plain != nil) {
        case .accept(let accepted): text = accepted
        case .reread:
            if let audio {
                Log.w("结果 \(id.prefix(8)) 热词连成一串：\(raw)，不带热词重认")
                taskContext[id] = ctx
                taskASRHotwords[id] = asrHot
                reread(id, started: started, audio: audio)
                return
            }
            Log.w("热词复核缺少录音，不输入")
            text = ""
        case .reject:
            Log.w("热词重认空白或仍可疑，不输入，不恢复第一次结果")
            text = ""
        }
        started.recognized()
        let meta = taskMeta.removeValue(forKey: id)
        polishAndDeliver(text, hot: hot, context: ctx, started: started, meta: meta)
    }

    private func polishAndDeliver(_ recognized: String, hot: [String], context: InputContext, started: DictationTiming,
                                  meta: Meta?) {
        var text = recognized
        if text.isEmpty, let edit = started.voiceEdit {
            finishEmptyEdit(started, edit)
            return
        }
        if text.isEmpty {
            if previousSentence.round == started.id { previousSentence.clear() }
            deliver("", recognized: "", started: started, meta: meta)
            return
        }
        let signed = Signfix.apply(text)
        if signed != text {
            Log.w("正负号换回字：\(text) → \(signed)")
            text = signed
        }
        // 先按「错的=对的」一定替换，再按读音换回热词
        let replaced = Replace.apply(text, Settings.replaceRules())
        if !replaced.hits.isEmpty {
            Log.w("按规则替换：\(replaced.hits.joined(separator: "，"))")
            text = replaced.text
        }
        let aliases = Settings.pronunciationAliases()
        let candidateWords = hot + context.dynamicTerms
        if !aliases.isEmpty || !context.dynamicTerms.isEmpty {
            text = LocalNameCandidates.resolve(text, hotwords: candidateWords, aliases: aliases, times: []).text
        }
        let fixed = Hotfix.apply(text, hot)
        if fixed != text {
            Log.w("按读音换回热词：\(text) → \(fixed)")
            text = fixed
        }
        if let edit = started.voiceEdit {
            Log.w("选区编辑指令（松开后 \(started.releaseMilliseconds)ms）：\(text)")
            runVoiceEdit(edit, input: .speech(text), timing: started)
            return
        }
        if started.isAIMode {
            runAIMode(text, started: started, meta: meta)
            return
        }
        let route = "远端完整"
        let ms = started.releaseMilliseconds
        Log.w("结果 \(route) 松开后 \(ms)ms：\(text)")
        if testFile != nil {
            print("TRANSCRIPT \(route) \(ms)ms \(text)")
            replayText("RULES", text)
        }
        // 粘贴前交给小模型去口误、整理格式。热词先换好，模型照着热词表不动它们
        let s = Settings.current
        polishing += 1
        refreshStatus()
        let raw = text

        // 0ms 本地场景输入规则初筛：未命中任何已启用输入习惯时直接走原润色快路径（0 额外延迟）
        let ruleCandidates = AIAssistant.SceneRuleStore.candidateRules(for: raw)
        let proceedNormalPolish = { [weak self] in
            guard let self else { return }
            var referenced = false
            Polish.run(raw, clean: s.polishClean, format: s.polishFormat, hotwords: hot, context: context, previousSentence: {
                let previous = self.reference(started.id, destination: meta?.destination)
                referenced = previous != nil
                return previous
            }) { [weak self] out, note in
                guard let self else { return }
                self.polishing -= 1
                if referenced, self.reference(started.id, destination: meta?.destination) == nil {
                    let fallback = Polish.prepare(raw, clean: s.polishClean, hotwords: Polish.mergedHotwords(hot, dynamicTerms: context.dynamicTerms, in: raw)).text
                    self.deliver(fallback, recognized: raw, started: started, meta: meta)
                    return
                }
                if note != "没开" { Log.w("润色 \(note)" + (out != raw ? "：\(out)" : "")) }
                if self.testFile != nil { self.replayText("POLISH", out, note: note) }
                self.deliver(out, recognized: raw, started: started, meta: meta, referenced: referenced && out != raw, note: note)
            }
        }

        if !ruleCandidates.isEmpty {
            AIAssistant.applySceneRulesIfMatched(rawText: raw, candidates: ruleCandidates, settings: s) { [weak self] ruleName, formatted in
                guard let self else { return }
                if let formatted, !formatted.isEmpty {
                    self.polishing -= 1
                    let ruleNote = "命中「\(ruleName ?? "规则")」"
                    Log.w("输入习惯「\(ruleName ?? "规则")」命中：\(raw) → \(formatted)")
                    self.deliver(formatted, recognized: raw, started: started, meta: meta, note: ruleNote)
                } else {
                    proceedNormalPolish()
                }
            }
        } else {
            proceedNormalPolish()
        }
    }

    private func runAIMode(_ instruction: String, started: DictationTiming, meta: Meta?) {
        let appName = meta?.app ?? frontApp
        let clipboard = NSPasteboard.general.string(forType: .string)
        Log.w("AI 模式执行：\(instruction)（应用：\(appName)）")
        polishing += 1
        refreshStatus()
        let aiContext = NBAIUnifiedContext(
            platform: "mac",
            instruction: instruction,
            selectedText: nil,
            beforeContext: nil,
            afterContext: nil,
            clipboardText: clipboard,
            memory: MemoryStore.load(),
            hotwords: Settings.hotwordList(),
            sceneRules: AIAssistant.SceneRuleStore.load(),
            appName: appName,
            candidateCount: 1,
            currentTimeCST: NBAIUnifiedContext.shanghaiNowString()
        )
        AIAssistant.execute(context: aiContext) { [weak self] result in
            guard let self else { return }
            self.polishing -= 1
            self.refreshStatus()
            switch result {
            case .failure(let err):
                Log.w("AI 模式失败：\(err.localizedDescription)")
                self.deliveryOrder.finish(started.id, .skipped)
                started.report("ai_error")
                if self.feedbackOwner == started.id {
                    self.capsule.show(.note("nb.warn.star", err.localizedDescription), for: 3.4)
                }

            case .success(let resp):
                if let missing = resp.missingTool {
                    Log.w("AI 缺失工具：\(missing.toolName)（\(missing.toolTitle)）— \(missing.reason)")
                    AIAssistant.MissingToolLogStore.record(missing, instruction: instruction, contextSnippet: appName)
                    self.deliveryOrder.finish(started.id, .skipped)
                    started.report("ai_missing_tool")
                    if self.feedbackOwner == started.id {
                        self.capsule.show(.note("nb.warn.star", resp.toast), for: 4.2)
                    }
                    return
                }

                // 桌面端与移动端对齐：记忆/输入习惯写入前必须经用户显式确认，避免 ASR 误听污染 memory.md。
                let proposal = resp.proposal
                let owner = started.id

                switch resp.textOp {
                case .insertText(let text), .replaceSelection(let text):
                    Log.w("AI 输出上屏（\(text.count) 字）：\(resp.toast)")
                    self.deliver(text, recognized: instruction, started: started, meta: meta, proposal: proposal)
                case .chooseCandidates(_, let options):
                    if let first = options.first {
                        self.deliver(first, recognized: instruction, started: started, meta: meta, proposal: proposal)
                    } else {
                        self.deliveryOrder.finish(started.id, .skipped)
                        if let proposal {
                            self.showProposalConfirm(proposal, owner: owner)
                        } else if self.feedbackOwner == started.id {
                            self.capsule.show(.note("nb.ai.star", resp.toast), for: 3.4)
                        }
                    }
                case .none:
                    self.deliveryOrder.finish(started.id, .skipped)
                    started.report("ai_notice")
                    if let proposal {
                        self.showProposalConfirm(proposal, owner: owner)
                    } else if self.feedbackOwner == started.id {
                        self.capsule.show(.note("nb.ai.star", resp.toast), for: 3.4)
                    }
                }
            }
        }
    }

    private func deliver(_ result: String, recognized: String, started: DictationTiming, meta: Meta?,
                         referenced: Bool = false, proposal: NBAIUnifiedProposal? = nil, note: String? = nil) {
        var text = result
        if Settings.current.stripShortTrailingPeriod, text.count <= 12, let last = text.last, "。.".contains(last) {
            text.removeLast()
        }
        started.finalized()
        if text.isEmpty { deliveryOrder.finish(started.id, .skipped) }
        refreshStatus()
        if testFile != nil {
            print("RESULT \(started.releaseMilliseconds)ms \(text)")
            replayText("FINAL", text)
            if testPastePID == nil || text.isEmpty {
                started.report(text.isEmpty ? "empty" : "replay", console: true)
                NSApp.terminate(nil)
                return
            }
        }
        guard !text.isEmpty else {
            started.report("empty")
            if let proposal {
                showProposalConfirm(proposal, owner: started.id)
            } else if feedbackOwner == started.id {
                capsule.show(.miss, for: 2.2)
            }
            return
        }

        let entry = HistoryEntry(id: started.id, text: text, date: started.date, seconds: meta?.seconds ?? 0,
                                 app: meta?.app ?? "", audio: meta?.audio, delivery: .waiting,
                                 raw: recognized, note: note)
        if testFile == nil { History.add(entry) }
        deliveryOrder.ready(started.id) { [weak self] decision in
            guard let self else { return }
            let destination: PasteFocus?
            switch decision {
            case .deliver(let anchored): destination = anchored
            case .retain: destination = nil
            }
            self.type(entry, from: destination, owner: started.id, timing: started,
                      recognized: recognized, join: true, proposal: proposal, beforePosting: referenced ? { [weak self] in
                          self?.reference(started.id, destination: meta?.destination) != nil
                      } : nil)
        }
    }

    // MARK: 粘贴

    private func prepareFocusRecovery(_ timing: DictationTiming, _ destination: PasteFocus) {
        let intent = hotkey.trackFocus()
        // 不在热键钩子里同步读取正文和窗口。若已离焦，绝不从新窗口补采。
        DispatchQueue.main.async { [weak self, weak timing] in
            guard let self, let timing, self.taskId == timing.id.uuidString, intent.untouched else { return }
            timing.focusRecovery = FocusRecovery(destination, intent: intent)
        }
    }

    private func anchored(_ captured: PasteFocus?) -> PasteFocus? {
        guard var captured, captured.target.editorHost != nil else { return captured }
        captured.stillAtEditor = hotkey.unchangedInput()
        return captured
    }

    private enum DeliverySource: String { case initial, menu, hotkey }

    private func repeatRecent() {
        guard phase == .idle else { Log.w("取消三连按重输：录音还在进行"); return }
        let owner = feedbackOwner
        recentRepeat.send(paste: { [weak self] entry, valid, destination in
            guard let self, self.phase == .idle, self.feedbackOwner == owner,
                  !self.deliveryOrder.contains(entry.id), !self.pasteFlow.contains(entry.id) else { return }
            let attempt = UUID()
            self.feedbackOwner = attempt
            self.type(entry, from: destination, owner: attempt, source: .hotkey, validating: valid)
        }, rejected: { [weak self] in
            guard let self, self.phase == .idle, self.feedbackOwner == owner else { return }
            Log.w("取消三连按重输：最近结果或输入位置无法确认，文字仍在历史")
            self.capsule.show(.note("exclamationmark.triangle", "请检查输入结果 · 菜单栏可复制"), for: 3)
        })
    }

    private func type(_ entry: HistoryEntry, from destination: PasteFocus?, owner: UUID,
                      timing: DictationTiming? = nil, recognized: String? = nil, join: Bool = false,
                      source: DeliverySource = .initial, proposal: NBAIUnifiedProposal? = nil,
                      validating: RetypeAction.Valid? = nil, beforePosting: (() -> Bool)? = nil) {
        if timing == nil {
            edits.finish()
            previousSentence.clear()
        }
        let recovery = destination == nil ? nil : timing?.focusRecovery
        var writeStarted = false
        let currentRound = { [weak self] in
            guard let self else { return false }
            return self.taskId == owner.uuidString && self.feedbackOwner == owner && !self.hotkey.paused
        }
        let valid = {
            if let recovery {
                if writeStarted { return recovery.matchesAfterPost() }
                return recovery.ready(currentRound: currentRound()) && validating?() != false
            }
            return destination?.matchesCurrent() == true && validating?() != false
        }
        let supported = destination != nil
        let replay = testFile != nil
        var outcome: DictationDeliveryOrder.Outcome = .notSent
        var orderFinished = false
        var savedPending = false
        var postedText = entry.text
        var observation: EditWatcher.PasteObservation?
        func finishOrder(_ result: DictationDeliveryOrder.Outcome) {
            guard !orderFinished, let timing else { return }
            orderFinished = true
            deliveryOrder.finish(timing.id, result)
        }
        timing?.pasteSubmitted = DictationTiming.now
        timing?.remoteDestination = destination?.target.isRustDesk == true
        pasteFlow.submit(entry.id, wait: supported ? Self.focusWait : 0, valid: { !supported || valid() }, recover: {
            if currentRound() { recovery?.advance() }
        }, send: { [weak self] report in
            guard let self else { return }
            if supported, !replay {
                let eligible = timing == nil ? History.canRetype(entry)
                    : History.items.contains { $0.id == entry.id && $0.delivery == .waiting }
                guard eligible else { report(.targetChanged); return }
                // 若在写调用中退出，重启后应显示结果未知。先写盘，再让宿主做最终校验。
                History.markDelivery(entry.id, .pending)
                savedPending = true
            }
            let joining = DictationTiming.now
            if join {
                let beforeText: String? = destination?.native?.textBeforeSelection ?? destination?.element.flatMap { el in
                    guard let state = EditWatcher.readableState(el) else { return nil }
                    let ns = state.value as NSString
                    let loc = max(0, min(state.selection.location, ns.length))
                    return ns.substring(to: loc)
                }
                if let beforeText {
                    postedText = self.joined(entry.text, after: beforeText)
                }
            }
            timing?.pasteJoinMS = Int(((DictationTiming.now - joining) * 1000).rounded())
            var usedClipboard = false
            Paster.paste(postedText, restore: Settings.current.restoreClipboard, destination: destination, validating: {
                valid() && (writeStarted || beforePosting?() != false)
            }, observe: {
                // 排队结束、实际发键前取原框快照。重输和选区编辑不建立新的听写样本。
                guard source == .initial, let destination, recognized != nil,
                      let check = EditWatcher.pasteObservation(for: postedText, at: destination) else { return nil }
                observation = check
                return check.matches
            }, confirmed: { value, caret in
                outcome = .confirmed(value: value, caret: caret)
                guard self.previousSentence.round == owner, Settings.current.canReferencePreviousSentence,
                      let target = SentenceTarget.capture(destination), self.previousSentence.target == target else { return }
                self.previousSentence.observed(owner, text: entry.text,
                    position: SentencePosition(target: target, value: value, caret: caret), now: DictationTiming.now)
            }, measure: { deliveryTiming in
                usedClipboard = deliveryTiming.viaClipboard
                timing?.pasteDelivery = deliveryTiming
            }, report: report)
            if !usedClipboard, destination?.native != nil {
                finishOrder(outcome)
            }
        }, measure: { timing?.pasteFocus = $0 }, report: { [weak self] status in
            guard let self else { return }
            let host = destination?.target.editorHost ?? (destination?.target.isRustDesk == true ? "rustdesk" : "other")
            let stage: String
            if let reason = status.recoveryReason { stage = reason }
            else {
                switch status {
                case .posted: stage = "posted"
                case .observed: stage = "observed"
                case .queued: stage = "queued"
                case .syncing: stage = "syncing"
                case .clipboardRestoreFailed: stage = "clipboard_restore_failed"
                default: stage = "waiting"
                }
            }
            Log.w("TEXT_DELIVERY source=\(source.rawValue) host=\(host) stage=\(stage)")
            if self.previousSentence.round == owner, status == .waitingForFocus || status.needsRecovery {
                self.previousSentence.clear()
            }
            if let reason = status.recoveryReason {
                finishOrder(.notSent)
                if !replay, timing != nil { History.markDelivery(entry.id, .notSent) }
                else if savedPending { History.markDelivery(entry.id, entry.delivery) }
                if self.feedbackOwner == owner { self.menuBar?.preferredRecovery = entry.id }
                timing?.report(reason, console: replay)
                if replay { exit(3) }
            } else if status == .posted {
                writeStarted = true
                outcome = .unconfirmed
                if destination?.native == nil || timing?.pasteDelivery?.viaClipboard == true {
                    finishOrder(.unconfirmed)
                }
                self.previousSentence.posted(owner)
                if !replay { History.markDelivery(entry.id, .unconfirmed) }
                timing?.report("posted", console: replay)
                self.lastPostedText = postedText
                if replay {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
                }
            } else if status == .observed {
                finishOrder(outcome)
                if !replay { History.markDelivery(entry.id, .confirmed) }
                timing?.report("observed", console: replay)
                // 新一轮按下即更新 taskId，越过长按阈值才更新反馈归属。
                if !replay, let recognized, self.feedbackOwner == owner, self.taskId == owner.uuidString {
                    if Settings.current.trackEdits, let observation {
                        self.edits.start(.init(recognized: recognized, typed: postedText, app: entry.app,
                                               audio: entry.audio, seconds: entry.seconds), verified: observation)
                    }
                    self.onboarding.heard(entry.text)
                }
            }

            guard !replay else { return }
            // 等焦点和排队期间保留进度。失败时把找回提示放在确认卡上，避免两条反馈相互覆盖。
            if let proposal, status == .posted || status.needsRecovery, self.canPresentProposal(for: owner) {
                var notice: String?
                if case .note(_, let text) = Capsule.Mode.pasteNotice(status) { notice = text }
                self.showProposalConfirm(proposal, owner: owner, notice: notice)
            } else {
                self.capsule.updatePasteFeedback(status,
                    isCurrent: self.feedbackOwner == owner && (self.phase == .idle || self.phase == .holding),
                    canShowNotice: self.phase == .idle)
            }
            self.refreshStatus()
        })
    }

    /// 光标紧跟在上一句后面、上一句末尾没标点（短句去了句号，或者识别就没给），这一句开头补个逗号，免得两句粘成一句。
    /// 光标前面不是上一句（手打的、换了输入框、读不到）就不补
    private func joined(_ text: String, after before: String) -> String {
        guard Settings.current.commaBetween, !lastPostedText.isEmpty, let first = text.first, first.isLetter || first.isNumber,
              before.hasSuffix(lastPostedText),
              let prev = before.last, prev.isLetter || prev.isNumber else { return text }
        let sep = prev.isASCII && first.isASCII ? " " : "，"
        Log.w("上一句末尾没标点，开头补「\(sep)」")
        return sep + text
    }

    // MARK: 菜单栏

    private func toggleVoiceInput() {
        hotkey.paused.toggle()
        if hotkey.paused {
            previousSentence.clear()
            dismissPendingProposal()
            cancelPendingEdit()
        }
        Log.w(hotkey.paused ? "暂停语音输入" : "恢复语音输入")
        if hotkey.paused, phase != .idle { cancelRecording("暂停") }
        refreshStatus()
    }

    func resumeVoiceInput() {
        if hotkey.paused { toggleVoiceInput() }
    }

    // 菜单和演示入口都由 AppKit 主线程调用。输入链路本身不要求切换执行器。
    private func openWindow(_ tab: SettingsWindow.Tab, quoting entry: HistoryEntry? = nil) {
        MainActor.assumeIsolated {
            if let entry { settingsWindow.quote(entry) }
            else { settingsWindow.show(tab) }
        }
    }

    private func setupMenuBar() {
        let m = MenuBar()
        m.anchorForRetype = { [weak self] in self?.anchored($0) }
        m.onPause = { [weak self] in self?.toggleVoiceInput() }
        m.onReconnect = { [weak self] in self?.connect() }
        m.onSettings = { [weak self] in self?.openWindow(.settings) }
        m.onHistory = { [weak self] in self?.openWindow(.history) }
        m.onAI = { [weak self] in self?.openWindow(.ai) }
        m.onCorrect = { [weak self] entry in self?.openWindow(.ai, quoting: entry) }
        m.retypeIsCurrent = { [weak self] entry in
            guard let self, self.phase == .idle, !self.deliveryOrder.contains(entry.id), !self.pasteFlow.contains(entry.id) else { return { false } }
            let owner = UUID()
            self.feedbackOwner = owner
            return { [weak self] in
                guard let self else { return false }
                return self.phase == .idle && self.feedbackOwner == owner
            }
        }
        m.onRetype = { [weak self] entry, valid, destination in
            guard let self, self.phase == .idle, !self.deliveryOrder.contains(entry.id), !self.pasteFlow.contains(entry.id) else { return }
            let owner = UUID()
            self.feedbackOwner = owner
            self.type(entry, from: destination, owner: owner, source: .menu, validating: valid)
        }
        m.onRetypeCancelled = { [weak self] entry in
            guard let self, self.phase == .idle, !self.deliveryOrder.contains(entry.id), !self.pasteFlow.contains(entry.id) else { return }
            self.menuBar?.preferredRecovery = entry.id
            self.feedbackOwner = UUID()
            self.capsule.updatePasteFeedback(.targetChanged, isCurrent: true)
            self.refreshStatus()
        }
        m.onAccess = { [weak self] in self?.onboarding.show() }
        m.onLocalNetwork = {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
        }
        menuBar = m
        refreshStatus()
    }

    var voiceStatus: MenuBar.Status {
        if hotkey.paused { return .paused }
        if !hotkey.installed && !(demo != nil && AXIsProcessTrusted()) { return .needsAccess }
        if demo == nil && !Onboarding.micOK { return .needsMicrophone }
        if client.connected { return .ready }
        return localNetworkBlocked ? .noLocalNetwork : .offline
    }

    private var lastVoiceStatus: MenuBar.Status?

    private func refreshStatus() {
        guard let menuBar else { return }
        var st = MenuBar.State()
        st.status = voiceStatus
        if lastVoiceStatus != st.status {
            lastVoiceStatus = st.status
            NotificationCenter.default.post(name: .voiceStatusChanged, object: nil)
        }
        st.recording = phase == .recording || phase == .finishing
        st.thinking = !releasedAt.isEmpty || polishing > 0 || pasteFlow.isBusy
        menuBar.update(st)
    }

    static func setLoginItem(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.w("登录项设置失败 \(error.localizedDescription)")
        }
        Log.w("登录项状态 \(SMAppService.mainApp.status.rawValue)")
    }

    // MARK: SettingsHost

    var isConnected: Bool { client?.connected ?? false }
    var needsLocalNetwork: Bool { localNetworkBlocked }
    var latency: Double? { client?.latency }
    func testConnection(_ done: @escaping (Double?) -> Void) {
        guard client.connected else {
            connect()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.client.ping(done) ?? done(nil) }
            return
        }
        client.ping(done)
    }

    func captureHotkey(_ done: @escaping (UInt16?) -> Void) -> Bool {
        guard hotkey.installed else { return false }
        hotkey.beginCapture(done)
        return true
    }

    func cancelHotkeyCapture() { hotkey.cancelCapture() }

    // MARK: 不用麦克风，把音频文件按实时节奏走一遍同样的发送路径（预览也走）

    private func replayText(_ stage: String, _ text: String, note: String? = nil) {
        var fields = ["text": text]
        fields["note"] = note
        if let data = try? JSONSerialization.data(withJSONObject: fields),
           let row = String(data: data, encoding: .utf8) {
            print("REPLAY_\(stage) \(row)")
        }
    }

    private func runFileTest(_ path: String) {
        guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)),
              let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buf)) != nil,
              let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: file.processingFormat, to: out),
              let dst = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: AVAudioFrameCount(Double(file.length) * 16000 / file.processingFormat.sampleRate + 64))
        else { print("读不了 \(path)"); exit(1) }
        var fed = false
        var err: NSError?
        conv.convert(to: dst, error: &err) { _, st in
            if fed { st.pointee = .endOfStream; return nil }
            fed = true; st.pointee = .haveData; return buf
        }
        let all = Array(UnsafeBufferPointer(start: dst.floatChannelData![0], count: Int(dst.frameLength)))
        func go() {
            guard client.connected else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { go() }
                return
            }
            if let pid = testPastePID {
                let front = NSWorkspace.shared.frontmostApplication
                guard front?.processIdentifier == pid, front?.bundleIdentifier == "com.newbaselab.nbime.focus-fixture",
                      let destination = PasteFocus.capture(app: front), destination.element != nil,
                      destination.matchesCurrent() else {
                    print("测试输入框未就绪"); exit(3)
                }
                frontDestination = destination
            }
            let down = DictationTiming.now
            beginSentence(beginTiming(pressed: down), pressed: down)
            startTime = Date().timeIntervalSince1970
            recordingConnectionLost = false
            let began = Date()
            phase = .recording
            startPreview()
            var i = 0
            Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] t in
                guard let self else { return }
                let end = min(i + 1600, all.count)
                self.handleSamples(Array(all[i..<end]))
                i = end
                if i >= all.count {
                    t.invalidate()
                    let released = DictationTiming.now
                    self.recordingTiming?.release(at: released)
                    self.draft.stop()
                    let hold = max(0, released - self.pressedAt)
                    print("RELEASE \(String(format: "%.1f", Date().timeIntervalSince(began)))s")
                    self.phase = .finishing
                    self.finishTask(self.taskId, hold: hold)
                }
            }
        }
        go()
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { print("超时"); exit(2) }
    }

    // MARK: 润色实测：--polish-test <文件>，一行一句，每句跑一遍各档组合，一行一个 JSON。
    // 不开隧道，用已经开着的（客户端开着就有）

    private func runPolishTest(_ path: String) {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { print("读不了 \(path)"); exit(1) }
        let lines = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
        let levels: [Polish.Level] = [.off, .mid, .strong]
        var combos = levels.flatMap { c in levels.map { (c, $0) } }.filter { $0.0 != .off || $0.1 != .off }
        if let only = arg("--levels") {   // 比如 --levels 中中,强强
            combos = combos.filter { only.contains($0.0.name + $0.1.name) }
        }
        // 同一组合的连着跑，前缀缓存用得上（实际使用时设置不变，也是这样）
        var jobs = combos.flatMap { c in lines.map { (c, $0) } }
        func next() {
            guard !jobs.isEmpty else { exit(0) }
            let ((c, f), line) = jobs.removeFirst()
            let t = Date()
            Polish.run(line, clean: c, format: f, hotwords: Settings.hotwordList()) { out, note in
                let row: [String: Any] = ["clean": c.name, "format": f.name, "raw": line, "out": out, "note": note,
                                          "sec": (Date().timeIntervalSince(t) * 100).rounded() / 100]
                if let d = try? JSONSerialization.data(withJSONObject: row), let s = String(data: d, encoding: .utf8) { print(s) }
                fflush(stdout)
                next()
            }
        }
        next()
    }

    // MARK: 改字记录实测：--edit-test <刚输入的字> [--seconds N]
    // 假装刚把这段字粘进了当前焦点的输入框，盯 N 秒（默认 8）后按最后的样子记一条，只写日志

    private func runEditTest(_ typed: String) {
        EditLog.dryRun = true
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        edits.startTest(.init(recognized: typed, typed: typed, app: app, audio: nil, seconds: 0))
        let secs = arg("--seconds").flatMap(Double.init) ?? 8
        DispatchQueue.main.asyncAfter(deadline: .now() + secs) {
            self.edits.finish()
            NSApp.terminate(nil)
        }
    }

    // MARK: 截图用：--demo <界面>

    private func runDemo(_ what: String) {
        let text = "我们这一轮把 NB 输入法做成正式产品，说话的时候能实时看到文字，"
        let long = text + "松开以后再一次性修正，这样等的时候心里有底。还有一点，预览也要带热词，不然 ClawChat 会被听成 Clochat，所以短片段也要过一遍抄热词的检测"
        let wobble = { [weak self] in
            var t = 0.0
            Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
                t += 0.05
                self?.capsule.setLevel(Float(0.15 + 0.75 * abs(sin(t * 7.3) * sin(t * 2.1 + 1))))
            }
        }
        switch what {
        case "listen": capsule.showListening(); wobble()
        case "quiet": capsule.showListening()
        case "preview": capsule.showListening(); wobble(); capsule.setPreview(text)
        case "long": capsule.showListening(); wobble(); capsule.setPreview(long)
        case "stream":
            capsule.showListening(); wobble()
            let parts = ["说话的时候", "说话的时候，文字会跟着出现。", "说话的时候，文字会跟着出现。前面的内容保持稳定，",
                         "说话的时候，文字会跟着出现。前面的内容保持稳定，只有新增和修正的部分轻轻浮现。",
                         "说话的时候，文字会跟着出现。前面的内容保持稳定，只有新增和修正的部分轻轻浮现。说得更长时，文字平滑向上滚动。"]
            for (i, part) in parts.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8 + Double(i) * 2) { self.capsule.setPreview(part) }
            }
        case "think": capsule.showListening(); capsule.setPreview(text + "松开以后再一次性休整"); capsule.showThinking()
        case "done": capsule.show(.done(55), for: 600)
        case "paste-wait": capsule.updatePasteFeedback(.waitingForFocus, isCurrent: true)
        case "paste-posted": capsule.updatePasteFeedback(.posted, isCurrent: true)
        case "paste-cancelled": capsule.updatePasteFeedback(.targetChanged, isCurrent: true)
        case "miss": capsule.show(.miss, for: 600)
        case "offline": capsule.show(.offline, for: 600)
        case "nosound": capsule.show(.note("mic.slash", "没听到声音 · \(InputDevices.defaultName ?? "麦克风")"), for: 600)
        case "morph":
            // 录屏看变形：长出来 → 展开 → 识别中 → 已输入 → 缩回去
            capsule.showListening(); wobble()
            let steps: [(Double, () -> Void)] = [
                (1.6, { self.capsule.setPreview(text) }),
                (3.4, { self.capsule.setPreview(long) }),
                (5.0, { self.capsule.showThinking() }),
                (6.4, { self.capsule.show(.done(55), for: 1.6) }),
            ]
            for (t, f) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        case "onboarding": onboarding.show()
        case "menu": DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.menuBar?.popUp() }
        default:
            if what.hasPrefix("settings:"), let i = Int(what.dropFirst(9)), let tab = SettingsWindow.Tab(rawValue: i) {
                openWindow(tab)
            }
        }
    }
}

private extension AppController {
    func readRemoteSelection(_ timing: DictationTiming, anchor: @escaping () -> Bool, unchanged: @escaping () -> Bool,
                             request: @escaping (String, @escaping (String?) -> Void) -> Void) {
        let settings = Settings.current
        timing.checkingRemoteSelection = true
        request("GET " + timing.id.uuidString) { [weak self, weak timing] reply in
            guard let self, let timing, self.recordingTiming === timing, timing.checkingRemoteSelection else { return }
            timing.checkingRemoteSelection = false
            guard unchanged(), anchor(), Settings.current.voiceEditing, settings.connectionKey == Settings.current.connectionKey else {
                self.cancelRecording("远程焦点变化")
                return
            }
            if reply == "EMPTY" {
                if self.phase == .recording { self.capsule.showListening(aiMode: timing.isAIMode) }
                return
            }
            guard let reply, let text = RemoteSelection.decode(reply) else {
                self.cancelRecording("远程选区不可用")
                self.capsule.show(.note("pencil.slash", "无法核对远程选区 · 未输入"), for: 2)
                return
            }
            var edit = VoiceEdit(editor: nil, unchanged: unchanged, services: VoiceEdit.endpoints(settings),
                                 connectionKey: settings.connectionKey)
            edit.remote = RemoteSelection(text: text, id: timing.id, current: anchor, exchange: request)
            timing.voiceEdit = edit
            self.hotkey.cancelRepeat()
            self.recentRepeat.cancel()
            if self.phase == .recording { self.showEditPanel("你想怎么改？", text: text) }
        }
    }

    func clearEditChoices() {
        reviewRound = nil
        editChoiceTimer?.invalidate()
        editChoiceTimer = nil
        if pendingProposal == nil {
            hotkey.hitsEditChoices = nil
            if capsule.hasEditChoices && feedbackOwner != pendingEdit { capsule.hide() }
        }
    }

    // MARK: AI 记忆 / 输入习惯写入确认（与 iPhone 端对齐，防止 ASR 听错直接污染 memory.md）

    private func proposalDisplay(_ proposal: NBAIUnifiedProposal) -> (title: String, detail: String, action: String, shortNote: String) {
        switch proposal {
        case .memory(let entry, let summary, let hotwords):
            let hw = hotwords.isEmpty ? "" : "（热词：\(hotwords.joined(separator: "、"))）"
            return ("确认写入个人记忆？", entry + hw, "记住", summary.isEmpty ? entry : summary)
        case .rule(let draft, let summary):
            let body = "「\(draft.name)」\(draft.trigger) → \(draft.exampleOutput.isEmpty ? draft.instruction : draft.exampleOutput)"
            return ("确认保存输入习惯？", body, "保存", summary.isEmpty ? "保存「\(draft.name)」" : summary)
        case .deleteRule(let name, let summary):
            return ("确认删除输入习惯？", "「\(name)」", "删除", summary.isEmpty ? "删除「\(name)」" : summary)
        }
    }

    private func canPresentProposal(for owner: UUID) -> Bool {
        phase == .idle && !hotkey.paused && feedbackOwner == owner && taskId == owner.uuidString
    }

    func showProposalConfirm(_ proposal: NBAIUnifiedProposal, owner: UUID, notice: String? = nil) {
        // 延迟显示的旧提案不能覆盖新录音或接管它的快捷键。
        guard canPresentProposal(for: owner) else {
            if feedbackOwner == owner { capsule.hideThinkingIfNeeded() }
            return
        }
        dismissPendingProposal(hideCapsule: false)
        pendingProposal = (proposal, owner)
        let info = proposalDisplay(proposal)
        Log.w("AI 提案待确认（\(info.title)）")
        hotkey.hitsEditChoices = { [weak self] in self?.capsule.hitsEditChoices(at: $0) == true }
        capsule.showEditChoices(
            prompt: notice.map { $0 + "\n" + info.title } ?? info.title,
            labels: [info.action, "取消"], state: .proposal(detail: info.detail)
        ) { [weak self] index in
            guard let self else { return }
            if index == 0 {
                self.confirmPendingProposal()
            } else {
                self.dismissPendingProposal(showNotice: true)
            }
        }
        pendingProposalTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            self?.dismissPendingProposal(hideCapsule: true)
        }
    }

    func confirmPendingProposal() {
        guard let pendingProposal, canPresentProposal(for: pendingProposal.owner),
              capsule.isShowingProposal else { dismissPendingProposal(); return }
        dismissPendingProposal(hideCapsule: false)
        let note = AIAssistant.applyProposal(pendingProposal.value)
        capsule.show(.note("nb.ai.star", note), for: 2.8)
    }

    func dismissPendingProposal(hideCapsule: Bool = true, showNotice: Bool = false) {
        pendingProposalTimer?.invalidate()
        pendingProposalTimer = nil
        let had = pendingProposal != nil
        pendingProposal = nil
        if reviewRound == nil {
            hotkey.hitsEditChoices = nil
        }
        guard had, capsule.isShowingProposal else { return }
        Log.w("AI 提案未写入（已忽略或超时）")
        if showNotice {
            capsule.show(.note("nb.ai.star", "已取消，未作更改"), for: 1.8)
        } else if hideCapsule && reviewRound == nil && pendingEdit == nil {
            capsule.hide()
        }
    }

    // 追改继承原始快照，但旧 ASR、模型、按钮、计时器和投递回调不能复用。
    func cancelPendingEdit(keepingPanel: Bool = false) {
        func discard(_ id: UUID) {
            deliveryOrder.finish(id, .skipped)
            if feedbackOwner == id {
                feedbackOwner = nil
                if !keepingPanel { capsule.hide() }
            }
        }
        if let pendingEdit {
            clearEditChoices()
            self.pendingEdit = nil
            discard(pendingEdit)
        }
        for (key, timing) in releasedAt where timing.voiceEdit != nil {
            releasedAt[key] = nil
            finalFrames[key] = nil
            taskAudio[key] = nil
            taskMeta[key] = nil
            taskContext[key] = nil
            taskASRHotwords[key] = nil
            plainOf[key] = nil
            retryClients.removeValue(forKey: key)?.stop()
            discard(timing.id)
        }
    }

    enum EditInput {
        case speech(String), resume, confirm, pick(Int), previous
    }

    func activeReview() -> DictationTiming? {
        guard let timing = reviewRound, phase == .idle, timing.id == pendingEdit,
              feedbackOwner == timing.id, taskId == timing.id.uuidString, capsule.hasEditChoices,
              !hotkey.paused, timing.voiceEdit?.valid(for: Settings.current) == true else { return nil }
        return timing
    }

    func finishEmptyEdit(_ timing: DictationTiming, _ edit: VoiceEdit) {
        timing.report("edit_empty")
        if edit.review.waiting && taskId == timing.id.uuidString && feedbackOwner == timing.id {
            runVoiceEdit(edit, input: .resume, timing: timing)
        } else {
            deliveryOrder.finish(timing.id, .skipped)
            if feedbackOwner == timing.id { capsule.hide() }
        }
        refreshStatus()
    }

    func editKey(_ code: UInt16) -> Bool {
        if let pendingProposal {
            guard canPresentProposal(for: pendingProposal.owner), capsule.isShowingProposal else {
                dismissPendingProposal()
                return false
            }
            if code == 36 || code == 18 {
                confirmPendingProposal()
                return true
            }
            if code == 53 || code == 19 {
                dismissPendingProposal(showNotice: true)
                return true
            }
            return false
        }
        guard reviewRound != nil || (code == 53 && capsule.hasEditChoices) else { return false }
        let digits: [UInt16] = [18, 19, 20, 21, 23]
        guard code == 53 || code == 36 || code == 2 || code == 123 || digits.contains(code) else { return false }
        if code == 53 {
            if recordingTiming?.voiceEdit != nil {
                cancelRecording("取消选区编辑")
                return true
            }
            if capsule.hasEditChoices, let id = feedbackOwner,
               pendingEdit == id || releasedAt.values.contains(where: { $0.id == id && $0.voiceEdit != nil }) {
                cancelPendingEdit()
                return true
            }
        }
        guard let timing = activeReview(), let edit = timing.voiceEdit else { return false }
        if let index = digits.firstIndex(of: code), edit.review.options.indices.contains(index) {
            runVoiceEdit(edit, input: .pick(index), timing: timing)
        } else if code == 36 {
            // 和短按一致，等待选项时不写回，也不把回车传给宿主。
            if edit.review.canConfirm { runVoiceEdit(edit, input: .confirm, timing: timing) }
        } else if edit.review.canConfirm, code == 2 {
            editShowsComparison.toggle()
            runVoiceEdit(edit, input: .resume, timing: timing)
        } else if edit.review.canConfirm, code == 123, edit.review.versions.count > 1 {
            runVoiceEdit(edit, input: .previous, timing: timing)
        } else { return false }
        return true
    }

    func showEditPanel(_ prompt: String, text: String, processing: Bool = false) {
        capsule.showEditChoices(prompt: prompt, labels: [], document: SelectionPreview.text(text),
                                state: processing ? .processing : .listening)
    }

    func showReview(_ timing: DictationTiming, edit: VoiceEdit, note: String = "") {
        guard let original = edit.original else { return }
        editChoiceTimer?.invalidate()
        timing.voiceEdit = edit
        reviewRound = timing
        let review = edit.review
        hotkey.hitsEditChoices = { [weak self] in self?.capsule.hitsEditChoices(at: $0) == true }
        if !review.options.isEmpty {
            capsule.showEditChoices(prompt: review.prompt, labels: review.options.map(\.label)) { [weak self, weak timing] index in
                guard let self, let timing, self.reviewRound === timing else { return }
                guard let index, self.activeReview() != nil else { self.cancelPendingEdit(); return }
                self.runVoiceEdit(edit, input: .pick(index), timing: timing)
            }
        } else if let version = review.versions.last {
            let doc = SelectionPreview.text(version.text, comparedTo: original, showDeletions: editShowsComparison)
            let hint = review.proposal.map { "替换后再确认：\(proposalDisplay($0).shortNote)" }
            capsule.showEditChoices(prompt: note.isEmpty ? (hint ?? "") : note, labels: [], document: doc, state: .review)
        }
        let deadline = DictationTiming.now + 60
        editChoiceTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self, weak timing] timer in
            guard let self, let timing, self.reviewRound === timing else { timer.invalidate(); return }
            if DictationTiming.now >= deadline || self.activeReview() == nil { self.cancelPendingEdit() }
        }
    }

    func runVoiceEdit(_ edit: VoiceEdit, input: EditInput, timing: DictationTiming) {
        let id = timing.id
        guard deliveryOrder.contains(id) else { return }
        pendingEdit = id
        let valid = { [weak self] in
            guard let self, self.pendingEdit == id, self.feedbackOwner == id, self.taskId == id.uuidString,
                  self.phase == .idle, !self.hotkey.paused else { return false }
            return edit.valid(for: Settings.current)
        }
        func stop(_ message: String) {
            guard pendingEdit == id else { return }
            clearEditChoices()
            pendingEdit = nil
            deliveryOrder.finish(id, .notSent)
            Log.w("选区编辑结束：\(message)")
            timing.report("edit_cancelled")
            refreshStatus()
            if feedbackOwner == id { capsule.show(.note("pencil.slash", message), for: 2.2) }
        }
        guard let original = edit.original, let source = edit.currentText else {
            stop("此选区不支持编辑")
            return
        }
        guard valid() else { stop("选区已变 · 未修改"); return }

        func apply(_ result: String) {
            let deferredProposal = edit.review.proposal
            timing.finalized()
            guard result != original else { stop("无需修改"); return }
            clearEditChoices()
            capsule.showThinking(editing: true)
            guard result.count <= 3000, edit.acceptsEdit(result) else { stop("结果不适合此选区"); return }
            deliveryOrder.ready(id) { [weak self] decision in
                guard let self else { return }
                guard case let .deliver(destination?) = decision, valid() else { stop("选区已变 · 未修改"); return }
                timing.pasteSubmitted = DictationTiming.now
                if let remote = edit.remote {
                    guard destination.target.isRustDesk else { stop("远程会话已变"); return }
                    timing.remoteDestination = true
                    remote.commit(result) { [weak self] response in
                        guard let self, self.pendingEdit == id else { return }
                        self.pendingEdit = nil
                        let refused = response == "STALE"
                        self.deliveryOrder.finish(id, refused ? .notSent : .unconfirmed)
                        timing.report(response == "POSTED" ? "posted" : refused ? "edit_cancelled" : "edit_unknown")
                        self.refreshStatus()
                        guard self.feedbackOwner == id else { return }
                        if response == "POSTED" {
                            if let deferredProposal {
                                self.showProposalConfirm(deferredProposal, owner: id)
                            } else {
                                self.capsule.show(.note("checkmark", "已发送到 Windows"), for: 1.4)
                            }
                        } else {
                            self.capsule.show(.note("pencil.slash", refused ? "远程选区已变 · 未修改" : "请核对远程结果"), for: 2)
                        }
                    }
                    return
                }
                guard edit.hasLocalTarget else { stop("此选区不支持编辑"); return }
                func posted() {
                    if self.pendingEdit == id { self.pendingEdit = nil }
                    self.deliveryOrder.finish(id, .unconfirmed)
                    timing.report("posted")
                    self.refreshStatus()
                    // 已提交不等于宿主已接受。仅回读确认，不再尝试第二次投递。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                        guard let self, self.feedbackOwner == id else { return }
                        // 短按新热键只更新 taskId，不会接管面板。此时需收掉旧的「编辑中」。
                        guard self.taskId == id.uuidString else { self.capsule.hide(); return }
                        let observed = edit.confirmWritten(result)
                        if observed { timing.report("observed") }
                        if let deferredProposal {
                            self.showProposalConfirm(deferredProposal, owner: id, notice: observed ? nil : "请核对编辑结果")
                        } else if observed {
                            self.capsule.show(.note("checkmark", "已编辑 · ⌘Z 撤销"), for: 1.4)
                        } else {
                            self.capsule.show(.note("pencil", "请核对编辑结果"), for: 2)
                        }
                    }
                }
                func pasteFallback() {
                    // Electron / Chromium / WebKit / Flutter / Qt 等输入框不响应 AXSelectedText，沿用听写的串行粘贴替换选区。
                    Paster.paste(result, restore: true, destination: destination, validating: valid,
                                 measure: { timing.pasteDelivery = $0 }) { status in
                        if status == .posted { posted() }
                        else if status.needsRecovery { stop("未能粘贴 · 未修改") }
                        else if status == .clipboardRestoreFailed {
                            self.capsule.updatePasteFeedback(status, isCurrent: self.feedbackOwner == id && self.taskId == id.uuidString)
                        }
                    }
                }
                if destination.target.editorHost == nil, edit.canWriteViaAX, let editor = edit.nativeEditor {
                    var focus = destination
                    focus.native = editor
                    var attempted = false
                    var observed = false
                    var recovery = false
                    Paster.editSelection(result, destination: focus, validating: valid) { status in
                        if status == .posted { attempted = true }
                        else if status == .observed { observed = true }
                        else if status.needsRecovery { recovery = true }
                    }
                    if recovery {
                        stop("选区已变 · 未修改")
                    } else if attempted && !observed && editor.selectionUnchanged() {
                        // 宿主静默忽略了 AXSelectedText 且原文纹丝未动，安全降级走一次剪贴板粘贴。
                        Log.w("AX 选区写入未生效且原文未变，改用剪贴板粘贴替换")
                        pasteFallback()
                    } else if attempted || observed {
                        posted()
                    }
                } else {
                    pasteFallback()
                }
            }
        }
        func preview(_ result: String, instruction: String, proposal: NBAIUnifiedProposal? = nil) {
            guard result != original else {
                stop(edit.review.versions.isEmpty ? "内容无变化" : "已还原原文")
                return
            }
            guard result.count <= 3000, edit.acceptsEdit(result) else { stop("结果不适合此选区"); return }
            var next = edit
            next.review.options = []
            next.review.proposal = proposal
            if result != source {
                next.review.versions.append((result, instruction))
                if next.review.versions.count > 20 { next.review.versions.removeFirst() }
            }
            editShowsComparison = false
            showReview(timing, edit: next)
        }
        func choose(_ index: Int) {
            guard edit.review.options.indices.contains(index) else { stop("已取消编辑"); return }
            preview(edit.review.options[index].text, instruction: edit.review.prompt, proposal: edit.review.proposal)
        }
        func previous() {
            var back = edit
            back.review.options = []
            back.review.proposal = nil
            if back.review.versions.count > 1 { back.review.versions.removeLast() }
            showReview(timing, edit: back)
        }

        let command: String
        switch input {
        case .resume: showReview(timing, edit: edit); return
        case .confirm:
            guard edit.review.canConfirm else { stop("请先选择"); return }
            apply(source)
            return
        case .previous: previous(); return
        case .pick(let i): choose(i); return
        case .speech(let spoken): command = spoken
        }
        let words = command.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。！？!?.")))
        if edit.review.canConfirm {
            if ["就用这版", "确认替换", "就这样吧"].contains(words) { apply(source); return }
            if ["上一稿", "回到上一稿", "回到上一版"].contains(words) { previous(); return }
        }
        if !edit.review.options.isEmpty {
            if let index = edit.review.choice(words) { choose(index) }
            else if ["取消", "不用改", "算了", "取消修改"].contains(words) { stop("已取消编辑") }
            else { showReview(timing, edit: edit) }
            return
        }
        func resolve(_ action: VoiceEdit.Action, proposal: NBAIUnifiedProposal? = nil) {
            switch action {
            case .stop(let message):
                if edit.review.canConfirm && message != "已取消编辑" { showReview(timing, edit: edit, note: message) }
                else { stop(message) }
            case .replace(let result): preview(result, instruction: command)
            case .rewrite: stop("改写失败 · 原文已保留")
            case let .choose(prompt, options):
                guard (2...5).contains(options.count), Set(options.map(\.label)).count == options.count,
                      options.allSatisfy({ !$0.label.isEmpty && $0.text.count <= 3000 && edit.acceptsEdit($0.text) }) else {
                    stop("候选不适合此选区")
                    return
                }
                var next = edit
                next.review.options = options
                next.review.proposal = proposal
                next.review.prompt = prompt
                showReview(timing, edit: next)
            }
        }
        let action = VoiceEdit.action(command, source: source)
        if case .rewrite(let instruction) = action {
            guard !edit.services.isEmpty else { stop("请检查编辑服务设置"); return }
            polishing += 1
            refreshStatus()
            // 统一接入跨端 AI Agent 内核：选区改写同步具备「改写 + 沉淀记忆/输入习惯 + 缺工具如实拦截」能力，
            // 同时完整保留原有的多候选选择、预览对照、短按/回车确认、长按追改、D 切换对照与 Esc 取消。
            let candidateCount = VoiceEdit.requestedCandidateCount(instruction)
            let clipboard = NSPasteboard.general.string(forType: .string)
            let aiContext = NBAIUnifiedContext(
                platform: "mac",
                instruction: instruction,
                selectedText: source,
                beforeContext: edit.selectionContext.before,
                afterContext: edit.selectionContext.after,
                clipboardText: clipboard,
                memory: MemoryStore.load(),
                hotwords: Settings.hotwordList(),
                sceneRules: AIAssistant.SceneRuleStore.load(),
                appName: frontApp,
                candidateCount: candidateCount,
                currentTimeCST: NBAIUnifiedContext.shanghaiNowString()
            )
            AIAssistant.execute(context: aiContext, services: edit.services) { [weak self] result in
                guard let self else { return }
                self.polishing -= 1
                self.refreshStatus()
                guard self.pendingEdit == id else { return }
                guard valid() else { stop("选区已变 · 未修改"); return }
                switch result {
                case .failure(let err):
                    Log.w("选区 AI 改写失败：\(err.localizedDescription)")
                    stop("AI 处理失败 · 原文已保留")

                case .success(let resp):
                    if let missing = resp.missingTool {
                        Log.w("选区 AI 缺失工具：\(missing.toolName)（\(missing.toolTitle)）— \(missing.reason)")
                        AIAssistant.MissingToolLogStore.record(missing, instruction: instruction, contextSnippet: source)
                        clearEditChoices()
                        self.pendingEdit = nil
                        self.deliveryOrder.finish(id, .skipped)
                        timing.report("ai_missing_tool")
                        if self.feedbackOwner == id {
                            self.capsule.show(.note("nb.warn.star", resp.toast), for: 4.2)
                        }
                        return
                    }

                    // 桌面端与移动端对齐：记忆/输入习惯不再静默写入，需用户显式确认，防止 ASR 听错污染 memory.md。
                    let proposal = resp.proposal

                    switch resp.textOp {
                    case .replaceSelection(let rewritten), .insertText(let rewritten):
                        guard rewritten != original else {
                            if let proposal {
                                clearEditChoices()
                                self.pendingEdit = nil
                                self.deliveryOrder.finish(id, .skipped)
                                self.showProposalConfirm(proposal, owner: id)
                            } else {
                                stop(edit.review.versions.isEmpty ? "内容无变化" : "已还原原文")
                            }
                            return
                        }
                        guard rewritten.count <= 3000, edit.acceptsEdit(rewritten) else {
                            stop("结果不适合此选区")
                            return
                        }
                        var next = edit
                        next.review.options = []
                        if rewritten != source {
                            next.review.versions.append((rewritten, instruction))
                            if next.review.versions.count > 20 { next.review.versions.removeFirst() }
                        }
                        self.editShowsComparison = false
                        next.review.proposal = proposal
                        self.showReview(timing, edit: next)

                    case .chooseCandidates(let prompt, let options):
                        let mapped = options.map { VoiceEdit.Option(label: $0, text: $0) }
                        resolve(.choose(prompt: prompt, options: mapped), proposal: proposal)

                    case .none:
                        clearEditChoices()
                        self.pendingEdit = nil
                        self.deliveryOrder.finish(id, .skipped)
                        if let proposal {
                            self.showProposalConfirm(proposal, owner: id)
                        } else if self.feedbackOwner == id {
                            self.capsule.show(.note("nb.ai.star", resp.toast), for: 3.4)
                        }
                    }
                }
            }
        } else {
            resolve(action)
        }
    }
}
