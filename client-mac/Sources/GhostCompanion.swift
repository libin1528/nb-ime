// 常驻桌面小幽灵（Mochi）纯图形化矢量绘制与状态机：
// 彻底去掉笨重的长条语音气泡，所有常规状态都由小幽灵自身图形表达：
// - 待机：轻呼吸、自然眨眼、偶尔左瞄/右瞄/歪头/晃呆毛/小跳；22 秒无操作进入轻打盹；
// - 收音：呆毛信号球微亮、两侧轻盈声波弧 (( 👻 )) 随音量呼吸起伏、专注大眼；
// - 识别：三颗柔和星尘光点环绕公转、眼神随动思考；
// - 完成：清脆薄荷绿涟漪向外散开 + ^ ^ 笑眼点头 + 右上角极简绿色 ✓ 徽章；
// - 没听清：轻微摇头 + 旋涡眼 + ？；离线：琥珀边 + ！。

import Cocoa

struct GhostState {
    enum IdleAction: Equatable {
        case none
        case glance(CGFloat)     // -1 左瞄 / +1 右瞄
        case tilt(CGFloat)       // 轻轻歪头（弧度）
        case wiggle              // 呆毛轻晃
        case hop                 // 轻快小跳一下
    }

    var time: TimeInterval = 0
    var idleElapsed: TimeInterval = 0
    var blinkCountdown: TimeInterval = 2.6
    var blinkAmount: CGFloat = 0          // 0 睁眼 ~ 1 闭眼
    var pendingDoubleBlink = false
    var action = IdleAction.none
    var actionRemaining: TimeInterval = 0
    var nextActionIn: TimeInterval = 5.5
    var nod: CGFloat = 0                  // 1 → 0 开心点头
    var doneBurst: CGFloat = 1            // 0 → 1 完成涟漪扩散进度
    var missShake: CGFloat = 0            // 1 → 0 没听清轻摇头衰减
    var tilt: CGFloat = 0
    var earLift: CGFloat = 0.5
    var lookX: CGFloat = 0
    var lookY: CGFloat = 0
    var isOffline = false
    var isPaused = false
    var agentDue = false
    var isHovered = false
    var isDragging = false
    var isMenuOpen = false
    var isDashing = false                 // 从文字头冲刺到文字尾的写字动效中
    var isFlying = false                  // 追焦或返航飞行中
    var flightVelocityX: CGFloat = 0      // 归一化水平速度 -1...1，驱动前倾姿态、眼神朝向与拖尾
    var flightVelocityY: CGFloat = 0      // 归一化垂直速度 -1...1
    var opacity: CGFloat = 0.46           // 非活跃待机半透明，活跃/交互时平滑升至 1.0

    var isNapping: Bool { idleElapsed >= 22 && !isHovered && !isDragging && !isMenuOpen && !isFlying && !isOffline }

    func targetOpacity(for mode: Capsule.Mode) -> CGFloat {
        if mode != .idle || isHovered || isDragging || isMenuOpen || isDashing || nod > 0.05 {
            return 1.0
        }
        if isFlying { return 0.82 }
        if isPaused { return 0.32 }
        if isNapping { return 0.36 }
        if isOffline { return 0.62 }
        return 0.46
    }

    mutating func wake() {
        idleElapsed = 0
        if case .none = action {} else { action = .none; actionRemaining = 0 }
    }

    mutating func triggerNod() {
        wake()
        nod = 1.0
    }

    mutating func triggerDone() {
        wake()
        nod = 1.0
        doneBurst = 0.0
    }

    mutating func triggerMiss() {
        wake()
        missShake = 1.0
    }

    mutating func tick(dt: TimeInterval, mode: Capsule.Mode, quiet: Bool, ghostOnRight: Bool, reduceMotion: Bool) {
        let clampedDt = min(max(dt, 0.005), 0.1)
        time += clampedDt

        if mode == .idle {
            if !isHovered && !isDragging && !isMenuOpen && !isFlying {
                idleElapsed += clampedDt
            } else {
                idleElapsed = 0
            }
        } else {
            idleElapsed = 0
            action = .none
            actionRemaining = 0
        }

        // 自然眨眼（偶发可爱的双连眨）
        blinkCountdown -= clampedDt
        if blinkCountdown <= 0 {
            let phase = -blinkCountdown
            if phase < 0.06 {
                blinkAmount = CGFloat(phase / 0.06)
            } else if phase < 0.13 {
                blinkAmount = CGFloat(1 - (phase - 0.06) / 0.07)
            } else {
                blinkAmount = 0
                if pendingDoubleBlink {
                    pendingDoubleBlink = false
                    blinkCountdown = 0.14
                } else {
                    pendingDoubleBlink = Double.random(in: 0...1) < 0.18
                    blinkCountdown = Double.random(in: 2.8...5.6)
                }
            }
        } else {
            blinkAmount = 0
        }

        // 非活动状态下的随机克制小动作（醒着时每 5.5 ~ 10 秒触发一次）
        if mode == .idle && !isNapping && !isOffline && !isPaused && !reduceMotion {
            if actionRemaining > 0 {
                actionRemaining -= clampedDt
                if actionRemaining <= 0 {
                    action = .none
                    nextActionIn = Double.random(in: 5.5...10.0)
                }
            } else {
                nextActionIn -= clampedDt
                if nextActionIn <= 0 {
                    let pick = Int.random(in: 0..<4)
                    switch pick {
                    case 0:
                        action = .glance(Bool.random() ? -1 : 1)
                        actionRemaining = 1.6
                    case 1:
                        action = .tilt(Bool.random() ? 0.10 : -0.10)
                        actionRemaining = 2.0
                    case 2:
                        action = .wiggle
                        actionRemaining = 1.2
                    default:
                        action = .hop
                        actionRemaining = 0.65
                    }
                }
            }
        }

        // 决定目标姿态
        var targetTilt: CGFloat = 0
        var targetEar: CGFloat = 0.52
        var targetLookX: CGFloat = 0
        var targetLookY: CGFloat = 0

        switch mode {
        case .idle:
            if isOffline {
                targetTilt = -0.12; targetEar = 0.15
            } else if isNapping {
                targetTilt = 0.12; targetEar = 0.12
            } else if isHovered {
                targetEar = 0.92; targetLookY = -0.5
            } else {
                switch action {
                case .none: break
                case .glance(let dir): targetLookX = dir * 1.9
                case .tilt(let ang): targetTilt = ang; targetEar = 0.72
                case .wiggle: targetEar = 0.95
                case .hop: targetEar = 1.0
                }
            }
        case .listening:
            if quiet {
                targetTilt = 0.17; targetEar = 0.55
            } else {
                targetTilt = 0
                targetEar = 1.1
                targetLookY = -0.35
            }
        case .thinking:
            targetTilt = 0.05
            targetEar = 0.88
        case .done:
            targetTilt = 0; targetEar = 1.15
        case .miss:
            targetTilt = -0.10; targetEar = 0.25
        case .offline:
            targetTilt = -0.12; targetEar = 0.15
        case .note:
            targetTilt = 0; targetEar = 0.85
            targetLookX = ghostOnRight ? -1.4 : 1.4
        }

        if isFlying || isDashing {
            let speed = hypot(flightVelocityX, flightVelocityY)
            targetTilt += max(-0.26, min(0.26, flightVelocityX * (isDashing ? 0.26 : 0.20)))
            targetLookX = max(-2.2, min(2.2, flightVelocityX * 2.2))
            targetLookY = max(-1.2, min(1.2, -flightVelocityY * 1.0))
            targetEar = max(targetEar, 0.85 + min(0.35, speed * 0.35))
        }

        let smooth = CGFloat(1 - exp(-clampedDt * 12))
        tilt += (targetTilt - tilt) * smooth
        earLift += (targetEar - earLift) * smooth
        lookX += (targetLookX - lookX) * smooth
        lookY += (targetLookY - lookY) * smooth
        if nod > 0 { nod = max(0, nod - CGFloat(clampedDt * 2.5)) }
        if doneBurst < 1 { doneBurst = min(1, doneBurst + CGFloat(clampedDt * 1.75)) }
        if missShake > 0 { missShake = max(0, missShake - CGFloat(clampedDt * 1.8)) }

        let desiredOpacity = targetOpacity(for: mode)
        if reduceMotion {
            opacity = desiredOpacity
        } else {
            let rate: Double = desiredOpacity > opacity ? 18.0 : 4.5
            let alphaSmooth = CGFloat(1 - exp(-clampedDt * rate))
            opacity += (desiredOpacity - opacity) * alphaSmooth
            if abs(desiredOpacity - opacity) < 0.004 { opacity = desiredOpacity }
        }
    }
}

enum GhostCompanion {
    static let slotSize: CGFloat = 76
    static let bubbleGap: CGFloat = 6

    /// 极简轻气泡：仅用于「开启实时预览文字」或「带按钮的系统提醒」两种确需文字的场景。
    static func drawBubble(_ ctx: CGContext, rect: NSRect, ghostOnRight: Bool, pointerY: CGFloat,
                           dark: Bool, reduceTransparency: Bool) {
        let p = CapsuleSkin.googlePalette(dark: dark)
        let r: CGFloat = 14
        let bg = CapsuleSkin.ghost.background(dark: dark, reduceTransparency: reduceTransparency)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2.5), blur: 10,
                      color: NSColor(white: 0, alpha: dark ? 0.42 : 0.12).cgColor)
        let body = NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        bg.setFill()
        body.fill()
        ctx.restoreGState()

        let rim = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: r - 0.5, yRadius: r - 0.5)
        p.border.setStroke()
        rim.lineWidth = 1
        rim.stroke()

        let clampedY = min(max(pointerY, rect.minY + r + 3), rect.maxY - r - 3)
        let tri = NSBezierPath()
        if ghostOnRight {
            tri.move(to: NSPoint(x: rect.maxX - 1.5, y: clampedY - 5))
            tri.line(to: NSPoint(x: rect.maxX + 5.5, y: clampedY))
            tri.line(to: NSPoint(x: rect.maxX - 1.5, y: clampedY + 5))
        } else {
            tri.move(to: NSPoint(x: rect.minX + 1.5, y: clampedY - 5))
            tri.line(to: NSPoint(x: rect.minX - 5.5, y: clampedY))
            tri.line(to: NSPoint(x: rect.minX + 1.5, y: clampedY + 5))
        }
        tri.close()
        bg.setFill()
        tri.fill()

        let edge = NSBezierPath()
        if ghostOnRight {
            edge.move(to: NSPoint(x: rect.maxX - 0.5, y: clampedY - 5))
            edge.line(to: NSPoint(x: rect.maxX + 5.5, y: clampedY))
            edge.line(to: NSPoint(x: rect.maxX - 0.5, y: clampedY + 5))
        } else {
            edge.move(to: NSPoint(x: rect.minX + 0.5, y: clampedY - 5))
            edge.line(to: NSPoint(x: rect.minX - 5.5, y: clampedY))
            edge.line(to: NSPoint(x: rect.minX + 0.5, y: clampedY + 5))
        }
        p.border.setStroke()
        edge.lineWidth = 1
        edge.stroke()
    }

    static func draw(_ ctx: CGContext, center: CGPoint, mode: Capsule.Mode, quiet: Bool,
                     level: Float, state: GhostState, dark: Bool, reduceMotion: Bool) {
        let t = state.time
        let p = CapsuleSkin.googlePalette(dark: dark)
        let bodyFill = dark ? NSColor(hex: 0x242A3A) : NSColor(hex: 0xF6F9FF)
        let strokeBase = dark ? NSColor(hex: 0x7AA7FF) : NSColor(hex: 0x4285F4)
        let blushColor = NSColor(hex: 0xF472B6, alpha: dark ? 0.36 : 0.32)

        let isDone: Bool = { if case .done = mode { return true }; return false }()
        let isOfflineMode: Bool = { if case .offline = mode { return true }; return state.isOffline && mode == .idle }()
        let isMiss: Bool = { if case .miss = mode { return true }; return false }()
        let isListening = mode == .listening
        let isThinking = mode == .thinking
        let isNap = mode == .idle && state.isNapping

        let outlineColor: NSColor = isDone ? p.green
            : isOfflineMode ? p.yellow
            : state.isPaused && mode == .idle ? p.secondaryInk
            : strokeBase

        let breatheSpeed: Double = isNap ? 1.5 : 2.5
        let breathe: CGFloat = reduceMotion ? 0 : CGFloat(sin(t * breatheSpeed)) * (isNap ? 1.1 : 1.7)
        let voiceBounce: CGFloat = (!reduceMotion && isListening && !quiet) ? -CGFloat(level) * 3.0 : 0
        let hopY: CGFloat = {
            guard !reduceMotion, case .hop = state.action else { return 0 }
            let prog = max(0, min(1, 1 - state.actionRemaining / 0.65))
            return -CGFloat(sin(prog * .pi)) * 4.2
        }()
        let nodY: CGFloat = reduceMotion ? 0 : CGFloat(sin(Double(state.nod) * .pi)) * 3.0
        let shakeX: CGFloat = (!reduceMotion && state.missShake > 0.01)
            ? CGFloat(sin(Double(1 - state.missShake) * 22)) * state.missShake * 3.2
            : 0
        let totalY = breathe + voiceBounce + hopY + nodY

        ctx.saveGState()
        let useTransparencyLayer = state.opacity < 0.995
        if useTransparencyLayer {
            ctx.setAlpha(max(0.05, min(1, state.opacity)))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }

        // 1. 底部柔和悬浮投影（飞行中投影稍微变淡变轻）
        let shadowScale = max(0.75, 1.0 - (-totalY) * 0.03) * (state.isFlying || state.isDashing ? 0.85 : 1.0)
        let shadowAlpha: CGFloat = (dark ? 0.36 : 0.12) * (state.isFlying || state.isDashing ? 0.55 : 1.0)
        let shadowRect = CGRect(x: center.x + shakeX - 12.5 * shadowScale, y: center.y + 20.5,
                                width: 25 * shadowScale, height: 5.2)
        ctx.setFillColor(NSColor(white: 0, alpha: shadowAlpha).cgColor)
        ctx.fillEllipse(in: shadowRect)

        // 2. 纯图形态外环效果与飞行星尘拖尾（不跟随歪头，保持优雅居中）
        let ringCenter = CGPoint(x: center.x + shakeX, y: center.y + totalY + 1)

        if !reduceMotion && (state.isDashing || state.isFlying) {
            drawFlightTrail(ctx, center: ringCenter, vx: state.flightVelocityX, vy: state.flightVelocityY,
                            dashing: state.isDashing, time: t, palette: p)
        }

        if isListening && !quiet {
            drawListeningRipples(ctx, center: ringCenter, level: level, time: t, palette: p, dark: dark, reduceMotion: reduceMotion)
        } else if isThinking {
            drawThinkingOrbit(ctx, center: ringCenter, time: t, palette: p, reduceMotion: reduceMotion)
        } else if isDone && !state.isDashing {
            drawDoneRipple(ctx, center: ringCenter, progress: state.doneBurst, color: p.green, reduceMotion: reduceMotion)
        }

        // 3. 进入小幽灵本地坐标系
        let voiceTilt: CGFloat = (!reduceMotion && isListening && !quiet) ? CGFloat(sin(t * 5.0)) * CGFloat(level) * 0.05 : 0
        ctx.translateBy(x: center.x + shakeX, y: center.y + totalY)
        ctx.rotate(by: state.tilt + voiceTilt)

        // 4. 头顶呆毛 + 信号光球（收音时像一颗微型呼吸指示灯微微发亮）
        ctx.saveGState()
        let antennaSway: CGFloat = {
            if reduceMotion { return 0 }
            if isListening && !quiet { return CGFloat(sin(t * 13)) * (0.12 + CGFloat(level) * 0.30) }
            if case .wiggle = state.action { return CGFloat(sin(t * 20)) * 0.34 }
            return CGFloat(sin(t * 2.4)) * 0.07
        }()
        ctx.translateBy(x: 0, y: -13.5)
        ctx.rotate(by: antennaSway)
        let stemH = 5.5 + state.earLift * 4.0
        ctx.setStrokeColor(outlineColor.cgColor)
        ctx.setLineWidth(2.0)
        ctx.setLineCap(.round)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 0, y: 1))
        ctx.addQuadCurve(to: CGPoint(x: 0, y: -stemH), control: CGPoint(x: 2.8, y: -stemH * 0.55))
        ctx.strokePath()

        let orbCenter = CGPoint(x: 0, y: -stemH - 0.1)
        if isListening && !quiet {
            let glowR = 5.5 + CGFloat(level) * 4.5
            let glowColors = [outlineColor.withAlphaComponent(CGFloat(0.42 + level * 0.35)).cgColor,
                              outlineColor.withAlphaComponent(0).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0, 1]) {
                ctx.drawRadialGradient(g, startCenter: orbCenter, startRadius: 1, endCenter: orbCenter, endRadius: glowR, options: [])
            }
        }
        let orbR: CGFloat = (isListening && !quiet) ? (2.6 + CGFloat(level) * 0.7) : 2.5
        ctx.setFillColor(outlineColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: orbCenter.x - orbR, y: orbCenter.y - orbR, width: orbR * 2, height: orbR * 2))
        ctx.restoreGState()

        // 5. 圆润波浪裙摆小幽灵本体
        let r: CGFloat = 15.0
        let body = CGMutablePath()
        body.addArc(center: CGPoint(x: 0, y: 0.5), radius: r, startAngle: .pi, endAngle: 0, clockwise: false)
        body.addQuadCurve(to: CGPoint(x: 9.5, y: 15.8), control: CGPoint(x: r, y: 15.8))
        body.addQuadCurve(to: CGPoint(x: 0, y: 15.8), control: CGPoint(x: 4.8, y: 13.4))
        body.addQuadCurve(to: CGPoint(x: -9.5, y: 15.8), control: CGPoint(x: -4.8, y: 13.4))
        body.addQuadCurve(to: CGPoint(x: -r, y: 0.5), control: CGPoint(x: -r, y: 15.8))
        body.closeSubpath()

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 6,
                      color: NSColor(white: 0, alpha: dark ? 0.36 : 0.10).cgColor)
        ctx.setFillColor(bodyFill.cgColor)
        ctx.addPath(body)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.setStrokeColor(outlineColor.cgColor)
        ctx.setLineWidth(1.65)
        ctx.addPath(body)
        ctx.strokePath()

        // 6. 腮红
        ctx.setFillColor(blushColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: -11.0, y: 2.5, width: 5.2, height: 3.0))
        ctx.fillEllipse(in: CGRect(x: 5.8, y: 2.5, width: 5.2, height: 3.0))

        // 7. 表情眼睛 + 收音时轻柔的小嘴微动
        drawEyes(ctx, ink: p.ink, isDone: isDone && !state.isDashing, isNap: isNap, isThinking: isThinking,
                 isMiss: isMiss, isListening: isListening && !quiet, level: level, state: state, reduceMotion: reduceMotion)

        if isListening && !quiet && level > 0.14 {
            let mouthR = min(2.3, 0.9 + CGFloat(level) * 1.8)
            ctx.setFillColor(p.ink.withAlphaComponent(0.75).cgColor)
            ctx.fillEllipse(in: CGRect(x: -mouthR, y: 4.8 - mouthR * 0.7, width: mouthR * 2, height: mouthR * 1.6))
        }

        // 8. 极简右上角图形徽章（不弹文字框，纯图形一眼辨识）
        ctx.rotate(by: -(state.tilt + voiceTilt))
        if isDone && !state.isDashing {
            drawCheckBadge(ctx, center: CGPoint(x: 16, y: -15), color: p.green, pop: state.doneBurst)
        } else if isNap && !reduceMotion {
            let zp = (t * 0.45).truncatingRemainder(dividingBy: 1)
            let alpha = CGFloat(sin(zp * .pi)) * 0.72
            let attr: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: p.secondaryInk.withAlphaComponent(alpha),
            ]
            ("z" as NSString).draw(at: NSPoint(x: 12 + CGFloat(zp) * 5, y: -23 - CGFloat(zp) * 7), withAttributes: attr)
        } else if (isListening && quiet) || isMiss {
            let qBob: CGFloat = reduceMotion ? 0 : CGFloat(sin(t * 4.2)) * 1.5
            let attr: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .bold),
                .foregroundColor: isMiss ? p.secondaryInk : p.yellow,
            ]
            ("?" as NSString).draw(at: NSPoint(x: 14, y: -24 + qBob), withAttributes: attr)
        } else if isOfflineMode {
            drawExclamationBadge(ctx, center: CGPoint(x: 16, y: -15), color: p.yellow)
        } else if mode == .idle && state.agentDue {
            let pulse: CGFloat = reduceMotion ? 1.0 : CGFloat(0.76 + 0.24 * sin(t * 3.0))
            drawSparkStar(ctx, center: CGPoint(x: 16, y: -15), radius: 5.4 * pulse, color: p.blue)
        }

        if useTransparencyLayer {
            ctx.endTransparencyLayer()
        }
        ctx.restoreGState()
    }

    // MARK: - 纯图形状态外环

    /// 飞行与写字冲刺星尘拖尾：vx/vy 为屏幕坐标方向（+Y 向上），在翻转视图中反方向撒出轻盈微粒。
    private static func drawFlightTrail(_ ctx: CGContext, center: CGPoint, vx: CGFloat, vy: CGFloat,
                                        dashing: Bool, time: TimeInterval, palette p: CapsuleSkin.GooglePalette) {
        let speed = hypot(vx, vy)
        guard speed > 0.12 else { return }
        let dirX = -vx / speed
        let dirY = vy / speed   // 翻转视图 Y 轴向下，屏幕 +Y 对应视图 -Y，故尾部方向为 +vy
        let perpX = -dirY
        let perpY = dirX

        ctx.saveGState()
        let count = dashing ? 4 : 3
        let colors = dashing ? [p.green, p.blue, p.green, p.blue] : [p.blue, p.blue, p.blue]
        for i in 0..<count {
            let dist = 19.0 + CGFloat(i) * (dashing ? 4.4 : 4.0)
            let wave = CGFloat(sin(time * 18.0 + Double(i) * 1.7)) * (dashing ? 3.2 : 2.0)
            let px = center.x + dirX * dist + perpX * wave
            let py = center.y + dirY * dist + perpY * wave
            let r = (dashing ? 2.5 : 1.9) - CGFloat(i) * 0.42
            let alpha = min(1, speed) * (dashing ? 0.78 : 0.42) * (1 - CGFloat(i) * 0.20)
            ctx.setFillColor(colors[i].withAlphaComponent(alpha).cgColor)
            ctx.fillEllipse(in: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2))
        }
        ctx.restoreGState()
    }

    /// 收音态：左右对称轻盈声波弧 (( 👻 ))，弧度半径与亮度随音量实时呼吸
    private static func drawListeningRipples(_ ctx: CGContext, center: CGPoint, level: Float,
                                             time: TimeInterval, palette p: CapsuleSkin.GooglePalette,
                                             dark: Bool, reduceMotion: Bool) {
        let v = CGFloat(level)
        let pulse: CGFloat = reduceMotion ? 0 : CGFloat(sin(time * 5.0)) * 0.6
        ctx.saveGState()
        ctx.setLineCap(.round)

        // 内层柔和呼吸光晕
        let haloR = 17.5 + v * 5.0
        let haloColors = [p.blue.withAlphaComponent((dark ? 0.24 : 0.16) * (0.45 + v * 0.55)).cgColor,
                          p.blue.withAlphaComponent(0).cgColor] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: haloColors, locations: [0, 1]) {
            ctx.drawRadialGradient(g, startCenter: center, startRadius: 12, endCenter: center, endRadius: haloR, options: [])
        }

        // 左右两层对称声波括号弧
        let layers: [(radius: CGFloat, span: CGFloat, width: CGFloat, alpha: CGFloat)] = [
            (21.5 + v * 3.0 + pulse * 0.4, 0.58, 1.8, 0.42 + v * 0.52),
            (27.0 + v * 5.8 + pulse * 0.7, 0.46, 1.45, 0.12 + v * 0.50),
        ]
        for layer in layers {
            ctx.setStrokeColor(p.blue.withAlphaComponent(layer.alpha).cgColor)
            ctx.setLineWidth(layer.width)
            // 右侧弧
            ctx.beginPath()
            ctx.addArc(center: center, radius: layer.radius, startAngle: -layer.span, endAngle: layer.span, clockwise: false)
            ctx.strokePath()
            // 左侧弧
            ctx.beginPath()
            ctx.addArc(center: center, radius: layer.radius, startAngle: .pi - layer.span, endAngle: .pi + layer.span, clockwise: false)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// 识别整理态：三颗柔和彩色光点绕小幽灵优雅公转
    private static func drawThinkingOrbit(_ ctx: CGContext, center: CGPoint, time: TimeInterval,
                                          palette p: CapsuleSkin.GooglePalette, reduceMotion: Bool) {
        let base = reduceMotion ? 0.3 : CGFloat(time * 2.6)
        let orbitR: CGFloat = 24.5
        let colors = [p.blue, p.red, p.green]
        ctx.saveGState()
        // 极淡的轨道参考细环
        ctx.setStrokeColor(p.blue.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokeEllipse(in: CGRect(x: center.x - orbitR, y: center.y - orbitR, width: orbitR * 2, height: orbitR * 2))

        for (i, color) in colors.enumerated() {
            let theta = base + CGFloat(i) * (.pi * 2 / 3)
            // 短拖尾弧
            ctx.setStrokeColor(color.withAlphaComponent(0.35).cgColor)
            ctx.setLineWidth(1.8)
            ctx.setLineCap(.round)
            ctx.beginPath()
            ctx.addArc(center: center, radius: orbitR, startAngle: theta - 0.36, endAngle: theta, clockwise: false)
            ctx.strokePath()
            // 发光星点
            let px = center.x + cos(theta) * orbitR
            let py = center.y + sin(theta) * orbitR
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: px - 2.3, y: py - 2.3, width: 4.6, height: 4.6))
        }
        ctx.restoreGState()
    }

    /// 输入完成态：一圈清脆的薄荷绿涟漪向外扩散消散
    private static func drawDoneRipple(_ ctx: CGContext, center: CGPoint, progress: CGFloat,
                                       color: NSColor, reduceMotion: Bool) {
        guard !reduceMotion, progress < 1 else { return }
        let eased = 1 - pow(1 - progress, 3)
        let r = 17 + eased * 18
        let alpha = (1 - eased) * 0.65
        ctx.saveGState()
        ctx.setStrokeColor(color.withAlphaComponent(alpha).cgColor)
        ctx.setLineWidth(2.0 * (1 - eased * 0.5))
        ctx.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        ctx.restoreGState()
    }

    /// 右上角极简绿色 ✓ 徽章
    private static func drawCheckBadge(_ ctx: CGContext, center: CGPoint, color: NSColor, pop: CGFloat) {
        let scale = min(1, 0.55 + pop * 1.4)
        let r: CGFloat = 7.2 * scale
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.8 * scale)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: -3.1 * scale, y: 0.2 * scale))
        ctx.addLine(to: CGPoint(x: -0.8 * scale, y: 2.6 * scale))
        ctx.addLine(to: CGPoint(x: 3.4 * scale, y: -2.2 * scale))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawExclamationBadge(_ ctx: CGContext, center: CGPoint, color: NSColor) {
        let badge = CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12)
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: badge)
        let attr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let sz = ("!" as NSString).size(withAttributes: attr)
        ("!" as NSString).draw(at: NSPoint(x: badge.midX - sz.width / 2, y: badge.midY - sz.height / 2), withAttributes: attr)
    }

    private static func drawEyes(_ ctx: CGContext, ink: NSColor, isDone: Bool, isNap: Bool,
                                 isThinking: Bool, isMiss: Bool, isListening: Bool,
                                 level: Float, state: GhostState, reduceMotion: Bool) {
        ctx.saveGState()
        ctx.setStrokeColor(ink.cgColor)
        ctx.setFillColor(ink.cgColor)
        ctx.setLineCap(.round)

        if isDone {
            ctx.setLineWidth(1.9)
            for dx in [CGFloat(-5.2), CGFloat(5.2)] {
                ctx.beginPath()
                ctx.addArc(center: CGPoint(x: dx, y: 2.2), radius: 2.9, startAngle: .pi * 1.15, endAngle: .pi * 1.85, clockwise: false)
                ctx.strokePath()
            }
        } else if isNap {
            ctx.setLineWidth(1.65)
            for dx in [CGFloat(-5.2), CGFloat(5.2)] {
                ctx.beginPath()
                ctx.addArc(center: CGPoint(x: dx, y: 0.2), radius: 2.7, startAngle: .pi * 0.15, endAngle: .pi * 0.85, clockwise: false)
                ctx.strokePath()
            }
        } else if isMiss {
            ctx.setLineWidth(1.55)
            for dx in [CGFloat(-5.2), CGFloat(5.2)] {
                ctx.beginPath()
                ctx.addArc(center: CGPoint(x: dx, y: 0.6), radius: 2.5, startAngle: 0, endAngle: .pi * 1.65, clockwise: false)
                ctx.strokePath()
            }
        } else if isThinking {
            let ox: CGFloat = reduceMotion ? 0 : CGFloat(cos(state.time * 2.6)) * 1.8
            let oy: CGFloat = reduceMotion ? 0 : CGFloat(sin(state.time * 2.6)) * 1.3
            for dx in [CGFloat(-5.2), CGFloat(5.2)] {
                ctx.fillEllipse(in: CGRect(x: dx + ox - 2.1, y: oy - 2.1, width: 4.2, height: 4.2))
            }
        } else {
            let baseH: CGFloat = 2.4 + (isListening ? CGFloat(level) * 0.7 : 0)
            let eyeH = max(0.55, baseH * (1 - state.blinkAmount * 0.82))
            for dx in [CGFloat(-5.2), CGFloat(5.2)] {
                let ex = dx + state.lookX
                let ey = 0.2 + state.lookY
                ctx.fillEllipse(in: CGRect(x: ex - 2.1, y: ey - eyeH, width: 4.2, height: eyeH * 2))
                if state.blinkAmount < 0.45 {
                    ctx.setFillColor(NSColor.white.cgColor)
                    ctx.fillEllipse(in: CGRect(x: ex + 0.1, y: ey - 1.5, width: 1.4, height: 1.4))
                    ctx.setFillColor(ink.cgColor)
                }
            }
        }
        ctx.restoreGState()
    }

    private static func drawSparkStar(_ ctx: CGContext, center: CGPoint, radius: CGFloat, color: NSColor) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.setFillColor(color.cgColor)
        ctx.beginPath()
        let inner = radius * 0.32
        for i in 0..<8 {
            let a = CGFloat(i) * (.pi / 4)
            let r = (i % 2 == 0) ? radius : inner
            let pt = CGPoint(x: cos(a) * r, y: sin(a) * r)
            if i == 0 { ctx.move(to: pt) } else { ctx.addLine(to: pt) }
        }
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }
}
