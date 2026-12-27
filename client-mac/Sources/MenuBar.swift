// 菜单栏用四段音波组成 N，右侧符号表示听写或需留意的状态。
// 左右键共用一份菜单；重输必须沿用打开菜单前捕获的编辑器。

import Cocoa

final class MenuBar: NSObject, NSMenuDelegate {
    enum Status: Equatable {
        case ready              // 已连接，可以说
        case offline            // 连不上
        case noLocalNetwork     // 连不上，因为没允许访问本地网络
        case needsAccess        // 没有辅助功能权限
        case needsMicrophone
        case paused

        var title: String {
            switch self {
            case .ready: return "已连接 ITX"
            case .offline: return "连接中断"
            case .noLocalNetwork: return "需要本地网络权限"
            case .needsAccess: return "需要辅助功能权限"
            case .needsMicrophone: return "需要麦克风权限"
            case .paused: return "已暂停"
            }
        }

        var color: NSColor { self == .ready ? UI.green : self == .paused ? .secondaryLabelColor : UI.orange }

        var detail: String? {
            switch self {
            case .ready: return nil
            case .offline: return "正在尝试重新连接"
            case .noLocalNetwork: return "请允许 NB 输入法访问本地网络"
            case .needsAccess: return "请检查辅助功能权限"
            case .needsMicrophone: return "请允许 NB 输入法使用麦克风"
            case .paused: return "听写已暂停，仍可查看记录"
            }
        }
    }

    struct State: Equatable {
        var status = Status.offline
        var recording = false
        var thinking = false

        // 断线时仍有可能在收音。后台任务不能盖住暂停和需要用户操作的状态。
        func glyph(level: Int, frame: Int?) -> Glyph.MenuState {
            if recording { return .recording(level) }
            switch status {
            case .ready: return thinking ? .thinking(frame) : .normal
            case .paused: return .paused
            case .offline: return .offline
            case .noLocalNetwork, .needsAccess, .needsMicrophone: return .permission
            }
        }

        var description: String {
            var parts = ["NB 输入法"]
            if recording { parts.append("正在听写") }
            else if thinking { parts.append("正在处理文字") }
            if status != .ready || parts.count == 1 { parts.append(status.title) }
            return parts.joined(separator: " · ")
        }
    }

    var onPause: (() -> Void)?
    var onReconnect: (() -> Void)?
    var onSettings: (() -> Void)?
    var onAccess: (() -> Void)?
    var onLocalNetwork: (() -> Void)?
    var onRetype: ((HistoryEntry, RetypeAction.Valid?, PasteFocus?) -> Void)?
    var onRetypeCancelled: ((HistoryEntry) -> Void)?
    var retypeIsCurrent: ((HistoryEntry) -> (() -> Bool))?
    var anchorForRetype: (PasteFocus?) -> PasteFocus? = { $0 }
    var preferredRecovery: UUID?
    var onAI: (() -> Void)?
    var onHistory: (() -> Void)?
    var onCorrect: ((HistoryEntry) -> Void)?

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    private let header = MenuHeader()
    private var state = State()
    private var spin: Timer?
    private var spinFrame = 0
    private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private var level = 0
    private var lastLevelUpdate: TimeInterval = 0
    private var displayed: Glyph.MenuState?
    private var images: [Glyph.MenuState: NSImage] = [:]
    private var menuAppearance: NSKeyValueObservation?
    private var tracking = false
    private var preparedForOpen = false
    private let recentEntries: () -> [HistoryEntry]
    private let hotkeys: () -> [UInt16]
    private let retypeAction: RetypeAction
    private let copy: (String) -> Void
    private let captureDestination: () -> PasteFocus?
    private var regularDestination: PasteFocus?
    private var recoveryEditor: NativeTextDelivery?

    init(recentEntries: @escaping () -> [HistoryEntry] = { History.items },
         hotkeys: @escaping () -> [UInt16] = { Settings.current.hotkeyCodes },
         retypeAction: RetypeAction = RetypeAction(),
         captureDestination: @escaping () -> PasteFocus? = { PasteFocus.capture(app: NSWorkspace.shared.frontmostApplication, beforeMenu: true) },
         copy: @escaping (String) -> Void = Paster.copy) {
        self.recentEntries = recentEntries
        self.hotkeys = hotkeys
        self.captureDestination = captureDestination
        self.retypeAction = retypeAction
        self.copy = copy
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.button?.target = self
        statusItem.button?.action = #selector(openStatusMenu)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        // 菜单栏可以与 App 窗口深浅不同。静音或减少动态时也要及时换色。
        menuAppearance = statusItem.button?.observe(\.effectiveAppearance) { [weak self] _, _ in
            guard let self else { return }
            self.images = self.images.filter { $0.key.isTemplate }
            if self.state.recording {
                self.displayed = nil
                self.display(.recording(self.level))
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        update(state)
    }

    deinit {
        spin?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func displayOptionsChanged() {
        reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        update(state)
    }

    private func display(_ glyph: Glyph.MenuState) {
        guard displayed != glyph, let button = statusItem.button else { return }
        let image = images[glyph] ?? Glyph.menuBarImage(glyph,
            dark: button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        images[glyph] = image
        button.image = image
        displayed = glyph
    }

    // 复用录音路径已有的音量；不增加音频采集或计时器。静音时保留红点。
    func updateLevel(_ value: Float, at now: TimeInterval) {
        guard state.recording, !reduceMotion, now - lastLevelUpdate >= 0.1 else { return }
        lastLevelUpdate = now
        let next = value > 0.65 ? 3 : value > 0.35 ? 2 : value > 0.08 ? 1 : 0
        guard level != next else { return }
        level = next
        display(.recording(level))
    }

    func update(_ s: State) {
        if s.recording != state.recording || reduceMotion {
            level = 0
            lastLevelUpdate = 0
        }
        state = s
        let glyph = s.glyph(level: level, frame: reduceMotion ? nil : spinFrame)
        if case .thinking(.some) = glyph {
            if spin == nil {
                let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
                    guard let self, self.spin === timer else { timer.invalidate(); return }
                    self.spinFrame = (self.spinFrame + 1) % Glyph.sweepFrames
                    self.display(.thinking(self.spinFrame))
                }
                t.tolerance = 0.03
                spin = t
                RunLoop.main.add(t, forMode: .common)
            }
        } else {
            spin?.invalidate()
            spin = nil
            spinFrame = 0
        }
        display(glyph)
        let description = s.description
        if let button = statusItem.button, button.toolTip != description {
            button.toolTip = description
            button.setAccessibilityLabel(description)
        }
        if header.status != s.status { header.status = s.status }
        // 只在打开时重建菜单，避免打断投递或重置目标。
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard !tracking else { return }
        prepareStatusMenu()
    }
    func menuWillOpen(_ menu: NSMenu) {
        // AX 打开菜单时，AppKit 可以先通知 willOpen，再通知 needsUpdate。
        if !preparedForOpen { prepareStatusMenu() }
        tracking = true
    }
    func menuDidClose(_ menu: NSMenu) {
        tracking = false
        preparedForOpen = false
    }

    private func prepareStatusMenu() {
        prepareRetype()
        rebuild()
        preparedForOpen = true
    }

    @objc private func openStatusMenu() {
        guard !tracking, let button = statusItem.button else { return }
        // 在进入菜单跟踪前，冻结外部编辑器的窗口、焦点和选区。
        prepareStatusMenu()
        tracking = true
        defer { menuDidClose(menu) }
        menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: button.bounds.minY), in: button)
    }

    /// 生成独立菜单，供布局及投递检查使用，不影响菜单栏当前的菜单。
    func contextMenu() -> NSMenu {
        prepareRetype()
        let m = NSMenu()
        m.autoenablesItems = false
        let h = MenuHeader()
        h.status = state.status
        rebuild(into: m, headerView: h)
        return m
    }

    private func prepareRetype() {
        regularDestination = captureDestination()
        recoveryEditor = nil
        if let focus = regularDestination, focus.native == nil, recentEntries().contains(where: \.needsPasteRecovery),
           let editor = NativeTextDelivery.capture(target: focus.target, element: focus.element),
           editor.selectedText == nil {
            recoveryEditor = editor
        }
        retypeAction.prepare()
    }

    private func rebuild() {
        rebuild(into: menu, headerView: header)
    }

    private func rebuild(into targetMenu: NSMenu, headerView: MenuHeader) {
        targetMenu.removeAllItems()
        headerView.status = state.status
        headerView.hotkeys = hotkeys().map(Hotkey.keyLabel)
        let head = NSMenuItem()
        head.view = headerView
        targetMenu.addItem(head)
        switch state.status {
        case .offline:
            targetMenu.addItem(item("重新连接", "", symbol: "arrow.clockwise") { [weak self] in self?.onReconnect?() })
        case .noLocalNetwork:
            targetMenu.addItem(item("打开本地网络权限…", "", symbol: "network") { [weak self] in self?.onLocalNetwork?() })
            targetMenu.addItem(item("重新连接", "", symbol: "arrow.clockwise") { [weak self] in self?.onReconnect?() })
        case .needsAccess, .needsMicrophone:
            let title = state.status == .needsAccess ? "检查辅助功能权限…" : "检查麦克风权限…"
            targetMenu.addItem(item(title, "", symbol: "lock") { [weak self] in self?.onAccess?() })
        default: break
        }
        targetMenu.addItem(.separator())

        let entries = recentEntries()
        if let last = entries.first {
            // 失败句可能早已不在最近五条内。保留单独恢复入口，纠正仍引用真正的上一句。
            let recovery = entries.first { $0.id == preferredRecovery && $0.needsPasteRecovery }
                ?? entries.first(where: \.needsPasteRecovery)
            if let recovery {
                if regularDestination?.native != nil || recoveryEditor != nil {
                    targetMenu.addItem(retypeLine(recovery, hint: "重新输入未写入的文字", editor: recoveryEditor))
                }
                targetMenu.addItem(recentLine(recovery.text, width: 162, hint: "复制未写入的文字") { [copy] in copy(recovery.text) })
            }
            if last.id != recovery?.id {
                if regularDestination?.native != nil && last.delivery.canRetype {
                    targetMenu.addItem(retypeLine(last, hint: "重新输入上一句"))
                } else {
                    targetMenu.addItem(recentLine(last.text, width: 184, hint: last.delivery.copyHint ?? "复制上一句",
                                                  enabled: last.delivery != .waiting) { [copy] in copy(last.text) })
                }
            }
            let correct = item("纠正上一句…", "", symbol: "pencil") { [weak self] in self?.onCorrect?(last) }
            correct.isEnabled = last.delivery != .waiting
            correct.toolTip = correct.isEnabled ? "引用到 AI 对话，确认后再发送" : "正在等待输入"
            targetMenu.addItem(correct)

            let sub = NSMenu()
            sub.autoenablesItems = false
            for e in entries.prefix(5) {
                let hint = e.needsPasteRecovery ? "未写入 · 复制" : e.delivery.copyHint ?? "复制"
                sub.addItem(recentLine(e.text, width: 184, hint: hint, enabled: e.delivery != .waiting) { [copy] in copy(e.text) })
            }
            sub.addItem(.separator())
            sub.addItem(item("查看全部记录", "", symbol: "list.bullet") { [weak self] in self?.onHistory?() })
            let recent = NSMenuItem(title: "最近记录", action: nil, keyEquivalent: "")
            recent.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
            recent.submenu = sub
            targetMenu.addItem(recent)
            targetMenu.addItem(.separator())
        }
        if let id = Paster.recoveryID {
            let restore = item("找回输入前的剪贴板", "", symbol: "arrow.uturn.backward") {
                if !Paster.recover(id) { NSSound.beep() }
            }
            restore.toolTip = "用输入前的内容替换当前剪贴板。两分钟内可找回一次。"
            targetMenu.addItem(restore)
            targetMenu.addItem(.separator())
        }
        targetMenu.addItem(item("打开 AI", "", symbol: "sparkles") { [weak self] in self?.onAI?() })
        targetMenu.addItem(item("设置…", ",", symbol: "slider.horizontal.3") { [weak self] in self?.onSettings?() })
        targetMenu.addItem(.separator())
        let paused = state.status == .paused
        targetMenu.addItem(item(paused ? "恢复语音输入" : "暂停语音输入", "", symbol: paused ? "waveform" : "pause") {
            [weak self] in self?.onPause?()
        })
        let quit = NSMenuItem(title: "退出 NB 输入法", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        targetMenu.addItem(quit)
    }

    private func item(_ title: String, _ key: String, symbol: String? = nil, _ f: @escaping () -> Void) -> NSMenuItem {
        let m = ClosureMenuItem(title: title, action: #selector(ClosureMenuItem.run), keyEquivalent: key)
        if let symbol { m.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        m.target = m
        m.f = f
        return m
    }

    private func retypeLine(_ entry: HistoryEntry, hint: String, editor: NativeTextDelivery? = nil) -> NSMenuItem {
        let beforeMenu = regularDestination
        return recentLine(entry.text, width: 162, hint: hint) { [weak self] in
            guard let self else { return }
            // 菜单自己的点击和键盘选择已结束。从这里起，新的操作须使重输失效。
            let destination = self.anchorForRetype(beforeMenu)
            let current = self.retypeIsCurrent?(entry) ?? { true }
            self.retypeAction.send(entry.text, regular: { [weak self] _ in
                if current() {
                    let valid: RetypeAction.Valid? = editor.map { snapshot in { snapshot.insertionUnchanged() } }
                    self?.onRetype?(entry, valid, destination)
                }
            }, remote: { [weak self] _, valid in
                if current() { self?.onRetype?(entry, valid, nil) }
            }, cancelled: { [weak self] in
                if current() { self?.onRetypeCancelled?(entry) }
            })
        }
    }

    /// 「“提个 bug，我一说 ClawChat，它就…”      重新输入」
    private func recentLine(_ text: String, width: CGFloat, hint: String? = nil, enabled: Bool = true, _ f: @escaping () -> Void) -> NSMenuItem {
        let font = NSFont.menuFont(ofSize: 0)
        // 先截取开头，避免长篇听写每删一字就重新测量整段。
        var shown = String(text.prefix(96)).replacingOccurrences(of: "\n", with: " ")
        if shown.utf8.count < text.utf8.count { shown += "…" }
        let fits = { (s: String) in ("“\(s)”" as NSString).size(withAttributes: [.font: font]).width <= width }
        if !fits(shown) {
            while !shown.isEmpty, !fits(shown + "…") { shown.removeLast() }
            shown += "…"
        }
        let m = item("“\(shown)”", "", f)
        m.toolTip = text
        m.isEnabled = enabled
        if let hint {
            self.hint(m, hint, at: 300)
            m.setAccessibilityLabel(hint + "，" + shown)
        }
        return m
    }

    /// 标题右边靠右放一段提示小字
    private func hint(_ m: NSMenuItem, _ hint: String, at x: CGFloat) {
        let ps = NSMutableParagraphStyle()
        ps.tabStops = [NSTextTab(textAlignment: .right, location: x)]
        let s = NSMutableAttributedString(string: m.title, attributes: [.font: NSFont.menuFont(ofSize: 0), .paragraphStyle: ps])
        let font = NSFont.menuFont(ofSize: 12)
        s.append(NSAttributedString(string: "\t" + hint, attributes: [
            .font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: ps,
        ]))
        m.attributedTitle = s
    }

    /// 截图用：把菜单点开
    func popUp() { statusItem.button?.performClick(nil) }
}

private final class ClosureMenuItem: NSMenuItem {
    var f: (() -> Void)?
    @objc func run() { f?() }
}

/// 菜单第一行：连接状态 + 当前快捷键（设了两个就都列出来）
private final class MenuHeader: NSView {
    var status = MenuBar.Status.offline { didSet { refreshLabel() } }
    var hotkeys: [String] = [] { didSet { refreshLabel() } }

    private func refreshLabel() {
        needsDisplay = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(status.title + "，" + (status.detail ?? "按住 " + hotkeys.joined(separator: " 或 ") + " 说话"))
    }

    init() { super.init(frame: NSRect(x: 0, y: 0, width: 284, height: 52)) }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirty: NSRect) {
        let (color, title) = (status.color, status.title)
        let x: CGFloat = 14
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: 12.5, width: 7, height: 7)).fill()
        let bold: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor]
        (title as NSString).draw(at: NSPoint(x: x + 15, y: 7), withAttributes: bold)

        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]
        if let detail = status.detail {
            (detail as NSString).draw(at: NSPoint(x: x + 15, y: 28), withAttributes: small)
            return
        }
        let line = NSMutableAttributedString(string: "按住 ", attributes: small)
        for (i, hotkey) in hotkeys.enumerated() {
            if i > 0 { line.append(NSAttributedString(string: " 或 ", attributes: small)) }
            line.append(NSAttributedString(string: hotkey, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.labelColor,
            ]))
        }
        line.append(NSAttributedString(string: " 说话", attributes: small))
        line.draw(at: NSPoint(x: x + 15, y: 28))
    }
}
