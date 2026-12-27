// 桌面端统一 AI Agent 客户端与本地持久化（复用 NBAICore.swift 跨端统一内核）：
// - 无选区双击长按 AI 模式、有选区改写模式、普通听写场景规则全部共用这一套统一 Prompt、工具边界与模型路由；
// - 持久化管理 scene_rules.json（输入习惯）与 missing_tools.json（缺失工具日志）。

import Cocoa

extension Notification.Name {
    static let aiDataChanged = Notification.Name("NBAIDataChanged")
}

enum AIAssistant {
    // MARK: - 场景输入规则（输入习惯）持久化

    enum SceneRuleStore {
        static var url: URL { Settings.dir.appendingPathComponent("scene_rules.json") }
        private static let lock = NSLock()
        private static var cachedModDate: Date?
        private static var cachedRules: [NBAISceneRule] = []
        private static var loadedOnce = false

        static func invalidate() {
            lock.lock()
            loadedOnce = false
            lock.unlock()
        }

        static func load() -> [NBAISceneRule] {
            let mod = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            lock.lock()
            if loadedOnce && cachedModDate == mod {
                let hit = cachedRules
                lock.unlock()
                return hit
            }
            lock.unlock()

            let rules: [NBAISceneRule]
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([NBAISceneRule].self, from: data) {
                rules = decoded
            } else {
                rules = []
            }
            lock.lock()
            cachedModDate = mod
            cachedRules = rules
            loadedOnce = true
            lock.unlock()
            return rules
        }

        static func save(_ rules: [NBAISceneRule]) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(rules) {
                try? data.write(to: url, options: .atomic)
            }
            let mod = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            lock.lock()
            cachedModDate = mod
            cachedRules = rules
            loadedOnce = true
            lock.unlock()
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .aiDataChanged, object: nil)
            }
        }

        @discardableResult
        static func upsert(draft: NBAISceneRuleDraft) -> NBAISceneRule {
            var rules = load()
            let now = Date()
            let cleanName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanKeywords = Array(Set(
                draft.keywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            )).sorted()

            if let idx = rules.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame }) {
                rules[idx].name = cleanName
                rules[idx].trigger = draft.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
                rules[idx].keywords = cleanKeywords
                rules[idx].instruction = draft.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
                if !draft.exampleInput.isEmpty { rules[idx].exampleInput = draft.exampleInput }
                if !draft.exampleOutput.isEmpty { rules[idx].exampleOutput = draft.exampleOutput }
                rules[idx].enabled = true
                rules[idx].updatedAt = now
                let updated = rules[idx]
                save(rules)
                return updated
            }

            let created = NBAISceneRule(
                name: cleanName,
                trigger: draft.trigger.trimmingCharacters(in: .whitespacesAndNewlines),
                keywords: cleanKeywords,
                instruction: draft.instruction.trimmingCharacters(in: .whitespacesAndNewlines),
                exampleInput: draft.exampleInput,
                exampleOutput: draft.exampleOutput,
                enabled: true,
                createdAt: now,
                updatedAt: now
            )
            rules.insert(created, at: 0)
            save(rules)
            return created
        }

        static func toggle(id: UUID) {
            var rules = load()
            guard let idx = rules.firstIndex(where: { $0.id == id }) else { return }
            rules[idx].enabled.toggle()
            rules[idx].updatedAt = Date()
            save(rules)
        }

        static func delete(id: UUID) {
            var rules = load()
            rules.removeAll { $0.id == id }
            save(rules)
        }

        @discardableResult
        static func delete(named name: String) -> NBAISceneRule? {
            var rules = load()
            let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let idx = rules.firstIndex(where: {
                $0.name.localizedCaseInsensitiveCompare(target) == .orderedSame || $0.name.localizedCaseInsensitiveContains(target)
            }) else { return nil }
            let removed = rules.remove(at: idx)
            save(rules)
            return removed
        }

        static func candidateRules(for text: String) -> [NBAISceneRule] {
            guard Settings.current.aiSceneRulesEnabled else { return [] }
            return NBAISceneRuleMatcher.candidateRules(for: text, from: load())
        }
    }

    // MARK: - 缺失工具日志持久化

    enum MissingToolLogStore {
        static var url: URL { Settings.dir.appendingPathComponent("missing_tools.json") }
        private static let queue = DispatchQueue(label: "nb.mac.missingtools", qos: .utility)

        static func load() -> [NBAIMissingToolLogItem] {
            guard let data = try? Data(contentsOf: url),
                  let items = try? JSONDecoder().decode([NBAIMissingToolLogItem].self, from: data) else {
                return []
            }
            return items
        }

        static func record(_ report: NBAIMissingToolReport, instruction: String, contextSnippet: String) {
            let item = NBAIMissingToolLogItem(
                id: UUID(),
                date: Date(),
                toolName: report.toolName,
                toolTitle: report.toolTitle,
                userInstruction: instruction.trimmingCharacters(in: .whitespacesAndNewlines),
                contextSnippet: String(contextSnippet.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)),
                reason: report.reason
            )
            queue.async {
                var list = load()
                list.insert(item, at: 0)
                if list.count > 200 { list = Array(list.prefix(200)) }
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let encoded = try? JSONEncoder().encode(list) {
                    try? encoded.write(to: url, options: .atomic)
                }
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .aiDataChanged, object: nil)
                }
            }
        }

        static func clear() {
            queue.async {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let encoded = try? JSONEncoder().encode([NBAIMissingToolLogItem]()) {
                    try? encoded.write(to: url, options: .atomic)
                }
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .aiDataChanged, object: nil)
                }
            }
        }

        static func summaries() -> [NBAIMissingToolSummary] {
            NBAIMissingToolFormatter.summarize(load())
        }

        static func exportMarkdown() -> String {
            NBAIMissingToolFormatter.exportMarkdown(load(), title: "NB 输入法（Mac）Agent 缺失工具日志")
        }
    }

    // MARK: - 提案落地（记忆 + 热词 + 输入习惯）

    @discardableResult
    static func applyProposal(_ proposal: NBAIUnifiedProposal) -> String {
        switch proposal {
        case .memory(let entry, let summary, let hotwords):
            MemoryStore.appendEntry(entry)
            if !hotwords.isEmpty {
                var lines = Settings.hotwordLines()
                var changed = false
                for w in hotwords {
                    if !lines.contains(where: { $0.caseInsensitiveCompare(w) == .orderedSame }) {
                        lines.append(w)
                        changed = true
                    }
                }
                if changed { Settings.saveHotwords(lines) }
            }
            NotificationCenter.default.post(name: .hotwordsChanged, object: nil)
            NotificationCenter.default.post(name: .aiDataChanged, object: nil)
            Log.w("AI 写入个人记忆：\(entry)")
            return summary.isEmpty ? "已记住个人习惯" : summary

        case .rule(let draft, _):
            let saved = SceneRuleStore.upsert(draft: draft)
            Log.w("AI 沉淀输入习惯：\(saved.name)（触发：\(saved.trigger)）")
            return "已记住「\(saved.name)」输入习惯"

        case .deleteRule(let name, _):
            let removed = SceneRuleStore.delete(named: name)
            Log.w("AI 删除输入习惯：\(name) -> \(removed?.name ?? "未找到")")
            return removed != nil ? "已删除「\(removed!.name)」" : "未找到「\(name)」"
        }
    }

    // MARK: - 统一 AI 请求发送（无选区 AI 模式 & 有选区改写共用）

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 24
        return URLSession(configuration: c, delegate: VoiceGateway.NoRedirect(), delegateQueue: nil)
    }()

    static func execute(
        context: NBAIUnifiedContext,
        settings: Settings = Settings.current,
        services overrideServices: [URL]? = nil,
        done: @escaping (Result<NBAIUnifiedResponse, Error>) -> Void
    ) {
        let trimmed = context.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            DispatchQueue.main.async {
                done(.success(NBAIUnifiedResponse(textOp: .none, toast: "未听清指令", proposal: nil, missingTool: nil)))
            }
            return
        }

        let services = overrideServices ?? VoiceEdit.endpoints(settings)
        guard !services.isEmpty else {
            DispatchQueue.main.async {
                done(.failure(NSError(domain: "AIAssistant", code: -1, userInfo: [NSLocalizedDescriptionKey: "未配置可用模型服务"])))
            }
            return
        }

        let fixed = NBAIHomophoneSpelling.fixExplanations(trimmed)
        let userEnvelope = context.serializedEnvelope(fixedInstruction: fixed.text, spellingHints: fixed.hints)
        let messages: [[String: String]] = [
            ["role": "system", "content": NBAIUnifiedProtocol.assistantSystemPrompt],
            ["role": "user", "content": userEnvelope],
        ]

        send(messages: messages, temperature: 0.2, maxTokens: 2048, timeout: 22, services: services, index: 0, settings: settings) { result in
            switch result {
            case .success(let content):
                let parsed = NBAIUnifiedProtocol.parseResponse(from: content, context: context)
                done(.success(parsed))
            case .failure(let err):
                done(.failure(err))
            }
        }
    }

    /// 普通听写命中候选场景输入规则时，按规则自动格式化。
    static func applySceneRulesIfMatched(
        rawText: String,
        candidates: [NBAISceneRule],
        settings: Settings = Settings.current,
        done: @escaping (_ matchedRuleName: String?, _ output: String?) -> Void
    ) {
        guard !candidates.isEmpty else { done(nil, nil); return }
        let services = VoiceEdit.endpoints(settings)
        guard !services.isEmpty else { done(nil, nil); return }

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
            "current_time_cst": NBAIUnifiedContext.shanghaiNowString(),
            "dictated_text": rawText,
            "rules": rulePayload,
        ]
        let memory = MemoryStore.load()
        if !memory.isEmpty { inputObj["personal_memory"] = memory }
        let hotwords = Array(Settings.hotwordList().prefix(30))
        if !hotwords.isEmpty { inputObj["hotwords"] = hotwords }

        guard let data = try? JSONSerialization.data(withJSONObject: inputObj, options: [.sortedKeys]),
              let userContent = String(data: data, encoding: .utf8) else {
            done(nil, nil)
            return
        }

        let messages: [[String: String]] = [
            ["role": "system", "content": NBAIUnifiedProtocol.sceneRuleApplySystemPrompt],
            ["role": "user", "content": userContent],
        ]

        send(messages: messages, temperature: 0.0, maxTokens: 512, timeout: 6.0, services: services, index: 0, settings: settings) { result in
            guard case .success(let content) = result,
                  let json = NBAIUnifiedProtocol.extractJSONObject(from: content),
                  let matched = json["matched"] as? Bool, matched,
                  let output = (json["output"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !output.isEmpty else {
                done(nil, nil)
                return
            }
            let ruleName = (json["rule_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            done(ruleName?.isEmpty == false ? ruleName : candidates.first?.name, output)
        }
    }

    static func chat(_ messages: [[String: String]], done: @escaping (Result<String, Error>) -> Void) {
        let settings = Settings.current
        send(messages: messages, temperature: 0.2, maxTokens: 2048, timeout: 24,
             services: VoiceEdit.endpoints(settings), index: 0, settings: settings, done: done)
    }

    private static func send(
        messages: [[String: String]],
        temperature: Double,
        maxTokens: Int,
        timeout: TimeInterval,
        services: [URL],
        index: Int,
        settings: Settings,
        done: @escaping (Result<String, Error>) -> Void
    ) {
        guard index < services.count else {
            DispatchQueue.main.async {
                done(.failure(NSError(domain: "AIAssistant", code: -2, userInfo: [NSLocalizedDescriptionKey: "AI 服务暂不可用"])))
            }
            return
        }
        let url = services[index]
        let req: URLRequest
        if CustomLLM.isCustomEndpoint(url, for: settings),
           let customReq = CustomLLM.makeRequest(settings: settings, messages: messages, temperature: temperature, maxTokens: maxTokens, jsonObject: true, timeout: timeout) {
            req = customReq
        } else {
            var r = URLRequest(url: url, timeoutInterval: timeout)
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var payload: [String: Any] = [
                "messages": messages,
                "temperature": temperature,
                "max_tokens": maxTokens,
            ]
            if VoiceEdit.isFlashEndpoint(url) {
                payload["response_format"] = ["type": "json_object"]
            } else {
                payload["chat_template_kwargs"] = ["enable_thinking": false]
            }
            r.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            if settings.usesGateway, !VoiceGateway.authorize(&r) {
                send(messages: messages, temperature: temperature, maxTokens: maxTokens, timeout: timeout, services: services, index: index + 1, settings: settings, done: done)
                return
            }
            req = r
        }

        session.dataTask(with: req) { data, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            let content = data
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                .flatMap { ($0["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any] }
                .flatMap { $0["content"] as? String }
            if error == nil, code == 200, let content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                DispatchQueue.main.async { done(.success(content)) }
            } else if index + 1 < services.count {
                Log.w("AI 统一接口失败（HTTP \(code)），自动降级备用模型")
                send(messages: messages, temperature: temperature, maxTokens: maxTokens, timeout: timeout, services: services, index: index + 1, settings: settings, done: done)
            } else {
                let msg = error?.localizedDescription ?? "AI 服务返回异常（HTTP \(code)）"
                DispatchQueue.main.async {
                    done(.failure(NSError(domain: "AIAssistant", code: code, userInfo: [NSLocalizedDescriptionKey: msg])))
                }
            }
        }.resume()
    }
}
