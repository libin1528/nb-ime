// 录音提示 A：屏幕底部的胶囊。跟音量跳的波形（或光晕）、计时、没听到声音、识别中、已输入、没听清、连不上。
// 开了流式预览时，第一段文字回来后胶囊向上展开成一块，实时显示文字（design/mockup.html 2.1 节）。
// 皮肤：光影琴谱、Antigravity（精简卡片 + 全幅拱形光晕）、AI 流光（Liquid Glass + 轨道光场）、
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

        static func pasteNotice(_ status: PasteStatus) -> Mode? {
            switch status {
            case .waitingForFocus: return .note("text.cursor", "正在确认输入位置…")
            case .queued, .syncing, .posted, .observed: return nil
            case .targetChanged: return .note("exclamationmark.triangle", "未输入 · 菜单栏可找回")
            case .clipboardChanged: return .note("doc.on.clipboard", "剪贴板已更新 · 菜单栏可复制")
            case .unsupported: return .note("doc.on.clipboard", "未自动输入 · 从菜单栏复制本句")
            case .failed: return .note("exclamationmark.triangle", "无法自动粘贴 · 菜单栏可复制")
            case .clipboardRestoreFailed: return .note("doc.on.clipboard", "已输入 · 原剪贴板未能恢复")
            }
        }
    }

    private let panel: NSPanel
    private let surface = CapsuleSurface()
    private final class ShadowHost: NSView {
        static let margin: CGFloat = 32
        override func layout() {
            super.layout()
            let x = min(Self.margin, bounds.width / 2)
            let y = min(Self.margin, bounds.height / 2)
            subviews.first?.frame = bounds.insetBy(dx: x, dy: y)
        }
    }
    private let shadowHost = ShadowHost()
    private var shadowMargin: CGFloat { panel.contentView === shadowHost ? ShadowHost.margin : 0 }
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

    // 系统非矩形窗口阴影会附加深色轮廓。给预览同款投影留出透明空间，
    // 只在鼠标穿透时使用，避免扩大切换麦克风提示的命中范围。
    private func syncShadow() {
        let custom = (surface.skin == .antigravity || surface.skin == .staff) && !view.hasSwitchButton && !hasEditChoices
        panel.hasShadow = surface.skin.hasPanelShadow && !custom
        guard custom != (panel.contentView === shadowHost) else { return }
        if custom {
            panel.contentView = shadowHost
            shadowHost.wantsLayer = true
            shadowHost.addSubview(surface)
            surface.autoresizingMask = []
            shadowHost.needsLayout = true
            surface.applyCardShadow()
        } else {
            surface.removeFromSuperview()
            surface.clearCardShadow()
            surface.autoresizingMask = [.width, .height]
            panel.contentView = surface
        }
    }

    private func syncPanelMouseEvents() {
        syncShadow()
        panel.ignoresMouseEvents = !view.hasSwitchButton && !hasEditChoices
    }

    private func applySkin() {
        let skin = Settings.current.capsuleSkin
        guard surface.skin != skin else { return }
        surface.skin = skin
        syncPanelMouseEvents()
        if visible { resize(animated: true) }
    }

    // MARK: 对外

    func showListening(editing: Bool = false, aiMode: Bool = false) {
        view.isEditingSelection = editing
        view.isAIMode = aiMode || editing
        clearAction()
        hideWork?.cancel()
        view.reset()
        view.mode = .listening
        syncPanelMouseEvents()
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

    func showThinking(editing: Bool = false, aiMode: Bool = false) {
        view.isEditingSelection = editing
        view.isAIMode = aiMode || editing
        clearAction()
        view.mode = .thinking
        view.freeze()
        syncPanelMouseEvents()
        resize(animated: true)
        present()
    }

    func updatePasteFeedback(_ status: PasteStatus, isCurrent: Bool, canShowNotice: Bool = true) {
        guard isCurrent else { return }
        // 发键不等于落字。仅在宿主确认后使用正在淡出的原窗口，不重开面板。
        if status == .observed, !visible, panel.isVisible, view.mode == .thinking {
            view.markDelivered()
        } else if status == .posted || (!canShowNotice && status.needsRecovery) {
            if view.mode == .thinking || view.mode == Mode.pasteNotice(.waitingForFocus) { hide() }
        } else if canShowNotice, let notice = Mode.pasteNotice(status) {
            show(notice, for: status == .waitingForFocus ? AppController.focusWait + 0.5 : 3)
        }
    }

    func show(_ mode: Mode, for seconds: Double?, switchMicrophone: (() -> Void)? = nil) {
        clearAction()
        if let switchMicrophone {
            view.offerMicrophoneSwitch(switchMicrophone)
        }
        view.mode = mode
        view.clearPreview()
        syncPanelMouseEvents()

        if !visible { place() }
        resize(animated: visible)
        present()

        hideWork?.cancel()
        guard let seconds else { return }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func hideThinkingIfNeeded() {
        guard visible, view.mode == .thinking, !hasEditChoices else { return }
        hide()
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

    var hasEditChoices: Bool { view.editChoices != nil }
    var isShowingProposal: Bool {
        guard visible, panel.isVisible, case .proposal? = view.editChoices?.state else { return false }
        return true
    }

    enum EditState: Equatable {
        case listening, processing, review
        case proposal(detail: String)
    }

    // 复用收音时的非激活面板，避免另开窗口改变宿主选区。
    func showEditChoices(prompt: String, labels: [String], document: NSAttributedString? = nil,
                         state: EditState = .listening, pick: ((Int?) -> Void)? = nil) {
        clearAction()
        view.clearPreview()
        let choices = EditChoices(prompt: prompt, labels: labels, width: max(320, view.skin.expandedWidth),
                                  document: document, state: state)
        if let pick {
            choices.pick = { [weak self, weak choices] index in
                guard let self, let choices, self.view.editChoices === choices else { return }
                choices.pick = nil
                pick(index)
            }
        }
        view.editChoices = choices
        view.addSubview(choices)
        syncPanelMouseEvents()
        if !visible { place() }
        resize(animated: false)
        present()
    }

    func setEditTranscript(_ text: String) {
        view.editChoices?.detailField?.stringValue = String(text.suffix(80))
    }

    func hitsEditChoices(at point: NSPoint) -> Bool {
        visible && hasEditChoices && !panel.ignoresMouseEvents && panel.frame.contains(point)
            && NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == panel.windowNumber
    }

    func hitsMicrophoneButton(at screenPoint: NSPoint) -> Bool {
        guard visible, !panel.ignoresMouseEvents,
              NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == panel.windowNumber else { return false }
        return view.hitsMicrophoneButton(at: view.convert(panel.convertPoint(fromScreen: screenPoint), from: nil))
    }

    private func clearAction() {
        view.editChoices?.pick = nil
        view.editChoices?.removeFromSuperview()
        view.editChoices = nil
        view.removeMicrophoneSwitch()
        syncPanelMouseEvents()
    }

    /// 静音后恢复收音，接着显示同一次按住的计时。
    func resumeListening() {
        clearAction()
        view.mode = .listening
        syncPanelMouseEvents()
        resize(animated: true)
        present()
    }

    // MARK: 位置与大小

    /// 显示在屏幕底部正中，或跟随当前光标。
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
        cardFrame(for: size).insetBy(dx: -shadowMargin, dy: -shadowMargin)
    }

    private func cardFrame(for size: NSSize) -> NSRect {
        guard let f = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            return NSRect(origin: .zero, size: size)
        }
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
        // 旧的收起动画还在飞时，目标可能碰巧等于窗口当前大小，候选仍须替换旧动画。
        guard target != panel.frame || hasEditChoices else { return }
        if animated && visible && !reduceMotion {
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.24
                c.timingFunction = Self.easeOutExpo
                panel.animator().setFrame(target, display: true)
            } completionHandler: { [weak self] in self?.panel.invalidateShadow() }
        } else if visible && (shadowMargin > 0 || hasEditChoices) && !reduceMotion {
            // 收音或打开候选时可能打断上一轮的尺寸动画，替换旧动画，防止其回写旧尺寸。
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                panel.animator().setFrame(target, display: true)
            }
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
                c.duration = reduceMotion ? 0.10 : 0.16
                c.timingFunction = Self.easeOutExpo
                panel.animator().setFrame(target, display: true)
                panel.animator().alphaValue = 1
            } completionHandler: { [weak self] in self?.panel.invalidateShadow() }
        }
        ensureTimer()
    }

    private func ensureTimer() {
        guard timer == nil else { return }
        let interval = 1.0 / 60
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            if let choices = self.view.editChoices {
                // 等旧的入场和尺寸动画结束并校准；收音与处理态保持 60fps 驱动底部雪青 AI 琴谱，静止等待确认时停表省电。
                let target = self.frame(for: self.targetSize)
                if self.panel.frame != target { self.panel.setFrame(target, display: true) }
                if choices.animatesStaff {
                    choices.tickStaff(target: self.view.target, dt: interval, reduceMotion: self.reduceMotion)
                } else if ProcessInfo.processInfo.systemUptime - choices.opened > 0.4 {
                    self.timer?.invalidate()
                    self.timer = nil
                }
                return
            }
            // 静态提示只需要完成入场淡入。下一次收音由 present() 重新启表。
            if self.view.isStaticNotice {
                self.view.needsDisplay = true
                self.timer?.invalidate()
                self.timer = nil
                return
            }
            self.view.tick(dt: interval)
            // 预览换行和静音提示出现时，窗口大小一起平滑变化。
            if self.view.desiredSize() != self.targetSize { self.resize(animated: true) }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 临界阻尼平滑减速：展开、换行稳健跟手，不做多余回弹。
    private static let easeOutExpo = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
    /// 干脆利落的退场曲线。
    private static let easeInQuick = CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1)
}

// MARK: - 胶囊里面画的东西

private class CapsuleButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// 选项可能是很长的整段替换文字。保留全文和换行，滚动列表时始终可取消。
// 视觉完全归入雪青色 AI 家族：矢量四芒星 + 实时雪青物理琴谱 + 完整保留改写交互逻辑。
fileprivate final class EditChoices: NSView {
    let opened = ProcessInfo.processInfo.systemUptime
    let state: Capsule.EditState
    var animatesStaff: Bool { staffView != nil && (state == .listening || state == .processing) }
    var pick: ((Int?) -> Void)?
    override var isFlipped: Bool { true }
    private final class List: NSView { override var isFlipped: Bool { true } }

    /// 雪青色矢量四芒星图标视图（与 AI 胶囊及移动端 100% 同源）
    private final class StarBadgeView: NSView {
        override var isFlipped: Bool { true }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let r = CGRect(x: bounds.midX - 7, y: bounds.midY - 7, width: 14, height: 14)
            VoiceStaff.drawFourPointStar(in: ctx, rect: r, color: VoiceStaff.accentColor(ai: true, dark: dark))
        }
    }

    /// 内嵌雪青色物理琴谱条（收音振波 / 松手扫光）
    private final class MiniStaffView: NSView {
        var staff = VoiceStaff()
        var isListening = true
        var isProcessing = false
        override var isFlipped: Bool { true }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
        func tick(target: Float, dt: TimeInterval, reduceMotion: Bool) {
            staff.tick(target: target, dt: dt, listening: isListening, thinking: isProcessing, reduceMotion: reduceMotion)
            needsDisplay = true
        }
        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            staff.draw(in: ctx, rect: bounds, ai: true, dark: dark, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
    }

    private final class Row: CapsuleButton {
        override var isFlipped: Bool { true }
        var number = 0
        private var hover = false { didSet { needsDisplay = true } }
        private var text: NSAttributedString {
            // 不改按钮的原始标题，保留完整的辅助功能描述。
            let prefix = "第\(number)处  "
            let located = title.hasPrefix(prefix)
            let label = located ? String(title.dropFirst(prefix.count)) : title
            let value = NSMutableAttributedString(string: label, attributes: [
                .font: NSFont.systemFont(ofSize: 14), .foregroundColor: UI.titleInk
            ])
            if located, let start = label.firstIndex(of: "【"), let end = label[start...].firstIndex(of: "】") {
                let span = NSRange(start...end, in: label)
                let word = String(label[label.index(after: start)..<end])
                value.replaceCharacters(in: span, with: NSAttributedString(string: word, attributes: [
                    .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: SelectionPreview.accent
                ]))
            }
            return value
        }
        func height(width: CGFloat) -> CGFloat {
            let size = NSSize(width: width - 44, height: .greatestFiniteMagnitude)
            return ceil(text.boundingRect(with: size, options: [.usesLineFragmentOrigin]).height) + 16
        }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with event: NSEvent) { hover = true }
        override func mouseExited(with event: NSEvent) { hover = false }
        override func draw(_ dirty: NSRect) {
            if hover || isHighlighted {
                SelectionPreview.accent.withAlphaComponent(0.11).setFill()
                NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9).fill()
            }
            let numberBox = NSRect(x: 8, y: 8, width: 18, height: 18)
            SelectionPreview.accent.withAlphaComponent(0.10).setFill()
            NSBezierPath(roundedRect: numberBox, xRadius: 5, yRadius: 5).fill()
            let digit = NSAttributedString(string: String(number), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: SelectionPreview.accent
            ])
            digit.draw(at: NSPoint(x: floor(numberBox.midX - digit.size().width / 2), y: 10))
            text.draw(with: NSRect(x: 35, y: 8, width: bounds.width - 44, height: bounds.height - 16),
                      options: [.usesLineFragmentOrigin])
        }
    }

    private(set) var detailField: NSTextField?
    private var staffView: MiniStaffView?

    func tickStaff(target: Float, dt: TimeInterval, reduceMotion: Bool) {
        staffView?.tick(target: target, dt: dt, reduceMotion: reduceMotion)
    }

    init(prompt: String, labels: [String], width: CGFloat, document: NSAttributedString?, state: Capsule.EditState) {
        self.state = state
        super.init(frame: .zero)
        let inset: CGFloat = 18
        if let document {
            let body = UI.wrapping("", size: 15.5, color: UI.titleInk, width: width - inset * 2)
            body.attributedStringValue = document
            let height = ceil(body.intrinsicContentSize.height) + 3
            body.frame = NSRect(x: 0, y: 0, width: body.preferredMaxLayoutWidth, height: height)
            let scroll = NSScrollView(frame: NSRect(x: inset, y: 16, width: body.frame.width, height: min(230, height)))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.documentView = body
            scroll.contentView.scroll(to: NSPoint(x: 0, y: body.isFlipped ? 0 : max(0, height - 230)))
            addSubview(scroll)
            var footerY = scroll.frame.maxY + 8

            if state == .review, !prompt.isEmpty {
                let note = UI.wrapping(prompt, width: body.frame.width)
                note.maximumNumberOfLines = 2
                note.lineBreakMode = .byTruncatingTail
                note.toolTip = prompt
                note.frame = NSRect(x: inset, y: footerY, width: body.frame.width, height: ceil(note.intrinsicContentSize.height))
                addSubview(note)
                footerY = note.frame.maxY + 6
            }

            // 极淡分隔发丝，将正文与底部 AI 状态条柔和分层
            let sep = NSBox(frame: NSRect(x: inset, y: footerY, width: body.frame.width, height: 1))
            sep.boxType = .separator
            sep.alphaValue = 0.5
            addSubview(sep)
            footerY += 7

            // 左侧统一雪青矢量四芒星
            let star = StarBadgeView(frame: NSRect(x: inset, y: footerY + 4, width: 18, height: 18))
            addSubview(star)

            var detailX = inset + 24
            if state == .listening || state == .processing {
                let miniStaff = MiniStaffView(frame: NSRect(x: detailX, y: footerY + 1, width: 86, height: 24))
                miniStaff.isListening = (state == .listening)
                miniStaff.isProcessing = (state == .processing)
                miniStaff.tick(target: 0.2, dt: 1.0 / 60, reduceMotion: false)
                addSubview(miniStaff)
                staffView = miniStaff
                detailX += 94
            }

            let detail = UI.label(prompt, size: 12.5, weight: .medium,
                                  color: state == .processing ? UI.mutedInk : SelectionPreview.accent)
            detail.lineBreakMode = .byTruncatingHead
            if state == .review {
                let hint = NSMutableAttributedString(string: "短按或回车确认", attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: SelectionPreview.accent
                ])
                hint.append(NSAttributedString(string: "   ·   长按继续改", attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: UI.mutedInk
                ]))
                detail.attributedStringValue = hint
                detail.setAccessibilityHelp("短按听写键或按回车确认，长按继续修改，D 切换对照，Esc 取消")
            }
            detail.sizeToFit()
            detail.frame = NSRect(x: detailX, y: footerY + floor((26 - detail.frame.height) / 2),
                                  width: max(40, width - inset - detailX), height: detail.frame.height)
            if state == .listening { detailField = detail }
            addSubview(detail)
            setFrameSize(NSSize(width: width, height: footerY + 34))
        } else {
            let star = StarBadgeView(frame: NSRect(x: inset, y: 12, width: 18, height: 18))
            addSubview(star)
            let closeX = width - 38
            let cancel = CapsuleButton(title: "取消", target: nil, action: nil)
            cancel.refusesFirstResponder = true
            cancel.isBordered = false
            cancel.imagePosition = .imageOnly
            cancel.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "取消")?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            cancel.contentTintColor = UI.mutedInk
            cancel.frame = NSRect(x: closeX, y: 9, width: 26, height: 26)
            cancel.toolTip = "取消（Esc）"
            cancel.onAction { [weak self] _ in self?.pick?(nil) }
            addSubview(cancel)
            let title = UI.wrapping(prompt, size: 13, color: SelectionPreview.accent, width: closeX - (inset + 24) - 6)
            title.font = .systemFont(ofSize: 13, weight: .semibold)
            title.frame = NSRect(x: inset + 24, y: 13, width: title.preferredMaxLayoutWidth, height: ceil(title.intrinsicContentSize.height))
            addSubview(title)
            // 提案正文独立滚动，长记忆也不会把确认和取消推到屏幕外。
            var listTop = title.frame.maxY + 8
            let hintText: String
            if case .proposal(let detail) = state {
                let body = UI.wrapping(detail, size: 14, color: UI.titleInk, width: width - inset * 2)
                let height = ceil(body.intrinsicContentSize.height) + 3
                body.frame = NSRect(x: 0, y: 0, width: body.preferredMaxLayoutWidth, height: height)
                let scroll = NSScrollView(frame: NSRect(x: inset, y: listTop, width: body.frame.width, height: min(160, height)))
                scroll.drawsBackground = false
                scroll.hasVerticalScroller = true
                scroll.autohidesScrollers = true
                scroll.scrollerStyle = .overlay
                scroll.documentView = body
                scroll.contentView.scroll(to: NSPoint(x: 0, y: body.isFlipped ? 0 : max(0, height - 160)))
                addSubview(scroll)
                listTop = scroll.frame.maxY + 6
                hintText = "回车确认 · Esc 取消"
            } else {
                hintText = "按数字键或长按说序号 · Esc 取消"
            }
            let list = List()
            let rowWidth = width - 24
            var y: CGFloat = 0
            for (index, label) in labels.enumerated() {
                let row = Row(title: label, target: nil, action: nil)
                row.number = index + 1
                row.refusesFirstResponder = true
                row.frame = NSRect(x: 0, y: y, width: rowWidth, height: row.height(width: rowWidth))
                row.onAction { [weak self] _ in self?.pick?(index) }
                list.addSubview(row)
                y = row.frame.maxY + 2
            }
            list.frame = NSRect(x: 0, y: 0, width: rowWidth, height: y - 2)
            let scroll = NSScrollView(frame: NSRect(x: 12, y: listTop, width: rowWidth, height: min(320, list.frame.height)))
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            scroll.documentView = list
            addSubview(scroll)
            let hint = UI.label(hintText, size: 12, color: UI.mutedInk)
            hint.sizeToFit()
            hint.setFrameOrigin(NSPoint(x: inset, y: scroll.frame.maxY + 6))
            addSubview(hint)
            setFrameSize(NSSize(width: width, height: hint.frame.maxY + 13))
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class CapsuleView: NSView {
    var mode = Capsule.Mode.listening {
        didSet {
            if oldValue != mode {
                delivered = false
                fromListening = oldValue == .listening && mode == .thinking
                if mode == .thinking {
                    if oldValue != .listening { halo = .resting }
                } else {
                    halo = AntigravityHalo()
                }
                modeChangedAt = ProcessInfo.processInfo.systemUptime
            }
            needsDisplay = true
        }
    }
    // 静候态平滑系数：按住暂未收到声音时温和过渡（纯图形呼吸表达，不再弹出文字催促）
    var target: Float = 0 {
        didSet {
            if target > 0.025 {
                heard = true
                quietElapsed = 0
            }
        }
    }
    private var halo = AntigravityHalo()
    private var staff = VoiceStaff()
    private var level: Float = 0
    private var hist = [Float](repeating: 0, count: 80)
    private var frame_ = 0
    private var start = Date()
    private var frozen: TimeInterval?
    private var heard = false
    private var quietElapsed: TimeInterval = 0
    private var stillness: CGFloat = 0
    private var preview = "" {
        didSet { if oldValue != preview { measuredPreviewHeight = nil } }
    }
    // 文字透明度和音量会逐帧变化，断行只由正文和皮肤决定。
    private var measuredPreviewHeight: CGFloat?
    private var livePreview = LivePreview()
    private var previewHeight: CGFloat = 0
    private var modeChangedAt: TimeInterval = 0
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var skin = CapsuleSkin.staff {
        didSet {
            if oldValue != skin { halo = mode == .thinking ? .resting : AntigravityHalo() }
            previewHeight = 0
            measuredPreviewHeight = nil
            needsDisplay = true
        }
    }
    var isEditingSelection = false {
        didSet { updateLabels() }
    }
    var isAIMode = false {
        didSet { updateLabels(); needsDisplay = true }
    }
    private func updateLabels() {
        if isEditingSelection {
            listeningLabel = "说指令"
        } else if isAIMode {
            listeningLabel = "AI"
        } else {
            listeningLabel = "正在听"
        }
    }
    var thinkingLabel: String { isEditingSelection ? "编辑中" : (isAIMode ? "AI 处理中" : "整理中") }
    private var fromListening = false
    private(set) var delivered = false

    func markDelivered() {
        guard mode == .thinking else { return }
        delivered = true
        needsDisplay = true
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
        if skin == .staff || skin == .antigravity { return google.ink }
        return .labelColor
    }
    private var secondaryInk: NSColor {
        if skin == .glass { return skin.glassSecondaryInk(dark: darkAppearance) }
        if skin == .staff || skin == .antigravity { return google.secondaryInk }
        return .secondaryLabelColor
    }

    static let maxLines = 3
    static let red = NSColor(hex: 0xff453a)

    override var isFlipped: Bool { true }

    private var switchButton: NSButton?
    fileprivate var editChoices: EditChoices? { didSet { needsDisplay = true } }
    var hasSwitchButton: Bool { switchButton != nil }

    func offerMicrophoneSwitch(_ action: @escaping () -> Void) {
        removeMicrophoneSwitch()
        let button = CapsuleButton(title: "切到内建麦克风", target: nil, action: nil)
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

    override func hitTest(_ point: NSPoint) -> NSView? {
        if editChoices != nil { return super.hitTest(point) }
        let local = superview.map { convert(point, from: $0) } ?? point
        if let button = switchButton, button.frame.contains(local) {
            return button
        }
        return super.hitTest(point)
    }

    override func layout() {
        super.layout()
        if let button = switchButton {
            button.setFrameOrigin(NSPoint(x: bounds.maxX - skin.trailingInset - button.frame.width,
                                          y: (bounds.height - button.frame.height) / 2))
        }
    }

    func reset(to mode: Capsule.Mode? = nil) {
        if let mode { self.mode = mode }
        start = Date()
        frame_ = 0
        heard = false
        quietElapsed = 0
        stillness = 0
        frozen = nil
        halo = self.mode == .thinking ? .resting : AntigravityHalo()
        staff.reset()
        level = 0
        target = 0
        hist = hist.map { _ in 0 }
        delivered = false
        fromListening = false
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
        if previewHeight == 0 { previewHeight = textHeight() }
        needsDisplay = true
    }

    private func previewLayoutWidth() -> CGFloat {
        return skin.expandedWidth - skin.inset * 2
    }

    var expanded: Bool { !preview.isEmpty && (mode == .listening || mode == .thinking) }
    private var elapsed: TimeInterval { frozen ?? Date().timeIntervalSince(start) }

    func tick(dt: TimeInterval = 1.0 / 60) {
        // 快攻慢放非对称平滑：开口瞬间跟手抬起，音节回落柔和带阻尼。
        let coeff: Float = target > level ? 0.56 : 0.18
        level += (target - level) * coeff
        if mode == .listening {
            if target > 0.025 {
                quietElapsed = 0
            } else {
                quietElapsed += dt
            }
            let waitThreshold: TimeInterval = heard ? 3.2 : 1.4
            let wantStill = quietElapsed >= waitThreshold
            if reduceMotion {
                stillness = wantStill ? 1 : 0
            } else {
                let tau = wantStill ? 0.85 : 0.06
                stillness += ((wantStill ? 1 : 0) - stillness) * CGFloat(1 - exp(-dt / tau))
            }
        } else {
            quietElapsed = 0
            stillness = 0
        }
        if skin == .staff && (mode == .listening || mode == .thinking) {
            staff.tick(target: target, dt: dt, listening: mode == .listening, thinking: mode == .thinking, reduceMotion: reduceMotion)
        } else if skin == .antigravity && mode == .listening {
            halo.tick(target: target, dt: dt)
        } else if skin == .antigravity && mode == .thinking {
            halo.settle(dt: dt, reduceMotion: reduceMotion)
        }
        if !preview.isEmpty {
            let height = textHeight()
            previewHeight = (reduceMotion || previewHeight == 0) ? height : previewHeight + (height - previewHeight) * 0.24
        }
        frame_ += 1
        if frame_ % 2 == 0 { hist.removeFirst(); hist.append(level) }
        needsDisplay = true
    }

    // MARK: 尺寸

    private func textHeight() -> CGFloat {
        if let measuredPreviewHeight { return measuredPreviewHeight }
        let size = NSSize(width: previewLayoutWidth(), height: 10_000)
        let h = attributed(preview, animate: false).boundingRect(with: size, options: [.usesLineFragmentOrigin]).height
        let measured = max(skin.lineHeight, (h / skin.lineHeight).rounded() * skin.lineHeight)
        measuredPreviewHeight = measured
        return measured
    }

    func desiredSize() -> NSSize {
        if let editChoices { return editChoices.frame.size }
        if expanded {
            let h = min(textHeight(), skin.lineHeight * CGFloat(Self.maxLines))
            return NSSize(width: skin.expandedWidth, height: skin.rowHeight + skin.topInset + h + skin.previewBottomGap)
        }
        let w = (skin.contentX + contentWidth() + skin.trailingInset).rounded()
        if case .note(_, let text) = mode, w > skin.expandedWidth || text.contains(where: \.isNewline) {
            let available = skin.expandedWidth - skin.contentX - skin.trailingInset - switchWidth
            let size = NSSize(width: available, height: skin.lineHeight * CGFloat(Self.maxLines))
            let h = wrappedNotice(text).boundingRect(with: size, options: [.usesLineFragmentOrigin]).height
            return NSSize(width: skin.expandedWidth, height: max(skin.rowHeight, ceil(min(size.height, h)) + 14))
        }
        return NSSize(width: w, height: skin.rowHeight)
    }

    private var switchWidth: CGFloat { switchButton.map { 10 + $0.frame.width } ?? 0 }

    private func wrappedNotice(_ text: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = skin.lineHeight
        paragraph.maximumLineHeight = skin.lineHeight
        return NSAttributedString(string: text, attributes: [
            .font: skin.messageFont, .foregroundColor: textInk, .paragraphStyle: paragraph
        ])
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
            if skin == .staff { return skin.waveWidth + 10 + tW }
            if skin == .antigravity || isEditingSelection { return width(listeningLabel, skin.messageFont) + 16 + tW }
            let gap: CGFloat = skin == .minimal ? 8 : 10
            return skin.waveWidth + gap + tW
        case .thinking:
            if skin == .staff {
                return skin.waveWidth + 10 + tW
            }
            return width(thinkingLabel, skin.messageFont) + (skin == .minimal ? 10 : 16) + tW
        case .done(let n):
            return ceil(pairedText("已输入", "\(n) 字").size().width)
        case .miss:
            return width("没听清，再说一次", skin.messageFont)
        case .offline:
            return ceil(pairedText("连不上识别服务", "正在重试").size().width)
        case .note(_, let t):
            return width(t, skin.messageFont) + switchWidth
        }
    }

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

    fileprivate var isStaticNotice: Bool {
        switch mode {
        case .listening, .thinking: return false
        case .done, .miss, .offline, .note:
            return reduceMotion || ProcessInfo.processInfo.systemUptime - modeChangedAt >= 0.16
        }
    }

    private func stateFadeAlpha() -> CGFloat {
        // 收音与识别共用一张卡片，切换时计时和徽标保持可见。
        if (skin == .antigravity || skin == .staff) && mode == .thinking { return 1 }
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
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        if editChoices != nil {
            // 与雪青 AI 胶囊完全同源的磨砂空气感表面 + 极淡雪青微晕与发丝边
            let r = min(20, skin.radius)
            let panelShape = NSBezierPath(roundedRect: b, xRadius: r, yRadius: r)
            let bg: NSColor = reduceTransparency
                ? (darkAppearance ? NSColor(hex: 0x161820) : NSColor.white)
                : (darkAppearance ? NSColor(hex: 0x151720, alpha: 0.88) : NSColor(white: 1.0, alpha: 0.90))
            bg.setFill()
            panelShape.fill()

            ctx.saveGState()
            panelShape.addClip()
            VoiceStaff.accentColor(ai: true, dark: darkAppearance)
                .withAlphaComponent(darkAppearance ? 0.065 : 0.035)
                .setFill()
            b.fill()
            ctx.restoreGState()

            let px = 1 / (window?.backingScaleFactor ?? 2)
            let inset = px / 2
            let rim = NSBezierPath(roundedRect: b.insetBy(dx: inset, dy: inset),
                                   xRadius: max(0, r - inset), yRadius: max(0, r - inset))
            VoiceStaff.accentColor(ai: true, dark: darkAppearance)
                .withAlphaComponent(darkAppearance ? 0.24 : 0.16)
                .setStroke()
            rim.lineWidth = px
            rim.stroke()
            return
        }

        let shape = NSBezierPath(roundedRect: b, xRadius: skin.radius, yRadius: skin.radius)
        skin.background(dark: darkAppearance, reduceTransparency: reduceTransparency).setFill()
        shape.fill()

        switch skin {
        case .staff:
            drawStaffChrome(ctx, b)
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
            if skin == .antigravity || skin == .staff {
                google.divider.setFill()
                let px = 1 / (window?.backingScaleFactor ?? 2)
                let y = b.height - skin.rowHeight - 2
                NSRect(x: skin.inset, y: y, width: max(0, b.width - skin.inset * 2), height: px).fill()
            }
        }

        let cy = isExpanded ? b.height - skin.rowHeight / 2 : b.midY
        let badge = NSRect(x: skin.badgeX, y: cy - skin.badgeSize / 2, width: skin.badgeSize, height: skin.badgeSize)
        let x = skin.contentX
        let now = Date()

        ctx.saveGState()
        ctx.setAlpha(stateFadeAlpha())

        switch mode {
        case .listening:
            drawListeningBadge(ctx, badge)

            drawTime(cy, b)

            if skin == .staff {
                drawStaff(ctx, b, x: x, cy: cy)
            } else if skin == .antigravity || isEditingSelection {
                // Antigravity 移除波形图，由全幅拱形光晕独担音量动态反馈；展开时状态字降为次要灰阶，视线聚焦文字。
                let labelFont = isExpanded ? skin.smallFont : skin.messageFont
                let labelColor = isExpanded ? secondaryInk : ink
                drawText(listeningLabel, labelFont, labelColor, x: x, cy: cy)
            } else {
                let waveInk = isAIMode ? VoiceStaff.accentColor(ai: true, dark: darkAppearance) : ink
                drawWaveform(ctx, b, startX: x, cy: cy, now: now.timeIntervalSinceReferenceDate, ink: waveInk)
            }

        case .thinking:
            // 只保留一个进度动效。静态琴谱无法区分收音和处理时，改用状态文字。
            drawProcessingBadge(ctx, badge, now)
            if skin == .staff && !delivered && !reduceMotion {
                drawStaff(ctx, b, x: x, cy: cy)
            } else {
                let label = delivered ? (isEditingSelection ? "已编辑" : "已输入") : thinkingLabel
                drawText(label, isExpanded ? skin.smallFont : skin.messageFont,
                         isExpanded ? secondaryInk : ink, x: x, cy: cy)
            }
            drawTime(cy, b)

        case .done(let n):
            drawSymbol("checkmark", in: badge, tint: darkAppearance ? NSColor(hex: 0x78D79D) : NSColor(hex: 0x147643))
            drawAttributed(pairedText("已输入", "\(n) 字"), x: x, cy: cy)

        case .miss:
            drawSymbol("questionmark", in: badge, tint: ink)
            drawText("没听清，再说一次", skin.messageFont, ink, x: x, cy: cy)

        case .offline:
            drawSymbol("wifi.slash", in: badge, tint: darkAppearance ? NSColor(hex: 0xFFD477) : NSColor(hex: 0x955000))
            drawAttributed(pairedText("连不上识别服务", "正在重试"), x: x, cy: cy)

        case .note(let sym, let t):
            if sym == "nb.ai.star" {
                let starRect = CGRect(x: badge.midX - 7, y: badge.midY - 7, width: 14, height: 14)
                VoiceStaff.drawFourPointStar(in: ctx, rect: starRect, color: VoiceStaff.accentColor(ai: true, dark: darkAppearance))
            } else if sym == "nb.warn.star" {
                let starRect = CGRect(x: badge.midX - 7, y: badge.midY - 7, width: 14, height: 14)
                let warnTint = darkAppearance ? NSColor(hex: 0xF5AD61) : NSColor(hex: 0xE07829)
                VoiceStaff.drawFourPointStar(in: ctx, rect: starRect, color: warnTint)
            } else {
                drawSymbol(sym, in: badge, tint: ink)
            }
            let available = max(0, b.width - x - skin.trailingInset - switchWidth)
            if b.height > skin.rowHeight || t.contains(where: \.isNewline) {
                let area = NSRect(x: x, y: 7, width: available, height: max(0, b.height - 14))
                wrappedNotice(t).draw(with: area, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            } else {
                ctx.clip(to: CGRect(x: x, y: 0, width: available, height: b.height))
                drawText(t, skin.messageFont, ink, x: x, cy: cy)
            }
        }

        ctx.restoreGState()
    }

    // MARK: - 徽章与文字绘制

    private func drawSymbol(_ symbol: String, in r: NSRect, tint: NSColor) {
        let pointSize: CGFloat = skin == .minimal ? 11 : 14
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium).applying(.init(paletteColors: [tint]))
        guard let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
        let s = img.size
        let scale = window?.backingScaleFactor ?? 1
        let x = ((r.midX - s.width / 2) * scale).rounded() / scale
        let y = ((r.midY - s.height / 2) * scale).rounded() / scale
        img.draw(in: NSRect(x: x, y: y, width: s.width, height: s.height),
                 from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// 极简平面收音状态：一颗克制的呼吸信号红点，余光 0.1 秒可辨识在录音。
    private func drawMinimalSignalDot(_ ctx: CGContext, _ badge: NSRect) {
        let center = CGPoint(x: badge.midX, y: badge.midY)
        let pulse: CGFloat = reduceMotion ? 1.0 : (0.85 + CGFloat(level) * 0.35)
        let radius = 3.4 * pulse
        ctx.saveGState()
        ctx.setFillColor(Self.red.cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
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
        let color: NSColor
        if skin == .antigravity && (mode == .listening || mode == .thinking) {
            color = darkAppearance ? NSColor(hex: 0xD4DEEC) : NSColor(hex: 0x394555)
        } else {
            color = (skin == .glass || skin == .antigravity) ? secondaryInk : NSColor.labelColor.withAlphaComponent(0.65)
        }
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
        let calm = stillness
        let breathe: CGFloat = reduceMotion ? 0.55 : CGFloat(0.5 - 0.5 * cos(now * (2.0 * .pi / 4.2)))
        for (i, v) in vals.enumerated() {
            let edgeDist = min(i, count - 1 - i)
            let env: CGFloat = edgeDist < 4 ? (0.32 + 0.68 * sin(CGFloat(edgeDist + 1) / 5.0 * (.pi / 2))) : 1
            let idle: CGFloat = reduceMotion ? 0 : 0.025 * (sin(CGFloat(now) * 3.2 + CGFloat(i) * 0.45) + 1)
            let activeH = max(minH, (minH + (CGFloat(v) + idle) * maxH) * env)
            let h = activeH * (1 - calm) + minH * calm
            let bar = NSRect(x: startX + CGFloat(i) * step, y: cy - h / 2, width: barW, height: h)
            let activeOpacity = isAIMode ? 0.50 + CGFloat(v) * 0.48 : 0.34 + CGFloat(v) * 0.62
            let calmOpacity: CGFloat = 0.14 + 0.14 * breathe
            let opacity = activeOpacity * (1 - calm) + calmOpacity * calm
            ink.withAlphaComponent(opacity * env).setFill()
            NSBezierPath(roundedRect: bar, xRadius: barW / 2, yRadius: barW / 2).fill()
        }
        // 波形类皮肤静候态：中央三颗极轻慢息微光点，抽象表达「静静等你」
        if calm > 0.04 {
            let midX = startX + avail * 0.5
            let offsets: [(CGFloat, Double, CGFloat)] = [(-11, 0.55, 1.5), (0, 0.0, 2.2), (11, 1.1, 1.5)]
            for (dx, shift, r) in offsets {
                let p: CGFloat = reduceMotion ? 0.55 : CGFloat(0.5 - 0.5 * cos((now - shift) * (2.0 * .pi / 4.2)))
                let rad = r * (0.85 + 0.25 * p)
                ink.withAlphaComponent(calm * (0.28 + 0.50 * p)).setFill()
                NSBezierPath(ovalIn: NSRect(x: midX + dx - rad, y: cy - rad, width: rad * 2, height: rad * 2)).fill()
            }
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
            ? [NSColor(white: 1, alpha: 0.21).cgColor, NSColor(white: 1, alpha: 0.08).cgColor, NSColor(white: 1, alpha: 0.04).cgColor]
            : [NSColor(white: 1, alpha: 0.58).cgColor, NSColor(hex: 0x0F172A, alpha: 0.05).cgColor, NSColor(hex: 0x0F172A, alpha: 0.08).cgColor]
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: rimColors as CFArray, locations: [0, 0.48, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: b.height), options: [])
        }
        ctx.restoreGState()
    }

    /// 光影琴谱（默认皮肤）胶囊表面：极简克制的无重框柔光边界，AI 模式下透出几乎不可察的一丝雪青微晕。
    private func drawStaffChrome(_ ctx: CGContext, _ b: NSRect) {
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: b, cornerWidth: skin.radius, cornerHeight: skin.radius, transform: nil))
        ctx.clip()

        if isAIMode && (mode == .listening || mode == .thinking) {
            let tint = VoiceStaff.accentColor(ai: true, dark: darkAppearance)
                .withAlphaComponent(darkAppearance ? 0.09 : 0.05)
            tint.setFill()
            b.fill()
        }

        ctx.restoreGState()

        // 极细 0.5pt 发丝边界（AI 模式下为极淡雪青发丝）
        let px = 1 / (window?.backingScaleFactor ?? 2)
        let inset = px / 2
        let rim = NSBezierPath(roundedRect: b.insetBy(dx: inset, dy: inset),
                               xRadius: max(0, skin.radius - inset),
                               yRadius: max(0, skin.radius - inset))
        let rimColor: NSColor
        if isAIMode && (mode == .listening || mode == .thinking) {
            rimColor = VoiceStaff.accentColor(ai: true, dark: darkAppearance).withAlphaComponent(darkAppearance ? 0.24 : 0.18)
        } else {
            rimColor = darkAppearance ? NSColor(white: 1, alpha: 0.10) : NSColor(hex: 0x0F172A, alpha: 0.06)
        }
        rimColor.setStroke()
        rim.lineWidth = px
        rim.stroke()
    }

    /// 让系统窗口阴影界定卡片，收音和识别共用同一片光晕。
    private func drawAntigravityChrome(_ ctx: CGContext, _ b: NSRect) {
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: b, cornerWidth: skin.radius, cornerHeight: skin.radius, transform: nil))
        ctx.clip()
        if mode == .listening || mode == .thinking {
            let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            halo.draw(ctx, in: b, dark: darkAppearance, expanded: expanded || highContrast, reduceMotion: reduceMotion)
        }
        // 顶部柔光向内消散，避免在文字下方或四周形成硬线。
        let light = NSColor(white: 1, alpha: darkAppearance ? 0.12 : 0.46)
        let colors = [light.cgColor, light.withAlphaComponent(0).cgColor] as CFArray
        if let sheen = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(sheen, start: .zero, end: CGPoint(x: 0, y: 6), options: [])
        }
        ctx.restoreGState()
    }

    private func drawListeningBadge(_ ctx: CGContext, _ badge: NSRect) {
        let calm = mode == .listening ? (skin == .staff ? staff.stillnessFactor : stillness) : 0
        let breathe: CGFloat = reduceMotion
            ? 0.6
            : (skin == .staff ? staff.breathePulse : CGFloat(0.5 - 0.5 * cos(Date().timeIntervalSinceReferenceDate * (2.0 * .pi / 4.2))))
        let waitAlpha: CGFloat = 1.0 - calm * (0.42 - 0.28 * breathe)
        ctx.saveGState()
        ctx.setAlpha(waitAlpha)
        defer { ctx.restoreGState() }

        if isAIMode {
            let starRect = CGRect(x: badge.midX - 7, y: badge.midY - 7, width: 14, height: 14)
            VoiceStaff.drawFourPointStar(in: ctx, rect: starRect, color: VoiceStaff.accentColor(ai: true, dark: darkAppearance))
            return
        }
        if skin == .staff {
            drawSymbol("mic.fill", in: badge, tint: VoiceStaff.accentColor(ai: false, dark: darkAppearance))
        } else if skin == .antigravity {
            drawSymbol("mic.fill", in: badge, tint: darkAppearance ? NSColor(hex: 0xB9DCFF) : NSColor(hex: 0x124EAB))
        } else if skin == .minimal {
            drawMinimalSignalDot(ctx, badge)
        } else {
            drawSymbol("mic.fill", in: badge, tint: darkAppearance ? NSColor(hex: 0xFF928C) : NSColor(hex: 0xC83232))
        }
    }

    /// 保持图标中心固定，仅在收音直接转入识别时交叠两帧内容。
    private func drawProcessingBadge(_ ctx: CGContext, _ badge: NSRect, _ now: Date) {
        if delivered {
            drawSymbol("checkmark", in: badge, tint: textInk)
            return
        }
        if skin == .staff {
            // 光影琴谱处理态：AI 保持静谧雪青四芒星，普通听写保持简洁暖金麦克风，视觉连贯由扫光琴弦承载思考态
            drawListeningBadge(ctx, badge)
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - modeChangedAt
        let t = fromListening && !reduceMotion ? CGFloat(min(1, max(0, elapsed / 0.15))) : 1
        let blend = t * t * (3 - 2 * t)
        func layer(_ opacity: CGFloat, _ draw: () -> Void) {
            guard opacity > 0 else { return }
            ctx.saveGState()
            ctx.setAlpha(opacity)
            ctx.translateBy(x: badge.midX, y: badge.midY)
            let scale = 0.72 + 0.28 * opacity
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -badge.midX, y: -badge.midY)
            draw()
            ctx.restoreGState()
        }
        layer(1 - blend) { drawListeningBadge(ctx, badge) }
        layer(blend) {
            if skin == .antigravity { drawAntigravitySpinner(ctx, badge, now) }
            else { drawSpinner(ctx, badge, now) }
        }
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
            // 四色弧直接叠在光晕上，向文字色偏移以保留明暗对比。
            let stroke = color.blended(withFraction: darkAppearance ? 0.24 : 0.34, of: google.ink) ?? color
            ctx.setStrokeColor(stroke.cgColor)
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
        let stroke = isAIMode ? VoiceStaff.accentColor(ai: true, dark: darkAppearance) : textInk
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineCap(.round)
        ctx.addArc(center: c, radius: radius, startAngle: a, endAngle: a + .pi * 0.55, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawStaff(_ ctx: CGContext, _ bounds: NSRect, x: CGFloat, cy: CGFloat) {
        let available = bounds.width - x - 10 - timerWidth() - skin.trailingInset
        guard available > 16 else { return }
        let rect = CGRect(x: x, y: cy - 14, width: available, height: 28)
        staff.draw(in: ctx, rect: rect, ai: isAIMode, dark: darkAppearance, reduceMotion: reduceMotion)
    }

    private func drawIntelligenceIdleRim(_ b: NSRect) {
        let rim = NSBezierPath(roundedRect: b.insetBy(dx: 0.5, dy: 0.5), xRadius: max(0, skin.radius - 0.5), yRadius: max(0, skin.radius - 0.5))
        (darkAppearance ? NSColor(white: 1, alpha: 0.09) : NSColor(hex: 0x0F172A, alpha: 0.05)).setStroke()
        rim.lineWidth = 1
        rim.stroke()
    }

    /// AI 流光：四颗顺时针连续公转的光学色散光斑沿边缘游走（永不折返），音量调制光晕呼吸亮度。
    private func drawListeningGlow(_ ctx: CGContext, _ b: NSRect) {
        let angle = reduceMotion || mode == .thinking
            ? 0.4 : CGFloat((Date().timeIntervalSinceReferenceDate * 1.35).truncatingRemainder(dividingBy: .pi * 2))
        let palette: [NSColor] = darkAppearance
            ? [NSColor(hex: 0x60A5FA), NSColor(hex: 0x67E8F9), NSColor(hex: 0xC084FC), NSColor(hex: 0xFB7185)]
            : [NSColor(hex: 0x3B82F6), NSColor(hex: 0x06B6D4), NSColor(hex: 0x9333EA), NSColor(hex: 0xEC4899)]
        let boost = CGFloat(0.76 + level * 0.24)
        let rx = b.width * 0.46
        let ry = b.height * 0.44
        let lobeRadius = max(b.width * 0.56, b.height * 1.15)
        let space = CGColorSpaceCreateDeviceRGB()

        for (width, alpha) in [(CGFloat(7.5), CGFloat(0.09)), (3.2, 0.16), (0.85, 0.55)] {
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

    private func attributed(_ text: String, animate: Bool = true) -> NSAttributedString {
        let ps = NSMutableParagraphStyle()
        ps.minimumLineHeight = skin.lineHeight
        ps.maximumLineHeight = skin.lineHeight
        ps.lineBreakMode = .byWordWrapping
        let attributes: [NSAttributedString.Key: Any] = [.font: skin.textFont, .foregroundColor: textInk, .paragraphStyle: ps]
        let s = NSMutableAttributedString(string: text, attributes: attributes)
        // 完整文字始终参加排版，尚未显现的字透明，动画期间不会一字一字挤动前文。
        let time = ProcessInfo.processInfo.systemUptime
        if animate, mode == .listening, frozen == nil, !reduceMotion {
            for glyph in livePreview.glyphs {
                let opacity = livePreview.opacity(for: glyph, at: time)
                guard opacity < 1 else { continue }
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
        let layoutWidth = previewLayoutWidth()
        let str = attributed(preview)
        let fullHeight = textHeight()
        let h = (reduceMotion || previewHeight == 0) ? fullHeight : max(skin.lineHeight, previewHeight)
        let overflow = h > area.height + 1
        ctx.saveGState()
        ctx.clip(to: area)
        if overflow { ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
        let textRect = NSRect(x: area.minX, y: area.maxY - h, width: layoutWidth, height: max(h, fullHeight))
        str.draw(with: textRect, options: [.usesLineFragmentOrigin])
        if overflow {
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

// MARK: - 光标位置

enum Caret {
    private static var exposedPIDs = Set<pid_t>()

    /// 远程桌面或虚拟机无法读取远端光标，回退至屏幕底部。
    private static let remoteCanvasBundleIDs: Set<String> = [
        "com.carriez.rustdesk",
        "com.microsoft.rdc.macos",
        "com.microsoft.rdc.osx",
        "com.teamviewer.TeamViewer",
        "tv.parsec.www",
        "com.realvnc.vncviewer",
        "com.apple.ScreenSharing",
        "com.philandro.anydesk",
        "com.todesk.mac",
        "com.oray.sunlogin.macclient",
        "com.moonlight-stream.Moonlight",
    ]

    /// 按下热键时提前唤醒 Electron / Chromium 应用的辅助功能树，避免首次查询读不到光标。
    static func warmUpFrontmostApp() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              !(app.bundleIdentifier.map(remoteCanvasBundleIDs.contains) ?? false) else { return }
        exposeIfNeeded(app.processIdentifier)
    }

    private static func exposeIfNeeded(_ pid: pid_t) {
        guard exposedPIDs.insert(pid).inserted else { return }
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.15)
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// 严格高置信度 3 层定位（宁缺毋滥，绝不瞎追鼠标）：
    /// 1) 原生 AXSelectedTextRange → AXBoundsForRange（含零长范围回退 + 控件/窗口边界交叉校验）；
    /// 2) Chromium / Electron / WebKit 的 AXSelectedTextMarkerRange → AXBoundsForTextMarkerRange（空段落折叠至精确左缘起点）；
    /// 3) 尺寸明确的紧凑型输入框控件（AXTextField / AXTextArea / AXComboBox / AXSearchField，排除整窗画布）。
    /// 拿不到可靠位置（如远程桌面或自绘大画布）时返回 nil，使用默认位置。
    static func rect() -> NSRect? {
        if let app = NSWorkspace.shared.frontmostApplication {
            if let bid = app.bundleIdentifier, remoteCanvasBundleIDs.contains(bid) {
                return nil
            }
            exposeIfNeeded(app.processIdentifier)
        }
        guard let el = focusedElement() else { return nil }

        // 第 1 层：标准文本选区范围坐标（并与控件及窗口边界交叉校验，拦截 Flutter/空框返回窗口左缘的假坐标）
        let elFrame = elementFrame(el)
        let winFrame = focusedWindowFrame()
        let role = axRole(el)
        if let rawR = boundsFromSelectedRange(el) {
            let r = collapseToCaretStart(rawR)
            let insideElement: Bool = {
                guard let ef = elFrame, ef.width >= 30, ef.height >= 12, ef.height <= 320 else { return true }
                return ef.insetBy(dx: -24, dy: -24).contains(CGPoint(x: r.midX, y: r.midY))
            }()
            // Flutter 等自绘输入框在空框时常返回紧贴外层窗口最左缘（x ≈ winFrame.minX）的未偏移假坐标
            let gluedToWindowEdge: Bool = {
                guard let wf = winFrame, wf.width > 450, rawR.width <= 2 else { return false }
                return abs(r.minX - wf.minX) <= 2
            }()
            if insideElement && !gluedToWindowEdge {
                return r
            }
            Log.w("光标定位忽略异常 AXRange(\(Int(r.minX)),\(Int(r.minY))) role=\(role) insideEl=\(insideElement) edgeGlued=\(gluedToWindowEdge)")
        }

        // 第 2 层：Chromium / Electron / WebKit 文本标记范围坐标（向上最多查 4 层祖先找 AXWebArea）
        // 空输入框会返回整行/整段宽矩形，取其 minX 折叠为精确的文字起点！
        if let rawR = boundsFromTextMarker(el) {
            return collapseToCaretStart(rawR)
        }

        // 第 3 层：仅接受尺寸明确的紧凑型输入框控件（排除占满窗口的自绘画布，且绝不退化去追鼠标）
        if let frame = elFrame {
            let isCompactInput = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
            let notWholeWindow = winFrame.map { frame.height < $0.height * 0.65 } ?? true
            if isCompactInput && notWholeWindow && frame.width >= 40 && frame.height >= 14 && frame.height <= 220 {
                return NSRect(x: frame.minX + min(24, frame.width * 0.15),
                              y: frame.maxY - min(24, frame.height * 0.45),
                              width: 1, height: 20)
            }
        }

        return nil
    }

    /// Chromium / Electron / WebKit 在输入框为空或选中一段文字时，AXBounds 会返回整行宽矩形；
    /// 无论空框还是选区覆盖，文字真正落笔的起点都在左缘 minX（多行块则取顶行左缘）。
    private static func collapseToCaretStart(_ r: NSRect) -> NSRect {
        let lineH = min(r.height, 24)
        let y = r.height > 36 ? (r.maxY - lineH) : r.minY
        return NSRect(x: r.minX, y: y, width: 1, height: lineH)
    }

    private static func focusedWindowFrame() -> NSRect? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 0.12)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winRef, CFGetTypeID(winRef) == AXUIElementGetTypeID() else { return nil }
        return elementFrame(winRef as! AXUIElement)
    }

    private static func focusedElement() -> AXUIElement? {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.15)
        var focused: CFTypeRef?
        if AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
           let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() {
            let el = focused as! AXUIElement
            AXUIElementSetMessagingTimeout(el, 0.15)
            return el
        }
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.15)
            var appFocused: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &appFocused) == .success,
               let appFocused, CFGetTypeID(appFocused) == AXUIElementGetTypeID() {
                let el = appFocused as! AXUIElement
                AXUIElementSetMessagingTimeout(el, 0.15)
                return el
            }
        }
        return nil
    }

    private static func boundsFromSelectedRange(_ el: AXUIElement) -> NSRect? {
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef else { return nil }
        if let r = queryRangeBounds(el, rangeValue: rangeRef) {
            return r
        }
        // 零长光标在部分控件里会返回 0×0，改查光标前 1 个字符（或首字符）的边界盒
        guard CFGetTypeID(rangeRef) == AXValueGetTypeID() else { return nil }
        var cfRange = CFRange(location: 0, length: 0)
        guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &cfRange), cfRange.length == 0 else { return nil }
        if cfRange.location > 0 {
            var prev = CFRange(location: cfRange.location - 1, length: 1)
            if let prevVal = AXValueCreate(.cfRange, &prev),
               let prevRect = queryRangeBounds(el, rangeValue: prevVal) {
                return NSRect(x: prevRect.maxX, y: prevRect.minY, width: 1, height: prevRect.height)
            }
        } else {
            var first = CFRange(location: 0, length: 1)
            if let firstVal = AXValueCreate(.cfRange, &first),
               let firstRect = queryRangeBounds(el, rangeValue: firstVal) {
                return NSRect(x: firstRect.minX, y: firstRect.minY, width: 1, height: firstRect.height)
            }
        }
        return nil
    }

    private static func queryRangeBounds(_ el: AXUIElement, rangeValue: CFTypeRef) -> NSRect? {
        var bounds: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute as CFString, rangeValue, &bounds) == .success,
              let bounds, CFGetTypeID(bounds) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        guard AXValueGetValue(bounds as! AXValue, .cgRect, &r) else { return nil }
        return convertAXRect(r)
    }

    private static func boundsFromTextMarker(_ start: AXUIElement) -> NSRect? {
        var current: AXUIElement? = start
        for _ in 0..<5 {
            guard let el = current else { break }
            var markerRange: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, "AXSelectedTextMarkerRange" as CFString, &markerRange) == .success,
               let markerRange {
                var bounds: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(el, "AXBoundsForTextMarkerRange" as CFString, markerRange, &bounds) == .success,
                   let bounds, CFGetTypeID(bounds) == AXValueGetTypeID() {
                    var r = CGRect.zero
                    if AXValueGetValue(bounds as! AXValue, .cgRect, &r), let converted = convertAXRect(r) {
                        return converted
                    }
                }
            }
            var parent: CFTypeRef?
            if AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parent) == .success,
               let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() {
                let p = parent as! AXUIElement
                AXUIElementSetMessagingTimeout(p, 0.12)
                current = p
            } else {
                break
            }
        }
        return nil
    }

    private static func elementFrame(_ el: AXUIElement) -> NSRect? {
        guard let frame = axFrame(el) else { return nil }
        return convertAXRect(frame, maxHeight: 4000)
    }

    static func axFrame(_ el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &sz),
              sz.width > 1, sz.height > 1 else { return nil }
        return CGRect(origin: pt, size: sz)
    }

    private static func axRole(_ el: AXUIElement) -> String {
        var r: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &r) == .success,
              let s = r as? String else { return "" }
        return s
    }

    /// AX 坐标原点在主屏左上角 → 转为 AppKit 屏幕坐标（主屏左下原点），并过滤无意义的 0×0 假矩形。
    private static func convertAXRect(_ r: CGRect, maxHeight: CGFloat = 320) -> NSRect? {
        guard r.height > 0, r.height <= maxHeight else { return nil }
        if r.minX == 0 && r.minY == 0 && r.width <= 1 { return nil }
        let h = NSScreen.screens.first?.frame.height ?? 0
        guard h > 0 else { return nil }
        let converted = NSRect(x: r.minX, y: h - r.maxY, width: max(r.width, 1), height: r.height)
        let onAnyScreen = NSScreen.screens.contains { $0.frame.intersects(converted.insetBy(dx: -40, dy: -40)) }
        return onAnyScreen ? converted : nil
    }
}
