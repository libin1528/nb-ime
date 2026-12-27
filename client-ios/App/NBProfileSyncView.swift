import SwiftUI

// MARK: - 与 Mac 同步

/// 只列出同步协议允许导入的偏好。应用和撤销时重新读取最新设置，保留键盘、模型和服务配置。
struct NBProfilePreferences: Equatable {
    let provider: NBPolishProvider
    let clean: NBPolishLevel
    let format: NBPolishLevel
    let pausedPolish: NBConfig.PolishLevels?
    let strip: Bool
    let comma: Bool
    let language: String

    init(_ config: NBConfig) {
        provider = config.polishProvider
        clean = config.polishClean
        format = config.polishFormat
        pausedPolish = config.pausedPolish
        strip = config.stripShortTrailingPeriod
        comma = config.commaBetween
        language = config.language
    }

    var description: String {
        [
            clean == .off && format == .off ? "自动润色 · 关" : "自动润色 · 开（去口误\(clean.title)、排版\(format.title)）",
            "润色服务 · \(provider.title)",
            "短句标点 · \(strip ? "去掉句号" : "保留句号")",
            "续说自动补逗号 · \(comma ? "开" : "关")",
            "语言 · \(language == "auto" ? "自动" : language)"
        ].joined(separator: "\n")
    }

    func apply(to config: inout NBConfig) {
        config.polishProvider = provider
        config.polishClean = clean
        config.polishFormat = format
        config.pausedPolish = pausedPolish
        config.stripShortTrailingPeriod = strip
        config.commaBetween = comma
        config.language = language
    }
}

/// 每个预览保留当时的本机版本，确认前再次核对。即使键盘在后台改过内容，也不能用旧快照回写。
struct NBProfileChange: Identifiable {
    enum Value {
        case memory(String, String)
        case words(String, String)
        case settings(NBProfilePreferences, NBProfilePreferences)
    }

    let id = UUID()
    let value: Value
    let before: String
    let after: String

    var title: String {
        switch value {
        case .memory: return "个人记忆"
        case .words: return "热词与替换规则"
        case .settings: return "听写偏好"
        }
    }

    static func changes(from remote: NBProfileSync.Result) -> [NBProfileChange] {
        var changes = [NBProfileChange]()
        let memory = NBMemoryStore.loadRaw()
        if !remote.memory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && memory != remote.memory {
            changes += memoryChanges(current: memory, incoming: remote.memory)
        }
        let words = NBHotwordsStore.loadRaw()
        if !remote.hotwords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && words != remote.hotwords {
            changes.append(Self(value: .words(words, remote.hotwords), before: words, after: remote.hotwords))
        }
        let prefs = NBProfilePreferences(NBConfig.load())
        let next = NBProfilePreferences(remote.updatedConfig)
        if prefs != next {
            changes.append(Self(value: .settings(prefs, next), before: prefs.description, after: next.description))
        }
        return changes
    }

    /// 只展示有 Mac 内容的差异，手机独有的行留在本机。替换仅限同一位置的一对一变更。
    private static func memoryChanges(current: String, incoming: String) -> [NBProfileChange] {
        let local = current.components(separatedBy: "\n")
        let remote = incoming.components(separatedBy: "\n")
        let diff = remote.difference(from: local)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for step in diff {
            switch step {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }

        var changes = [NBProfileChange]()
        var i = 0, j = 0
        while i < local.count || j < remote.count {
            if !removed.contains(i) && !inserted.contains(j) {
                i += 1
                j += 1
                continue
            }
            let start = i, first = j
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            let lines = Array(remote[first..<j])
            let new = lines.joined(separator: "\n")
            guard !new.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let replace = i - start == 1 && lines.count == 1 &&
                !lines[0].hasPrefix("#") && !local[start].hasPrefix("#")
            let end = replace ? i : start
            let previous = local[start..<end].joined(separator: "\n")
            var result = local
            result.replaceSubrange(start..<end, with: lines)
            let updated = result.joined(separator: "\n")
            changes.append(Self(value: .memory(current, updated), before: previous, after: new))
        }
        return changes
    }

    enum Failure: LocalizedError {
        case stale, write, limit

        var errorDescription: String? {
            switch self {
            case .stale: return "本机内容已变化，未覆盖。请重新读取后核对。"
            case .write: return "保存失败，请重新读取后再试。"
            case .limit: return "同步后会超出记忆上限，请先在 AI 中整理记忆。"
            }
        }
    }

    @MainActor
    func apply(to model: NBAppModel, undo: Bool) throws {
        var config = NBConfig.load()
        switch value {
        case .memory(let old, let new):
            let text = undo ? old : new
            guard undo || NBMemoryStore.sanitize(text, maxChars: .max).count <= NBMemoryStore.maxChars else {
                throw Failure.limit
            }
            try NBChatStore.commit(.init(before: .memory(undo ? new : old), after: .memory(text),
                                         result: "", status: "", undoResult: ""))
        case .words(let old, let new):
            let words = undo ? old : new
            guard NBHotwordsStore.loadRaw() == (undo ? new : old) else { throw Failure.stale }
            NBHotwordsStore.saveRaw(words)
            guard NBHotwordsStore.loadRaw() == words else { throw Failure.write }
        case .settings(let old, let new):
            guard NBProfilePreferences(config) == (undo ? new : old) else { throw Failure.stale }
            (undo ? old : new).apply(to: &config)
        }
        let changedRoute = config.connectionKey != model.config.connectionKey
            || config.autoPolishEnabled != model.config.autoPolishEnabled
        config.lastSyncedAt = Date()
        model.config = config
        if case .settings = value, NBProfilePreferences(NBConfig.load()) != NBProfilePreferences(config) {
            model.refreshLocalState()
            throw Failure.write
        }
        if changedRoute { model.probeServices() }
    }
}

struct NBProfileSyncView: View {
    @ObservedObject var model: NBAppModel
    let chat: NBChatModel
    @State private var request: UUID?
    @State private var changes: [NBProfileChange] = []
    @State private var selected: NBProfileChange?
    @State private var preview: NBProfileSync.Result?
    @State private var source: URL?
    @State private var status: String?

    var body: some View {
        List {
            Section {
                if model.config.independentProfile == true {
                    Text("此设备使用独立词库和记忆，不与 Mac 同步。")
                } else if model.config.syncProfileURL == nil {
                    NavigationLink(value: NBSettingsPage.server) {
                        LabeledContent("高级连接设置", value: model.serviceName)
                    }
                } else {
                    LabeledContent("局域网主机", value: model.config.serverHost)
                    Button(request == nil ? "读取并查看改动" : "正在读取…") { read() }
                        .disabled(request != nil)
                }
                if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                Text("从 Mac 读取")
            } footer: {
                Text("仅支持可信局域网直连。读取后可逐项查看和确认，未选中的内容保持不变。")
            }
            if !changes.isEmpty {
                Section("可用更新") {
                    ForEach(changes) { change in
                        Button {
                            selected = change
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(change.title)
                                    Text(change.after).lineLimit(2).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
            if let last = model.lastSync {
                Section {
                    Button("撤销上次同步的\(last.title)") { apply(last, undo: true) }
                        .disabled(request != nil)
                }
            }
            Section("回传到 Mac") {
                Text("局域网直连时，已确认的改稿原文、修改要求、结果及采纳的纠错建议可回传给 Mac，供后续调优。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("与 Mac 同步")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selected) { change in
            NavigationStack {
                List {
                    Section("这部 iPhone") {
                        Text(change.before.isEmpty ? "新增内容" : change.before).textSelection(.enabled)
                    }
                    Section("来自 Mac") { Text(change.after).textSelection(.enabled) }
                }
                .navigationTitle(change.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { selected = nil } } }
                .safeAreaInset(edge: .bottom) {
                    VStack(spacing: 10) {
                        Text(change.before.isEmpty ? "仅添加上面的内容。" : "仅替换上面列出的本机内容。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("使用 Mac 的内容") {
                            selected = nil
                            apply(change, undo: false)
                        }.buttonStyle(.borderedProminent)
                        Button("保留本机内容") { selected = nil }
                    }
                    .frame(maxWidth: .infinity).padding().background(.regularMaterial)
                }
            }
        }
        .onChange(of: model.config.syncProfileURL) { _, _ in
            request = nil
            selected = nil
            preview = nil
            changes = []
            status = nil
        }
    }

    private func read() {
        let config = model.config
        guard let url = config.syncProfileURL, request == nil else { return }
        changes = []
        preview = nil
        status = nil
        let id = UUID()
        request = id
        source = url
        NBProfileSync.pullFromMac(config: config, persist: false) { result in
            guard request == id else { return }
            request = nil
            guard NBConfig.load().syncProfileURL == url else {
                status = "连接已改变，请重新读取。"
                return
            }
            switch result {
            case .success(let remote):
                preview = remote
                changes = NBProfileChange.changes(from: remote)
                if changes.isEmpty { status = "暂无可用更新。" }
            case .failure(let error):
                status = "读取失败，\(error.localizedDescription)"
            }
        }
    }

    private func apply(_ change: NBProfileChange, undo: Bool) {
        changes = []
        do {
            guard undo || (source != nil && NBConfig.load().syncProfileURL == source) else {
                throw NBProfileChange.Failure.stale
            }
            try change.apply(to: model, undo: undo)
            model.lastSync = undo ? nil : change
            if let preview { changes = NBProfileChange.changes(from: preview) }
            status = undo ? "已撤销上次同步。" : "已更新\(change.title)。"
            chat.refresh()
        } catch {
            status = error.localizedDescription
        }
    }
}
