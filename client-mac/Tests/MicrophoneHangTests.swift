// 用 AppKit 运行真实菜单的动作与 AppController 的退出清理；不连接真实麦克风或识别服务。
import Cocoa
import CoreAudio

private final class StalledEngine: RecordingEngine {
    let onFormat: () -> Void
    let onStart: () -> Void
    init(onFormat: @escaping () -> Void, onStart: @escaping () -> Void) {
        self.onFormat = onFormat
        self.onStart = onStart
    }
    var format: RecordingFormat {
        precondition(!Thread.isMainThread)
        onFormat()
        return RecordingFormat(rate: 48000, channels: 1)
    }
    var isRunning = false
    var notificationObject: AnyObject { self }
    func selectDevice(_ id: AudioDeviceID) throws { precondition(!Thread.isMainThread) }
    func start(mayOpen: () -> Bool, _ samples: @escaping ([Float]) -> Void) throws {
        precondition(!Thread.isMainThread)
        onStart()
        isRunning = true
        samples([0.5])
    }
    func stop() { precondition(!Thread.isMainThread); isRunning = false }
}

private final class HangProbe: NSObject, NSApplicationDelegate {
    let wake = NotificationCenter()
    let release = DispatchSemaphore(value: 0)
    let remainStalled = CommandLine.arguments.contains("--quit-stalled")
    let stallDuringStart = CommandLine.arguments.contains("--release-in-start")
    var handledMenu = false
    var recovered = false
    var starts = 0   // 硬件队列独占
    lazy var capture = MicrophoneCapture(makeEngine: {
        var first = true
        return StalledEngine(onFormat: {
            guard first else { return }
            first = false
            DispatchQueue.main.async { self.whileStalled() }
            self.release.wait()
        }, onStart: { self.starts += 1; precondition(self.starts == 1) })
    }, currentDevice: { _ in
        precondition(!Thread.isMainThread)
        return InputDevice(id: 1, uid: "mock", name: "test")
    }, notifications: NotificationCenter(), workspaceNotifications: wake)
    lazy var controller = AppController(recorder: capture)
    lazy var bar = MenuBar(recentEntries: { [] }, hotkeys: { [61] }, editedCount: { 0 })

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = controller
        capture.onSamples = { samples in
            precondition(Thread.isMainThread && samples == [0.5] && !self.remainStalled)
            self.recovered = true
            self.quitFromMenu()
        }
        if stallDuringStart { capture.start(); return }
        wake.post(name: NSWorkspace.didWakeNotification, object: nil)
    }

    func whileStalled() {
        precondition(Thread.isMainThread)
        if !stallDuringStart { capture.start() }
        capture.finish()
        capture.stop()
        bar.onPause = { self.handledMenu = true }
        bar.menuWillOpen(bar.menu)
        bar.menuNeedsUpdate(bar.menu)
        bar.menu.performActionForItem(at: bar.menu.indexOfItem(withTitle: "暂停语音输入"))
        precondition(handledMenu)
        if remainStalled { quitFromMenu() }
        else {
            // 上一次已松开，恢复硬件后只有这一次按键可以真正启动。
            capture.start()
            release.signal()
        }
    }

    func quitFromMenu() {
        bar.menu.performActionForItem(at: bar.menu.indexOfItem(withTitle: "退出"))
    }

    func applicationWillTerminate(_ n: Notification) {
        controller.applicationWillTerminate(n)
        precondition(handledMenu && (remainStalled || recovered))
        print(remainStalled ? "PASS menu and quit while microphone format is blocked" :
                              "PASS released request skipped and next recording delivered")
        fflush(stdout)
    }
}

@main enum MicrophoneHangTests {
    static func main() {
        // 若错误实现再次堵住主线程，独立看门狗让测试失败。
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { exit(2) }
        let app = NSApplication.shared
        let probe = HangProbe()
        app.setActivationPolicy(.accessory)
        app.delegate = probe
        withExtendedLifetime(probe) { app.run() }
    }
}
