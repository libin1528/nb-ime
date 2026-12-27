import Cocoa

/// 外观页的实景预览舞台：以极淡的桌面色晕衬底，
/// 让「通透玻璃」的磨砂层次与「极简平面」的 1px 轮廓在设置页里就能一眼分辨。
private final class PreviewStageView: NSView {
    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let b = bounds
        UI.wellBG.setFill()
        ctx.saveGState()
        NSBezierPath(roundedRect: b, xRadius: 14, yRadius: 14).addClip()
        b.fill()

        // 1. 克制的柔和桌面环境色晕（用来展示毛玻璃实时模糊与透色）
        let space = CGColorSpaceCreateDeviceRGB()
        let orbs: [(CGPoint, CGFloat, NSColor)] = dark
            ? [
                (CGPoint(x: b.width * 0.24, y: b.height * 0.34), b.width * 0.26, NSColor(hex: 0x3B82F6, alpha: 0.24)),
                (CGPoint(x: b.width * 0.74, y: b.height * 0.38), b.width * 0.24, NSColor(hex: 0xEC4899, alpha: 0.20)),
                (CGPoint(x: b.width * 0.52, y: b.height * 0.66), b.width * 0.24, NSColor(hex: 0x10B981, alpha: 0.16)),
            ]
            : [
                (CGPoint(x: b.width * 0.24, y: b.height * 0.34), b.width * 0.26, NSColor(hex: 0x60A5FA, alpha: 0.22)),
                (CGPoint(x: b.width * 0.74, y: b.height * 0.38), b.width * 0.24, NSColor(hex: 0xF472B6, alpha: 0.18)),
                (CGPoint(x: b.width * 0.52, y: b.height * 0.66), b.width * 0.24, NSColor(hex: 0x34D399, alpha: 0.15)),
            ]

        for (center, radius, color) in orbs {
            let colors = [color.cgColor, color.withAlphaComponent(0).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
                ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
            }
        }

        ctx.restoreGState()
    }
}

private final class PreviewPicker: NSSegmentedControl {
    override func keyDown(with event: NSEvent) {
        let direction: Int
        switch event.specialKey {
        case .leftArrow: direction = -1
        case .rightArrow: direction = 1
        default: super.keyDown(with: event); return
        }
        selectedSegment = min(segmentCount - 1, max(0, selectedSegment + direction))
        sendAction(action, to: target)
    }
}

final class AppearancePane: Pane {
    override var scrollsContent: Bool { true }

    private enum PreviewState: Int, CaseIterable {
        case listening, aiMode, preview, thinking, folded, recovery

        var title: String {
            switch self {
            case .listening: return "收音"
            case .aiMode: return "AI 模式"
            case .preview: return "实时文字"
            case .thinking: return "处理中"
            case .folded: return "收起"
            case .recovery: return "未输入"
            }
        }
    }

    private static let sample = "把新版发给测试小组。"
    private let stage = PreviewStageView()
    private let documentLine = UI.label("", size: 15, weight: .medium, color: .labelColor)
    private let caption = UI.label("", size: 12, color: .secondaryLabelColor)
    private let surface = CapsuleSurface()
    private var previewState = PreviewState.listening
    private var previewTimer: Timer?
    private var previewVisible = false
    private var phase: Float = 0
    private var sizeConstraints: [NSLayoutConstraint] = []

    override func build() {
        let s = Settings.current
        stage.heightAnchor.constraint(equalToConstant: 232).isActive = true
        surface.blurWithinWindow = true
        surface.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(surface)

        documentLine.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(documentLine, positioned: .below, relativeTo: surface)
        caption.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(caption)
        let states = PreviewState.allCases
        let picker = PreviewPicker(labels: states.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
        picker.selectedSegment = 0
        picker.onAction { [weak self, weak picker] _ in
            guard let idx = picker?.selectedSegment else { return }
            guard let self, states.indices.contains(idx) else { return }
            self.previewState = states[idx]
            self.refresh()
        }
        picker.setAccessibilityLabel("听写阶段预览")
        picker.controlSize = .small
        picker.segmentStyle = .texturedRounded
        picker.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(picker)

        NSLayoutConstraint.activate([
            surface.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            surface.centerYAnchor.constraint(equalTo: stage.centerYAnchor, constant: -26),
            documentLine.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 28),
            documentLine.topAnchor.constraint(equalTo: stage.topAnchor, constant: 38),
            caption.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            caption.bottomAnchor.constraint(equalTo: picker.topAnchor, constant: -10),
            picker.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            picker.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -20),
        ])
        add(stage, after: 22)

        let skins = CapsuleSkin.allCases
        let style = UI.segmented(skins.map(\.title), selected: skins.firstIndex(of: s.capsuleSkin) ?? 0) { [weak self] index in
            Settings.current.capsuleSkin = skins[index]
            self?.refresh()
        }
        for (index, skin) in skins.enumerated() { style.setToolTip(skin.detail, forSegment: index) }
        let positionPicker = UI.segmented(["屏幕底部", "跟随光标"], selected: s.hudPosition == "caret" ? 1 : 0) {
            Settings.current.hudPosition = $0 == 1 ? "caret" : "bottom"
        }
        positionPicker.toolTip = "无法定位光标时显示在屏幕底部"
        add(GroupView([
            UI.row("皮肤", nil, style),
            UI.row("位置", nil, positionPicker),
            UI.row("实时文字", "说话时显示识别草稿", UI.toggle(s.streamPreview) { Settings.current.streamPreview = $0 }),
        ]), after: 0)
        style.setAccessibilityLabel("听写皮肤")
        positionPicker.setAccessibilityLabel("提示框位置")

        refresh()
    }

    private func refresh() {
        // 先换材质再排版和采样。减少动态效果时，第一帧就是整个预览。
        let skin = Settings.current.capsuleSkin
        if surface.skin != skin { surface.skin = skin }
        let content = surface.content
        content.isAIMode = previewState == .aiMode
        surface.isHidden = previewState == .folded
        documentLine.stringValue = Self.sample
        documentLine.isHidden = previewState != .folded
        switch previewState {
        case .folded:
            caption.stringValue = "输入后自动收起"
        case .listening, .aiMode, .preview:
            switch previewState {
            case .aiMode: caption.stringValue = "双击听写键，第二次按住说出要求"
            case .preview: caption.stringValue = "说话时显示识别草稿"
            default: caption.stringValue = "按住听写键说话"
            }
            content.reset(to: .listening)
            for i in 0..<32 {
                content.target = Float(0.2 + 0.62 * abs(sin(Double(i) * 0.42) * cos(Double(i) * 0.19)))
                content.tick()
            }
            if previewState == .preview {
                content.setPreview(Self.sample)
                content.freeze()
            }
        case .thinking:
            caption.stringValue = "松开后整理文字"
            content.reset(to: .thinking)
            content.setPreview(Self.sample)
            content.freeze()
            content.tick(dt: 0.2)
        case .recovery:
            caption.stringValue = "可从菜单栏找回原句"
            content.reset(to: Capsule.Mode.pasteNotice(.unsupported))
        }

        surface.applyCardShadow()
        NSLayoutConstraint.deactivate(sizeConstraints)
        let size = surface.content.desiredSize()
        sizeConstraints = [
            surface.widthAnchor.constraint(equalToConstant: size.width),
            surface.heightAnchor.constraint(equalToConstant: size.height),
        ]
        NSLayoutConstraint.activate(sizeConstraints)
        surface.content.needsDisplay = true
        updatePreviewTimer()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        previewVisible = true
        refresh()
    }

    private func updatePreviewTimer() {
        guard previewVisible, !surface.isHidden, previewState != .recovery else {
            previewTimer?.invalidate()
            previewTimer = nil
            return
        }
        guard previewTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            if self.previewState != .thinking {
                self.phase += 0.14
                self.surface.content.target = 0.18 + (sin(self.phase) * cos(self.phase * 0.45) + 1) * 0.34
            }
            self.surface.content.tick(dt: 1.0 / 30)
        }
        RunLoop.main.add(timer, forMode: .common)
        previewTimer = timer
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        previewVisible = false
        updatePreviewTimer()
    }

    deinit { previewTimer?.invalidate() }
}
