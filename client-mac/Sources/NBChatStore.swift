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
        case .invalid: return "这条修改不够明确，记忆没有变化。请选中具体的一条再说。"
        case .storage: return "没有保存成功，请稍后重试。"
        case .tooLong: return "这段内容太长，请分几次发给我。"
        case .full: return "全局记忆已满。请先精简或忘掉几条，原有内容都还在。"
        case .notUnderstood: return "没有收到完整的回复，记忆没有变化。"
        }
    }
}

/// 一次仅提交一个存储域。变更和撤销都要求该域仍与预览时相同。
enum NBChatValue: Equatable {
    case memory(String), rules([NBChatRule]), period(Bool)
}

struct NBChatEdit {
    var before: NBChatValue
    var after: NBChatValue
    var result: String
    var status: String
    var undoResult: String
    var destructive = false
    var reversed: Self {
        Self(before: after, after: before, result: undoResult, status: "已撤销", undoResult: result)
    }
}

struct NBChatSnapshot {
    let raw: String
    let rules: [NBChatRule]
    let stripPeriod: Bool
    let useRules: Bool
    private var lines: [String] { raw.components(separatedBy: "\n") }
    static let periodKey = "short-ending"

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
        list += rules.map {
            NBChatItem(id: $0.id.uuidString, kind: .habit, title: $0.name, text: $0.instruction,
                       detail: (useRules && $0.enabled ? "" : "已暂停 · ") + $0.cleanTrigger)
        }
        list.append(.init(id: Self.periodKey, kind: .habit, title: "短句标点",
                          text: stripPeriod ? "短句末尾去掉句号。" : "短句末尾保留句号。", detail: "短句听写"))
        return list
    }

    func period(_ strip: Bool) -> NBChatEdit {
        let describe: (Bool) -> String = { $0 ? "短句末尾去掉句号，例如「一会儿见」。" : "短句末尾保留句号，例如「一会儿见。」" }
        return .init(before: .period(stripPeriod), after: .period(strip),
                     result: describe(strip), status: "已更新输入习惯", undoResult: describe(stripPeriod))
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
        let result = value.map { target == nil ? "记住了。\($0)" : "已改为「\($0)」。" } ?? "已忘掉「\(target?.text ?? "")」。"
        let updated = next.joined(separator: "\n")
        let length = ChatMemory.sanitize(updated, maxChars: .max).count
        if length > ChatMemory.maxChars && length > ChatMemory.sanitize(raw, maxChars: .max).count {
            throw NBChatFailure.full
        }
        return .init(before: .memory(raw), after: .memory(updated), result: result,
                     status: "已更新全局记忆", undoResult: target.map { "已恢复「\($0.text)」。" } ?? "已移除刚才新增的记忆。",
                     destructive: value == nil)
    }

    func rule(_ target: NBChatItem?, replacement: NBChatRule?) throws -> NBChatEdit {
        var next = rules
        var result = ""
        var undo = "已移除刚才新增的输入习惯。"
        if let target {
            guard target.kind == .habit, let i = next.firstIndex(where: { $0.id.uuidString == target.id }) else {
                throw NBChatFailure.stale
            }
            let old = next[i]
            undo = "已恢复「\(old.name)」。\(old.instruction)"
            if var rule = replacement {
                rule.id = old.id
                rule.createdAt = old.createdAt
                rule.enabled = old.enabled
                next[i] = rule
            } else {
                result = "已忘掉「\(old.name)」的输入习惯。"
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
            result = "「\(rule.name)」\(rule.instruction)" + (paused ? "\n自动套用已暂停。" : "")
        }
        return .init(before: .rules(rules), after: .rules(next), result: result, status: "已更新输入习惯",
                     undoResult: undo, destructive: replacement == nil)
    }
}

enum NBChatStore {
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
        return .init(raw: NBMemoryStore.loadRaw(), rules: NBSceneRuleStore.load(),
                     stripPeriod: config.stripShortTrailingPeriod, useRules: config.activeAISceneRulesEnabled)
        #else
        return .init(raw: (try? String(contentsOf: MemoryStore.url, encoding: .utf8)) ?? "",
                     rules: AIAssistant.SceneRuleStore.load(), stripPeriod: Settings.current.stripShortTrailingPeriod,
                     useRules: Settings.current.aiSceneRulesEnabled)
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
        default: throw NBChatFailure.invalid
        }
        #if os(iOS)
        NBSharedStore.defaults.synchronize()
        #else
        NotificationCenter.default.post(name: .aiDataChanged, object: nil)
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
