import Foundation
import Network

/// 与桌面端 Network.swift 完全一致的 CapsWriter WebSocket 识别客户端。
/// 协议：JSON 文本帧，音频为 16 kHz 单声道 Float32 的 Base64。
final class NBASRClient: NSObject, URLSessionWebSocketDelegate {
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private var pingTimer: Timer?
    private var monitor: NWPathMonitor?
    private var generation = 0
    private var retryAttempt = 0
    private var config: NBConfig?
    private var pending: [String] = []
    private var pendingBytes = 0
    private var audioID: String?
    private var sentAudio = false
    var onInterrupted: (() -> Void)?
    var onUnavailable: (() -> Void)?
    var onOpen: (() -> Void)?
    func discardAudio() {
        pending.removeAll()
        pendingBytes = 0
        audioID = nil
        sentAudio = false
    }
    private var stopped = false

    private(set) var connected = false {
        didSet {
            if oldValue != connected { onState?(connected) }
        }
    }
    private(set) var latencyMs: Double?

    var onState: ((Bool) -> Void)?
    var onResult: ((_ taskId: String, _ isFinal: Bool, _ text: String, _ serverMs: Int?) -> Void)?

    // Compare two timestamps from the same machine. Never subtract the phone's
    // clock from the server's clock. Older servers may omit either field.
    static func serverDuration(_ json: [String: Any]) -> Int? {
        guard let start = json["time_submit"] as? Double, let end = json["time_complete"] as? Double,
              start > 0, end >= start, end - start <= 120 else { return nil }
        return Int(((end - start) * 1000).rounded())
    }

    private func createSession() {
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = false
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
    }

    func connect(_ config: NBConfig) {
        guard self.config?.connectionKey != config.connectionKey || stopped else { return }
        stop()
        stopped = false
        retryAttempt = 0
        self.config = config
        createSession()
        let monitor = NWPathMonitor()
        self.monitor = monitor
        var prior: NWPath?
        monitor.pathUpdateHandler = { [weak self, weak monitor] path in
            guard let self, let monitor, self.monitor === monitor else { return }
            defer { prior = path }
            guard let prior, path != prior else { return }
            self.retry(delay: 0.15)
        }
        monitor.start(queue: .main)
        open()
    }

    private func open() {
        guard !stopped, let config else { return }
        let ticket = generation
        NBRemote.shared.prepare(config) { [weak self] ok in
            guard let self, self.generation == ticket else { return }
            guard ok, let url = config.asrURL else {
                self.retry()
                return
            }
            let ws = self.session.webSocketTask(with: url, protocols: ["binary"])
            ws.maximumMessageSize = 32 << 20
            self.task = ws
            ws.resume()
            self.receive(ws)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak ws] in
                guard let self, let ws, ws === self.task, !self.connected else { return }
                self.retry()
            }
        }
    }

    private func closeSocket() {
        generation += 1
        pingTimer?.invalidate()
        pingTimer = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        connected = false
        latencyMs = nil
        if config?.usesSSH == true { NBRemote.shared.reset() }
    }

    func stop() {
        stopped = true
        retryAttempt = 0
        monitor?.cancel()
        monitor = nil
        discardAudio()
        closeSocket()
        session?.invalidateAndCancel()
        session = nil
        config = nil
    }

    private func retry(delay: Double? = nil) {
        guard !stopped else { return }
        closeSocket()
        if sentAudio {
            discardAudio()
            onInterrupted?()
        }
        onUnavailable?()
        // 网络切换等显式传入延迟时重置退避；常规断线按 2s → 4s → 8s → 16s → 30s 指数退避，降低射频和握手耗电
        let wait: Double
        if let explicit = delay {
            retryAttempt = 0
            wait = explicit
        } else {
            wait = min(30.0, 2.0 * pow(2.0, Double(min(retryAttempt, 4))))
            retryAttempt += 1
        }
        let ticket = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.generation == ticket else { return }
            self.open()
        }
    }

    func ping(_ done: ((Double?) -> Void)? = nil) {
        guard let t = task, connected else {
            done?(nil)
            return
        }
        let t0 = Date()
        t.sendPing { [weak self] err in
            DispatchQueue.main.async {
                guard let self, t === self.task else { return }
                if err != nil { self.retry(); done?(nil); return }
                let ms = Date().timeIntervalSince(t0) * 1000
                self.latencyMs = ms
                done?(ms)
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
        let base64: String
        if samples.isEmpty {
            base64 = ""
        } else {
            base64 = samples.withUnsafeBytes { raw in
                Data(raw).base64EncodedString()
            }
        }
        let payload: [String: Any] = [
            "task_id": taskId,
            "source": "mic",
            "data": base64,
            "is_final": isFinal,
            "time_start": timeStart,
            "seg_duration": 60.0,
            "seg_overlap": 4.0,
            "context": context,
            "language": language
        ]
        if audioID != taskId { discardAudio(); audioID = taskId }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return }
        if connected { send(text); return }
        // Only buffer a cold start. Never splice a partially delivered utterance across sockets.
        pendingBytes += data.count
        guard pendingBytes <= 1_000_000 else {
            discardAudio()
            onInterrupted?()
            return
        }
        pending.append(text)
    }

    private func send(_ text: String) {
        guard let task else { return }
        sentAudio = true
        task.send(.string(text)) { [weak self, weak task] error in
            guard error != nil else { return }
            DispatchQueue.main.async {
                guard let self, let task, task === self.task else { return }
                self.retry()
            }
        }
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
                       let id = json["task_id"] as? String {
                        let isFinal = json["is_final"] as? Bool ?? false
                        let text = json["text"] as? String ?? ""
                        self.onResult?(id, isFinal, text, isFinal ? Self.serverDuration(json) : nil)
                    }
                    self.receive(ws)
                case .failure:
                    self.retry()
                }
            }
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard webSocketTask === task else { return }
        retryAttempt = 0
        connected = true
        pending.forEach(send)
        pending.removeAll()
        pendingBytes = 0
        onOpen?()
        ping()
        // 空闲保活拉长到 45 秒，减少 4G/5G 蜂窝基带频繁唤醒
        pingTimer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            self?.ping()
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard webSocketTask === task else { return }
        retry()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.task else { return }
        retry()
    }
}
