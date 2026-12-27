// 选区改写单元测试：验证轻量前置守门、全量直交 Flash v4 语义路由、Flash→Q4 自动降级顺序、JSON 协议解析与安全护栏。
import Cocoa

@main enum VoiceEditTests {
    static var passed = 0, failed = 0

    static func check(_ condition: Bool, _ name: String) {
        if condition { passed += 1 } else { failed += 1; print("FAIL \(name)") }
    }

    static func main() {
        _ = NSApplication.shared
        let text = "这里Claude，Claude Code 和 ClaudeX。"
        func action(_ spoken: String) -> VoiceEdit.Action { VoiceEdit.action(spoken, source: text) }

        // 1. 零模型正则退役后，所有真实修改/替换/删除/释字/润色/翻译/口述均直接交由模型（.rewrite）
        for instruction in [
            "把这里的 Claude 全部换成 Codex。",
            "请把 Claude Code 改为 ClawChat",
            "改成明天开会。",
            "删掉改成",
            "把多余的框拿掉",
            "林晨的晨，不是这个晨，是星辰的辰。",
            "这段话再简洁一点",
            "帮我分成三个要点",
            "翻译成英文，语气自然一点",
            "这句话说得太重了，委婉一点",
            "润色",
            "把整句改成火星文",
            "这个词，我觉得能不能换一个更文艺一点的词",
            "明天下午三点在蓝桥见。",
        ] {
            check(action(instruction) == .rewrite(instruction), "直交模型: \(instruction)")
        }

        // 2. 轻量前置守门：空、超长、纯杂音、取消、试音在本地 0ms 拦截
        for instruction in ["", "   ", "嗯呃啊", "取消。", "不要改成英文", "润色，算了", "撤销", "随便说几句", "试音", String(repeating: "改", count: 301)] {
            if case .stop = action(instruction) { check(true, "前置拦截: \(instruction)") }
            else { check(false, "漏拦: \(instruction)") }
        }
        if case .stop = VoiceEdit.action("润色", source: String(repeating: "文", count: 1501)) {
            check(true, "选区超长拦截")
        } else { check(false, "选区超长拦截") }

        // 3. 预览差异与候选选择
        let clean = SelectionPreview.text("前🌈林辰和五点", comparedTo: "前🌈林晨和三点")
        check(clean.string == "前🌈林辰和五点", "默认整句只显示改稿")
        check(SelectionPreview.text("明天见", comparedTo: "明天下午见").string == "明天见", "纯删除不混入原字")
        let diff = SelectionPreview.text("前🌈林辰和五点", comparedTo: "前🌈林晨和三点", showDeletions: true)
        check(diff.string == "前🌈林晨辰和三五点", "差异保留组合字符")

        var review = VoiceEdit.Review()
        review.options = [
            .init(label: "第1处  周五下午【周五】开会", text: "一", scope: "周五下午开会"),
            .init(label: "第2处  周五中午前【周五】交稿", text: "二", scope: "周五中午前发给我"),
            .init(label: "全部替换", text: "全"),
        ]
        check(!review.canConfirm && review.choice("第二处") == 1 && review.choice("两处都改") == 2 &&
              review.choice("只改开会时间") == 0 && review.choice("只改交稿期限") == 1 &&
              review.choice("我说的第二处不合适") == nil, "候选语音选择")

        // 4. 模型 JSON 协议解析与安全护栏
        let polite = "这个词，我觉得能不能换一个更文艺一点的词"
        func resolve(_ content: String, _ request: String, source: String = "很美") -> VoiceEdit.Action {
            VoiceEdit.resolve(content, instruction: request, source: source, context: ("远山", "，云雾缭绕"))
        }
        let one = #"{"op":"edit","texts":["如画"]}"#
        let three = #"{"op":"edit","texts":["如画","秀丽","苍翠"]}"#
        let literal = #"{"op":"literal"}"#
        check(resolve(one, polite) == .replace("如画"), "polite singular")
        check(resolve(one, "分成三个要点") == .replace("如画"), "list is one result")
        check(resolve(one, "换个说法，不用给我候选") == .replace("如画"), "negated choices")
        let verbatim = "明天下午三点，蓝桥见。"
        check(resolve(literal, verbatim) == .replace(verbatim), "verbatim from speech, including punctuation")
        check(resolve(#"{"op":"edit","texts":["我想明天早上八点出发去游泳。"]}"#, "明天早上八点出发。", source: "我想周日去游泳。")
              == .replace("明天早上八点出发。"), "do not merge complete replacement with the old sentence")
        for phrase in ["这是我们的备选方案。", "我选一号方案。", "明天给三个客户回电话。"] {
            check(resolve(literal, phrase) == .replace(phrase), "candidate noun is not intent")
        }
        for ask in ["给三个我挑", "给几个更文艺一点的词", "不要直接替换，给我三个候选", "先别直接改，给三个我挑", "换个词，给我三个备选", "能不能给三个不同的说法让我选", "想几个近义词我挑一个"] {
            if case .choose(_, let options) = resolve(three, ask) {
                check(options.map(\.text) == ["如画", "秀丽", "苍翠"], "choice order")
            } else { check(false, "missed choice \(ask)") }
        }
        for (payload, spoken) in [(three, polite), (one, "给三个我挑"), (literal, polite), (literal, "精简"),
                                  (#"{"op":"literal","texts":["指令"]}"#, verbatim),
                                  (#"{"op":"edit","texts":["如画","如画","如画"]}"#, "给三个我挑"),
                                  (#"{"op":"edit","texts":["远山如画"]}"#, polite),
                                  (#"{"op":"edit","texts":["好，给你三个词。"]}"#, polite),
                                  (#"{"op":"edit","texts":["这个词，我觉得能不能换一个更文艺一点的词"]}"#, polite),
                                  (#"{"op":"edit","texts":["a\u001bb"]}"#, polite),
                                  ("格式错误", polite), ("{}", polite)] {
            if case .stop = resolve(payload, spoken) { check(true, spoken) } else { check(false, "unsafe payload \(payload)") }
        }
        if case .stop = resolve(one, "热情一点，记得保留星屿和 Gemini", source: "欢迎来自 Gemini 的星屿") {
            check(true, "lost named info")
        } else { check(false, "lost named info") }

        // 5. 上下文截取
        func context(_ before: String, _ selected: String, _ after: String) -> VoiceEdit.Context {
            let selection = NSRange(location: before.utf16.count, length: selected.utf16.count)
            let host = NativeTextDelivery(read: { .init(value: before + selected + after, selection: selection) },
                                          replaceSelection: { _ in })!
            return host.selectionContext
        }
        check(context("不传。远方🌈", "很美", "，水也清。秘密") == ("远方🌈", "，水也清"), "same sentence only")
        check(context("不传\n", "很美", "\n别传") == ("", ""), "no adjacent paragraph")
        check(context("上下文", "", "下一句") == ("", ""), "nothing at caret")
        check(context("上下文", String(repeating: "甲", count: 25), "下一句") == ("", ""), "no context for large selection")
        let long = String(repeating: "👨‍👩‍👧‍👧", count: 30)
        let clipped = context(long, "很美", long)
        check(clipped.before.count == 20 && clipped.after.count == 20, "bounded grapheme-safe context")

        // 6. Flash v4 优先 + Q4 自动降级路由策略
        var settings = Settings()
        settings.voiceEditing = true
        settings.useGateway = false
        settings.tunnelHost = "fixture"
        settings.polishProvider = .flash
        settings.transcribeLocalPort = 16018
        settings.polishLocalPort = 16017
        let flashFirst = VoiceEdit.endpoints(settings)
        check(flashFirst.map(\.absoluteString) == [
            "http://127.0.0.1:16018/nb/polish/flash",
            "http://127.0.0.1:16017/v1/chat/completions",
        ], "SSH 模式下 Flash v4 优先、本地 Q4 兜底")
        check(VoiceEdit.isFlashEndpoint(flashFirst[0]) && !VoiceEdit.isFlashEndpoint(flashFirst[1]), "识别 Flash 与 Local 端点")

        settings.useGateway = true
        settings.gatewayOrigin = "https://voice-app.newbaselab.com:21001"
        let gwEndpoints = VoiceEdit.endpoints(settings)
        check(gwEndpoints.map(\.absoluteString) == [
            "https://voice-app.newbaselab.com:21001/nb/v2/flash",
            "https://voice-app.newbaselab.com:21001/nb/v2/local",
        ], "V2 网关模式下优先 /nb/v2/flash、兜底 /nb/v2/local")

        settings.polishProvider = .local
        check(VoiceEdit.endpoints(settings).map(\.absoluteString) == [
            "https://voice-app.newbaselab.com:21001/nb/v2/local",
        ], "显式纯本地模式仅使用 Q4")

        // 7. 自定义 OpenAI 兼容 API（参考移动端）：URL 规范化、优先级与载荷构造
        check(CustomLLM.chatCompletionsURL(baseURL: "https://api.deepseek.com/v1")?.absoluteString == "https://api.deepseek.com/v1/chat/completions", "自动补全 /chat/completions")
        check(CustomLLM.chatCompletionsURL(baseURL: "https://api.openai.com/v1/")?.absoluteString == "https://api.openai.com/v1/chat/completions", "去掉多余尾斜线")
        check(CustomLLM.chatCompletionsURL(baseURL: "https://example.com/v1/chat/completions")?.absoluteString == "https://example.com/v1/chat/completions", "保留完整 endpoint")
        check(CustomLLM.chatCompletionsURL(baseURL: "http://evil.example.com/v1") == nil, "拒绝非本机明文 HTTP")
        check(CustomLLM.chatCompletionsURL(baseURL: "http://127.0.0.1:8080/v1")?.absoluteString == "http://127.0.0.1:8080/v1/chat/completions", "允许本机回环 HTTP 调试")

        let dsURL = CustomLLM.chatCompletionsURL(baseURL: "https://api.deepseek.com/v1")!
        let dsPayload = CustomLLM.buildPayload(model: "deepseek-flash", url: dsURL, messages: [["role": "user", "content": "hi"]], jsonObject: true)
        check((dsPayload["thinking"] as? [String: String])?["type"] == "disabled" && (dsPayload["response_format"] as? [String: String])?["type"] == "json_object", "DeepSeek Flash 关闭思考并带 json_object")
        let oaiURL = CustomLLM.chatCompletionsURL(baseURL: "https://api.openai.com/v1")!
        let oaiPayload = CustomLLM.buildPayload(model: "gpt-4o-mini", url: oaiURL, messages: [["role": "user", "content": "hi"]], jsonObject: true)
        check(oaiPayload["thinking"] == nil && (oaiPayload["model"] as? String) == "gpt-4o-mini", "其他 OpenAI 兼容商不带非标 thinking 字段")

        CustomLLM.saveAPIKey("sk-test-fixture", persistToKeychain: false)
        settings.polishProvider = .flash
        settings.llmBaseURL = "https://api.openai.com/v1"
        settings.llmModel = "gpt-4o-mini"
        check(VoiceEdit.endpoints(settings).map(\.absoluteString) == [
            "https://api.openai.com/v1/chat/completions",
            "https://voice-app.newbaselab.com:21001/nb/v2/flash",
            "https://voice-app.newbaselab.com:21001/nb/v2/local",
        ], "填写专属 API Key 后直连优先、ITX Flash 与本地 Q4 依次兜底")
        CustomLLM.saveAPIKey("", persistToKeychain: false)
        settings.llmBaseURL = ""
        settings.llmModel = ""
        settings.polishProvider = .local

        settings.useGateway = false
        settings.polishLocalPort = 12345
        let url = VoiceEdit.endpoint(settings)
        check(url?.absoluteString == "http://127.0.0.1:12345/v1/chat/completions", "纯本地 SSH 端口")

        let initial = NativeTextDelivery.State(value: "前🌈原文后", selection: NSRange(location: 3, length: 2))!
        var state: NativeTextDelivery.State? = initial
        var focus = true, untouched = true
        let editor = NativeTextDelivery(read: { state }, isFocused: { focus }, replaceSelection: { _ in })!
        let edit = VoiceEdit(editor: editor, unchanged: { untouched }, services: VoiceEdit.endpoints(settings), connectionKey: settings.connectionKey)
        check(editor.selectedText == "原文" && edit.valid(for: settings), "UTF16 selection")
        check(editor.acceptsEdit("甲\n乙") && !editor.acceptsEdit("a\u{1b}b"), "safe multiline")
        let field = NativeTextDelivery(read: { .init(value: "原文", selection: NSRange(location: 0, length: 2), multiline: false) },
                                       replaceSelection: { _ in })!
        check(!field.acceptsEdit("甲\n乙"), "single-line field")
        state = .init(value: initial.value, selection: NSRange(location: 4, length: 1))
        check(!edit.valid(for: settings), "selection drift")
        state = .init(value: "前🌈原文变", selection: initial.selection)
        check(!edit.valid(for: settings), "document drift")
        state = nil
        check(!edit.valid(for: settings), "AX unavailable")
        state = initial
        focus = false
        check(!edit.valid(for: settings), "focus drift")
        focus = true
        untouched = false
        check(!edit.valid(for: settings), "input drift")
        untouched = true
        settings.voiceEditing = false
        check(!edit.valid(for: settings), "disabled mid-edit")
        settings.voiceEditing = true
        settings.polishProvider = .flash
        check(!edit.valid(for: settings), "切换模型引擎使旧会话失效")
        settings.polishProvider = .local
        settings.tunnelHost = "different-host"
        check(!edit.valid(for: settings), "tunnel host changed on same port")
        settings.tunnelHost = "fixture"
        settings.polishLocalPort += 1
        check(!edit.valid(for: settings), "endpoint change")
        settings.polishLocalPort = -1
        check(VoiceEdit.endpoint(settings) == nil, "invalid port")

        func model(_ response: String, reason: String = "stop") -> String? {
            let data = try! JSONSerialization.data(withJSONObject: ["choices": [["finish_reason": reason, "message": ["content": response]]]])
            return VoiceEdit.parse(data)
        }
        check(model("  合法文本\n") == "合法文本", "clean response")
        check(model("没写完", reason: "length") == nil, "truncated response")
        for invalid in ["", "  ", "<think>思考</think>", "以下是修订", "修改后：内容", "a\u{0}b", String(repeating: "长", count: 3001)] {
            check(model(invalid) == nil, "unsafe response")
        }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let view = NSTextView(frame: window.contentView!.bounds)
        view.allowsUndo = true
        window.contentView!.addSubview(view)
        window.makeFirstResponder(view)
        view.string = "前🌈原文后"
        view.setSelectedRange(initial.selection)
        var writes = 0
        let host = NativeTextDelivery(read: {
            .init(value: view.string, selection: view.selectedRange())
        }, replaceSelection: { text in
            writes += 1
            view.setAccessibilitySelectedText(text)
        })!
        let result = "新文"
        func submit() {
            _ = host.send(result, valid: { host.selectionUnchanged() }, attempted: {}, confirmed: { _, _ in })
        }
        submit()
        submit()
        check(writes == 1 && host.containsEdit(result) && view.string == "前🌈新文后", "exactly one selection edit")
        view.undoManager?.undo()
        check(view.string == initial.value, "AppKit undo")

        print("VoiceEditTests \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
