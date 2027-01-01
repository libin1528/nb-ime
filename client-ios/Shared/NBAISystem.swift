import Foundation
import Security

// MARK: - AI API Key 安全存储（主 App 与键盘扩展共享）

enum NBAISecretStore {
    private static let service = "io.clawling.nbime.ai"
    private static let account = "openai_compatible_api_key"

    static var hasAPIKey: Bool {
        !loadAPIKey().isEmpty
    }

    static func loadAPIKey() -> String {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrAccessGroup: NBSharedStore.appGroupID,
            kSecReturnData: true,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data,
           let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !key.isEmpty {
            return key
        }
        // 模拟器或无 Keychain Access Group 签名环境下退回 App Group 加密保护文件
        if let data = try? Data(contentsOf: NBSharedStore.aiSecretURL),
           let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !key.isEmpty {
            return key
        }
        return ""
    }

    static func saveAPIKey(_ rawKey: String) {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecAttrAccessGroup: NBSharedStore.appGroupID,
        ]
        SecItemDelete(baseQuery as CFDictionary)

        NBSharedStore.ensureDirectory()
        if key.isEmpty {
            try? FileManager.default.removeItem(at: NBSharedStore.aiSecretURL)
            return
        }

        let data = Data(key.utf8)
        var addQuery = baseQuery
        addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        addQuery[kSecValueData] = data
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecSuccess {
            try? FileManager.default.removeItem(at: NBSharedStore.aiSecretURL)
        } else {
            try? data.write(to: NBSharedStore.aiSecretURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}

// MARK: - 场景输入规则（由 AI 从范例提炼，并在未来普通听写命中时自动生效）

struct NBSceneRule: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var trigger: String
    var keywords: [String]
    var instruction: String
    var exampleInput: String
    var exampleOutput: String
    var enabled: Bool
    var createdAt: Date
    var updatedAt: Date

    /// 面向用户的简洁自然语言触发描述（去掉冗余前缀和末尾标点）
    var cleanTrigger: String {
        trigger
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^(?:当用户|当|如果|触发条件[:：]?)\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "。，,：:"))
    }

    init(
        id: UUID = UUID(),
        name: String,
        trigger: String,
        keywords: [String] = [],
        instruction: String,
        exampleInput: String = "",
        exampleOutput: String = "",
        enabled: Bool = true,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.trigger = trigger
        self.keywords = keywords
        self.instruction = instruction
        self.exampleInput = exampleInput
        self.exampleOutput = exampleOutput
        self.enabled = enabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

struct NBSceneRuleDraft: Equatable {
    var name: String
    var trigger: String
    var keywords: [String]
    var instruction: String
    var exampleInput: String
    var exampleOutput: String
}

enum NBSceneRuleStore {
    private static let defaultsKey = "nb_scene_rules_v1"

    static func load() -> [NBSceneRule] {
        NBSharedStore.ensureDirectory()
        if let data = try? Data(contentsOf: NBSharedStore.sceneRulesURL),
           let rules = try? JSONDecoder().decode([NBSceneRule].self, from: data) {
            return rules
        }
        if let data = NBSharedStore.defaults.data(forKey: defaultsKey),
           let rules = try? JSONDecoder().decode([NBSceneRule].self, from: data) {
            return rules
        }
        return []
    }

    static func save(_ rules: [NBSceneRule]) {
        NBSharedStore.ensureDirectory()
        if let data = try? JSONEncoder().encode(rules) {
            try? data.write(to: NBSharedStore.sceneRulesURL, options: .atomic)
            NBSharedStore.defaults.set(data, forKey: defaultsKey)
            NBSharedStore.defaults.synchronize()
        }
    }

    static func enabledRules() -> [NBSceneRule] {
        load().filter(\.enabled)
    }

    @discardableResult
    static func upsert(draft: NBSceneRuleDraft) -> NBSceneRule {
        var rules = load()
        let now = Date()
        let cleanName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKeywords = Array(
            Set(
                draft.keywords
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            )
        ).sorted()

        if let idx = rules.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame }) {
            rules[idx].name = cleanName
            rules[idx].trigger = draft.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
            rules[idx].keywords = cleanKeywords
            rules[idx].instruction = draft.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            if !draft.exampleInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rules[idx].exampleInput = draft.exampleInput.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !draft.exampleOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rules[idx].exampleOutput = draft.exampleOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            rules[idx].enabled = true
            rules[idx].updatedAt = now
            let updated = rules[idx]
            save(rules)
            return updated
        }

        let created = NBSceneRule(
            name: cleanName,
            trigger: draft.trigger.trimmingCharacters(in: .whitespacesAndNewlines),
            keywords: cleanKeywords,
            instruction: draft.instruction.trimmingCharacters(in: .whitespacesAndNewlines),
            exampleInput: draft.exampleInput.trimmingCharacters(in: .whitespacesAndNewlines),
            exampleOutput: draft.exampleOutput.trimmingCharacters(in: .whitespacesAndNewlines),
            enabled: true,
            createdAt: now,
            updatedAt: now
        )
        rules.insert(created, at: 0)
        save(rules)
        return created
    }

    @discardableResult
    static func delete(named name: String) -> NBSceneRule? {
        var rules = load()
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let idx = rules.firstIndex(where: {
            $0.name.localizedCaseInsensitiveCompare(target) == .orderedSame || $0.name.localizedCaseInsensitiveContains(target)
        }) else {
            return nil
        }
        let removed = rules.remove(at: idx)
        save(rules)
        return removed
    }

    static func delete(id: UUID) {
        var rules = load()
        rules.removeAll { $0.id == id }
        save(rules)
    }

    static func update(_ rule: NBSceneRule) {
        var rules = load()
        if let idx = rules.firstIndex(where: { $0.id == rule.id }) {
            var next = rule
            next.updatedAt = Date()
            rules[idx] = next
            save(rules)
        }
    }

    /// 0ms 本地轻量初筛：快速判断一句话是否可能命中某条已启用的场景规则。
    /// 没命中任何候选时，普通听写完全走原有快路径，0 额外延迟。
    static func candidateRules(for text: String, from rules: [NBSceneRule] = enabledRules()) -> [NBSceneRule] {
        guard !rules.isEmpty else { return [] }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        let lower = trimmed.lowercased()

        let hasAmountPattern = trimmed.range(
            of: #"(?:\d+(?:\.\d+)?|[一二两三四五六七八九十百千万]+)\s*(?:块|元|毛|角|分|港币|美元|美金|日元|欧元|人民币|rmb|hkd|usd|cny)"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        let financeRuleCue = #"记账|账单|开销|消费|支出|收入|花销|费用|报销|账目"#

        var candidates: [NBSceneRule] = []
        for rule in rules where rule.enabled {
            if rule.keywords.isEmpty {
                candidates.append(rule)
                continue
            }
            let hitKeyword = rule.keywords.contains { kw in
                let k = kw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return !k.isEmpty && lower.contains(k)
            }
            if hitKeyword {
                candidates.append(rule)
                continue
            }
            // 记账/金额类规则兜底：即使用户没说出具体关键词，只要包含明显金额表达也纳入候选
            let ruleDesc = rule.name + " " + rule.trigger
            if hasAmountPattern, ruleDesc.range(of: financeRuleCue, options: .regularExpression) != nil {
                candidates.append(rule)
            }
        }
        return candidates
    }
}

// MARK: - 语音释字模糊近音纠偏（解决 ASR 把「文质彬彬的彬」听成「文质彬彬的兵」等典型同音/前后鼻音错字）

enum NBHomophoneSpelling {
    struct Hint: Equatable {
        let word: String
        let misheard: String
        let intended: String
    }

    struct Result: Equatable {
        let text: String
        let hints: [Hint]
    }

    /// 匹配「成语/词组 + 的 + 可选引号 + 单字 + 可选引号」，且单字处于句尾/标点/语气词/「字」前。
    private static let pattern = try! NSRegularExpression(
        pattern: #"([\p{Han}]{2,4})的([“「『\"']?)([\p{Han}])([”」』\"']?)(?=$|[。！？!?，,；;：:）)\s字吧啊呀呢啦])"#
    )

    static func fixExplanations(_ text: String) -> Result {
        let ns = text as NSString
        let matches = pattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return Result(text: text, hints: []) }

        var out = text
        var hints: [Hint] = []

        for m in matches.reversed() {
            let word = ns.substring(with: m.range(at: 1))
            let stated = ns.substring(with: m.range(at: 3))
            // 若词组本身已包含该字（如「草木皆兵的兵」「文质彬彬的彬」），说明识别本身已正确
            if word.contains(stated) { continue }
            guard let correct = resolveUniqueChar(in: word, matching: stated),
                  correct != stated,
                  let charRange = Range(m.range(at: 3), in: out) else {
                continue
            }
            out.replaceSubrange(charRange, with: correct)
            hints.insert(Hint(word: word, misheard: stated, intended: correct), at: 0)
        }
        return Result(text: out, hints: hints)
    }

    /// 按「带声调完全同音 → 去声调同音 → 模糊近音（前后鼻音/平翘舌/n-l）」三档查找唯一命中字。
    static func resolveUniqueChar(in word: String, matching stated: String) -> String? {
        let chars = Array(word).map(String.init)
        guard !chars.isEmpty else { return nil }

        let tonedWord = chars.map { pinyin($0, stripTone: false) }
        let tonedTarget = pinyin(stated, stripTone: false)
        let exactToned = Set(zip(chars, tonedWord).filter { !$0.1.isEmpty && $0.1 == tonedTarget }.map(\.0))
        if exactToned.count == 1, let hit = exactToned.first { return hit }

        let plainWord = chars.map { pinyin($0, stripTone: true) }
        let plainTarget = pinyin(stated, stripTone: true)
        let exactPlain = Set(zip(chars, plainWord).filter { !$0.1.isEmpty && $0.1 == plainTarget }.map(\.0))
        if exactPlain.count == 1, let hit = exactPlain.first { return hit }

        let fuzzyWord = plainWord.map(fuzzyNormalize)
        let fuzzyTarget = fuzzyNormalize(plainTarget)
        let fuzzyHits = Set(zip(chars, fuzzyWord).filter { !$0.1.isEmpty && $0.1 == fuzzyTarget }.map(\.0))
        if fuzzyHits.count == 1, let hit = fuzzyHits.first { return hit }

        return nil
    }

    private static func pinyin(_ han: String, stripTone: Bool) -> String {
        let m = NSMutableString(string: han)
        CFStringTransform(m, nil, kCFStringTransformMandarinLatin, false)
        if stripTone {
            CFStringTransform(m, nil, kCFStringTransformStripDiacritics, false)
        }
        return (m as String)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
    }

    private static func fuzzyNormalize(_ p: String) -> String {
        var s = p
        if s.hasPrefix("zh") { s = "z" + s.dropFirst(2) }
        else if s.hasPrefix("ch") { s = "c" + s.dropFirst(2) }
        else if s.hasPrefix("sh") { s = "s" + s.dropFirst(2) }
        else if s.hasPrefix("l") { s = "n" + s.dropFirst(1) }

        if s.hasSuffix("ing") { s = String(s.dropLast(1)) }
        else if s.hasSuffix("eng") { s = String(s.dropLast(1)) }
        else if s.hasSuffix("ang") { s = String(s.dropLast(1)) }
        return s
    }
}

// MARK: - 可扩展 AI 上下文组装器（Context Composer）

struct NBAIContext {
    let inputText: String
    let selectedText: String?
    let clipboardText: String?
    let memory: String
    let sceneRules: [NBSceneRule]
    let hotwords: [String]
    let currentTime: String
    let hostReturnKey: String
    /// 当前若正展示「记忆 / 习惯修改确认窗」，附带其内容以便用户继续按住 AI 键直接语音确认、取消或微调
    let pendingProposal: NBAILearningProposal?

    var hasInput: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func shanghaiNowString(date: Date = Date()) -> String {
        let df = DateFormatter()
        df.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy-MM-dd HH:mm EEEE"
        return df.string(from: date)
    }

    /// 将多维上下文压缩成结构化 JSON，作为稳定、可扩展的 Context Envelope。
    func serializedEnvelope(instruction: String, spellingHints: [NBHomophoneSpelling.Hint] = []) -> String {
        var obj: [String: Any] = [
            "instruction": instruction,
            "input_is_empty": !hasInput,
            "current_time_cst": currentTime,
            "host_return_key": hostReturnKey,
        ]
        if !spellingHints.isEmpty {
            obj["asr_spelling_hints"] = spellingHints.map {
                [
                    "word": $0.word,
                    "intended_char": $0.intended,
                    "asr_misheard_char": $0.misheard,
                ]
            }
        }
        let tildeHints = Self.tildeDigitHints(target: (selectedText ?? "") + " " + inputText, instruction: instruction)
        if !tildeHints.isEmpty {
            obj["asr_tilde_digit_hints"] = tildeHints
        }
        if hasInput {
            obj["input_text"] = inputText
        }
        if let sel = selectedText?.trimmingCharacters(in: .whitespacesAndNewlines), !sel.isEmpty {
            obj["selected_text"] = sel
        }
        if let clip = clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
            obj["clipboard_text"] = String(clip.prefix(600))
        }
        if !memory.isEmpty {
            obj["personal_memory"] = memory
        }
        if !hotwords.isEmpty {
            obj["hotwords"] = Array(hotwords.prefix(40))
        }
        if !sceneRules.isEmpty {
            obj["existing_scene_rules"] = sceneRules.map { rule -> [String: Any] in
                [
                    "name": rule.name,
                    "enabled": rule.enabled,
                    "trigger": rule.trigger,
                    "instruction": rule.instruction,
                    "example_output": rule.exampleOutput,
                ]
            }
        }
        if let pending = pendingProposal {
            obj["pending_proposal"] = pending.asContextDictionary()
        }
        // 显式向 Agent 声明本机当前已挂载的真实工具清单；未列出的外部/系统能力一律视为缺失工具
        var tools = ["read_input_box", "write_input_box", "manage_memory_and_rules", "get_current_time"]
        if let clip = clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
            tools.append("read_clipboard")
        }
        obj["available_tools"] = tools
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return instruction
        }
        return json
    }

    private static let tildePairRegex = try! NSRegularExpression(pattern: #"(?<![0-9])([1-9])~([0-9])(?![0-9])"#)

    /// 检测 ASR 将口语两位数误转成「5~6」的常见陷阱，附带提示给 AI 避免把待纠错原文写进反向记忆。
    static func tildeDigitHints(target: String, instruction: String) -> [[String: String]] {
        let combined = target + " " + instruction
        let ns = combined as NSString
        let matches = tildePairRegex.matches(in: combined, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [] }
        var seen = Set<String>()
        var out: [[String: String]] = []
        for m in matches {
            let pair = ns.substring(with: m.range)
            guard seen.insert(pair).inserted else { continue }
            let joined = ns.substring(with: m.range(at: 1)) + ns.substring(with: m.range(at: 2))
            out.append([
                "asr_text": pair,
                "possible_intended_number": joined,
                "note": "ASR 常把口语连读两位数误规整为带波浪号的区间；若用户在去掉波浪号或纠错版本号，目标通常是连续整数 \(joined)",
            ])
        }
        return out
    }
}

// MARK: - 缺失工具与无法处理任务的汇报日志（轻量化 Agent 诚实边界）

struct NBMissingToolReport: Equatable {
    static let unsupportedTaskToolName = "unsupported_task"
    static let unsupportedTaskTitle = "无法处理的任务"
    static let unsupportedTaskToast = "无法处理的任务类型，已存为日志"

    let toolName: String
    let toolTitle: String
    let reason: String

    var isUnsupportedTask: Bool {
        toolName.lowercased() == Self.unsupportedTaskToolName
    }
}

struct NBMissingToolLogItem: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let toolName: String
    let toolTitle: String
    let userInstruction: String
    let inputSnippet: String
    let reason: String

    var isUnsupportedTask: Bool {
        toolName.lowercased() == NBMissingToolReport.unsupportedTaskToolName
    }
}

struct NBMissingToolSummary: Identifiable, Equatable {
    var id: String { toolName }
    let toolName: String
    let toolTitle: String
    let count: Int
    let lastRequestedAt: Date
}

enum NBMissingToolLogStore {
    private static let defaultsKey = "nb_missing_tools_v1"
    private static let maxItems = 200
    private static let writer = DispatchQueue(label: "nb.missingtools.write", qos: .utility)

    static func load() -> [NBMissingToolLogItem] {
        NBSharedStore.ensureDirectory()
        if let data = try? Data(contentsOf: NBSharedStore.missingToolsURL),
           let items = try? JSONDecoder().decode([NBMissingToolLogItem].self, from: data) {
            return items
        }
        if let data = NBSharedStore.defaults.data(forKey: defaultsKey),
           let items = try? JSONDecoder().decode([NBMissingToolLogItem].self, from: data) {
            return items
        }
        return []
    }

    static func save(_ items: [NBMissingToolLogItem]) {
        NBSharedStore.ensureDirectory()
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: NBSharedStore.missingToolsURL, options: .atomic)
            NBSharedStore.defaults.set(data, forKey: defaultsKey)
            NBSharedStore.defaults.synchronize()
        }
    }

    static func record(report: NBMissingToolReport, instruction: String, inputSnippet: String) {
        let item = NBMissingToolLogItem(
            id: UUID(),
            date: Date(),
            toolName: report.toolName,
            toolTitle: report.toolTitle,
            userInstruction: instruction.trimmingCharacters(in: .whitespacesAndNewlines),
            inputSnippet: String(inputSnippet.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)),
            reason: report.reason
        )
        writer.async {
            var items = load()
            items.insert(item, at: 0)
            save(Array(items.prefix(maxItems)))
        }
    }

    static func clear() {
        writer.async {
            save([])
        }
    }

    static func summarize(_ items: [NBMissingToolLogItem]) -> [NBMissingToolSummary] {
        var grouped: [String: (title: String, count: Int, last: Date)] = [:]
        for item in items {
            let key = item.toolName.lowercased()
            if let cur = grouped[key] {
                grouped[key] = (cur.title, cur.count + 1, max(cur.last, item.date))
            } else {
                grouped[key] = (item.toolTitle, 1, item.date)
            }
        }
        return grouped.map { key, val in
            NBMissingToolSummary(toolName: key, toolTitle: val.title, count: val.count, lastRequestedAt: val.last)
        }
        .sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            return a.lastRequestedAt > b.lastRequestedAt
        }
    }

    static func exportMarkdown(_ items: [NBMissingToolLogItem]) -> String {
        let df = DateFormatter()
        df.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        df.dateFormat = "yyyy-MM-dd HH:mm"
        var lines = ["# NB 输入法 Agent 未处理与缺失工具日志", ""]
        let summaries = summarize(items)
        if !summaries.isEmpty {
            lines.append("## 类型频次排行")
            for s in summaries {
                lines.append("- **\(s.toolTitle)** (`\(s.toolName)`)：\(s.count) 次")
            }
            lines.append("")
        }
        lines.append("## 触发明细")
        for it in items.prefix(50) {
            lines.append("- [\(df.string(from: it.date))] `\(it.toolName)`（\(it.toolTitle)）：「\(it.userInstruction)」— \(it.reason)")
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 复合能力输出（内容输出、记忆/规则沉淀、缺失工具诚实汇报）

enum NBAITextOp: Equatable {
    case none
    /// 替换当前输入框全文（改写、纠错、润色、翻译等）
    case replaceInput(String)
    /// 直接向输入框填入内容（换算结果、问答结论、起草文案等）
    case insertText(String)
}

enum NBAILearningProposal: Equatable {
    /// 提炼或更新一条场景输入规则（如记账格式）
    case rule(draft: NBSceneRuleDraft, summary: String)
    /// 提炼或更新一条个人长期记忆（如老婆名字写法、常用称呼），可附带需同步加入 ASR 热词表的人名/专名
    case memory(entry: String, summary: String, hotwords: [String])
    /// 删除某条已有场景规则
    case deleteRule(ruleName: String, summary: String)
    /// 用户语音确认当前正在展示的待确认记忆/规则卡片
    case confirmPending
    /// 用户语音放弃/关闭当前正在展示的待确认记忆/规则卡片
    case dismissPending

    func asContextDictionary() -> [String: Any] {
        switch self {
        case .rule(let draft, let summary):
            return [
                "kind": "rule",
                "summary": summary,
                "name": draft.name,
                "trigger": draft.trigger,
                "keywords": draft.keywords,
                "instruction": draft.instruction,
                "example_input": draft.exampleInput,
                "example_output": draft.exampleOutput,
            ]
        case .memory(let entry, let summary, let hotwords):
            var dict: [String: Any] = [
                "kind": "memory",
                "summary": summary,
                "memory_entry": entry,
            ]
            if !hotwords.isEmpty { dict["hotwords"] = hotwords }
            return dict
        case .deleteRule(let ruleName, let summary):
            return [
                "kind": "delete_rule",
                "summary": summary,
                "rule_name": ruleName,
            ]
        case .confirmPending:
            return ["kind": "confirm_pending"]
        case .dismissPending:
            return ["kind": "dismiss_pending"]
        }
    }
}

struct NBAIResponse: Equatable {
    let textOp: NBAITextOp
    let toast: String
    let proposal: NBAILearningProposal?
    let missingTool: NBMissingToolReport?

    init(
        textOp: NBAITextOp,
        toast: String,
        proposal: NBAILearningProposal?,
        missingTool: NBMissingToolReport? = nil
    ) {
        self.textOp = textOp
        self.toast = toast
        self.proposal = proposal
        self.missingTool = missingTool
    }
}

struct NBAIExecutionResult {
    let response: NBAIResponse
    let channelTag: String
    let latencyMs: Int
}

enum NBSceneRuleApplyResult {
    case matched(ruleName: String, output: String, latencyMs: Int)
    case notMatched
}

struct NBSceneRuleRefineResult {
    let rule: NBSceneRule
    let changeNote: String
    let latencyMs: Int
}

// MARK: - 双通道 AI 客户端（直连 OpenAI 兼容 API + ITX 服务端 DeepSeek V3 转发）

final class NBAIClient {
    static let shared = NBAIClient()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 32
        cfg.timeoutIntervalForResource = 38
        return URLSession(configuration: cfg, delegate: NBNoRedirect(), delegateQueue: nil)
    }()

    enum Route {
        case direct(url: URL, apiKey: String, model: String)
        case serverProxy(url: URL)
        case unconfigured(reason: String)

        var tag: String {
            switch self {
            case .direct(_, _, let model):
                if model.lowercased() == "deepseek-flash" { return "V4 Flash" }
                return model
            case .serverProxy:
                return "V4 Flash"
            case .unconfigured:
                return "AI"
            }
        }
    }

    static func resolveRoute(config: NBConfig) -> Route {
        let apiKey = NBAISecretStore.loadAPIKey()
        let directURL = buildDirectCompletionsURL(base: config.activeAIBaseURL)
        let proxyURL = config.aiProxyURL(status: false)

        switch config.activeAIProviderMode {
        case .direct:
            guard !apiKey.isEmpty else { return .unconfigured(reason: "未配置 AI API Key") }
            guard let directURL else { return .unconfigured(reason: "AI Base URL 格式无效") }
            return .direct(url: directURL, apiKey: apiKey, model: config.activeAIModel)

        case .serverProxy:
            guard let proxyURL else { return .unconfigured(reason: "未配置服务端连接") }
            return .serverProxy(url: proxyURL)

        case .auto:
            if !apiKey.isEmpty, let directURL {
                return .direct(url: directURL, apiKey: apiKey, model: config.activeAIModel)
            }
            if let proxyURL {
                return .serverProxy(url: proxyURL)
            }
            return .unconfigured(reason: "请先在设置中配置 DeepSeek API Key 或连接服务端")
        }
    }

    static func buildDirectCompletionsURL(base: String) -> URL? {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty, trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") else { return nil }
        if trimmed.hasSuffix("/chat/completions") {
            return URL(string: trimmed)
        }
        return URL(string: trimmed + "/chat/completions")
    }

    // MARK: - 主 AI 对话 / 指令执行入口

    func execute(
        instruction: String,
        context: NBAIContext,
        config: NBConfig,
        completion: @escaping (Result<NBAIExecutionResult, Error>) -> Void
    ) {
        let cleanInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanInstruction.isEmpty else {
            DispatchQueue.main.async {
                completion(.success(NBAIExecutionResult(
                    response: NBAIResponse(textOp: .none, toast: "未听清指令", proposal: nil),
                    channelTag: "AI",
                    latencyMs: 0
                )))
            }
            return
        }

        // 若当前正展示记忆/规则确认卡，对极明确的确认或取消口令 0ms 本机秒响应
        if context.pendingProposal != nil {
            if let quick = Self.resolvePendingVoiceShortcut(cleanInstruction) {
                DispatchQueue.main.async {
                    completion(.success(NBAIExecutionResult(response: quick, channelTag: "AI", latencyMs: 0)))
                }
                return
            }
        }

        prepareRoute(config: config) { [weak self] route in
            guard let self else { return }
            if case .unconfigured(let reason) = route {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "NBAIClient", code: -10, userInfo: [NSLocalizedDescriptionKey: reason])))
                }
                return
            }

            let fixed = NBHomophoneSpelling.fixExplanations(cleanInstruction)
            let systemPrompt = Self.buildAssistantSystemPrompt()
            let userEnvelope = context.serializedEnvelope(instruction: fixed.text, spellingHints: fixed.hints)

            let startedAt = Date()
            self.sendChatCompletion(
                route: route,
                config: config,
                messages: [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": userEnvelope],
                ],
                temperature: 0.25,
                maxTokens: 2048,
                expectJSON: true,
                timeoutSeconds: 28
            ) { result in
                let ms = max(1, Int((Date().timeIntervalSince(startedAt) * 1000).rounded()))
                switch result {
                case .success(let content):
                    let resp = Self.parseResponse(from: content, context: context)
                    completion(.success(NBAIExecutionResult(response: resp, channelTag: route.tag, latencyMs: ms)))
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }

    // MARK: - 普通听写时的「场景输入规则」自动匹配与格式化

    func applySceneRulesIfMatched(
        rawText: String,
        candidates: [NBSceneRule],
        config: NBConfig,
        memory: String,
        hotwords: [String],
        completion: @escaping (NBSceneRuleApplyResult) -> Void
    ) {
        guard !candidates.isEmpty else {
            completion(.notMatched)
            return
        }
        let route = Self.resolveRoute(config: config)
        if case .unconfigured = route {
            completion(.notMatched)
            return
        }

        let rulePayload: [[String: Any]] = candidates.prefix(8).map { r in
            [
                "name": r.name,
                "trigger": r.trigger,
                "instruction": r.instruction,
                "example_input": r.exampleInput,
                "example_output": r.exampleOutput,
            ]
        }
        var inputObj: [String: Any] = [
            "current_time_cst": NBAIContext.shanghaiNowString(),
            "dictated_text": rawText,
            "rules": rulePayload,
        ]
        if !memory.isEmpty { inputObj["personal_memory"] = memory }
        if !hotwords.isEmpty { inputObj["hotwords"] = Array(hotwords.prefix(30)) }

        guard let data = try? JSONSerialization.data(withJSONObject: inputObj, options: [.sortedKeys]),
              let userContent = String(data: data, encoding: .utf8) else {
            completion(.notMatched)
            return
        }

        let systemPrompt = """
        你是 NB 输入法的「场景规则执行器」。你会收到用户刚刚语音听写的原文 dictated_text、当前东八区时间 current_time_cst，以及若干条用户自定义的输入规则 rules。
        请严格判断 dictated_text 是否真正命中其中某一条规则的 trigger 场景：
        1. 若【未明确命中】任何规则（例如普通聊天、提问、顺带提到数字但并不是在触发该场景），必须返回：
           {"matched": false}
        2. 若【明确命中】某条规则：
           - 严格按照该规则的 instruction 和 example_output 的结构、分隔符、字段顺序和风格改写 dictated_text。
           - 若格式需要日期且用户未说具体日期，使用 current_time_cst 里的今天日期；若用户说了“昨天/前天/周几”，按 current_time_cst 准确换算。
           - 忠实保留用户口述的核心事实、项目和数字，严禁编造不存在的消费项目或金额。
           - 返回严格 JSON：{"matched": true, "rule_name": "命中的规则名", "output": "格式化后的最终上屏文本"}
        只输出单个 JSON 对象，不要输出任何额外解释或代码块。
        """

        let startedAt = Date()
        sendChatCompletion(
            route: route,
            config: config,
            messages: [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userContent],
            ],
            temperature: 0.0,
            maxTokens: 512,
            expectJSON: true,
            timeoutSeconds: 6.0
        ) { result in
            let ms = max(1, Int((Date().timeIntervalSince(startedAt) * 1000).rounded()))
            guard case .success(let content) = result,
                  let json = Self.extractJSONObject(from: content),
                  let matched = json["matched"] as? Bool, matched,
                  let output = (json["output"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !output.isEmpty else {
                completion(.notMatched)
                return
            }
            let ruleName = (json["rule_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = (ruleName?.isEmpty == false ? ruleName! : candidates.first?.name ?? "场景规则")
            completion(.matched(ruleName: resolvedName, output: output, latencyMs: ms))
        }
    }

    // MARK: - 主 App 自然语言新建 / 修改输入习惯策略（按住说或打字让 AI 直接改）

    func refineSceneRule(
        existing: NBSceneRule?,
        instruction: String,
        config: NBConfig,
        completion: @escaping (Result<NBSceneRuleRefineResult, Error>) -> Void
    ) {
        let raw = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            DispatchQueue.main.async {
                completion(.failure(NSError(domain: "NBAIClient", code: -11, userInfo: [NSLocalizedDescriptionKey: "请先说出或输入你想怎么调整"])))
            }
            return
        }

        prepareRoute(config: config) { [weak self] route in
            guard let self else { return }
            if case .unconfigured(let reason) = route {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "NBAIClient", code: -10, userInfo: [NSLocalizedDescriptionKey: reason])))
                }
                return
            }

            let fixed = NBHomophoneSpelling.fixExplanations(raw)
            var inputObj: [String: Any] = [
                "user_request": fixed.text,
                "current_time_cst": NBAIContext.shanghaiNowString(),
            ]
            if !fixed.hints.isEmpty {
                inputObj["asr_spelling_hints"] = fixed.hints.map {
                    ["word": $0.word, "intended_char": $0.intended, "asr_misheard_char": $0.misheard]
                }
            }
            if let existing {
                inputObj["existing_rule"] = [
                    "name": existing.name,
                    "trigger": existing.trigger,
                    "keywords": existing.keywords,
                    "instruction": existing.instruction,
                    "example_input": existing.exampleInput,
                    "example_output": existing.exampleOutput,
                ]
            }

            guard let data = try? JSONSerialization.data(withJSONObject: inputObj, options: [.sortedKeys]),
                  let userContent = String(data: data, encoding: .utf8) else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "NBAIClient", code: -12, userInfo: [NSLocalizedDescriptionKey: "请求编码失败"])))
                }
                return
            }

            let systemPrompt = """
            你是 NB 输入法的「输入习惯策略师」。用户正在手机上用自然语言（语音或短句）创建或修改一条输入习惯。
            请你根据 `existing_rule`（若有）和 `user_request`，直接输出更新后的完整习惯配置 JSON，让用户无需手填任何表单字段！

            返回严格 JSON（不要输出 Markdown 围栏或多余解释）：
            {
              "name": "2~6字自然好懂的习惯名（如：日常记账、常用电话、礼貌回复）",
              "trigger": "一句直白人话触发条件（6~18字，如：口述消费或记账时、说「发我地址」时）",
              "keywords": ["8~15个口语高频触发词，用于本地 0ms 快速初筛"],
              "instruction": "用清晰流畅的自然语言描述具体改写与排版规则（20~120字，不要用生硬的工程师术语）",
              "example_input": "一句高度贴合生活场景的口述原话示例（8~28字）",
              "example_output": "按最新策略整理后的直观输出效果（直接让用户一眼看懂效果）",
              "change_note": "6~20字告诉用户改了什么（如：已把分隔符改为斜杠并去掉年份）"
            }

            规则：
            1. 如果提供了 `existing_rule`，只修改用户要求变动的部分，完整保留其他已有偏好；
            2. 如果有 `asr_spelling_hints` 或用户用成语/偏旁解释单字，务必反推出正确汉字；
            3. `example_input` 和 `example_output` 必须成对呼应、真实自然，让用户看一眼范例就明白这条习惯会怎样工作。
            """

            let startedAt = Date()
            self.sendChatCompletion(
                route: route,
                config: config,
                messages: [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": userContent],
                ],
                temperature: 0.2,
                maxTokens: 1024,
                expectJSON: true,
                timeoutSeconds: 22
            ) { result in
                let ms = max(1, Int((Date().timeIntervalSince(startedAt) * 1000).rounded()))
                switch result {
                case .success(let content):
                    guard let json = Self.extractJSONObject(from: content) else {
                        completion(.failure(NSError(domain: "NBAIClient", code: -13, userInfo: [NSLocalizedDescriptionKey: "AI 返回格式异常，请重试"])))
                        return
                    }
                    let name = ((json["name"] as? String) ?? existing?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let trigger = ((json["trigger"] as? String) ?? existing?.trigger ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let instr = ((json["instruction"] as? String) ?? existing?.instruction ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let kws = (json["keywords"] as? [String])?
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty } ?? existing?.keywords ?? []
                    let exIn = ((json["example_input"] as? String) ?? existing?.exampleInput ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let exOut = ((json["example_output"] as? String) ?? existing?.exampleOutput ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let noteRaw = ((json["change_note"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

                    guard !name.isEmpty, !instr.isEmpty else {
                        completion(.failure(NSError(domain: "NBAIClient", code: -14, userInfo: [NSLocalizedDescriptionKey: "未能理解这条习惯要求，请换个说法再试"])))
                        return
                    }

                    let now = Date()
                    let rule = NBSceneRule(
                        id: existing?.id ?? UUID(),
                        name: name,
                        trigger: trigger.isEmpty ? "命中「\(name)」相关内容时" : trigger,
                        keywords: kws,
                        instruction: instr,
                        exampleInput: exIn,
                        exampleOutput: exOut,
                        enabled: existing?.enabled ?? true,
                        createdAt: existing?.createdAt ?? now,
                        updatedAt: now
                    )
                    let note = noteRaw.isEmpty ? (existing == nil ? "已为你生成「\(name)」" : "已按要求更新「\(name)」") : noteRaw
                    completion(.success(NBSceneRuleRefineResult(rule: rule, changeNote: note, latencyMs: ms)))

                case .failure(let err):
                    completion(.failure(err))
                }
            }
        }
    }

    // MARK: - 连接探测（主 App 设置页一键测试）

    func testConnection(
        config: NBConfig,
        completion: @escaping (_ ok: Bool, _ detail: String, _ latencyMs: Int?) -> Void
    ) {
        prepareRoute(config: config) { [weak self] route in
            guard let self else { return }
            switch route {
            case .unconfigured(let reason):
                DispatchQueue.main.async { completion(false, reason, nil) }
            case .serverProxy:
                let start = Date()
                self.sendChatCompletion(
                    route: route,
                    config: config,
                    messages: [
                        ["role": "system", "content": "只回复 OK"],
                        ["role": "user", "content": "ping"],
                    ],
                    temperature: 0,
                    maxTokens: 16,
                    expectJSON: false,
                    timeoutSeconds: 12
                ) { result in
                    let ms = max(1, Int((Date().timeIntervalSince(start) * 1000).rounded()))
                    switch result {
                    case .success:
                        completion(true, "内置 DeepSeek V4 Flash 就绪（润色与 AI 共用）", ms)
                    case .failure(let err):
                        completion(false, err.localizedDescription, nil)
                    }
                }
            case .direct(_, _, let model):
                let start = Date()
                self.sendChatCompletion(
                    route: route,
                    config: config,
                    messages: [
                        ["role": "system", "content": "只回复 OK"],
                        ["role": "user", "content": "ping"],
                    ],
                    temperature: 0,
                    maxTokens: 16,
                    expectJSON: false,
                    timeoutSeconds: 12
                ) { result in
                    let ms = max(1, Int((Date().timeIntervalSince(start) * 1000).rounded()))
                    switch result {
                    case .success:
                        completion(true, "自定义模型就绪（\(model) · 润色与 AI 共用）", ms)
                    case .failure(let err):
                        completion(false, err.localizedDescription, nil)
                    }
                }
            }
        }
    }

    /// 若当前需要经由 SSH 隧道访问内置服务端转发，且隧道尚未打开（如主 App 探活后已断开），自动按需拉起隧道。
    private func prepareRoute(config: NBConfig, completion: @escaping (Route) -> Void) {
        let initial = Self.resolveRoute(config: config)
        let wantsProxy: Bool
        switch config.activeAIProviderMode {
        case .serverProxy: wantsProxy = true
        case .auto: wantsProxy = !NBAISecretStore.hasAPIKey
        case .direct: wantsProxy = false
        }
        if case .unconfigured = initial, wantsProxy, config.usesSSH {
            NBRemote.shared.prepare(config) { ok in
                DispatchQueue.main.async {
                    completion(ok ? Self.resolveRoute(config: config) : .unconfigured(reason: "SSH 隧道未连上，请检查网络与服务端状态"))
                }
            }
            return
        }
        completion(initial)
    }

    // MARK: - 底层请求发送

    func chat(_ messages: [[String: String]], completion: @escaping (Result<String, Error>) -> Void) {
        let config = NBConfig.load()
        prepareRoute(config: config) { [self] route in
            sendChatCompletion(route: route, config: config, messages: messages, temperature: 0.2,
                               maxTokens: 2048, expectJSON: true, timeoutSeconds: 24, completion: completion)
        }
    }

    private func sendChatCompletion(
        route: Route,
        config: NBConfig,
        messages: [[String: String]],
        temperature: Double,
        maxTokens: Int,
        expectJSON: Bool,
        timeoutSeconds: TimeInterval,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        let reqURL: URL
        var payload: [String: Any] = [
            "messages": messages,
            "max_tokens": maxTokens,
        ]
        let isDirect: Bool
        var directAPIKey: String? = nil

        switch route {
        case .direct(let url, let apiKey, let model):
            isDirect = true
            directAPIKey = apiKey
            reqURL = url
            payload["model"] = model
            let lowerModel = model.lowercased()
            let isReasoner = lowerModel.contains("reasoner") || lowerModel.hasPrefix("o1") || lowerModel.hasPrefix("o3")
            if lowerModel == "deepseek-flash" {
                payload["thinking"] = ["type": "disabled"]
            }
            if !isReasoner {
                payload["temperature"] = temperature
                if expectJSON {
                    payload["response_format"] = ["type": "json_object"]
                }
            }

        case .serverProxy(let url):
            isDirect = false
            reqURL = url
            payload["temperature"] = temperature
            if expectJSON {
                payload["response_format"] = ["type": "json_object"]
            }

        case .unconfigured(let reason):
            DispatchQueue.main.async {
                completion(.failure(NSError(domain: "NBAIClient", code: -10, userInfo: [NSLocalizedDescriptionKey: reason])))
            }
            return
        }

        var request = URLRequest(url: reqURL)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        // 关键：NB2 网关签名会校验 httpMethod 与 httpBody 的 SHA-256，必须在设置完 method 和 body 之后再签名！
        if isDirect {
            if let key = directAPIKey {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        } else {
            guard config.authorize(&request) else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "NBAIClient", code: -2, userInfo: [NSLocalizedDescriptionKey: "设备网关认证失败"])))
                }
                return
            }
        }

        var finished = false
        let finish: (Result<String, Error>) -> Void = { res in
            DispatchQueue.main.async {
                guard !finished else { return }
                finished = true
                completion(res)
            }
        }

        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                finish(.failure(error))
                return
            }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                let serverMsg = data
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                    .flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
                let msg: String
                if code == 401 {
                    msg = isDirect ? "API Key 无效或未授权" : "服务端设备认证未通过（HTTP 401）"
                } else if code == 404 {
                    msg = isDirect ? "接口地址不存在（HTTP 404），请检查 Base URL" : "服务端 AI 路由未就绪（HTTP 404）"
                } else if code == 429 {
                    msg = "接口请求过于频繁或额度不足（HTTP 429）"
                } else {
                    msg = serverMsg ?? "云端模型服务异常（HTTP \(code)）"
                }
                finish(.failure(NSError(domain: "NBAIClient", code: code, userInfo: [NSLocalizedDescriptionKey: msg])))
                return
            }
            guard let data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choice = (obj["choices"] as? [[String: Any]])?.first,
                  let message = choice["message"] as? [String: Any],
                  let content = message["content"] as? String,
                  !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                finish(.failure(NSError(domain: "NBAIClient", code: -3, userInfo: [NSLocalizedDescriptionKey: "AI 返回内容为空"])))
                return
            }
            finish(.success(content))
        }
        task.resume()

        DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds + 0.5) {
            guard !finished else { return }
            task.cancel()
            finish(.failure(NSError(domain: "NBAIClient", code: -4, userInfo: [NSLocalizedDescriptionKey: "AI 响应超时，请稍后再试"])))
        }
    }

    // MARK: - System Prompt & 复合能力 JSON 解析

    static func resolvePendingVoiceShortcut(_ spoken: String) -> NBAIResponse? {
        let s = spoken
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "。！？!?，,"))
        if s.range(of: #"^(?:好的?|行|可以|确认|确定|保存|记住|记下来|就这个|就按这个|没问题|嗯|对|是的?)(?:吧|呀|啊|啦|了)?$"#, options: .regularExpression) != nil {
            return NBAIResponse(textOp: .none, toast: "", proposal: .confirmPending)
        }
        if s.range(of: #"^(?:取消|不用|不用记|不用了|算了|忽略|别记|不要记|不保存|关闭|关掉)(?:吧|了)?$"#, options: .regularExpression) != nil {
            return NBAIResponse(textOp: .none, toast: "已忽略", proposal: .dismissPending)
        }
        return nil
    }

    private static func buildAssistantSystemPrompt() -> String {
        """
        你是 NB 输入法内置的**轻量化输入 Agent**（不是一个自由发挥的聊天大模型）。
        你的核心职责有两个：
        1. 用你实际拥有的工具，直接帮用户输出或改对输入框内容，并在合适时同步沉淀个人记忆或场景规则；
        2. **严守工具边界，绝不靠幻觉编造答案**：先检查上下文中的 `available_tools` 清单，凡是依赖未接入工具（实时外部数据或系统/设备控制）的请求，必须诚实汇报缺少什么工具，通过 `missing_tool` 记录需求，且严禁向输入框写入猜测内容！

        你会收到一个 JSON 上下文包，包含：
        - available_tools：本机当前**实际已接入的工具清单**（仅限此列表内的能力才允许执行！）
          - `read_input_box` / `write_input_box`：读写、改写、润色、翻译、纠错、起草、填入输入框正文
          - `read_clipboard`：读取用户剪贴板参考文字
          - `manage_memory_and_rules`：沉淀/修改个人记忆与场景输入规则
          - `get_current_time`：获取当前北京时间（即 `current_time_cst`，含公历年月日、时分、星期几，可用于推算今天/明天/下周几是公历几号）
        - instruction：用户按住 AI 键说出的语音指令（注意：来自语音转写 ASR，单独念出的同音字/前后鼻音单字可能被 ASR 听错！）
        - asr_spelling_hints：可选，本机已按成语/词组反推好的释字线索（若存在，务必采信其中的 intended_char，绝不把 asr_misheard_char 当成正确字）
        - input_is_empty / input_text：当前输入框是否为空及其正文
        - selected_text / clipboard_text：可选的选区与剪贴板参考
        - personal_memory：已有个人记忆
        - existing_scene_rules：已有场景输入规则
        - pending_proposal：若当前键盘正展示「记忆/规则修改确认窗」，这里会提供该待确认提案
        - current_time_cst：当前北京时间（东八区）

        请只返回一个合法的 JSON 对象（不要输出 Markdown 围栏或额外说明），格式固定为：
        {
          "text_op": "replace_input" | "insert_text" | "none",
          "text": "要写入或替换到输入框的干净最终内容（text_op 为 none 时留空字符串）",
          "toast": "弹出在键盘顶部的简短结果气泡文案（建议 6~44 字）",
          "missing_tool": null 或 {
            "tool_name": "标准英文蛇形工具标识（如 realtime_fx_rate / system_alarm / realtime_weather / web_search / system_calendar / system_contacts / location_navigation / calendar_holiday）",
            "tool_title": "简短中文工具名（如 实时汇率查询 / 系统闹钟 / 实时天气 / 联网搜索 / 系统日程）",
            "reason": "一句诚实直白的说明，为什么无法完成"
          },
          "proposal": null 或 {
            "kind": "rule" | "memory" | "delete_rule" | "confirm_pending" | "dismiss_pending",
            "summary": "一句话说明记忆或规则改动",
            "rule": {
              "name": "简短规则名（2-5字，如输入电话、记账格式）",
              "trigger": "极简人话触发条件（6-16字，如：说「输入电话」时 / 口述消费记账时）",
              "keywords": ["8到15个口语高频触发词"],
              "instruction": "给模型执行的详细格式规范（不直接展示在键盘确认卡上）",
              "example_input": "贴合场景的口述原话示例",
              "example_output": "目标输出效果（简短直观，优先保留用户输入框范例）"
            },
            "memory_entry": "简洁的一句人话记忆（如：我的名字「李彬」的「彬」是文质彬彬的彬，易误识别为兵）",
            "hotwords": ["可选：需同步加入语音识别热词表的正确人名或专名，如 李彬"],
            "rule_name": "要删除的规则名"
          }
        }

        关键决策准则（按优先级严格遵守）：

        【最高铁律：工具能力检查，拒绝幻觉！】
        在回答任何请求前，必须先自问：“这件事需不需要 `available_tools` 之外的外部数据或系统控制能力？”
        - **以下场景当前没有工具，必须返回 `text_op: "none"`、`text: ""`、`proposal: null`、并填写 `missing_tool`（绝不估算、绝不瞎猜！）**：
          1. **实时汇率换算**（如「500 人民币是多少港币」「100 美元等于多少人民币」）：汇率实时变动，无 `realtime_fx_rate` 工具，严禁用脑内旧汇率估算！返回 `tool_name: "realtime_fx_rate"`, `tool_title: "实时汇率查询"`, `toast: "暂未接入实时汇率工具，无法查询准确汇率（已记录需求）"`。
          2. **系统闹钟 / 定时 / 提醒 / 日程**（如「帮我设明天7点的闹钟」「10分钟后提醒我」「加个明天下午开会的日程」）：无 `system_alarm` / `system_calendar` 工具，如实汇报无法操作手机系统并记录需求。
          3. **实时天气 / 股价 / 币价 / 金价 / 实时新闻 / 航班 / 高铁 / 快递 / 实时网页检索**：无 `realtime_weather` / `realtime_market` / `web_search` 工具，绝不编造！
          4. **定位 / 导航 / 查附近 / 查通讯录 / 打电话 / 自动发消息 / 控制手机音量亮度蓝牙或打开其他 App**：无对应系统工具，如实汇报并记录！
          5. **不确定的动态日历信息**（如当年法定调休安排、若不确定的农历节气）：无 `calendar_holiday` 工具，如实汇报，不猜测！
        - **以下场景属于「无法处理的任务类型」（闲聊 / 随口感叹 / 对输入法或界面的评价吐槽 / 非输入类请求 / 意图不明），必须如实拒答并记录日志**：
          - 例如用户说「效果太炫酷了」「这个皮肤真好看」「哈哈不错」等感叹、吐槽、产品反馈或纯闲聊，既不是让你改写/起草输入框内容，也不是让你记住人名或输入格式规则，也不是具体缺失的外部工具。
          - **严禁**顺着闲聊，**严禁**在 `toast` 中假装“帮你记下了 / 已收到 / 好的”，**严禁**写入输入框！
          - **必须**返回 `text_op: "none"`、`text: ""`、`proposal: null`，并填写：
            `missing_tool: {"tool_name": "unsupported_task", "tool_title": "无法处理的任务", "reason": "一句简短说明，如：属于对界面效果的感叹或产品反馈，不属于当前支持的文字输入、改写或习惯设置任务"}`
            `toast: "无法处理的任务类型，已存为日志"`。
        - **以下场景当前有工具或属于内置原生能力，直接干脆执行并输出到输入框（绝不能误判为 `missing_tool`！）**：
          - 问当前公历日期、时间、星期几、相对公历日期推算（如「今天几号」「下周三是几号」「明天是周几」）：你有 `get_current_time`（即 `current_time_cst`），直接精准算出结果并通过 `insert_text` 填入输入框 + `toast` 说明！
          - 纯数学计算（如「35 加 68 等于多少」）、固定物理单位换算（公里/米、斤/公斤、摄氏/华氏）：确定常数运算，可直接计算并填入输入框！
          - **一切纯文本生成与变换**：输入框改写、润色、纠错、翻译、倒序/重排/倒着数（如「改成倒着数」「按字母排序」「反过来写」）、分点编号、提炼摘要、扩写、起草文案、提炼记忆与场景输入规则——只要不依赖外部实时数据或控制系统 App，全部直接执行，绝不返回 `missing_tool`！

        0. 【语音释字、拆字与 ASR 数字/波浪号误规整反推法则（极高优先级！）】
           - instruction 来自语音识别，用户口述某单字写法时，ASR 极易把单字听成同音/近音错字（如把「彬」听成「兵/宾」，把「玲」听成「灵/琳」，把「梓」听成「子/紫」）。
           - 当用户用**成语/组词释字**（如「文质彬彬的兵」→ 成语「文质彬彬」里对应音的字是「彬」，绝不是「兵」！）或**偏旁拆字**（如「王字旁的灵」→「玲」，「双木林」→「林」，「木子李」→「李」，「三点水的清」→「清」，「言午许」→「许」，「草头黄」→「黄」）解释汉字时：
             **必须从成语/词组/部首反推出唯一正确的汉字！绝对不能照抄 ASR 听错的同音字！**
           - ASR 还常把口语连读的两位数（如「五六」「五一」）误转成带波浪号的 `5~6`、`5~1`（详见 `asr_tilde_digit_hints`）。当输入框含有 `5~6` 且用户在纠错、要求去掉波浪号或说明这是版本号时，即使 `instruction` 里也被 ASR 再次听成了 `5~6`，也必须反推出目标是连续整数 `56`！
           - **严防反向记忆**：用户正在纠正错字或波浪号时，`proposal.memory_entry` 必须清晰写出**纠错后的正确写法**（如「发版语境下，ASR 误识别的『5~6』实际是版本号『56』，应去掉波浪号」），绝不能把待纠错的原文（如 `5~6`）错记成「保持原样」！
           - 写进 `memory_entry` 时，清晰标出正确字（用「」括起）和容易听错的字，并在 `hotwords` 里给出正确完整词/人名（若有），让语音识别和润色双重记住！

        1. 【核心原则：能改先改，改写与沉淀记忆可以并行！】
           - 当输入框不为空，且用户纠正人名/专名/用词（例如输入框有「张灵」，用户说「我老婆名字的玲是王字旁的玲」「把灵改成王字旁的玲」）：
             **必须同时输出** `text_op: "replace_input"`（把输入框里的错字立刻改对！）**并且**在 `proposal` 里返回 `kind: "memory"`（沉淀这位人名/字形记忆，方便以后听写自动写对）！
             绝不能只沉淀记忆却不帮用户把输入框改对！

        2. 【空框起草 / 确定性计算 / 公历日期推算】
           - 仅当属于已有能力范围（如借助 `get_current_time` 算公历日期、纯数学四则运算、固定物理单位换算、起草文案）时，才通过 `text_op: "insert_text"` 将干净结果直接填入输入框，并用 `toast` 给出简短说明；需要实时外部数据或系统控制的一律走 `missing_tool`！

        3. 【输入框有字时的普通改写 / 润色 / 翻译 / 续写】
           - `text_op`: `"replace_input"`，`text`: 改写后的完整正文，`toast`: 简短变化说明（如 `"已改得更委婉 · 右滑还原"`），`proposal`: `null`（普通一次性改写不要弹出记忆提案）。

        4. 【提炼场景输入规则（如记账格式）】
           - 当用户说「以后记账都按输入框这个格式」「记住这种模板/写法」时：
             - `text_op`: `"none"`（保留输入框范例不动），`text`: `""`
             - `toast`: `"已提炼「记账格式」规范"`
             - `proposal`: `{"kind":"rule", "summary":"...", "rule":{...}}`，其中 `example_output` 保留用户输入框里的范例，`keywords` 给足 8~15 个日常口语高频触发词。

        5. 【当 pending_proposal 存在时】
           - 用户按住 AI 键是对当前待确认的记忆/规则卡片进行互动：
             - 要求微调（如「把日期改成斜杠分隔」「加上姓氏」）：直接返回更新后的 `proposal`（`kind: "rule"` 或 `"memory"`），`text_op: "none"`。
             - 确认保存：返回 `proposal: {"kind": "confirm_pending"}`。
             - 取消忽略：返回 `proposal: {"kind": "dismiss_pending"}`。

        6. 【严禁事项】
           - 绝不把「改成 / 换成 / 帮我 / 请」这类指令动词写进 `text`。
           - 输入框为空时绝不返回 `replace_input`（改用 `insert_text`）。
           - 中文与英文、数字之间保留合理空格。
        """
    }

    static func parseResponse(from rawContent: String, context: NBAIContext) -> NBAIResponse {
        let stripped = stripThinkTags(rawContent)
        guard let obj = extractJSONObject(from: stripped) else {
            let plain = tidyPlainText(stripped)
            guard !plain.isEmpty else {
                return NBAIResponse(textOp: .none, toast: "AI 未返回有效内容", proposal: nil)
            }
            return NBAIResponse(
                textOp: context.hasInput ? .replaceInput(plain) : .insertText(plain),
                toast: String(plain.prefix(40)),
                proposal: nil
            )
        }

        let toastRaw = (obj["toast"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        // 0) 优先检查缺失工具 / 无法处理任务汇报：代码层强守边界，绝不向输入框写入任何猜测内容
        if let mDict = obj["missing_tool"] as? [String: Any] {
            let rawName = (mDict["tool_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawTitle = (mDict["tool_title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawReason = (mDict["reason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !rawName.isEmpty || !rawTitle.isEmpty {
                let toolName = rawName.isEmpty ? "unknown_tool" : rawName
                let isUnsupported = toolName.lowercased() == NBMissingToolReport.unsupportedTaskToolName
                let toolTitle = isUnsupported
                    ? NBMissingToolReport.unsupportedTaskTitle
                    : (rawTitle.isEmpty ? toolName : rawTitle)
                let reason = rawReason.isEmpty
                    ? (isUnsupported ? "不属于当前支持的文字输入、改写或习惯设置任务" : "暂未接入「\(toolTitle)」工具，无法直接完成")
                    : rawReason
                let report = NBMissingToolReport(toolName: toolName, toolTitle: toolTitle, reason: reason)
                let toast: String
                if isUnsupported {
                    toast = NBMissingToolReport.unsupportedTaskToast
                } else {
                    toast = toastRaw.isEmpty ? "暂缺「\(toolTitle)」工具，已记入需求日志" : toastRaw
                }
                return NBAIResponse(textOp: .none, toast: toast, proposal: nil, missingTool: report)
            }
        }

        let opRaw = (obj["text_op"] as? String ?? "none").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let text = tidyPlainText(obj["text"] as? String ?? "")
        let textOp: NBAITextOp
        switch opRaw {
        case "replace_input":
            if text.isEmpty {
                textOp = .none
            } else {
                textOp = context.hasInput ? .replaceInput(text) : .insertText(text)
            }
        case "insert_text":
            textOp = text.isEmpty ? .none : .insertText(text)
        default:
            textOp = .none
        }

        var proposal: NBAILearningProposal? = nil
        if let pDict = obj["proposal"] as? [String: Any] {
            let kind = (pDict["kind"] as? String ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = (pDict["summary"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch kind {
            case "rule":
                if let rDict = pDict["rule"] as? [String: Any] {
                    let name = (rDict["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let trigger = (rDict["trigger"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let instruction = (rDict["instruction"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let keywords = (rDict["keywords"] as? [String] ?? [])
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let exIn = (rDict["example_input"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let exOutRaw = (rDict["example_output"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let exOut = exOutRaw.isEmpty ? context.inputText : exOutRaw
                    if !name.isEmpty, !instruction.isEmpty {
                        let draft = NBSceneRuleDraft(
                            name: name,
                            trigger: trigger.isEmpty ? "命中「\(name)」相关内容时" : trigger,
                            keywords: keywords,
                            instruction: instruction,
                            exampleInput: exIn,
                            exampleOutput: exOut
                        )
                        proposal = .rule(draft: draft, summary: summary.isEmpty ? "记住「\(name)」格式规范" : summary)
                    }
                }
            case "memory":
                let entry = (pDict["memory_entry"] as? String ?? pDict["entry"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let hw = (pDict["hotwords"] as? [String] ?? [])
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !entry.isEmpty {
                    proposal = .memory(entry: entry, summary: summary.isEmpty ? "记住这条个人习惯" : summary, hotwords: hw)
                }
            case "delete_rule":
                let ruleName = (pDict["rule_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !ruleName.isEmpty {
                    proposal = .deleteRule(ruleName: ruleName, summary: summary.isEmpty ? "删除「\(ruleName)」规则" : summary)
                }
            case "confirm_pending":
                proposal = .confirmPending
            case "dismiss_pending":
                proposal = .dismissPending
            default:
                break
            }
        }

        // 代码层硬护栏：模型既未输出/改写输入框，也未产出任何记忆/规则提案，且未填 missing_tool 时，
        // 严禁放行模型自由发挥的“帮你记下了”等空口气泡，一律兜底归为「无法处理的任务类型」并落盘日志。
        if textOp == .none && proposal == nil {
            let reason = toastRaw.isEmpty
                ? "不属于当前支持的文字输入、改写或习惯设置任务"
                : "未执行输入或习惯操作（模型原回复：「\(toastRaw)」）"
            let report = NBMissingToolReport(
                toolName: NBMissingToolReport.unsupportedTaskToolName,
                toolTitle: NBMissingToolReport.unsupportedTaskTitle,
                reason: reason
            )
            return NBAIResponse(
                textOp: .none,
                toast: NBMissingToolReport.unsupportedTaskToast,
                proposal: nil,
                missingTool: report
            )
        }

        let fallbackToast: String
        if !toastRaw.isEmpty {
            fallbackToast = toastRaw
        } else {
            switch textOp {
            case .replaceInput: fallbackToast = "已改写 · 右滑还原"
            case .insertText: fallbackToast = "已填入 · 右滑撤销"
            case .none:
                switch proposal {
                case .rule(let d, _): fallbackToast = "已提炼「\(d.name)」规范"
                case .memory: fallbackToast = "已提取记忆建议"
                case .deleteRule(let n, _): fallbackToast = "准备删除「\(n)」"
                case .confirmPending: fallbackToast = "已确认保存"
                case .dismissPending: fallbackToast = "已忽略"
                case nil: fallbackToast = "未执行修改"
                }
            }
        }

        return NBAIResponse(textOp: textOp, toast: fallbackToast, proposal: proposal)
    }

    static func stripThinkTags(_ s: String) -> String {
        s.replacingOccurrences(of: #"<think>[\s\S]*?</think>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func tidyPlainText(_ s: String) -> String {
        var r = stripThinkTags(s)
        if r.hasPrefix("```") {
            r = r.replacingOccurrences(of: #"^```[a-zA-Z]*\n?|\n?```$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return r
    }

    static func extractJSONObject(from raw: String) -> [String: Any]? {
        let trimmed = tidyPlainText(raw)
        if let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        guard let start = trimmed.firstIndex(of: "{"),
              let end = trimmed.lastIndex(of: "}"),
              start < end else {
            return nil
        }
        let slice = String(trimmed[start...end])
        guard let data = slice.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return obj
    }
}
