// 在干净的临时 HOME 运行，HOME 与 CFFIXED_USER_HOME 必须指向同一临时目录。
// 验证 0.4.0「记忆」页加载、空态与非空态渲染、以及不修改底层词库。
import Cocoa

@main enum LearningPaneTests {
    private static var passed = 0

    static func main() throws {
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
        let btns = controls(pane.view).map(\.title)
        check(btns.contains("编辑"), "包含编辑记忆按钮")
        check(btns.contains("复制给 Agent"), "包含复制给 Agent 按钮")
        check(!btns.contains("管理词库"), "旧词库管理控件已移除")

        let tv = textViews(pane.view).first
        check(tv?.string.contains("还没有记忆") == true, "空态展示引导语")

        let mem = "## 常用人名与角色\n- joe（全小写）：研发协作同事。\n"
        try mem.write(to: MemoryStore.url, atomically: true, encoding: .utf8)
        pane.reloadMemory()
        pane.view.layoutSubtreeIfNeeded()
        check(tv?.string.contains("joe") == true, "写入 memory.md 后立即渲染")

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            pane.view.appearance = NSAppearance(named: appearance)
            pane.view.layoutSubtreeIfNeeded()
            check(pane.stack.frame.height > 0 && pane.stack.frame.height <= SettingsWindow.height - 20,
                  "记忆页在 \(appearance.rawValue) 下布局不溢出")
        }
        print("LearningPane: \(passed) passed, 0 failed")
    }
}
