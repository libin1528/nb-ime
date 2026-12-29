import Foundation
import Network

/// Legacy CapsWriter or authenticated voice V2. A dropped socket never owns the recording.
final class NBASRClient: NSObject, URLSessionWebSocketDelegate {
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private var pingTimer: Timer?
    private var idleSleepTimer: Timer?
    private var monitor: NWPathMonitor?
    private var generation = 0
    private var retryAttempt = 0
    private var consecutiveFailures = 0
    private var config: NBConfig?
    private var turn: NBVoiceTurn?
    private var opening = false
    private var retryScheduled = false
    private var idleSleeping = false
    private var offlineSince: Date?
    var recovering: Bool { offlineSince != nil }
    var isIdleSleeping: Bool { idleSleeping }
    private var pathUnavailable = false
    private static let idleDisconnectInterval: TimeInterval = 45.0
    private static let maxIdleRetryAttempts = 3
    private var pingSequence = 0
    private var pingPending = false
    private var pingCallbacks: [(Double?) -> Void] = []
    private var watch: DispatchWorkItem?
    private var resultProbe: DispatchWorkItem?
    var onInterrupted: ((String) -> Void)?
    var onReconnecting: (() -> Void)?
    var onUnavailable: (() -> Void)?
    var onOpen: (() -> Void)?
    var onRecovering: (() -> Void)?

    func discardAudio() {
        // A queued encoder can be cancelled before begin. The gateway rejects unknown IDs.
        if let active = turn, connected, active.began, let cancel = try? active.control("cancel") {
            task?.send(cancel) { _ in }
        }
        let interruptedLegacy = turn?.usesGateway == false && connected
        turn = nil
        resultProbe?.cancel()
        resultProbe = nil
        watch?.cancel()
        watch = nil
        // An unfinished legacy socket may still hold PCM for a cancelled utterance.
        if interruptedLegacy && !stopped { retry(delay: 0.1, resetTunnel: false) }
        else if connected { scheduleIdleSleep() }
    }
    private var stopped = false

    private(set) var connected = false {
        didSet {
            if oldValue != connected { onState?(connected) }
        }
    }
    private(set) var latencyMs: Double?

    var onState: ((Bool) -> Void)?
    var onResult: ((_ taskId: String, _ isFinal: Bool, _ text: String, _ serverMs: Int?, _ transfer: NBVoiceTransfer?) -> Void)?

    // Compare two timestamps from the same machine. Never subtract the phone's
    // clock from the server's clock. Older servers may omit either field.
    static func serverDuration(_ json: [String: Any]) -> Int? {
        guard let start = json["time_submit"] as? Double, let end = json["time_complete"] as? Double,
              start > 0, end >= start, end - start <= 120 else { return nil }
        return Int(((end - start) * 1000).rounded())
    }

    private func createSession() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.waitsForConnectivity = false
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
    }

    /// 连续超时或网络切换时重建 URLSession，清理可能卡住的连接池与半开连接。
    private func resetSession() {
        let old = session
        createSession()
        old?.invalidateAndCancel()
    }

    func connect(_ config: NBConfig) {
        guard self.config?.connectionKey != config.connectionKey || stopped else {
            if !connected { wake() }
            return
        }
        stop()
        stopped = false
        retryAttempt = 0
        consecutiveFailures = 0
        self.config = config
        createSession()
        let monitor = NWPathMonitor()
        self.monitor = monitor
        var prior: NWPath?
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            guard let self, let monitor, self.monitor === monitor else { return }
            self.pathUnavailable = path.status == .unsatisfied
            let pathChanged = prior != nil
            defer { prior = path }
            guard path != prior, path.status == .satisfied else { return }
            // A path update alone says nothing about the existing socket.
            if self.connected {
                if pathChanged { self.ping() }
            } else if !self.idleSleeping || self.turn != nil {
                self.wake(force: pathChanged)
            }
        }
        monitor.start(queue: .main)
        open()
    }

    private func wake(force: Bool = false) {
        guard !stopped, !pathUnavailable else { return }
        if !force, opening || task != nil { return }
        let needResetSession = config?.usesGateway == true && (force || consecutiveFailures >= 2)
        if force {
            closeSocket(resetTunnel: true)
        }
        if needResetSession {
            resetSession()
        }
        idleSleeping = false
        cancelIdleSleep()
        generation += 1 // supersede idle backoff
        retryScheduled = false
        retryAttempt = 0
        open()
    }

    private func scheduleIdleSleep() {
        cancelIdleSleep()
        guard !stopped, connected, turn == nil else { return }
        idleSleepTimer = Timer.scheduledTimer(withTimeInterval: Self.idleDisconnectInterval, repeats: false) { [weak self] _ in
            self?.enterIdleSleep()
        }
    }

    private func cancelIdleSleep() {
        idleSleepTimer?.invalidate()
        idleSleepTimer = nil
    }

    /// 键盘展开但长时间未说话：主动断开 WebSocket / SSH 隧道省电，不触发报错，下次按住说话时自动无缝续连。
    private func enterIdleSleep() {
        cancelIdleSleep()
        guard !stopped, turn == nil else { return }
        idleSleeping = true
        retryScheduled = false
        retryAttempt = 0
        closeSocket(resetTunnel: true)
    }

    private func open() {
        guard !stopped, !pathUnavailable, !opening, task == nil, let config else { return }
        opening = true
        let ticket = generation
        NBRemote.shared.prepare(config) { [weak self] ok in
            guard let self, self.generation == ticket else { return }
            self.opening = false
            guard ok, let url = config.asrURL else {
                self.retry()
                return
            }
            var request = URLRequest(url: url)
            guard config.authorize(&request) else { self.retry(); return }
            let ws = config.usesGateway ? self.session.webSocketTask(with: request)
                : self.session.webSocketTask(with: url, protocols: ["binary"])
            ws.maximumMessageSize = config.usesGateway ? 256 << 10 : 32 << 20
            self.task = ws
            ws.resume()
            self.receive(ws)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak ws] in
                guard let self, let ws, ws === self.task, !self.connected else { return }
                self.retry()
            }
        }
    }

    private func closeSocket(resetTunnel: Bool = true) {
        opening = false
        cancelIdleSleep()
        resultProbe?.cancel()
        resultProbe = nil
        watch?.cancel()
        watch = nil
        turn?.disconnect()
        generation += 1
        pingTimer?.invalidate()
        pingTimer = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        connected = false
        latencyMs = nil
        finishPing(nil)
        if resetTunnel && config?.usesSSH == true { NBRemote.shared.reset() }
    }

    func stop() {
        stopped = true
        idleSleeping = false
        offlineSince = nil
        retryScheduled = false
        retryAttempt = 0
        consecutiveFailures = 0
        cancelIdleSleep()
        monitor?.cancel()
        monitor = nil
        pathUnavailable = false
        discardAudio()
        closeSocket()
        session?.invalidateAndCancel()
        session = nil
        config = nil
    }

    private func retry(delay: Double? = nil, resetTunnel: Bool = true) {
        guard !stopped, !retryScheduled else { return }
        // 空闲态连续失败达到上限后暂停空转重试，避免弱网/断网下持续唤醒基带与反复 SSH 握手；
        // 下次网络路径变化或用户开口说话时会自动 wake() 重连。
        if turn == nil && retryAttempt >= Self.maxIdleRetryAttempts {
            closeSocket(resetTunnel: true)
            if offlineSince == nil {
                offlineSince = Date()
            }
            onUnavailable?()
            return
        }
        retryScheduled = true
        consecutiveFailures += 1
        closeSocket(resetTunnel: resetTunnel && retryAttempt > 0)
        if config?.usesGateway == true && consecutiveFailures >= 2 && consecutiveFailures % 2 == 0 {
            resetSession()
        }
        if offlineSince == nil {
            offlineSince = Date()
            let since = offlineSince
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, !self.stopped, !self.connected, self.offlineSince == since else { return }
                self.onReconnecting?()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard let self, !self.stopped, !self.connected, self.offlineSince == since else { return }
                self.onUnavailable?()
            }
        }
        if turn != nil { onRecovering?() }
        let idle = turn == nil || (turn?.finished == true && (offlineSince?.timeIntervalSinceNow ?? 0) < -60)
        let schedule: [Double] = idle ? [0.4, 1, 2, 4, 8] : [0.15, 0.5, 1, 2, 3]
        let wait = delay ?? schedule[min(retryAttempt, schedule.count - 1)]
        retryAttempt += 1
        let ticket = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.generation == ticket else { return }
            self.retryScheduled = false
            self.open()
        }
    }

    private func finishPing(_ latency: Double?) {
        pingPending = false
        let callbacks = pingCallbacks
        pingCallbacks.removeAll()
        callbacks.forEach { $0(latency) }
    }

    func ping(_ done: ((Double?) -> Void)? = nil) {
        guard let t = task, connected else {
            done?(nil)
            return
        }
        if let done { pingCallbacks.append(done) }
        // Path changes and the main app's probe share one ping and one deadline.
        guard !pingPending else { return }
        pingPending = true
        pingSequence += 1
        let sequence = pingSequence
        let timeout: TimeInterval = turn?.finished == true ? 3 : 5
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self, weak t] in
            guard let self, let t, t === self.task, self.pingPending, sequence == self.pingSequence else { return }
            self.retry()
        }
        let t0 = ProcessInfo.processInfo.systemUptime
        t.sendPing { [weak self] err in
            DispatchQueue.main.async {
                guard let self, t === self.task else { return }
                if err != nil { self.retry(); return }
                self.retryAttempt = 0
                self.consecutiveFailures = 0
                let ms = (ProcessInfo.processInfo.systemUptime - t0) * 1000
                self.latencyMs = ms
                self.finishPing(ms)
            }
        }
    }

    func sendAudioChunk(
        taskId: String,
        samples: [Float],
        isFinal: Bool,
        timeStart: TimeInterval,
        context: String,
        language: String
    ) {
        do {
            if turn == nil {
                cancelIdleSleep()
                turn = try NBVoiceTurn(id: taskId, start: timeStart, context: context,
                                       language: language, gateway: config?.usesGateway == true)
                if !connected {
                    let wasSleeping = idleSleeping
                    wake()
                    if !wasSleeping { onRecovering?() }
                }
            }
            guard let turn, turn.id == taskId else { return }
            try turn.append(samples, final: isFinal) { [weak self, weak turn] error in
                guard let self, let turn, self.turn === turn else { return }
                if error != nil {
                    self.onInterrupted?("音频编码失败，请切回 SSH")
                    return
                }
                self.pump()
                // A full send window may prevent commit from being queued at all.
                if isFinal, let ws = self.task, self.connected { self.probeSlowResult(turn, ws) }
            }
        } catch NBVoiceTurn.Failure.tooLong {
            onInterrupted?("录音超过 5 分钟")
        } catch {
            onInterrupted?("音频编码失败，请切回 SSH")
        }
    }

    /// Drive one send at a time. Unsent audio stays in the turn even on transport failure.
    private func pump() {
        guard let turn, let ws = task, connected, !turn.sending else { return }
        do {
            guard let msg = try turn.nextMessage() else { return }
            turn.sending = true
            armWatchdog()
            ws.send(msg) { [weak self, weak ws, weak turn] error in
                DispatchQueue.main.async {
                    guard let self, let ws, let turn, self.task === ws, self.turn === turn else { return }
                    turn.sending = false
                    if error != nil { self.retry(); return }
                    if !turn.usesGateway || turn.committed || !turn.needsAcknowledgement { self.resetWatchdog() }
                    self.pump()
                }
            }
        } catch { onInterrupted?("语音分片无法发送") }
    }

    private func resetWatchdog() {
        watch?.cancel()
        watch = nil
        armWatchdog()
    }

    private func armWatchdog() {
        guard watch == nil, let turn, let ws = task,
              turn.sending || turn.needsAcknowledgement || turn.committed else { return }
        if turn.finished { probeSlowResult(turn, ws) }
        let progress = turn.progress
        let work = DispatchWorkItem { [weak self, weak turn, weak ws] in
            guard let self, let turn, let ws, self.task === ws, self.turn === turn,
                  turn.progress == progress else { return }
            self.retry()
        }
        watch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (turn.committed ? 22 : 7), execute: work)
    }

    // A silent half-open socket and slow inference both look like a missing result.
    // Probe after capture ends, including a final upload stalled on missing ACKs.
    private func probeSlowResult(_ active: NBVoiceTurn, _ ws: URLSessionWebSocketTask) {
        guard resultProbe == nil else { return }
        let probe = DispatchWorkItem { [weak self, weak active, weak ws] in
            guard let self, let active, let ws, self.task === ws, self.turn === active,
                  active.finished else { return }
            // If upload is still in progress, allow a new probe when commit is sent.
            if !active.committed { self.resultProbe = nil }
            self.ping()
        }
        resultProbe = probe
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: probe)
    }

    private func receive(_ ws: URLSessionWebSocketTask) {
        ws.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, ws === self.task else { return }
                switch result {
                case .success(let msg):
                    let data: Data?
                    switch msg {
                    case .string(let s): data = Data(s.utf8)
                    case .data(let d): data = d
                    @unknown default: data = nil
                    }
                    if let data,
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let id = json["task_id"] as? String, let turn = self.turn, id == turn.wireID {
                        if let type = json["type"] as? String, type == "ready" || type == "ack",
                           let next = json["next"] as? Int {
                            do { try turn.accept(type, next: next) }
                            catch { self.retry(); return }
                            self.resetWatchdog()
                            self.pump()
                        } else if let text = json["text"] as? String {
                            let final = json["is_final"] as? Bool ?? false
                            if final && turn.finished && (turn.committed || turn.usesGateway) {
                                self.resultProbe?.cancel()
                                self.resultProbe = nil
                                self.turn = nil
                                self.resetWatchdog()
                                self.scheduleIdleSleep()
                                if turn.usesGateway, let done = try? turn.control("cancel") {
                                    ws.send(done) { _ in }
                                }
                                let transport = turn.usesGateway ? "V2 · Opus" : (self.config?.usesSSH == true ? "SSH" : "直连")
                                let transfer = NBVoiceTransfer(transport: transport, bytes: turn.uploadBytes,
                                                               recoveries: turn.recoveries)
                                self.onResult?(turn.id, true, text, Self.serverDuration(json), transfer)
                            } else if !final {
                                self.onResult?(turn.id, false, text, nil, nil)
                            }
                        }
                    }
                    self.receive(ws)
                case .failure:
                    self.retry()
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard session === self.session, webSocketTask === task else { return }
        idleSleeping = false
        offlineSince = nil
        retryAttempt = 0
        consecutiveFailures = 0
        connected = true
        pump()
        onOpen?()
        // 空闲 45 秒无说话自动断开休眠，不再用周期心跳反复唤醒 4G/5G 蜂窝基带
        scheduleIdleSleep()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard session === self.session, webSocketTask === task else { return }
        retry()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard session === self.session, task === self.task else { return }
        retry()
    }
}
