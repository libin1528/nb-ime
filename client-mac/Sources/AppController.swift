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
    private lazy var capsule = Capsule()
    private var menuBar: MenuBar?
    private var cachedAgentDue = false
    private lazy var settingsWindow = SettingsWindow(host: self)
    private lazy var onboarding = Onboarding()
    private let edits = EditWatcher()

    private var phase = Phase.idle { didSet { phaseAt = Date() } }
    private var phaseAt = Date()
    private var taskId = ""
    private var startTime = 0.0
    private var pressedAt: TimeInterval = 0
    private var adaptiveTail = AdaptiveTail()
    private var softAGC = AudioPreprocess.SoftAGC()
    private var inputContext = InputContext.empty
    private var pending: [Float] = []
    private var recordingConnectionLost = false
    private var peakLevel: Float = 0
    private var showingMicWarning = false
    private var switchAfterRelease: InputDevice?
    private var frontApp = ""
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
            netWatch.onPath = { [weak self] in self?.reconnect.pathChanged(online: $0) }
            netWatch.onWake = { [weak self] in self?.reconnect.woke() }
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
        recorder.onSamples = { [weak self] in self?.handleSamples($0) }
        recorder.onSilence = { [weak self] device in
            guard let self, self.phase == .recording, self.peakLevel == 0 else { return }
            Log.w("按住时未收到声音：\(device.name)")
            self.showMicWarning(device)
        }
        recorder.onFailure = { [weak self] error in
            guard let self else { return }
            let silentInput = self.phase == .recording && self.peakLevel == 0 ? self.recorder.input : nil
            self.cancelRecording("麦克风恢复失败")
            if let device = silentInput, !device.isBuiltIn { self.showMicWarning(device) }
            else { self.capsule.show(.note("mic.slash", error.localizedDescription), for: 3) }
        }
        InputDevices.watch()
        hotkey.hitsLocalButton = { [weak self] point in self?.capsule.hitsMicrophoneButton(at: point) == true }
        recorder.prepare()
        hotkey.onDown = { [weak self] in self?.hotkeyDown() }
        hotkey.onUp = { [weak self] in self?.hotkeyUp() }
        hotkey.tapThreshold = { Settings.current.holdThreshold }
        hotkey.onRepeatPrepare = { [weak self] in
            guard let self else { return }
            guard self.phase == .holding || self.phase == .idle,
                  let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  let element = RecentRepeat.Context.focused(in: pid) else { self.recentRepeat.cancel(); return }
            self.recentRepeat.prepare(expectedPID: pid, expectedElement: element)
        }
        hotkey.onRepeat = { [weak self] in self?.repeatRecent() }
        hotkey.onOtherKey = { [weak self] in
            guard let self, self.phase == .holding || self.phase == .recording else { return }
            // 按住热键时又按了别的键 = 在用快捷键，不是在说话
            self.cancelRecording("组合键")
        }
        onboarding.onDone = { [weak self] in self?.refreshStatus() }
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.settingsChanged()
        }
        NotificationCenter.default.addObserver(forName: .hotwordsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshAgentDue()
        }
        NotificationCenter.default.addObserver(forName: .historyChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshAgentDue()
        }
        if let demo {
            runDemo(demo)
            return
        }
        capsule.onContextMenu = { [weak self] in self?.menuBar?.contextMenu() }
        refreshAgentDue()
        capsule.showIdleIfPersistent()
        if !s.onboarded || !Onboarding.micOK || !Onboarding.accessOK {
            onboarding.show()
        }
        waitForAccessibility(first: true)
    }

    func applicationWillTerminate(_ n: Notification) {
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
        if !s.tunnelHost.isEmpty, !useExistingTunnel {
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
        client = ASRClient(url: s.url, name: "识别")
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
        let c = client!
        DispatchQueue.main.asyncAfter(deadline: .now() + (tunnel == nil ? 0 : 1)) {
            c.connect()
        }
    }

    private func recognitionDisconnected() {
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
        recorder.prepare()   // 换了麦克风的话先把引擎建好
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
        // 能走到这里说明快捷键全都松开过，按理应该是空闲。收尾那 0.3 秒里又按下是正常的，别打断；停得比这久就是上次没收好尾，收掉再开始
        if phase != .idle {
            let stuck = Date().timeIntervalSince(phaseAt)
            guard phase != .finishing || stuck > 2 else { Log.w("按下没反应：上一句还在收尾"); return }
            Log.w("按下时上一次还停在 \(phase)（\(String(format: "%.0f", stuck)) 秒了），先收掉")
            cancelRecording("上一次没收尾")
        }
        guard client.connected else {
            feedbackOwner = nil
            edits.finish()
            Log.w("按下没反应：没连上识别服务")
            capsule.show(.offline, for: 2.2)
            return
        }
        phase = .holding
        if showingMicWarning { capsule.hide(); showingMicWarning = false }
        switchAfterRelease = nil
        mediaDuck.begin(enabled: Settings.current.pauseMedia)
        edits.finish()   // 又要说下一句了，上一句改成什么样就按现在的记
        beginTiming(pressed: down)
        startTime = Date().timeIntervalSince1970
        adaptiveTail.reset()
        softAGC.reset()
        pending = []
        recordingConnectionLost = false
        peakLevel = 0
        let front = NSWorkspace.shared.frontmostApplication
        frontApp = front?.localizedName ?? ""
        Caret.warmUpFrontmostApp()
        recorder.start()
        frontDestination = PasteFocus.capture(app: front)
        inputContext = InputContext(appName: frontApp, bundleID: front?.bundleIdentifier ?? "")
        let id = taskId
        InputContext.captureAsync(app: front, focus: frontDestination?.element) { [weak self] ctx in
            guard let self, self.taskId == id else { return }
            self.inputContext = ctx
            if !ctx.dynamicTerms.isEmpty {
                Log.w("上下文 \(ctx.scene.rawValue) 动态词：\(ctx.dynamicTerms.joined(separator: "、"))")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Settings.current.holdThreshold) { [weak self] in
            guard let self, self.taskId == id, self.phase == .holding else { return }
            self.feedbackOwner = self.recordingTiming?.id
            self.phase = .recording
            self.recorder.monitorSilence()
            self.startPreview()
            self.flush()
            self.mediaDuck.playStartSound { Sounds.start() }
            self.capsule.showListening()
            self.capsule.setLevel(self.peakLevel)
            self.refreshStatus()
        }
    }

    private func hotkeyUp() {
        let releaseUptime = DictationTiming.now
        switch phase {
        case .holding:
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

    private func beginTiming(pressed: TimeInterval) {
        let id = UUID()
        taskId = id.uuidString
        pressedAt = pressed
        recordingTiming = DictationTiming(id: id, pressed: pressed, previewEnabled: previewEnabled)
    }

    private func finishTask(_ id: String, hold: TimeInterval) {
        guard taskId == id, phase == .finishing, let timing = recordingTiming else { return }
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
        let file = testFile == nil ? Recordings.save(audio, id: id) : nil
        if audio.isEmpty {
            timing.report("no_samples", console: testFile != nil)
            Log.w("麦克风没有返回采样 \(id.prefix(8)) · \(recorder.startupState.rawValue) · \(mic)")
            if testFile != nil { print("RESULT 没声音"); NSApp.terminate(nil) }
            else { capsule.show(.note("mic.slash", "麦克风无响应 · 可退出后重开"), for: 3) }
            refreshStatus()
            return
        }
        guard !recorded.isEmpty else {
            timing.report("no_voice", console: testFile != nil)
            // 从头到尾没声音（无线麦的发射器没开、休眠、离太远都会这样）：一个字节都没送，送了模型也只会抄热词表
            Log.w("没声音 \(id.prefix(8)) 按压 \(String(format: "%.1f", hold))s 录音 \(String(format: "%.1f", secs))s 麦克风 \(mic)，不送去识别")
            if testFile != nil { print("RESULT 没声音"); NSApp.terminate(nil); return }
            let warn = Recorder.shouldWarnSilenceOnRelease(
                holdSeconds: hold,
                holdThreshold: Settings.current.holdThreshold,
                warnedDuringHold: recorder.warnedAboutSilence
            )
            if warn, let device = recorder.input, !device.isBuiltIn {
                showMicWarning(device)
            } else if warn {
                capsule.show(.note("mic.slash", "没听到声音 · \(mic)"), for: 2.6)
            } else {
                capsule.hide()
            }
            refreshStatus()
            return
        }
        if recorded.count < 16000 / 5 {
            timing.report("too_short", console: testFile != nil)
            send(data: "", final: true)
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
        if testFile == nil { capsule.showThinking() }
        Log.w("收尾 \(id.prefix(8)) 时长 \(String(format: "%.1f", secs))s 音量峰值 \(String(format: "%.2f", peakLevel)) 麦克风 \(mic)")
        let frame = message(id, "", true, asrHot.joined(separator: "，"))
        finalFrames[id] = frame
        if recordingConnectionLost {
            resendRecording(id, reason: "录音期间识别连接中断")
        } else {
            client.send(frame)
            armTimeout(id)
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
            Log.w("识别超时 \(id.prefix(8))，晚到的结果不再输入")
            self.taskAudio[id] = nil
            self.plainOf[id] = nil
            self.retryClients.removeValue(forKey: id)?.stop()
            self.taskMeta[id] = nil
            self.taskContext[id] = nil
            self.taskASRHotwords[id] = nil
            timing.report("asr_timeout", console: self.testFile != nil)
            if self.testFile != nil { exit(2) }
            if self.feedbackOwner == timing.id { self.capsule.show(.note("clock", "识别超时"), for: 2) }
            self.refreshStatus()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timeout)
        return timeout
    }

    private func cancelRecording(_ why: String) {
        Log.w("取消录音：\(why)")
        if phase == .recording || phase == .finishing { recordingTiming?.report("recording_cancelled") }
        recordingTiming = nil
        showingMicWarning = false
        switchAfterRelease = nil
        draft.stop()
        mediaDuck.end()
        recorder.stop()
        if phase == .recording || phase == .finishing {
            if taskAudio[taskId] != nil { send(data: "", final: true) }
            taskAudio[taskId] = nil
            pending = []
        }
        phase = .idle
        capsule.hide()
        refreshStatus()
    }

    private func handleSamples(_ samples: [Float]) {
        guard phase != .idle else { return }
        let v = Recorder.level(samples)
        peakLevel = max(peakLevel, v)
        let now = DictationTiming.now
        adaptiveTail.observe(level: v, at: now)
        if v > 0 { recordingTiming?.heardVoice(at: now) }
        if showingMicWarning, v > 0 {
            showingMicWarning = false
            if phase == .recording { capsule.resumeListening() }
            else { capsule.hide() }
        }
        capsule.setLevel(v)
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
        capsule.show(.note("mic.slash", message ?? "没听到声音 · \(source.name)"),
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
                capsule.resumeListening()
            } else { capsule.show(.note("mic", "已切到内建麦克风"), for: 2) }
            Log.w("已切到内建麦克风：\(device.name)")
        }
    }

    /// 保留音频以便重认，有声音了再连前面攒下的一起发。
    private func flush() {
        guard !pending.isEmpty, peakLevel > 0 else { return }
        let isFirst = taskAudio[taskId] == nil
        var samples = isFirst ? AudioPreprocess.trimLeadingSilence(pending) : pending
        if isFirst, samples.count < pending.count {
            let cut = Double(pending.count - samples.count) / Double(AudioPreprocess.sampleRate)
            Log.w("裁掉前导静音 \(String(format: "%.2f", cut))s")
        }
        samples = softAGC.process(samples)
        taskAudio[taskId, default: []] += samples
        pending = []
        guard !recordingConnectionLost else { return }
        let b64 = samples.withUnsafeBufferPointer { Data(buffer: $0) }.base64EncodedString()
        let request = phase == .recording ? draft.append(samples, task: taskId) : nil
        send(data: b64, final: false, preview: request)
    }

    private func currentASRHotwords() -> [String] {
        InputContext.selectASRHotwords(userHotwords: Settings.hotwordList(), context: inputContext)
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
        capsule.setPreview(usable)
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
        let retry = ASRClient(url: client.url, name: "重认")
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
        if text.isEmpty {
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
        Polish.run(raw, clean: s.polishClean, format: s.polishFormat, hotwords: hot, context: context) { [weak self] out, note in
            guard let self else { return }
            self.polishing -= 1
            if note != "没开" { Log.w("润色 \(note)" + (out != raw ? "：\(out)" : "")) }
            if self.testFile != nil { self.replayText("POLISH", out, note: note) }
            self.deliver(out, recognized: raw, started: started, meta: meta)
        }
    }

    private func deliver(_ result: String, recognized: String, started: DictationTiming, meta: Meta?) {
        var text = result
        if Settings.current.stripShortTrailingPeriod, text.count <= 12, let last = text.last, "。.".contains(last) {
            text.removeLast()
        }
        started.finalized()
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
            if feedbackOwner == started.id { capsule.show(.miss, for: 2.2) }
            return
        }

        let entry = HistoryEntry(id: started.id, text: text, date: Date(), seconds: meta?.seconds ?? 0,
                                 app: meta?.app ?? "", audio: meta?.audio)
        if testFile == nil { History.add(entry) }
        type(entry, from: meta?.destination, owner: started.id, timing: started,
             recognized: recognized, join: true)
    }

    // MARK: 粘贴

    private func repeatRecent() {
        guard phase == .idle else { Log.w("取消三连按重输：录音还在进行"); return }
        let owner = feedbackOwner
        recentRepeat.send(paste: { [weak self] entry, valid in
            guard let self, self.phase == .idle, self.feedbackOwner == owner,
                  !self.pasteFlow.contains(entry.id) else { return }
            let attempt = UUID()
            self.feedbackOwner = attempt
            self.type(entry, from: nil, owner: attempt, validating: valid)
        }, rejected: { [weak self] in
            guard let self, self.phase == .idle, self.feedbackOwner == owner else { return }
            Log.w("取消三连按重输：最近结果或输入位置无法确认，文字仍在历史")
            self.capsule.show(.note("exclamationmark.triangle", "未确认输入位置 · 可从菜单栏重新输入"), for: 3)
        })
    }

    private func type(_ entry: HistoryEntry, from destination: PasteFocus?, owner: UUID,
                      timing: DictationTiming? = nil, recognized: String? = nil, join: Bool = false,
                      validating: RetypeAction.Valid? = nil) {
        let valid = validating ?? { destination?.matchesCurrent() == true }
        let replay = testFile != nil
        let wait = destination == nil ? 0 : Self.focusWait
        var postedText = entry.text
        timing?.pasteSubmitted = DictationTiming.now
        pasteFlow.submit(entry.id, wait: wait, valid: valid, send: { [weak self] report in
            guard let self else { return }
            let joining = DictationTiming.now
            if join { postedText = self.joined(entry.text) }
            timing?.pasteJoinMS = Int(((DictationTiming.now - joining) * 1000).rounded())
            let observation: (() -> (() -> Bool)?)? = Settings.current.trackEdits || replay ? {
                if let focus = destination?.element { return EditWatcher.pasteObservation(for: postedText, at: focus) }
                guard valid(), let focus = EditWatcher.focused() else { return nil }
                return EditWatcher.pasteObservation(for: postedText, at: focus)
            } : nil
            Paster.paste(postedText, restore: Settings.current.restoreClipboard, destination: destination?.target,
                         validating: { front in validating?() ?? (destination?.matchesCurrent(front: front) == true) },
                         observe: observation, measure: { timing?.pasteDelivery = $0 }, report: report)
        }, measure: { timing?.pasteFocus = $0 }, report: { [weak self] status in
            guard let self else { return }
            if status.needsRecovery {
                if self.feedbackOwner == owner { self.menuBar?.preferredRecovery = entry.id }
                if !replay { History.markPasteRecovery(entry.id, needed: true) }
                let reason = status == .targetChanged ? "target_changed" : status == .clipboardChanged ? "clipboard_changed" : "paste_failed"
                timing?.report(reason, console: replay)
                if replay { exit(3) }
            } else if status == .posted {
                if !replay { History.markPasteRecovery(entry.id, needed: false) }
                timing?.report("posted", console: replay)
                self.lastPostedText = postedText
                if replay {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
                } else if let recognized, self.feedbackOwner == owner {
                    if Settings.current.trackEdits, destination?.target.isRustDesk == false,
                       let focus = destination?.element {
                        self.edits.start(.init(recognized: recognized, typed: postedText, app: entry.app,
                                               audio: entry.audio, seconds: entry.seconds), at: focus)
                    }
                    self.onboarding.heard(entry.text)
                }
            } else if status == .observed {
                timing?.report("observed", console: replay)
            }

            guard !replay else { return }
            self.capsule.updatePasteFeedback(status,
                isCurrent: self.feedbackOwner == owner && (self.phase == .idle || self.phase == .holding),
                canShowNotice: self.phase == .idle)
            self.refreshStatus()
        })
    }

    /// 光标紧跟在上一句后面、上一句末尾没标点（短句去了句号，或者识别就没给），这一句开头补个逗号，免得两句粘成一句。
    /// 光标前面不是上一句（手打的、换了输入框、读不到）就不补
    private func joined(_ text: String) -> String {
        guard Settings.current.commaBetween, !lastPostedText.isEmpty, let first = text.first, first.isLetter || first.isNumber,
              let before = EditWatcher.textBeforeCaret(), before.hasSuffix(lastPostedText),
              let prev = before.last, prev.isLetter || prev.isNumber else { return text }
        let sep = prev.isASCII && first.isASCII ? " " : "，"
        Log.w("上一句末尾没标点，开头补「\(sep)」")
        return sep + text
    }

    // MARK: 菜单栏

    private func setupMenuBar() {
        let m = MenuBar()
        m.onPause = { [weak self] in
            guard let self else { return }
            self.hotkey.paused.toggle()
            Log.w(self.hotkey.paused ? "暂停语音输入" : "恢复语音输入")
            if self.hotkey.paused, self.phase != .idle { self.cancelRecording("暂停") }
            self.refreshStatus()
        }
        m.onReconnect = { [weak self] in self?.connect() }
        m.onSettings = { [weak self] in self?.settingsWindow.show() }
        m.retypeIsCurrent = { [weak self] entry in
            guard let self, self.phase == .idle, !self.pasteFlow.contains(entry.id) else { return { false } }
            let owner = UUID()
            self.feedbackOwner = owner
            return { [weak self] in
                guard let self else { return false }
                return self.phase == .idle && self.feedbackOwner == owner
            }
        }
        m.onRetype = { [weak self] entry, valid, destination in
            guard let self, self.phase == .idle, !self.pasteFlow.contains(entry.id) else { return }
            let owner = UUID()
            self.feedbackOwner = owner
            self.type(entry, from: destination, owner: owner, join: true, validating: valid)
        }
        m.onRetypeCancelled = { [weak self] entry in
            guard let self, self.phase == .idle, !self.pasteFlow.contains(entry.id) else { return }
            self.menuBar?.preferredRecovery = entry.id
            History.markPasteRecovery(entry.id, needed: true)
            self.feedbackOwner = UUID()
            self.capsule.updatePasteFeedback(.targetChanged, isCurrent: true)
            self.refreshStatus()
        }
        m.onTune = { [weak self] in
            Paster.copy(Tuning.prompt())
            Log.w("复制了调优提示词")
            self?.capsule.show(.note("wand.and.stars", "提示词已复制 · 粘给你的 Agent"), for: 2.5)
        }
        m.onAccess = { [weak self] in self?.onboarding.show() }
        m.onLocalNetwork = {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
        }
        menuBar = m
        refreshStatus()
    }

    private func refreshAgentDue() {
        cachedAgentDue = Tuning.status().isDue
        refreshStatus()
    }

    private func refreshStatus() {
        guard let menuBar else { return }
        var st = MenuBar.State()
        // 截图用的那份不装热键（免得和正在用的那份抢），有权限就当装好了
        let hotkeyReady = hotkey.installed || (demo != nil && AXIsProcessTrusted())
        st.status = hotkey.paused ? .paused : !hotkeyReady ? .needsAccess : client.connected ? .ready
            : localNetworkBlocked ? .noLocalNetwork : .offline
        st.recording = phase == .recording || phase == .finishing
        st.thinking = !releasedAt.isEmpty || polishing > 0 || pasteFlow.isBusy
        menuBar.update(st)
        capsule.syncCompanion(offline: st.status == .offline || st.status == .noLocalNetwork,
                              paused: st.status == .paused,
                              agentDue: cachedAgentDue)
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
            beginTiming(pressed: DictationTiming.now)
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
        edits.start(.init(recognized: typed, typed: typed, app: app, audio: nil, seconds: 0))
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
                settingsWindow.show(tab)
            }
        }
    }
}
