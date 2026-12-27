// Mac 与 iPhone 键盘共用的 16 kHz 单声道前端。每次按下独立统计，不保存录音。
import Foundation

enum AudioPreprocess {
    static let sampleRate = 16_000
    static let frameSize = 320          // 20ms @ 16kHz
    static let preRollSamples = 2_400   // 150ms 起音余量，完整保留轻辅音起音

    static func level(_ samples: some Collection<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var energy: Float = 0
        for x in samples { energy += x * x }
        return min(1, max(0, (10 * log10(max(energy / Float(samples.count), 1e-12)) + 55) / 40))
    }

    /// 只为低于原门槛的声音补充证据。短窗跨采集回调连续累计，不依赖网络分片大小。
    struct VoiceActivity {
        private(set) var hasSignal = false
        private(set) var firstQuietSample: Int?
        private(set) var recentQuietSpeech = false
        var hasSamples: Bool { count > 0 }
        var hasQuietSpeech: Bool { firstQuietSample != nil }

        private var count = 0
        private var frame = [Float](repeating: 0, count: frameSize)
        private var noise: Float?
        private var consecutive = 0
        private var lastQuietEnd = 0

        mutating func reset() { self = Self() }

        /// 一次发送可能合并多个采集回调，按实际待发长度查找轻声，不跨块抬升静音。
        func containsQuietSpeech(inLast samples: Int) -> Bool {
            lastQuietEnd > 0 && count - lastQuietEnd < samples
        }

        /// 返回给波形显示的电平。始终保留原始电平，确认轻声后才补足视觉反馈。
        mutating func observe(_ samples: [Float], level: Float) -> Float {
            var detected: Float = 0
            for x in samples {
                if x != 0 { hasSignal = true }
                frame[count % frameSize] = x
                count += 1
                if count % frameSize == 0 {
                    detected = max(detected, finishFrame())
                }
            }
            // 尾音只看本次回调，不能把紧接着的停顿算作发声。
            recentQuietSpeech = detected > 0
            guard detected > 0, level < 0.04 else { return level }
            return max(level, min(0.25, (20 * log10(detected * SoftAGC.maxGain) + 55) / 40))
        }

        private mutating func finishFrame() -> Float {
            let mean = frame.reduce(0, +) / Float(frameSize)
            var energy: Float = 0, peak: Float = 0
            for x in frame {
                let value = x - mean
                energy += value * value
                peak = max(peak, abs(value))
            }
            let rms = sqrt(energy / Float(frameSize))
            let floor = noise ?? 0.00035
            // 仅针对约 -63 至 -38 dBFS 的弱音。限制峰均比，排除平稳纯音和孤立敲击。
            guard rms >= max(0.0007, 1.8 * floor), rms < 0.012,
                  peak > 1.55 * rms, peak < 7 * rms, hasPitch(mean: mean) else {
                // 仅从未通过的低能量窗估计底噪，下降快、上升慢。
                if rms < 0.012 {
                    noise = floor + (rms - floor) * (rms < floor ? 0.65 : 0.04)
                }
                consecutive = 0
                return 0
            }
            consecutive += 1
            guard consecutive >= 3 else { return 0 }
            if firstQuietSample == nil { firstQuietSample = count - 3 * frameSize }
            lastQuietEnd = count
            return rms
        }

        // 在 2.5～12.5 ms 的延迟范围粗查周期性。仅弱音候选窗进入，按 4 倍步长
        // 计算归一化自相关；连续三窗都有证据才接受，避免把持续的风噪当作说话。
        private func hasPitch(mean: Float) -> Bool {
            for lag in stride(from: 40, through: 200, by: 4) {
                var a: Float = 0, b: Float = 0, cross: Float = 0
                for i in stride(from: lag, to: frameSize, by: 4) {
                    let x = frame[i] - mean, y = frame[i - lag] - mean
                    a += x * x
                    b += y * y
                    cross += x * y
                }
                if cross > 0 && cross * cross > 0.65 * 0.65 * a * b { return true }
            }
            return false
        }
    }

    /// 取原门槛与轻声证据中更早的起点，仍保留 150ms 起音。
    static func trimLeadingSilence(_ samples: [Float], firstQuietSample: Int? = nil) -> [Float] {
        guard samples.count > preRollSamples + frameSize else { return samples }
        var firstVoice = firstQuietSample
        var offset = 0
        while offset < min(firstVoice ?? samples.count, samples.count) {
            let end = min(offset + frameSize, samples.count)
            if level(samples[offset..<end]) > 0 {
                firstVoice = offset
                break
            }
            offset = end
        }
        guard let voiceAt = firstVoice, voiceAt < samples.count, voiceAt > preRollSamples else { return samples }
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
        private var quietSamples = 0
        private var quietGain: Float = 1

        mutating func reset() {
            self = Self()
        }

        mutating func process(_ samples: [Float], quietSpeech: Bool = false,
                              beforeOriginalGate: Bool = false) -> [Float] {
            guard !samples.isEmpty else { return samples }
            var chunkPeak: Float = 0
            for x in samples {
                let a = abs(x)
                if a > chunkPeak { chunkPeak = a }
            }
            if chunkPeak > runningPeak { runningPeak = chunkPeak }
            // Mac 提前送出的轻声原先会和首个正常音量块合并。只累计峰值，避免给
            // 后续正常语音多算几轮增益。iPhone 一直逐块流式处理，沿用原有节奏。
            if !beforeOriginalGate && runningPeak >= Self.weakFloorPeak {
                let desired: Float = runningPeak >= Self.normalPeak
                    ? 1.0
                    : min(Self.maxGain, max(1.0, Self.targetPeak / runningPeak))
                let alpha: Float = desired < currentGain ? 0.6 : 0.25
                currentGain += (desired - currentGain) * alpha
                if abs(currentGain - 1.0) <= 0.03 { currentGain = 1.0 }
            }

            // 低于旧增益下限的轻声立即补偿。大声后连续约 200ms 都很轻才重新抬升，
            // 避免正常句子中的停顿或单个轻辅音拉高增益。两路取大值，不叠乘。
            if quietSpeech && chunkPeak > 0.0007 && chunkPeak < 0.03 {
                quietSamples += min(samples.count, sampleRate / 10)
                if beforeOriginalGate || runningPeak < Self.weakFloorPeak || quietSamples >= sampleRate / 5 {
                    quietGain += (min(Self.maxGain, 0.06 / chunkPeak) - quietGain) * 0.25
                }
            } else {
                quietSamples = 0
                quietGain = 1
            }
            let g = max(currentGain, quietGain)
            guard g > 1 else { return samples }
            return samples.map { x in
                let y = x * g
                if abs(y) <= 0.85 { return y }
                let sign: Float = y >= 0 ? 1 : -1
                return sign * (0.85 + 0.14 * tanh((abs(y) - 0.85) / 0.14))
            }
        }
    }
}
