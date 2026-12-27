// 在干净的临时 HOME 运行，HOME 与 CFFIXED_USER_HOME 必须指向同一临时目录。
// 验证设置只提供对话记忆入口，调优预览不写入底层记忆。
import Cocoa

@main enum LearningPaneTests {
    private static var passed = 0

    @MainActor static func main() throws {
        let variables = ProcessInfo.processInfo.environment
        let fm = FileManager.default
        guard let home = variables["CFFIXED_USER_HOME"], home == variables["HOME"],
              home.hasPrefix("/tmp/") || home.hasPrefix("/private/tmp/"),
              Settings.dir.resolvingSymlinksInPath() == URL(fileURLWithPath: home)
                .appendingPathComponent("Library/Application Support/NBIME").resolvingSymlinksInPath(),
              !fm.fileExists(atPath: Settings.dir.path) else {
            print("SKIP: 需要独立、空白的临时 HOME")
            return
        }
        _ = NSApplication.shared
        try fm.createDirectory(at: EditLog.dir, withIntermediateDirectories: true)

        let pane = WordsPane()
        let panel = NSPanel(contentRect: pane.view.bounds, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.contentView = pane.view
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }

        func controls(_ v: NSView) -> [NSButton] {
            if let b = v as? NSButton { return [b] }
            return v.subviews.flatMap(controls)
        }
        func textViews(_ v: NSView) -> [NSTextView] {
            if let t = v as? NSTextView { return [t] }
            return v.subviews.flatMap(textViews)
        }
        func check(_ ok: Bool, _ label: String) {
            guard ok else { print("FAIL:", label); exit(1) }
            passed += 1
        }

        pane.view.layoutSubtreeIfNeeded()
        let links = controls(pane.view).compactMap { $0 as? NavigationButton }
        let btns = controls(pane.view).map(\.title)
        check(!btns.contains("编辑") && !btns.contains("管理词库"), "不暴露手动编辑记忆或词库的按钮")
        check(!btns.contains("复制提示词"), "复制需先查看预览")
        var memory = 0, handoff = 0
        pane.onMemory = { memory += 1 }
        pane.onHandoff = { handoff += 1 }
        for button in links { _ = button.sendAction(button.action, to: button.target) }
        check(memory == 1 && handoff == 1, "记忆与外部调优分别路由")
        let mem = "## 常用人名与角色\n- joe（全小写）：研发协作同事。\n"
        try mem.write(to: MemoryStore.url, atomically: true, encoding: .utf8)
        let agent = WordsPane(section: .handoff)
        agent.view.layoutSubtreeIfNeeded()
        agent.viewWillAppear()
        let tv = textViews(agent.view).first
        let deadline = Date().addingTimeInterval(4)
        while tv?.string.isEmpty == true && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        check(tv?.string == Tuning.prompt() && tv?.isEditable == false, "调优提示词可预览，不允许直接改写")
        let file = try String(contentsOf: MemoryStore.url, encoding: .utf8)
        check(file == mem, "预览不改动记忆")
        let logs = WordsPane(section: .tools)
        logs.view.layoutSubtreeIfNeeded()
        let visible = controls(logs.view).filter { !$0.isHidden }.map(\.title)
        check(!visible.contains("清空日志") && !visible.contains("复制报告"), "空日志不可清空或复制")

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            pane.view.appearance = NSAppearance(named: appearance)
            pane.view.layoutSubtreeIfNeeded()
            check(pane.stack.frame.height > 0 && pane.stack.frame.height <= SettingsWindow.height - 20,
                  "记忆页在 \(appearance.rawValue) 下布局不溢出")
        }
        print("LearningPane: \(passed) passed, 0 failed")
    }
}
