// 与 iOS 默认「光影琴谱」100% 同源的桌面端 120Hz 物理琴弦引擎：
// - 普通语音听写：日落暖金三弦丝绸琴谱；
// - AI 模式（双击长按 / 选区改写）：雪青色三弦丝绸琴谱，与移动端 AI 视觉语言统一；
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

    private var pastLevels = [Double](repeating: 0, count: slots)
    private var newestSlot: Int = 0
    private var totalUs: Int = 0
    private var restUs: Int = 0
    private var sweepUs: Int = 0

    private var stringLevel: Double = 0
    private var stringVisible: Double = 0
    private var stringEcho: Double = 0
    private var stringSweep: Double = 0
    private var crown: CGFloat = 0.16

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

    // AI 模式 · 雪青色琴谱
    private static let aiLightGradient    = makeLineGradient([0x9A8FE8, 0x6B5CE0, 0xABA1EE])
    private static let aiDarkGradient     = makeLineGradient([0xC5BDFF, 0x9C8EFF, 0xD8D0FF])
    private static let aiPadGlow          = makeRadialGlow(0x8A7CE8)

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
        crown = 0.16
    }

    mutating func tick(target: Float, dt rawDt: TimeInterval, listening: Bool, thinking: Bool, reduceMotion: Bool) {
        let dt = max(1.0 / 240.0, min(0.25, rawDt))
        let goalCrown: CGFloat = listening
            ? max(0.20, min(1.0, CGFloat(target) * 1.15))
            : (thinking ? 0.36 : 0.0)
        let tau: CGFloat = goalCrown > crown ? 0.05 : 0.16
        crown += (goalCrown - crown) * CGFloat(1 - exp(-dt / Double(tau)))

        if reduceMotion {
            stringVisible = (listening || thinking) ? 1.0 : 0.0
            stringEcho = listening ? 1.0 : 0.0
            stringSweep = thinking ? 1.0 : 0.0
            stringLevel = listening ? 0.35 : 0.0
            return
        }

        let dtUs = Int(dt * 1_000_000.0)
        totalUs += dtUs
        restUs += dtUs
        sweepUs = thinking ? (sweepUs + dtUs) : 0

        let heard = max(0.0, min(1.0, Double(target)))
        let goalLevel = listening
            ? (Self.stringMurmur + (1.0 - Self.stringMurmur) * pow(heard, 0.80))
            : 0.0

        func toward(_ from: Double, _ goal: Double, _ tau: Double) -> Double {
            from + (goal - from) * (1.0 - exp(-Self.stepSec / tau))
        }

        while restUs >= Self.stepUs {
            restUs -= Self.stepUs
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
        let swing = then * scale * min(1.0, stringVisible * 2.0) * envelope * wave
        return CGFloat(max(-1.0, min(1.0, swing))) * maxSwing
    }

    /// 在胶囊指定区域内绘制极轻垫光 + 三弦丝绸琴谱（收音振波 / 松手光斑扫过）。
    func draw(in ctx: CGContext, rect: CGRect, ai: Bool, dark: Bool, reduceMotion: Bool) {
        guard rect.width > 16, rect.height > 8 else { return }

        let midX = rect.midX
        let midY = rect.midY
        let maxSwing = min(13.0, rect.height * 0.42)
        let grad = ai
            ? (dark ? Self.aiDarkGradient : Self.aiLightGradient)
            : (dark ? Self.voiceDarkGradient : Self.voiceLightGradient)
        let padGlow = ai ? Self.aiPadGlow : Self.voicePadGlow

        // 1. 极轻同源柔垫光（贴在弦后，空气感托底、克制不抢戏）
        let padAlpha = (dark ? 0.14 : 0.075) * (0.55 + crown * 0.45) * CGFloat(stringVisible)
        if padAlpha > 0.004 {
            ctx.saveGState()
            ctx.setAlpha(min(1, padAlpha))
            ctx.translateBy(x: midX, y: midY)
            ctx.scaleBy(x: rect.width * 0.46, y: rect.height * 0.56)
            ctx.drawRadialGradient(padGlow, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
            ctx.restoreGState()
        }

        // 2. 三弦丝绸光琴（主弦饱满清晰 + 两道错相轻和声弦）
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
        let echo = CGFloat(stringEcho)
        drawString(alpha: vis * echo * 0.24, lineWidth: 1.15, scale: 0.52, phase: 2.05)
        drawString(alpha: vis * echo * 0.44, lineWidth: 1.45, scale: 0.76, phase: 1.0)
        drawString(alpha: vis * 0.96, lineWidth: 2.15, scale: 1.02, phase: 0.0)
    }
}
