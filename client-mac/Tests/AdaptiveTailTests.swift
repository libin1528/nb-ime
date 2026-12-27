// swiftc -swift-version 5 Sources/AdaptiveTail.swift Tests/AdaptiveTailTests.swift -o /tmp/nbime-adaptive-tail-tests
import Foundation

@main enum AdaptiveTailTests {
    static var passed = 0, failed = 0
    static func check(_ value: @autoclosure () -> Bool, _ name: String) {
        if value() { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }
    static func approx(_ a: TimeInterval, _ b: TimeInterval) -> Bool { abs(a - b) < 0.0001 }

    static func main() {
        var tail = AdaptiveTail()
        check(approx(tail.waitDuration(releasedAt: 10.0, configuredTail: 0.25), 0.25),
              "未检测到人声时保留完整尾音，避免短字漏收")

        tail.observe(level: 0.01, at: 10.1)
        check(tail.lastVoiceAt == nil && approx(tail.waitDuration(releasedAt: 10.5, configuredTail: 0.25), 0.25),
              "低于人声阈值的底噪不触发提前截断")

        tail.observe(level: 0.25, at: 11.0)
        check(approx(tail.waitDuration(releasedAt: 11.0, configuredTail: 0.25), 0.25),
              "说话当下立刻松手保留完整尾音")
        check(approx(tail.waitDuration(releasedAt: 11.10, configuredTail: 0.25), 0.15),
              "松手前已静默 0.10s，只补足剩余 0.15s 尾音")
        check(approx(tail.waitDuration(releasedAt: 11.30, configuredTail: 0.25), 0.0),
              "松手前已静默超过尾音时长，直接结束不空等")
        check(approx(tail.waitDuration(releasedAt: 11.30, configuredTail: 0.0), 0.0),
              "配置尾音为 0 时直接返回 0")
        check(approx(tail.waitDuration(releasedAt: 10.9, configuredTail: 0.25), 0.25),
              "时间戳异常倒退时安全兜底为完整尾音")

        tail.reset()
        check(tail.lastVoiceAt == nil && approx(tail.waitDuration(releasedAt: 12.0, configuredTail: 0.25), 0.25),
              "reset 清除上一次的人声时间戳")
        tail.observe(level: 0, at: 12.0, quietSpeech: true)
        check(approx(tail.waitDuration(releasedAt: 12.5, configuredTail: 0.25), 0.25),
              "整句都低于原门槛时仍保留完整尾音")
        tail.observe(level: 0.25, at: 13.0)
        tail.observe(level: 0, at: 13.3, quietSpeech: true)
        check(approx(tail.waitDuration(releasedAt: 13.35, configuredTail: 0.25), 0.20),
              "从正常说话变为轻声时按最近一次轻声保留尾音")

        print("AdaptiveTail: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
