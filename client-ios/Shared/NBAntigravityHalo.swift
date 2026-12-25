import UIKit

/// 像素级移植自桌面端 AntigravityHalo.swift，并扩展支持移动端「拇指触点坐标耦合」：
/// - 默认在画布底中轻呼吸；
/// - 手指按在画布任意位置时，五色光学能量场以拇指为中心聚拢，随人声 crown → shoulders → wings 依次向外涟漪扩散；
/// - 手指滑动时，光晕像流体一样带阻尼跟随拇指；松手后柔缓回归中心进入整理呼吸态。
struct NBAntigravityHalo {
    private(set) var crown: CGFloat = 0.20
    private(set) var shoulders: CGFloat = 0.20
    private(set) var wings: CGFloat = 0.20
    private(set) var press: CGFloat = 0.0
    private(set) var focus: CGPoint = CGPoint(x: 0.5, y: 0.72)

    private var elapsed: TimeInterval = 0
    static let defaultFocus = CGPoint(x: 0.5, y: 0.72)
    static let resting = NBAntigravityHalo(crown: 0.44, shoulders: 0.44, wings: 0.44, press: 0.35, focus: defaultFocus)
    static let idle = NBAntigravityHalo(crown: 0.14, shoulders: 0.14, wings: 0.14, press: 0.0, focus: defaultFocus)

    mutating func idleBreathe(dt: TimeInterval, reduceMotion: Bool) {
        if reduceMotion {
            self = .idle
            return
        }
        elapsed += dt
        let goal = Self.idle.crown + 0.05 * sin(elapsed * 1.35)
        let blend = CGFloat(1 - exp(-dt / 0.24))
        crown += (goal - crown) * blend
        shoulders += (goal - shoulders) * blend
        wings += (goal - wings) * blend
        press += (0 - press) * CGFloat(1 - exp(-dt / 0.18))
        let fBlend = CGFloat(1 - exp(-dt / 0.22))
        focus.x += (Self.defaultFocus.x - focus.x) * fBlend
        focus.y += (Self.defaultFocus.y - focus.y) * fBlend
    }

    mutating func settle(dt: TimeInterval, reduceMotion: Bool) {
        if reduceMotion {
            self = .resting
            return
        }
        elapsed += dt
        let goal = Self.resting.crown + 0.11 * sin(elapsed * .pi * 1.5)
        let blend = CGFloat(1 - exp(-dt / 0.16))
        crown += (goal - crown) * blend
        shoulders += (goal - shoulders) * blend
        wings += (goal - wings) * blend
        press += (0.45 - press) * CGFloat(1 - exp(-dt / 0.20))
        let fBlend = CGFloat(1 - exp(-dt / 0.22))
        focus.x += (0.5 - focus.x) * fBlend
        focus.y += (0.58 - focus.y) * fBlend
    }

    mutating func snapFocus(to point: CGPoint) {
        focus = CGPoint(
            x: min(0.95, max(0.05, point.x)),
            y: min(0.92, max(0.10, point.y))
        )
    }

    mutating func tick(target: Float, touchFocus: CGPoint, dt: TimeInterval) {
        let volume = CGFloat(min(1, max(0.24, target)))
        func follow(_ value: CGFloat, _ goal: CGFloat, _ seconds: Double) -> CGFloat {
            value + (goal - value) * CGFloat(1 - exp(-dt / seconds))
        }
        wings = follow(wings, shoulders, 0.07)
        shoulders = follow(shoulders, crown, 0.055)
        crown = follow(crown, volume, volume > crown ? 0.05 : 0.18)
        press = follow(press, 1.0, 0.055)
        focus.x = follow(focus.x, min(0.95, max(0.05, touchFocus.x)), 0.045)
        focus.y = follow(focus.y, min(0.92, max(0.10, touchFocus.y)), 0.045)
    }

    private static func glow(_ hex: UInt32) -> CGGradient {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        let color = UIColor(red: r, green: g, blue: b, alpha: 1)
        let stops = [CGFloat(1), 0.62, 0.15, 0.0].map { color.withAlphaComponent($0).cgColor }
        return CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: stops as CFArray,
            locations: [0, 0.36, 0.74, 1]
        )!
    }

    private static let blue = glow(0x4391FF)
    private static let cyan = glow(0x3CC2F6)
    private static let green = glow(0x3ACA7A)
    private static let yellow = glow(0xFFCE2A)
    private static let coral = glow(0xFF573B)
    private static let violet = glow(0x9E7BFF)
    private static let indigo = glow(0x6366F1)
    private static let magenta = glow(0xC084FC)
    // 绒云粉龙 · 梦境专属奶霜粉彩光谱（Jellycat 玫瑰龙 / 晴空龙灵感）
    private static let roseMilk = glow(0xFF9EC4)
    private static let peachFluff = glow(0xFFC8B4)
    private static let lilacCloud = glow(0xD8B4FE)
    private static let babySky = glow(0x93E1FF)
    private static let roseGoldDust = glow(0xF7C6B8)

    // 光影琴谱 4 套同源配色光晕缓存（避免每帧重复分配 CGGradient）
    private static let paletteGlows: [NBVoicePalette: [CGGradient]] = {
        var map: [NBVoicePalette: [CGGradient]] = [:]
        for pal in NBVoicePalette.allCases {
            map[pal] = pal.haloHexes.map { glow($0) }
        }
        return map
    }()

    private static func uiColor(_ hex: UInt32, alpha: CGFloat) -> UIColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        return UIColor(red: r, green: g, blue: b, alpha: alpha)
    }

    func draw(_ ctx: CGContext, in rect: CGRect, dark: Bool, cancelling: Bool, editing: Bool, skin: NBKeyboardSkin, defaultStyle: NBDefaultSkinStyle = .default, reduceMotion: Bool) {
        let peak = min(1, crown * 1.22)
        let span = reduceMotion ? 0.62 : shoulders
        let rise = reduceMotion ? 0.65 : peak
        let edge = reduceMotion ? 0.62 : wings
        let gain: CGFloat = (dark ? 0.82 : 0.90) * (0.38 + 0.62 * press)

        let cx = rect.minX + focus.x * rect.width
        let cy = rect.minY + focus.y * rect.height

        func light(_ gradient: CGGradient, _ dx: CGFloat, _ dy: CGFloat,
                   _ rx: CGFloat, _ ry: CGFloat, _ opacity: CGFloat) {
            ctx.saveGState()
            ctx.translateBy(x: cx + dx * rect.width, y: cy + dy * rect.height)
            ctx.scaleBy(x: rx * rect.width, y: ry * rect.height)
            ctx.setAlpha(min(1, gain * opacity))
            ctx.drawRadialGradient(
                gradient,
                startCenter: .zero, startRadius: 0,
                endCenter: .zero, endRadius: 1,
                options: []
            )
            ctx.restoreGState()
        }

        if cancelling {
            light(Self.coral, 0, 0, 0.36, 0.58, 0.58)
            return
        }

        if skin == .jellyDragon {
            let lift = -0.16 * rise
            if editing {
                // 粉龙星绒改稿：梦幻薰衣草云 + 玫瑰奶霜粉 + 晴空微光
                for side: CGFloat in [-1, 1] {
                    light(Self.lilacCloud, side * (0.14 + 0.16 * edge), 0.05, 0.38 + 0.14 * edge, 0.72 + 0.16 * edge, 0.14 + 0.60 * wings)
                }
                light(Self.roseMilk, -0.04, lift * 0.85, 0.26 + 0.12 * peak, 0.54 + 0.16 * peak, 0.16 + 0.72 * peak)
                light(Self.babySky, 0.06, lift * 0.75, 0.18 + 0.10 * span, 0.42 + 0.12 * span, 0.10 + 0.48 * shoulders)
            } else {
                // 粉龙绒云呼气：蓬松奶霜玫瑰粉 + 蜜桃绒暖 + 淡紫梦云 + 玫瑰金核心
                for side: CGFloat in [-1, 1] {
                    light(Self.roseMilk, side * (0.15 + 0.18 * edge), 0.06, 0.42 + 0.16 * edge, 0.76 + 0.18 * edge, 0.16 + 0.64 * wings)
                    light(Self.lilacCloud, side * (0.08 + 0.12 * span), -0.02, 0.28 + 0.12 * span, 0.56 + 0.14 * span, 0.12 + 0.48 * shoulders)
                }
                light(Self.peachFluff, -0.05, lift * 0.85, 0.22 + 0.12 * peak, 0.48 + 0.14 * peak, 0.14 + 0.68 * peak)
                light(Self.roseGoldDust, 0.05, lift * 0.90, 0.18 + 0.10 * span, 0.42 + 0.12 * span, 0.12 + 0.62 * peak)
                light(Self.babySky, 0.0, 0.05, 0.24 + 0.10 * press, 0.46 + 0.12 * press, 0.08 + 0.32 * press)
            }
            return
        }

        if editing {
            // 改稿专属星云紫蓝光晕：与普通听写七彩光晕形成一眼可辨的语义区分
            let lift = -0.18 * rise
            for side: CGFloat in [-1, 1] {
                light(Self.indigo, side * (0.12 + 0.16 * edge), 0.04, 0.36 + 0.14 * edge, 0.70 + 0.16 * edge, 0.10 + 0.58 * wings)
                light(Self.cyan, side * (0.06 + 0.10 * span), -0.04, 0.24 + 0.10 * span, 0.50 + 0.14 * span, 0.06 + 0.38 * shoulders)
            }
            light(Self.violet, -0.03, lift * 0.85, 0.24 + 0.12 * peak, 0.52 + 0.16 * peak, 0.12 + 0.74 * peak)
            light(Self.magenta, 0.05, lift * 0.95, 0.20 + 0.12 * span, 0.46 + 0.14 * span, 0.10 + 0.64 * shoulders)
            return
        }

        // 默认「光影琴谱」皮肤：光晕与声音彻底解耦，只克制地表达「已按住」
        if defaultStyle.haloStyle == .none {
            return
        }

        let pressVisible = max(0, min(1, press))
        guard pressVisible > 0.015 else { return }

        let strength = defaultStyle.haloStrength.factor
        let calmGain = strength * pressVisible * (dark ? 0.96 : 0.92)
        let breathe: CGFloat = reduceMotion ? 1.0 : (1.0 + 0.045 * CGFloat(sin(elapsed * 2.1)))
        let glows = Self.paletteGlows[defaultStyle.palette] ?? [Self.blue, Self.cyan, Self.violet]
        let hexes = defaultStyle.palette.haloHexes

        func localGlow(_ gradient: CGGradient, x: CGFloat, y: CGFloat, rx: CGFloat, ry: CGFloat, alpha: CGFloat) {
            guard alpha > 0.004, rx > 1, ry > 1 else { return }
            ctx.saveGState()
            ctx.translateBy(x: x, y: y)
            ctx.scaleBy(x: rx, y: ry)
            ctx.setAlpha(min(1, alpha))
            ctx.drawRadialGradient(
                gradient,
                startCenter: .zero, startRadius: 0,
                endCenter: .zero, endRadius: 1,
                options: []
            )
            ctx.restoreGState()
        }

        switch defaultStyle.haloStyle {
        case .none:
            break

        case .thumbSoft:
            // 指尖温润微晕：贴合拇指落点清晰亮起，局限于手指周围，不铺满全局、不随声音乱跳
            let r = 68.0 * breathe
            localGlow(glows[0], x: cx - 14, y: cy + 2, rx: r * 1.25, ry: r * 0.98, alpha: calmGain * 0.95)
            localGlow(glows[1], x: cx + 14, y: cy - 6, rx: r * 1.08, ry: r * 0.90, alpha: calmGain * 0.85)
            localGlow(glows[2], x: cx, y: cy, rx: r * 0.72, ry: r * 0.66, alpha: calmGain * 0.75)

        case .thumbRing:
            // 柔焦呼吸环：极简触控确认环，点到哪里就在哪里亮起清晰圆环
            let r = 34.0 * breathe
            localGlow(glows[1], x: cx, y: cy, rx: r * 1.55, ry: r * 1.55, alpha: calmGain * 0.58)
            ctx.saveGState()
            let ringColor = Self.uiColor(hexes[1], alpha: min(0.75, calmGain * 1.45))
            ctx.setStrokeColor(ringColor.cgColor)
            ctx.setLineWidth(1.8)
            ctx.addArc(center: CGPoint(x: cx, y: cy), radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()

            let outerColor = Self.uiColor(hexes[0], alpha: min(0.42, calmGain * 0.80))
            ctx.setStrokeColor(outerColor.cgColor)
            ctx.setLineWidth(1.1)
            ctx.addArc(center: CGPoint(x: cx, y: cy), radius: r + 11, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()
            ctx.restoreGState()

        case .bottomShore:
            // 底岸微澜 + 指尖清晰轻触点：光晕主体退守底缘，指尖落点仍有明确暖光确认
            let shoreY = rect.maxY - 40
            localGlow(glows[0], x: rect.minX + rect.width * 0.34, y: shoreY, rx: rect.width * 0.32, ry: 36, alpha: calmGain * 0.78)
            localGlow(glows[1], x: rect.minX + rect.width * 0.52, y: shoreY, rx: rect.width * 0.30, ry: 32, alpha: calmGain * 0.85)
            localGlow(glows[2], x: rect.minX + rect.width * 0.68, y: shoreY, rx: rect.width * 0.30, ry: 34, alpha: calmGain * 0.72)
            localGlow(glows[1], x: cx, y: cy, rx: 38 * breathe, ry: 38 * breathe, alpha: calmGain * 0.78)
        }
    }
}

/// 60 FPS 光晕渲染视图，支持实时接收拇指触点归一化坐标。
final class NBAntigravityHaloView: UIView {
    enum Mode {
        case idle
        case listening
        case cancelling
        case processing
    }

    enum SpellKind {
        case deleteAll    // 绯红光浪：由右向左清扫
        case undo         // 青碧光浪：由左向右回溯
        case newline      // 靛紫光点：先下后左折跃换行
        case forwardL     // 湖蓝光点：先下后右折跃
        case send         // 翠绿暖金：由下向上弹射发送
        case pasteText    // 琥珀暖金：由上向下柔和落入
        case circle       // 星云紫粉：环形涟漪绽放
        case triangleUp   // 暖金光棱：正三角微光绽放
        case triangleDown // 玫瑰绯紫：倒三角微光绽放
        case fizzle       // 施法失败：魔杖哑火冒烟 + 下坠熄灭的小火星
    }

    private struct ActiveSpell {
        let kind: SpellKind
        let origin: CGPoint   // 归一化起点（用于施法失败就地冒烟）
        var progress: CGFloat = 0
        let duration: TimeInterval
    }

    var mode: Mode = .idle
    var skin: NBKeyboardSkin = .default {
        didSet {
            if oldValue != skin { setNeedsDisplay() }
        }
    }
    var defaultStyle: NBDefaultSkinStyle = .default {
        didSet {
            if oldValue != defaultStyle { setNeedsDisplay() }
        }
    }
    var isEditingTone: Bool = false
    var targetLevel: Float = 0
    var touchFocus: CGPoint = NBAntigravityHalo.defaultFocus
    /// 快捷手势实时光学尾迹（画布坐标系）
    var gestureTrail: [CGPoint] = []
    private var fadingTrail: [CGPoint] = []
    private var trailAlpha: CGFloat = 0
    private var trailTint: (r: CGFloat, g: CGFloat, b: CGFloat) = (0.72, 0.78, 0.96)
    private var activeSpell: ActiveSpell?

    private var halo = NBAntigravityHalo.idle
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        // 光晕为柔和弥散渐变，1x 光栅化肉眼无差但像素计算量降至 1/9，大幅降低键盘内存与 GPU 占用
        contentScaleFactor = 1.0
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 手指刚落点时立刻将光晕中心吸附到触点，避免从画布中央漂移过来
    func snapTouchFocus(_ point: CGPoint) {
        touchFocus = point
        halo.snapFocus(to: point)
        setNeedsDisplay()
    }

    func setMode(_ newMode: Mode) {
        // Keep gesture trails, but let the fish and voice meter handle recording feedback.
        mode = skin == .azeroth ? .idle : newMode
        if mode != .idle || !gestureTrail.isEmpty || activeSpell != nil {
            startAnimating()
        }
    }

    /// 触发手势专属施法光效（含施法失败哑火冒烟，结束后自动归零休眠）
    func triggerSpell(_ kind: SpellKind, at normalizedOrigin: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        // Keep the finger trail and failure feedback. The pet replaces the full-panel wave.
        if skin == .azeroth {
            switch kind {
            case .deleteAll, .undo, .send, .pasteText: return
            default: break
            }
        }
        let dur: TimeInterval
        switch kind {
        case .fizzle: dur = 0.58
        case .circle, .triangleUp, .triangleDown, .newline, .forwardL: dur = 0.54
        default: dur = 0.48
        }
        activeSpell = ActiveSpell(kind: kind, origin: normalizedOrigin, progress: 0, duration: dur)
        startAnimating()
    }

    func startAnimating() {
        guard displayLink == nil else { return }
        lastTimestamp = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stopAnimating() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = min(0.05, max(0.004, now - lastTimestamp))
        lastTimestamp = now
        let reduce = UIAccessibility.isReduceMotionEnabled

        switch mode {
        case .idle:
            halo.idleBreathe(dt: dt, reduceMotion: reduce)
        case .listening:
            halo.tick(target: targetLevel, touchFocus: touchFocus, dt: dt)
        case .cancelling:
            halo.tick(target: 0.15, touchFocus: touchFocus, dt: dt)
        case .processing:
            halo.settle(dt: dt, reduceMotion: reduce)
        }
        if !gestureTrail.isEmpty {
            fadingTrail = []
            trailAlpha = min(1.0, trailAlpha + CGFloat(dt * 12.0))
            let goal = trendColor(for: gestureTrail)
            let blend = CGFloat(1 - exp(-dt / 0.08))
            trailTint.r += (goal.r - trailTint.r) * blend
            trailTint.g += (goal.g - trailTint.g) * blend
            trailTint.b += (goal.b - trailTint.b) * blend
        } else if trailAlpha > 0 {
            trailAlpha = max(0.0, trailAlpha - CGFloat(dt * 5.0))
            if trailAlpha <= 0.01 { fadingTrail = [] }
        }
        if var spell = activeSpell {
            spell.progress += CGFloat(dt / spell.duration)
            if spell.progress >= 1.0 {
                activeSpell = nil
            } else {
                activeSpell = spell
            }
        }
        setNeedsDisplay()

        // 待机收敛完毕后自动休眠（0 FPS），零后台 CPU/GPU 占用
        if mode == .idle && gestureTrail.isEmpty && trailAlpha <= 0.01 && activeSpell == nil && halo.press <= 0.02 {
            stopAnimating()
        }
    }

    func fadeOutTrail() {
        if !gestureTrail.isEmpty {
            fadingTrail = gestureTrail
            gestureTrail = []
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let dark = traitCollection.userInterfaceStyle == .dark
        if skin != .azeroth {
            halo.draw(ctx, in: rect, dark: dark, cancelling: mode == .cancelling, editing: isEditingTone, skin: skin, defaultStyle: defaultStyle, reduceMotion: UIAccessibility.isReduceMotionEnabled)
        }
        drawGestureTrail(ctx, dark: dark)
        if let spell = activeSpell {
            drawSpell(spell, in: ctx, rect: rect, dark: dark)
        }
    }

    private func drawSpell(_ spell: ActiveSpell, in ctx: CGContext, rect: CGRect, dark: Bool) {
        let t = min(1, max(0, spell.progress))
        let eased = 1 - pow(1 - t, 3)
        let envelope = sin(t * .pi)
        let baseAlpha: CGFloat = (dark ? 0.56 : 0.44) * envelope

        func radial(_ hex: UInt32, nx: CGFloat, ny: CGFloat, rx: CGFloat, ry: CGFloat, alpha: CGFloat) {
            guard alpha > 0.005 else { return }
            let r = CGFloat((hex >> 16) & 0xFF) / 255
            let g = CGFloat((hex >> 8) & 0xFF) / 255
            let b = CGFloat(hex & 0xFF) / 255
            let color = UIColor(red: r, green: g, blue: b, alpha: 1)
            let stops = [alpha, alpha * 0.55, alpha * 0.14, 0.0].map { color.withAlphaComponent($0).cgColor }
            guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: stops as CFArray, locations: [0, 0.38, 0.74, 1]) else { return }
            ctx.saveGState()
            ctx.translateBy(x: rect.minX + nx * rect.width, y: rect.minY + ny * rect.height)
            ctx.scaleBy(x: rx * rect.width, y: ry * rect.height)
            ctx.drawRadialGradient(grad, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
            ctx.restoreGState()
        }

        func sparkle(x: CGFloat, y: CGFloat, radius: CGFloat, color: UIColor) {
            ctx.saveGState()
            ctx.setFillColor(color.cgColor)
            ctx.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
            ctx.restoreGState()
        }

        func scatterDust(baseX: CGFloat, baseY: CGFloat, spreadX: CGFloat, spreadY: CGFloat, hex: UInt32) {
            let r = CGFloat((hex >> 16) & 0xFF) / 255
            let g = CGFloat((hex >> 8) & 0xFF) / 255
            let b = CGFloat(hex & 0xFF) / 255
            let seeds: [(CGFloat, CGFloat, CGFloat)] = [(-0.8, -0.7, 2.4), (0.6, -0.9, 1.8), (-0.4, 0.8, 2.0), (0.9, 0.5, 2.6), (0.1, -0.3, 1.6)]
            for (sx, sy, sz) in seeds {
                let px = rect.minX + (baseX + sx * spreadX * eased) * rect.width
                let py = rect.minY + (baseY + sy * spreadY * eased) * rect.height
                let a = (dark ? 0.78 : 0.62) * (1 - t) * envelope
                sparkle(x: px, y: py, radius: sz * (1 - 0.4 * t), color: UIColor(red: r, green: g, blue: b, alpha: a))
            }
        }

        switch spell.kind {
        case .deleteAll:
            // 绯红清扫波 + 散落红星尘
            let headX = 0.96 - 1.06 * eased
            let tailX = headX + 0.18
            radial(0xFF3B30, nx: headX, ny: 0.50, rx: 0.30, ry: 0.66, alpha: baseAlpha)
            radial(0xFF9A7B, nx: headX - 0.03, ny: 0.50, rx: 0.14, ry: 0.34, alpha: baseAlpha * 0.75)
            radial(0xFF7058, nx: tailX, ny: 0.50, rx: 0.24, ry: 0.48, alpha: baseAlpha * 0.55)
            scatterDust(baseX: headX + 0.08, baseY: 0.50, spreadX: 0.12, spreadY: 0.26, hex: 0xFF8A75)

        case .undo:
            // 青碧时光回溯波 + 冰蓝星尘
            let headX = 0.04 + 1.06 * eased
            let tailX = headX - 0.18
            radial(0x38BDF8, nx: headX, ny: 0.50, rx: 0.30, ry: 0.66, alpha: baseAlpha)
            radial(0xA5F3FC, nx: headX + 0.03, ny: 0.50, rx: 0.14, ry: 0.34, alpha: baseAlpha * 0.72)
            radial(0x3ACA7A, nx: tailX, ny: 0.50, rx: 0.24, ry: 0.48, alpha: baseAlpha * 0.62)
            scatterDust(baseX: headX - 0.08, baseY: 0.50, spreadX: 0.12, spreadY: 0.26, hex: 0x7DD3FC)

        case .newline:
            // 靛紫折跃涟漪：先下坠再向左折跃（呼应镜像 L ↵ 轨迹）
            let nx: CGFloat
            let ny: CGFloat
            if eased < 0.42 {
                let p = eased / 0.42
                nx = 0.64
                ny = 0.22 + 0.38 * p
            } else {
                let p = (eased - 0.42) / 0.58
                nx = 0.64 - 0.40 * p
                ny = 0.60
            }
            radial(0x5B8CFF, nx: nx, ny: ny, rx: 0.24 + 0.10 * eased, ry: 0.40 + 0.12 * eased, alpha: baseAlpha)
            radial(0x9E7BFF, nx: nx + 0.05, ny: ny - 0.04, rx: 0.18, ry: 0.32, alpha: baseAlpha * 0.72)
            scatterDust(baseX: nx, baseY: ny, spreadX: 0.10, spreadY: 0.18, hex: 0xC4B5FD)

        case .forwardL:
            // 湖蓝折跃涟漪：先下坠再向右折跃（呼应正 L ∟ 轨迹）
            let nx: CGFloat
            let ny: CGFloat
            if eased < 0.42 {
                let p = eased / 0.42
                nx = 0.36
                ny = 0.22 + 0.38 * p
            } else {
                let p = (eased - 0.42) / 0.58
                nx = 0.36 + 0.40 * p
                ny = 0.60
            }
            radial(0x38BDF8, nx: nx, ny: ny, rx: 0.24 + 0.10 * eased, ry: 0.40 + 0.12 * eased, alpha: baseAlpha)
            radial(0x4391FF, nx: nx - 0.05, ny: ny - 0.04, rx: 0.18, ry: 0.32, alpha: baseAlpha * 0.72)
            scatterDust(baseX: nx, baseY: ny, spreadX: 0.10, spreadY: 0.18, hex: 0x93C5FD)

        case .send:
            // 翠绿暖金弹射波：由下向上冲出键盘顶缘
            let headY = 0.94 - 1.08 * eased
            let tailY = headY + 0.24
            radial(0x22C55E, nx: 0.50, ny: headY, rx: 0.44, ry: 0.32, alpha: baseAlpha)
            radial(0x86EFAC, nx: 0.50, ny: headY - 0.03, rx: 0.20, ry: 0.16, alpha: baseAlpha * 0.75)
            radial(0xFFCE2A, nx: 0.50, ny: tailY, rx: 0.30, ry: 0.24, alpha: baseAlpha * 0.56)
            scatterDust(baseX: 0.50, baseY: headY + 0.10, spreadX: 0.22, spreadY: 0.14, hex: 0x86EFAC)

        case .pasteText:
            // 琥珀暖金落入波：由上而下落入画布
            let headY = 0.06 + 0.90 * eased
            let tailY = headY - 0.22
            radial(0xF59E0B, nx: 0.50, ny: headY, rx: 0.42, ry: 0.30, alpha: baseAlpha)
            radial(0xFDE68A, nx: 0.50, ny: headY + 0.02, rx: 0.20, ry: 0.16, alpha: baseAlpha * 0.72)
            radial(0xFFCE2A, nx: 0.50, ny: tailY, rx: 0.28, ry: 0.22, alpha: baseAlpha * 0.56)
            scatterDust(baseX: 0.50, baseY: headY - 0.08, spreadX: 0.22, spreadY: 0.14, hex: 0xFCD34D)

        case .circle:
            // 星云紫粉双层环形涟漪
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let r1 = (0.14 + 0.30 * eased) * min(rect.width, rect.height)
            let r2 = (0.08 + 0.22 * eased) * min(rect.width, rect.height)
            ctx.saveGState()
            ctx.setStrokeColor(UIColor(red: 0.85, green: 0.36, blue: 0.96, alpha: baseAlpha * 1.15).cgColor)
            ctx.setLineWidth(2.4 + 4.5 * (1 - eased))
            ctx.addArc(center: center, radius: r1, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()
            ctx.setStrokeColor(UIColor(red: 0.96, green: 0.72, blue: 1.0, alpha: baseAlpha * 0.75).cgColor)
            ctx.setLineWidth(1.2 + 2.0 * (1 - eased))
            ctx.addArc(center: center, radius: r2, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()
            ctx.restoreGState()
            radial(0xC084FC, nx: 0.50, ny: 0.50, rx: 0.28 + 0.16 * eased, ry: 0.42 + 0.18 * eased, alpha: baseAlpha * 0.76)
            scatterDust(baseX: 0.50, baseY: 0.50, spreadX: 0.18, spreadY: 0.26, hex: 0xF0ABFC)

        case .triangleUp:
            // 暖金光棱正三角涟漪（△）
            drawTriangleSpell(in: ctx, rect: rect, eased: eased, alpha: baseAlpha, upward: true,
                              stroke: UIColor(red: 1.0, green: 0.78, blue: 0.18, alpha: baseAlpha * 1.2))
            radial(0xFFCE2A, nx: 0.50, ny: 0.52, rx: 0.30 + 0.14 * eased, ry: 0.40 + 0.16 * eased, alpha: baseAlpha * 0.76)
            scatterDust(baseX: 0.50, baseY: 0.50, spreadX: 0.18, spreadY: 0.24, hex: 0xFDE047)

        case .triangleDown:
            // 玫瑰绯紫倒三角涟漪（▽）
            drawTriangleSpell(in: ctx, rect: rect, eased: eased, alpha: baseAlpha, upward: false,
                              stroke: UIColor(red: 0.94, green: 0.36, blue: 0.62, alpha: baseAlpha * 1.2))
            radial(0xEC4899, nx: 0.50, ny: 0.48, rx: 0.30 + 0.14 * eased, ry: 0.40 + 0.16 * eased, alpha: baseAlpha * 0.76)
            scatterDust(baseX: 0.50, baseY: 0.50, spreadX: 0.18, spreadY: 0.24, hex: 0xF9A8D4)

        case .fizzle:
            // 施法失败（魔杖哑火）：就地噗嗤冒出 3 团晃荡飘散的灰烟 + 4 颗无力下坠熄灭的小火星
            let ox = spell.origin.x
            let oy = spell.origin.y
            let wobble = sin(t * .pi * 5) * 0.015 * (1 - t)
            let smokeAlpha = (dark ? 0.34 : 0.26) * sin(t * .pi)
            let smokeHex: UInt32 = dark ? 0xA1A1AA : 0x64748B

            // 3 团歪歪扭扭向上慢飘的灰烟
            radial(smokeHex, nx: ox + wobble - 0.04 * eased, ny: oy - 0.14 * eased, rx: 0.09 + 0.08 * eased, ry: 0.14 + 0.12 * eased, alpha: smokeAlpha)
            radial(smokeHex, nx: ox - wobble + 0.05 * eased, ny: oy - 0.10 * eased, rx: 0.07 + 0.07 * eased, ry: 0.11 + 0.10 * eased, alpha: smokeAlpha * 0.85)
            radial(0x94A3B8, nx: ox + wobble * 0.5, ny: oy - 0.20 * eased, rx: 0.06 + 0.06 * eased, ry: 0.09 + 0.09 * eased, alpha: smokeAlpha * 0.65)

            // 4 颗哑火后无力向下坠落熄灭的小火星（抛物线重力下坠）
            let sparks: [(vx: CGFloat, vy: CGFloat, hex: UInt32)] = [
                (-0.09, -0.06, 0xF59E0B),
                (0.08, -0.08, 0xFB7185),
                (-0.04, -0.10, 0xCBD5E1),
                (0.11, -0.04, 0xFBBF24)
            ]
            for sp in sparks {
                let px = rect.minX + (ox + sp.vx * t) * rect.width
                // 重力下坠项 +0.26 * t^2
                let py = rect.minY + (oy + sp.vy * t + 0.26 * t * t) * rect.height
                let r = CGFloat((sp.hex >> 16) & 0xFF) / 255
                let g = CGFloat((sp.hex >> 8) & 0xFF) / 255
                let b = CGFloat(sp.hex & 0xFF) / 255
                let a = (dark ? 0.85 : 0.70) * max(0, 1 - t * 1.15)
                sparkle(x: px, y: py, radius: max(1.0, 2.8 * (1 - t * 0.7)), color: UIColor(red: r, green: g, blue: b, alpha: a))
            }
        }
    }

    private func drawTriangleSpell(in ctx: CGContext, rect: CGRect, eased: CGFloat, alpha: CGFloat, upward: Bool, stroke: UIColor) {
        let s = (0.16 + 0.24 * eased) * min(rect.width, rect.height)
        let cx = rect.midX
        let cy = rect.midY
        let p1 = CGPoint(x: cx, y: upward ? cy - s : cy + s)
        let p2 = CGPoint(x: cx - s * 0.96, y: upward ? cy + s * 0.78 : cy - s * 0.78)
        let p3 = CGPoint(x: cx + s * 0.96, y: upward ? cy + s * 0.78 : cy - s * 0.78)
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(2.0 + 3.5 * (1 - eased))
        ctx.move(to: p1)
        ctx.addLine(to: p2)
        ctx.addLine(to: p3)
        ctx.closePath()
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// 根据当前手势轨迹的实时方向趋势平滑推断神秘法术色调：
    /// - 初始微动：神秘星银蓝白
    /// - 向左趋势：绯红珊瑚（预示清空）
    /// - 向右趋势：青碧冰蓝（预示撤销/回溯）
    /// - 向上趋势：翠绿微光（预示发送）
    /// - 纯向下趋势：琥珀暖金（预示粘贴文字）
    /// - 先下后左（镜像 L）：靛蓝星紫（预示换行）
    /// - 绕行画圈趋势：星云紫粉（预示剪贴板图像）
    private func trendColor(for pts: [CGPoint]) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        guard let first = pts.first, let last = pts.last, pts.count >= 2 else {
            return (0.72, 0.78, 0.96)
        }
        let dx = last.x - first.x
        let dy = last.y - first.y
        let dist = hypot(dx, dy)
        guard dist > 14 || pts.count >= 12 else { return (0.72, 0.78, 0.96) }

        // 1. 画圈趋势（路径较长且已折回靠近起点）
        if pts.count >= 10 {
            var pathLen: CGFloat = 0
            for i in 1..<pts.count {
                pathLen += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
            }
            if pathLen >= 105 && dist < pathLen * 0.45 {
                return (0.85, 0.34, 0.94) // 星云紫粉（画圆圈）
            }
        }

        // 2. 镜像 L 趋势（先明显向下再向左折转）
        let maxY = pts.map(\.y).max() ?? last.y
        let downDrop = maxY - first.y
        if downDrop > 22 && dx < -18 && downDrop > abs(dx) * 0.40 {
            return (0.50, 0.46, 0.98) // 靛紫（换行）
        }

        // 3. 四向直滑趋势
        if abs(dx) >= abs(dy) * 0.9 {
            return dx < 0
                ? (1.00, 0.34, 0.26) // 绯红（全删）
                : (0.22, 0.76, 0.94) // 青碧（撤销）
        }
        if dy < -16 {
            return (0.18, 0.83, 0.50) // 翠绿（上滑发送）
        }
        if dy > 16 {
            return (0.96, 0.64, 0.08) // 琥珀金（下滑粘贴）
        }
        return (0.72, 0.78, 0.96)
    }

    private func drawGestureTrail(_ ctx: CGContext, dark: Bool) {
        let activePts = gestureTrail.isEmpty ? fadingTrail : gestureTrail
        guard activePts.count >= 2, trailAlpha > 0.01 else { return }
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // 只取最近 28 个点，保持丝滑流体尾迹感并随时间自然隐尾
        let pts = activePts.count > 28 ? Array(activePts.suffix(28)) : activePts
        let n = pts.count
        let tint = trailTint

        // 双层发光流体：外层极柔神秘光雾 + 内层纤细流光芯（二次贝塞尔中点平滑）
        for i in 1..<n {
            let progress = CGFloat(i) / CGFloat(n)
            let fade = pow(progress, 1.7) * trailAlpha
            let pPrev = pts[i - 1]
            let pCurr = pts[i]
            let mid0 = i == 1 ? pPrev : CGPoint(x: (pts[i - 2].x + pPrev.x) * 0.5, y: (pts[i - 2].y + pPrev.y) * 0.5)
            let mid1 = i == n - 1 ? pCurr : CGPoint(x: (pPrev.x + pCurr.x) * 0.5, y: (pPrev.y + pCurr.y) * 0.5)

            // 1. 外层神秘光雾
            ctx.beginPath()
            ctx.move(to: mid0)
            ctx.addQuadCurve(to: mid1, control: pPrev)
            let glowAlpha = fade * (dark ? 0.22 : 0.16)
            ctx.setStrokeColor(UIColor(red: tint.r, green: tint.g, blue: tint.b, alpha: glowAlpha).cgColor)
            ctx.setLineWidth(5.5 + 8.5 * progress)
            ctx.strokePath()

            // 2. 内层流光细芯（头亮尾隐）
            ctx.beginPath()
            ctx.move(to: mid0)
            ctx.addQuadCurve(to: mid1, control: pPrev)
            let coreAlpha = fade * (dark ? 0.72 : 0.58)
            let coreR = min(1, tint.r + (dark ? 0.20 : 0.06))
            let coreG = min(1, tint.g + (dark ? 0.20 : 0.06))
            let coreB = min(1, tint.b + (dark ? 0.20 : 0.06))
            ctx.setStrokeColor(UIColor(red: coreR, green: coreG, blue: coreB, alpha: coreAlpha).cgColor)
            ctx.setLineWidth(1.0 + 2.4 * progress)
            ctx.strokePath()
        }

        // 3. 指尖末端微光星核（像魔杖尖端在空中划过）
        if let tip = pts.last {
            let tipAlpha = trailAlpha * (dark ? 0.42 : 0.30)
            let color = UIColor(red: tint.r, green: tint.g, blue: tint.b, alpha: 1)
            let stops = [tipAlpha, tipAlpha * 0.45, 0.0].map { color.withAlphaComponent($0).cgColor }
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: stops as CFArray, locations: [0, 0.45, 1]) {
                ctx.drawRadialGradient(grad, startCenter: tip, startRadius: 0, endCenter: tip, endRadius: 18, options: [])
            }
        }
        ctx.restoreGState()
    }
}
