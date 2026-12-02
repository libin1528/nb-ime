// AppKit 只提交录音请求，硬件队列可以一直卡在驱动里，界面和退出都不等它。
import Cocoa

final class MicrophoneCapture {
    enum StartupState: String {
        case queued = "等待录音队列"
        case opening = "正在打开麦克风"
        case opened = "录音引擎已启动"
    }

    private final class Request {
        private let lock = NSLock()
        private var open = true
        var mayOpen: Bool {
            lock.lock(); defer { lock.unlock() }
            return open
        }
        func release() {
            lock.lock(); open = false; lock.unlock()
        }
    }

    private let queue = DispatchQueue(label: "NBIME.microphone", qos: .userInitiated)
    private var recorder: Recorder?
    private var request = Request()
    private(set) var startupState: StartupState = .queued
    private(set) var input: InputDevice?
    private(set) var warnedAboutSilence = false
    var onSamples: (([Float]) -> Void)?
    var onSilence: ((InputDevice) -> Void)?
    var onFailure: ((Error) -> Void)?

    init(makeEngine: @escaping () -> RecordingEngine = { SystemRecordingEngine() },
         currentDevice: @escaping (String) -> InputDevice? = InputDevices.current,
         notifications: NotificationCenter = .default,
         workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        let worker = queue
        let recorder = Recorder(makeEngine: makeEngine, currentDevice: currentDevice,
                                deliver: { work in worker.async { work() } },
                                later: { delay, work in worker.asyncAfter(deadline: .now() + delay) { work() } },
                                notifications: notifications, workspaceNotifications: workspaceNotifications)
        self.recorder = recorder
        recorder.onInput = { [weak self] device in
            DispatchQueue.main.async { [weak self] in self?.input = device }
        }
    }

    func prepare() {
        guard let recorder else { return }
        let uid = Settings.current.micUID
        queue.async {
            recorder.preferredUID = uid
            do { try recorder.prepare() }
            catch { Log.w("预备麦克风失败：\(error.localizedDescription)，下次开麦重试") }
        }
    }

    func start() {
        guard let recorder else { return }
        request.release()
        let token = Request()
        request = token
        startupState = .queued
        warnedAboutSilence = false
        let uid = Settings.current.micUID
        queue.async { [weak self] in
            guard token.mayOpen else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.request === token else { return }
                self.startupState = .opening
            }
            recorder.preferredUID = uid
            recorder.mayOpen = { token.mayOpen }
            recorder.onSamples = { [weak self] samples in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.request === token else { return }
                    self.onSamples?(samples)
                }
            }
            recorder.onSilence = { [weak self] device in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.request === token, token.mayOpen else { return }
                    self.warnedAboutSilence = true
                    self.onSilence?(device)
                }
            }
            recorder.onFailure = { [weak self] error in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.request === token, token.mayOpen else { return }
                    self.onFailure?(error)
                }
            }
            do {
                try recorder.start()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.request === token else { return }
                    self.startupState = .opened
                }
            }
            catch { recorder.onFailure?(error) }
        }
    }

    func monitorSilence() {
        guard let recorder else { return }
        queue.async { recorder.monitorSilence() }
    }

    func switchInput(to device: InputDevice, completion: @escaping (Result<Void, Error>) -> Void) {
        guard let recorder else { return }
        let token = request
        queue.async { [weak self] in
            let result = Result { try recorder.switchInput(to: device) }
            DispatchQueue.main.async { [weak self] in
                guard self?.request === token else { return }
                completion(result)
            }
        }
    }

    func finish() {
        request.release()
        guard let recorder else { return }
        queue.async { recorder.finish() }
    }

    func stop() {
        request.release()
        guard let recorder else { return }
        queue.async { recorder.stop() }
    }

    func shutdown() {
        request.release()
        request = Request()
        guard let recorder else { return }
        self.recorder = nil
        queue.async { recorder.shutdown() }
    }

    deinit { shutdown() }
}
