import AVFoundation
import CFNetwork
import SwiftUI
import UIKit

@main
struct NBIMEApp: App {
    init() {
        let args = ProcessInfo.processInfo.arguments
        if let flag = args.firstIndex(of: "--nb-voice-v2"), args.indices.contains(flag + 1) {
            try? NBVoiceGateway.provision(args[flag + 1])
        } else if let flag = args.firstIndex(of: "--nb-activate-voice-v2"), args.indices.contains(flag + 2) {
            try? NBVoiceGateway.activate(args[flag + 1], fingerprint: args[flag + 2])
        } else if args.contains("--nb-restore-ssh"), NBRemote.provisioned {
            var config = NBConfig.load()
            config.useSSH = true
            config.useGateway = false
            config.save()
        }
        if let flag = args.firstIndex(of: "--nb-pair-independent"), args.indices.contains(flag + 1) {
            try? NBRemote.pairIndependentDevice(args[flag + 1])
        }
    }

    var body: some Scene {
        WindowGroup {
            NBRootView()
        }
    }
}

// MARK: - 极简大厂设计系统（严守 4pt 网格与 Apple 原生视觉层级）

enum NBTheme {
    static let canvas = Color(UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 0.043, green: 0.047, blue: 0.060, alpha: 1) // #0B0C0F
            : UIColor(red: 0.961, green: 0.965, blue: 0.973, alpha: 1) // #F5F6F8
    })

    static let surface = Color(UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 0.094, green: 0.102, blue: 0.129, alpha: 1) // #181A21
            : UIColor.white
    })

    static let surfaceSubtle = Color(UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.065)
            : UIColor(white: 0.0, alpha: 0.045)
    })

    static let hairline = Color(UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.085)
            : UIColor(white: 0.0, alpha: 0.06)
    })

    static let activeBorder = Color(UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.88)
            : UIColor(red: 0.09, green: 0.10, blue: 0.14, alpha: 1)
    })

    static let primaryInk = Color(UIColor { t in
        t.userInterfaceStyle == .dark ? .white : UIColor(red: 0.09, green: 0.10, blue: 0.14, alpha: 1)
    })

    static let primaryButtonBg = Color(UIColor { t in
        t.userInterfaceStyle == .dark ? .white : UIColor(red: 0.09, green: 0.10, blue: 0.14, alpha: 1)
    })

    static let primaryButtonFg = Color(UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 1) : .white
    })

    static let mint = Color(red: 0.13, green: 0.77, blue: 0.37)
    static let amber = Color(red: 0.96, green: 0.62, blue: 0.04)
}

struct NBCard<Content: View>: View {
    var padding: CGFloat = 20
    var radius: CGFloat = 22
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(NBTheme.surface)
                    .shadow(color: Color.black.opacity(0.03), radius: 14, x: 0, y: 5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(NBTheme.hairline, lineWidth: 0.5)
            )
    }
}

struct NBSectionHeader: View {
    let title: String
    var trailing: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            Spacer()
            if let trailing, let action {
                Button(trailing, action: action)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(NBTheme.primaryInk)
            }
        }
    }
}

// MARK: - 主状态管理

@MainActor
final class NBAppModel: ObservableObject {
    @Published var config: NBConfig = NBConfig.load() {
        didSet { config.save() }
    }
    @Published fileprivate var selectedTab: NBRootTab = .ai
    @Published var settingsPath: [NBSettingsPage] = []
    @Published var historyPath: [UUID] = []
    @Published var missingToolLogs = NBMissingToolLogStore.load()
    @Published var history = NBHistoryStore.load()
    @Published var saveError: String?
    @Published var aiTestOK: Bool?
    @Published var aiTestDetail = ""
    @Published var isTestingAI = false
    @Published var micPermission = AVAudioApplication.shared.recordPermission
    @Published var keyboardEnabled = false
    @Published var asrConnected = false
    @Published var asrLatencyMs: Int?
    @Published var polishOK: Bool?
    @Published var isProbing = false
    @Published var lastSync: NBProfileChange?
    weak var chat: NBChatModel?

    var warning: String? {
        if !keyboardEnabled { return "设置 NB 键盘与听写权限" }
        if micPermission != .granted { return "听写需麦克风权限，仍可打字" }
        if !isProbing && !asrConnected { return "听写连接中断，检查服务" }
        if !isProbing && config.autoPolishEnabled && polishOK == false { return "润色服务未连接" }
        return nil
    }

    var servicesReady: Bool {
        asrConnected && (!config.autoPolishEnabled || polishOK == true)
    }

    var status: String {
        if !keyboardEnabled { return "需启用键盘" }
        if micPermission != .granted { return "需开启麦克风" }
        if isProbing { return "检测中" }
        return servicesReady ? "已连接" : "连接异常"
    }

    var serviceName: String {
        if config.usesGateway { return "语音 V2" }
        return config.usesSSH ? "加密远程" : "局域网直连"
    }

    func openSettings(_ page: NBSettingsPage? = nil) {
        settingsPath = page.map { [$0] } ?? []
        selectedTab = .settings
    }

    private let probeASR = NBASRClient()
    private(set) var pendingProbe = false
    private(set) var lastProbedConnectionKey: String?
    private var probeGeneration: Int = 0
    private var probeReleaseWork: DispatchWorkItem?
    private var alternateOK: Bool?
    private var probeStart: TimeInterval = 0
    private var openMs = -1

    init() {
        refreshLocalState()
    }

    func refreshLocalState() {
        micPermission = AVAudioApplication.shared.recordPermission
        let modes = UserDefaults.standard.object(forKey: "AppleKeyboards") as? [String] ?? []
        keyboardEnabled = modes.contains { $0.contains("io.clawling.nbime.keyboard") }
        history = NBHistoryStore.load()
        missingToolLogs = NBMissingToolLogStore.load()
        let saved = NBConfig.load()
        if config != saved { config = saved }
    }

    func acceptSuggestion(_ suggestion: NBMemorySuggestion) -> Bool {
        // 键盘扩展也会写入记忆。仅采纳仍然有效的建议，避免用页面快照覆盖新内容。
        let current = NBMemoryStore.loadRaw()
        let pending = NBLearningStore.pendingSuggestions(memoryText: current, hotwordsText: NBHotwordsStore.loadRaw())
        guard pending.contains(where: { $0.key == suggestion.key }) else {
            saveError = "这条建议已更新，请重新查看。"
            return false
        }
        let wrong = suggestion.wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = suggestion.right.trimmingCharacters(in: .whitespacesAndNewlines)
        let ruleLine = "\(wrong)=\(right)"
        if wrong.count >= 2, ReplaceRule.parse(ruleLine) != nil {
            let oldLines = HotwordLexicon.normalize(NBHotwordsStore.lines())
            let nextLines = HotwordLexicon.adding(ruleLine, to: oldLines).lines
            do {
                try NBChatStore.commit(.init(before: .hotwords(oldLines), after: .hotwords(nextLines),
                                             result: "", status: "", undoResult: ""))
            } catch {
                saveError = error.localizedDescription
                return false
            }
            NBLearningStore.ignoreSuggestion(key: suggestion.key)
            pushFeedbackToMac(extraMemoryLines: [])
            return true
        }
        let entry = "- 常用写法：将「\(wrong)」写为「\(right)」"
        let updated = current + (current.isEmpty || current.hasSuffix("\n") ? "" : "\n") + entry + "\n"
        guard NBMemoryStore.sanitize(updated, maxChars: .max).count <= NBMemoryStore.maxChars else {
            saveError = "记忆空间不足，请先在 AI 中整理已有记忆。"
            return false
        }
        do {
            try NBChatStore.commit(.init(before: .memory(current), after: .memory(updated),
                                         result: "", status: "", undoResult: ""))
        } catch {
            saveError = error.localizedDescription
            return false
        }
        NBLearningStore.ignoreSuggestion(key: suggestion.key)
        pushFeedbackToMac(extraMemoryLines: [entry])
        return true
    }

    func pushFeedbackToMac(extraMemoryLines: [String] = []) {
        let unsynced = NBLearningStore.unsyncedFeedbacks()
        guard !unsynced.isEmpty || !extraMemoryLines.isEmpty else { return }
        NBProfileSync.pushFeedback(config: config, edits: unsynced, memoryLines: extraMemoryLines) { ok in
            if ok && !unsynced.isEmpty {
                NBLearningStore.markSynced(ids: Set(unsynced.map(\.id)))
            }
        }
    }

    func requestMicPermission() {
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            Task { @MainActor in self?.micPermission = granted ? .granted : .denied }
        }
    }

    func openKeyboardSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    /// 退到后台或无需继续探测时，立即断开主 App 的探活连接和 SSH 隧道，避免后台耗电。
    func stopProbing() {
        pendingProbe = false
        probeGeneration += 1
        probeReleaseWork?.cancel()
        probeReleaseWork = nil
        probeASR.stop()
        if config.usesSSH { NBRemote.shared.reset() }
        isProbing = false
    }

    private func scheduleProbeRelease(for gen: Int, after seconds: TimeInterval) {
        probeReleaseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.probeGeneration == gen else { return }
            // stop() 也会关闭供 AI 使用的 SSH 隧道。对话或模型检测尚未完成时保留连接。
            if self.chat?.busy == true || self.isTestingAI {
                self.scheduleProbeRelease(for: gen, after: 2)
                return
            }
            self.probeReleaseWork = nil
            self.probeASR.stop()
            if self.config.usesSSH { NBRemote.shared.reset() }
            self.isProbing = false
        }
        probeReleaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func finishProbeIfReady(for gen: Int) {
        guard probeGeneration == gen else { return }
        let needAlternate = config.encryptedRemote
        let polishDone = !config.autoPolishEnabled || (polishOK != nil && (!needAlternate || alternateOK != nil))
        if asrLatencyMs != nil && polishDone {
            scheduleProbeRelease(for: gen, after: 1.0)
        }
    }

    func probeServices() {
        if chat?.busy == true || isTestingAI {
            pendingProbe = true
            return
        }
        pendingProbe = false
        probeGeneration += 1
        let gen = probeGeneration
        let key = config.connectionKey
        lastProbedConnectionKey = key

        isProbing = true
        asrConnected = false
        asrLatencyMs = nil
        polishOK = nil

        alternateOK = nil
        probeReleaseWork?.cancel()
        probeReleaseWork = nil
        probeASR.stop()
        probeASR.onUnavailable = { [weak self] in
            guard let self, self.probeGeneration == gen else { return }
            self.asrConnected = false
            self.polishOK = self.config.autoPolishEnabled ? false : nil
            self.isProbing = false
            self.recordProbe()
            // 主 App 探测失败后立刻释放底层连接，不再后台循环重连
            self.scheduleProbeRelease(for: gen, after: 0.2)
        }
        probeASR.onOpen = { [weak self] in
            guard let self, self.probeGeneration == gen, self.config.connectionKey == key else { return }
            self.openMs = Int((ProcessInfo.processInfo.systemUptime - self.probeStart) * 1000)
            self.asrConnected = true
            self.probeASR.ping { [weak self] ms in
                guard let self, self.probeGeneration == gen else { return }
                self.asrLatencyMs = ms.map { Int($0.rounded()) }
                self.recordProbe()
                self.finishProbeIfReady(for: gen)
            }
            guard self.config.autoPolishEnabled else {
                self.isProbing = false
                self.recordProbe()
                self.finishProbeIfReady(for: gen)
                return
            }
            if self.config.encryptedRemote {
                var alternate = self.config
                alternate.polishProvider = self.config.polishProvider == .flash ? .local : .flash
                NBPolishClient.shared.ping(config: alternate) { [weak self] ok in
                    guard let self, self.probeGeneration == gen, self.config.connectionKey == key else { return }
                    self.alternateOK = ok
                    self.recordProbe()
                    self.finishProbeIfReady(for: gen)
                }
            }
            NBPolishClient.shared.ping(config: self.config) { [weak self] ok in
                guard let self, self.probeGeneration == gen, self.config.connectionKey == key else { return }
                self.polishOK = ok
                self.isProbing = false
                self.recordProbe()
                self.finishProbeIfReady(for: gen)
            }
        }
        probeStart = ProcessInfo.processInfo.systemUptime
        openMs = -1
        probeASR.connect(config)
        // 15 秒后释放探活连接，正在共用的隧道延至 AI 请求结束。
        scheduleProbeRelease(for: gen, after: 15.0)
    }

    // Only service readiness and timestamps. Never write transcripts, addresses or credentials.
    private func recordProbe() {
        guard config.encryptedRemote else { return }
        var status: [String: Any] = [
            "timestamp": Date().timeIntervalSince1970, "ssh": config.usesSSH ? NBRemote.shared.detail : "未启用",
            "transport": config.usesGateway ? "wss" : "ssh",
            "asr": asrConnected, "ping": asrLatencyMs ?? -1, "autoPolish": config.autoPolishEnabled,
            "provider": config.polishProvider.rawValue,
            "skin": config.activeSkin.rawValue
        ]
        if config.autoPolishEnabled {
            status["polish"] = polishOK == true
            status["alternate"] = alternateOK == true
        }
        if config.independentProfile == true {
            status["independent"] = true
            status["emptyLexicon"] = NBHotwordsStore.loadRaw().isEmpty && NBMemoryStore.loadRaw().isEmpty
        }
        if ProcessInfo.processInfo.arguments.contains("--nb-timing") {
            let proxy = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any]
            status["proxyFlags"] = ["HTTPEnable", "HTTPSEnable", "SOCKSEnable", "ProxyAutoConfigEnable",
                                    "ProxyAutoDiscoveryEnable"].map { (proxy?[$0] as? NSNumber)?.intValue ?? 0 }
            status["coldOpenMs"] = openMs
            // Numeric diagnostic only. No text, hotwords, stable IDs or endpoint details.
            status["recent"] = history.prefix(32).map { row -> [Int] in
                let provider = ["原样", "Q4", "Flash", "改稿"].firstIndex(of: row.providerTag) ?? -1
                let route = ["短句直出", "护栏直出", "已整理", "原文已洁净", "润色超时，保留护栏结果",
                             "润色失败，保留护栏结果", "已改稿"].firstIndex(of: row.note) ?? -1
                return [Int(row.date.timeIntervalSince1970), provider, route,
                        row.asrMs ?? -1, row.polishMs ?? -1, row.totalMs ?? -1, row.tailMs ?? -1, row.serverMs ?? -1]
            }
        }
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("connection-status.json")
        try? JSONSerialization.data(withJSONObject: status).write(to: url, options: .atomic)
    }

    func testAIConnection() {
        isTestingAI = true
        aiTestOK = nil
        aiTestDetail = "正在检测…"
        let requestConfig = config
        NBAIClient.shared.testConnection(config: config) { [weak self] ok, detail, ms in
            guard let self else { return }
            self.isTestingAI = false
            if self.pendingProbe { self.probeServices() }
            guard requestConfig.activeAIProviderMode == self.config.activeAIProviderMode,
                  requestConfig.activeAIBaseURL == self.config.activeAIBaseURL,
                  requestConfig.activeAIModel == self.config.activeAIModel,
                  requestConfig.connectionKey == self.config.connectionKey else {
                self.aiTestDetail = ""
                return
            }
            self.aiTestOK = ok
            if let ms {
                self.aiTestDetail = "\(detail) · \(ms)ms"
            } else {
                self.aiTestDetail = detail
            }
        }
    }

    func clearMissingToolLogs() {
        NBMissingToolLogStore.clear()
        missingToolLogs = NBMissingToolLogStore.load()
        if !missingToolLogs.isEmpty { saveError = "未能清空 AI 未处理日志。" }
    }

    func clearHistory() {
        NBHistoryStore.clear()
        history = NBHistoryStore.load()
        if !history.isEmpty { saveError = "未能清空听写记录。" }
    }
}

// MARK: - AI、记录与设置

private enum NBRootTab: Hashable { case ai, history, settings }

enum NBSettingsPage: Hashable {
    case appearance, typing, gestures, polish, ai, privacy, tools, connection, server, sync
}

struct NBRootView: View {
    @StateObject private var model = NBAppModel()
    @StateObject private var chat = NBChatModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $model.selectedTab) {
            NBChatView(model: chat)
                .tag(NBRootTab.ai)
                .tabItem { Label("AI", systemImage: "sparkles") }

            NBHistoryTab(model: model, chat: chat)
                .tag(NBRootTab.history)
                .tabItem { Label("记录", systemImage: "clock") }

            SettingsTab(model: model, chat: chat)
                .tag(NBRootTab.settings)
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .tint(NBTheme.primaryInk)
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "nbime" else { return }
            let target = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            switch target.lowercased() {
            case "missing-tools": model.openSettings(.tools)
            case "ai-settings": model.openSettings(.ai)
            case "settings", "config": model.openSettings()
            case "memory", "hotwords": model.selectedTab = .ai; chat.showMemory()
            default: model.selectedTab = .ai; chat.showConversation()
            }
        }
        .onAppear {
            let model = self.model
            let chat = self.chat
            model.chat = chat
            chat.onRoute = { [weak model] route in
                guard let model else { return }
                switch route {
                case .history: model.historyPath = []; model.selectedTab = .history
                case .settings: model.openSettings()
                case .tools: model.openSettings(.tools)
                case .appearance: model.openSettings(.appearance)
                case .connection: model.openSettings(.connection)
                }
            }
            chat.onChange = { [weak model] in model?.refreshLocalState() }
            chat.onAcceptSuggestion = { [weak model, weak chat] suggestion in
                let saved = model?.acceptSuggestion(suggestion) ?? false
                chat?.refresh()
                return saved
            }
            chat.onIgnoreSuggestion = { [weak chat] suggestion in
                NBLearningStore.ignoreSuggestion(key: suggestion.key)
                chat?.refresh()
            }
            model.refreshLocalState()
            if ProcessInfo.processInfo.arguments.contains("--rose-dragon") {
                model.config.keyboardSkin = .jellyDragon
            }
            model.probeServices()
            model.pushFeedbackToMac()
            chat.refresh()
            chat.warning = model.warning
        }
        .onChange(of: model.warning) { _, warning in chat.warning = warning }
        .onChange(of: chat.busy) { _, busy in
            if !busy && model.pendingProbe && scenePhase == .active { model.probeServices() }
        }
        .onChange(of: model.selectedTab) { _, tab in
            switch tab {
            case .ai: chat.refresh()
            case .history: model.history = NBHistoryStore.load()
            case .settings: model.refreshLocalState()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.refreshLocalState()
                model.pushFeedbackToMac()
                chat.refresh()
                if model.pendingProbe || (!model.isProbing && !model.servicesReady) {
                    model.probeServices()
                }
            } else if phase == .background {
                model.stopProbing()
            }
        }
        .alert("未能保存", isPresented: Binding(
            get: { model.saveError != nil },
            set: { if !$0 { model.saveError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: { Text(model.saveError ?? "") }
    }
}

// MARK: - 听写记录

private struct NBHistoryTab: View {
    @ObservedObject var model: NBAppModel
    let chat: NBChatModel
    @State private var confirmClear = false
    @State private var copied: UUID?
    @State private var expanded = false

    private var days: [Date: [NBHistoryItem]] {
        Dictionary(grouping: model.history) { Calendar.current.startOfDay(for: $0.date) }
    }

    var body: some View {
        NavigationStack(path: $model.historyPath) {
            List {
                if !model.history.isEmpty {
                    Section { stats }
                    let groups = days
                    ForEach(groups.keys.sorted(by: >), id: \.self) { date in
                        Section(dayTitle(date)) {
                            ForEach(groups[date] ?? []) { item in
                                row(item)
                            }
                        }
                    }
                }
            }
            .listSectionSpacing(16)
            .overlay {
                if model.history.isEmpty {
                    ContentUnavailableView("暂无听写记录", systemImage: "clock",
                        description: Text("听写和改稿会保存在这里，可复制或引用到 AI。"))
                }
            }
            .navigationTitle("听写记录")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: UUID.self) { id in
                if let item = model.history.first(where: { $0.id == id }) {
                    NBHistoryDetail(item: item, copied: copied == id, copy: { copy(item) }) {
                        chat.showConversation()
                        chat.quoteRecord(text: item.final, date: item.date)
                        model.selectedTab = .ai
                    }
                } else {
                    ContentUnavailableView("记录已移除", systemImage: "clock")
                }
            }
            .toolbar {
                if !model.history.isEmpty {
                    Button("清空") { confirmClear = true }
                }
            }
            .confirmationDialog("清空听写记录？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("确认清空", role: .destructive) {
                    model.clearHistory()
                    if model.history.isEmpty { chat.clearRecordQuote() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除本机的 \(model.history.count) 条听写记录，包含尚未写入的原文。对话和记忆会保留。清空后无法恢复。")
            }
        }
    }

    private func dayTitle(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "今天" }
        if Calendar.current.isDateInYesterday(date) { return "昨天" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private var stats: some View {
        let today = model.history.filter { Calendar.current.isDateInToday($0.date) }
        let durations = today.compactMap(\.totalMs)
        let average = durations.isEmpty ? "—" : "\(durations.reduce(0, +) / durations.count) ms"
        let chars = today.reduce(0) { $0 + $1.charCount }
        return DisclosureGroup(isExpanded: $expanded) {
            let cal = Calendar.current
            let groups = days
            let summary = NBHistoryStore.stats(from: model.history)
            LabeledContent("记录内累计", value: "\(summary.totalChars) 字")
            LabeledContent("今日预计节省", value: "\(Int((Double(chars) * 0.96).rounded())) 秒")
            ForEach(0..<7, id: \.self) { offset in
                if let date = cal.date(byAdding: .day, value: -offset, to: cal.startOfDay(for: Date())) {
                    let count = (groups[date] ?? []).reduce(0) { $0 + $1.charCount }
                    LabeledContent(dayTitle(date), value: "\(count) 字")
                }
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { metrics(today.count, chars, average) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { metrics(today.count, chars, average) }
            }
            .padding(.vertical, 5)
        }
    }

    @ViewBuilder private func metrics(_ count: Int, _ chars: Int, _ average: String) -> some View {
        metric("今日听写", "\(count) 次")
        metric("听写字数", "\(chars) 字")
        metric("平均耗时", average)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func row(_ item: NBHistoryItem) -> some View {
        HStack(spacing: 8) {
            Button {
                model.historyPath.append(item.id)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(item.date, style: .time)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        if item.providerTag == "待确认" {
                            Text("未写入").font(.caption.weight(.medium)).foregroundStyle(.orange)
                        }
                    }
                    Text(item.final).lineLimit(3).multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .accessibilityHint("查看听写详情并引用到 AI")
            Button { copy(item) } label: {
                Image(systemName: copied == item.id ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(copied == item.id ? "已复制" : "复制这条听写")
        }
        .buttonStyle(.plain)
    }

    private func copy(_ item: NBHistoryItem) {
        UIPasteboard.general.string = item.final
        copied = item.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if copied == item.id { copied = nil }
        }
    }
}

private struct NBHistoryDetail: View {
    let item: NBHistoryItem
    let copied: Bool
    let copy: () -> Void
    let quote: () -> Void

    var body: some View {
        List {
            Section {
                Text(item.final).textSelection(.enabled).padding(.vertical, 8)
            } header: {
                Text(item.date.formatted(date: .abbreviated, time: .standard))
            } footer: {
                if !item.note.isEmpty { Text(item.note) }
            }
            Section {
                Button(action: quote) { Label("引用到 AI", systemImage: "sparkles") }
                Button(action: copy) { Label(copied ? "已复制" : "复制文字", systemImage: copied ? "checkmark" : "doc.on.doc") }
            } footer: {
                Text("引用后可以继续修改，发送前原文不会进入对话。")
            }
            if item.wasPolished && !item.raw.isEmpty {
                Section("原文") { Text(item.raw).textSelection(.enabled) }
            }
            Section("本次听写") {
                LabeledContent("处理方式", value: item.providerTag)
                if let total = item.totalMs {
                    LabeledContent(item.tailMs == nil ? "耗时" : "松手至定稿", value: "\(total + (item.tailMs ?? 0)) ms")
                }
                if let tail = item.tailMs { LabeledContent("收尾", value: "\(tail) ms") }
                if let asr = item.asrMs { LabeledContent("识别", value: "\(asr) ms") }
                if let server = item.serverMs { LabeledContent("服务端", value: "\(server) ms") }
                if let polish = item.polishMs {
                    LabeledContent(item.providerTag == "改稿" ? "改稿" : "润色", value: "\(polish) ms")
                }
                if let transfer = item.transfer {
                    let size = ByteCountFormatter.string(fromByteCount: Int64(transfer.bytes), countStyle: .decimal)
                    LabeledContent(transfer.transport, value: "上行约 \(size)")
                    if transfer.recoveries > 0 { LabeledContent("重连", value: "\(transfer.recoveries) 次") }
                }
            }
        }
        .navigationTitle("听写详情")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 二级页面：Agent 缺失工具需求日志（频次排行 + 请求详情 + 一键导出 Markdown 清单）
private struct NBMissingToolsLogView: View {
    @ObservedObject var model: NBAppModel
    @State private var copiedExport = false
    @State private var confirmClear = false

    private var summaries: [NBMissingToolSummary] {
        NBMissingToolLogStore.summarize(model.missingToolLogs)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if model.missingToolLogs.isEmpty {
                    NBCard(padding: 28, radius: 20) {
                        VStack(spacing: 10) {
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.title3)
                                .foregroundStyle(.tertiary)
                            Text("还没有未处理的请求")
                                .font(.subheadline.weight(.medium))
                            Text("遇到暂时缺少的工具，AI 会在这里记下需求。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        NBSectionHeader(title: "尚未接入的工具")
                        NBCard(padding: 0, radius: 20) {
                            VStack(spacing: 0) {
                                ForEach(Array(summaries.enumerated()), id: \.element.id) { idx, item in
                                    if idx > 0 {
                                        Divider().opacity(0.28).padding(.leading, 16)
                                    }
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.toolTitle)
                                                .font(.subheadline.weight(.semibold))
                                            Text(item.toolName)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("\(item.count) 次")
                                            .font(.caption.monospacedDigit().weight(.semibold))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 4)
                                            .background(Capsule().fill(NBTheme.surfaceSubtle))
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        NBSectionHeader(title: "请求详情")
                        NBCard(padding: 0, radius: 20) {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(model.missingToolLogs.enumerated()), id: \.element.id) { idx, item in
                                    if idx > 0 {
                                        Divider().opacity(0.28).padding(.leading, 16)
                                    }
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(spacing: 8) {
                                            Text(Self.timeFormatter.string(from: item.date))
                                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                                .foregroundStyle(.tertiary)
                                            Text(item.toolTitle)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Color(red: 0.44, green: 0.36, blue: 0.96))
                                            Spacer()
                                            Text(item.toolName)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(.tertiary)
                                        }
                                        Text("「\(item.userInstruction)」")
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                        Text(item.reason)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .background(NBTheme.canvas.ignoresSafeArea())
        .navigationTitle("AI 未处理日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !model.missingToolLogs.isEmpty {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(copiedExport ? "已复制" : "导出") {
                        UIPasteboard.general.string = NBMissingToolLogStore.exportMarkdown(model.missingToolLogs)
                        copiedExport = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { copiedExport = false }
                    }
                    .font(.subheadline)
                    Button("清空") {
                        confirmClear = true
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .confirmationDialog("清空 AI 未处理日志？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("确认清空", role: .destructive) { model.clearMissingToolLogs() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除本机的未处理请求，已保存的记忆不受影响。清空后无法恢复。")
        }
        .onAppear {
            model.missingToolLogs = NBMissingToolLogStore.load()
        }
    }
}

// MARK: - 设置

private struct SettingsTab: View {
    @ObservedObject var model: NBAppModel
    let chat: NBChatModel

    var body: some View {
        NavigationStack(path: $model.settingsPath) {
            List {
                Section("输入") {
                    link(.appearance, "键盘外观", "paintpalette", model.config.activeSkin.shortName)
                    link(.typing, "打字与手感", "keyboard", model.config.activeTypingLayout.shortLabel)
                    link(.gestures, "快捷手势", "hand.draw", "\(model.config.enabledGestureCount) 项")
                }
                Section("听写与 AI") {
                    link(.polish, "听写与润色", "waveform", model.config.autoPolishEnabled ? "自动润色已开启" : "自动润色已关闭")
                    link(.privacy, "记忆与隐私", "book")
                }
                Section("设备") {
                    link(.connection, "连接与权限", "link", model.status)
                }
            }
            .listSectionSpacing(18)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: NBSettingsPage.self) { page in
                switch page {
                case .appearance: NBSkinCenterView(model: model)
                case .typing: NBTypingKeyboardSettingsView(model: model)
                case .gestures: NBGestureSettingsView(model: model)
                case .polish: NBInputExperienceSettingsView(model: model)
                case .ai: NBAISettingsView(model: model)
                case .privacy: privacy
                case .tools: NBMissingToolsLogView(model: model)
                case .connection: NBConnectionView(model: model)
                case .server: NBServerSettingsView(model: model)
                case .sync: NBProfileSyncView(model: model, chat: chat)
                }
            }
        }
    }

    private func link(_ destination: NBSettingsPage, _ title: String, _ icon: String, _ detail: String = "") -> some View {
        NavigationLink(value: destination) {
            LabeledContent {
                if !detail.isEmpty {
                    Text(detail).font(.subheadline)
                        .foregroundStyle(destination == .connection && (!model.keyboardEnabled || model.micPermission != .granted) ? Color.accentColor : Color.secondary)
                        .multilineTextAlignment(.trailing).lineLimit(2)
                }
            } label: {
                Label(title, systemImage: icon).layoutPriority(1)
            }
            .frame(minHeight: 32)
        }
    }

    private var privacy: some View {
        List {
            Section {
                Toggle("听写自动套用输入习惯", isOn: $model.config.activeAISceneRulesEnabled)
            } footer: {
                Text(model.config.autoPolishEnabled
                     ? "开启后，AI 会在听写时匹配适用的习惯。关闭后仍保留已存习惯。"
                     : "自动润色已关闭，听写时暂停套用习惯。已存习惯不受影响。")
            }
            Section {
                Toggle("显示粘贴提醒", isOn: $model.config.activeTypingClipboardPrompt)
                Toggle("允许 AI 参考剪贴板文字", isOn: $model.config.activeAIIncludeClipboard)
            } header: {
                Text("剪贴板")
            } footer: {
                Text("粘贴提醒只在键盘上显示。允许 AI 参考后，使用键盘的 AI 功能时会将剪贴板文字发给 AI。")
            }
            Section {
                Button {
                    chat.showMemory()
                    model.selectedTab = .ai
                } label: {
                    Label("查看全部记忆", systemImage: "book")
                }
                link(.sync, "与 Mac 同步", "arrow.triangle.2.circlepath")
                link(.tools, "AI 未处理日志", "list.bullet.rectangle",
                     model.missingToolLogs.isEmpty ? "" : "\(model.missingToolLogs.count)")
            } footer: {
                Text("对话记录保存在本机。发送消息时，当前 AI 服务会收到近期对话、引用和记忆。局域网直连时，改稿反馈和已采纳的纠错建议可能回传至 Mac。")
            }
        }
        .navigationTitle("记忆与隐私")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct NBConnectionView: View {
    @ObservedObject var model: NBAppModel

    var body: some View {
        List {
            Section {
                if model.keyboardEnabled {
                    LabeledContent("NB 键盘", value: "已启用")
                    Button { model.openKeyboardSettings() } label: {
                        LabeledContent("允许完全访问", value: "前往设置检查")
                    }
                } else {
                    Button { model.openKeyboardSettings() } label: {
                        LabeledContent("NB 键盘", value: "去开启")
                    }
                    LabeledContent("允许完全访问", value: "需先启用键盘")
                }
                if model.micPermission == .granted {
                    LabeledContent("麦克风", value: "已允许")
                } else {
                    Button {
                        if model.micPermission == .denied { model.openKeyboardSettings() }
                        else { model.requestMicPermission() }
                    } label: {
                        LabeledContent("麦克风", value: model.micPermission == .denied ? "去设置" : "去授权")
                    }
                }
            } header: {
                Text("键盘与听写")
            } footer: {
                Text("在系统设置的「键盘」中启用 NB 键盘并打开「允许完全访问」，权限状态由键盘检查。麦克风用于听写，你随时可以打字和 AI 对话。")
            }
            Section("听写服务") {
                LabeledContent("语音识别", value: model.asrConnected
                    ? model.asrLatencyMs.map { "在线 · \($0) ms" } ?? "在线"
                    : (model.isProbing ? "检测中…" : "未连接"))
                if model.config.autoPolishEnabled {
                    LabeledContent("润色（\(model.config.polishProvider.title)）", value: model.polishOK == true
                        ? "就绪" : (model.isProbing ? "检测中…" : "未连接"))
                } else {
                    LabeledContent("自动润色", value: "已关闭")
                }
                Button(model.isProbing ? "检测中…" : "重新检测连接") { model.probeServices() }
                    .disabled(model.isProbing)
            }
            Section {
                NavigationLink(value: NBSettingsPage.server) {
                    LabeledContent("高级连接设置", value: model.serviceName)
                }
            }
        }
        .navigationTitle("连接与权限")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct NBAISettingsView: View {
    @ObservedObject var model: NBAppModel
    @State private var showKey = false
    @State private var custom = false
    @State private var address = ""
    @State private var name = ""
    @State private var secret = ""
    @State private var usingStoredKey = false
    @State private var dirty = false
    @State private var confirmRemoval = false
    @State private var initialized = false

    private var canSave: Bool {
        guard let url = NBAIClient.buildDirectCompletionsURL(base: address),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false else { return false }
        return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func selectCustom(_ useCustom: Bool) {
        custom = useCustom
        if !custom {
            model.config.activeAIProviderMode = .serverProxy
            model.probeServices()
            showKey = false
        }
        dirty = useCustom
        model.aiTestOK = nil
        model.aiTestDetail = ""
    }

    private func applyCustom() {
        guard canSave else { return }
        let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = NBAISecretStore.loadAPIKey()
        if old != key {
            NBAISecretStore.saveAPIKey(key)
            guard NBAISecretStore.loadAPIKey() == key else {
                NBAISecretStore.saveAPIKey(old)
                model.saveError = "密钥保存失败，请重试。"
                return
            }
        }
        var config = NBConfig.load()
        config.activeAIBaseURL = address
        config.activeAIModel = name
        config.activeAIProviderMode = .direct
        model.config = config
        usingStoredKey = true
        dirty = false
        showKey = false
        model.aiTestDetail = "已使用自定义接口"
        model.aiTestOK = nil
        model.probeServices()
    }

    private func edit(_ binding: Binding<String>) -> Binding<String> {
        Binding(get: { binding.wrappedValue }, set: { value in
            binding.wrappedValue = value
            dirty = true
            model.aiTestDetail = ""
        })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    NBSectionHeader(title: "自动润色服务")
                    Picker("自动润色服务", selection: $model.config.polishProvider) {
                        ForEach(NBPolishProvider.allCases, id: \.self) { provider in
                            Text(provider.title).tag(provider)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: model.config.polishProvider) { _, _ in
                        if model.config.autoPolishEnabled { model.probeServices() }
                    }
                    Text(model.config.polishProvider == .local
                         ? "普通润色由显卡机上的 Q4 处理。AI 对话和自动匹配习惯仍使用云端模型。"
                         : "自动润色和 AI 对话共用下方的云端模型。")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 12) {
                    NBSectionHeader(title: "云端模型")
                    HStack(spacing: 12) {
                        ProviderCard(
                            title: "内置 V4 Flash",
                            subtitle: "免配密钥 · 开箱可用",
                            icon: "sparkles",
                            selected: !custom
                        ) {
                            selectCustom(false)
                        }

                        ProviderCard(
                            title: "自定义接口",
                            subtitle: "OpenAI 兼容",
                            icon: "key",
                            selected: custom
                        ) {
                            selectCustom(true)
                        }
                    }
                }

                if custom {
                    VStack(alignment: .leading, spacing: 12) {
                        NBSectionHeader(title: "接口信息")
                        NBCard(padding: 0, radius: 22) {
                            VStack(spacing: 0) {
                                FieldRow(label: "接口地址", text: edit($address))
                                    .onChange(of: address) { old, new in
                                        // 切换服务商时不要把之前存的密钥带给新主机。
                                        guard usingStoredKey, !old.isEmpty, old != new else { return }
                                        let previous = URLComponents(string: old)
                                        let next = URLComponents(string: new)
                                        if previous?.host != next?.host || previous?.scheme != next?.scheme || previous?.port != next?.port {
                                            secret = ""
                                            usingStoredKey = false
                                            showKey = false
                                        }
                                    }
                                    .padding(.horizontal, 18)
                                    .frame(minHeight: 54)
                                Divider().opacity(0.24).padding(.leading, 18)
                                FieldRow(label: "模型名", text: edit($name))
                                    .padding(.horizontal, 18)
                                    .frame(minHeight: 54)
                                Divider().opacity(0.24).padding(.leading, 18)

                                HStack(spacing: 12) {
                                    Text("API Key")
                                        .font(.body)
                                    Spacer()
                                    Group {
                                        if showKey {
                                            TextField("sk-...", text: edit($secret))
                                        } else {
                                            SecureField("sk-...", text: edit($secret))
                                        }
                                    }
                                    .font(.subheadline.monospaced())
                                    .multilineTextAlignment(.trailing)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()

                                    Button {
                                        showKey.toggle()
                                    } label: {
                                        Image(systemName: showKey ? "eye.slash" : "eye")
                                            .font(.system(size: 16))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 32, height: 32)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 18)
                                .frame(minHeight: 54)
                            }
                        }
                        if dirty {
                            Text("保存前继续使用原来的模型。")
                                .font(.footnote).foregroundStyle(.secondary)
                            Button("保存并使用自定义接口") { applyCustom() }
                                .buttonStyle(.borderedProminent).disabled(!canSave || model.isTestingAI)
                        }
                        if NBAISecretStore.hasAPIKey {
                            Button("移除已存密钥", role: .destructive) { confirmRemoval = true }
                                .font(.subheadline)
                                .confirmationDialog("移除已存密钥并切换到内置服务？", isPresented: $confirmRemoval, titleVisibility: .visible) {
                                    Button("移除密钥", role: .destructive) {
                                        NBAISecretStore.saveAPIKey("")
                                        if NBAISecretStore.hasAPIKey {
                                            model.saveError = "密钥未能移除。"
                                        } else {
                                            secret = ""
                                            selectCustom(false)
                                        }
                                    }
                                    Button("取消", role: .cancel) {}
                                }
                        }
                    }
                    .transition(.opacity)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        model.testAIConnection()
                    } label: {
                        Text(model.isTestingAI ? "检测中…" : "测试云端模型")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(NBTheme.primaryButtonBg))
                            .foregroundStyle(NBTheme.primaryButtonFg)
                    }
                    .disabled(model.isTestingAI || (custom && dirty))

                    if !model.aiTestDetail.isEmpty {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(model.aiTestOK == true ? NBTheme.mint : (model.aiTestOK == false ? NBTheme.amber : .gray))
                                .frame(width: 7, height: 7)
                            Text(model.aiTestDetail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 6)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 36)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(NBTheme.canvas.ignoresSafeArea())
        .onAppear {
            guard !initialized else { return }
            initialized = true
            address = model.config.activeAIBaseURL
            name = model.config.activeAIModel
            secret = NBAISecretStore.loadAPIKey()
            usingStoredKey = !secret.isEmpty
            let mode = model.config.activeAIProviderMode
            custom = mode == .direct || (mode == .auto && !secret.isEmpty)
            dirty = custom && !canSave
        }
        .onDisappear { showKey = false }
        .navigationTitle("模型与服务")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 键盘外观。按住只做模拟预览，轻点才写入皮肤选择。
private struct NBSkinCenterView: View {
    @ObservedObject var model: NBAppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var pressingDefault = false
    @GestureState private var pressingFish = false
    @GestureState private var pressingDragon = false
    @State private var previewListening = false

    private var selectionAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.16)
    }

    private func selectSkin(_ skin: NBKeyboardSkin) {
        guard model.config.activeSkin != skin else { return }
        withAnimation(selectionAnimation) { model.config.keyboardSkin = skin }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("轻点切换皮肤，按住预览收音效果。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)

                ForEach(NBKeyboardSkin.allCases) { skin in
                    let isSelected = model.config.activeSkin == skin
                    skinChoice(skin, selected: isSelected)
                        .background(NBTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(
                                    isSelected ? NBTheme.activeBorder : NBTheme.hairline,
                                    lineWidth: isSelected ? 1.2 : 0.5
                                )
                        )
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 32)
        }
        .background(NBTheme.canvas.ignoresSafeArea())
        .navigationTitle("键盘外观")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func skinChoice(_ skin: NBKeyboardSkin, selected: Bool) -> some View {
        VStack(spacing: 0) {
            skinPreviewBanner(for: skin)
                .frame(height: 122)
                .contentShape(Rectangle())
            HStack(spacing: 8) {
                Text(skin.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NBTheme.primaryInk)
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(selected ? NBTheme.primaryInk : Color.secondary.opacity(0.38))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { selectSkin(skin) })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(skin.title)
        .accessibilityValue(skin.subtitle)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { selectSkin(skin) }
    }

    @ViewBuilder
    private func skinPreviewBanner(for skin: NBKeyboardSkin) -> some View {
        switch skin {
        case .default:
            NBDefaultSkinBannerPreview(listening: pressingDefault, isDark: colorScheme == .dark)
                .simultaneousGesture(LongPressGesture(minimumDuration: 30, maximumDistance: 24)
                    .updating($pressingDefault) { value, state, _ in state = value })

        case .azeroth:
            NBMurlocPreview(listening: pressingFish)
                .simultaneousGesture(LongPressGesture(minimumDuration: 30, maximumDistance: 24)
                    .updating($pressingFish) { value, state, _ in state = value })

        case .jellyDragon:
            // 与键盘 NBJellyDragonBackdropView 一致，明暗变化只作用于云层和底色。
            let dark = colorScheme == .dark
            ZStack {
                if dark {
                    Color(red: 0.19, green: 0.09, blue: 0.17).opacity(0.94)
                } else {
                    Color(red: 1, green: 0.93, blue: 0.96).opacity(0.35)
                }
                Image(uiImage: NBRoseArt.nest)
                    .resizable()
                    .opacity(dark ? 0.26 : 0.86)
                NBDragonPreview(listening: previewListening)
                    .padding(.vertical, 8)
            }
            .simultaneousGesture(LongPressGesture(minimumDuration: 30, maximumDistance: 24)
                .updating($pressingDragon) { value, state, _ in state = value })
            .task(id: pressingDragon) {
                previewListening = false
                guard pressingDragon else { return }
                do { try await Task.sleep(nanoseconds: 110_000_000) }
                catch { return }
                previewListening = true
            }
        }
    }
}

/// 与键盘共用光晕绘制，按预览高度等比缩放触点。
private struct NBSkinHaloPreview: View {
    let isDark: Bool
    let pressed: Bool

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let focus = CGPoint(x: 0.5, y: 0.68)
            var halo = NBAntigravityHalo.idle
            halo.snapFocus(to: focus)
            if pressed {
                halo.tick(target: 0.6, touchFocus: focus, dt: 0.22)
            }
            let scale = size.height / NBTypingHeightPreset.standard.portraitHeight
            let rect = CGRect(x: 0, y: 0, width: size.width / scale, height: size.height / scale)
            context.withCGContext { cg in
                cg.scaleBy(x: scale, y: scale)
                halo.draw(cg, in: rect, dark: isDark, cancelling: false, editing: false,
                          skin: .default, reduceMotion: true)
            }
        }
    }
}

/// 默认「光影琴谱」缩略预览，按住时模拟收音。
private struct NBDefaultSkinBannerPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let listening: Bool
    let isDark: Bool

    var body: some View {
        let colors = NBVoiceStaff.stringHexes(dark: isDark).map { hex in
            Color(
                red: Double((hex >> 16) & 0xFF) / 255,
                green: Double((hex >> 8) & 0xFF) / 255,
                blue: Double(hex & 0xFF) / 255
            ).opacity(listening ? 0.95 : 0.72)
        }
        let gradient = Gradient(colors: [colors.first?.opacity(0) ?? .clear] + colors + [colors.last?.opacity(0) ?? .clear])
        ZStack {
            NBTheme.surfaceSubtle
            NBSkinHaloPreview(isDark: isDark, pressed: listening)

            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !listening || reduceMotion)) { timeline in
                let t = reduceMotion || !listening ? 0 : timeline.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    let left: CGFloat = 20
                    let right = size.width - 20
                    let midY: CGFloat = 28
                    let baseAmp: CGFloat = listening ? 10 : 2.5
                    let grad = GraphicsContext.Shading.linearGradient(
                        gradient,
                        startPoint: CGPoint(x: left, y: midY),
                        endPoint: CGPoint(x: right, y: midY)
                    )

                    for line in NBVoiceStaff.lines {
                        let phase = line.phase
                        let yOff = line.offset * 0.75
                        var path = Path()
                        let steps = 48
                        for step in 0...steps {
                            let u = CGFloat(step) / CGFloat(steps)
                            let x = left + (right - left) * u
                            let wave = NBVoiceStaff.ripple(Double(u), time: t, phase: phase)
                            let y = midY + yOff - CGFloat(wave * line.scale) * baseAmp
                            if step == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                        }
                        ctx.opacity = Double(line.opacity)
                        ctx.stroke(path, with: grad, style: StrokeStyle(lineWidth: line.width, lineCap: .round, lineJoin: .round))
                    }
                }
            }
            if !listening {
                Image(systemName: "hand.tap")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(.secondary)
                    .offset(y: 22)
            }
        }
    }
}

private struct NBMurlocPreview: UIViewRepresentable {
    let listening: Bool

    func makeUIView(context: Context) -> NBMurlocView {
        let fish = NBMurlocView()
        fish.isUserInteractionEnabled = false
        fish.show(true)
        return fish
    }

    func updateUIView(_ fish: NBMurlocView, context: Context) {
        fish.setMood(listening ? .listening : .resting)
    }
}

private struct NBDragonPreview: UIViewRepresentable {
    let listening: Bool

    func makeUIView(context: Context) -> NBDragonView {
        let dragon = NBDragonView()
        dragon.isUserInteractionEnabled = false
        dragon.show(true)
        return dragon
    }

    func updateUIView(_ dragon: NBDragonView, context: Context) {
        dragon.setMood(listening ? .listening : .resting)
        if listening { dragon.sound(0.6) }
    }
}

private struct NBTypingKeyboardSettingsView: View {
    @ObservedObject var model: NBAppModel

    private struct PreviousOption {
        let title: String
        let keyPath: WritableKeyPath<NBConfig, Bool>
    }

    // 进入页面时只保留曾明确关闭的项目。恢复后留在本页，退出前仍能改回。
    @State private var previousOptions: [PreviousOption]

    init(model: NBAppModel) {
        self.model = model
        let options: [PreviousOption] = [
            .init(title: "按键气泡", keyPath: \.activeTypingKeyPopup),
            .init(title: "滑动空格移动光标", keyPath: \.activeTypingSpaceTrackpad),
            .init(title: "中英混输", keyPath: \.activeTypingMixedEnglish),
            .init(title: "按输入框类型切换键盘", keyPath: \.activeTypingAutoSwitchContext)
        ]
        _previousOptions = State(initialValue: options.filter { !model.config[keyPath: $0.keyPath] })
    }

    var body: some View {
        List {
            Section {
                Picker("键盘高度", selection: $model.config.activeTypingHeightPreset) {
                    ForEach(NBTypingHeightPreset.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("单手模式", selection: $model.config.activeTypingOneHandedMode) {
                    ForEach(NBOneHandedMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            Section {
                feedbackMenu
                Toggle("按键音", isOn: $model.config.activeTypingKeySound)
                if model.config.preferredChineseLayout == .qwertyZh {
                    Toggle("模糊音", isOn: $model.config.activeTypingFuzzyPinyin)
                }
            } footer: {
                if model.config.hasSeparateHaptics {
                    let voice = model.config.haptics ? "开" : "关"
                    Text("当前听写震动为「\(voice)」，打字震动为「\(model.config.activeTypingHapticStrength.title)」。选择后将统一应用于听写和打字。")
                }
            }
            Section {
                DisclosureGroup("更多") {
                    Toggle("上滑输入数字与标点", isOn: $model.config.activeTypingSwipeUpSymbols)
                    if model.config.activeTypingSwipeUpSymbols {
                        Toggle("显示 26 键上滑角标", isOn: $model.config.activeTypingShowSwipeHints)
                    }
                    Toggle("双击空格出句号", isOn: $model.config.activeTypingDoubleSpacePeriod)
                    Toggle("英文句首大写", isOn: $model.config.activeTypingAutoCapitalize)
                    if !previousOptions.isEmpty {
                        Text("之前关闭的功能可在这里恢复。重新开启后，下次进入本页将隐藏对应开关。")
                            .font(.footnote).foregroundStyle(.secondary)
                        ForEach(previousOptions, id: \.keyPath) { option in
                            Toggle(option.title, isOn: $model.config[dynamicMember: option.keyPath])
                        }
                    }
                }
            }
        }
        .pickerStyle(.menu)
        .listSectionSpacing(18)
        .navigationTitle("打字与手感")
        .navigationBarTitleDisplayMode(.inline)
    }

    // 旧版的两项震动设置可能不一致。用按钮响应每次点选，含重新选择打字的当前档位。
    private var feedbackMenu: some View {
        let separate = model.config.hasSeparateHaptics
        let feedback = model.config.keyboardFeedback
        return Menu {
            ForEach(NBHapticStrength.allCases, id: \.self) { strength in
                Button {
                    model.config.keyboardFeedback = strength
                } label: {
                    if !separate && feedback == strength {
                        Label(strength.title, systemImage: "checkmark")
                    } else {
                        Text(strength.title)
                    }
                }
            }
        } label: {
            LabeledContent {
                HStack(spacing: 5) {
                    Text(separate ? "沿用原设置" : feedback.title)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote)
                }
                .foregroundStyle(.secondary)
            } label: {
                Text("键盘震动").foregroundStyle(.primary)
            }
        }
    }
}

private struct NBInputExperienceSettingsView: View {
    @ObservedObject var model: NBAppModel

    var body: some View {
        List {
            Section {
                Toggle("自动润色", isOn: $model.config.autoPolishEnabled)
                    .onChange(of: model.config.autoPolishEnabled) { _, _ in model.probeServices() }
            } footer: {
                Text("自动修正口误、整理排版。关闭后也会暂停自动套用习惯，仍可主动使用 AI。")
            }
            Section {
                Toggle("续说自动补逗号", isOn: $model.config.commaBetween)
            } header: {
                Text("标点")
            } footer: {
                Text("想调整短句标点，可以直接告诉 AI「以后短句末尾别加句号」。")
            }
            Section {
                NavigationLink(value: NBSettingsPage.ai) {
                    LabeledContent("模型与服务", value: model.config.polishProvider.title)
                }
            }
        }
        .listSectionSpacing(18)
        .navigationTitle("听写与润色")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 二级配置页：服务端连接与端口配置
private struct NBServerSettingsView: View {
    @ObservedObject var model: NBAppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                NBCard(padding: 16, radius: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let address = model.config.gatewayOrigin {
                            Toggle("语音 V2 · 压缩与断点续传", isOn: Binding(
                                get: { model.config.usesGateway },
                                set: { enabled in
                                    model.config.useSSH = true
                                    model.config.useGateway = enabled
                                    model.probeServices()
                                }
                            ))
                            Text(address).font(.caption).foregroundStyle(.secondary)
                        }
                        if !model.config.usesGateway {
                            Toggle("加密远程连接", isOn: Binding(
                                get: { model.config.usesSSH },
                                set: { model.config.useSSH = $0; model.probeServices() }
                            )).disabled(!NBRemote.provisioned && !model.config.usesSSH)
                            Text(model.config.usesSSH
                                 ? (model.isProbing ? "正在连接…" : NBRemote.shared.detail)
                                 : (NBRemote.provisioned ? "直连仅适用于可信局域网" : "尚未配置 SSH，请先配对显卡机"))
                                .font(.subheadline)
                        } else {
                            Text(model.isProbing ? "正在连接…" : (model.asrConnected ? "WSS 已连接" : "WSS 未连接，请检查设备授权和网络"))
                                .font(.subheadline)
                        }
                        Text("远程支持听写、润色和改稿。个人记忆同步只在局域网直连时可用。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !model.config.encryptedRemote {
                    NBCard(padding: 16, radius: 20) {
                        VStack(spacing: 12) {
                            FieldRow(label: "主机地址", text: $model.config.serverHost)
                            Divider().opacity(0.3)
                            PortRow(label: "语音识别 (WS)", value: $model.config.serverPort)
                            Divider().opacity(0.3)
                            PortRow(label: "本地 Q4 端口", value: $model.config.polishPort)
                            Divider().opacity(0.3)
                            PortRow(label: "云端 Flash 端口", value: $model.config.transcribePort)
                            Divider().opacity(0.3)
                            PortRow(label: "Mac 同步端口", value: $model.config.syncPort)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(NBTheme.canvas.ignoresSafeArea())
        .navigationTitle("高级连接设置")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            // 等主机、端口编辑完成后再检测，避免输入每个字符都重连。
            if model.config.connectionKey != model.lastProbedConnectionKey { model.probeServices() }
        }
    }
}

private struct NBGestureSettingsView: View {
    @ObservedObject var model: NBAppModel
    @State private var editingGesture: NBGestureKind?
    @State private var confirmReset = false

    private var canReset: Bool {
        NBGestureKind.allCases.contains {
            model.config.action(for: $0) != $0.defaultAction || !model.config.customText(for: $0).isEmpty
        }
    }

    var body: some View {
        let enabled = NBGestureKind.allCases.filter { model.config.action(for: $0) != .none }
        let disabled = NBGestureKind.allCases.filter { model.config.action(for: $0) == .none }
        List {
            if !enabled.isEmpty {
                Section {
                    ForEach(enabled) { gestureRow($0) }
                } header: {
                    Text("已启用")
                } footer: {
                    Text("在语音键盘上直接滑动或画出手势。")
                }
            }
            if !disabled.isEmpty {
                Section {
                    DisclosureGroup {
                        ForEach(disabled) { gestureRow($0) }
                    } label: {
                        LabeledContent("未启用", value: "\(disabled.count)")
                    }
                }
            }
            if canReset {
                Section {
                    Button("恢复默认手势") { confirmReset = true }
                        .confirmationDialog("恢复默认手势？", isPresented: $confirmReset, titleVisibility: .visible) {
                            Button("恢复默认手势", role: .destructive) { model.config.resetGestureBindings() }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("所有手势都会恢复默认动作，已保存的快捷文字也会删除。")
                        }
                }
            }
        }
        .listSectionSpacing(18)
        .navigationTitle("快捷手势")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingGesture) { gesture in
            NBGestureActionSheet(
                gesture: gesture,
                selected: model.config.action(for: gesture),
                initialCustomText: model.config.customText(for: gesture)
            ) { action, customText in
                // 编辑文字时键盘也可能改变布局。读取最新配置，动作与快捷文字一次保存。
                var config = NBConfig.load()
                config.setAction(action, for: gesture)
                if action == .customText { config.setCustomText(customText, for: gesture) }
                model.config = config
                editingGesture = nil
            }
            .presentationDragIndicator(.visible)
        }
    }

    private func actionTitle(for gesture: NBGestureKind) -> String {
        let action = model.config.action(for: gesture)
        if action == .none { return "选择动作" }
        guard action == .customText else { return action.title }
        let text = model.config.customText(for: gesture).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "未填写快捷文字" }
        let preview = text.count > 8 ? String(text.prefix(8)) + "…" : text
        return "「\(preview)」"
    }

    private func gestureRow(_ gesture: NBGestureKind) -> some View {
        Button {
            editingGesture = gesture
        } label: {
            LabeledContent {
                Text(actionTitle(for: gesture))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } label: {
                HStack(spacing: 10) {
                    Text(gesture.symbol)
                        .fontWeight(.medium)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    Text(gesture.title)
                }
                .foregroundStyle(.primary)
                .layoutPriority(1)
            }
            .frame(minHeight: 40)
        }
    }
}

private struct NBGestureActionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let gesture: NBGestureKind
    let selected: NBGestureAction
    let onSave: (NBGestureAction, String) -> Void
    @State private var customTextDraft: String
    @FocusState private var customFieldFocused: Bool

    init(gesture: NBGestureKind, selected: NBGestureAction, initialCustomText: String,
         onSave: @escaping (NBGestureAction, String) -> Void) {
        self.gesture = gesture
        self.selected = selected
        self.onSave = onSave
        _customTextDraft = State(initialValue: initialCustomText)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    actionButton(.none)
                    NavigationLink {
                        customTextEditor
                    } label: {
                        actionLabel(.customText)
                    }
                } header: {
                    Text(gesture.hint)
                }
                Section("选择动作") {
                    ForEach(NBGestureAction.allCases.filter { $0 != .none && $0 != .customText }) { action in
                        actionButton(action)
                    }
                }
            }
            .listSectionSpacing(18)
            .navigationTitle(gesture.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func actionButton(_ action: NBGestureAction) -> some View {
        Button {
            onSave(action, "")
        } label: {
            actionLabel(action)
        }
    }

    private func actionLabel(_ action: NBGestureAction) -> some View {
        HStack {
            Text(action == .none ? "关闭此手势" : action.title)
                .foregroundStyle(.primary)
            Spacer()
            if selected == action {
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityAddTraits(selected == action ? .isSelected : [])
    }

    private var customTextEditor: some View {
        Form {
            Section {
                TextField("输入常用回复、邮箱或地址", text: $customTextDraft, axis: .vertical)
                    .lineLimit(2...6)
                    .focused($customFieldFocused)
            } footer: {
                Text("在语音键盘上使用「\(gesture.title)」即可输入这段文字。")
            }
        }
        .navigationTitle("快捷文字")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { onSave(.customText, customTextDraft) }
                    .disabled(customTextDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear { customFieldFocused = true }
    }
}

private struct ProviderCard: View {
    let title: String
    let subtitle: String
    let icon: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(selected ? NBTheme.primaryInk : .secondary)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18))
                        .foregroundStyle(selected ? NBTheme.primaryInk : .secondary.opacity(0.28))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(NBTheme.primaryInk)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(NBTheme.surface)
                    .shadow(color: Color.black.opacity(selected ? 0.05 : 0.02), radius: 12, y: 4)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(selected ? NBTheme.activeBorder : NBTheme.hairline, lineWidth: selected ? 1.5 : 0.5)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct FieldRow: View {
    let label: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 12) {
            Text(label).font(.body)
            Spacer()
            TextField("", text: $text)
                .font(.subheadline.monospaced())
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(.secondary)
        }
    }
}

private struct PortRow: View {
    let label: String
    @Binding var value: Int

    var body: some View {
        HStack {
            Text(label).font(.subheadline)
            Spacer()
            TextField("", value: $value, format: .number)
                .font(.subheadline.monospacedDigit())
                .multilineTextAlignment(.trailing)
                .keyboardType(.numberPad)
                .foregroundStyle(.secondary)
        }
    }
}
