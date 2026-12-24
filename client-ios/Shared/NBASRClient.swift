import Foundation

/// 与桌面端 Network.swift 完全一致的 CapsWriter WebSocket 识别客户端。
/// 协议：JSON 文本帧，音频为 16 kHz 单声道 Float32 的 Base64。
final class NBASRClient: NSObject, URLSessionWebSocketDelegate {
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private var pingTimer: Timer?
    private var reconnectScheduled = false
    private var stopped = false

    private(set) var url: URL?
    private(set) var connected = false {
        didSet {
            if oldValue != connected { onState?(connected) }
        }
    }
    private(set) var latencyMs: Double?

    var onState: ((Bool) -> Void)?
    var onResult: ((_ taskId: String, _ isFinal: Bool, _ text: String) -> Void)?

    override init() {
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = true
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
    }

    func connect(to url: URL) {
        self.url = url
        stopped = false
        reconnectScheduled = false
        task?.cancel(with: .goingAway, reason: nil)

        let ws = session.webSocketTask(with: url, protocols: ["binary"])
        ws.maximumMessageSize = 32 << 20
        task = ws
        ws.resume()
        receive(ws)

        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            self?.ping()
        }
    }

    func stop() {
        stopped = true
        pingTimer?.invalidate()
        pingTimer = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        connected = false
    }

    func ping(_ done: ((Double?) -> Void)? = nil) {
        guard let t = task, connected else {
            done?(nil)
            return
        }
        let t0 = Date()
        t.sendPing { [weak self] err in
            DispatchQueue.main.async {
                let ms = err == nil ? Date().timeIntervalSince(t0) * 1000 : nil
                if let ms { self?.latencyMs = ms }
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
        sendJSON(payload)
    }

    private func sendJSON(_ obj: [String: Any]) {
        guard let task,
              let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { _ in }
    }

    private func scheduleReconnect() {
        connected = false
        guard !stopped, !reconnectScheduled, let url else { return }
        reconnectScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self, !self.stopped else { return }
            self.connect(to: url)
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
                        self.onResult?(id, isFinal, text)
                    }
                    self.receive(ws)
                case .failure:
                    self.scheduleReconnect()
                }
            }
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard webSocketTask === task else { return }
        connected = true
        ping()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard webSocketTask === task else { return }
        scheduleReconnect()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.task else { return }
        scheduleReconnect()
    }
}
