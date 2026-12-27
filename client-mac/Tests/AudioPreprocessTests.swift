// swiftc -swift-version 5 Sources/AudioPreprocess.swift Tests/AudioPreprocessTests.swift -o /tmp/nbime-preprocess-tests
import Foundation

@main enum AudioPreprocessTests {
    static var passed = 0, failed = 0
    static func check(_ value: @autoclosure () -> Bool, _ name: String) {
        if value() { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }

    static func main() {
        // 1.5s 静音 + 0.5s 人声（16kHz）
        let silence = [Float](repeating: 0, count: 24_000)
        let voice = [Float](repeating: 0.15, count: 8_000)
        let trimmed = AudioPreprocess.trimLeadingSilence(silence + voice)
        check(trimmed.count == AudioPreprocess.preRollSamples + voice.count,
              "裁掉超长前导静音并严格保留 150ms 起音余量")

        let shortLead = [Float](repeating: 0, count: 1_600) + voice
        check(AudioPreprocess.trimLeadingSilence(shortLead).count == shortLead.count,
              "前导静音不足 150ms 时原样保留")

        let pureSilence = [Float](repeating: 0, count: 16_000)
        check(AudioPreprocess.trimLeadingSilence(pureSilence).count == pureSilence.count,
              "全静音输入安全原样返回")

        // 正常响度麦克风应原样透传
        var agc = AudioPreprocess.SoftAGC()
        let loud = [Float](repeating: 0.25, count: 1_600)
        check(agc.process(loud) == loud, "正常响度语音原样透传不失真")

        // 弱音量麦克风（peak=0.02）应获得平滑增益且不削波
        agc.reset()
        let weak = [Float](repeating: 0.02, count: 1_600)
        let boosted1 = agc.process(weak)
        let boosted2 = agc.process(weak)
        check((boosted1.max() ?? 0) > 0.02 && (boosted2.max() ?? 0) >= (boosted1.max() ?? 0),
              "弱音量语音平滑抬升响度")
        check((boosted2.max() ?? 0) <= 0.02 * AudioPreprocess.SoftAGC.maxGain + 0.001,
              "增益严格受 +12 dB 上限约束")

        // 突发大声不能削波超过 1.0
        let spike = agc.process([Float](repeating: 0.9, count: 160))
        check((spike.max() ?? 0) < 1.0, "突发高音量经软限幅不削波")

        // 极微弱底噪不放大
        agc.reset()
        let noise = [Float](repeating: 0.0005, count: 1_600)
        check(agc.process(noise) == noise, "极低底噪不触发增益")

        // 低于两端旧门槛的谐波信号。分片故意不总是 20ms 的整数倍。
        let quiet: [Float] = (0..<1600).map { i in
            let angle = 2 * Double.pi * 200 * Double(i) / 16000
            return Float(0.00138 * (sin(angle) + 0.48 * sin(2 * angle)))
        }
        check(AudioPreprocess.level(quiet) == 0, "轻声用例确实低于旧门槛")
        var activity = AudioPreprocess.VoiceActivity()
        check(!activity.hasSamples && !activity.hasSignal, "未收到采样")
        _ = activity.observe(silence, level: 0)
        check(activity.hasSamples && !activity.hasSignal, "收到全零采样")
        let short = Array(quiet.prefix(640))
        _ = activity.observe(short, level: 0)
        check(activity.hasSignal && !activity.hasQuietSpeech, "40ms 不足以判定轻声")
        _ = activity.observe([Float](repeating: 0, count: 320), level: 0)
        _ = activity.observe(short, level: 0)
        check(!activity.hasQuietSpeech, "隔开的两个短音不会拼成一次发声")
        for size in [257, 800, 1600, 2048] {
            activity.reset()
            let input = silence + quiet
            var display: Float = 0
            for i in stride(from: 0, to: input.count, by: size) {
                let block = Array(input[i..<min(i + size, input.count)])
                display = max(display, activity.observe(block, level: AudioPreprocess.level(block)))
            }
            check(activity.firstQuietSample == silence.count && display > 0,
                  "分片 \(size) 时正确定位轻声起点并显示波形")
        }
        let kept = AudioPreprocess.trimLeadingSilence(silence + quiet + voice, firstQuietSample: activity.firstQuietSample)
        check(kept == Array(silence.suffix(AudioPreprocess.preRollSamples)) + quiet + voice,
              "正常音量之前的轻声和 150ms 余量完整保留")
        _ = activity.observe([Float](repeating: 0, count: 800), level: 0)
        check(!activity.recentQuietSpeech && !activity.containsQuietSpeech(inLast: 800)
              && activity.containsQuietSpeech(inLast: 1600),
              "后一块静音不延长尾音，合并发送时仍可补偿前一块轻声")
        _ = activity.observe(pureSilence, level: 0)
        check(activity.hasQuietSpeech && !activity.recentQuietSpeech, "停顿后仍可提交整句，额外增益已停止")
        activity.reset()
        check(!activity.hasSamples && !activity.hasQuietSpeech && !activity.recentQuietSpeech,
              "上一句的发声证据不会进入下一句")

        let hum = (0..<8000).map { Float(0.0015 * sin(2 * Double.pi * 100 * Double($0) / 16000)) }
        var seed: UInt32 = 37
        let hiss: [Float] = (0..<8000).map { _ in
            seed = seed &* 1664525 &+ 1013904223
            return (Float(seed) / Float(UInt32.max) - 0.5) * 0.005
        }
        var click = pureSilence
        click[4321] = 0.02
        for (name, sound) in [("持续嗡声", hum), ("白噪声", hiss), ("孤立脉冲", click), ("直流偏置", noise)] {
            activity.reset()
            _ = activity.observe(silence + sound, level: 0)
            check(!activity.hasQuietSpeech, "静音后出现\(name)不触发轻声补偿")
        }

        agc.reset()
        check(agc.process(quiet) == quiet, "缺少发声证据时不抬升极弱声音")
        check(agc.process(quiet, quietSpeech: true) != quiet, "确认轻声后可突破旧增益下限")
        check(agc.process(loud, quietSpeech: true) == loud, "恢复正常音量时不继承额外增益")
        check(agc.process(quiet, quietSpeech: true) == quiet, "正常语音后的单个弱音块不增益")
        check(agc.process(quiet, quietSpeech: true) != quiet, "正常语音后持续变轻时恢复增益")
        check(agc.process(noise) == noise && agc.process(loud) == loud, "停顿和后续正常音量不被抬升")

        // Mac 原先会把低均方根、偶有较高峰值的起音和第一块正常音量合并处理。
        agc.reset()
        var onset = quiet
        onset[123] = 0.004
        _ = agc.process(onset, quietSpeech: true, beforeOriginalGate: true)
        _ = agc.process(onset, quietSpeech: true, beforeOriginalGate: true)
        check(agc.process(loud) == loud, "Mac 提前发送低电平起音不改变后续正常语音")

        print("AudioPreprocess: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
