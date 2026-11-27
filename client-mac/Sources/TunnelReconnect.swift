// SSH 的启动、重试和换网重建由主线程串行调度。
import Foundation

final class TunnelReconnect {
    private(set) var online = false
    var isBusy = { false }
    var perform: ((Bool) -> Void)?   // true 时允许替换仍在运行的旧隧道
    private var pending: DispatchWorkItem?
    private var rebuildDeadline: TimeInterval?
    private var lastAttempt: TimeInterval?
    private let now: () -> TimeInterval
    private let schedule: (TimeInterval, DispatchWorkItem) -> Void

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         schedule: @escaping (TimeInterval, DispatchWorkItem) -> Void = {
             DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1)
         }) {
        self.now = now
        self.schedule = schedule
    }

    func pathChanged(online available: Bool) {
        let wasOnline = online
        online = available
        if !available {
            cancelPending()
            lastAttempt = nil
        } else if !wasOnline {
            cancelPending()
            rebuildDeadline = now() + 30
            rebuildWhenIdle()
        } else {
            requestRebuild()
        }
    }

    func woke() {
        // 恢复路径后已经发起的连接，也覆盖紧随其后的唤醒通知。
        guard online, lastAttempt.map({ now() - $0 >= 2 }) ?? true else { return }
        requestRebuild()
    }

    func retry(after delay: TimeInterval) {
        guard online, pending == nil else { return }
        enqueue(after: delay) { [weak self] in self?.attempt(rebuild: false) }
    }

    func cancelPending() {
        pending?.cancel()
        pending = nil
        rebuildDeadline = nil
    }

    private func requestRebuild() {
        guard rebuildDeadline == nil else { return }
        rebuildDeadline = now() + 32    // 先合并 2 秒内的通知，忙时最多再等 30 秒
        enqueue(after: 2) { [weak self] in self?.rebuildWhenIdle() }
    }

    private func rebuildWhenIdle() {
        guard online, let deadline = rebuildDeadline else { return }
        if isBusy(), now() < deadline {
            enqueue(after: min(2, deadline - now())) { [weak self] in self?.rebuildWhenIdle() }
        } else {
            attempt(rebuild: true)
        }
    }

    private func attempt(rebuild: Bool) {
        guard online else { return }
        rebuildDeadline = nil
        lastAttempt = now()
        perform?(rebuild)
    }

    private func enqueue(after delay: TimeInterval, _ action: @escaping () -> Void) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pending = nil
            action()
        }
        pending = work
        schedule(delay, work)
    }
}
