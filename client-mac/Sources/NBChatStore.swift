import Foundation

#if os(iOS)
typealias NBChatRule = NBSceneRule
private typealias ChatMemory = NBMemoryStore
#else
typealias NBChatRule = NBAISceneRule
private typealias ChatMemory = MemoryStore
#endif

enum NBChatFailure: Error, LocalizedError {
    case stale, invalid, storage, tooLong, notUnderstood, full
    var errorDescription: String? {
        switch self {
        case .stale: return "内容已在别处改动。请重新查看全部记忆，再告诉我怎么改。"
        case .invalid: return "这条修改不够明确，设置没有变化。请选中具体的一条或换个说法再试。"
        case .storage: return "没有保存成功，请稍后重试。"
        case .tooLong: return "这段内容太长，请分几次发给我。"
        case .full: return "全局记忆已满。请先精简或忘掉几条，原有内容都还在。"
        case .notUnderstood: return "没有收到完整的回复，设置没有变化。"
        }
    }
}

/// 一次仅提交一个存储域。变更和撤销都要求该域仍与预览时相同。
enum NBChatValue: Equatable {
    case memory(String)
    case rules([NBChatRule])
    case hotwords([String])
    case period(Bool)
    case polish(clean: String, format: String)
}

struct NBChatEdit {
    var before: NBChatValue
    var after: NBChatValue
    var result: String
    var preview: String = ""
    var status: String
    var undoResult: String
    var destructive = false
    var needsConfirm = false
    var confirmHint: String? = nil
    var displayPreview: String { preview.isEmpty ? result : preview }
    var reversed: Self {
        Self(before: after, after: before, result: undoResult, status: "已撤销", undoResult: result)
    }
}

struct NBChatSnapshot {
    let raw: String
    let rules: [NBChatRule]
    let hotwordLines: [String]
    let stripPeriod: Bool
    let useRules: Bool
    let runtime: NBChatRuntime
    let recentDictations: [NBChatDictationTrace]
    private var lines: [String] { raw.components(separatedBy: "\n") }
    static let periodKey = "short-ending"

    init(
        raw: String,
        rules: [NBChatRule],
        hotwordLines: [String] = [],
        stripPeriod: Bool,
        useRules: Bool,
        runtime: NBChatRuntime? = nil,
        recentDictations: [NBChatDictationTrace] = []
    ) {
        self.raw = raw
        self.rules = rules
        self.hotwordLines = hotwordLines
        self.stripPeriod = stripPeriod
        self.useRules = useRules
        self.runtime = runtime ?? NBChatRuntime(
            autoPolishEnabled: true,
            polishClean: "mid",
            polishFormat: "mid",
            polishProvider: "flash",
            stripShortTrailingPeriod: stripPeriod,
            commaBetween: true,
            sceneRulesEnabled: useRules,
            memoryUsedChars: ChatMemory.sanitize(raw, maxChars: .max).count,
            memoryMaxChars: ChatMemory.maxChars
        )
        self.recentDictations = recentDictations
    }

    // 保留 Markdown 原文；只展示和引用可见的段落，不将注释发送到模型。
    var entries: [NBChatItem] {
        var list: [NBChatItem] = []
        var section = "全局记忆"
        var inComment = false
        for (i, line) in lines.enumerated() {
            if inComment || line.contains("<!--") {
                inComment = !line.contains("-->")
                continue
            }
            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean != "---" else { continue }
            if clean.hasPrefix("#") {
                section = clean.trimmingCharacters(in: CharacterSet(charactersIn: "# \t"))
                continue
            }
            let body = clean.replacingOccurrences(of: #"^[-+*•]\s+"#, with: "", options: .regularExpression)
            guard !body.isEmpty else { continue }
            list.append(.init(id: "m\(i)", kind: .memory, title: section, text: body, detail: "所有输入"))
        }

        let lexicon = HotwordLexicon.parse(hotwordLines)
        for entry in lexicon.entries {
            let id = "w:\(entry.term.lowercased())"
            if !entry.replacements.isEmpty && !entry.aliases.isEmpty {
                list.append(.init(
                    id: id,
                    kind: .lexicon,
                    title: "固定替换 · 读音别名",
                    text: "\(entry.replacements.joined(separator: "、")) → \(entry.term)",
                    detail: "别名：\(entry.aliases.joined(separator: "、"))"
                ))
            } else if !entry.replacements.isEmpty {
                list.append(.init(
                    id: id,
                    kind: .lexicon,
                    title: "固定替换",
                    text: "\(entry.replacements.joined(separator: "、")) → \(entry.term)",
                    detail: "自动替换"
                ))
            } else if !entry.aliases.isEmpty {
                list.append(.init(
                    id: id,
                    kind: .lexicon,
                    title: "读音别名",
                    text: "\(entry.aliases.joined(separator: "、")) ≈ \(entry.term)",
                    detail: "读音纠偏"
                ))
            } else {
                list.append(.init(
                    id: id,
                    kind: .lexicon,
                    title: "热词",
                    text: entry.term,
                    detail: "语音识别加权"
                ))
            }
        }

        list += rules.map {
            NBChatItem(id: $0.id.uuidString, kind: .habit, title: $0.name, text: $0.instruction,
                       detail: (useRules && $0.enabled ? "" : "已暂停 · ") + $0.cleanTrigger)
        }
        list.append(.init(id: Self.periodKey, kind: .habit, title: "短句标点",
                          text: stripPeriod ? "短句末尾去掉句号。" : "短句末尾保留句号。", detail: "短句听写"))
        return list
    }

    func period(_ strip: Bool) -> NBChatEdit {
        let describe: (Bool) -> String = { $0 ? "以后短句末尾不加句号" : "以后短句末尾保留句号" }
        let previewText = strip ? "短句末尾去掉句号" : "短句末尾保留句号"
        return .init(before: .period(stripPeriod), after: .period(strip),
                     result: describe(strip), preview: previewText, status: "输入习惯", undoResult: describe(stripPeriod))
    }

    func polish(clean: String, format: String) throws -> NBChatEdit {
        let valid = Set(["off", "mid", "strong"])
        let c = clean.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let f = format.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard valid.contains(c), valid.contains(f) else { throw NBChatFailure.invalid }
        func levelTitle(_ raw: String) -> String {
            switch raw {
            case "off": return "关"
            case "mid": return "中"
            default: return "强"
            }
        }
        func describe(_ cl: String, _ fm: String) -> String {
            if cl == "off" && fm == "off" { return "已关闭自动润色" }
            return "自动润色已设为：去口误「\(levelTitle(cl))」、排版「\(levelTitle(fm))」"
        }
        let previewText = (c == "off" && f == "off")
            ? "关闭自动润色"
            : "自动润色设为：去口误「\(levelTitle(c))」、排版「\(levelTitle(f))」"
        return .init(
            before: .polish(clean: runtime.polishClean, format: runtime.polishFormat),
            after: .polish(clean: c, format: f),
            result: describe(c, f),
            preview: previewText,
            status: "听写设置",
            undoResult: describe(runtime.polishClean, runtime.polishFormat)
        )
    }

    func memory(_ target: NBChatItem?, text: String?) throws -> NBChatEdit {
        var next = lines
        let value = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value {
            guard !value.isEmpty, value.count <= 500, !value.contains("<!--"), !value.hasPrefix("#"),
                  value.rangeOfCharacter(from: .newlines) == nil else { throw NBChatFailure.invalid }
            if entries.contains(where: { $0.id != target?.id && $0.kind == .memory && $0.text == value }) {
                throw NBChatFailure.invalid
            }
        }
        if let target {
            guard target.kind == .memory, entries.contains(target), let index = Int(target.id.dropFirst()),
                  next.indices.contains(index), let range = next[index].range(of: target.text) else { throw NBChatFailure.stale }
            if let value { next[index].replaceSubrange(range, with: value) }
            else { next.remove(at: index) }
        } else if let value {
            let section = "## 对话记忆"
            if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                next = ["# 个人记忆", "", section, "- " + value, ""]
            } else if let offset = next.firstIndex(of: section) {
                next.insert("- " + value, at: offset + 1)
            } else {
                next.insert(contentsOf: [section, "- " + value, ""], at: next.first?.hasPrefix("# ") == true ? 1 : 0)
            }
        } else { throw NBChatFailure.invalid }
        let result = value.map { target == nil ? "已记住：\($0)" : "已更新为「\($0)」" } ?? "已忘掉「\(target?.text ?? "")」"
        let previewText = value.map { target == nil ? "记住：\($0)" : "改为「\($0)」" } ?? "忘掉「\(target?.text ?? "")」"
        let updated = next.joined(separator: "\n")
        let length = ChatMemory.sanitize(updated, maxChars: .max).count
        if length > ChatMemory.maxChars && length > ChatMemory.sanitize(raw, maxChars: .max).count {
            throw NBChatFailure.full
        }
        return .init(before: .memory(raw), after: .memory(updated), result: result, preview: previewText,
                     status: "全局记忆", undoResult: target.map { "已恢复「\($0.text)」" } ?? "已撤回刚才新增的记忆",
                     destructive: value == nil)
    }

    func lexicon(_ target: NBChatItem?, mode: String, from: [String], to: String?) throws -> NBChatEdit {
        let baseNormalized = HotwordLexicon.normalize(hotwordLines)
        let parsed = HotwordLexicon.parse(baseNormalized)
        let oldEntry: HotwordLexicon.Entry? = target.flatMap { t in
            guard t.kind == .lexicon else { return nil }
            return parsed.entries.first { "w:\($0.term.lowercased())" == t.id }
        }
        if target != nil && oldEntry == nil { throw NBChatFailure.stale }

        if mode == "forget" {
            guard let oldEntry else { throw NBChatFailure.invalid }
            let next = HotwordLexicon.removing(term: oldEntry.term, from: baseNormalized)
            return .init(
                before: .hotwords(baseNormalized),
                after: .hotwords(next),
                result: "已移除「\(oldEntry.term)」相关词库",
                preview: "移除「\(oldEntry.term)」相关词库",
                status: "词库",
                undoResult: "已恢复「\(oldEntry.term)」",
                destructive: true
            )
        }

        let cleanTo = (to ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTo.isEmpty, cleanTo.count <= 60,
              cleanTo.rangeOfCharacter(from: .newlines) == nil,
              !ReplaceRule.isRule(cleanTo) else { throw NBChatFailure.invalid }

        var working = baseNormalized
        if let oldEntry, target != nil {
            working = HotwordLexicon.removing(term: oldEntry.term, from: working)
        }

        switch mode {
        case "hotword":
            guard cleanTo.count >= 2 else { throw NBChatFailure.invalid }
            let next = HotwordLexicon.adding(cleanTo, to: working).lines
            return .init(
                before: .hotwords(baseNormalized),
                after: .hotwords(next),
                result: "已加入热词：「\(cleanTo)」",
                preview: "将「\(cleanTo)」加入热词",
                status: "热词",
                undoResult: "已撤回热词「\(cleanTo)」"
            )

        case "replace", "alias":
            let cleanFrom = Array(Set(
                from.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { $0.count >= 2 && $0.count <= 40 && $0.rangeOfCharacter(from: .newlines) == nil && !ReplaceRule.isRule($0) && $0 != cleanTo }
            )).sorted()
            guard !cleanFrom.isEmpty else { throw NBChatFailure.invalid }
            let sep = mode == "alias" ? ReplaceRule.aliasSeparator : "="
            let ruleLine = cleanFrom.joined(separator: "、") + sep + cleanTo
            guard ReplaceRule.parse(ruleLine) != nil else { throw NBChatFailure.invalid }
            let next = HotwordLexicon.adding(ruleLine, to: working).lines
            let displayLeft = cleanFrom.joined(separator: "、")
            let hasRangeSideEffect = mode == "replace" && cleanFrom.contains(where: { PolishFidelity.hasTildeDigitPair($0) })
            let hint = hasRangeSideEffect ? "这是全局强制替换：所有「\(displayLeft)」都会变成「\(cleanTo)」，说区间时也会受影响。" : nil
            let resText = mode == "alias"
                ? "已记住读音：「\(displayLeft)」→「\(cleanTo)」"
                : "已记住替换：「\(displayLeft)」→「\(cleanTo)」"
            let previewText = mode == "alias"
                ? "将读音「\(displayLeft)」识别为「\(cleanTo)」"
                : "将「\(displayLeft)」自动替换为「\(cleanTo)」"
            return .init(
                before: .hotwords(baseNormalized),
                after: .hotwords(next),
                result: resText,
                preview: previewText,
                status: mode == "alias" ? "读音别名" : "固定替换",
                undoResult: "已撤回「\(displayLeft)」→「\(cleanTo)」",
                needsConfirm: hasRangeSideEffect,
                confirmHint: hint
            )

        default:
            throw NBChatFailure.invalid
        }
    }

    func rule(_ target: NBChatItem?, replacement: NBChatRule?) throws -> NBChatEdit {
        var next = rules
        var result = ""
        var previewText = ""
        var undo = "已移除刚才新增的输入习惯"
        if let target {
            guard target.kind == .habit, let i = next.firstIndex(where: { $0.id.uuidString == target.id }) else {
                throw NBChatFailure.stale
            }
            let old = next[i]
            undo = "已恢复习惯「\(old.name)」"
            if var rule = replacement {
                rule.id = old.id
                rule.createdAt = old.createdAt
                rule.enabled = old.enabled
                next[i] = rule
            } else {
                result = "已忘掉习惯「\(old.name)」"
                previewText = "忘掉习惯「\(old.name)」"
                next.remove(at: i)
            }
        } else if let replacement {
            next.insert(replacement, at: 0)
        } else { throw NBChatFailure.invalid }
        if let rule = replacement {
            guard !rule.name.isEmpty, !rule.instruction.isEmpty, !rule.trigger.isEmpty,
                  rule.instruction.count <= 1000, rule.name.count <= 60, rule.trigger.count <= 240,
                  next.filter({ $0.name.localizedCaseInsensitiveCompare(rule.name) == .orderedSame }).count == 1
            else { throw NBChatFailure.invalid }
            let paused = !useRules || (next.first { $0.name == rule.name }?.enabled == false)
            result = "已记住习惯「\(rule.name)」：\(rule.instruction)" + (paused ? "\n自动套用当前已暂停" : "")
            previewText = "记住习惯「\(rule.name)」：\(rule.instruction)"
        }
        return .init(before: .rules(rules), after: .rules(next), result: result, preview: previewText, status: "输入习惯",
                     undoResult: undo, destructive: replacement == nil)
    }
}

enum NBChatStore {
    /// 供单元测试注入确定性回放器；生产环境为 nil，自动使用当前平台真实听写后处理管线。
    static var customSimulator: ((String, NBChatEdit, NBChatSnapshot, @escaping (NBChatSimulation) -> Void) -> Void)?

    static var historyURL: URL {
        #if os(iOS)
        // 对话只在主应用保存，键盘扩展仅共享输入需要的记忆和习惯。
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #else
        let dir = Settings.dir
        #endif
        return dir.appendingPathComponent("ai-conversation.json")
    }

    static func snapshot() -> NBChatSnapshot {
        #if os(iOS)
        let config = NBConfig.load()
        let rawMemory = NBMemoryStore.loadRaw()
        let hwLines = NBHotwordsStore.lines()
        let runtime = NBChatRuntime(
            autoPolishEnabled: config.autoPolishEnabled,
            polishClean: config.polishClean.rawValue,
            polishFormat: config.polishFormat.rawValue,
            polishProvider: config.polishProvider.rawValue,
            stripShortTrailingPeriod: config.stripShortTrailingPeriod,
            commaBetween: config.commaBetween,
            sceneRulesEnabled: config.activeAISceneRulesEnabled,
            memoryUsedChars: NBMemoryStore.sanitize(rawMemory, maxChars: .max).count,
            memoryMaxChars: NBMemoryStore.maxChars
        )
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        let recent = NBHistoryStore.load().prefix(5).map { item in
            NBChatDictationTrace(
                raw: item.raw,
                final: item.final,
                note: item.providerTag + (item.note.isEmpty ? "" : " · \(item.note)"),
                edited: nil,
                when: df.string(from: item.date)
            )
        }
        return .init(
            raw: rawMemory,
            rules: NBSceneRuleStore.load(),
            hotwordLines: hwLines,
            stripPeriod: config.stripShortTrailingPeriod,
            useRules: config.activeAISceneRulesEnabled,
            runtime: runtime,
            recentDictations: Array(recent)
        )
        #else
        let s = Settings.current
        let rawMemory = (try? String(contentsOf: MemoryStore.url, encoding: .utf8)) ?? ""
        let hwLines = Settings.hotwordLines()
        let runtime = NBChatRuntime(
            autoPolishEnabled: s.polishClean != .off || s.polishFormat != .off,
            polishClean: s.polishClean.rawValue,
            polishFormat: s.polishFormat.rawValue,
            polishProvider: s.polishProvider.rawValue,
            stripShortTrailingPeriod: s.stripShortTrailingPeriod,
            commaBetween: s.commaBetween,
            sceneRulesEnabled: s.aiSceneRulesEnabled,
            memoryUsedChars: MemoryStore.sanitize(rawMemory, maxChars: .max).count,
            memoryMaxChars: MemoryStore.maxChars
        )
        let recent = History.items.prefix(5).map { entry in
            NBChatDictationTrace(
                raw: entry.raw ?? entry.text,
                final: entry.text,
                note: entry.note ?? "",
                edited: entry.edited,
                when: History.when(entry.date)
            )
        }
        return .init(
            raw: rawMemory,
            rules: AIAssistant.SceneRuleStore.load(),
            hotwordLines: hwLines,
            stripPeriod: s.stripShortTrailingPeriod,
            useRules: s.aiSceneRulesEnabled,
            runtime: runtime,
            recentDictations: Array(recent)
        )
        #endif
    }

    static func commit(_ edit: NBChatEdit) throws {
        let fm = FileManager.default
        #if os(iOS)
        let memoryURL = NBSharedStore.memoryURL, rulesURL = NBSharedStore.sceneRulesURL
        #else
        let memoryURL = MemoryStore.url, rulesURL = AIAssistant.SceneRuleStore.url
        #endif
        switch (edit.before, edit.after) {
        case let (.memory(old), .memory(new)):
            if fm.fileExists(atPath: memoryURL.path) {
                guard try String(contentsOf: memoryURL, encoding: .utf8) == old else { throw NBChatFailure.stale }
            } else if snapshot().raw != old { throw NBChatFailure.stale }
            try fm.createDirectory(at: memoryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try new.write(to: memoryURL, atomically: true, encoding: .utf8)
            #if os(iOS)
            NBSharedStore.defaults.set(new, forKey: "nb_memory_v1")
            #else
            MemoryStore.invalidate()
            #endif
            guard try String(contentsOf: memoryURL, encoding: .utf8) == new else { throw NBChatFailure.storage }

        case let (.hotwords(old), .hotwords(new)):
            #if os(iOS)
            let currentNormalized = HotwordLexicon.normalize(NBHotwordsStore.lines())
            guard currentNormalized == old else { throw NBChatFailure.stale }
            let header = "# 一行一个词，识别时作为上下文提示给模型；「错的=对的」是一定替换的规则，几种错法用顿号隔开\n"
            let serialized = header + new.map { $0 + "\n" }.joined()
            NBHotwordsStore.saveRaw(serialized)
            guard HotwordLexicon.normalize(NBHotwordsStore.lines()) == new else { throw NBChatFailure.storage }
            #else
            Settings.reloadHotwords()
            let currentNormalized = HotwordLexicon.normalize(Settings.hotwordLines())
            guard currentNormalized == old else { throw NBChatFailure.stale }
            Settings.saveHotwords(new)
            Settings.reloadHotwords()
            guard HotwordLexicon.normalize(Settings.hotwordLines()) == new else { throw NBChatFailure.storage }
            #endif

        case let (.rules(old), .rules(new)):
            if fm.fileExists(atPath: rulesURL.path) {
                guard try JSONDecoder().decode([NBChatRule].self, from: Data(contentsOf: rulesURL)) == old else {
                    throw NBChatFailure.stale
                }
            } else if snapshot().rules != old { throw NBChatFailure.stale }
            try fm.createDirectory(at: rulesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(new)
            try data.write(to: rulesURL, options: .atomic)
            #if os(iOS)
            NBSharedStore.defaults.set(data, forKey: "nb_scene_rules_v1")
            #else
            AIAssistant.SceneRuleStore.invalidate()
            #endif
            guard try Data(contentsOf: rulesURL) == data else { throw NBChatFailure.storage }

        case let (.period(old), .period(new)):
            #if os(iOS)
            var config = NBConfig.load()
            guard config.stripShortTrailingPeriod == old else { throw NBChatFailure.stale }
            config.stripShortTrailingPeriod = new
            let data = try JSONEncoder().encode(config)
            try data.write(to: NBSharedStore.configURL, options: .atomic)
            NBSharedStore.defaults.set(data, forKey: "nb_config_v1")
            guard try Data(contentsOf: NBSharedStore.configURL) == data else { throw NBChatFailure.storage }
            #else
            guard Settings.current.stripShortTrailingPeriod == old else { throw NBChatFailure.stale }
            Settings.current.stripShortTrailingPeriod = new
            guard let object = try? JSONSerialization.jsonObject(with: Data(contentsOf: Settings.configURL)) as? [String: Any],
                  object["stripShortTrailingPeriod"] as? Bool == new else {
                Settings.current.stripShortTrailingPeriod = old
                throw NBChatFailure.storage
            }
            #endif

        case let (.polish(oldClean, oldFormat), .polish(newClean, newFormat)):
            #if os(iOS)
            var config = NBConfig.load()
            guard config.polishClean.rawValue == oldClean, config.polishFormat.rawValue == oldFormat else {
                throw NBChatFailure.stale
            }
            guard let nc = NBPolishLevel(rawValue: newClean), let nf = NBPolishLevel(rawValue: newFormat) else {
                throw NBChatFailure.invalid
            }
            config.polishClean = nc
            config.polishFormat = nf
            config.pausedPolish = nil
            let data = try JSONEncoder().encode(config)
            try data.write(to: NBSharedStore.configURL, options: .atomic)
            NBSharedStore.defaults.set(data, forKey: "nb_config_v1")
            guard try Data(contentsOf: NBSharedStore.configURL) == data else { throw NBChatFailure.storage }
            #else
            guard Settings.current.polishClean.rawValue == oldClean,
                  Settings.current.polishFormat.rawValue == oldFormat else { throw NBChatFailure.stale }
            guard let nc = Polish.Level(rawValue: newClean), let nf = Polish.Level(rawValue: newFormat) else {
                throw NBChatFailure.invalid
            }
            let prevClean = Settings.current.polishClean
            let prevFormat = Settings.current.polishFormat
            Settings.current.polishClean = nc
            Settings.current.polishFormat = nf
            guard let object = try? JSONSerialization.jsonObject(with: Data(contentsOf: Settings.configURL)) as? [String: Any],
                  object["polishClean"] as? String == newClean,
                  object["polishFormat"] as? String == newFormat else {
                Settings.current.polishClean = prevClean
                Settings.current.polishFormat = prevFormat
                throw NBChatFailure.storage
            }
            #endif

        default: throw NBChatFailure.invalid
        }
        #if os(iOS)
        NBSharedStore.defaults.synchronize()
        #else
        NotificationCenter.default.post(name: .aiDataChanged, object: nil)
        #endif
    }

    /// 用「假设该改动已生效」的影子配置，在真实听写后处理管线上试跑一句原话（不提前落盘）。
    static func simulateDictation(
        raw: String,
        applying edit: NBChatEdit,
        snapshot: NBChatSnapshot,
        completion: @escaping (NBChatSimulation) -> Void
    ) {
        if let customSimulator {
            customSimulator(raw, edit, snapshot, completion)
            return
        }

        let cleanInput = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanInput.isEmpty else {
            completion(.init(input: raw, output: raw, note: "空文本", deterministic: true))
            return
        }

        var shadowMemoryRaw = snapshot.raw
        var shadowHotwordLines = snapshot.hotwordLines
        var shadowRules = snapshot.rules
        var shadowStripPeriod = snapshot.stripPeriod
        var shadowClean = snapshot.runtime.polishClean
        var shadowFormat = snapshot.runtime.polishFormat

        switch edit.after {
        case .memory(let m): shadowMemoryRaw = m
        case .hotwords(let h): shadowHotwordLines = h
        case .rules(let r): shadowRules = r
        case .period(let p): shadowStripPeriod = p
        case .polish(let c, let f):
            shadowClean = c
            shadowFormat = f
        }

        let replaceRules = shadowHotwordLines.compactMap(ReplaceRule.parse).filter { !$0.isPronunciationAlias }
        var seenHot = Set<String>()
        let hotwords = shadowHotwordLines
            .compactMap { ReplaceRule.isRule($0) ? ReplaceRule.parse($0)?.to : $0 }
            .filter { !$0.isEmpty && seenHot.insert($0.lowercased()).inserted }

        // 1. 0ms 确定性预处理层（双端共用）
        var text = Signfix.apply(cleanInput)
        let rep = Replace.apply(text, replaceRules)
        text = rep.text
        let fixed = Hotfix.apply(text, hotwords)
        let hotfixed = fixed != text
        text = fixed

        var detNotes: [String] = []
        if !rep.hits.isEmpty { detNotes.append("规则替换 \(rep.hits.joined(separator: "，"))") }
        if hotfixed { detNotes.append("读音纠偏") }

        func finalizeShortPeriod(_ s: String) -> String {
            var out = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if shadowStripPeriod, out.hasSuffix("。"), out.count <= 14, !out.contains("，") {
                out.removeLast()
            }
            return out
        }

        // 固定替换已确定命中，或仅调整短句句号：0ms 立即给出实测结果，无需多余网络往返
        if case .period = edit.after {
            let out = finalizeShortPeriod(text)
            completion(.init(input: cleanInput, output: out, note: shadowStripPeriod ? "短句去句号" : "短句保留句号", deterministic: true))
            return
        }
        if case .hotwords = edit.after, (!rep.hits.isEmpty || hotfixed) {
            let out = finalizeShortPeriod(text)
            completion(.init(input: cleanInput, output: out, note: detNotes.joined(separator: " · "), deterministic: true))
            return
        }

        let shadowMemory = ChatMemory.sanitize(shadowMemoryRaw, maxChars: ChatMemory.maxChars)

        // 2. 场景输入习惯回放
        if case .rules = edit.after {
            if !snapshot.useRules {
                completion(.init(input: cleanInput, output: finalizeShortPeriod(text), note: "自动套用习惯当前已暂停", deterministic: true))
                return
            }
            #if os(iOS)
            let candidates = NBSceneRuleStore.candidateRules(for: text, from: shadowRules)
            guard !candidates.isEmpty else {
                completion(.init(input: cleanInput, output: finalizeShortPeriod(text), note: "未命中该习惯的触发关键词", deterministic: true))
                return
            }
            var shadowConfig = NBConfig.load()
            shadowConfig.stripShortTrailingPeriod = shadowStripPeriod
            NBAIClient.shared.applySceneRulesIfMatched(
                rawText: text,
                candidates: candidates,
                config: shadowConfig,
                memory: shadowMemory,
                hotwords: hotwords
            ) { result in
                switch result {
                case .matched(let name, let output, _):
                    completion(.init(input: cleanInput, output: output, note: "命中「\(name)」", deterministic: false))
                case .notMatched:
                    completion(.init(input: cleanInput, output: finalizeShortPeriod(text), note: "模型判定未命中该习惯场景", deterministic: false))
                }
            }
            #else
            let candidates = NBAISceneRuleMatcher.candidateRules(for: text, from: shadowRules)
            guard !candidates.isEmpty else {
                completion(.init(input: cleanInput, output: finalizeShortPeriod(text), note: "未命中该习惯的触发关键词", deterministic: true))
                return
            }
            AIAssistant.applySceneRulesIfMatched(rawText: text, candidates: candidates) { name, output in
                if let output, !output.isEmpty {
                    completion(.init(input: cleanInput, output: output, note: "命中「\(name ?? "输入习惯")」", deterministic: false))
                } else {
                    completion(.init(input: cleanInput, output: finalizeShortPeriod(text), note: "模型判定未命中该习惯场景", deterministic: false))
                }
            }
            #endif
            return
        }

        // 3. 润色与全局记忆回放
        if shadowClean == "off" && shadowFormat == "off" {
            completion(.init(input: cleanInput, output: finalizeShortPeriod(text), note: "自动润色已关闭，未调用润色模型", deterministic: true))
            return
        }

        #if os(iOS)
        var shadowConfig = NBConfig.load()
        shadowConfig.polishClean = NBPolishLevel(rawValue: shadowClean) ?? shadowConfig.polishClean
        shadowConfig.polishFormat = NBPolishLevel(rawValue: shadowFormat) ?? shadowConfig.polishFormat
        shadowConfig.stripShortTrailingPeriod = shadowStripPeriod
        NBPolishClient.shared.processAndPolish(
            cleanInput,
            config: shadowConfig,
            hotwords: hotwords,
            rules: replaceRules,
            memory: shadowMemory
        ) { polished, note in
            let out = NBDeliveryFormat.finalize(polished, beforeInput: nil, config: shadowConfig)
            completion(.init(input: cleanInput, output: out, note: note, deterministic: false))
        }
        #else
        let cleanLevel = Polish.Level(rawValue: shadowClean) ?? Settings.current.polishClean
        let formatLevel = Polish.Level(rawValue: shadowFormat) ?? Settings.current.polishFormat
        Polish.run(text, clean: cleanLevel, format: formatLevel, hotwords: hotwords, memoryOverride: shadowMemory) { polished, note in
            let out = finalizeShortPeriod(polished)
            let mergedNote = detNotes.isEmpty ? note : (detNotes.joined(separator: " · ") + " · " + note)
            completion(.init(input: cleanInput, output: out, note: mergedNote, deterministic: false))
        }
        #endif
    }

    static func logTool(name: String, title: String, reason: String, question: String) {
        #if os(iOS)
        NBMissingToolLogStore.record(report: .init(toolName: name, toolTitle: title, reason: reason),
                                     instruction: question, inputSnippet: "")
        #else
        AIAssistant.MissingToolLogStore.record(.init(toolName: name, toolTitle: title, reason: reason),
                                              instruction: question, contextSnippet: "")
        #endif
    }
}
