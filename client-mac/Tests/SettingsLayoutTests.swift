import Cocoa
private class Host: SettingsHost {
    var voiceStatus = MenuBar.Status.ready
    func resumeVoiceInput() { voiceStatus = .ready }
    var isConnected = true
    var needsLocalNetwork = false
    var latency: Double? = 23
    func testConnection(_ done: @escaping (Double?) -> Void) { done(latency) }
    func captureHotkey(_ done: @escaping (UInt16?) -> Void) -> Bool { false }
    func cancelHotkeyCapture() {}
}

@main enum SettingsLayoutTests {
    static func buttons(_ view: NSView) -> [NSButton] {
        view.subviews.flatMap { child in
            (child as? NSButton).map { [$0] } ?? buttons(child)
        }
    }

    @MainActor static func main() {
        _ = NSApplication.shared
        let host = Host()
        if CommandLine.arguments.contains("--chat-layout") {
            checkChatLayout(host)
            return
        }
        if CommandLine.arguments.contains("--preview") {
            let bar = MenuBar(recentEntries: { [] }, hotkeys: { [61, 62] },
                              captureDestination: { nil })
            bar.update(.init(status: .ready))
            let menu = bar.contextMenu()
            let header = menu.items.first!.view!
            let surface = CapsuleSurface()
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                func capture(_ view: NSView, _ id: String) {
                    view.appearance = NSAppearance(named: name)
                    view.layoutSubtreeIfNeeded()
                    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: rep)
                    let file = "build/\(id)-\(name.rawValue).png"
                    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
                }
                capture(header, "menu")
                for skin in CapsuleSkin.allCases {
                    surface.skin = skin
                    let view = surface.content
                    view.reset(to: .listening)
                    for i in 0..<48 {
                        view.target = Float(0.5 + 0.4 * sin(Double(i) * 0.3))
                        view.tick()
                    }
                    view.freeze()
                    surface.setFrameSize(view.desiredSize())
                    capture(surface, skin.rawValue)
                }
            }
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let controller = SettingsWindow(host: host)
            let root = controller.makeContent(host: host)
            let canvas = root.view
            canvas.appearance = NSAppearance(named: appearance)
            for tab in [SettingsWindow.Tab.settings, .general, .appearance, .polish, .service, .tuning, .model, .tools, .history] {
                controller.select(tab.rawValue)
                canvas.layoutSubtreeIfNeeded()
                let pane = root.children[tab.rawValue] as! Pane
                let stack = pane.stack
                precondition(stack.frame.width == SettingsWindow.inner)
                precondition(stack.frame.height > 0)
                if !pane.scrollsContent || [.settings, .appearance, .tuning, .polish].contains(tab) {
                    precondition(stack.frame.height <= SettingsWindow.height - 20)
                }
                if tab == .settings {
                    let routes = buttons(stack).compactMap { $0 as? NavigationButton }
                    precondition(routes.count == 7)
                    precondition(routes.allSatisfy { !$0.isHidden && $0.frame.height >= 40 })
                }
                if tab == .appearance {
                    let rows = (stack.arrangedSubviews.last as! GroupView).stack.arrangedSubviews
                    precondition(rows.count == 3 && rows.allSatisfy { $0.frame.height >= 54 })
                }
                if tab == .tuning, let card = stack.arrangedSubviews.compactMap({ $0 as? GroupView }).first {
                    let image = card.bitmapImageRepForCachingDisplay(in: card.bounds)!
                    card.cacheDisplay(in: card.bounds, to: image)
                    let fill = image.colorAt(x: image.pixelsWide / 2, y: 6)!.usingColorSpace(.sRGB)!
                    precondition((fill.brightnessComponent < 0.5) == (appearance == .darkAqua),
                                 "调优卡片底色须跟随窗口外观")
                }
                if CommandLine.arguments.contains("--preview"), ![.history, .tools, .model].contains(tab),
                   let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) {
                    canvas.cacheDisplay(in: canvas.bounds, to: rep)
                    let file = "build/preview-\(tab)-\(appearance.rawValue).png"
                    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
                }
                for button in buttons(stack) where ["连接设置", "模型接口"].contains(button.title) {
                    let before = stack.frame.height
                    _ = button.sendAction(button.action, to: button.target)
                    canvas.layoutSubtreeIfNeeded()
                    precondition(stack.frame.height > before)
                    _ = button.sendAction(button.action, to: button.target)
                    canvas.layoutSubtreeIfNeeded()
                    precondition(stack.frame.height == before)
                }
                print("PASS", appearance.rawValue, tab, stack.frame.size)
            }
            controller.chat.draft = "尚未发送的文字"
            controller.select(SettingsWindow.Tab.ai.rawValue)
            controller.chat.onRoute?(.history)
            canvas.layoutSubtreeIfNeeded()
            precondition(root.children[SettingsWindow.Tab.history.rawValue].view.superview != nil)
            controller.select(SettingsWindow.Tab.ai.rawValue)
            precondition(controller.chat.draft == "尚未发送的文字", "切到记录再回 AI 时保留草稿")
            controller.chat.onRoute?(.appearance)
            precondition(root.children[SettingsWindow.Tab.appearance.rawValue].view.superview != nil)
            controller.chat.onRoute?(.settings)
            precondition(root.children[SettingsWindow.Tab.settings.rawValue].view.superview != nil)
            print("PASS", appearance.rawValue, "AI routes and draft")
        }
    }

    /// A detached view misses the full-size title bar and the native size of popup labels.
    /// Use a new temporary HOME with CFFIXED_USER_HOME set to it and keychain access disabled.
    @MainActor private static func checkChatLayout(_ host: Host) {
        let env = ProcessInfo.processInfo.environment
        guard let home = env["HOME"], env["CFFIXED_USER_HOME"] == home, env["NBIME_DISABLE_KEYCHAIN"] == "1",
              home.hasPrefix("/tmp/") || home.hasPrefix("/private/tmp/"),
              Settings.dir.path == home + "/Library/Application Support/NBIME",
              !FileManager.default.fileExists(atPath: Settings.dir.path) else {
            fatalError("需要独立、空白的临时 HOME，并禁用钥匙串")
        }
        NSApp.setActivationPolicy(.prohibited)
        Settings.current.hotkeyCode = 1004
        Settings.current.hotkeyCode2 = 63
        precondition(Hotkey.keyLabel(63) == "Fn")
        func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let controller = SettingsWindow(host: host)
            let root = controller.makeContent(host: host)
            let canvas = root.view
            let window = NSWindow(contentViewController: root)
            window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.appearance = NSAppearance(named: appearance)
            window.isReleasedWhenClosed = false
            window.setContentSize(canvas.frame.size)
            controller.select(SettingsWindow.Tab.ai.rawValue)
            for state in ["home", "conversation"] {
                if state == "conversation" {
                    controller.chat.draft = "以后短句末尾保留句号"
                    controller.chat.send()  // Local punctuation rule, no model request.
                }
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
                window.layoutIfNeeded()
                canvas.layoutSubtreeIfNeeded()
                let controls = views(canvas)
                let shortcut = controls.compactMap { $0 as? NSTextField }.first { $0.stringValue == "鼠标侧键 5 或 Fn" }
                precondition(shortcut != nil && shortcut!.frame.width >= shortcut!.intrinsicContentSize.width,
                             "快捷键摘要应完整可见")
                for popup in controls.compactMap({ $0 as? NSPopUpButton }) {
                    precondition((28...SettingsWindow.headerHeight).contains(popup.frame.height),
                                 "原生菜单不得撑高页头或压缩引用按钮")
                }
                let rep = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds)!
                canvas.cacheDisplay(in: canvas.bounds, to: rep)
                let url = URL(fileURLWithPath: home).appendingPathComponent("\(state)-\(appearance.rawValue).png")
                try! rep.representation(using: .png, properties: [:])!.write(to: url)
                print("PASS", appearance.rawValue, state)
            }
            controller.chat.clearChat()
            window.close()
        }
    }
}
