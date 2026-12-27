// 自适应尾音：松手前已经静默一段时，缩短松手后的尾音等待，减少空等延迟；仍在发声时保留完整尾音防止吞字。
import Foundation

struct AdaptiveTail {
    /// 视为有效人声的音量下限（0…1 对应 -55…-15 dB，0.04 约 -53.4 dB，保留轻尾音不误切）。
    static let voiceThreshold: Float = 0.04
    /// 停麦后留给最后几块已转换音频进入主队列的冲刷时间。
    static let flushDelay: TimeInterval = 0.05

    private(set) var lastVoiceAt: TimeInterval?

    mutating func reset() {
        lastVoiceAt = nil
    }

    mutating func observe(level: Float, at time: TimeInterval, quietSpeech: Bool = false) {
        // 全句都低于原门槛时仍等满尾音。已有正常发声时，轻声只能延长等待。
        if level >= Self.voiceThreshold || (quietSpeech && lastVoiceAt != nil) {
            lastVoiceAt = time
        }
    }

    /// 返回松开热键后还需继续录制尾音的秒数。
    func waitDuration(releasedAt time: TimeInterval, configuredTail: TimeInterval) -> TimeInterval {
        guard configuredTail > 0 else { return 0 }
        // 还没收到过人声时保留完整尾音，防止刚说一个短字就松手导致漏收。
        guard let lastVoiceAt else { return configuredTail }
        let silence = max(0, time - lastVoiceAt)
        return max(0, min(configuredTail, configuredTail - silence))
    }
}
