// 记忆内容和修改入口统一放在 AI 对话中。这里只提供使用偏好、未处理日志和外部调优预览。
import Cocoa

final class WordsPane: Pane {
    enum Section { case privacy, tools, handoff }
    private let page: Section
    var onMemory: (() -> Void)?
    var onHandoff: (() -> Void)?
    override var scrollsContent: Bool { true }

    private var habits: NSSwitch?
    private var edits: NSSwitch?
    private let toolList = UI.vstack([], spacing: 0)
    private let toolCount = UI.label("", size: 13, weight: .medium)
    private var clearButton: NSButton?
    private var copyButton: NSButton?
    private var resetCopy: DispatchWorkItem?
    private let preview = NSTextView()
    private let status = UI.label("", size: 12, color: UI.mutedInk)
    private var previewRequest: UUID?

    init(section: Section = .privacy) {
        page = section
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func build() {
        switch page {
        case .privacy: buildPrivacy()
        case .tools: buildTools()
        case .handoff: buildHandoff()
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        switch page {
        case .privacy: refreshPrivacy()
        case .tools: reloadTools()
        case .handoff: refreshPreview()
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        previewRequest = nil
        resetCopy?.cancel()
        copyButton?.title = page == .handoff ? "复制提示词" : "复制报告"
        if page == .handoff { preview.string = "" }
    }

    private func buildPrivacy() {
        let s = Settings.current
        section("听写时")
        let rules = UI.toggle(s.aiSceneRulesEnabled) { Settings.current.aiSceneRulesEnabled = $0 }
        let track = UI.toggle(s.trackEdits) { Settings.current.trackEdits = $0 }
        habits = rules
        edits = track
        add(GroupView([
            UI.row("自动套用输入习惯", "按当前场景套用已保存的输入习惯", rules),
            UI.row("记录我对听写结果的修改", "用于发现经常改动的词语", track),
        ]), after: 8)
        note("改字记录保存在本机。关闭记录后不再收集新的修改，已有记录会保留。建议经你确认后才会加入记忆。", after: 20)
        add(GroupView([link("查看全部记忆", symbol: "book") { [weak self] in self?.onMemory?() }]), after: 24)
        note("对话记录保存在本机。发送消息时，当前 AI 服务会收到近期对话、引用和记忆。", after: 14)
        section("进阶")
        add(GroupView([link("与外部 Agent 调优", symbol: "doc.text") { [weak self] in self?.onHandoff?() }]), after: 8)
        note("预览调优提示词，自行决定是否复制。", after: 0)
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshPrivacy()
        }
    }

    private func refreshPrivacy() {
        habits?.state = Settings.current.aiSceneRulesEnabled ? .on : .off
        edits?.state = Settings.current.trackEdits ? .on : .off
    }

    private func buildTools() {
        let export = UI.button("复制报告") { [weak self] in
            self?.copy(AIAssistant.MissingToolLogStore.exportMarkdown(), title: "复制报告")
        }
        export.toolTip = "包含需求统计与最近 80 条请求的原文、时间和未处理原因"
        let clear = UI.button("清空日志") { [weak self] in self?.confirmClearTools() }
        export.controlSize = .small
        clear.controlSize = .small
        copyButton = export
        clearButton = clear
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        add(UI.hstack([toolCount, gap, export, clear], spacing: 10), after: 10)
        add(GroupView([toolList]), after: 10)
        note("这里的请求不会自动执行，也不会写进记忆。", after: 0)
        reloadTools()
        NotificationCenter.default.addObserver(forName: .aiDataChanged, object: nil, queue: .main) { [weak self] _ in
            guard self?.view.window?.isVisible == true else { return }
            self?.reloadTools()
        }
    }

    private func confirmClearTools() {
        let ids = AIAssistant.MissingToolLogStore.load().map(\.id)
        guard !ids.isEmpty, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "清空 AI 未处理日志？"
        alert.informativeText = "将删除本机的 \(ids.count) 条未处理请求，清空后无法恢复。已保存的记忆不受影响。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清空日志").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertSecondButtonReturn else { return }
            guard ids == AIAssistant.MissingToolLogStore.load().map(\.id) else { self?.confirmClearTools(); return }
            AIAssistant.MissingToolLogStore.clear()
        }
    }

    private func reloadTools() {
        toolList.arrangedSubviews.forEach {
            toolList.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        let items = AIAssistant.MissingToolLogStore.load()
        clearButton?.isHidden = items.isEmpty
        copyButton?.isHidden = items.isEmpty
        toolCount.stringValue = items.isEmpty ? "还没有未处理的请求" : "尚未接入的工具 · \(items.count) 条"
        func addRow(_ content: NSView) {
            let row = UI.pad(content, NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16))
            toolList.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: toolList.widthAnchor).isActive = true
        }
        let width = SettingsWindow.inner - 36
        guard !items.isEmpty else {
            addRow(UI.wrapping("遇到暂时缺少的工具，AI 会在这里记下需求。", width: width))
            return
        }
        let summary = NBAIMissingToolFormatter.summarize(items).prefix(5).map { "\($0.toolTitle) · \($0.count) 次" }
        addRow(UI.wrapping(summary.joined(separator: "     "), size: 13, color: NavigationButton.accent, width: width))
        let df = DateFormatter()
        df.dateFormat = "M 月 d 日 HH:mm"
        for item in items.prefix(6) {
            let divider = NSBox()
            divider.boxType = .separator
            toolList.addArrangedSubview(divider)
            divider.widthAnchor.constraint(equalTo: toolList.widthAnchor).isActive = true
            let time = UI.wrapping("\(df.string(from: item.date)) · \(item.toolTitle)", width: width)
            let request = UI.wrapping(item.userInstruction, size: 13.5, color: UI.titleInk, width: width)
            request.isSelectable = true
            addRow(UI.vstack([time, request, UI.wrapping(item.reason, width: width)], spacing: 4))
        }
        if items.count > 6 { addRow(UI.label("仅显示最近 6 条。复制报告可查看最近 80 条明细。", size: 12, color: UI.mutedInk)) }
    }

    private func buildHandoff() {
        section("提示词预览")
        preview.isEditable = false
        preview.isSelectable = true
        preview.drawsBackground = false
        preview.font = .systemFont(ofSize: 13)
        preview.textColor = UI.titleInk
        preview.textContainerInset = NSSize(width: 12, height: 12)
        preview.isVerticallyResizable = true
        preview.isHorizontallyResizable = false
        preview.autoresizingMask = [.width]
        preview.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = preview
        scroll.heightAnchor.constraint(equalToConstant: 326).isActive = true
        add(GroupView([scroll]), after: 10)
        note("提示词可能包含本机路径和改字示例。点击复制只会写入剪贴板，是否交给外部 Agent 由你决定。")
        let copy = UI.button("复制提示词") { [weak self] in
            guard let self, !self.preview.string.isEmpty else { return }
            self.copy(self.preview.string, title: "复制提示词")
        }
        copyButton = copy
        let record = UI.button("更新记录") {
            if FileManager.default.fileExists(atPath: Tuning.recordURL.path) {
                NSWorkspace.shared.open(Tuning.recordURL)
            }
        }
        record.isHidden = !FileManager.default.fileExists(atPath: Tuning.recordURL.path)
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        add(UI.hstack([status, gap, record, copy], spacing: 10), after: 0)
    }

    private func refreshPreview() {
        guard previewRequest == nil else { return }
        let request = UUID()
        previewRequest = request
        status.stringValue = "正在生成预览…"
        copyButton?.isEnabled = false
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let text = Tuning.prompt()
            let sample = Tuning.status()
            DispatchQueue.main.async {
                guard let self, self.previewRequest == request else { return }
                self.preview.string = text
                self.preview.scrollToBeginningOfDocument(nil)
                self.status.stringValue = "听写 \(sample.inputs) 句 · 手动修改 \(sample.edited) 句"
                self.status.toolTip = sample.detail
                self.copyButton?.isEnabled = !text.isEmpty
            }
        }
    }

    private func copy(_ value: String, title: String) {
        NSPasteboard.general.clearContents()
        let success = NSPasteboard.general.setString(value, forType: .string)
        copyButton?.title = success ? "已复制" : "复制失败"
        resetCopy?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.copyButton?.title = title }
        resetCopy = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }
}
