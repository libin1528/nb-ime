import Cocoa

/// 外观页的实景预览舞台：以极淡的桌面色晕与文档占位线条衬底，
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

        // 2. 极轻的模拟背景文本条，检验浮窗覆盖在文字上方时的对比度与边界
        let lineColor = dark ? NSColor(white: 1, alpha: 0.055) : NSColor(hex: 0x0F172A, alpha: 0.055)
        lineColor.setFill()
        let widths: [CGFloat] = [0.68, 0.52, 0.76, 0.44, 0.62]
        let startX: CGFloat = 28
        let maxW = max(0, b.width - startX * 2)
        for (i, ratio) in widths.enumerated() {
            let y: CGFloat = 24 + CGFloat(i) * 24
            let rect = NSRect(x: startX, y: y, width: maxW * ratio, height: 6)
            NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()
        }
    }
}

final class AppearancePane: Pane {
    override var scrollsContent: Bool { true }

    private enum PreviewState: Int, CaseIterable {
        case preview, listening, thinking, done, idle

        var title: String {
            switch self {
            case .preview: return "实时预览"
            case .listening: return "收音"
            case .thinking: return "识别中"
            case .done: return "已输入"
            case .idle: return "待机"
            }
        }
    }

    private let surface = CapsuleSurface()
    private let descriptionLabel = UI.label("", size: 12, color: .secondaryLabelColor)
    private var statePicker: NSSegmentedControl?
    private var hudPositionControl: NSSegmentedControl?
    private var hudPositionDetail: NSTextField?
    private var previewState = PreviewState.listening
    private var previewTimer: Timer?
    private var phase: Float = 0
    private var sizeConstraints: [NSLayoutConstraint] = []

    override func build() {
        let s = Settings.current
        add(UI.sectionTitle("胶囊皮肤"), after: 6)
        let skins = CapsuleSkin.allCases
        let selected = skins.firstIndex(of: s.capsuleSkin) ?? 0
        add(UI.segmented(skins.map(\.title), selected: selected) { [weak self] index in
            Settings.current.capsuleSkin = skins[index]
            self?.syncStatePicker()
            self?.applyPreviewState()
            self?.refresh()
        }, full: false, after: 8)
        add(descriptionLabel, after: 14)

        let stage = PreviewStageView()
        stage.heightAnchor.constraint(equalToConstant: 196).isActive = true
        surface.blurWithinWindow = true
        surface.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(surface)

        previewState = s.capsuleSkin.isPersistentCompanion ? .listening : .preview
        let picker = UI.segmented(["实时预览", "收音", "识别中", "已输入"], selected: 0) { [weak self] idx in
            guard let self else { return }
            let states = self.availablePreviewStates()
            guard idx >= 0 && idx < states.count else { return }
            self.previewState = states[idx]
            self.applyPreviewState()
            self.refresh()
        }
        picker.controlSize = .small
        picker.translatesAutoresizingMaskIntoConstraints = false
        statePicker = picker
        stage.addSubview(picker)

        NSLayoutConstraint.activate([
            surface.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            surface.centerYAnchor.constraint(equalTo: stage.centerYAnchor, constant: -14),
            picker.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            picker.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -12),
        ])
        add(GroupView([stage], fill: UI.wellBG), after: 18)

        add(UI.sectionTitle("显示方式"), after: 8)
        let posSeg = UI.segmented(["屏幕底部", "跟着光标"], selected: s.hudPosition == "caret" ? 1 : 0) {
            Settings.current.hudPosition = $0 == 1 ? "caret" : "bottom"
        }
        hudPositionControl = posSeg
        let posRow = UI.row("提示框位置", "「跟着光标」在无法获取光标的应用中退回屏幕底部", posSeg, detailWidth: 270)
        hudPositionDetail = ((posRow as? NSStackView)?.arrangedSubviews.first as? NSStackView)?.arrangedSubviews.last as? NSTextField
        add(GroupView([
            posRow,
            UI.row("说话时显示实时预览", "关闭后只显示收音状态，画面更安静",
                   UI.toggle(s.streamPreview) { Settings.current.streamPreview = $0 }),
        ]), after: 0)

        syncStatePicker()
        applyPreviewState()
        refresh()
    }

    private func availablePreviewStates() -> [PreviewState] {
        Settings.current.capsuleSkin.isPersistentCompanion
            ? [.idle, .listening, .preview, .thinking, .done]
            : [.preview, .listening, .thinking, .done]
    }

    private func syncStatePicker() {
        guard let picker = statePicker else { return }
        let states = availablePreviewStates()
        if !states.contains(previewState) {
            previewState = states.first ?? .preview
        }
        picker.segmentCount = states.count
        for (i, st) in states.enumerated() {
            picker.setLabel(st.title, forSegment: i)
            picker.setWidth(0, forSegment: i)
        }
        picker.selectedSegment = states.firstIndex(of: previewState) ?? 0
    }

    private func applyPreviewState() {
        let content = surface.content
        content.reset()
        switch previewState {
        case .idle:
            content.mode = .idle
            content.ghostState.idleElapsed = 0
            content.ghostState.opacity = content.ghostState.targetOpacity(for: .idle)
        case .preview:
            content.mode = .listening
            content.ghostState.opacity = 1.0
            for i in 0..<32 {
                content.target = Float(0.18 + 0.58 * abs(sin(Double(i) * 0.42) * cos(Double(i) * 0.17)))
                content.tick()
            }
            content.setPreview("让想法自然流淌，\n把声音变成文字。")
            content.freeze()
        case .listening:
            content.mode = .listening
            content.ghostState.opacity = 1.0
            for i in 0..<32 {
                content.target = Float(0.2 + 0.65 * abs(sin(Double(i) * 0.42) * cos(Double(i) * 0.19)))
                content.tick()
            }
        case .thinking:
            content.mode = .thinking
            content.ghostState.opacity = 1.0
            content.freeze()
        case .done:
            content.mode = .done(18)
            content.ghostState.opacity = 1.0
            content.ghostState.triggerDone()
        }
    }

    private func refresh() {
        let skin = Settings.current.capsuleSkin
        surface.skin = skin
        surface.content.ghostOnRight = skin.isPersistentCompanion
        descriptionLabel.stringValue = skin.detail
        hudPositionControl?.isEnabled = !skin.isPersistentCompanion
        hudPositionDetail?.stringValue = skin.isPersistentCompanion
            ? "待机半透明常驻角落，说话时自动飞到光标旁，输完掠过文字后飞回；左键可拖动老家位置"
            : "「跟着光标」在无法获取光标的应用中退回屏幕底部"
        surface.wantsLayer = true
        if skin.hasPanelShadow {
            surface.shadow = NSShadow()
            surface.layer?.shadowColor = NSColor.black.cgColor
            surface.layer?.shadowOpacity = skin == .glass ? 0.14 : 0.18
            surface.layer?.shadowRadius = skin == .intelligence ? 14 : 12
            surface.layer?.shadowOffset = CGSize(width: 0, height: -4)
        } else {
            surface.shadow = nil
            surface.layer?.shadowOpacity = 0
        }
        NSLayoutConstraint.deactivate(sizeConstraints)
        let size = surface.content.desiredSize()
        sizeConstraints = [
            surface.widthAnchor.constraint(equalToConstant: size.width),
            surface.heightAnchor.constraint(equalToConstant: size.height),
        ]
        NSLayoutConstraint.activate(sizeConstraints)
        surface.content.needsDisplay = true
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
        previewTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.phase += 0.14
            self.surface.content.target = 0.18 + (sin(self.phase) * cos(self.phase * 0.45) + 1) * 0.34
            self.surface.content.tick(dt: 1.0 / 30)
        }
        RunLoop.main.add(timer, forMode: .common)
        previewTimer = timer
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        previewTimer?.invalidate()
        previewTimer = nil
    }

    deinit { previewTimer?.invalidate() }
}
