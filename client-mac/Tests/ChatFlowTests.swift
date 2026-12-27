// 独立编译 NBAICore, MemoryStore, NBChat{Types,Store,Protocol,Model} 与本文件。
// 模型返回固定测试数据，文件仅在一次性临时目录里创建。
import Foundation

extension Notification.Name { static let aiDataChanged = Notification.Name("test.change") }
struct Settings: Codable {
    static let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static var configURL: URL { dir.appendingPathComponent("config.json") }
    static var current = Settings() {
        didSet { try! JSONEncoder().encode(current).write(to: configURL, options: .atomic) }
    }
    var stripShortTrailingPeriod = true
    var aiSceneRulesEnabled = true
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
        check(m.items.filter { $0.kind == .memory }.count == 2)
        say("以后短句末尾保留句号")
        check(!Settings.current.stripShortTrailingPeriod && m.messages.last!.canUndo)
        say("这次不加句号")
        check(!Settings.current.stripShortTrailingPeriod && m.messages.last!.text == "一会儿见")
        m.undo()
        check(Settings.current.stripShortTrailingPeriod)
        let a = m.items[0], b = m.items[1]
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
        m.quoteRecord(text: "方青开会", date: Date())
        say("改成方晴，以后都这样")
        await reply(#"{"reply":"方晴开会","written_text":true,"change":{"kind":"memory","text":"同事名叫方晴"}}"#)
        check(m.messages.dropLast().last?.text == "方晴开会" && NBChatStore.snapshot().raw.contains("同事名叫方晴"))
        say("明天提醒我")
        check(AIAssistant.last!.contains("方晴开会"))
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
