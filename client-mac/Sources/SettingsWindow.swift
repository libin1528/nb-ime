// 主窗口只持有一份对话模型。切换到记录或打开某个设置时，保留未发送的文字与引用。
import Cocoa
import SwiftUI
import ServiceManagement

extension Notification.Name {
    static let voiceStatusChanged = Notification.Name("NBVoiceStatusChanged")
    static let connectionChanged = Notification.Name("NBConnectionChanged")
}

/// 设置窗口要向主控要的东西
protocol SettingsHost: AnyObject {
    var voiceStatus: MenuBar.Status { get }
    func resumeVoiceInput()
    var isConnected: Bool { get }
    var needsLocalNetwork: Bool { get }
    var latency: Double? { get }
    func testConnection(_ done: @escaping (Double?) -> Void)
    /// 开始录新快捷键；没有辅助功能权限时返回 false
    func captureHotkey(_ done: @escaping (UInt16?) -> Void) -> Bool
    func cancelHotkeyCapture()
}

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    static let sidebarWidth: CGFloat = 172
    static let headerHeight: CGFloat = 56
    static let width: CGFloat = 588
    static let height: CGFloat = 530
    static let inner: CGFloat = width - 56

    // 前五项保留旧的 --demo settings:N 编号。
    enum Tab: Int {
        case tuning, general, appearance, history, service, settings, polish, model, tools, handoff, ai

        var title: String {
            switch self {
            case .ai: return "AI"
            case .history: return "听写记录"
            case .settings: return "设置"
            case .general: return "快捷键与声音"
            case .appearance: return "听写外观"
            case .polish: return "润色与编辑"
            case .model: return "云端模型"
            case .tuning: return "记忆与隐私"
            case .tools: return "AI 未处理日志"
            case .handoff: return "与外部 Agent 调优"
            case .service: return "连接与权限"
            }
        }

        var parent: Tab? {
            switch self {
            case .history, .settings, .ai: return nil
            case .handoff: return .tuning
            default: return .settings
            }
        }
    }

    private weak var host: SettingsHost?
    private var window: NSWindow?
    var nsWindow: NSWindow? { window }
    private var panes: [Tab: Pane] = [:]
    private var activeTab: Tab?
    private var navItems: [Tab: NavigationButton] = [:]
    private let statusButton = NavigationButton()
    private let statusDot = UI.label("●", size: 10)
    private let statusTitle = UI.label("", size: 12.5, weight: .medium)
    private let statusDetail = UI.label("", size: 11.5, color: UI.mutedInk)
    private let topBar = NSView()
    private let pageTitle = UI.label("", size: 16, weight: .semibold)
    private let back = NSButton()
    private let clear = NSButton()
    private let pageHost = NSView()
    private var topHeight: NSLayoutConstraint!
    private var titleLeading: NSLayoutConstraint!
    private var titleCenter: NSLayoutConstraint!

    let chat = NBChatModel()
    private lazy var chatView: NSHostingView<NBChatView> = {
        let view = NSHostingView(rootView: NBChatView(model: chat))
        view.sizingOptions = []
        // The traffic lights are entirely in the sidebar. AppKit already sizes the page host.
        view.safeAreaRegions = []
        return view
    }()

    init(host: SettingsHost) { self.host = host }

    func show(_ tab: Tab = .ai) {
        if window == nil { build() }
        Settings.reloadHotwords()
        NotificationCenter.default.post(name: .hotwordsChanged, object: nil)
        select(tab.rawValue)
        refreshStatus()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func quote(_ entry: HistoryEntry) {
        guard entry.delivery != .waiting else { return }
        show(.ai)
        chat.quoteRecord(text: entry.text, date: entry.date)
    }

    func makeContent(host: SettingsHost) -> NSViewController {
        let privacy = WordsPane(section: .privacy)
        let history = HistoryPane()
        let home = SettingsHomePane(host: host)
        panes = [
            .tuning: privacy, .general: GeneralPane(host: host), .appearance: AppearancePane(),
            .history: history, .service: ServicePane(host: host), .settings: home, .polish: PolishPane(),
            .model: ModelPane(), .tools: WordsPane(section: .tools),
            .handoff: WordsPane(section: .handoff)
        ]
        home.open = { [weak self] tab in self?.select(tab.rawValue) }
        privacy.onMemory = { [weak self] in
            self?.select(Tab.ai.rawValue)
            self?.chat.showMemory()
        }
        privacy.onHandoff = { [weak self] in self?.select(Tab.handoff.rawValue) }
        history.onQuote = { [weak self] in self?.quote($0) }
        history.onClear = { [weak self] in self?.chat.clearRecordQuote() }
        chat.onRoute = { [weak self] route in
            let tab: Tab
            switch route {
            case .history: tab = .history
            case .settings: tab = .settings
            case .tools: tab = .tools
            case .appearance: tab = .appearance
            case .connection: tab = .service
            }
            self?.select(tab.rawValue)
        }
        chat.onChange = { [weak self] in self?.refreshStatus() }

        let totalW = Self.sidebarWidth + 1 + Self.width
        let totalH = Self.headerHeight + Self.height
        let canvas = BackgroundView(frame: NSRect(x: 0, y: 0, width: totalW, height: totalH))
        let sidebar = SolidView(color: UI.sidebarBG)
        let vDivider = SolidView(color: UI.rowDivider)
        let nav = UI.vstack([], spacing: 5)
        let specs: [(Tab, String, String)] = [(.ai, "AI", "sparkles"), (.history, "记录", "clock.arrow.circlepath"),
                                              (.settings, "设置", "slider.horizontal.3")]
        for (tab, title, symbol) in specs {
            let item = NavigationButton()
            item.configure(title, symbol: symbol) { [weak self] in self?.select(tab.rawValue) }
            navItems[tab] = item
            nav.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: nav.widthAnchor).isActive = true
            item.heightAnchor.constraint(equalToConstant: 38).isActive = true
        }
        statusDot.setContentHuggingPriority(.required, for: .horizontal)
        statusDetail.lineBreakMode = .byTruncatingTail
        statusDetail.maximumNumberOfLines = 1
        statusDetail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusTitle.lineBreakMode = .byTruncatingTail
        let status = UI.vstack([statusTitle, statusDetail], spacing: 4)
        for label in [statusTitle, statusDetail] {
            label.widthAnchor.constraint(equalTo: status.widthAnchor).isActive = true
        }
        let statusRow = NSView()
        statusButton.setContent(statusRow, inset: 9)
        let arrow = NavigationButton.chevron()
        for child in [statusDot, status, arrow] {
            child.translatesAutoresizingMaskIntoConstraints = false
            statusRow.addSubview(child)
        }
        NSLayoutConstraint.activate([
            statusDot.centerYAnchor.constraint(equalTo: statusTitle.centerYAnchor),
            statusDot.leadingAnchor.constraint(equalTo: statusRow.leadingAnchor),
            status.leadingAnchor.constraint(equalTo: statusRow.leadingAnchor, constant: 17),
            status.topAnchor.constraint(equalTo: statusRow.topAnchor),
            status.bottomAnchor.constraint(equalTo: statusRow.bottomAnchor),
            status.trailingAnchor.constraint(equalTo: arrow.leadingAnchor, constant: -5),
            arrow.widthAnchor.constraint(equalToConstant: 10),
            arrow.trailingAnchor.constraint(equalTo: statusRow.trailingAnchor),
            arrow.centerYAnchor.constraint(equalTo: statusRow.centerYAnchor),
        ])
        statusButton.onAction { [weak self] _ in
            guard let self else { return }
            if self.host?.voiceStatus == .paused { self.host?.resumeVoiceInput() }
            else { self.select(Tab.service.rawValue) }
        }
        let hairline = SolidView(color: UI.rowDivider)
        for child in [sidebar, vDivider, topBar, pageHost] {
            child.translatesAutoresizingMaskIntoConstraints = false
            canvas.addSubview(child)
        }
        for child in [nav, statusButton] {
            child.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(child)
        }
        for child in [pageTitle, back, clear, hairline] {
            child.translatesAutoresizingMaskIntoConstraints = false
            topBar.addSubview(child)
        }
        back.isBordered = false
        back.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)
        back.imagePosition = .imageLeading
        back.contentTintColor = NavigationButton.accent
        back.onAction { [weak self] _ in
            if let parent = self?.activeTab?.parent { self?.select(parent.rawValue) }
        }
        clear.title = "清空"
        clear.isBordered = false
        clear.contentTintColor = .secondaryLabelColor
        clear.setAccessibilityLabel("清空听写记录")
        clear.onAction { [weak history] _ in history?.confirmClear() }

        titleLeading = pageTitle.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 28)
        titleCenter = pageTitle.centerXAnchor.constraint(equalTo: topBar.centerXAnchor)
        topHeight = topBar.heightAnchor.constraint(equalToConstant: Self.headerHeight)
        NSLayoutConstraint.activate([
            canvas.widthAnchor.constraint(equalToConstant: totalW),
            canvas.heightAnchor.constraint(equalToConstant: totalH),
            sidebar.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: canvas.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),
            nav.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
            nav.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -10),
            nav.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 52),
            statusButton.leadingAnchor.constraint(equalTo: nav.leadingAnchor),
            statusButton.trailingAnchor.constraint(equalTo: nav.trailingAnchor),
            statusButton.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -12),
            statusButton.heightAnchor.constraint(equalToConstant: 62),
            vDivider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            vDivider.topAnchor.constraint(equalTo: canvas.topAnchor),
            vDivider.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
            vDivider.widthAnchor.constraint(equalToConstant: 1),
            topBar.leadingAnchor.constraint(equalTo: vDivider.trailingAnchor),
            topBar.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            topBar.topAnchor.constraint(equalTo: canvas.topAnchor), topHeight,
            hairline.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),
            pageTitle.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            back.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 24),
            back.centerYAnchor.constraint(equalTo: pageTitle.centerYAnchor),
            clear.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -28),
            clear.centerYAnchor.constraint(equalTo: pageTitle.centerYAnchor),
            pageHost.leadingAnchor.constraint(equalTo: vDivider.trailingAnchor),
            pageHost.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            pageHost.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            pageHost.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),
        ])

        let root = NSViewController()
        root.view = canvas
        for tab in panes.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            if let pane = panes[tab] { root.addChild(pane) }
        }
        return root
    }

    private func build() {
        guard let host else { return }
        let root = makeContent(host: host)
        let w = WorkspaceWindow(contentViewController: root)
        w.title = "NB 输入法"
        w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.setContentSize(root.view.frame.size)
        w.center()
        window = w
        for name in [Notification.Name.voiceStatusChanged, .settingsChanged, .historyChanged, .aiDataChanged, .hotwordsChanged,
                     NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.window?.isVisible == true else { return }
                    if self.activeTab == .ai, [.aiDataChanged, .hotwordsChanged, NSApplication.didBecomeActiveNotification].contains(name) {
                        self.chat.refresh()
                    }
                    self.refreshStatus()
                }
            }
        }
    }

    private func refreshStatus() {
        guard let state = host?.voiceStatus else { return }
        let detail = state == .paused ? "恢复语音输入" : Hotkey.describe(Settings.current.hotkeyCodes)
        statusDot.textColor = state.color
        statusTitle.stringValue = state.title
        statusDetail.stringValue = detail
        statusButton.toolTip = state == .paused ? detail : state.title + " · " + detail + " · 连接与权限"
        statusButton.setAccessibilityLabel(statusButton.toolTip)
        if chat.warning != state.detail { chat.warning = state.detail }
        let hasDraft = !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || chat.quote != nil
        let waiting = chat.actions.contains { $0.id == "confirm" }
        navItems[.ai]?.hasReminder = activeTab != .ai && (hasDraft || waiting)
        if activeTab == .history { clear.isHidden = History.items.isEmpty }
        if activeTab == .settings { (panes[.settings] as? SettingsHomePane)?.refresh() }
    }

    func select(_ index: Int) {
        guard let tab = Tab(rawValue: index), topHeight != nil else { return }
        if tab == .ai {
            chat.showConversation()
            chat.refresh()
        }
        guard activeTab != tab else { return }
        window?.makeFirstResponder(nil)
        let oldPane = activeTab.flatMap { panes[$0] }
        oldPane?.viewWillDisappear()
        pageHost.subviews.forEach { $0.removeFromSuperview() }
        oldPane?.viewDidDisappear()
        activeTab = tab
        topBar.isHidden = tab == .ai
        topHeight.constant = tab == .ai ? 0 : Self.headerHeight
        titleCenter.isActive = false
        titleLeading.isActive = false
        if let parent = tab.parent {
            back.title = parent.title
            titleCenter.isActive = true
        } else {
            titleLeading.isActive = true
        }
        back.isHidden = tab.parent == nil
        pageTitle.stringValue = tab.title
        clear.isHidden = tab != .history || History.items.isEmpty
        let nextView: NSView
        if tab == .ai { nextView = chatView }
        else if let pane = panes[tab] { nextView = pane.view }
        else { return }
        nextView.translatesAutoresizingMaskIntoConstraints = false
        pageHost.addSubview(nextView)
        NSLayoutConstraint.activate([
            nextView.leadingAnchor.constraint(equalTo: pageHost.leadingAnchor),
            nextView.trailingAnchor.constraint(equalTo: pageHost.trailingAnchor),
            nextView.topAnchor.constraint(equalTo: pageHost.topAnchor),
            nextView.bottomAnchor.constraint(equalTo: pageHost.bottomAnchor),
        ])
        panes[tab]?.viewWillAppear()
        panes[tab]?.viewDidAppear()
        let selected: Tab = tab.parent == nil ? tab : .settings
        for (key, item) in navItems { item.selected = key == selected }
        refreshStatus()
    }

    func windowWillClose(_ n: Notification) {
        host?.cancelHotkeyCapture()
        if let pane = activeTab.flatMap({ panes[$0] }) {
            pane.viewWillDisappear()
            pane.view.removeFromSuperview()
            pane.viewDidDisappear()
        } else {
            pageHost.subviews.forEach { $0.removeFromSuperview() }
        }
        activeTab = nil
    }
}

// 菜单栏应用没有系统编辑菜单。仅将当前窗口的编辑快捷键交给其响应链。
private final class WorkspaceWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .function])
        if flags == .command, let key = event.charactersIgnoringModifiers {
            if key == "w" { performClose(nil); return true }
            let actions = ["a": "selectAll:", "c": "copy:", "v": "paste:", "x": "cut:", "z": "undo:"]
            if let name = actions[key], firstResponder?.tryToPerform(NSSelectorFromString(name), with: nil) == true { return true }
        } else if flags == [.shift, .command], event.charactersIgnoringModifiers?.lowercased() == "z",
                  firstResponder?.tryToPerform(NSSelectorFromString("redo:"), with: nil) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// 整行都是原生按钮，键盘和 VoiceOver 与鼠标共享同一路由。
final class NavigationButton: NSButton {
    static let accent = UI.dynamic(light: NSColor(hex: 0x5647BE), dark: NSColor(hex: 0xC2BAFF))
    private let label = UI.label("", size: 13)
    private let icon = NSImageView()
    private let detail = UI.label("", size: 12.5, color: UI.mutedInk)
    private var hover = false { didSet { needsDisplay = true } }
    var hasReminder = false {
        didSet {
            guard hasReminder != oldValue else { return }
            setAccessibilityLabel(hasReminder ? "AI，有草稿或待确认的建议" : label.stringValue)
            needsDisplay = true
        }
    }
    var selected = false {
        didSet {
            label.textColor = selected ? Self.accent : UI.titleInk
            label.font = .systemFont(ofSize: 14, weight: selected ? .semibold : .regular)
            icon.contentTintColor = selected ? Self.accent : UI.mutedInk
            setAccessibilitySelected(selected)
            needsDisplay = true
        }
    }

    static func chevron() -> NSImageView {
        let v = NSImageView()
        v.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        v.contentTintColor = UI.subtleInk
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        return v
    }

    func configure(_ title: String, symbol: String, disclosure: Bool = false, action: @escaping () -> Void) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        icon.contentTintColor = UI.mutedInk
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        label.stringValue = title
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        detail.lineBreakMode = .byTruncatingTail
        let views: [NSView] = [icon, label, spacer] + (disclosure ? [detail, Self.chevron()] : [])
        setContent(UI.hstack(views, spacing: 10), inset: disclosure ? 16 : 12)
        setAccessibilityLabel(title)
        onAction { _ in action() }
    }

    func setDetail(_ value: String) {
        detail.stringValue = value
        setAccessibilityLabel(value.isEmpty ? label.stringValue : label.stringValue + "，" + value)
    }

    func setContent(_ content: NSView, inset: CGFloat = 10) {
        title = ""
        isBordered = false
        addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func draw(_ dirty: NSRect) {
        if selected || hover || isHighlighted {
            let color = selected ? Self.accent.withAlphaComponent(0.13) : NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.09 : 0.045)
            color.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        if hasReminder {
            Self.accent.setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.width - 19, y: bounds.midY - 3, width: 6, height: 6)).fill()
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
}

private final class SolidView: NSView {
    private let color: NSColor
    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirty: NSRect) { color.setFill(); bounds.fill() }
}

// MARK: - 每个标签页的底子

class Pane: NSViewController {
    let stack = NSStackView()
    var scrollsContent: Bool { false }

    override func loadView() {
        let v = BackgroundView()
        v.frame = NSRect(x: 0, y: 0, width: SettingsWindow.width, height: SettingsWindow.height)
        let content = scrollsContent ? scrollContent(in: v) : v
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
        ])
        if scrollsContent {
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24).isActive = true
        }
        view = v
        build()
    }

    private func scrollContent(in view: NSView) -> NSView {
        let scroll = NSScrollView(frame: view.bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let content = PaneDocumentView()
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = content
        view.addSubview(scroll)
        content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        return content
    }

    func build() {}

    func section(_ name: String) {
        add(UI.pad(UI.label(name, size: 12, weight: .medium, color: UI.mutedInk),
                   NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)), after: 7)
    }

    func note(_ text: String, after: CGFloat = 16) {
        add(UI.wrapping(text, size: 12, color: UI.mutedInk, width: SettingsWindow.inner), after: after)
    }

    func link(_ title: String, symbol: String, action: @escaping () -> Void) -> NavigationButton {
        let button = NavigationButton()
        button.configure(title, symbol: symbol, disclosure: true, action: action)
        button.heightAnchor.constraint(equalToConstant: 45).isActive = true
        return button
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(nil)
    }

    /// 加一块，after 是和下一块之间的距离
    func add(_ v: NSView, full: Bool = true, after: CGFloat = 16) {
        stack.addArrangedSubview(v)
        if full { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        stack.setCustomSpacing(after, after: v)
    }
}

private final class PaneDocumentView: NSView {
    override var isFlipped: Bool { true }
}

final class BackgroundView: NSView {
    override func draw(_ dirty: NSRect) {
        UI.windowBG.setFill()
        bounds.fill()
    }
}

// MARK: - 设置首页

private final class SettingsHomePane: Pane {
    override var scrollsContent: Bool { true }
    private weak var host: SettingsHost?
    var open: ((SettingsWindow.Tab) -> Void)?
    private var links: [SettingsWindow.Tab: NavigationButton] = [:]
    private var loginSwitch: NSSwitch!

    init(host: SettingsHost) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func build() {
        func row(_ tab: SettingsWindow.Tab, _ symbol: String) -> NSView {
            let view = link(tab.title, symbol: symbol) { [weak self] in self?.open?(tab) }
            links[tab] = view
            return view
        }
        section("输入")
        add(GroupView([row(.general, "keyboard"), row(.appearance, "paintpalette"), row(.polish, "waveform")]))
        section("AI")
        add(GroupView([row(.model, "sparkles"), row(.tuning, "book.closed"), row(.tools, "list.bullet.rectangle")]))
        section("系统")
        loginSwitch = UI.toggle(false) { [weak self] on in
            AppController.setLoginItem(on)
            self?.refresh()
        }
        let loginIcon = NSImageView()
        loginIcon.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        loginIcon.contentTintColor = UI.mutedInk
        loginIcon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        let loginTitle = UI.label("登录时启动")
        loginTitle.addGestureRecognizer(NSClickGestureRecognizer(target: loginSwitch, action: #selector(NSControl.performClick(_:))))
        loginSwitch.setAccessibilityLabel(loginTitle.stringValue)
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let login = UI.hstack([loginIcon, loginTitle, gap, loginSwitch], spacing: 10)
        login.edgeInsets = .init(top: 0, left: 16, bottom: 0, right: 16)
        login.heightAnchor.constraint(equalToConstant: 45).isActive = true
        add(GroupView([row(.service, "link"), login]), after: 0)
    }

    func refresh() {
        guard isViewLoaded else { return }
        let s = Settings.current
        links[.general]?.setDetail(Hotkey.describe(s.hotkeyCodes))
        links[.appearance]?.setDetail(s.capsuleSkin.title)
        links[.polish]?.setDetail(s.polishProvider == .local ? "本地 Q4" : "Flash")
        links[.model]?.setDetail(CustomLLM.hasAPIKey ? s.activeLLMModel : "内置 V4 Flash")
        let count = AIAssistant.MissingToolLogStore.load().count
        links[.tools]?.setDetail(count == 0 ? "" : "\(count) 条")
        links[.service]?.setDetail(host?.voiceStatus.title ?? "")
        loginSwitch.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}

// MARK: - 快捷键与声音

final class GeneralPane: Pane {
    override var scrollsContent: Bool { true }

    private weak var host: SettingsHost?
    private let mic = NSPopUpButton()
    private let caps = [KeyCap("", size: 12, pad: 9), KeyCap("", size: 12, pad: 9)]
    private var changeButtons: [NSButton] = []
    private var clearButton: NSButton!
    private var recordingSlot: Int?
    private let hotkeyHint = UI.label("", size: 11.5, color: UI.mutedInk)
    private var hotkeyHintBox: NSView!
    init(host: SettingsHost) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func build() {
        let s = Settings.current

        changeButtons = (0..<2).map { i in
            let b = UI.button("更换") { [weak self] in self?.startCapture(i) }
            b.controlSize = .small
            return b
        }
        clearButton = UI.button("清除") { [weak self] in
            Settings.current.hotkeyCode2 = nil
            self?.hotkeyHint.stringValue = "已清除备用快捷键"
            self?.hotkeyHint.textColor = UI.mutedInk
            self?.hotkeyHintBox.isHidden = false
            self?.refreshHotkeys()
        }
        clearButton.controlSize = .small
        section("听写快捷键")
        let hotkeyGroup = GroupView([
            UI.row("按住说话", nil,
                   UI.hstack([caps[0], changeButtons[0]], spacing: 8)),
            UI.row("备用快捷键", "可选，效果与主快捷键一致",
                   UI.hstack([caps[1], changeButtons[1], clearButton], spacing: 6)),
        ])
        hotkeyHintBox = UI.pad(hotkeyHint, NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4))
        hotkeyHintBox.isHidden = true
        let hotkeyBlock = UI.vstack([hotkeyGroup, hotkeyHintBox], spacing: 6)
        hotkeyGroup.widthAnchor.constraint(equalTo: hotkeyBlock.widthAnchor).isActive = true
        add(hotkeyBlock, after: 8)
        note("按住说话，松开输入。双击听写键，第二次按住说出 AI 要求。连续短按三次可重新输入上一句。", after: 22)
        section("麦克风与声音")
        refreshHotkeys()

        mic.widthAnchor.constraint(lessThanOrEqualToConstant: 312).isActive = true
        mic.cell?.lineBreakMode = .byTruncatingMiddle
        mic.controlSize = .regular
        mic.onAction { [weak self] _ in
            guard let self, let uid = self.mic.selectedItem?.representedObject as? String else { return }
            var cur = Settings.current
            cur.micUID = uid
            cur.micName = InputDevices.devices.first { $0.uid == uid }?.name ?? ""
            Settings.current = cur
        }
        reloadMics()
        NotificationCenter.default.addObserver(forName: InputDevices.catalogChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reloadMics()
        }
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.mic.selectedItem?.representedObject as? String != Settings.current.micUID else { return }
            self.reloadMics()
        }
        let audio = GroupView([
            UI.row("麦克风", nil, mic),
            UI.row("听写时降低媒体音量", "平滑静音，松开后自动恢复",
                   UI.toggle(s.pauseMedia) { Settings.current.pauseMedia = $0 }),
            UI.row("听写提示音", nil, UI.toggle(s.sounds) { Settings.current.sounds = $0 }),
        ])
        add(audio, after: 0)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reloadMics()
        refreshHotkeys()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        if recordingSlot != nil {
            host?.cancelHotkeyCapture()
            captured(nil)
        }
    }

    private func reloadMics() {
        let s = Settings.current
        let devices = InputDevices.devices
        mic.removeAllItems()
        func item(_ title: String, _ uid: String) {
            mic.addItem(withTitle: title)
            mic.lastItem?.representedObject = uid
        }
        item("跟随系统（\(InputDevices.defaultName ?? "无")）", "")
        mic.menu?.addItem(.separator())
        for d in devices { item(d.name, d.uid) }
        if !s.micUID.isEmpty, !devices.contains(where: { $0.uid == s.micUID }) {
            item("\(s.micName.isEmpty ? "选过的麦克风" : s.micName)（未连接）", s.micUID)
        }
        mic.selectItem(at: mic.indexOfItem(withRepresentedObject: s.micUID))
    }

    private func refreshHotkeys() {
        let second = Settings.current.hotkeyCode2
        for i in 0..<2 where recordingSlot != i {
            caps[i].recording = false
            caps[i].text = i == 0 ? Hotkey.keyLabel(Settings.current.hotkeyCode) : second.map(Hotkey.keyLabel) ?? "未设"
        }
        caps[1].alphaValue = second == nil && recordingSlot != 1 ? 0.5 : 1
        changeButtons[1].title = second == nil ? "设置" : "更换"
        changeButtons.forEach { $0.isEnabled = recordingSlot == nil }
        clearButton.isHidden = second == nil
        clearButton.isEnabled = recordingSlot == nil
    }

    private func startCapture(_ slot: Int) {
        guard let host else { return }
        guard host.captureHotkey({ [weak self] code in self?.captured(code) }) else {
            hotkeyHint.stringValue = "请先在「系统设置 › 隐私与安全性 › 辅助功能」打开 NB 输入法"
            hotkeyHint.textColor = .systemOrange
            hotkeyHintBox.isHidden = false
            return
        }
        recordingSlot = slot
        caps[slot].recording = true
        caps[slot].text = "按下新键…"
        caps[slot].alphaValue = 1
        hotkeyHint.stringValue = "按下键盘按键或鼠标侧键；按 Esc 取消"
        hotkeyHint.textColor = UI.mutedInk
        hotkeyHintBox.isHidden = false
        refreshHotkeys()
    }

    private func captured(_ code: UInt16?) {
        guard let slot = recordingSlot else { return }
        recordingSlot = nil
        if let code {
            let other = slot == 0 ? Settings.current.hotkeyCode2 : Settings.current.hotkeyCode
            if code == other {
                hotkeyHint.stringValue = "\(Hotkey.keyName(code)) 已经是另一个快捷键了，请换一个"
                hotkeyHint.textColor = .systemRed
                hotkeyHintBox.isHidden = false
                NSSound.beep()
                refreshHotkeys()
                return
            }
            if slot == 0 { Settings.current.hotkeyCode = code } else { Settings.current.hotkeyCode2 = code }
            hotkeyHint.stringValue = "已设为 \(Hotkey.keyName(code))"
            hotkeyHint.textColor = UI.mutedInk
            hotkeyHintBox.isHidden = false
        } else {
            hotkeyHintBox.isHidden = true
        }
        refreshHotkeys()
    }
}

// MARK: - 润色与编辑

final class PolishPane: Pane {
    override var scrollsContent: Bool { true }
    private let polishDot = NSView()
    private let polishStatus = UI.label("", size: 11.5, color: UI.mutedInk)
    private let previousHint = UI.label("", size: 11.5, color: UI.mutedInk)
    private var previous: NSSwitch!
    private var period: NSSwitch!

    override func build() {
        let s = Settings.current
        polishDot.wantsLayer = true
        polishDot.layer?.cornerRadius = 3.5
        polishDot.widthAnchor.constraint(equalToConstant: 7).isActive = true
        polishDot.heightAnchor.constraint(equalToConstant: 7).isActive = true
        let provider = UI.segmented(["本地 Q4", "Flash"], selected: s.polishProvider == .local ? 0 : 1) { [weak self] idx in
            Settings.current.polishProvider = idx == 0 ? .local : .flash
            self?.updatePrevious()
            self?.checkPolishProvider()
        }
        let levels = Polish.Level.allCases
        func levelPicker(_ path: WritableKeyPath<Settings, Polish.Level>) -> NSSegmentedControl {
            UI.segmented(levels.map(\.name), selected: levels.firstIndex(of: s[keyPath: path]) ?? 1) { [weak self] i in
                Settings.current[keyPath: path] = levels[i]
                self?.updatePrevious()
            }
        }
        section("听写润色")
        add(GroupView([
            UI.row("润色引擎", "Flash 使用「云端模型」中的接口", UI.hstack([polishDot, polishStatus, provider], spacing: 8)),
            UI.row("去口误", "清理重复、改口与语气词", levelPicker(\.polishClean)),
            UI.row("理排版", "整理标点、分段与列表", levelPicker(\.polishFormat)),
        ]))
        section("编辑")
        period = UI.toggle(s.stripShortTrailingPeriod) { Settings.current.stripShortTrailingPeriod = $0 }
        previous = UI.toggle(s.referencePreviousSentence) { Settings.current.referencePreviousSentence = $0 }
        add(GroupView([
            UI.row("短句去句末句号", nil, period),
            UI.row("连续听写自动补逗号", "上一句末尾没有标点时衔接下一句", UI.toggle(s.commaBetween) { Settings.current.commaBetween = $0 }),
            UI.row("语音编辑选区", "短按或回车确认，长按继续改", UI.toggle(s.voiceEditing) { Settings.current.voiceEditing = $0 }),
            UI.row("参考上一句", "仅限能核实为同一份已保存的「文本编辑」文稿或 ChatGPT 网页会话",
                   UI.hstack([previousHint, previous], spacing: 8)),
        ]), after: 8)
        note("选中文字后按住听写键说出修改要求，松开预览。短按或回车确认，长按继续改。", after: 0)
        updatePrevious()
        // AI 对话中确认或撤销句号习惯时，已打开的原生设置也要同步。
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.period.state = Settings.current.stripShortTrailingPeriod ? .on : .off
        }
    }

    private func updatePrevious() {
        let s = Settings.current
        previous.isEnabled = s.polishProvider == .local && (s.polishClean != .off || s.polishFormat != .off)
        previousHint.stringValue = previous.isEnabled ? "" : "需启用本地 Q4 润色"
        previous.state = previous.isEnabled && s.referencePreviousSentence ? .on : .off
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        updatePrevious()
        if view.window != nil { checkPolishProvider() }
    }

    private func checkPolishProvider() {
        let provider = Settings.current.polishProvider
        polishStatus.stringValue = ""
        polishDot.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
        Polish.ping { [weak self] ok in
            guard provider == Settings.current.polishProvider else { return }
            self?.polishStatus.stringValue = ok ? "就绪" : "未连接"
            self?.polishDot.layer?.backgroundColor = (ok ? UI.green : UI.orange).cgColor
        }
    }

}

// MARK: - 历史

final class HistoryPane: Pane, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let search = NSSearchField()
    private let statsGroup = GroupView([])
    private let empty = UI.label("暂无听写记录", size: 14, weight: .medium)
    private let emptyDetail = UI.label("听写过的文字可以复制，也可以引用到 AI 对话。", size: 12, color: UI.mutedInk)
    private let metrics = (0..<3).map { _ in UI.label("", size: 18, weight: .semibold) }
    private var rows: [HistoryEntry] = []
    var onQuote: ((HistoryEntry) -> Void)?
    var onClear: (() -> Void)?

    override func build() {
        let labels = ["今日听写", "听写字数", "平均录音时长"]
        let columns = metrics.enumerated().map { index, metric in
            UI.vstack([UI.label(labels[index], size: 11.5, color: UI.mutedInk), metric], spacing: 3, align: .centerX)
        }
        let stats = UI.hstack(columns, spacing: 0)
        stats.distribution = .fillEqually
        stats.edgeInsets = NSEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        statsGroup.add(stats)
        add(statsGroup, after: 12)
        search.placeholderString = "搜索听写内容或应用"
        search.sendsSearchStringImmediately = true
        search.onAction { [weak self] _ in self?.reload() }
        add(search, after: 12)

        let col = NSTableColumn(identifier: .init("c"))
        col.width = SettingsWindow.inner
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.usesAutomaticRowHeights = true
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        scroll.setContentCompressionResistancePriority(.init(1), for: .vertical)
        let group = GroupView([scroll])
        let hint = UI.vstack([empty, emptyDetail], spacing: 6, align: .centerX)
        hint.translatesAutoresizingMaskIntoConstraints = false
        group.addSubview(hint)
        hint.centerXAnchor.constraint(equalTo: group.centerXAnchor).isActive = true
        hint.centerYAnchor.constraint(equalTo: group.centerYAnchor).isActive = true
        add(group, after: 10)
        note("本机保留最近 \(History.limit) 条听写、\(Recordings.limit) 段录音。引用只会放进 AI 草稿。", after: 0)
        stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -20).isActive = true
        reload()
        NotificationCenter.default.addObserver(forName: .historyChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.view.window?.isVisible == true else { return }
            self.reload()
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reload()
    }

    private func reload() {
        let noHistory = History.items.isEmpty
        statsGroup.isHidden = noHistory
        search.isHidden = noHistory
        if noHistory { search.stringValue = "" }
        let today = History.items.filter { Calendar.current.isDateInToday($0.date) }
        let measured = today.map(\.seconds).filter { $0 > 0 }
        metrics[0].stringValue = "\(today.count) 次"
        metrics[1].stringValue = "\(today.reduce(0) { $0 + $1.text.count }) 字"
        metrics[2].stringValue = measured.isEmpty ? "—" : String(format: "%.1f 秒", measured.reduce(0, +) / Double(measured.count))
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        rows = q.isEmpty ? History.items : History.items.filter { $0.text.localizedCaseInsensitiveContains(q) || $0.app.localizedCaseInsensitiveContains(q) }
        empty.stringValue = q.isEmpty ? "暂无听写记录" : "没找到匹配记录"
        empty.isHidden = !rows.isEmpty
        emptyDetail.isHidden = !rows.isEmpty || !q.isEmpty
        table.reloadData()
    }

    func confirmClear() {
        guard !History.items.isEmpty, let w = view.window else { return }
        let ids = History.items.map(\.id)
        let a = NSAlert()
        a.messageText = "清空全部 \(ids.count) 条听写记录？"
        a.informativeText = "未写入的文字和草稿中的听写引用也会移除，清空后无法恢复。录音文件、改字日志、已发送的对话和记忆会保留。"
        a.addButton(withTitle: "取消")
        a.addButton(withTitle: "清空").hasDestructiveAction = true
        a.beginSheetModal(for: w) { [weak self] result in
            guard result == .alertSecondButtonReturn else { return }
            guard ids == History.items.map(\.id) else { self?.confirmClear(); return }
            HistoryCell.stopPlayback()
            History.clear()
            self?.onClear?()
            self?.search.stringValue = ""
            self?.reload()
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        HistoryCell.stopPlayback()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        HistoryCell(rows[row], width: SettingsWindow.inner, onQuote: onQuote)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let r = HistoryRowView()
        r.last = row == rows.count - 1
        return r
    }
}

private final class HistoryCell: NSTableCellView {
    private static var player: (name: String, sound: NSSound)?
    static func stopPlayback() {
        player?.sound.stop()
        player = nil
    }

    init(_ e: HistoryEntry, width: CGFloat, onQuote: ((HistoryEntry) -> Void)?) {
        super.init(frame: .zero)
        let date = History.when(e.date)
        var meta = date
        if e.seconds > 0 { meta += String(format: " · %.1f 秒", e.seconds) }
        if e.needsPasteRecovery { meta += " · 未写入" }
        else if let status = e.delivery.description { meta += " · " + status }
        if !e.app.isEmpty { meta += " · " + e.app }
        let info = UI.label(meta, size: 11.5, color: e.needsPasteRecovery ? .systemOrange : UI.mutedInk)
        info.lineBreakMode = .byTruncatingTail
        info.toolTip = meta
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let actions = UI.hstack([info, gap], spacing: 12)
        func action(_ title: String, symbol: String, perform: @escaping () -> Void) -> NSButton {
            let button = UI.button(title, perform)
            button.isBordered = false
            button.controlSize = .small
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageOnly
            button.contentTintColor = UI.mutedInk
            button.setAccessibilityLabel(title + " " + date + " 的听写")
            button.toolTip = title
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 22).isActive = true
            actions.addArrangedSubview(button)
            return button
        }
        if let name = e.audio, FileManager.default.fileExists(atPath: Recordings.url(name).path) {
            _ = action("回听", symbol: "speaker.wave.2") {
                let stopOnly = Self.player?.name == name && Self.player?.sound.isPlaying == true
                Self.stopPlayback()
                guard !stopOnly, let sound = NSSound(contentsOf: Recordings.url(name), byReference: true) else { return }
                Self.player = (name, sound)
                sound.play()
            }
        }
        let quote = action("引用", symbol: "quote.bubble") { onQuote?(e) }
        quote.imagePosition = .noImage
        quote.contentTintColor = NavigationButton.accent
        quote.toolTip = "引用到 AI 草稿"
        let copy = action("复制", symbol: "doc.on.doc") { Paster.copy(e.text) }
        quote.isEnabled = e.delivery != .waiting
        copy.isEnabled = e.delivery != .waiting
        let text = UI.wrapping(e.text, size: 13.5, color: UI.titleInk, width: width - 36)
        text.isSelectable = e.delivery != .waiting
        let lines = UI.vstack([actions, text], spacing: 5)
        if let edited = e.edited {
            let after = UI.wrapping("改成了：" + (edited.isEmpty ? "（已删除）" : edited), size: 12, color: UI.mutedInk, width: width - 36)
            after.isSelectable = true
            lines.addArrangedSubview(after)
        }
        lines.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lines)
        for child in lines.arrangedSubviews { child.widthAnchor.constraint(equalTo: lines.widthAnchor).isActive = true }
        NSLayoutConstraint.activate([
            lines.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            lines.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            lines.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            lines.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

private final class HistoryRowView: NSTableRowView {
    var last = false

    override func drawBackground(in dirtyRect: NSRect) {
        guard !last else { return }
        UI.rowDivider.setFill()
        NSRect(x: 16, y: bounds.maxY - 1, width: bounds.width - 32, height: 1 / (window?.backingScaleFactor ?? 2)).fill()
    }
}

// MARK: - 服务

final class ServicePane: Pane {
    override var scrollsContent: Bool { true }

    private weak var host: SettingsHost?
    private let badge = NSImageView()
    private let titleLabel = UI.label("", size: 13.5, weight: .semibold, color: UI.titleInk)
    private let sub = UI.label("", size: 12, color: UI.mutedInk)
    private var test: NSButton!
    private let micAccess = NSButton()
    private let keyboardAccess = NSButton()
    private let networkAccess = NSButton()
    private var gatewayRows: [NSView] = []
    private var sshRows: [NSView] = []
    private var legacyRows: [NSView] = []

    init(host: SettingsHost) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func build() {
        badge.widthAnchor.constraint(equalToConstant: 24).isActive = true
        section("听写服务")
        test = UI.button("测试连接") { [weak self] in
            if self?.host?.voiceStatus == .paused { self?.host?.resumeVoiceInput(); return }
            self?.sub.stringValue = "正在检测…"
            self?.host?.testConnection { _ in self?.refresh() }
        }
        test.controlSize = .small
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let card = UI.hstack([badge, UI.vstack([titleLabel, sub], spacing: 2), spacer, test], spacing: 12)
        card.edgeInsets = NSEdgeInsets(top: 12, left: 18, bottom: 12, right: 18)
        add(GroupView([card]), after: 10)

        let s = Settings.current
        let modeIndex = s.usesGateway ? 0 : (!s.tunnelHost.isEmpty ? 1 : 2)
        let gatewayField = field(s.gatewayOrigin) { value in
            if let valid = VoiceGateway.origin(value) { Settings.current.gatewayOrigin = valid }
        }
        let copyPub = UI.button("复制公钥") {
            if let pub = VoiceGateway.publicKeyBase64() { Paster.copy(pub) }
        }
        copyPub.controlSize = .small
        let shortFP = VoiceGateway.fingerprint().map { "指纹 " + String($0.prefix(12)) } ?? "首次连接自动生成设备密钥"
        let gatewayRow = UI.row("网关地址", "HTTPS 入口，不含路径或尾斜线", gatewayField)
        let keyRow = UI.row("设备公钥", shortFP, copyPub)

        let sshHost = field(!s.tunnelHost.isEmpty ? s.tunnelHost : "winrig") { Settings.current.tunnelHost = $0 }
        let hostField = field(s.serverHost) { Settings.current.serverHost = $0 }
        let port = field(String(s.serverPort)) { if let p = Int($0), (1...65535).contains(p) { Settings.current.serverPort = p } }
        let sshRow = UI.row("SSH 主机", "~/.ssh/config 中的主机名（需免密登录）", sshHost)
        let hostRow = UI.row("服务器", nil, hostField)
        let portRow = UI.row("端口", nil, port)

        gatewayRows = [gatewayRow, keyRow]
        sshRows = [sshRow]
        legacyRows = [hostRow, portRow]

        func applyModeVisibility(_ idx: Int) {
            gatewayRows.forEach { $0.isHidden = idx != 0 }
            sshRows.forEach { $0.isHidden = idx != 1 }
            legacyRows.forEach { $0.isHidden = idx == 0 }
        }
        applyModeVisibility(modeIndex)

        let mode = UI.segmented(["语音 V2", "SSH 隧道", "局域网直连"], selected: modeIndex) { i in
            var next = Settings.current
            if i == 0 {
                if let valid = VoiceGateway.origin(gatewayField.stringValue) { next.gatewayOrigin = valid }
                next.useGateway = true
            } else if i == 1 {
                next.useGateway = false
                next.tunnelHost = sshHost.stringValue.isEmpty ? "winrig" : sshHost.stringValue
            } else {
                next.useGateway = false
                next.tunnelHost = ""
            }
            Settings.current = next
            applyModeVisibility(i)
        }
        let connection = GroupView([
            UI.row("连接方式", "语音 V2 使用 Opus 压缩与断线续传；异常时可随时切回 SSH", mode),
            gatewayRow, keyRow, sshRow, hostRow, portRow,
        ])
        add(UI.disclosure("连接设置", content: connection), full: false, after: 18)
        add(connection, after: 18)

        section("系统权限")
        func permission(_ title: String, _ control: NSButton, _ pane: String) -> NSView {
            control.bezelStyle = .rounded
            control.controlSize = .small
            control.onAction { _ in
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
                    NSWorkspace.shared.open(url)
                }
            }
            return UI.row(title, "在系统设置中查看", control)
        }
        add(GroupView([
            permission("麦克风", micAccess, "Microphone"),
            permission("辅助功能", keyboardAccess, "Accessibility"),
            permission("本地网络", networkAccess, "LocalNetwork")
        ]), after: 8)
        note("辅助功能用于监听听写快捷键，并把听写结果输入到其他应用。", after: 20)
        section("关于")
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = (info?["CFBundleVersion"] as? String).map { "（build " + $0 + "）" } ?? ""
        let meta = UI.vstack([
            UI.label("NB 输入法 \(version)\(build)", size: 13, weight: .semibold, color: UI.titleInk),
            UI.label("Newbase Lab", size: 11.5, color: UI.mutedInk),
        ], spacing: 2)
        let aboutGap = NSView()
        aboutGap.setContentHuggingPriority(.init(1), for: .horizontal)
        let actions = UI.hstack([
            UI.button("日志") { NSWorkspace.shared.open(Log.url) },
            UI.button("配置") { NSWorkspace.shared.open(Settings.configURL) },
            UI.button("目录") { NSWorkspace.shared.open(Settings.dir) },
        ], spacing: 6)
        actions.arrangedSubviews.compactMap { $0 as? NSButton }.forEach { $0.controlSize = .small }
        let aboutRow = UI.hstack([meta, aboutGap, actions], spacing: 12)
        aboutRow.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        add(GroupView([aboutRow]), after: 0)
        refresh()
        for name in [Notification.Name.connectionChanged, .voiceStatusChanged, NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard self?.view.window?.isVisible == true else { return }
                self?.refresh()
            }
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
        if view.window != nil { host?.testConnection { [weak self] _ in self?.refresh() } }
    }

    private func field(_ v: String, _ f: @escaping (String) -> Void) -> NSTextField {
        let t = NSTextField(string: v)
        t.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        t.alignment = .right
        t.bezelStyle = .roundedBezel
        t.controlSize = .regular
        t.widthAnchor.constraint(equalToConstant: 208).isActive = true
        t.cell?.sendsActionOnEndEditing = true
        t.onAction { c in
            let v = (c as! NSTextField).stringValue.trimmingCharacters(in: .whitespaces)
            if !v.isEmpty { f(v) }
        }
        return t
    }

    private func refresh() {
        guard let host else { return }
        let s = Settings.current
        let ok = host.isConnected
        test.title = host.voiceStatus == .paused ? "恢复语音输入" : ok ? "重新检测" : "重新连接"
        micAccess.title = Onboarding.micOK ? "已允许" : "去开启"
        keyboardAccess.title = Onboarding.accessOK ? "已允许" : "去开启"
        networkAccess.title = host.needsLocalNetwork ? "去开启" : "在系统设置中查看"
        let sym = ok ? "checkmark" : "exclamationmark.triangle"
        badge.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .bold))
        badge.contentTintColor = ok ? .systemGreen : .systemOrange
        let modeText = s.usesGateway ? "V2 · Opus 压缩续传" : (!s.tunnelHost.isEmpty ? "SSH 隧道" : "局域网直连")
        titleLabel.stringValue = host.voiceStatus == .paused ? "听写已暂停" : ok ? "已连接 ITX" : "连接中断"
        if ok {
            let ms = host.latency.map { " · 延迟 \(Int($0.rounded())) 毫秒" } ?? ""
            sub.stringValue = modeText + ms
        } else {
            sub.stringValue = host.needsLocalNetwork
                ? "请在「系统设置 › 隐私与安全性 › 本地网络」打开 NB 输入法"
                : "\(modeText) · 正在重试；请检查 ITX 电源、网络与设备授权"
        }
    }
}

// MARK: - 模型来源

/// 自定义接口先编辑再启用，避免只改了地址就把现用密钥发给新地址。
private final class ModelPane: Pane, NSTextFieldDelegate {
    override var scrollsContent: Bool { true }
    private let baseURL = NSTextField()
    private let model = NSTextField()
    private let secure = NSSecureTextField()
    private let plain = NSTextField()
    private let eye = NSButton()
    private let status = UI.label("", size: 12, color: UI.mutedInk)
    private let custom = GroupView([])
    private var source: NSSegmentedControl!
    private var test: NSButton!
    private var save: NSButton!
    private var testID: UUID?

    override func build() {
        section("云端润色与选区改写")
        source = UI.segmented(["内置 V4 Flash", "自定义接口"], selected: CustomLLM.hasAPIKey ? 1 : 0) { [weak self] index in
            guard let self else { return }
            self.view.window?.makeFirstResponder(nil)
            if index == 0 && CustomLLM.hasAPIKey { self.confirmBuiltin() }
            else { self.update() }
        }
        add(GroupView([UI.row("模型来源", nil, source)]), after: 12)
        for field in [baseURL, model, secure, plain] {
            field.delegate = self
            field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            field.bezelStyle = .roundedBezel
            field.widthAnchor.constraint(equalToConstant: field == secure || field == plain ? 268 : 300).isActive = true
            field.cell?.lineBreakMode = .byTruncatingMiddle
        }
        baseURL.placeholderString = CustomLLM.defaultBaseURL
        model.placeholderString = CustomLLM.defaultModel
        secure.placeholderString = "填写 API Key"
        plain.placeholderString = secure.placeholderString
        eye.isBordered = false
        eye.widthAnchor.constraint(equalToConstant: 24).isActive = true
        eye.onAction { [weak self] _ in
            guard let self else { return }
            self.setRevealed(self.plain.isHidden)
        }
        setRevealed(false)
        baseURL.stringValue = Settings.current.llmBaseURL
        model.stringValue = Settings.current.llmModel
        secure.stringValue = CustomLLM.loadAPIKey()
        custom.add(UI.row("接口地址", "OpenAI 兼容的 HTTPS 接口地址", baseURL))
        custom.add(UI.row("模型名", nil, model))
        custom.add(UI.row("API Key", "只保存在 macOS 钥匙串", UI.hstack([secure, plain, eye], spacing: 8)))
        add(custom, after: 10)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        test = UI.button("测试接口") { [weak self] in self?.testConnection() }
        save = UI.button("保存并启用") { [weak self] in self?.applyCustom() }
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        add(UI.hstack([status, gap, test, save], spacing: 8))
        note("内置服务通过 ITX 使用 V4 Flash。自定义接口需兼容 OpenAI，地址和模型名留空时使用 DeepSeek 默认值。API Key 保存在系统钥匙串。")
        update()
    }

    private func setRevealed(_ reveal: Bool) {
        if reveal { plain.stringValue = secure.stringValue }
        else if !plain.isHidden { secure.stringValue = plain.stringValue; plain.stringValue = "" }
        secure.isHidden = reveal
        plain.isHidden = !reveal
        let title = reveal ? "隐藏 API Key" : "显示 API Key"
        eye.image = NSImage(systemSymbolName: reveal ? "eye.slash" : "eye", accessibilityDescription: title)
        eye.toolTip = title
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        setRevealed(false)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        update()
    }

    func controlTextDidChange(_ obj: Notification) { update() }

    private var key: String { (plain.isHidden ? secure : plain).stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var draft: Settings {
        var s = Settings.current
        s.llmBaseURL = baseURL.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        s.llmModel = model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return s
    }

    private func message(_ text: String, color: NSColor = UI.mutedInk) {
        status.stringValue = text
        status.toolTip = text
        status.textColor = color
    }

    private func update() {
        testID = nil
        let editing = source.selectedSegment == 1
        if !editing { setRevealed(false) }
        custom.isHidden = !editing
        save.isHidden = !editing
        let valid = CustomLLM.chatCompletionsURL(baseURL: draft.activeLLMBaseURL) != nil
        let saved = Settings.current
        let dirty = draft.llmBaseURL != saved.llmBaseURL || draft.llmModel != saved.llmModel || key != CustomLLM.loadAPIKey()
        save.isEnabled = dirty && valid && !key.isEmpty
        if editing {
            test.isEnabled = valid && !key.isEmpty && !dirty
            if !valid { message("请输入有效的 HTTPS 接口地址。", color: .systemOrange) }
            else if !CustomLLM.hasAPIKey { message("保存前继续使用内置 V4 Flash。") }
            else if dirty { message("保存前继续使用原接口。") }
            else { message("已启用 " + saved.activeLLMModel) }
        } else {
            // 内置接口的探活跟随当前润色引擎。不能把 Q4 的 /health 当作 Flash 的结果。
            test.isEnabled = saved.polishProvider == .flash
            message(test.isEnabled ? "通过 ITX 使用内置 V4 Flash。" : "在「润色与编辑」切到 Flash 后可测试内置接口。")
        }
    }

    private func saveKey(_ value: String) -> Bool {
        let oldValue = CustomLLM.loadAPIKey()
        guard value != oldValue else { return true }
        guard CustomLLM.saveAPIKey(value) else {
            // 持久化失败时同步撤回 CustomLLM 先更新的内存缓存。
            CustomLLM.saveAPIKey(oldValue, persistToKeychain: false)
            message("钥匙串更新失败，原配置已保留。", color: .systemOrange)
            return false
        }
        return true
    }

    private func applyCustom() {
        view.window?.makeFirstResponder(nil)
        let s = draft
        guard !key.isEmpty, CustomLLM.chatCompletionsURL(baseURL: s.activeLLMBaseURL) != nil, saveKey(key) else { return }
        Settings.current = s
        setRevealed(false)
        update()
    }

    private func confirmBuiltin() {
        source.selectedSegment = 1
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "切换到内置 V4 Flash？"
        alert.informativeText = "将从钥匙串移除自定义 API Key。接口地址和模型名会保留。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "切换并移除密钥").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertSecondButtonReturn, let self, self.saveKey("") else { return }
            self.setRevealed(false)
            self.secure.stringValue = ""
            self.source.selectedSegment = 0
            self.update()
        }
    }

    private func testConnection() {
        let id = UUID()
        testID = id
        test.isEnabled = false
        message("正在测试接口…")
        CustomLLM.testConnection { [weak self] ok, detail in
            guard let self, self.testID == id else { return }
            self.test.isEnabled = true
            self.message(detail, color: ok ? .systemGreen : .systemOrange)
        }
    }
}
