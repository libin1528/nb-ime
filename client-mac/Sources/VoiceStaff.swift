// 与 iOS 默认「光影琴谱」100% 同源的桌面端 120Hz 物理琴弦引擎：
// - 普通语音听写：日落暖金三弦丝绸琴谱；
// - AI 模式（双击长按 / 选区改写）：雪青色三弦丝绸琴谱，与移动端 AI 视觉语言统一；
// - 静候态（按住思考、暂未收到声音）：琴弦缓缓平伏如水面，中央浮现 4.2s 慢呼吸月光核与极轻微星，无声陪伴；
// - 松手处理态：琴弦平伏为一道轻柔水平弦，同色微光沿弦优雅扫过。

import Cocoa

struct VoiceStaff {
    private static let stepUs: Int = 8333
    private static let stepSec: Double = 8333.0 / 1_000_000.0
    private static let slots: Int = 256
    private static let stringSpeed: Double = 360.0
    private static let stringReach: Double = 240.0
    private static let stringMurmur: Double = 0.14
    private static let sweepPeriodUs: Int = 1_350_000
    private static let sweepHalfWidth: CGFloat = 54.0
    private static let initialWaitSec: Double = 1.4
    private static let pauseWaitSec: Double = 3.2
    private static let breathePeriodSec: Double = 4.2

    private var pastLevels = [Double](repeating: 0, count: slots)
    private var newestSlot: Int = 0
    private var totalUs: Int = 0
    private var restUs: Int = 0
    private var sweepUs: Int = 0

    private var stringLevel: Double = 0
    private var stringVisible: Double = 0
    private var stringEcho: Double = 0
    private var stringSweep: Double = 0
    private var stillness: Double = 0
    private var quietElapsed: Double = 0
    private var hadVoice: Bool = false
    private var crown: CGFloat = 0.16

    /// 0 = 正常收音，1 = 静候思考（暂未收到声音，缓慢呼吸陪伴）
    var stillnessFactor: CGFloat { CGFloat(stillness) }

    /// 0…1 平静深呼吸节律（4.2s 一呼一吸），供胶囊徽章同步微息
    var breathePulse: CGFloat {
        let t = Double(totalUs) / 1_000_000.0
        return CGFloat(0.5 - 0.5 * cos(t * (2.0 * Double.pi / Self.breathePeriodSec)))
    }

    // MARK: - 颜色缓存（与 iOS 端 NBVoicePalette.sunset & AI 雪青色完全一致）

    private static func srgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    private static func makeLineGradient(_ hexes: [UInt32]) -> CGGradient? {
        guard !hexes.isEmpty else { return nil }
        var colors: [CGColor] = [srgb(hexes[0], alpha: 0).cgColor]
        var locs: [CGFloat] = [0.0]
        let n = hexes.count
        for (i, hex) in hexes.enumerated() {
            let pos: CGFloat = n == 1 ? 0.5 : (0.14 + 0.72 * CGFloat(i) / CGFloat(n - 1))
            colors.append(srgb(hex, alpha: 1.0).cgColor)
            locs.append(pos)
        }
        colors.append(srgb(hexes[n - 1], alpha: 0).cgColor)
        locs.append(1.0)
        return CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locs)
    }

    private static func makeRadialGlow(_ hex: UInt32) -> CGGradient {
        let stops = [CGFloat(1.0), 0.52, 0.14, 0.0].map { srgb(hex, alpha: $0).cgColor }
        return CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: stops as CFArray, locations: [0, 0.36, 0.72, 1])!
    }

    // 普通听写 · 日落暖金琴谱
    private static let voiceLightGradient = makeLineGradient([0xEA580C, 0xF59E0B, 0xEC4899])
    private static let voiceDarkGradient  = makeLineGradient([0xFBBF24, 0xFB7185, 0xF472B6])
    private static let voicePadGlow       = makeRadialGlow(0xF59E0B)
    private static let voiceMoonGlow      = makeRadialGlow(0xFBBF24)

    // AI 模式 · 雪青色琴谱
    private static let aiLightGradient    = makeLineGradient([0x9A8FE8, 0x6B5CE0, 0xABA1EE])
    private static let aiDarkGradient     = makeLineGradient([0xC5BDFF, 0x9C8EFF, 0xD8D0FF])
    private static let aiPadGlow          = makeRadialGlow(0x8A7CE8)
    private static let aiMoonGlow         = makeRadialGlow(0xB3A6FA)

    static func accentColor(ai: Bool, dark: Bool) -> NSColor {
        if ai {
            return dark ? srgb(0xB3A6FA) : srgb(0x6B5CE0)
        }
        return dark ? srgb(0xFBBF24) : srgb(0xEA580C)
    }

    /// 与 iOS 端一致的干净单颗矢量四芒星路径（用于雪青 AI 徽章与反馈提示）
    static func drawFourPointStar(in ctx: CGContext, rect: CGRect, color: NSColor) {
        let cx = rect.midX
        let cy = rect.midY
        let rOuter = min(rect.width, rect.height) * 0.46
        let rInner = rOuter * 0.24
        let path = CGMutablePath()
        path.move(to: CGPoint(x: cx, y: cy - rOuter))
        path.addQuadCurve(to: CGPoint(x: cx + rOuter, y: cy), control: CGPoint(x: cx + rInner, y: cy - rInner))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy + rOuter), control: CGPoint(x: cx + rInner, y: cy + rInner))
        path.addQuadCurve(to: CGPoint(x: cx - rOuter, y: cy), control: CGPoint(x: cx - rInner, y: cy + rInner))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy - rOuter), control: CGPoint(x: cx - rInner, y: cy - rInner))
        path.closeSubpath()
        ctx.saveGState()
        ctx.setFillColor(color.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }

    mutating func reset() {
        pastLevels = [Double](repeating: 0, count: Self.slots)
        newestSlot = 0
        totalUs = 0
        restUs = 0
        sweepUs = 0
        stringLevel = 0
        stringVisible = 0
        stringEcho = 0
        stringSweep = 0
        stillness = 0
        quietElapsed = 0
        hadVoice = false
        crown = 0.16
    }

    mutating func tick(target: Float, dt rawDt: TimeInterval, listening: Bool, thinking: Bool, reduceMotion: Bool) {
        let dt = max(1.0 / 240.0, min(0.25, rawDt))
        let heard = max(0.0, min(1.0, Double(target)))

        if listening {
            if heard > 0.025 {
                hadVoice = true
                quietElapsed = 0
            } else {
                quietElapsed += dt
            }
        } else {
            quietElapsed = 0
        }
        let waitThreshold = hadVoice ? Self.pauseWaitSec : Self.initialWaitSec
        let wantStill = listening && quietElapsed >= waitThreshold

        let goalCrown: CGFloat = listening
            ? max(wantStill ? 0.14 : 0.20, min(1.0, CGFloat(target) * 1.15))
            : (thinking ? 0.36 : 0.0)
        let tau: CGFloat = goalCrown > crown ? 0.05 : 0.16
        crown += (goalCrown - crown) * CGFloat(1 - exp(-dt / Double(tau)))

        if reduceMotion {
            stringVisible = (listening || thinking) ? 1.0 : 0.0
            stringEcho = listening ? (wantStill ? 0.25 : 1.0) : 0.0
            stringSweep = thinking ? 1.0 : 0.0
            stillness = wantStill ? 1.0 : 0.0
            stringLevel = (listening && !wantStill) ? 0.35 : 0.0
            return
        }

        let dtUs = Int(dt * 1_000_000.0)
        totalUs += dtUs
        restUs += dtUs
        sweepUs = thinking ? (sweepUs + dtUs) : 0

        let activeMurmur = Self.stringMurmur * (1.0 - stillness * 0.92)
        let goalLevel = listening
            ? (activeMurmur + (1.0 - activeMurmur) * pow(heard, 0.80))
            : 0.0

        func toward(_ from: Double, _ goal: Double, _ tau: Double) -> Double {
            from + (goal - from) * (1.0 - exp(-Self.stepSec / tau))
        }

        while restUs >= Self.stepUs {
            restUs -= Self.stepUs
            // 进入静候态如深呼吸般从容沉静（0.85s），一开口立刻轻盈唤醒（0.06s）
            stillness = toward(stillness, wantStill ? 1.0 : 0.0, wantStill ? 0.85 : 0.06)
            stringLevel = toward(stringLevel, goalLevel, goalLevel > stringLevel ? 0.045 : 0.13)
            stringVisible = toward(stringVisible, (listening || thinking) ? 1.0 : 0.0, 0.055)
            stringEcho = toward(stringEcho, listening ? 1.0 : 0.0, 0.08)
            stringSweep = toward(stringSweep, thinking ? 1.0 : 0.0, 0.08)
            newestSlot = (newestSlot - 1) & (Self.slots - 1)
            pastLevels[newestSlot] = stringLevel
        }
    }

    private func lift(x: Double, left: Double, right: Double, origin: Double, scale: Double, phase: Double, maxSwing: CGFloat) -> CGFloat {
        guard right > left else { return 0 }
        let u = max(0.0, min(1.0, (x - left) / (right - left)))
        let d = sqrt((x - origin) * (x - origin) + 64.0) - 8.0
        let at = max(0.0, (d / Self.stringSpeed - Double(restUs) / 1_000_000.0) / Self.stepSec)
        let i = min(Int(floor(at)), Self.slots - 2)
        let near = pastLevels[(newestSlot + i) & (Self.slots - 1)]
        let far = pastLevels[(newestSlot + i + 1) & (Self.slots - 1)]
        let then = near + (far - near) * min(1.0, at - Double(i))
        let t = Double(totalUs) / 1_000_000.0
        let envelope = pow(sin(Double.pi * u), 0.82) * exp(-d / Self.stringReach)
        let wave = 0.68 * sin(d * 0.085 - t * 14.5 + phase) +
                   0.34 * sin(d * 0.155 - t * 22.0 + phase * 1.6)
        let activeSwing = then * (1.0 - stillness * 0.92) * scale * min(1.0, stringVisible * 2.0) * envelope * wave
        // 静候态保留极轻微的水面慢呼吸起伏（±0.7pt），既有生命感又一目了然「此刻无声」
        let calmTide = stillness * 0.055 * scale * sin(Double.pi * u) * sin(t * (2.0 * Double.pi / Self.breathePeriodSec) + phase * 0.35)
        let swing = activeSwing + calmTide
        return CGFloat(max(-1.0, min(1.0, swing))) * maxSwing
    }

    /// 在胶囊指定区域内绘制极轻垫光 + 三弦丝绸琴谱（收音振波 / 静候微息 / 松手光斑扫过）。
    func draw(in ctx: CGContext, rect: CGRect, ai: Bool, dark: Bool, reduceMotion: Bool) {
        guard rect.width > 16, rect.height > 8 else { return }

        let midX = rect.midX
        let midY = rect.midY
        let maxSwing = min(13.0, rect.height * 0.42)
        let grad = ai
            ? (dark ? Self.aiDarkGradient : Self.aiLightGradient)
            : (dark ? Self.voiceDarkGradient : Self.voiceLightGradient)
        let padGlow = ai ? Self.aiPadGlow : Self.voicePadGlow
        let moonGlow = ai ? Self.aiMoonGlow : Self.voiceMoonGlow
        let accent = Self.accentColor(ai: ai, dark: dark)
        let still = CGFloat(stillness)
        let t = Double(totalUs) / 1_000_000.0
        let breathe: CGFloat = reduceMotion ? 0.55 : CGFloat(0.5 - 0.5 * cos(t * (2.0 * Double.pi / Self.breathePeriodSec)))

        // 1. 极轻同源柔垫光（静候态随 4.2s 呼吸温和舒张，不刺眼）
        let basePad = (dark ? 0.14 : 0.075) * (0.55 + crown * 0.45)
        let stillPad = (dark ? 0.13 : 0.08) * (0.45 + 0.55 * breathe)
        let padAlpha = (basePad * (1 - still) + stillPad * still) * CGFloat(stringVisible)
        if padAlpha > 0.004 {
            ctx.saveGState()
            ctx.setAlpha(min(1, padAlpha))
            ctx.translateBy(x: midX, y: midY)
            let sx = rect.width * (0.46 - still * 0.12 + still * breathe * 0.10)
            let sy = rect.height * (0.56 - still * 0.08 + still * breathe * 0.10)
            ctx.scaleBy(x: sx, y: sy)
            ctx.drawRadialGradient(padGlow, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
            ctx.restoreGState()
        }

        // 2. 三弦丝绸光琴（主弦饱满清晰 + 两道错相轻和声弦；静候态副弦轻隐、主弦温润平伏）
        guard let grad else { return }
        let left = Double(rect.minX + 2)
        let right = Double(rect.maxX - 2)
        let origin = Double(midX)
        let sampleStep = 3.0
        let sweepAt = CGFloat(sweepUs % Self.sweepPeriodUs) / CGFloat(Self.sweepPeriodUs)

        func drawString(alpha: CGFloat, lineWidth: CGFloat, scale: Double, phase: Double) {
            guard alpha > 0.004, right > left else { return }
            let path = CGMutablePath()
            let y0 = midY - (reduceMotion ? 0 : lift(x: left, left: left, right: right, origin: origin, scale: scale, phase: phase, maxSwing: maxSwing))
            path.move(to: CGPoint(x: left, y: Double(y0)))
            var x = left + sampleStep
            while x < right {
                let y = midY - (reduceMotion ? 0 : lift(x: x, left: left, right: right, origin: origin, scale: scale, phase: phase, maxSwing: maxSwing))
                path.addLine(to: CGPoint(x: x, y: Double(y)))
                x += sampleStep
            }
            let yEnd = midY - (reduceMotion ? 0 : lift(x: right, left: left, right: right, origin: origin, scale: scale, phase: phase, maxSwing: maxSwing))
            path.addLine(to: CGPoint(x: right, y: Double(yEnd)))

            let sweeping = stringSweep > 0.5
            let fade = CGFloat(abs(stringSweep * 2.0 - 1.0))
            let finalAlpha = alpha * (reduceMotion ? 1.0 : fade)
            guard finalAlpha > 0.004 else { return }

            let halfSpan = (sweeping && !reduceMotion) ? Self.sweepHalfWidth : CGFloat((right - left) * 0.5)
            let center: CGFloat = (sweeping && !reduceMotion)
                ? (rect.minX - halfSpan * 0.5) + (rect.width + halfSpan) * sweepAt
                : midX

            ctx.saveGState()
            ctx.setAlpha(min(1.0, finalAlpha))
            ctx.addPath(path)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: center - halfSpan, y: midY),
                end: CGPoint(x: center + halfSpan, y: midY),
                options: []
            )
            ctx.restoreGState()
        }

        let vis = CGFloat(stringVisible)
        let echo = CGFloat(stringEcho) * (1.0 - still * 0.80)
        let primaryAlpha = vis * (0.96 - still * (0.36 - 0.14 * breathe))
        let primaryWidth: CGFloat = 2.15 - still * 0.70

        drawString(alpha: vis * echo * 0.24, lineWidth: 1.15, scale: 0.52, phase: 2.05)
        drawString(alpha: vis * echo * 0.44, lineWidth: 1.45, scale: 0.76, phase: 1.0)
        drawString(alpha: primaryAlpha, lineWidth: primaryWidth, scale: 1.02, phase: 0.0)

        // 3. 静候态抽象图形：平伏弦中央的慢息月光珠 + 轻柔水平涟漪 + 两侧错相微星（无声相候）
        let waitVis = still * vis * (1.0 - CGFloat(stringSweep))
        if waitVis > 0.015 {
            // 3a. 极淡水平慢涟漪（随 4.2s 呼吸周期从中心缓缓漾开再隐去）
            if !reduceMotion {
                let ripplePhase = CGFloat((t / Self.breathePeriodSec).truncatingRemainder(dividingBy: 1.0))
                let rippleAlpha = waitVis * sin(ripplePhase * .pi) * (dark ? 0.24 : 0.17)
                if rippleAlpha > 0.004 {
                    let rx = 7.0 + ripplePhase * min(34.0, rect.width * 0.34)
                    let ry = 3.2 + ripplePhase * min(8.5, rect.height * 0.34)
                    ctx.saveGState()
                    ctx.setStrokeColor(accent.withAlphaComponent(rippleAlpha).cgColor)
                    ctx.setLineWidth(1.0)
                    ctx.strokeEllipse(in: CGRect(x: midX - rx, y: midY - ry, width: rx * 2, height: ry * 2))
                    ctx.restoreGState()
                }
            }

            // 3b. 中央柔月晕与呼吸光珠
            let haloR = 8.5 + 5.5 * breathe
            ctx.saveGState()
            ctx.setAlpha(waitVis * (dark ? 0.34 : 0.26) * (0.65 + 0.35 * breathe))
            ctx.translateBy(x: midX, y: midY)
            ctx.scaleBy(x: haloR * 1.45, y: haloR)
            ctx.drawRadialGradient(moonGlow, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
            ctx.restoreGState()

            let beadR: CGFloat = 2.3 + 0.85 * breathe
            ctx.saveGState()
            ctx.setFillColor(accent.withAlphaComponent(waitVis * (0.62 + 0.32 * breathe)).cgColor)
            ctx.fillEllipse(in: CGRect(x: midX - beadR, y: midY - beadR, width: beadR * 2, height: beadR * 2))
            ctx.restoreGState()

            // 3c. 弦上左右两对极轻错相呼吸微星（抽象「静静等你思考」意象，零文字）
            let maxOffset = rect.width * 0.38
            let starOffsets: [(dx: CGFloat, phaseShift: Double, radius: CGFloat)] = [
                (-min(15.0, maxOffset * 0.52), 0.7, 1.35),
                ( min(15.0, maxOffset * 0.52), 0.7, 1.35),
                (-min(27.0, maxOffset * 0.92), 1.45, 1.05),
                ( min(27.0, maxOffset * 0.92), 1.45, 1.05),
            ]
            for s in starOffsets {
                let p: CGFloat = reduceMotion
                    ? 0.45
                    : CGFloat(0.5 - 0.5 * cos((t - s.phaseShift) * (2.0 * Double.pi / Self.breathePeriodSec)))
                let a = waitVis * (0.14 + 0.42 * p)
                let r = s.radius * (0.85 + 0.25 * p)
                ctx.saveGState()
                ctx.setFillColor(accent.withAlphaComponent(a).cgColor)
                ctx.fillEllipse(in: CGRect(x: midX + s.dx - r, y: midY - r, width: r * 2, height: r * 2))
                ctx.restoreGState()
            }
        }
    }
}
