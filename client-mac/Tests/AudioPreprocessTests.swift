// swiftc -swift-version 5 Sources/Audio.swift Sources/RecordingEngine.swift Sources/AudioPreprocess.swift Tests/AudioPreprocessTests.swift -o /tmp/nbime-preprocess-tests
import Foundation

enum Settings {
    struct Value { var micUID = ""; var sounds = false }
    static var current = Value()
}
enum Log { static func w(_ text: String) {} }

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

        print("AudioPreprocess: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
