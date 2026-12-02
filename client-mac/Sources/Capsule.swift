// 录音提示 A：屏幕底部的胶囊。跟音量跳的波形（或能量光束）、计时、没听到声音、识别中、已输入、没听清、连不上。
// 开了流式预览时，第一段文字回来后胶囊向上展开成一块，实时显示文字（design/mockup.html 2.1 节）。
// 四款皮肤：Antigravity（精简卡片 + 底部四色能量光束）、AI 流光（Liquid Glass + 轨道光场）、
// 通透玻璃（真实底层磨砂 + 菲涅尔高光边）、极简平面（1px 精密轮廓 + 微雕比例）。
// 出现与展开采用临界阻尼平滑过渡（零过冲抖动），消失时保持形态轻盈微移淡出。

import Cocoa

final class Capsule {
    enum Mode: Equatable {
        case listening
        case thinking
        case done(Int)              // 已输入 N 字
        case miss                   // 没听清
        case offline                // 连不上识别服务
        case note(String, String)   // 其它一句话的提示：SF Symbol 名、文字
    }

    private let panel: NSPanel
    private let surface = CapsuleSurface()
    private var view: CapsuleView { surface.content }
    private var settingsObserver: NSObjectProtocol?
    private var timer: Timer?
    private var hideWork: DispatchWorkItem?
    private var visible = false
    private var anchorTop: NSPoint?          // 跟着光标时：胶囊左上角；nil 表示屏幕底部正中
    private var screen: NSScreen?
    private var targetSize = NSSize.zero
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 230, height: 44),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = surface
        applySkin()
        settingsObserver = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.applySkin()
        }
    }

    deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        timer?.invalidate()
    }

    private func applySkin() {
        let skin = Settings.current.capsuleSkin
        guard surface.skin != skin else { return }
        surface.skin = skin
        panel.hasShadow = skin.hasPanelShadow
        if visible { resize(animated: true) }
    }

    // MARK: 对外

    func showListening() {
        clearAction()
        view.reset()
        view.mode = .listening
        place()
        present()
    }

    func setLevel(_ v: Float) { view.target = v }

    /// 预览文字：稳定部分保留，只让新增和修正的文字渐进出现。
    func setPreview(_ text: String) {
        guard view.mode == .listening else { return }
        view.setPreview(text)
        resize(animated: true)
    }

    func showThinking() {
        clearAction()
        view.mode = .thinking
        view.freeze()
        resize(animated: true)
        present()
    }

    func show(_ mode: Mode, for seconds: Double?, switchMicrophone: (() -> Void)? = nil) {
        clearAction()
        if let switchMicrophone {
            view.offerMicrophoneSwitch(switchMicrophone)
            panel.ignoresMouseEvents = false
        }
        view.mode = mode
        view.clearPreview()
        if !visible { place() }
        resize(animated: visible)
        present()
        hideWork?.cancel()
        guard let seconds else { return }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hide() {
        clearAction()
        hideWork?.cancel()
        guard visible else { return }
        visible = false
        let exitFrame = reduceMotion ? panel.frame : panel.frame.offsetBy(dx: 0, dy: -4)
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = reduceMotion ? 0.10 : 0.16
            c.timingFunction = Self.easeInQuick
            panel.animator().setFrame(exitFrame, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.visible else { return }
            self.panel.orderOut(nil)
            self.timer?.invalidate()
            self.timer = nil
        })
    }

    var isExpanded: Bool { view.expanded }

    func hitsMicrophoneButton(at screenPoint: NSPoint) -> Bool {
        guard visible, !panel.ignoresMouseEvents,
              NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == panel.windowNumber else { return false }
        return view.hitsMicrophoneButton(at: view.convert(panel.convertPoint(fromScreen: screenPoint), from: nil))
    }

    private func clearAction() {
        view.removeMicrophoneSwitch()
        panel.ignoresMouseEvents = true
    }

    /// 静音后恢复收音，接着显示同一次按住的计时。
    func resumeListening() {
        clearAction()
        view.mode = .listening
        resize(animated: true)
        present()
    }

    // MARK: 位置与大小

    /// 定下这一次出现在哪：屏幕底部正中，或者光标下方
    private func place() {
        anchorTop = nil
        screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if Settings.current.hudPosition == "caret", let r = Caret.rect() {
            screen = NSScreen.screens.first { $0.frame.contains(r.origin) } ?? screen
            anchorTop = NSPoint(x: r.minX - 14, y: r.minY - 10)
        }
        resize(animated: false)
    }

    private func frame(for size: NSSize) -> NSRect {
        guard let f = screen?.visibleFrame else { return NSRect(origin: .zero, size: size) }
        if let a = anchorTop {
            let x = min(max(a.x, f.minX + 8), f.maxX - size.width - 8)
            let y = max(a.y - size.height, f.minY + 8)
            return NSRect(x: x, y: y, width: size.width, height: size.height)
        }
        return NSRect(x: (f.midX - size.width / 2).rounded(), y: f.minY + 64, width: size.width, height: size.height)
    }

    private func resize(animated: Bool) {
        let size = view.desiredSize()
        targetSize = size
        let target = frame(for: size)
        guard target != panel.frame else { return }
        if animated && visible && !reduceMotion {
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.24
                c.timingFunction = Self.easeOutExpo
                panel.animator().setFrame(target, display: true)
            } completionHandler: { [weak self] in self?.panel.invalidateShadow() }
        } else {
            panel.setFrame(target, display: true)
            panel.invalidateShadow()
        }
    }

    private func present() {
        hideWork?.cancel()
        if !visible {
            visible = true
            let target = frame(for: targetSize)
            let entryFrame = reduceMotion ? target : target.offsetBy(dx: 0, dy: -6)
            panel.alphaValue = 0
            panel.setFrame(entryFrame, display: true)
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { c in
                c.duration = reduceMotion ? 0.12 : 0.24
                c.timingFunction = Self.easeOutExpo
                panel.animator().setFrame(target, display: true)
                panel.animator().alphaValue = 1
            } completionHandler: { [weak self] in self?.panel.invalidateShadow() }
        }
        if timer == nil {
            let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.view.tick()
                // 预览换行和静音提示出现时，窗口大小一起平滑变化。
                if self.view.desiredSize() != self.targetSize { self.resize(animated: true) }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    /// 临界阻尼平滑减速：展开、换行稳健跟手，不做多余回弹。
    private static let easeOutExpo = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
    /// 干脆利落的退场曲线。
    private static let easeInQuick = CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1)
}

// MARK: - 胶囊里面画的东西

private final class MicrophoneSwitchButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class CapsuleView: NSView {
    var mode = Capsule.Mode.listening {
        didSet {
            if oldValue != mode {
                modeChangedAt = ProcessInfo.processInfo.systemUptime
            }
            needsDisplay = true
        }
    }
    // 「没听到声音」只在按下以后一直没出过人声时提示；说过话以后句间停顿不算
    var target: Float = 0 { didSet { if target > 0 { heard = true } } }
    private var level: Float = 0
    private var hist = [Float](repeating: 0, count: 80)
    private var frame_ = 0
    private var start = Date()
    private var frozen: TimeInterval?
    private var heard = false
    private var preview = ""
    private var livePreview = LivePreview()
    private var previewHeight: CGFloat = 0
    private var modeChangedAt: TimeInterval = 0
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var skin = CapsuleSkin.intelligence {
        didSet { previewHeight = 0; needsDisplay = true }
    }
    var listeningLabel = "正在听" { didSet { needsDisplay = true } }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var darkAppearance: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
    private var google: CapsuleSkin.GooglePalette { CapsuleSkin.googlePalette(dark: darkAppearance) }
    private var textInk: NSColor {
        if skin == .glass { return skin.glassInk(dark: darkAppearance) }
        if skin == .antigravity { return google.ink }
        return .labelColor
    }
    private var secondaryInk: NSColor {
        if skin == .glass { return skin.glassSecondaryInk(dark: darkAppearance) }
        if skin == .antigravity { return google.secondaryInk }
        return .secondaryLabelColor
    }

    static let maxLines = 3
    static let red = NSColor(hex: 0xff453a), green = NSColor(hex: 0x30d158), orange = NSColor(hex: 0xff9f0a)

    override var isFlipped: Bool { true }

    private var switchButton: NSButton?

    func offerMicrophoneSwitch(_ action: @escaping () -> Void) {
        removeMicrophoneSwitch()
        let button = MicrophoneSwitchButton(title: "切到内建麦克风", target: nil, action: nil)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.refusesFirstResponder = true
        button.sizeToFit()
        button.onAction { _ in action() }
        switchButton = button
        addSubview(button)
        needsLayout = true
    }

    func removeMicrophoneSwitch() {
        switchButton?.isEnabled = false
        switchButton?.removeFromSuperview()
        switchButton = nil
    }

    func hitsMicrophoneButton(at point: NSPoint) -> Bool { switchButton?.frame.contains(point) == true }

    override func layout() {
        super.layout()
        if let button = switchButton {
            button.setFrameOrigin(NSPoint(x: bounds.maxX - skin.trailingInset - button.frame.width,
                                          y: (bounds.height - button.frame.height) / 2))
        }
    }

    func reset() {
        start = Date()
        frame_ = 0
        heard = false
        frozen = nil
        level = 0
        target = 0
        hist = hist.map { _ in 0 }
        modeChangedAt = 0
        clearPreview()
    }

    func freeze() {
        frozen = Date().timeIntervalSince(start)
        livePreview.finish(at: ProcessInfo.processInfo.systemUptime)
    }

    func clearPreview() {
        preview = ""
        livePreview = LivePreview()
        previewHeight = 0
    }

    func setPreview(_ text: String) {
        livePreview.update(text, at: ProcessInfo.processInfo.systemUptime, animated: !reduceMotion)
        preview = text
        if !text.isEmpty { heard = true }
        if previewHeight == 0 { previewHeight = textHeight(skin.expandedWidth - skin.inset * 2) }
        needsDisplay = true
    }

    var expanded: Bool { !preview.isEmpty && (mode == .listening || mode == .thinking) }
    private var elapsed: TimeInterval { frozen ?? Date().timeIntervalSince(start) }
    private var quiet: Bool { mode == .listening && !heard && elapsed > 2 }

    func tick() {
        // 快攻慢放非对称平滑：开口瞬间跟手抬起，音节回落柔和带阻尼。
        let coeff: Float = target > level ? 0.56 : 0.18
        level += (target - level) * coeff
        if !preview.isEmpty {
            let height = textHeight(skin.expandedWidth - skin.inset * 2)
            previewHeight = (reduceMotion || previewHeight == 0) ? height : previewHeight + (height - previewHeight) * 0.24
        }
        frame_ += 1
        if frame_ % 2 == 0 { hist.removeFirst(); hist.append(level) }
        needsDisplay = true
    }

    // MARK: 尺寸

    private func textHeight(_ width: CGFloat) -> CGFloat {
        let h = attributed(preview).boundingRect(with: NSSize(width: width, height: 10_000),
                                                 options: [.usesLineFragmentOrigin]).height
        return max(skin.lineHeight, (h / skin.lineHeight).rounded() * skin.lineHeight)
    }

    func desiredSize() -> NSSize {
        if expanded {
            let h = min(textHeight(skin.expandedWidth - skin.inset * 2), skin.lineHeight * CGFloat(Self.maxLines))
            return NSSize(width: skin.expandedWidth, height: skin.rowHeight + skin.topInset + h + skin.previewBottomGap)
        }
        return NSSize(width: (skin.contentX + contentWidth() + skin.trailingInset).rounded(), height: skin.rowHeight)
    }

    private func formattedTime() -> String {
        let t = max(0, Int(elapsed))
        return "\(t / 60):" + String(format: "%02d", t % 60)
    }

    /// 按当前皮肤计时字体动态测量，消除小字号皮肤右侧死板空洞。
    private func timerWidth() -> CGFloat {
        max(width("0:00", skin.timeFont), width(formattedTime(), skin.timeFont))
    }

    private func contentWidth() -> CGFloat {
        let tW = timerWidth()
        switch mode {
        case .listening:
            if quiet { return width(Self.quietText, skin.messageFont) + 10 + tW }
            if skin == .antigravity { return width(listeningLabel, skin.messageFont) + 16 + tW }
            let gap: CGFloat = skin == .minimal ? 8 : 10
            return skin.waveWidth + gap + tW
        case .thinking:
            if skin == .antigravity {
                return width("识别中", skin.messageFont) + 16 + tW
            }
            let dotsW: CGFloat = skin == .minimal ? 18 : 22
            return width("识别中", skin.messageFont) + 9 + dotsW + 12 + tW
        case .done(let n):
            return ceil(pairedText("已输入", "\(n) 字").size().width)
        case .miss:
            return width("没听清，再说一次", skin.messageFont)
        case .offline:
            return ceil(pairedText("连不上识别服务", "正在重试").size().width)
        case .note(_, let t):
            return width(t, skin.messageFont) + (switchButton.map { 10 + $0.frame.width } ?? 0)
        }
    }

    private static let quietText = "没听到声音，靠近一点说"

    private func width(_ s: String, _ f: NSFont) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: f]).width) }

    /// 合并主次文案到同一个 NSAttributedString，由 CoreText 保证精确的字形基线对齐。
    private func pairedText(_ primary: String, _ secondary: String) -> NSAttributedString {
        let result = NSMutableAttributedString(
            string: primary,
            attributes: [.font: skin.messageFont, .foregroundColor: textInk]
        )
        let spacer = NSAttributedString(
            string: " ",
            attributes: [.font: skin.smallFont, .kern: 3.0]
        )
        let tail = NSAttributedString(
            string: secondary,
            attributes: [.font: skin.smallFont, .foregroundColor: secondaryInk]
        )
        result.append(spacer)
        result.append(tail)
        return result
    }

    private func stateFadeAlpha() -> CGFloat {
        guard !reduceMotion, modeChangedAt > 0 else { return 1 }
        let dt = ProcessInfo.processInfo.systemUptime - modeChangedAt
        if dt >= 0.14 { return 1 }
        let t = max(0, min(1, dt / 0.14))
        let eased = t * t * (3 - 2 * t)
        return CGFloat(0.35 + 0.65 * eased)
    }

    // MARK: 画

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let b = bounds
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let shape = NSBezierPath(roundedRect: b, xRadius: skin.radius, yRadius: skin.radius)
        skin.background(dark: darkAppearance, reduceTransparency: reduceTransparency).setFill()
        shape.fill()

        switch skin {
        case .glass:
            drawGlassChrome(ctx, b, reduceTransparency: reduceTransparency)
        case .antigravity:
            drawAntigravityChrome(ctx, b)
        case .minimal:
            drawMinimalChrome(ctx, b)
        case .intelligence:
            if mode == .listening || mode == .thinking {
                drawListeningGlow(ctx, b)
            } else {
                drawIntelligenceIdleRim(b)
            }
        }

        let ink = textInk
        let isExpanded = !preview.isEmpty && b.height > skin.rowHeight + 8

        if isExpanded {
            drawPreview(ctx, b)
            if skin == .antigravity {
                google.divider.setFill()
                let px = 1 / (window?.backingScaleFactor ?? 2)
                let y = b.height - skin.rowHeight - 2
                NSRect(x: skin.inset, y: y, width: max(0, b.width - skin.inset * 2), height: px).fill()
            }
        }

        let cy = b.height - skin.rowHeight / 2
        let badge = NSRect(x: skin.badgeX, y: cy - skin.badgeSize / 2, width: skin.badgeSize, height: skin.badgeSize)
        var x = skin.contentX
        let now = Date()

        ctx.saveGState()
        ctx.setAlpha(stateFadeAlpha())

        switch mode {
        case .listening:
            if skin == .antigravity {
                drawAntigravityMicBadge(ctx, badge)
            } else if skin == .minimal {
                drawMinimalSignalDot(ctx, badge)
            } else {
                if skin == .intelligence {
                    drawRadialHalo(ctx, center: CGPoint(x: badge.midX, y: badge.midY),
                                   innerRadius: badge.width * 0.42,
                                   outerRadius: badge.width / 2 + 2.5 + CGFloat(level) * 3.2,
                                   color: Self.red,
                                   peakAlpha: CGFloat(0.26 + level * 0.22))
                }
                fillBadge(badge, Self.red, symbol: "mic.fill")
            }

            drawTime(cy, b)

            if quiet {
                drawText(Self.quietText, skin.messageFont, ink, x: x, cy: cy)
            } else if skin == .antigravity {
                // Antigravity 移除波形图，由底部四色能量光束独担音量动态反馈；展开时状态字降为次要灰阶，视线聚焦文字。
                let labelFont = isExpanded ? skin.smallFont : skin.messageFont
                let labelColor = isExpanded ? secondaryInk : ink
                drawText(listeningLabel, labelFont, labelColor, x: x, cy: cy)
            } else {
                drawWaveform(ctx, b, startX: x, cy: cy, now: now.timeIntervalSinceReferenceDate, ink: ink)
            }

        case .thinking:
            if skin == .intelligence { drawShimmer(ctx, b, now) }
            if skin == .antigravity {
                fillBadge(badge, google.blue.withAlphaComponent(darkAppearance ? 0.14 : 0.08), symbol: nil)
                drawAntigravitySpinner(ctx, badge, now)
                drawText("识别中", skin.messageFont, ink, x: x, cy: cy)
            } else {
                if skin != .minimal {
                    fillBadge(badge, ink.withAlphaComponent(darkAppearance ? 0.10 : 0.08), symbol: nil)
                }
                drawSpinner(ctx, badge, now)
                x += drawText("识别中", skin.messageFont, ink, x: x, cy: cy) + 9
                let dotSize: CGFloat = skin == .minimal ? 3.2 : 3.8
                let dotStep: CGFloat = skin == .minimal ? 6.5 : 7.5
                for i in 0..<3 {
                    let phase = (now.timeIntervalSinceReferenceDate - Double(i) * 0.14).truncatingRemainder(dividingBy: 1)
                    let normPhase = phase < 0 ? phase + 1 : phase
                    let lift = reduceMotion ? 0 : (normPhase < 0.42 ? sin(normPhase / 0.42 * .pi) : 0)
                    ink.withAlphaComponent(0.32 + 0.68 * lift).setFill()
                    NSBezierPath(ovalIn: NSRect(x: x + CGFloat(i) * dotStep,
                                                y: cy - dotSize / 2 - 2.2 * lift,
                                                width: dotSize, height: dotSize)).fill()
                }
            }
            drawTime(cy, b)

        case .done(let n):
            if skin == .antigravity {
                fillBadge(badge, google.green.withAlphaComponent(darkAppearance ? 0.20 : 0.13), symbol: "checkmark", tint: google.green)
            } else if skin == .minimal {
                fillBadge(badge, .clear, symbol: "checkmark", tint: Self.green)
            } else {
                fillBadge(badge, Self.green, symbol: "checkmark")
            }
            drawAttributed(pairedText("已输入", "\(n) 字"), x: x, cy: cy)

        case .miss:
            fillBadge(badge, ink.withAlphaComponent(skin == .antigravity ? 0.08 : 0.12), symbol: "questionmark", tint: ink)
            drawText("没听清，再说一次", skin.messageFont, ink, x: x, cy: cy)

        case .offline:
            if skin == .antigravity {
                fillBadge(badge, google.yellow.withAlphaComponent(darkAppearance ? 0.22 : 0.18), symbol: "wifi.slash", tint: darkAppearance ? google.yellow : NSColor(hex: 0xB06000))
            } else if skin == .minimal {
                fillBadge(badge, .clear, symbol: "wifi.slash", tint: Self.orange)
            } else {
                fillBadge(badge, Self.orange, symbol: "wifi.slash")
            }
            drawAttributed(pairedText("连不上识别服务", "正在重试"), x: x, cy: cy)

        case .note(let sym, let t):
            fillBadge(badge, ink.withAlphaComponent(skin == .antigravity ? 0.08 : 0.12), symbol: sym, tint: ink)
            drawText(t, skin.messageFont, ink, x: x, cy: cy)
        }

        ctx.restoreGState()
    }

    // MARK: - 徽章与文字绘制

    private func fillBadge(_ r: NSRect, _ color: NSColor, symbol: String?, tint: NSColor = .white) {
        if skin != .minimal && color.alphaComponent > 0 {
            color.setFill()
            NSBezierPath(ovalIn: r).fill()
        }
        guard let symbol else { return }
        let symbolTint: NSColor = (skin == .minimal && tint == .white) ? .labelColor : tint
        let pointSize: CGFloat = skin == .minimal ? 11 : (skin == .intelligence ? 13 : 12.5)
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold).applying(.init(paletteColors: [symbolTint]))
        guard let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
        let s = img.size
        img.draw(in: NSRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawAntigravityMicBadge(_ ctx: CGContext, _ badge: NSRect) {
        drawRadialHalo(ctx, center: CGPoint(x: badge.midX, y: badge.midY),
                       innerRadius: badge.width * 0.36,
                       outerRadius: badge.width / 2 + 2.5 + CGFloat(level) * 2.5,
                       color: google.blue,
                       peakAlpha: CGFloat(level) * (darkAppearance ? 0.26 : 0.20))
        fillBadge(badge, google.blue.withAlphaComponent(darkAppearance ? 0.18 : 0.11), symbol: "mic.fill", tint: google.blue)
    }

    /// 极简平面收音状态：一颗克制的呼吸信号红点，余光 0.1 秒可辨识在录音。
    private func drawMinimalSignalDot(_ ctx: CGContext, _ badge: NSRect) {
        let center = CGPoint(x: badge.midX, y: badge.midY)
        let pulse: CGFloat = reduceMotion ? 1.0 : (0.85 + CGFloat(level) * 0.35)
        let haloR = 5.0 * pulse
        ctx.saveGState()
        ctx.setFillColor(Self.red.withAlphaComponent(0.22).cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - haloR, y: center.y - haloR, width: haloR * 2, height: haloR * 2))
        let coreR: CGFloat = 3.1
        ctx.setFillColor(Self.red.cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2))
        ctx.restoreGState()
    }

    private func drawRadialHalo(_ ctx: CGContext, center: CGPoint, innerRadius: CGFloat, outerRadius: CGFloat, color: NSColor, peakAlpha: CGFloat) {
        guard peakAlpha > 0.01, outerRadius > innerRadius else { return }
        let colors = [color.withAlphaComponent(peakAlpha).cgColor, color.withAlphaComponent(0).cgColor] as CFArray
        guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
        ctx.saveGState()
        ctx.drawRadialGradient(g, startCenter: center, startRadius: innerRadius, endCenter: center, endRadius: outerRadius, options: [])
        ctx.restoreGState()
    }

    @discardableResult
    private func drawText(_ s: String, _ f: NSFont, _ c: NSColor, x: CGFloat, cy: CGFloat) -> CGFloat {
        let a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: c]
        let size = (s as NSString).size(withAttributes: a)
        (s as NSString).draw(at: NSPoint(x: x, y: cy - size.height / 2), withAttributes: a)
        return ceil(size.width)
    }

    private func drawAttributed(_ s: NSAttributedString, x: CGFloat, cy: CGFloat) {
        let size = s.size()
        s.draw(at: NSPoint(x: x, y: cy - size.height / 2))
    }

    private func drawTime(_ cy: CGFloat, _ b: NSRect) {
        let s = formattedTime()
        let color: NSColor = (skin == .glass || skin == .antigravity) ? secondaryInk : NSColor.labelColor.withAlphaComponent(0.65)
        let a: [NSAttributedString.Key: Any] = [.font: skin.timeFont, .foregroundColor: color]
        let size = (s as NSString).size(withAttributes: a)
        (s as NSString).draw(at: NSPoint(x: b.width - skin.trailingInset - size.width, y: cy - size.height / 2), withAttributes: a)
    }

    /// 带两端余弦羽化包络与微弱静默呼吸基线的声波柱。
    private func drawWaveform(_ ctx: CGContext, _ b: NSRect, startX: CGFloat, cy: CGFloat, now: TimeInterval, ink: NSColor) {
        let step: CGFloat
        let barW: CGFloat
        let minH: CGFloat
        let maxH: CGFloat
        switch skin {
        case .minimal:
            step = 4.0; barW = 1.8; minH = 2.0; maxH = 11.5
        case .glass:
            step = 4.6; barW = 2.4; minH = 2.4; maxH = 18.5
        default:
            step = 4.8; barW = 2.6; minH = 2.6; maxH = 20.0
        }
        let gap: CGFloat = skin == .minimal ? 8 : 10
        let avail = b.width - startX - gap - timerWidth() - skin.trailingInset
        let count = max(0, Int(avail / step))
        guard count > 0 else { return }
        let vals = Array(hist.suffix(count))
        for (i, v) in vals.enumerated() {
            let edgeDist = min(i, count - 1 - i)
            let env: CGFloat = edgeDist < 4 ? (0.32 + 0.68 * sin(CGFloat(edgeDist + 1) / 5.0 * (.pi / 2))) : 1
            let idle: CGFloat = reduceMotion ? 0 : 0.025 * (sin(CGFloat(now) * 3.2 + CGFloat(i) * 0.45) + 1)
            let h = max(minH, (minH + (CGFloat(v) + idle) * maxH) * env)
            let bar = NSRect(x: startX + CGFloat(i) * step, y: cy - h / 2, width: barW, height: h)
            ink.withAlphaComponent((0.34 + CGFloat(v) * 0.62) * env).setFill()
            NSBezierPath(roundedRect: bar, xRadius: barW / 2, yRadius: barW / 2).fill()
        }
    }

    // MARK: - 各皮肤表面与光效

    /// 极简平面：1 物理像素（Retina 0.5pt）精密轮廓线，确保在纯白或纯黑窗口上边界依然利落。
    private func drawMinimalChrome(_ ctx: CGContext, _ b: NSRect) {
        let px = 1 / (window?.backingScaleFactor ?? 2)
        let inset = px / 2
        let rim = NSBezierPath(roundedRect: b.insetBy(dx: inset, dy: inset),
                               xRadius: max(0, skin.radius - inset),
                               yRadius: max(0, skin.radius - inset))
        skin.minimalBorder(dark: darkAppearance).setStroke()
        rim.lineWidth = px
        rim.stroke()
    }

    /// 通透玻璃：顶部柔和内反光 + 上亮下淡方向性菲涅尔光学描边。
    private func drawGlassChrome(_ ctx: CGContext, _ b: NSRect, reduceTransparency: Bool) {
        if !reduceTransparency {
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: b, cornerWidth: skin.radius, cornerHeight: skin.radius, transform: nil))
            ctx.clip()
            let topSheen = darkAppearance ? NSColor(white: 1, alpha: 0.11).cgColor : NSColor(white: 1, alpha: 0.48).cgColor
            let clear = NSColor(white: 1, alpha: 0).cgColor
            if let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [topSheen, clear] as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: b.height * 0.52), options: [])
            }
            ctx.restoreGState()
        }

        // 方向性菲涅尔光学描边（顶亮、中柔、底淡）
        ctx.saveGState()
        let rimRect = b.insetBy(dx: 0.5, dy: 0.5)
        let rimPath = CGPath(roundedRect: rimRect, cornerWidth: max(0, skin.radius - 0.5), cornerHeight: max(0, skin.radius - 0.5), transform: nil)
        ctx.addPath(rimPath.copy(strokingWithWidth: 1, lineCap: .round, lineJoin: .round, miterLimit: 1))
        ctx.clip()
        let rimColors: [CGColor] = darkAppearance
            ? [NSColor(white: 1, alpha: 0.36).cgColor, NSColor(white: 1, alpha: 0.13).cgColor, NSColor(white: 1, alpha: 0.06).cgColor]
            : [NSColor(white: 1, alpha: 0.88).cgColor, NSColor(hex: 0x0F172A, alpha: 0.10).cgColor, NSColor(hex: 0x0F172A, alpha: 0.16).cgColor]
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: rimColors as CFArray, locations: [0, 0.48, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: b.height), options: [])
        }
        ctx.restoreGState()
    }

    /// Antigravity：极淡顶部光泽、居中内缩四色能量光束（唯一音量指示）与轻盈外描边。
    private func drawAntigravityChrome(_ ctx: CGContext, _ b: NSRect) {
        let p = google
        ctx.saveGState()
        let clipPath = CGPath(roundedRect: b, cornerWidth: skin.radius, cornerHeight: skin.radius, transform: nil)
        ctx.addPath(clipPath)
        ctx.clip()

        // 顶部极轻光泽，增强悬浮卡片质感
        let glossTop = darkAppearance ? NSColor(white: 1, alpha: 0.07).cgColor : NSColor(white: 1, alpha: 0.85).cgColor
        let glossEnd = NSColor(white: 1, alpha: 0).cgColor
        if let gloss = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [glossTop, glossEnd] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(gloss, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: 10), options: [])
        }

        // 底部内缩悬浮四色能量光束（远离 14pt 圆角，绝不被边角硬切）
        let barPad = skin.radius + 2
        let maxBarW = max(28, b.width - barPad * 2)
        let nowSec = Date().timeIntervalSinceReferenceDate

        switch mode {
        case .listening, .thinking:
            let ratio: CGFloat
            let barH: CGFloat
            let beamAlpha: CGFloat
            let bloomH: CGFloat
            let bloomAlpha: CGFloat
            if mode == .thinking {
                ratio = reduceMotion ? 0.52 : (0.48 + 0.16 * CGFloat(sin(nowSec * 2.4)))
                barH = 1.8
                beamAlpha = 0.88
                bloomH = 7.0
                bloomAlpha = darkAppearance ? 0.16 : 0.11
            } else {
                let v = CGFloat(level)
                ratio = 0.28 + v * 0.72
                barH = 1.5 + v * 1.1
                beamAlpha = 0.42 + v * 0.56
                bloomH = 4.0 + v * 8.0
                bloomAlpha = darkAppearance ? (0.06 + v * 0.22) : (0.04 + v * 0.15)
            }
            let barW = maxBarW * ratio
            let bx = (b.width - barW) / 2
            let by = b.height - barH - 2.0

            // 1) 极轻底部向上漫反射柔晕，强化声音触感
            let bloomColors = [p.blue.withAlphaComponent(bloomAlpha).cgColor, p.blue.withAlphaComponent(0).cgColor] as CFArray
            if let bloomGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bloomColors, locations: [0, 1]) {
                ctx.saveGState()
                ctx.clip(to: CGRect(x: max(0, bx - 8), y: b.height - bloomH - 3, width: min(b.width, barW + 16), height: bloomH + 3))
                ctx.drawLinearGradient(bloomGrad,
                                       start: CGPoint(x: b.midX, y: b.height),
                                       end: CGPoint(x: b.midX, y: b.height - bloomH - 3),
                                       options: [])
                ctx.restoreGState()
            }

            // 2) 圆润胶囊端点四色光谱光束
            let barRect = CGRect(x: bx, y: by, width: barW, height: barH)
            let barPath = CGPath(roundedRect: barRect, cornerWidth: barH / 2, cornerHeight: barH / 2, transform: nil)
            let phase = reduceMotion ? 0 : CGFloat((nowSec * 0.38).truncatingRemainder(dividingBy: 1))
            let shift = phase * barW
            let colors = [p.blue, p.red, p.yellow, p.green, p.blue, p.red].map {
                $0.withAlphaComponent(beamAlpha).cgColor
            } as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) {
                ctx.saveGState()
                ctx.addPath(barPath)
                ctx.clip()
                ctx.drawLinearGradient(gradient,
                                       start: CGPoint(x: bx - barW + shift, y: barRect.midY),
                                       end: CGPoint(x: bx + barW + shift, y: barRect.midY),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                ctx.restoreGState()
            }

        case .done:
            let barW = max(24, b.width * 0.28)
            let barRect = NSRect(x: (b.width - barW) / 2, y: b.height - 3.6, width: barW, height: 1.6)
            p.green.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: barRect, xRadius: 0.8, yRadius: 0.8).fill()

        case .offline:
            let barW = max(24, b.width * 0.28)
            let barRect = NSRect(x: (b.width - barW) / 2, y: b.height - 3.6, width: barW, height: 1.6)
            p.yellow.withAlphaComponent(0.82).setFill()
            NSBezierPath(roundedRect: barRect, xRadius: 0.8, yRadius: 0.8).fill()

        case .miss, .note:
            break
        }
        ctx.restoreGState()

        // 1pt 柔细外描边
        let rim = NSBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), xRadius: skin.radius - 0.5, yRadius: skin.radius - 0.5)
        p.border.setStroke()
        rim.lineWidth = 1
        rim.stroke()
    }

    /// Antigravity 识别中：四色轨道旋转弧。
    private func drawAntigravitySpinner(_ ctx: CGContext, _ r: NSRect, _ now: Date) {
        let c = CGPoint(x: r.midX, y: r.midY)
        let radius: CGFloat = 6.2
        let baseAngle = reduceMotion ? 0 : CGFloat(now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1) / 1.1) * 2 * .pi
        ctx.saveGState()
        ctx.setLineWidth(1.65)
        ctx.setLineCap(.round)
        for (i, color) in google.spectrum.enumerated() {
            let start = baseAngle + CGFloat(i) * (.pi / 2) + 0.18
            let end = start + (.pi / 2) - 0.40
            ctx.setStrokeColor(color.cgColor)
            ctx.addArc(center: c, radius: radius, startAngle: start, endAngle: end, clockwise: false)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func drawSpinner(_ ctx: CGContext, _ r: NSRect, _ now: Date) {
        let c = CGPoint(x: r.midX, y: r.midY)
        let radius: CGFloat = skin == .minimal ? 5.2 : 6.8
        let lw: CGFloat = skin == .minimal ? 1.5 : 1.9
        ctx.saveGState()
        ctx.setLineWidth(lw)
        ctx.setStrokeColor(textInk.withAlphaComponent(darkAppearance ? 0.20 : 0.16).cgColor)
        ctx.strokeEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
        let a = reduceMotion ? 0 : CGFloat(now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.85) / 0.85) * 2 * .pi
        ctx.setStrokeColor(textInk.cgColor)
        ctx.setLineCap(.round)
        ctx.addArc(center: c, radius: radius, startAngle: a, endAngle: a + .pi * 0.55, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// AI 流光识别中：20° 倾角宽羽化柔光扫过曲面。
    private func drawShimmer(_ ctx: CGContext, _ b: NSRect, _ now: Date) {
        guard !reduceMotion else { return }
        let p = CGFloat(now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.45) / 1.45)
        let w = b.width
        let cx = w * 1.4 - p * w * 1.8
        let peakAlpha: CGFloat = darkAppearance ? 0.09 : 0.36
        let colors = [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: peakAlpha), CGColor(gray: 1, alpha: 0)] as CFArray
        guard let g = CGGradient(colorsSpace: nil, colors: colors, locations: [0, 0.5, 1]) else { return }
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: b, cornerWidth: skin.radius, cornerHeight: skin.radius, transform: nil))
        ctx.clip()
        ctx.drawLinearGradient(g,
                               start: CGPoint(x: cx - w * 0.24, y: 0),
                               end: CGPoint(x: cx + w * 0.24, y: b.height * 0.85),
                               options: [])
        ctx.restoreGState()
    }

    private func drawIntelligenceIdleRim(_ b: NSRect) {
        let rim = NSBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), xRadius: max(0, skin.radius - 0.5), yRadius: max(0, skin.radius - 0.5))
        (darkAppearance ? NSColor(white: 1, alpha: 0.16) : NSColor(hex: 0x0F172A, alpha: 0.10)).setStroke()
        rim.lineWidth = 1
        rim.stroke()
    }

    /// AI 流光：四颗顺时针连续公转的光学色散光斑沿边缘游走（永不折返），音量调制光晕呼吸亮度。
    private func drawListeningGlow(_ ctx: CGContext, _ b: NSRect) {
        let angle = reduceMotion ? 0.4 : CGFloat((Date().timeIntervalSinceReferenceDate * 1.35).truncatingRemainder(dividingBy: .pi * 2))
        let palette: [NSColor] = darkAppearance
            ? [NSColor(hex: 0x60A5FA), NSColor(hex: 0x67E8F9), NSColor(hex: 0xC084FC), NSColor(hex: 0xFB7185)]
            : [NSColor(hex: 0x3B82F6), NSColor(hex: 0x06B6D4), NSColor(hex: 0x9333EA), NSColor(hex: 0xEC4899)]
        let boost = CGFloat(0.76 + level * 0.24)
        let rx = b.width * 0.46
        let ry = b.height * 0.44
        let lobeRadius = max(b.width * 0.56, b.height * 1.15)
        let space = CGColorSpaceCreateDeviceRGB()

        for (width, alpha) in [(CGFloat(7.5), CGFloat(0.10)), (3.2, 0.22), (1.25, 0.78)] {
            ctx.saveGState()
            let rect = b.insetBy(dx: width / 2, dy: width / 2)
            let radius = max(0, skin.radius - width / 2)
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.addPath(path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1))
            ctx.clip()
            ctx.setAlpha(alpha * boost * (darkAppearance ? 1.0 : 0.88))

            // 柔和底光确保整圈连续不断层
            ctx.setFillColor(palette[0].withAlphaComponent(0.28).cgColor)
            ctx.fill(b)

            // 四颗公转光斑平滑混合
            for (i, color) in palette.enumerated() {
                let theta = angle + CGFloat(i) * (.pi / 2)
                let center = CGPoint(x: b.midX + cos(theta) * rx, y: b.midY + sin(theta) * ry)
                let colors = [color.withAlphaComponent(0.95).cgColor, color.withAlphaComponent(0).cgColor] as CFArray
                if let g = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
                    ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: lobeRadius, options: [])
                }
            }
            ctx.restoreGState()
        }
    }

    // MARK: - 实时预览排版

    private func attributed(_ text: String) -> NSAttributedString {
        let ps = NSMutableParagraphStyle()
        ps.minimumLineHeight = skin.lineHeight
        ps.maximumLineHeight = skin.lineHeight
        ps.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [.font: skin.textFont, .foregroundColor: textInk, .paragraphStyle: ps]
        let s = NSMutableAttributedString(string: text, attributes: attributes)
        // 完整文字始终参加排版，尚未显现的字透明，动画期间不会一字一字挤动前文。
        let time = ProcessInfo.processInfo.systemUptime
        if mode == .listening, !reduceMotion {
            for glyph in livePreview.glyphs {
                let opacity = livePreview.opacity(for: glyph, at: time)
                s.addAttribute(.foregroundColor, value: textInk.withAlphaComponent(opacity),
                               range: glyph.range)
            }
        }
        return s
    }

    /// 文字贴着底下那一行往上排，超过三行只露最后三行，上沿渐隐
    private func drawPreview(_ ctx: CGContext, _ b: NSRect) {
        let area = NSRect(x: skin.inset, y: skin.topInset,
                          width: b.width - skin.inset * 2,
                          height: b.height - skin.rowHeight - skin.topInset - skin.previewBottomGap)
        guard area.height > 2, area.width > 40 else { return }
        let str = attributed(preview)
        // 窗口展开期间也用最终文字宽度排版，避免每一帧都重新换行。
        let layoutWidth = skin.expandedWidth - skin.inset * 2
        let full = str.boundingRect(with: NSSize(width: layoutWidth, height: 10_000), options: [.usesLineFragmentOrigin])
        let fullHeight = max(skin.lineHeight, (full.height / skin.lineHeight).rounded() * skin.lineHeight)
        let h = (reduceMotion || previewHeight == 0) ? fullHeight : max(skin.lineHeight, previewHeight)
        let overflow = h > area.height + 1
        ctx.saveGState()
        ctx.clip(to: area)
        if overflow { ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
        let textRect = NSRect(x: area.minX, y: area.maxY - h, width: layoutWidth, height: max(h, fullHeight))
        str.draw(with: textRect, options: [.usesLineFragmentOrigin])
        if overflow {
            // 上沿一行渐隐
            let colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1)] as CFArray
            if let g = CGGradient(colorsSpace: nil, colors: colors, locations: [0, 1]) {
                ctx.setBlendMode(.destinationIn)
                ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: area.minY), end: CGPoint(x: 0, y: area.minY + skin.lineHeight),
                                       options: [.drawsAfterEndLocation])
            }
            ctx.endTransparencyLayer()
        }
        ctx.restoreGState()
    }
}

// MARK: - 光标位置（「跟着光标」用）

enum Caret {
    /// 当前输入框里光标的位置（屏幕坐标，原点左下）；拿不到返回 nil
    static func rect() -> NSRect? {
        let sys = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let el = focused as! AXUIElement
        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &range) == .success,
              let range else { return nil }
        var bounds: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, range, &bounds) == .success,
              let bounds, CFGetTypeID(bounds) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        guard AXValueGetValue(bounds as! AXValue, .cgRect, &r), r.height > 0, r.origin != .zero else { return nil }
        // AX 的坐标原点在主屏左上角
        let h = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: r.minX, y: h - r.maxY, width: max(r.width, 1), height: r.height)
    }
}
