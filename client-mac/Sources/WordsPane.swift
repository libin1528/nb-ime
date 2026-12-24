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

    private static let accentBlue = UI.dynamic(light: NSColor(hex: 0x1A73E8), dark: NSColor(hex: 0x669DF6))
    private static let dueBG = UI.dynamic(light: NSColor(hex: 0xF7FAFF), dark: NSColor(hex: 0x1E2534))

    override func build() {
        buildMemoryCard()
        add(memoryCard, after: 16)

        buildAgentCard()
        add(agentCard, after: 14)

        add(UI.footnote("记忆以纯文本保存在本机，修改后下次听写立即生效。", width: SettingsWindow.inner - 4), after: 0)

        reloadMemory()
        refreshStatus()

        NotificationCenter.default.addObserver(forName: .historyChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshStatus()
        }
        NotificationCenter.default.addObserver(forName: .hotwordsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reloadMemory()
            self?.refreshStatus()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard self?.view.window?.isVisible == true else { return }
            self?.reloadMemory()
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reloadMemory()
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
