// 覆盖 Antigravity 越界/错位、微信无窗口、WebKit TextMarkerRange、非白名单 App 与安全红线的选区会话单测。
import Cocoa

@main enum SelectionSessionTests {
    static var passed = 0, failed = 0

    static func check(_ condition: Bool, _ label: String) {
        if condition { passed += 1 } else { failed += 1; print("FAIL: \(label)") }
    }

    static func main() {
        _ = NSApplication.shared

        // 1. Antigravity 越界选区（真实日志复现：range=256:5 valLen=13, range=37:4 valLen=20）
        do {
            let reading = SelectionSession.resolveReading(
                knownRange: NSRange(location: 256, length: 5),
                readSelectedText: { "Antigravity" },
                readMarkerSelectedText: { nil },
                readCharacterCount: { 13 },
                readValue: { "只有十三个字的局部文本内容" }
            )
            check(reading?.text == "Antigravity" && reading?.source == .axSelectedText,
                  "Antigravity range > valLen 通过 AXSelectedText 成功捕获")
            check(reading?.verifiedValue == nil,
                  "Antigravity 越界时绝不把局部 AXValue 当作上下文")
            let ctx = SelectionSession.extractSelectionContext(
                selectedText: reading?.text ?? "",
                value: reading?.verifiedValue,
                range: reading?.range
            )
            check(ctx == ("", ""), "越界选区上下文安全为空")
        }

        // 2. Antigravity 坐标系错位（range 未越界，但 AXValue 切出来的文字与 AXSelectedText 不符）
        do {
            let reading = SelectionSession.resolveReading(
                knownRange: NSRange(location: 2, length: 3),
                readSelectedText: { "客户端" },
                readMarkerSelectedText: { nil },
                readCharacterCount: { 20 },
                readValue: { "这是一段错位滞后的旧文本内容用于测试验证" }
            )
            check(reading?.text == "客户端" && reading?.source == .axSelectedText,
                  "AXValue 错位时以 AXSelectedText 为准，绝不被旧文本误导")
            check(reading?.verifiedValue == nil,
                  "AXValue 切片与 AXSelectedText 不一致时丢弃错位上下文")
        }

        // 3. AXSelectedText 与 AXValue 严格吻合时正常提取句内前后消歧上下文
        do {
            let full = "上句不传。远处的山色很美，让人流连。下句不传"
            let sel = "很美"
            let range = (full as NSString).range(of: sel)
            let reading = SelectionSession.resolveReading(
                knownRange: range,
                readSelectedText: { sel },
                readMarkerSelectedText: { nil },
                readCharacterCount: { full.utf16.count },
                readValue: { full }
            )
            check(reading?.text == sel && reading?.verifiedValue == full,
                  "自洽 AXValue 保留用于提取短选区上下文")
            let ctx = SelectionSession.extractSelectionContext(
                selectedText: sel, value: reading?.verifiedValue, range: reading?.range
            )
            check(ctx == ("远处的山色", "，让人流连"), "提取精准同句前后文")
        }

        // 4. Safari / WebKit 富文本：无 AXSelectedTextRange、无 AXSelectedText，走 TextMarkerRange
        do {
            let reading = SelectionSession.resolveReading(
                knownRange: nil,
                readSelectedText: { nil },
                readMarkerSelectedText: { "跨段落选中的富文本" },
                readCharacterCount: { nil },
                readValue: { nil }
            )
            check(reading?.text == "跨段落选中的富文本" && reading?.source == .textMarkerRange,
                  "WebKit 无 range 时通过 AXSelectedTextMarkerRange 成功捕获")
        }

        // 5. 折叠光标护栏：控件明确报 range.length == 0 且自身无 AXSelectedText，绝不向祖先捞历史选区
        do {
            var markerCalled = false
            let reading = SelectionSession.resolveReading(
                knownRange: NSRange(location: 12, length: 0),
                readSelectedText: { nil },
                readMarkerSelectedText: {
                    markerCalled = true
                    return "聊天记录里误留的静态选区"
                },
                readCharacterCount: { 12 },
                readValue: { "当前正在输入的新消息内容" }
            )
            check(reading == nil && !markerCalled,
                  "光标折叠时直接判定无选区，不捞取 WebArea 残留静态选区")
        }

        // 6. 传统原生控件兜底：无 AXSelectedText / TextMarkerRange，走 AXValue + range
        do {
            let reading = SelectionSession.resolveReading(
                knownRange: NSRange(location: 1, length: 2),
                readSelectedText: { nil },
                readMarkerSelectedText: { nil },
                readCharacterCount: { 4 },
                readValue: { "前原文后" }
            )
            check(reading?.text == "原文" && reading?.source == .axValueRange && reading?.verifiedValue == "前原文后",
                  "通道 3 兜底正常读取原生 AXValue+range")
        }

        // 7. 通用可编辑性判定：覆盖非白名单 App、微信、Safari、Antigravity、单行框、多行框
        do {
            // 非白名单桌面 App（如 Claude Desktop / 钉钉 / JetBrains / Firefox），axSet=false
            let claude = SelectionSession.evaluateEditability(
                bundle: "com.anthropic.claudefordesktop", editorHost: nil,
                role: kAXTextAreaRole, readOnly: nil, enabled: true, editableAttr: nil,
                settable: false, domClasses: ["ProseMirror"], domIdentifier: nil,
                hasEditableAncestor: false, ancestorIsTextArea: false, ancestorBlocked: false,
                isClawChatFieldEditor: false
            )
            check(claude.editable && claude.allowsLineBreaks, "非白名单 Electron App TextArea 支持多行改写")

            // 微信 Qt（AXTextArea，axSet=false）
            let wechat = SelectionSession.evaluateEditability(
                bundle: "com.tencent.xinwechat", editorHost: "wechat",
                role: kAXTextAreaRole, readOnly: nil, enabled: nil, editableAttr: nil,
                settable: false, domClasses: [], domIdentifier: nil,
                hasEditableAncestor: false, ancestorIsTextArea: false, ancestorBlocked: false,
                isClawChatFieldEditor: false
            )
            check(wechat.editable && wechat.allowsLineBreaks, "微信 Qt TextArea 支持多行改写")

            // Safari 富文本内部子节点（AXStaticText 但有 AXTextArea 祖先）
            let safariRich = SelectionSession.evaluateEditability(
                bundle: "com.apple.safari", editorHost: nil,
                role: kAXStaticTextRole, readOnly: nil, enabled: true, editableAttr: nil,
                settable: false, domClasses: [], domIdentifier: nil,
                hasEditableAncestor: true, ancestorIsTextArea: true, ancestorBlocked: false,
                isClawChatFieldEditor: false
            )
            check(safariRich.editable && safariRich.allowsLineBreaks, "Safari 富文本子节点通过可编辑祖先识别")

            // 浏览器地址栏 / 单行搜索框（AXComboBox / AXTextField）：允许改写但禁止换行
            let combo = SelectionSession.evaluateEditability(
                bundle: "com.apple.safari", editorHost: nil,
                role: kAXComboBoxRole, readOnly: nil, enabled: true, editableAttr: nil,
                settable: false, domClasses: [], domIdentifier: nil,
                hasEditableAncestor: false, ancestorIsTextArea: false, ancestorBlocked: false,
                isClawChatFieldEditor: false
            )
            check(combo.editable && !combo.allowsLineBreaks, "AXComboBox 支持单行改写且禁换行")
        }

        // 8. 安全红线：终端 App、内置 xterm、AXTerminal、只读、禁用、静态网页正文一律拦截
        do {
            let terminalApp = SelectionSession.evaluateEditability(
                bundle: "com.mitchellh.ghostty", editorHost: nil,
                role: kAXTextAreaRole, readOnly: false, enabled: true, editableAttr: true,
                settable: true, domClasses: [], domIdentifier: nil,
                hasEditableAncestor: false, ancestorIsTextArea: false, ancestorBlocked: false,
                isClawChatFieldEditor: false
            )
            check(!terminalApp.editable && terminalApp.reason == "terminal_app", "终端 App 严格拒绝")

            let embeddedXterm = SelectionSession.evaluateEditability(
                bundle: "com.google.antigravity", editorHost: "antigravity",
                role: kAXTextAreaRole, readOnly: false, enabled: true, editableAttr: true,
                settable: false, domClasses: ["xterm-helper-textarea"], domIdentifier: nil,
                hasEditableAncestor: false, ancestorIsTextArea: false, ancestorBlocked: false,
                isClawChatFieldEditor: false
            )
            check(!embeddedXterm.editable && embeddedXterm.reason == "embedded_terminal", "Antigravity 内置 xterm 终端严格拒绝")

            let readonlyField = SelectionSession.evaluateEditability(
                bundle: "com.google.chrome", editorHost: "chromium",
                role: kAXTextAreaRole, readOnly: true, enabled: true, editableAttr: false,
                settable: false, domClasses: [], domIdentifier: nil,
                hasEditableAncestor: false, ancestorIsTextArea: false, ancestorBlocked: false,
                isClawChatFieldEditor: false
            )
            check(!readonlyField.editable && readonlyField.reason == "readonly", "只读 textarea 严格拒绝")

            let staticWebArticle = SelectionSession.evaluateEditability(
                bundle: "com.apple.safari", editorHost: nil,
                role: "AXWebArea", readOnly: nil, enabled: true, editableAttr: false,
                settable: false, domClasses: [], domIdentifier: nil,
                hasEditableAncestor: false, ancestorIsTextArea: false, ancestorBlocked: false,
                isClawChatFieldEditor: false
            )
            check(!staticWebArticle.editable, "只读网页文章静态选区严格拒绝")
        }

        // 9. VoiceEdit 与 SelectionSession 集成（无 NativeTextDelivery 也能完整工作）
        do {
            var settings = Settings()
            settings.voiceEditing = true
            settings.tunnelHost = "fixture"
            settings.polishLocalPort = 12345
            var valid = true
            var written = false
            let session = SelectionSession(
                selectedText: "Antigravity 客户端",
                selectionContext: ("", ""),
                allowsLineBreaks: true,
                canWriteViaAX: false,
                source: .axSelectedText,
                nativeEditor: nil,
                validCheck: { valid },
                writtenCheck: { _ in written }
            )
            let edit = VoiceEdit(editor: nil, session: session, unchanged: { true },
                                 service: VoiceEdit.endpoint(settings), connectionKey: settings.connectionKey)
            check(edit.original == "Antigravity 客户端", "VoiceEdit 正确读取 SelectionSession 原文")
            check(edit.hasLocalTarget && !edit.canWriteViaAX, "非原生宿主标记走剪贴板写回")
            check(edit.valid(for: settings), "SelectionSession 有效时 edit.valid 为 true")
            check(edit.acceptsEdit("第一行\n第二行"), "多行 SelectionSession 接受换行")
            check(!edit.acceptsEdit("非法\u{1b}控制符"), "SelectionSession 依然拦截控制字符")
            valid = false
            check(!edit.valid(for: settings), "选区失效时 edit.valid 立即返回 false")
            written = true
            check(edit.confirmWritten("新内容"), "支持基于选区折叠的写回确认")
        }

        print("SelectionSessionTests: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
