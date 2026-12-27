// 记忆页（0.4.0）：以「当前记忆 + 与 Agent 一起更新」取代旧版手动词库管理。
// 保持极简两卡结构，透明展示 memory.md 内容，修改后热生效、无需重启。

import Cocoa

final class WordsPane: Pane {
    override var scrollsContent: Bool { true }

    private let memoryCard = GroupView([])
    private let memoryMeta = UI.label("", size: 12, color: UI.mutedInk)
    private let memoryScroll = NSScrollView()
    private let memoryTextView = NSTextView()
    private var editButton: NSButton!

    private let agentCard = GroupView([])
    private let statusDot = NSView()
    private let statusTitle = UI.label("与 Agent 更新记忆", size: 13.5, weight: .semibold, color: UI.titleInk)
    private let statusDetail = UI.label("等待新的使用样本", size: 12, color: UI.mutedInk)
    private var copyButton: NSButton!
    private var recordButton: NSButton!
    private var copyResetWork: DispatchWorkItem?

    // 新增：输入习惯（场景规则）与缺工具日志（与移动端统一能力）
    private let habitsCard = GroupView([])
    private let habitsMeta = UI.label("", size: 12, color: UI.mutedInk)
    private let habitsList = UI.vstack([], spacing: 0)

    private let missingCard = GroupView([])
    private let missingMeta = UI.label("", size: 12, color: UI.mutedInk)
    private let missingList = UI.vstack([], spacing: 0)
    private var exportMissingButton: NSButton!
    private var clearMissingButton: NSButton!
    private var exportResetWork: DispatchWorkItem?

    private static let accentBlue = UI.dynamic(light: NSColor(hex: 0x6B5CE0), dark: NSColor(hex: 0xB3A6FA))
    private static let dueBG = UI.dynamic(light: NSColor(hex: 0xF7F6FF), dark: NSColor(hex: 0x201E30))

    override func build() {
        buildMemoryCard()
        add(memoryCard, after: 16)

        buildHabitsCard()
        add(habitsCard, after: 16)

        buildMissingToolsCard()
        add(missingCard, after: 16)

        buildAgentCard()
        add(agentCard, after: 14)

        add(UI.footnote("记忆、输入习惯与缺工具日志均保存在本机，修改后下次听写与 AI 模式立即生效。", width: SettingsWindow.inner - 4), after: 0)

        reloadMemory()
        reloadHabits()
        reloadMissingTools()
        refreshStatus()

        NotificationCenter.default.addObserver(forName: .historyChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshStatus()
        }
        NotificationCenter.default.addObserver(forName: .hotwordsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reloadMemory()
            self?.refreshStatus()
        }
        NotificationCenter.default.addObserver(forName: .aiDataChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reloadHabits()
            self?.reloadMissingTools()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard self?.view.window?.isVisible == true else { return }
            self?.reloadMemory()
            self?.reloadHabits()
            self?.reloadMissingTools()
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reloadMemory()
        reloadHabits()
        reloadMissingTools()
        refreshStatus()
    }

    // MARK: - 上卡：当前记忆

    private func buildMemoryCard() {
        editButton = UI.button("编辑") { [weak self] in self?.openMemoryFile() }
        editButton.controlSize = .small

        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = UI.hstack([
            UI.label("当前记忆", size: 13.5, weight: .semibold, color: UI.titleInk),
            memoryMeta,
            gap,
            editButton,
        ], spacing: 8)
        header.alignment = .centerY
        header.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 12, right: 16)

        memoryTextView.isEditable = false
        memoryTextView.isSelectable = true
        memoryTextView.drawsBackground = false
        memoryTextView.textContainerInset = NSSize(width: 14, height: 12)
        memoryTextView.isVerticallyResizable = true
        memoryTextView.isHorizontallyResizable = false
        memoryTextView.autoresizingMask = [.width]
        memoryTextView.textContainer?.widthTracksTextView = true

        memoryScroll.drawsBackground = false
        memoryScroll.hasVerticalScroller = true
        memoryScroll.autohidesScrollers = true
        memoryScroll.scrollerStyle = .overlay
        memoryScroll.documentView = memoryTextView
        memoryScroll.heightAnchor.constraint(equalToConstant: 244).isActive = true

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        let content = UI.vstack([header, divider, memoryScroll], spacing: 0)
        memoryCard.add(content)
        header.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        divider.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        memoryScroll.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }

    func reloadMemory() {
        let text = MemoryStore.load()
        if text.isEmpty {
            memoryMeta.stringValue = "尚未建立"
            let para = NSMutableParagraphStyle()
            para.lineSpacing = 5
            memoryTextView.textStorage?.setAttributedString(NSAttributedString(
                string: "还没有记忆。\n点击下方「复制给 Agent」，让它读一遍你的使用记录，帮你记住说话习惯、常用人名和近期工作。",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12.5),
                    .foregroundColor: UI.mutedInk,
                    .paragraphStyle: para,
                ]
            ))
            return
        }

        let datePart: String = {
            guard let m = MemoryStore.lastModified() else { return "" }
            let f = DateFormatter()
            f.dateFormat = "MM-dd"
            return "更新于 \(f.string(from: m)) · "
        }()
        memoryMeta.stringValue = "\(datePart)\(text.count) 字"
        memoryTextView.textStorage?.setAttributedString(renderMemory(text))
    }

    private func renderMemory(_ text: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let lines = text.components(separatedBy: .newlines)

        let headingPara = NSMutableParagraphStyle()
        headingPara.paragraphSpacingBefore = 10
        headingPara.paragraphSpacing = 4

        let firstHeadingPara = NSMutableParagraphStyle()
        firstHeadingPara.paragraphSpacingBefore = 0
        firstHeadingPara.paragraphSpacing = 4

        let bodyPara = NSMutableParagraphStyle()
        bodyPara.lineSpacing = 4
        bodyPara.paragraphSpacing = 4
        bodyPara.headIndent = 12

        var seenHeading = false
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#") {
                let title = line.drop(while: { $0 == "#" || $0 == " " })
                let p = seenHeading ? headingPara : firstHeadingPara
                seenHeading = true
                out.append(NSAttributedString(string: "\(title)\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: UI.titleInk,
                    .paragraphStyle: p,
                ]))
            } else {
                let cleaned = line.hasPrefix("- ") ? "•  " + line.dropFirst(2) : line
                out.append(NSAttributedString(string: "\(cleaned)\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 12.5),
                    .foregroundColor: UI.mutedInk,
                    .paragraphStyle: bodyPara,
                ]))
            }
        }
        return out
    }

    private func openMemoryFile() {
        let url = MemoryStore.url
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: Settings.dir, withIntermediateDirectories: true)
            let template = """
            ## 常用人名与角色
            - （在这里写经常提到的同事、朋友或 Agent 名称与角色）

            ## 表达与场景习惯
            - （在这里写你的说话习惯、断句或不同场景的语气偏好）

            ## 近期工作背景与消歧
            - （在这里写近期活跃的项目名、缩写或版本号含义）
            """
            try? template.write(to: url, atomically: true, encoding: .utf8)
            reloadMemory()
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - 中卡 1：输入习惯（场景规则，听写命中自动格式化）

    private func buildHabitsCard() {
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = UI.hstack([
            UI.label("输入习惯", size: 13.5, weight: .semibold, color: UI.titleInk),
            habitsMeta,
            gap,
        ], spacing: 8)
        header.alignment = .centerY
        header.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 12, right: 16)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        let content = UI.vstack([header, divider, habitsList], spacing: 0)
        habitsCard.add(content)
        header.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        divider.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        habitsList.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }

    private func reloadHabits() {
        habitsList.arrangedSubviews.forEach {
            habitsList.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        let rules = AIAssistant.SceneRuleStore.load()
        habitsMeta.stringValue = rules.isEmpty ? "暂无" : "\(rules.filter(\.enabled).count)/\(rules.count) 项开启"
        if rules.isEmpty {
            let empty = UI.wrapping(
                "选中一段范例后长按热键，或双击长按说「以后记账都按这个格式」，AI 会自动提炼并在普通听写命中时生效。",
                size: 12, color: UI.mutedInk, width: SettingsWindow.inner - 36
            )
            let box = UI.pad(empty, NSEdgeInsets(top: 12, left: 16, bottom: 14, right: 16))
            habitsList.addArrangedSubview(box)
            box.widthAnchor.constraint(equalTo: habitsList.widthAnchor).isActive = true
            return
        }

        for (idx, rule) in rules.enumerated() {
            if idx > 0 {
                let sep = NSBox()
                sep.boxType = .separator
                sep.translatesAutoresizingMaskIntoConstraints = false
                habitsList.addArrangedSubview(sep)
                sep.widthAnchor.constraint(equalTo: habitsList.widthAnchor).isActive = true
            }
            let title = UI.label(rule.name, size: 13, weight: .semibold, color: UI.titleInk)
            let subText = rule.exampleOutput.isEmpty
                ? rule.cleanTrigger
                : "\(rule.cleanTrigger) → \(rule.exampleOutput)"
            let sub = UI.wrapping(subText, size: 12, color: UI.mutedInk, width: SettingsWindow.inner - 140)
            let left = UI.vstack([title, sub], spacing: 3)

            let toggle = UI.toggle(rule.enabled) { _ in
                AIAssistant.SceneRuleStore.toggle(id: rule.id)
            }
            let del = UI.button("删除") {
                AIAssistant.SceneRuleStore.delete(id: rule.id)
            }
            del.controlSize = .small

            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            let row = UI.hstack([left, spacer, toggle, del], spacing: 10)
            row.alignment = .centerY
            row.edgeInsets = NSEdgeInsets(top: 11, left: 16, bottom: 11, right: 16)
            habitsList.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: habitsList.widthAnchor).isActive = true
        }
    }

    // MARK: - 中卡 2：缺工具日志（与移动端统一记录 Agent 无法执行的外部能力需求）

    private func buildMissingToolsCard() {
        exportMissingButton = UI.button("复制报告") { [weak self] in
            let md = AIAssistant.MissingToolLogStore.exportMarkdown()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(md, forType: .string)
            self?.exportMissingButton.title = "已复制"
            self?.exportResetWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.exportMissingButton.title = "复制报告" }
            self?.exportResetWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
        }
        exportMissingButton.controlSize = .small

        clearMissingButton = UI.button("清空") {
            AIAssistant.MissingToolLogStore.clear()
        }
        clearMissingButton.controlSize = .small

        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = UI.hstack([
            UI.label("缺工具日志", size: 13.5, weight: .semibold, color: UI.titleInk),
            missingMeta,
            gap,
            exportMissingButton,
            clearMissingButton,
        ], spacing: 8)
        header.alignment = .centerY
        header.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 12, right: 16)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        let content = UI.vstack([header, divider, missingList], spacing: 0)
        missingCard.add(content)
        header.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        divider.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        missingList.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
    }

    private func reloadMissingTools() {
        missingList.arrangedSubviews.forEach {
            missingList.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        let items = AIAssistant.MissingToolLogStore.load()
        let summaries = NBAIMissingToolFormatter.summarize(items)
        exportMissingButton.isHidden = items.isEmpty
        clearMissingButton.isHidden = items.isEmpty
        missingMeta.stringValue = items.isEmpty ? "暂无" : "\(items.count) 条"

        if items.isEmpty {
            let empty = UI.wrapping(
                "向 AI 提出需要实时汇率、设闹钟、查天气、读屏等当前未接入工具的需求时，AI 会拒绝编造并自动记在这里。",
                size: 12, color: UI.mutedInk, width: SettingsWindow.inner - 36
            )
            let box = UI.pad(empty, NSEdgeInsets(top: 12, left: 16, bottom: 14, right: 16))
            missingList.addArrangedSubview(box)
            box.widthAnchor.constraint(equalTo: missingList.widthAnchor).isActive = true
            return
        }

        // 顶部一行展示高频缺失能力排行
        let topText = summaries.prefix(5).map { "\($0.toolTitle) ×\($0.count)" }.joined(separator: "   ")
        let topLabel = UI.wrapping("频次排行：\(topText)", size: 12, color: Self.accentBlue, width: SettingsWindow.inner - 36)
        let topBox = UI.pad(topLabel, NSEdgeInsets(top: 10, left: 16, bottom: 8, right: 16))
        missingList.addArrangedSubview(topBox)
        topBox.widthAnchor.constraint(equalTo: missingList.widthAnchor).isActive = true

        let df = DateFormatter()
        df.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        df.dateFormat = "MM-dd HH:mm"

        for item in items.prefix(6) {
            let sep = NSBox()
            sep.boxType = .separator
            sep.translatesAutoresizingMaskIntoConstraints = false
            missingList.addArrangedSubview(sep)
            sep.widthAnchor.constraint(equalTo: missingList.widthAnchor).isActive = true

            let line1 = UI.label("\(df.string(from: item.date))  ·  \(item.toolTitle)（\(item.toolName)）",
                                 size: 11.5, weight: .medium, color: UI.mutedInk)
            let line2 = UI.wrapping("「\(item.userInstruction)」— \(item.reason)",
                                    size: 12.5, color: UI.titleInk, width: SettingsWindow.inner - 36)
            let row = UI.vstack([line1, line2], spacing: 3)
            let box = UI.pad(row, NSEdgeInsets(top: 9, left: 16, bottom: 9, right: 16))
            missingList.addArrangedSubview(box)
            box.widthAnchor.constraint(equalTo: missingList.widthAnchor).isActive = true
        }
    }

    // MARK: - 下卡：与 Agent 一起更新

    private func buildAgentCard() {
        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 4
        statusDot.layer?.backgroundColor = UI.green.cgColor
        statusDot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        statusDot.heightAnchor.constraint(equalToConstant: 8).isActive = true

        copyButton = UI.button("复制给 Agent", primary: true) { [weak self] in self?.copyTuningPrompt() }
        recordButton = UI.button("记录") {
            let url = FileManager.default.fileExists(atPath: Tuning.recordURL.path)
                ? Tuning.recordURL
                : Tuning.sourceDir.map { URL(fileURLWithPath: $0 + "/docs/tune-with-agent.md") } ?? Settings.dir
            NSWorkspace.shared.open(url)
        }
        recordButton.controlSize = .small

        let titleRow = UI.hstack([statusDot, statusTitle], spacing: 8)
        let left = UI.vstack([titleRow, statusDetail], spacing: 4)
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let actions = UI.hstack([recordButton, copyButton], spacing: 8)
        actions.alignment = .centerY

        let row = UI.hstack([left, gap, actions], spacing: 12)
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)

        agentCard.add(row)
        row.widthAnchor.constraint(equalTo: agentCard.widthAnchor).isActive = true
    }

    private var statusRefreshScheduled = false
    private var statusLoaded = false
    private var refreshAgain = false

    private func refreshStatus() {
        guard view.window?.isVisible == true || !statusLoaded else { return }
        guard !statusRefreshScheduled else { refreshAgain = true; return }
        statusRefreshScheduled = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let st = Tuning.status()
            DispatchQueue.main.async {
                guard let self else { return }
                self.statusRefreshScheduled = false
                self.applyStatus(st)
                if self.refreshAgain {
                    self.refreshAgain = false
                    self.refreshStatus()
                }
            }
        }
    }

    private func applyStatus(_ st: Tuning.Status) {
        statusLoaded = true
        statusTitle.stringValue = st.isDue ? "建议更新一轮记忆" : "与 Agent 更新记忆"
        statusTitle.toolTip = st.headline
        statusDetail.stringValue = "听写 \(st.inputs) 句 · 手动修改 \(st.edited) 句"
        statusDetail.toolTip = st.detail
        agentCard.fillColor = st.isDue ? Self.dueBG : UI.cardBG
        statusDot.layer?.backgroundColor = (st.isDue ? Self.accentBlue : UI.green).cgColor
    }

    private func copyTuningPrompt() {
        let prompt = Tuning.prompt()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        Log.w("从记忆页复制了 Agent 更新提示词")
        copyButton.title = "已复制"
        copyResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.copyButton.title = "复制给 Agent" }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }
}
