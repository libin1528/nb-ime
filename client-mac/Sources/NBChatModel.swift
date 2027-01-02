import Foundation
import Combine

@MainActor
final class NBChatModel: ObservableObject {
    @Published var draft = ""
    @Published var warning: String?
    @Published var notice: String?
    @Published private(set) var showingMemory = false
    @Published private(set) var messages: [NBChatMessage] = []
    @Published private(set) var items: [NBChatItem] = []
    @Published private(set) var quote: NBChatItem?
    @Published private(set) var replacement: NBChatItem?
    @Published private(set) var busy = false
    @Published private(set) var busyText = "正在思考…"
    @Published private(set) var actions: [NBChatAction] = []
    var onRoute: ((NBChatRoute) -> Void)?
    var onChange: (() -> Void)?
    #if os(iOS)
    var onAcceptSuggestion: ((NBMemorySuggestion) -> Bool)?
    var onIgnoreSuggestion: ((NBMemorySuggestion) -> Void)?
    private var suggestions: [NBMemorySuggestion] = []
    #endif

    private struct Transcript: Codable {
        var messages: [NBChatMessage]
        var startAfter: UUID?
    }
    private var loaded = false
    private var startAfter: UUID?
    private var requestID: UUID?
    private var pending: NBChatEdit?
    private var pendingMessageID: UUID?
    private var pendingSources: [String] = []
    private var pendingVerification: String?
    private var pendingVerificationDetail: NBChatVerification?
    private var lastChange: NBChatEdit?
    private var failedWrite: (edit: NBChatEdit, undoing: Bool)?
    private var retry: (String, NBChatItem?)?
    private var followUp: [NBChatAction] = []
    private var context: [NBChatMessage] {
        if let startAfter, let i = messages.firstIndex(where: { $0.id == startAfter }) {
            return Array(messages.dropFirst(i + 1))
        }
        return messages
    }

    func refresh() {
        if !loaded {
            let url = NBChatStore.historyURL
            if FileManager.default.fileExists(atPath: url.path) {
                do {
                    let saved = try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: url))
                    messages = saved.messages.map {
                        var m = $0
                        m.canUndo = false
                        m.pendingConfirm = false
                        m.pendingDestructive = false
                        return m
                    }
                    startAfter = saved.startAfter
                } catch {
                    notice = "上次对话暂时无法读取。"
                }
            }
            loaded = true
        }
        let snapshot = NBChatStore.snapshot()
        var list = snapshot.entries
        #if os(iOS)
        suggestions = NBLearningStore.pendingSuggestions(memoryText: snapshot.raw, hotwordsText: NBHotwordsStore.loadRaw())
        list += suggestions.map { .init(id: $0.id, kind: .suggestion, title: "待确认",
                                        text: "「\($0.wrong)」改成「\($0.right)」", detail: "已改过 \($0.count) 次") }
        #endif
        if items != list { items = list }
        updateActions()
    }

    private func save() {
        do {
            let url = NBChatStore.historyURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Transcript(messages: messages, startAfter: startAfter))
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            notice = "这段对话没能保存在本机。"
        }
    }

    private func append(_ message: NBChatMessage, resetContext: Bool = false) {
        messages.append(message)
        if messages.count > 120 { messages.removeFirst(messages.count - 120) }
        if resetContext { startAfter = message.id }
        save()
        updateActions()
    }

    func clearChat() {
        guard !busy else { return }
        let file = NBChatStore.historyURL
        do {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        } catch {
            notice = "未能清空对话，请稍后再试。"
            return
        }
        messages = []
        startAfter = nil
        lastChange = nil
        resetTurn()
        updateActions()
    }

    func open(_ route: NBChatRoute) { onRoute?(route) }
    func showMemory() { refresh(); showingMemory = true }
    func showConversation() { showingMemory = false }

    func quoteRecord(text: String, date: Date) {
        select(.init(id: "record-\(date.timeIntervalSince1970)", kind: .record, title: "听写记录",
                     text: text, detail: date.formatted(date: .abbreviated, time: .shortened)))
    }

    func clearRecordQuote() {
        if quote?.kind == .record { removeQuote() }
        if replacement?.kind == .record { replacement = nil }
    }

    func select(_ item: NBChatItem) {
        if let quote, quote != item {
            replacement = item
            return
        }
        // A confirmation must never outlive the reference that produced it.
        resetTurn()
        quote = item
        showingMemory = false
        updateActions()
    }

    func removeQuote() { quote = nil; updateActions() }

    func resolveReplacement(_ accept: Bool) {
        guard let item = replacement else { return }
        replacement = nil
        if accept {
            resetTurn()
            quote = item
            showingMemory = false
            updateActions()
        }
    }

    private func updateActions() {
        if busy { actions = []; return }
        if let quote {
            switch quote.kind {
            case .suggestion:
                actions = [.init(id: "accept", title: "记住这个写法"), .init(id: "ignore", title: "忽略")]
            case .record: actions = [.init(id: "correct", title: "纠正这句听写")]
            case .habit where quote.id == NBChatSnapshot.periodKey:
                actions = [.init(id: "period", title: quote.text.contains("去掉") ? "以后保留句号" : "以后不加句号")]
            default:
                actions = [.init(id: "edit", title: "改成…"), .init(id: "forget", title: "忘掉这条", destructive: true)]
                if quote.kind == .habit, let rule = NBChatStore.snapshot().rules.first(where: { $0.id.uuidString == quote.id }) {
                    actions.insert(.init(id: "toggle", title: rule.enabled ? "暂停这条" : "启用这条"), at: 1)
                }
            }
        } else if let pending {
            actions = [.init(id: "confirm", title: pending.destructive ? "确认忘掉" : "确认记住", destructive: pending.destructive),
                       .init(id: "decline", title: pending.destructive ? "保留" : "暂不修改")]
        } else if failedWrite != nil {
            actions = [.init(id: "save", title: "重新保存")]
        } else if retry != nil {
            actions = [.init(id: "retry", title: "重试")]
        } else if messages.isEmpty {
            actions = [.init(id: "example", title: "把这句话改得自然一点："),
                       .init(id: "memoryExample", title: "项目叫青禾，禾苗的禾。")]
        } else {
            actions = followUp
        }
    }

    func perform(_ action: NBChatAction) {
        guard !busy, actions.contains(action) else { return }
        switch action.id {
        case "retry":
            if let (instruction, ref) = retry { begin(instruction, ref, retrying: true) }
        case "save":
            if let failedWrite { apply(failedWrite.edit, undoing: failedWrite.undoing) }
        case "example", "memoryExample": draft = action.title
        case "edit": draft = "改成"
        case "correct": draft = "这句里，"
        case "memory": showMemory()
        case "confirm": confirmPending()
        case "decline": declinePending()
        case "once":
            resetTurn()
            append(.init(user: true, text: action.title))
            append(.init(user: false, text: "好，原来的记忆和习惯都没变。"))
        #if os(iOS)
        case "accept", "ignore":
            guard let quote, let tip = suggestions.first(where: { $0.id == quote.id }) else {
                notice = NBChatFailure.stale.localizedDescription
                return
            }
            if action.id == "accept" {
                guard onAcceptSuggestion?(tip) == true else { notice = NBChatFailure.storage.localizedDescription; return }
            } else {
                onIgnoreSuggestion?(tip)
            }
            self.quote = nil
            resetTurn()
            append(.init(user: true, text: action.title, reference: quote.text))
            append(.init(user: false, text: action.id == "accept" ? "记住了，以后写作「\(tip.right)」。" : "已忽略这条建议。"))
            refresh()
        #endif
        default: draft = action.title; send()
        }
    }

    private func clearPendingMessage(fallbackStatus: String? = nil) {
        guard let id = pendingMessageID, let idx = messages.firstIndex(where: { $0.id == id }) else { return }
        if messages[idx].pendingConfirm {
            messages[idx].pendingConfirm = false
            messages[idx].pendingDestructive = false
            if let fallbackStatus { messages[idx].status = fallbackStatus }
            save()
        }
    }

    private func resetTurn(clearPendingStatus: String? = nil) {
        clearPendingMessage(fallbackStatus: clearPendingStatus)
        retry = nil
        failedWrite = nil
        pending = nil
        pendingMessageID = nil
        pendingSources = []
        pendingVerification = nil
        pendingVerificationDetail = nil
        notice = nil
        followUp = []
    }

    private static let confirmReplies: Set<String> = [
        "确认忘掉", "确认", "是的", "是", "好", "好的", "确定", "以后都这样", "记住",
        "改", "修改", "行", "可以", "嗯", "对", "按这个来", "就这么改", "没问题",
        "用这个", "保存", "替换", "加上", "加", "就这样"
    ]

    private static let declineReplies: Set<String> = [
        "取消", "保留", "不用记住", "算了", "不", "不用", "不改", "不要", "别改", "先不改", "不用记"
    ]

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !text.isEmpty else { return }
        if pending != nil, quote == nil {
            let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "。！!，,？? "))
            let normalized = trimmed.replacingOccurrences(of: #"(?:吧|啊|呀|啦|了)$"#, with: "", options: .regularExpression)
            if Self.confirmReplies.contains(trimmed) || Self.confirmReplies.contains(normalized) {
                draft = ""
                resolveChange(true, label: text)
                return
            }
            if Self.declineReplies.contains(trimmed) || Self.declineReplies.contains(normalized) {
                draft = ""
                resolveChange(false, label: text)
                return
            }
        }
        begin(text, quote)
    }

    private func begin(_ instruction: String, _ ref: NBChatItem?, retrying: Bool = false) {
        if !loaded { refresh() }
        var history = context
        if retrying { history = Array(history.dropLast(2)) }
        let priorPending = pending?.result
        let turn = NBChatTurn(instruction: instruction, quote: ref, snapshot: NBChatStore.snapshot(),
                              context: history, pendingSummary: priorPending)
        do {
            try turn.validate()
            let local = turn.localAnswer()
            let request = try local == nil ? turn.request() : []
            resetTurn()
            if retrying {
                if messages.last?.error == true { messages.removeLast() }
            } else {
                quote = nil
                draft = ""
                append(.init(user: true, text: instruction, reference: ref.map { $0.title + " · " + $0.text }))
            }
            if let local {
                handle(local, turn: turn, isLocal: true, reflectionDepth: 0)
                return
            }
            sendModelRequest(request, turn: turn, instruction: instruction, ref: ref, reflectionDepth: 0, statusText: "正在思考…")
        } catch { notice = error.localizedDescription }
    }

    private func sendModelRequest(
        _ request: [[String: String]],
        turn: NBChatTurn,
        instruction: String,
        ref: NBChatItem?,
        reflectionDepth: Int,
        statusText: String
    ) {
        let token = UUID()
        requestID = token
        busy = true
        busyText = statusText
        updateActions()
        let completion: (Result<String, Error>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.requestID == token else { return }
                self.requestID = nil
                self.busy = false
                do {
                    let answer = try NBChatTurn.decode(result.get())
                    self.handle(answer, turn: turn, isLocal: false, reflectionDepth: reflectionDepth)
                } catch {
                    if self.quote == nil { self.retry = (instruction, ref) }
                    let reason = (error as? NBChatFailure)?.localizedDescription ?? "暂时连不上 AI，设置没有变化。"
                    self.append(.init(user: false, text: reason, error: true, route: error is NBChatFailure ? nil : .connection))
                }
            }
        }
        #if os(iOS)
        NBAIClient.shared.chat(request, completion: completion)
        #else
        AIAssistant.chat(request, done: completion)
        #endif
    }

    func cancel() {
        guard busy else { return }
        requestID = nil
        busy = false
        append(.init(user: false, text: "已停止，设置没有变化。", error: true))
    }

    private func handle(_ answer: NBChatTurn.Answer, turn: NBChatTurn, isLocal: Bool, reflectionDepth: Int) {
        let sources = turn.sources(answer)
        if let tool = answer.missing_tool {
            guard !tool.tool_name.isEmpty, !tool.title.isEmpty, tool.title.count <= 64 else {
                fail(NBChatFailure.notUnderstood)
                return
            }
            NBChatStore.logTool(name: tool.tool_name, title: tool.title, reason: tool.reason, question: turn.instruction)
            append(.init(user: false, text: "我还不能使用「\(tool.title)」，这次没有执行。", route: .tools))
            return
        }
        if let change = answer.change, !turn.temporary {
            do {
                let edit = try turn.edit(change)
                if edit.before == edit.after {
                    if answer.written_text == true, !answer.reply.isEmpty {
                        append(.init(user: false, text: answer.reply, sources: sources))
                    }
                    append(.init(user: false, text: "已经是这个设置了。\n" + (change.text ?? edit.result), sources: sources))
                    return
                }
                if !isLocal, !edit.destructive, let probe = turn.resolveVerifySample(from: answer) {
                    verifyAndFinalize(answer: answer, change: change, edit: edit, probe: probe,
                                      turn: turn, sources: sources, reflectionDepth: reflectionDepth)
                    return
                }
                finalizeChange(answer: answer, change: change, edit: edit, turn: turn,
                               sources: sources, verification: nil, verificationDetail: nil, verificationFailed: false)
            } catch { fail(error) }
            return
        }
        if answer.written_text == true || turn.quote?.kind == .record || turn.temporary {
            followUp = [turn.quote?.kind == .record ? .init(id: "once", title: "只改这次") : .init(id: "shorter", title: "再短一点"),
                        .init(id: "always", title: "以后都这样")]
        }
        let text = answer.reply.isEmpty ? "只改这次，设置没有变化。" : answer.reply
        append(.init(user: false, text: text, sources: sources, status: turn.temporary ? "仅本次" : nil,
                     route: answer.route.flatMap(NBChatRoute.init(rawValue:))))
    }

    private func verifyAndFinalize(
        answer: NBChatTurn.Answer,
        change: NBChatTurn.Answer.Change,
        edit: NBChatEdit,
        probe: String,
        turn: NBChatTurn,
        sources: [String],
        reflectionDepth: Int
    ) {
        let token = UUID()
        requestID = token
        busy = true
        busyText = "正在实测验证…"
        updateActions()

        NBChatStore.simulateDictation(raw: probe, applying: edit, snapshot: turn.snapshot) { [weak self] sim in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.completeVerification(
                        token: token, sim: sim, answer: answer, change: change,
                        edit: edit, turn: turn, sources: sources, reflectionDepth: reflectionDepth
                    )
                }
            } else {
                DispatchQueue.main.async {
                    self?.completeVerification(
                        token: token, sim: sim, answer: answer, change: change,
                        edit: edit, turn: turn, sources: sources, reflectionDepth: reflectionDepth
                    )
                }
            }
        }
    }

    private func completeVerification(
        token: UUID,
        sim: NBChatSimulation,
        answer: NBChatTurn.Answer,
        change: NBChatTurn.Answer.Change,
        edit: NBChatEdit,
        turn: NBChatTurn,
        sources: [String],
        reflectionDepth: Int
    ) {
        guard requestID == token else { return }
        requestID = nil
        busy = false

        let unavailable = sim.note.contains("超时") || sim.note.contains("出错")
            || sim.note.contains("失败") || sim.note.contains("无效") || sim.note.contains("未配置")
        if !sim.changed && !unavailable && reflectionDepth == 0 {
            var nextTurn = turn
            nextTurn.verificationFeedback = .init(
                input: sim.input,
                output: sim.output,
                note: sim.note,
                attempted_kind: change.kind,
                attempted_detail: edit.result
            )
            if let req = try? nextTurn.request() {
                sendModelRequest(req, turn: nextTurn, instruction: turn.instruction,
                                 ref: turn.quote, reflectionDepth: reflectionDepth + 1,
                                 statusText: "实测未生效，正在调整方案…")
                return
            }
        }

        let verificationNote = unavailable ? nil : sim.summaryLine
        let verificationDetail = unavailable ? nil : sim.detail
        finalizeChange(
            answer: answer,
            change: change,
            edit: edit,
            turn: turn,
            sources: sources,
            verification: verificationNote,
            verificationDetail: verificationDetail,
            verificationFailed: !sim.changed && !unavailable
        )
    }

    private func finalizeChange(
        answer: NBChatTurn.Answer,
        change: NBChatTurn.Answer.Change,
        edit: NBChatEdit,
        turn: NBChatTurn,
        sources: [String],
        verification: String?,
        verificationDetail: NBChatVerification?,
        verificationFailed: Bool
    ) {
        if answer.written_text == true, !answer.reply.isEmpty {
            append(.init(user: false, text: answer.reply, sources: sources))
        }
        let targetKindAllowed = turn.quote?.kind == .habit
            || turn.quote?.kind == .memory
            || turn.quote?.kind == .lexicon
            || change.target_id?.isEmpty != false
            || ["period", "polish", "replace", "alias", "hotword"].contains(change.kind)
        if !edit.destructive && !edit.needsConfirm && !verificationFailed
            && (turn.requestedSave || change.kind == "toggle") && targetKindAllowed {
            apply(edit, sources: sources, verification: verification, verificationDetail: verificationDetail)
            return
        }

        let target = turn.snapshot.entries.first { $0.id == change.target_id }
        var lines: [String] = []
        if edit.destructive {
            if let text = target?.text, !text.isEmpty {
                lines.append("确认忘掉「\(text)」吗？")
            } else {
                lines.append("确认忘掉这条吗？")
            }
        } else {
            if verificationFailed {
                lines.append("试跑原句暂未改掉，仍要保存吗？")
                lines.append(edit.displayPreview)
            } else if let hint = edit.confirmHint, !hint.isEmpty {
                lines.append("确认\(edit.displayPreview)吗？")
                lines.append(hint)
            } else {
                lines.append("以后都这样吗？")
                if let oldText = target?.text, !oldText.isEmpty {
                    lines.append("原内容：\(oldText)")
                }
                lines.append(edit.displayPreview)
            }
        }
        let question = lines.joined(separator: "\n")
        if quote == nil {
            let msg = NBChatMessage(
                user: false,
                text: question,
                sources: sources,
                verification: verification,
                verificationDetail: verificationDetail,
                pendingConfirm: true,
                pendingDestructive: edit.destructive
            )
            pending = edit
            pendingMessageID = msg.id
            pendingSources = sources
            pendingVerification = verification
            pendingVerificationDetail = verificationDetail
            append(msg)
        } else {
            append(.init(user: false, text: "你已选择新的引用，上一条修改没有保存。"))
        }
    }

    /// 卡片内直接点「确认记住 / 确认忘掉」：原地升级为已生效，不产生多余复读气泡。
    func confirmPending() {
        guard !busy, let edit = pending else { return }
        let msgID = pendingMessageID
        let sources = pendingSources
        let verified = pendingVerification
        let detail = pendingVerificationDetail
        pending = nil
        pendingMessageID = nil
        pendingSources = []
        pendingVerification = nil
        pendingVerificationDetail = nil
        notice = nil
        followUp = []
        apply(edit, sources: sources, verification: verified, verificationDetail: detail, updatingMessageID: msgID)
    }

    /// 卡片内直接点「暂不修改 / 保留」：原地收口，不产生多余气泡。
    func declinePending() {
        guard !busy, let edit = pending else { return }
        resetTurn(clearPendingStatus: edit.destructive ? "已保留" : "未修改")
        updateActions()
    }

    private func resolveChange(_ accept: Bool, label: String) {
        guard let edit = pending else { return }
        let verified = pendingVerification
        let detail = pendingVerificationDetail
        resetTurn(clearPendingStatus: accept ? nil : (edit.destructive ? "已保留" : "未修改"))
        append(.init(user: true, text: label))
        if accept { apply(edit, verification: verified, verificationDetail: detail) }
        else { append(.init(user: false, text: "好，原来的内容保留。")) }
    }

    private func fail(_ error: Error) {
        let reason = (error as? NBChatFailure) ?? .storage
        append(.init(user: false, text: reason.localizedDescription, error: true))
        refresh()
    }

    private func apply(
        _ edit: NBChatEdit,
        sources: [String] = [],
        verification: String? = nil,
        verificationDetail: NBChatVerification? = nil,
        undoing: Bool = false,
        updatingMessageID: UUID? = nil
    ) {
        failedWrite = nil
        do {
            try NBChatStore.commit(edit)
            if let previous = messages.lastIndex(where: { $0.canUndo }) { messages[previous].canUndo = false }
            lastChange = undoing ? nil : edit
            if case .period(let strip) = edit.after {
                followUp = [.init(id: "period", title: strip ? "这次保留句号" : "这次不加句号"),
                            .init(id: "memory", title: "查看习惯")]
            }
            if let id = updatingMessageID, let idx = messages.firstIndex(where: { $0.id == id }) {
                messages[idx].text = edit.result
                messages[idx].sources = sources
                messages[idx].status = edit.status
                messages[idx].verification = undoing ? nil : verification
                messages[idx].verificationDetail = undoing ? nil : verificationDetail
                messages[idx].pendingConfirm = false
                messages[idx].pendingDestructive = false
                messages[idx].canUndo = !undoing
                if edit.destructive || undoing { startAfter = messages[idx].id }
                save()
                updateActions()
            } else {
                append(.init(user: false, text: edit.result, sources: sources, status: edit.status,
                             verification: undoing ? nil : verification,
                             verificationDetail: undoing ? nil : verificationDetail,
                             canUndo: !undoing),
                       resetContext: edit.destructive || undoing)
            }
            refresh()
            onChange?()
        } catch {
            if let id = updatingMessageID, let idx = messages.firstIndex(where: { $0.id == id }) {
                messages[idx].pendingConfirm = false
                messages[idx].pendingDestructive = false
            }
            if (error as? NBChatFailure ?? .storage) == .storage { failedWrite = (edit, undoing) }
            fail(error)
        }
    }

    func undo() {
        guard !busy, let lastChange else { return }
        resetTurn()
        apply(lastChange.reversed, undoing: true)
    }
}
