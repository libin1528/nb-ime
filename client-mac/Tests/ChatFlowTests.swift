// 独立编译 NBAICore, MemoryStore, Replace, HotwordLexicon, Signfix, Hotfix, PolishFidelity,
// NBChat{Types,Store,Protocol,Model} 与本文件。
// 模型返回固定测试数据，文件仅在一次性临时目录里创建。
import Foundation

extension Notification.Name { static let aiDataChanged = Notification.Name("test.change") }

enum Polish {
    enum Provider: String, Codable { case local, flash }
    enum Level: String, CaseIterable, Codable { case off, mid, strong }
    static func content(_ s: String) -> [Character] { Array(s.filter { $0.isLetter || $0.isNumber }) }
    static func run(_ raw: String, clean: Level, format: Level, hotwords: [String],
                    memoryOverride: String? = nil,
                    done: @escaping (_ result: String, _ note: String) -> Void) {
        done(raw, "原文已洁净")
    }
}

struct HistoryEntry {
    var text: String
    var date: Date
    var edited: String? = nil
    var raw: String? = nil
    var note: String? = nil
}

enum History {
    static var items: [HistoryEntry] = []
    static func when(_ d: Date) -> String { "今天 10:00" }
}

struct Settings: Codable {
    static let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static var configURL: URL { dir.appendingPathComponent("config.json") }
    static var hotwordsURL: URL { dir.appendingPathComponent("hotwords.txt") }
    static var current = Settings() {
        didSet { try! JSONEncoder().encode(current).write(to: configURL, options: .atomic) }
    }
    var stripShortTrailingPeriod = true
    var aiSceneRulesEnabled = true
    var commaBetween = true
    var polishClean = Polish.Level.mid
    var polishFormat = Polish.Level.mid
    var polishProvider = Polish.Provider.flash

    private static var cachedHotwords: [String] = []
    static func hotwordLines() -> [String] {
        if let text = try? String(contentsOf: hotwordsURL, encoding: .utf8) {
            return text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        }
        return cachedHotwords
    }
    static func reloadHotwords() {}
    static func saveHotwords(_ lines: [String]) {
        cachedHotwords = lines
        let text = "# test\n" + lines.map { $0 + "\n" }.joined()
        try? text.write(to: hotwordsURL, atomically: true, encoding: .utf8)
    }
}

enum AIAssistant {
    enum SceneRuleStore {
        static let url = Settings.dir.appendingPathComponent("rules.json")
        static func invalidate() {}
        static func load() -> [NBAISceneRule] {
            (try? JSONDecoder().decode([NBAISceneRule].self, from: Data(contentsOf: url))) ?? []
        }
    }
    enum MissingToolLogStore {
        static var last: String?
        static func record(_ report: NBAIMissingToolReport, instruction: String, contextSnippet: String) {
            last = report.toolName
        }
    }
    static var last: String?
    static var completion: ((Result<String, Error>) -> Void)?
    static func chat(_ messages: [[String: String]], done: @escaping (Result<String, Error>) -> Void) {
        last = messages.last?["content"]
        completion = done
    }
    static func applySceneRulesIfMatched(rawText: String, candidates: [NBAISceneRule],
                                         done: @escaping (_ matchedRuleName: String?, _ output: String?) -> Void) {
        done(nil, nil)
    }
}

@main enum ChatFlowTests {
    @MainActor static func main() async throws {
        var count = 0
        func check(_ passes: Bool, line: Int = #line) {
            precondition(passes, "check failed at \(line)")
            count += 1
        }
        let fm = FileManager.default
        try fm.createDirectory(at: Settings.dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: Settings.dir) }
        let base = "# 测试\n<!-- hidden -->\n## 人名\n- 张三\n- 李四\n"
        try base.write(to: MemoryStore.url, atomically: true, encoding: .utf8)
        Settings.saveHotwords(["ClawChat", "A帧=Agent"])
        History.items = [
            HistoryEntry(text: "5~6打包好了吗？", date: Date(), raw: "5~6打包好了吗？", note: "原文已洁净")
        ]

        let m = NBChatModel()
        m.refresh()
        func say(_ text: String) { m.draft = text; m.send() }
        func reply(_ json: String) async {
            let done = AIAssistant.completion!
            AIAssistant.completion = nil
            done(.success(json))
            await Task.yield()
            await Task.yield()
        }

        // 1. 既有基础流（记忆、短句句号、撤销、防脏写、习惯、取消、重试、持久化）
        check(m.items.filter { $0.kind == .memory }.count == 2)
        check(m.items.filter { $0.kind == .lexicon }.count == 2)
        say("以后短句末尾保留句号")
        check(!Settings.current.stripShortTrailingPeriod && m.messages.last!.canUndo)
        say("这次不加句号")
        check(!Settings.current.stripShortTrailingPeriod && m.messages.last!.text == "一会儿见")
        m.undo()
        check(Settings.current.stripShortTrailingPeriod)
        let a = m.items.first { $0.kind == .memory && $0.text == "张三" }!
        let b = m.items.first { $0.kind == .memory && $0.text == "李四" }!
        m.select(a)
        say("忘掉这条")
        check(m.actions.first?.id == "confirm" && NBChatStore.snapshot().raw == base)
        m.select(b)
        m.removeQuote()
        check(m.actions.first?.id != "confirm")
        m.select(a)
        say("忘掉这条")
        m.perform(m.actions[0])
        check(!NBChatStore.snapshot().raw.contains("张三"))
        m.undo()
        check(NBChatStore.snapshot().raw == base)
        m.select(a)
        m.draft = "草稿"
        m.select(b)
        m.resolveReplacement(false)
        check(m.quote == a && m.draft == "草稿")
        say("改成张珊")
        check(!AIAssistant.last!.contains("hidden"))
        check(AIAssistant.last!.contains("recent_dictations"))
        check(AIAssistant.last!.contains("runtime"))
        await reply(#"{"reply":"改好","change":{"kind":"memory","target_id":"m4","text":"张珊"}}"#)
        check(NBChatStore.snapshot().raw == base && m.messages.last!.error)
        m.select(a)
        say("改成张珊")
        await reply(#"{"reply":"","change":{"kind":"memory","target_id":"m3","text":"张珊"}}"#)
        check(NBChatStore.snapshot().raw == base.replacingOccurrences(of: "张三", with: "张珊"))
        try (base + "- 外部编辑").write(to: MemoryStore.url, atomically: true, encoding: .utf8)
        m.undo()
        check(NBChatStore.snapshot().raw.hasSuffix("外部编辑"))
        say("这次不要保存")
        await reply(#"{"reply":"仅本次","change":{"kind":"memory","text":"不应保存"}}"#)
        check(!NBChatStore.snapshot().raw.contains("不应保存"))
        say("以后周报先写风险")
        await reply(#"{"reply":"","change":{"kind":"habit","name":"周报","trigger":"写周报时","text":"先写风险","keywords":["周报"]}}"#)
        check(NBChatStore.snapshot().rules.first?.instruction == "先写风险")
        m.select(m.items.first { $0.title == "周报" }!)
        say("暂停这条")
        check(NBChatStore.snapshot().rules.first?.enabled == false)
        m.undo()
        check(NBChatStore.snapshot().rules.first?.enabled == true)

        // 2. 引用听写记录 + 实测通过自动落盘
        NBChatStore.customSimulator = { raw, _, _, done in
            done(.init(input: raw, output: raw.replacingOccurrences(of: "方青", with: "方晴"), note: "已整理", deterministic: false))
        }
        m.quoteRecord(text: "方青开会", date: Date())
        say("改成方晴，以后都这样")
        await reply(#"{"reply":"方晴开会","written_text":true,"change":{"kind":"memory","text":"同事名叫方晴"}}"#)
        check(m.messages.dropLast().last?.text == "方晴开会" && NBChatStore.snapshot().raw.contains("同事名叫方晴"))
        check(m.messages.last?.verification?.contains("方晴开会") == true)
        NBChatStore.customSimulator = nil

        // 3. 复现「5~6 去掉波浪号」真实闭环：
        //    第一轮模型尝试改写 memory -> 真实管线回放返回「原文已洁净」未生效
        //    -> 系统自动带 verification_feedback 反思一轮
        //    -> 模型升级为确定性固定替换 5~6=56 -> 0ms 真实 Replace 管线实测通过（5~6打包好了吗？ → 56打包好了吗？）
        //    -> 因区间副作用提示并等待用户确认 -> 用户只回一个字「改」即落盘生效！
        m.quoteRecord(text: "5~6打包好了吗？", date: Date())
        say("这里面我说56打包好了吗？是不想要这个，波浪号？56是我们的版本号啊。")
        check(AIAssistant.last!.contains("asr_tilde_digit_hints"))
        // 模型第 1 次尝试写软性记忆
        await reply(#"{"reply":"明白，是版本号 56。","verify_sample":"5~6打包好了吗？","change":{"kind":"memory","text":"版本号不要加波浪号"}}"#)
        // 真实回放（Polish stub 原样返回「原文已洁净」）判定未改变，系统自动触发反思，发回 verification_feedback！
        check(AIAssistant.completion != nil)
        check(AIAssistant.last!.contains("verification_feedback"))
        check(AIAssistant.last!.contains("原文已洁净"))
        // 模型反思后升级为确定性固定替换 5~6=56
        await reply(#"{"reply":"仅写记忆在这句里没有生效，建议加一条固定替换规则把 5~6 变成 56。","verify_sample":"5~6打包好了吗？","change":{"kind":"replace","from":["5~6"],"to":"56"}}"#)
        // 0ms 真实 Replace.apply 回放验证通过！因波浪号区间副作用需要用户确认
        check(m.actions.first?.id == "confirm")
        check(m.messages.last?.verification?.contains("56打包好了吗？") == true)
        check(m.messages.last?.text.contains("全局强制替换") == true)
        check(!Settings.hotwordLines().contains("5~6=56"))
        // 用户只回一个字「改」即可直接确认生效！
        say("改")
        check(Settings.hotwordLines().contains("5~6=56"))
        check(m.messages.last?.canUndo == true)
        check(m.messages.last?.verification?.contains("56打包好了吗？") == true)

        // 4. 反问/吐槽式纠错（无「以后/记住」关键词且末尾带问号）默认直接生效 + 精简局部 diff
        let longRecord = "大部分用户用不到那么复杂的功能，但是在输入法上有一个 AI 帮你去改进输入质量，这件事情是10分有价值的。"
        m.quoteRecord(text: longRecord, date: Date())
        say("10分有价值，这里显然是说十分有价值，哪有10分这种中文表达习惯？")
        await reply(#"{"reply":"","verify_sample":"大部分用户用不到那么复杂的功能，但是在输入法上有一个 AI 帮你去改进输入质量，这件事情是10分有价值的。","change":{"kind":"replace","from":["10分有价值"],"to":"十分有价值"}}"#)
        check(Settings.hotwordLines().contains("10分有价值=十分有价值"))
        check(m.messages.last?.canUndo == true)
        check(m.messages.last?.pendingConfirm == false)
        check(m.messages.last?.text.contains("0ms") == false)
        check(m.messages.last?.verificationDetail?.passed == true)
        check(m.messages.last?.verificationDetail?.removed == "10")
        check(m.messages.last?.verificationDetail?.inserted == "十")
        check(m.messages.last?.verificationDetail?.suffix == "分有价值的。")
        check((m.messages.last?.verificationDetail?.prefix.count ?? 99) <= 10)
        check(m.messages.last?.verification?.contains("大部分用户") == false)
        m.undo()
        check(!Settings.hotwordLines().contains("10分有价值=十分有价值"))

        // 4b. 试探询问「能不能…」仍走卡片内联确认，且预览态不含「已记住/已添加」，点击 confirmPending 原地升级
        say("能不能把小菊改成小橘？")
        await reply(#"{"reply":"","verify_sample":"小菊今天来吗","change":{"kind":"replace","from":["小菊"],"to":"小橘"}}"#)
        check(!Settings.hotwordLines().contains("小菊=小橘"))
        check(m.messages.last?.pendingConfirm == true)
        check(m.messages.last?.text.contains("已记住") == false && m.messages.last?.text.contains("已添加") == false)
        let countBeforeConfirm = m.messages.count
        m.confirmPending()
        check(Settings.hotwordLines().contains("小菊=小橘"))
        check(m.messages.count == countBeforeConfirm)
        check(m.messages.last?.pendingConfirm == false && m.messages.last?.canUndo == true)
        check(m.messages.last?.verification?.contains("小橘今天来吗") == true)

        // 4c. 卡片内联取消：原地收口不增新气泡
        say("能不能把测试词改成新词？")
        await reply(#"{"reply":"","change":{"kind":"replace","from":["测试词"],"to":"新词"}}"#)
        let countBeforeDecline = m.messages.count
        check(m.messages.last?.pendingConfirm == true)
        m.declinePending()
        check(m.messages.count == countBeforeDecline)
        check(m.messages.last?.pendingConfirm == false && m.messages.last?.status == "未修改")
        check(!Settings.hotwordLines().contains("测试词=新词"))

        // 4d. 旧版本对话记录 JSON 兼容解码（无 verificationDetail / pendingConfirm 字段）
        let legacyJSON = #"{"id":"00000000-0000-0000-0000-000000000001","user":false,"text":"旧消息","sources":[],"error":false,"canUndo":false}"#
        let legacyDecoded = try JSONDecoder().decode(NBChatMessage.self, from: Data(legacyJSON.utf8))
        check(legacyDecoded.text == "旧消息" && !legacyDecoded.pendingConfirm && legacyDecoded.verificationDetail == nil)

        // 5. 词库热词 / 别名 / 删除 + 自动润色档位修改 + 撤销
        say("记住 Liveware 这个热词")
        await reply(#"{"reply":"","change":{"kind":"hotword","to":"Liveware"}}"#)
        check(Settings.hotwordLines().contains("Liveware"))
        say("把自动润色设成强去口误中排版")
        await reply(#"{"reply":"","change":{"kind":"polish","clean":"strong","format":"mid"}}"#)
        check(Settings.current.polishClean == .strong && Settings.current.polishFormat == .mid)
        m.undo()
        check(Settings.current.polishClean == .mid)

        let lexItem = m.items.first { $0.kind == .lexicon && $0.text.contains("小菊") }!
        m.select(lexItem)
        say("忘掉这条")
        check(m.actions.first?.id == "confirm")
        say("好")
        check(!Settings.hotwordLines().contains("小菊=小橘"))

        // 6. 缺失工具、取消、重试与会话持久化
        say("明天提醒我")
        await reply(#"{"reply":"失败","missing_tool":{"tool_name":"alarm","title":"提醒","reason":"未接入"}}"#)
        check(AIAssistant.MissingToolLogStore.last == "alarm" && m.messages.last?.route == .tools)
        say("记住这句话")
        m.cancel()
        await reply(#"{"reply":"完成","change":{"kind":"memory","text":"过期请求"}}"#)
        check(!NBChatStore.snapshot().raw.contains("过期请求"))
        say("继续改")
        await reply("invalid")
        check(m.actions.first?.id == "retry")
        m.perform(m.actions[0])
        await reply(#"{"reply":"请继续说。"}"#)
        check(m.messages.filter { $0.text == "继续改" }.count == 1 && m.messages.last?.text == "请继续说。")
        let second = NBChatModel()
        second.refresh()
        check(second.messages.last?.text == "请继续说。")
        second.select(b)
        second.draft = "未发送内容"
        second.clearChat()
        check(second.messages.isEmpty && second.quote == b && second.draft == "未发送内容" && !fm.fileExists(atPath: NBChatStore.historyURL.path))
        print("ChatFlowTests: \(count) passed")
    }
}
