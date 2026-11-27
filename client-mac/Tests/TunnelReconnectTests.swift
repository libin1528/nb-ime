// 在独立进程中验证重连的时序，不改动测试机的网络。
import Foundation

private final class Replay {
    var time: TimeInterval = 0
    var queue: [(TimeInterval, DispatchWorkItem)] = []
    var actions: [Bool] = []
    var busy = false
    lazy var policy: TunnelReconnect = {
        let policy = TunnelReconnect(now: { self.time }, schedule: { self.queue.append((self.time + $0, $1)) })
        policy.perform = { self.actions.append($0) }
        policy.isBusy = { self.busy }
        return policy
    }()

    func advance(_ seconds: TimeInterval) {
        let end = time + seconds
        while let index = queue.indices.min(by: { queue[$0].0 < queue[$1].0 }), queue[index].0 <= end {
            let (deadline, item) = queue.remove(at: index)
            time = deadline
            item.perform()
        }
        time = end
    }

    func connected() {
        policy.pathChanged(online: true)
        advance(5)
        actions.removeAll()
    }
}

@main struct TunnelReconnectTests {
    static func main() {
        var passed = 0
        func check(_ name: String, _ test: (Replay) -> Bool) {
            guard test(Replay()) else { fatalError(name) }
            passed += 1
            print("PASS", name)
        }

        check("等待第一条可用路径，离线时忽略唤醒和退出") { r in
            r.policy.retry(after: 3)
            r.policy.woke()
            r.policy.pathChanged(online: false)
            r.policy.retry(after: 5)
            r.advance(60)
            return r.actions.isEmpty
        }
        check("恢复当下连接，前后两次唤醒只启动一次") { r in
            r.policy.pathChanged(online: false)
            r.policy.woke()
            r.policy.pathChanged(online: true)
            guard r.actions == [true] else { return false }
            r.advance(1)
            r.policy.woke()
            r.advance(5)
            return r.actions == [true]
        }
        for delay in [3.0, 5.0] {
            check("离线撤销已排队的重试，延迟 " + String(delay)) { r in
                r.connected()
                r.policy.retry(after: delay)
                r.advance(1)
                r.policy.pathChanged(online: false)
                r.advance(20)
                return r.actions.isEmpty
            }
            check("在线失败仍按原间隔重试一次，延迟 " + String(delay)) { r in
                r.connected()
                r.policy.retry(after: delay)
                r.policy.retry(after: delay)
                r.advance(delay - 1)
                guard r.actions.isEmpty else { return false }
                r.advance(1)
                return r.actions == [false]
            }
        }
        check("切网、唤醒和 SSH 退出共享一次重连") { r in
            r.connected()
            r.policy.retry(after: 3)
            r.policy.woke()
            r.policy.pathChanged(online: true)
            r.policy.retry(after: 3)
            r.advance(10)
            return r.actions == [true]
        }
        check("连续切网期间失去路径，取消旧重建，恢复立即连接") { r in
            r.connected()
            r.policy.pathChanged(online: true)
            r.advance(1)
            r.policy.pathChanged(online: false)
            r.policy.woke()
            r.advance(20)
            guard r.actions.isEmpty else { return false }
            r.policy.pathChanged(online: true)
            r.advance(10)
            return r.actions == [true]
        }
        check("正在听写时等到空闲再重建") { r in
            r.connected()
            r.busy = true
            r.policy.woke()
            r.advance(10)
            guard r.actions.isEmpty else { return false }
            r.busy = false
            r.advance(2)
            return r.actions == [true]
        }
        check("连续通知不延长听写的等待上限") { r in
            r.connected()
            r.busy = true
            r.policy.pathChanged(online: true)
            for _ in 0..<31 {
                r.advance(1)
                r.policy.woke()
            }
            guard r.actions.isEmpty else { return false }
            r.advance(1)
            return r.actions == [true]
        }
        check("忙时离线也会取消重建") { r in
            r.connected()
            r.busy = true
            r.policy.woke()
            r.advance(4)
            r.policy.pathChanged(online: false)
            r.busy = false
            r.advance(40)
            return r.actions.isEmpty
        }
        check("替换连接设置时撤回旧定时器") { r in
            r.connected()
            r.policy.retry(after: 3)
            r.policy.cancelPending()
            r.advance(5)
            return r.actions.isEmpty
        }
        check("同一个隧道只启动一个 SSH，退出只安排一次重试") { _ in
            var settings = Settings()
            settings.tunnelHost = "-V"   // 走真实 ssh 的本地版本查询，无需网络
            let tunnel = Tunnel(settings)
            var retries: [TimeInterval] = []
            var exits = 0
            tunnel.onExit = { _ in exits += 1 }
            tunnel.onRetry = { retries.append($0) }
            tunnel.start()
            tunnel.start()
            guard tunnel.hasProcess else { return false }
            let deadline = Date().addingTimeInterval(5)
            while retries.isEmpty && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            guard !tunnel.hasProcess, exits == 1, retries == [3] else { return false }
            tunnel.stop()
            tunnel.start()
            return !tunnel.hasProcess
        }
        print("\(passed) passed, 0 failed, 0 skipped")
    }
}
