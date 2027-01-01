// 连识别服务：ssh 隧道 + WebSocket。
// 协议见 CapsWriter-Offline core/protocol.py：JSON 文本帧，音频是 16kHz 单声道 float32 的 base64。

import AppKit
import Foundation
import Network

// MARK: - ssh 隧道（不用在 ITX 上开防火墙端口）

final class Tunnel {
    private var proc: Process?
    private var stopped = false
    var hasProcess: Bool { proc != nil }
    var onRetry: ((TimeInterval) -> Void)?
    let s: Settings
    var onExit: ((String) -> Void)?   // ssh 退出时的报错，主线程回调

    init(_ s: Settings) { self.s = s }

    /// 上次没退干净的隧道（同样的转发参数）先清掉，不然端口被占
    func killStale() {
        guard !s.tunnelHost.isEmpty else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = ["-f", "127.0.0.1:\(s.localPort):127.0.0.1:\(s.serverPort)"]
        try? p.run()
        p.waitUntilExit()
    }

    func start() {
        guard !s.tunnelHost.isEmpty, !stopped, proc == nil else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = [
            "-N", "-o", "BatchMode=yes", "-o", "ExitOnForwardFailure=yes",
            "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2", "-o", "ConnectTimeout=8",
            "-L", "127.0.0.1:\(s.localPort):127.0.0.1:\(s.serverPort)",
            "-L", "127.0.0.1:\(s.polishLocalPort):127.0.0.1:\(s.polishPort)",   // 润色用的小模型
            "-L", "127.0.0.1:\(s.transcribeLocalPort):127.0.0.1:\(s.transcribePort)",   // OpenAI 兼容的转写接口，输入法自己不用
            s.tunnelHost,
        ]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        p.terminationHandler = { [weak self] pr in
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            Log.w("隧道退出 code=\(pr.terminationStatus) \(msg.trimmingCharacters(in: .whitespacesAndNewlines))")
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped, self.proc === pr else { return }
                self.proc = nil
                self.onExit?(msg)
                self.onRetry?(3)
            }
        }
        do {
            try p.run()
            proc = p
            Log.w("隧道启动 pid=\(p.processIdentifier) → \(s.tunnelHost)")
        } catch {
            Log.w("隧道启动失败 \(error)")
            onRetry?(5)
        }
    }

    func stop() {
        stopped = true
        if let proc, proc.isRunning { proc.terminate() }
    }
}

// MARK: - 网络变化

/// 换了网络（离开办公室、连上别的 Wi-Fi、合盖后在别处打开）时通知一声，好让隧道马上重开。
/// ssh 每次起来都按 ~/.ssh/config 重新选路：在办公室走局域网，在外面走公网端口映射（at-office.sh 判）。
/// 不重开的话，旧隧道要等 ServerAlive 两次没回（约 30 秒）才断，这段时间按住说话没反应。
final class NetWatch {
    private let monitor = NWPathMonitor()
    private var last: String?
    var onPath: ((Bool) -> Void)?
    var onSleep: (() -> Void)?
    var onWake: (() -> Void)?

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            // 网卡、状态、地址族都一样就不算换网络；同一网卡换 Wi-Fi 时状态会先掉成 unsatisfied 再回来
            let key = "\(path.status)|\(path.availableInterfaces.map(\.name).joined(separator: ","))|\(path.supportsIPv4)|\(path.supportsIPv6)"
            DispatchQueue.main.async { self?.update(key, satisfied: path.status == .satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "NBIME.network-path"))
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Log.w("系统即将睡眠，暂停识别连接重连")
            self?.onSleep?()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Log.w("睡眠唤醒")
            self?.onWake?()
        }
    }

    private func update(_ key: String, satisfied: Bool) {
        guard last != key else { return }
        Log.w(last == nil ? "初始网络：\(key)" : "网络变了：\(key)")
        last = key
        onPath?(satisfied)
    }
}

// MARK: - WebSocket 客户端（支持 Voice V2 压缩续传与传统 CapsWriter 协议）

final class ASRClient: NSObject, URLSessionWebSocketDelegate, URLSessionTaskDelegate {
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private var reconnectScheduled = false
    private var reconnectWork: DispatchWorkItem?
    private var retryAttempt = 0
    private var consecutiveFailures = 0
    private var pingTimer: Timer?
    private var pingPending = false
    private var pingSequence = 0
    private var pingCallbacks: [(Double?) -> Void] = []
    private var stopped = false
    private var sleeping = false
    private var turn: VoiceTurn?
    private var watch: DispatchWorkItem?
    private var resultProbe: DispatchWorkItem?
    let url: URL
    let name: String                 // 日志里分清是哪条连接
    let usesGateway: Bool
    var connected = false { didSet { if oldValue != connected { onState?() } } }
    var onState: (() -> Void)?
    var onResult: ((String, Bool, String) -> Void)?   // taskId, isFinal, text
    var onInterrupted: ((String) -> Void)?
    private(set) var latency: Double?                 // 最近一次 ping 的往返毫秒

    init(url: URL, name: String, usesGateway: Bool = false) {
        self.url = url
        self.name = name
        self.usesGateway = usesGateway
        super.init()
        session = makeSession()
        pingTimer = Timer.scheduledTimer(withTimeInterval: usesGateway ? 30 : 20, repeats: true) { [weak self] _ in self?.ping() }
    }

    private func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
    }

    /// 连续超时或网络切换时丢弃旧 URLSession，清掉可能卡死的代理连接池与半开连接。
    private func resetSession() {
        let old = session
        session = makeSession()
        old?.invalidateAndCancel()
    }

    func connect() {
        guard !stopped, !sleeping else { return }
        reconnectWork?.cancel()
        reconnectWork = nil
        reconnectScheduled = false
        task?.cancel(with: .goingAway, reason: nil)
        let t: URLSessionWebSocketTask
        if usesGateway {
            var request = URLRequest(url: url)
            guard VoiceGateway.authorize(&request) else {
                scheduleReconnect()
                return
            }
            t = session.webSocketTask(with: request)
            t.maximumMessageSize = 256 << 10
        } else {
            t = session.webSocketTask(with: url, protocols: ["binary"])
            t.maximumMessageSize = 64 << 20
        }
        task = t
        t.resume()
        receive(t)
        if usesGateway {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak t] in
                guard let self, let t, t === self.task, !self.connected else { return }
                let nextFailures = self.consecutiveFailures + 1
                let willReset = nextFailures >= 2 && nextFailures % 2 == 0
                Log.w(willReset
                      ? "[\(self.name)] V2 握手超时（连续 \(nextFailures) 次），重置会话并重试"
                      : "[\(self.name)] V2 握手超时，重试")
                self.scheduleReconnect()
            }
        }
    }

    /// 系统进入睡眠时主动静默断开并停掉后台重连定时器，避免休眠/暗屏期间出现连续几十次握手超时风暴。
    func pauseForSleep() {
        guard !stopped else { return }
        sleeping = true
        reconnectWork?.cancel()
        reconnectWork = nil
        reconnectScheduled = false
        resultProbe?.cancel()
        resultProbe = nil
        watch?.cancel()
        watch = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        connected = false
        latency = nil
        finishPing(nil)
    }

    /// 网络变化、系统唤醒或离线按热键时，立即探测现有连接或打破退避直接重连。
    /// - Parameter force: true 时即使正在握手中也会重置会话并重连（换网/唤醒）；false 时避免打断正在进行的握手。
    /// - Returns: 是否实际发起了立即重连。
    @discardableResult
    func wakeOrPing(force: Bool = false) -> Bool {
        guard !stopped else { return false }
        sleeping = false
        if connected {
            ping()
            return false
        }
        if !force, task != nil {
            return false
        }
        retryAttempt = 0
        if usesGateway && (force || consecutiveFailures >= 2) {
            resetSession()
        }
        connect()
        return true
    }

    /// 换了连接设置，旧的这条不再用
    func stop() {
        stopped = true
        consecutiveFailures = 0
        reconnectWork?.cancel()
        reconnectWork = nil
        pingTimer?.invalidate()
        discardAudio()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        connected = false
        finishPing(nil)
        session.invalidateAndCancel()
    }

    private func finishPing(_ ms: Double?) {
        pingPending = false
        let callbacks = pingCallbacks
        pingCallbacks.removeAll()
        callbacks.forEach { $0(ms) }
    }

    func ping(_ done: ((Double?) -> Void)? = nil) {
        guard let t = task, connected else { done?(nil); return }
        if let done { pingCallbacks.append(done) }
        guard !pingPending else { return }
        pingPending = true
        pingSequence += 1
        let sequence = pingSequence
        if usesGateway {
            let timeout: TimeInterval = turn?.finished == true ? 3 : 5
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self, weak t] in
                guard let self, let t, t === self.task, self.pingPending, sequence == self.pingSequence else { return }
                Log.w("[\(self.name)] V2 心跳超时，重连")
                self.scheduleReconnect()
            }
        }
        let t0 = Date()
        t.sendPing { [weak self] e in
            DispatchQueue.main.async {
                guard let self, t === self.task else { return }
                if let e {
                    if self.usesGateway {
                        Log.w("[\(self.name)] V2 心跳失败 \(e.localizedDescription)")
                        self.scheduleReconnect()
                    } else {
                        self.finishPing(nil)
                    }
                    return
                }
                self.retryAttempt = 0
                self.consecutiveFailures = 0
                let ms = Date().timeIntervalSince(t0) * 1000
                self.latency = ms
                self.finishPing(ms)
            }
        }
    }

    func discardAudio() {
        if let active = turn, connected, active.began, let cancel = try? active.control("cancel") {
            task?.send(cancel) { _ in }
        }
        turn = nil
        resultProbe?.cancel()
        resultProbe = nil
        watch?.cancel()
        watch = nil
    }

    func sendAudioChunk(taskId: String, samples: [Float], isFinal: Bool,
                        timeStart: TimeInterval, context: String, language: String) {
        guard usesGateway else { return }
        do {
            if turn == nil {
                turn = try VoiceTurn(id: taskId, start: timeStart, context: context, language: language)
                if !connected { wakeOrPing() }
            }
            guard let turn, turn.id == taskId.uppercased() else { return }
            try turn.append(samples, final: isFinal) { [weak self, weak turn] error in
                guard let self, let turn, self.turn === turn else { return }
                if let error {
                    Log.w("[\(self.name)] Opus 编码失败：\(error.localizedDescription)")
                    self.turn = nil
                    self.onInterrupted?("音频编码失败，可切回 SSH")
                    return
                }
                self.pump()
                if isFinal, let ws = self.task, self.connected { self.probeSlowResult(turn, ws) }
            }
        } catch VoiceTurn.Failure.tooLong {
            turn = nil
            onInterrupted?("录音超过 5 分钟")
        } catch {
            turn = nil
            onInterrupted?("音频编码失败，可切回 SSH")
        }
    }

    private func pump() {
        guard usesGateway, let turn, let ws = task, connected, !turn.sending else { return }
        do {
            guard let msg = try turn.nextMessage() else { return }
            turn.sending = true
            armWatchdog()
            ws.send(msg) { [weak self, weak ws, weak turn] error in
                DispatchQueue.main.async {
                    guard let self, let ws, let turn, self.task === ws, self.turn === turn else { return }
                    turn.sending = false
                    if let error {
                        Log.w("[\(self.name)] V2 发送失败 \(error.localizedDescription)")
                        self.scheduleReconnect()
                        return
                    }
                    if turn.committed || !turn.needsAcknowledgement { self.resetWatchdog() }
                    self.pump()
                }
            }
        } catch {
            self.turn = nil
            onInterrupted?("语音分片无法发送")
        }
    }

    private func resetWatchdog() {
        watch?.cancel()
        watch = nil
        armWatchdog()
    }

    private func armWatchdog() {
        guard usesGateway, watch == nil, let turn, let ws = task,
              turn.sending || turn.needsAcknowledgement || turn.committed else { return }
        if turn.finished { probeSlowResult(turn, ws) }
        let progress = turn.progress
        let work = DispatchWorkItem { [weak self, weak turn, weak ws] in
            guard let self, let turn, let ws, self.task === ws, self.turn === turn,
                  turn.progress == progress else { return }
            Log.w("[\(self.name)] V2 分片确认或结果超时，重连续传")
            self.scheduleReconnect()
        }
        watch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (turn.committed ? 22 : 7), execute: work)
    }

    private func probeSlowResult(_ active: VoiceTurn, _ ws: URLSessionWebSocketTask) {
        guard resultProbe == nil else { return }
        let probe = DispatchWorkItem { [weak self, weak active, weak ws] in
            guard let self, let active, let ws, self.task === ws, self.turn === active,
                  active.finished else { return }
            if !active.committed { self.resultProbe = nil }
            self.ping()
        }
        resultProbe = probe
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: probe)
    }

    private func scheduleReconnect() {
        resultProbe?.cancel()
        resultProbe = nil
        watch?.cancel()
        watch = nil
        turn?.disconnect()
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        connected = false
        latency = nil
        finishPing(nil)
        guard !reconnectScheduled, !stopped, !sleeping else { return }
        reconnectScheduled = true
        consecutiveFailures += 1
        if usesGateway && consecutiveFailures >= 2 && consecutiveFailures % 2 == 0 {
            resetSession()
        }
        let delay: Double
        if usesGateway {
            let schedule: [Double] = turn != nil ? [0.2, 0.5, 1, 2, 3] : [0.5, 1, 2, 4, 8, 16, 30, 60]
            delay = schedule[min(retryAttempt, schedule.count - 1)]
            retryAttempt += 1
        } else {
            delay = 2
        }
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] r in
            DispatchQueue.main.async {
                guard let self, t === self.task else { return }
                switch r {
                case .success(let m):
                    var data: Data?
                    switch m {
                    case .string(let s): data = Data(s.utf8)
                    case .data(let d): data = d
                    @unknown default: break
                    }
                    if let data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let id = j["task_id"] as? String {
                        if self.usesGateway {
                            if let turn = self.turn, id.uppercased() == turn.id {
                                if let type = j["type"] as? String, (type == "ready" || type == "ack"),
                                   let next = j["next"] as? Int {
                                    do { try turn.accept(type, next: next) }
                                    catch { self.scheduleReconnect(); return }
                                    self.resetWatchdog()
                                    self.pump()
                                } else if let text = j["text"] as? String, j["is_final"] as? Bool == true, turn.finished {
                                    self.resultProbe?.cancel()
                                    self.resultProbe = nil
                                    self.turn = nil
                                    self.resetWatchdog()
                                    if let done = try? turn.control("cancel") {
                                        t.send(done) { _ in }
                                    }
                                    let kb = String(format: "%.1f", Double(turn.uploadBytes) / 1000.0)
                                    Log.w("[\(self.name)] \(turn.id.prefix(8)) V2 · Opus 上行 \(kb) KB，重连 \(turn.recoveries) 次")
                                    self.onResult?(turn.id, true, text)
                                }
                            }
                        } else {
                            self.onResult?(id, j["is_final"] as? Bool ?? false, j["text"] as? String ?? "")
                        }
                    }
                    self.receive(t)
                case .failure(let e):
                    Log.w("[\(self.name)] 接收失败 \(e.localizedDescription)")
                    self.scheduleReconnect()
                }
            }
        }
    }

    func send(_ obj: [String: Any]) {
        guard !usesGateway else { return }
        guard let d = try? JSONSerialization.data(withJSONObject: obj),
              let s = String(data: d, encoding: .utf8) else { return }
        let id = String((obj["task_id"] as? String ?? "").prefix(8))
        let final = obj["is_final"] as? Bool == true
        guard let task else {
            Log.w("[\(name)] \(id) 发送失败：没有 WebSocket 连接")
            return
        }
        task.send(.string(s)) { [name] error in
            if let error {
                Log.w("[\(name)] \(id) 发送失败 \(error.localizedDescription)")
            } else if final {
                Log.w("[\(name)] \(id) 本地 WebSocket 已发出结束帧")
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard session === self.session, webSocketTask === task else { return }
        Log.w("[\(name)] 已连上 \(url)\(usesGateway ? " (V2)" : "")")
        retryAttempt = 0
        consecutiveFailures = 0
        connected = true
        if usesGateway { pump() }
        ping()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard session === self.session, webSocketTask === task else { return }
        Log.w("[\(name)] 连接关闭 code=\(closeCode.rawValue)")
        scheduleReconnect()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard session === self.session, task === self.task else { return }
        if let error {
            let ns = error as NSError
            if !(ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled) {
                Log.w("[\(name)] 连接出错 (\(ns.domain) \(ns.code)) \(error.localizedDescription)")
            }
        }
        scheduleReconnect()
    }
}
