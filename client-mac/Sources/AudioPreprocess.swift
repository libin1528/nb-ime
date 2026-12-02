// 轻量音频前端预处理：首段前导静音裁剪（保留 150ms 起音余量，抑制开头热词表回声并减少无效编码），
// 以及仅对弱音量人声生效的软限幅自动增益（正常响度原样透传）。
import Foundation

enum AudioPreprocess {
    static let sampleRate = 16_000
    static let frameSize = 320          // 20ms @ 16kHz
    static let preRollSamples = 2_400   // 150ms 起音余量，完整保留轻辅音起音

    /// 裁掉首段开头超过 150ms 的纯静音；找不到高于 -55 dB 的帧时原样返回。
    static func trimLeadingSilence(_ samples: [Float]) -> [Float] {
        guard samples.count > preRollSamples + frameSize else { return samples }
        var firstVoice: Int?
        var offset = 0
        while offset < samples.count {
            let end = min(offset + frameSize, samples.count)
            if Recorder.level(Array(samples[offset..<end])) > 0 {
                firstVoice = offset
                break
            }
            offset = end
        }
        guard let voiceAt = firstVoice, voiceAt > preRollSamples else { return samples }
        return Array(samples[(voiceAt - preRollSamples)...])
    }

    /// 逐块跟踪峰值并只对偏弱人声做平滑软增益（上限 +12 dB），正常响度麦克风完全不改动采样。
    struct SoftAGC {
        static let weakFloorPeak: Float = 0.0025   // 约 -52 dBFS，低于此视作底噪不放大
        static let normalPeak: Float = 0.08        // 约 -22 dBFS，达到此响度以上原样透传
        static let targetPeak: Float = 0.16        // 目标温和峰值约 -16 dBFS
        static let maxGain: Float = 4.0            // 最多 +12 dB，避免抬高环境底噪

        private(set) var runningPeak: Float = 0
        private(set) var currentGain: Float = 1.0

        mutating func reset() {
            runningPeak = 0
            currentGain = 1.0
        }

        mutating func process(_ samples: [Float]) -> [Float] {
            guard !samples.isEmpty else { return samples }
            var chunkPeak: Float = 0
            for x in samples {
                let a = abs(x)
                if a > chunkPeak { chunkPeak = a }
            }
            if chunkPeak > runningPeak { runningPeak = chunkPeak }
            guard runningPeak >= Self.weakFloorPeak else { return samples }
            let desired: Float = runningPeak >= Self.normalPeak
                ? 1.0
                : min(Self.maxGain, max(1.0, Self.targetPeak / runningPeak))
            // 增益下降快、上升慢，避免爆音和呼吸感。
            let alpha: Float = desired < currentGain ? 0.6 : 0.25
            currentGain += (desired - currentGain) * alpha
            guard abs(currentGain - 1.0) > 0.03 else {
                currentGain = 1.0
                return samples
            }
            let g = currentGain
            return samples.map { x in
                let y = x * g
                if abs(y) <= 0.85 { return y }
                let sign: Float = y >= 0 ? 1 : -1
                return sign * (0.85 + 0.14 * tanh((abs(y) - 0.85) / 0.14))
            }
        }
    }
}
