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

    /// 极细 Antigravity 光学流光色带（克制点缀，绝不污染正文可读性）
    static let antigravityRibbon = LinearGradient(
        colors: [
            Color(red: 0.26, green: 0.57, blue: 1.0),
            Color(red: 0.24, green: 0.76, blue: 0.96),
            Color(red: 0.23, green: 0.79, blue: 0.48),
            Color(red: 1.0, green: 0.81, blue: 0.16),
            Color(red: 1.0, green: 0.34, blue: 0.23)
        ],
        startPoint: .leading,
        endPoint: .trailing
    )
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

/// 极弱岩石盲压刻印品牌徽标（与桌面/App 图标几何基因一致：对称声波 + 中央 I-Beam 光标，无黑底不突兀）
private struct NBBrandMark: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let topShadow = dark ? Color.black.opacity(0.65) : Color.black.opacity(0.16)
        let bottomHighlight = dark ? Color.white.opacity(0.11) : Color.white.opacity(0.88)
        let glyphFill = dark ? Color.white.opacity(0.22) : Color.black.opacity(0.20)

        ZStack {
            // 1. 下方微弱受光反边（模拟光照从顶部打在岩石凹刻底缘）
            glyphShape
                .foregroundStyle(bottomHighlight)
                .offset(y: 0.75)

            // 2. 上方极细内暗影（模拟雕刻凹槽上沿阴影）
            glyphShape
                .foregroundStyle(topShadow)
                .offset(y: -0.5)

            // 3. 刻印主体（低对比度融入画布，克制不抢戏）
            glyphShape
                .foregroundStyle(glyphFill)
        }
        .frame(width: 34, height: 26)
        .accessibilityLabel("NB 输入法")
    }

    /// 与 App 图标一致的几何构图：两侧渐进声波 + 中央经典 I-Beam 光标
    private var glyphShape: some View {
        HStack(alignment: .center, spacing: 3.2) {
            Capsule().frame(width: 2.4, height: 7)
            Capsule().frame(width: 2.4, height: 13.5)

            // 中央经典 I-Beam 光标（上下极细短横衬线 + 竖杆）
            VStack(spacing: 0) {
                Capsule().frame(width: 7.2, height: 1.8)
                Rectangle().frame(width: 2.4, height: 15.4)
                Capsule().frame(width: 7.2, height: 1.8)
            }

            Capsule().frame(width: 2.4, height: 13.5)
            Capsule().frame(width: 2.4, height: 7)
        }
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

private struct NBFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > maxW && x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX && x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
        }
    }
}

// MARK: - 主状态管理

@MainActor
final class NBAppModel: ObservableObject {
    @Published var config: NBConfig = NBConfig.load() {
        didSet { config.save() }
    }
    @Published var hotwordsText: String = NBHotwordsStore.loadRaw()
    @Published var memoryText: String = NBMemoryStore.loadRaw()
    @Published var sceneRules: [NBSceneRule] = NBSceneRuleStore.load()
    @Published var missingToolLogs: [NBMissingToolLogItem] = NBMissingToolLogStore.load()
    @Published var openMissingToolsDeepLink: Bool = false
    @Published var aiAPIKey: String = NBAISecretStore.loadAPIKey()
    @Published var aiTestOK: Bool? = nil
    @Published var aiTestDetail: String = ""
    @Published var isTestingAI: Bool = false
    @Published var openAISettingsDeepLink: Bool = false
    @Published var history: [NBHistoryItem] = NBHistoryStore.load()
    @Published var suggestions: [NBMemorySuggestion] = []

    @Published var micGranted: Bool = false
    @Published var keyboardEnabled: Bool = false
    @Published var asrConnected: Bool = false
    @Published var asrLatencyMs: Int?
    @Published var polishOK: Bool?
    @Published var isProbing: Bool = false
    @Published var isSyncing: Bool = false
    @Published var syncToast: String = ""
    @Published var sandboxText: String = ""

    private let probeASR = NBASRClient()
    private var probeGeneration: Int = 0
    private var probeReleaseWork: DispatchWorkItem?
    private var alternateOK: Bool?
    private var probeStart: TimeInterval = 0
    private var openMs = -1

    var allReady: Bool {
        micGranted && keyboardEnabled && asrConnected && (polishOK == true)
    }

    init() {
        refreshLocalState()
    }

    func refreshLocalState() {
        micGranted = AVAudioApplication.shared.recordPermission == .granted
        let modes = UserDefaults.standard.object(forKey: "AppleKeyboards") as? [String] ?? []
        keyboardEnabled = modes.contains { $0.contains("io.clawling.nbime.keyboard") }
        history = NBHistoryStore.load()
        hotwordsText = NBHotwordsStore.loadRaw()
        memoryText = NBMemoryStore.loadRaw()
        sceneRules = NBSceneRuleStore.load()
        missingToolLogs = NBMissingToolLogStore.load()
        aiAPIKey = NBAISecretStore.loadAPIKey()
        config = NBConfig.load()
        refreshSuggestions()
    }

    func refreshSuggestions() {
        suggestions = NBLearningStore.pendingSuggestions(memoryText: memoryText, hotwordsText: hotwordsText)
    }

    func acceptSuggestion(_ suggestion: NBMemorySuggestion) {
        let entry = "- 常用写法：将「\(suggestion.wrong)」写为「\(suggestion.right)」"
        if !memoryText.contains(entry) {
            memoryText = memoryText.isEmpty || memoryText.hasSuffix("\n")
                ? memoryText + entry + "\n"
                : memoryText + "\n" + entry + "\n"
            saveMemory()
        }
        NBLearningStore.ignoreSuggestion(key: suggestion.key)
        refreshSuggestions()
        pushFeedbackToMac(extraMemoryLines: [entry])
        showToast("已加入个人记忆")
    }

    func ignoreSuggestion(_ suggestion: NBMemorySuggestion) {
        NBLearningStore.ignoreSuggestion(key: suggestion.key)
        refreshSuggestions()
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
            Task { @MainActor in self?.micGranted = granted }
        }
    }

    func openKeyboardSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    /// 退到后台或无需继续探测时，立即断开主 App 的探活连接和 SSH 隧道，避免后台耗电。
    func stopProbing() {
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
        if asrLatencyMs != nil && polishOK != nil && (!needAlternate || alternateOK != nil) {
            scheduleProbeRelease(for: gen, after: 1.0)
        }
    }

    func probeServices() {
        probeGeneration += 1
        let gen = probeGeneration
        let key = config.connectionKey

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
            self.polishOK = false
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
        // 最长保留 15 秒兜底释放，防止慢网或无响应时长期占用 SSH 隧道
        scheduleProbeRelease(for: gen, after: 15.0)
    }

    // Only service readiness and timestamps. Never write transcripts, addresses or credentials.
    private func recordProbe() {
        guard config.encryptedRemote else { return }
        var status: [String: Any] = [
            "timestamp": Date().timeIntervalSince1970, "ssh": config.usesSSH ? NBRemote.shared.detail : "未启用",
            "transport": config.usesGateway ? "wss" : "ssh",
            "asr": asrConnected, "ping": asrLatencyMs ?? -1, "polish": polishOK == true,
            "provider": config.polishProvider.rawValue, "alternate": alternateOK == true,
            "skin": config.activeSkin.rawValue
        ]
        if config.independentProfile == true {
            status["independent"] = true
            status["emptyLexicon"] = hotwordsText.isEmpty && memoryText.isEmpty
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

    func syncFromMac(silent: Bool = false) {
        guard config.independentProfile != true else {
            if !silent { showToast("此设备使用独立词库和记忆") }
            return
        }
        guard !config.encryptedRemote else {
            if !silent { showToast("请在可信局域网切换到直连后同步 Mac") }
            return
        }
        guard !isSyncing else { return }
        isSyncing = true
        let oldKey = config.connectionKey
        NBProfileSync.pullFromMac(config: config) { [weak self] result in
            guard let self else { return }
            self.isSyncing = false
            switch result {
            case .success(let res):
                self.config = res.updatedConfig
                if !res.hotwords.isEmpty { self.hotwordsText = res.hotwords }
                if !res.memory.isEmpty { self.memoryText = res.memory }
                if !silent {
                    let count = NBMemoryStore.sanitize(self.memoryText).count
                    self.showToast("已同步个人记忆（\(count) 字）")
                }
                if self.config.connectionKey != oldKey { self.probeServices() }
            case .failure(let err):
                if !silent { self.showToast("同步失败：\(err.localizedDescription)") }
            }
        }
    }

    private func showToast(_ msg: String) {
        syncToast = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
            if self?.syncToast == msg { self?.syncToast = "" }
        }
    }

    func saveHotwords() { NBHotwordsStore.saveRaw(hotwordsText) }

    func addHotwordLine(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        hotwordsText = hotwordsText.isEmpty || hotwordsText.hasSuffix("\n")
            ? hotwordsText + trimmed + "\n"
            : hotwordsText + "\n" + trimmed + "\n"
        saveHotwords()
    }

    func saveMemory() { NBMemoryStore.saveRaw(memoryText) }

    func saveAIAPIKey() {
        NBAISecretStore.saveAPIKey(aiAPIKey)
    }

    func testAIConnection() {
        saveAIAPIKey()
        isTestingAI = true
        aiTestOK = nil
        aiTestDetail = "正在检测…"
        NBAIClient.shared.testConnection(config: config) { [weak self] ok, detail, ms in
            guard let self else { return }
            self.isTestingAI = false
            self.aiTestOK = ok
            if let ms {
                self.aiTestDetail = "\(detail) · \(ms)ms"
            } else {
                self.aiTestDetail = detail
            }
        }
    }

    func saveSceneRule(_ rule: NBSceneRule) {
        if sceneRules.contains(where: { $0.id == rule.id }) {
            NBSceneRuleStore.update(rule)
        } else {
            var next = NBSceneRuleStore.load()
            next.insert(rule, at: 0)
            NBSceneRuleStore.save(next)
        }
        sceneRules = NBSceneRuleStore.load()
    }

    func toggleSceneRule(_ rule: NBSceneRule) {
        var updated = rule
        updated.enabled.toggle()
        NBSceneRuleStore.update(updated)
        sceneRules = NBSceneRuleStore.load()
    }

    func deleteSceneRule(id: UUID) {
        NBSceneRuleStore.delete(id: id)
        sceneRules = NBSceneRuleStore.load()
    }

    func clearMissingToolLogs() {
        NBMissingToolLogStore.clear()
        missingToolLogs = []
    }

    func clearHistory() {
        NBHistoryStore.clear()
        history = []
    }
}

// MARK: - 根视图

private enum NBRootTab: Hashable {
    case workspace
    case memory
    case settings
}

struct NBRootView: View {
    @StateObject private var model = NBAppModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: NBRootTab = .workspace

    var body: some View {
        TabView(selection: $selectedTab) {
            WorkspaceTab(model: model)
                .tag(NBRootTab.workspace)
                .tabItem { Label("首页", systemImage: "waveform") }

            MemoryTab(model: model)
                .tag(NBRootTab.memory)
                .tabItem { Label("记忆", systemImage: "sparkles.rectangle.stack") }

            SettingsTab(model: model)
                .tag(NBRootTab.settings)
                .tabItem { Label("设置", systemImage: "slider.horizontal.3") }
        }
        .tint(NBTheme.primaryInk)
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "nbime" else { return }
            let target = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
            switch target {
            case "missing-tools":
                selectedTab = .workspace
                model.openMissingToolsDeepLink = true
            case "ai-settings", "ai":
                selectedTab = .settings
                model.openAISettingsDeepLink = true
            case "settings", "config":
                selectedTab = .settings
            case "memory", "hotwords":
                selectedTab = .memory
            default:
                selectedTab = .workspace
            }
        }
        .onAppear {
            model.refreshLocalState()
            if ProcessInfo.processInfo.arguments.contains("--rose-dragon") {
                model.config.keyboardSkin = .jellyDragon
            }
            model.probeServices()
            model.pushFeedbackToMac()
            model.syncFromMac(silent: true)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.refreshLocalState()
                model.pushFeedbackToMac()
                if !model.isProbing && (!model.asrConnected || model.polishOK != true) { model.probeServices() }
            } else if phase == .background {
                model.stopProbing()
            }
        }
    }
}

// MARK: - 1. 首页（情绪价值输入看板 + 主角级试用输入舞台 + 二级听写日志）

private struct WorkspaceTab: View {
    @ObservedObject var model: NBAppModel
    @State private var showDiagnostics = false
    @State private var copiedSandbox = false
    @FocusState private var sandboxFocused: Bool

    private var stats: (todayChars: Int, totalChars: Int, avgTotalMs: Int?) {
        NBHistoryStore.stats(from: model.history)
    }

    private func formatMs(_ ms: Int?) -> String {
        guard let ms else { return "--" }
        return "\(ms)ms"
    }

    /// 估算相对手机手打（~45 字/分钟）节省的输入时间，给用户直观的情绪价值
    private func savedTimeText(chars: Int) -> String {
        guard chars > 0 else { return "0 分钟" }
        let minutes = Double(chars) / 45.0 * 0.72
        if minutes < 1.0 {
            let secs = max(3, Int((minutes * 60).rounded()))
            return "\(secs) 秒"
        }
        if minutes < 60 {
            return String(format: "%.1f 分钟", minutes)
        }
        return String(format: "%.1f 小时", minutes / 60.0)
    }

    private var emotionalSubtitle: String {
        if stats.todayChars > 0 {
            let saved = savedTimeText(chars: stats.todayChars)
            if let ms = stats.avgTotalMs, ms > 0 {
                return "今天已省下约 \(saved) · 平均 \(ms)ms 上屏"
            }
            return "今天已为你省下约 \(saved)"
        }
        if stats.totalChars > 0 {
            return "累计已说 \(stats.totalChars) 字 · 随时开口记录灵感"
        }
        return "随时开口，让思绪先于指尖落地"
    }

    private struct DayPoint: Identifiable {
        let id: Int
        let label: String
        let chars: Int
        let isToday: Bool
    }

    private var last7Days: [DayPoint] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let weekdaySymbols = ["日", "一", "二", "三", "四", "五", "六"]
        return (0..<7).map { offset in
            let delta = offset - 6
            let day = cal.date(byAdding: .day, value: delta, to: today) ?? today
            let nextDay = cal.date(byAdding: .day, value: 1, to: day) ?? day
            let chars = model.history
                .filter { $0.date >= day && $0.date < nextDay }
                .reduce(0) { $0 + $1.charCount }
            let wd = cal.component(.weekday, from: day)
            let label = delta == 0 ? "今" : weekdaySymbols[(wd - 1) % 7]
            return DayPoint(id: offset, label: label, chars: chars, isToday: delta == 0)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // 1. 极简顶部栏：纯图形精工 Logo + 右侧状态与同步
                    HStack(alignment: .center, spacing: 10) {
                        NBBrandMark()
                        Spacer()

                        Button {
                            showDiagnostics = true
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(model.asrConnected && model.polishOK == true ? NBTheme.mint : NBTheme.amber)
                                    .frame(width: 7, height: 7)
                                Text(statusLabel)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(NBTheme.primaryInk)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(Capsule().fill(NBTheme.surface))
                            .overlay(Capsule().strokeBorder(NBTheme.hairline, lineWidth: 0.5))
                        }

                        Button {
                            model.syncFromMac(silent: false)
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(NBTheme.primaryInk)
                                .frame(width: 32, height: 32)
                                .background(Circle().fill(NBTheme.surface))
                                .overlay(Circle().strokeBorder(NBTheme.hairline, lineWidth: 0.5))
                        }
                        .disabled(model.isSyncing)
                    }
                    .padding(.top, 8)

                    if !model.syncToast.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(NBTheme.mint)
                            Text(model.syncToast)
                                .font(.footnote.weight(.medium))
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(NBTheme.surface))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(NBTheme.hairline, lineWidth: 0.5))
                    }

                    // 2. 情绪价值输入看板：今日大数字 + 省时文案 + 近 7 日七彩节律足迹 + 核心指标
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 16) {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("今日语音输入")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                                        Text("\(stats.todayChars)")
                                            .font(.system(size: 42, weight: .bold, design: .rounded))
                                            .monospacedDigit()
                                            .tracking(-1.2)
                                        Text("字")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(emotionalSubtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(model.config.polishProvider.shortTag)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(NBTheme.surfaceSubtle))
                            }

                            // 近 7 日声音足迹柱状图（每天使用不同的克制纯色，结构清晰、无彩虹堆砌）
                            let days = last7Days
                            let peak = max(1, days.map(\.chars).max() ?? 1)
                            let dayColors: [Color] = [
                                Color(red: 0.28, green: 0.56, blue: 0.96), // 蓝
                                Color(red: 0.20, green: 0.72, blue: 0.86), // 青
                                Color(red: 0.22, green: 0.76, blue: 0.52), // 绿
                                Color(red: 0.96, green: 0.72, blue: 0.18), // 琥珀
                                Color(red: 0.98, green: 0.46, blue: 0.30), // 珊瑚
                                Color(red: 0.88, green: 0.40, blue: 0.68), // 莓粉
                                Color(red: 0.54, green: 0.44, blue: 0.94)  // 靛紫
                            ]
                            HStack(alignment: .bottom, spacing: 10) {
                                ForEach(days) { day in
                                    VStack(spacing: 6) {
                                        GeometryReader { geo in
                                            let ratio = day.chars > 0 ? max(0.18, CGFloat(day.chars) / CGFloat(peak)) : 0.12
                                            let barH = max(5, geo.size.height * ratio)
                                            let barColor = dayColors[day.id % dayColors.count]
                                            VStack {
                                                Spacer(minLength: 0)
                                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                    .fill(day.chars > 0 ? barColor.opacity(day.isToday ? 0.92 : 0.68) : NBTheme.surfaceSubtle)
                                                    .frame(height: barH)
                                            }
                                        }
                                        .frame(height: 38)

                                        Text(day.label)
                                            .font(.system(size: 10, weight: day.isToday ? .semibold : .regular))
                                            .foregroundStyle(day.isToday ? NBTheme.primaryInk : .secondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                            }
                            .padding(.top, 2)

                            Divider().opacity(0.32)

                            // 严格左对齐 3 等分指标条
                            HStack(alignment: .top, spacing: 0) {
                                MetricColumn(title: "累计字数", value: "\(stats.totalChars)")
                                MetricColumn(title: "平均耗时", value: formatMs(stats.avgTotalMs))
                                MetricColumn(title: "累计省时", value: savedTimeText(chars: stats.totalChars))
                            }
                        }
                        .padding(20)
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(NBTheme.surface)
                            .shadow(color: Color.black.opacity(0.035), radius: 12, x: 0, y: 4)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(NBTheme.hairline, lineWidth: 0.5)
                    )

                    // 激活引导（仅未完成时显示）
                    if !model.micGranted || !model.keyboardEnabled {
                        NBCard(padding: 18, radius: 20) {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("完成激活")
                                    .font(.subheadline.weight(.semibold))
                                if !model.micGranted {
                                    HStack(alignment: .center, spacing: 12) {
                                        Text("允许麦克风权限以在键盘内直录")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Button("去授权") { model.requestMicPermission() }
                                            .font(.caption.weight(.semibold))
                                            .frame(width: 76, height: 30)
                                            .background(Capsule().fill(NBTheme.primaryButtonBg))
                                            .foregroundStyle(NBTheme.primaryButtonFg)
                                    }
                                }
                                if !model.micGranted && !model.keyboardEnabled {
                                    Divider().opacity(0.3)
                                }
                                if !model.keyboardEnabled {
                                    HStack(alignment: .center, spacing: 12) {
                                        Text("启用 NB 键盘并打开允许完全访问")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Button("去开启") { model.openKeyboardSettings() }
                                            .font(.caption.weight(.semibold))
                                            .frame(width: 76, height: 30)
                                            .background(Capsule().fill(NBTheme.surfaceSubtle))
                                            .foregroundStyle(NBTheme.primaryInk)
                                    }
                                }
                            }
                        }
                    }

                    // 3. 首页视觉主角：宽敞通透的「随手试说」输入舞台
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .center, spacing: 10) {
                            Text("随手试说")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if !model.sandboxText.isEmpty {
                                Button {
                                    UIPasteboard.general.string = model.sandboxText
                                    copiedSandbox = true
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                                        copiedSandbox = false
                                    }
                                } label: {
                                    Text(copiedSandbox ? "已复制" : "复制")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(copiedSandbox ? NBTheme.mint : .secondary)
                                }
                                Button("清空") {
                                    model.sandboxText = ""
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            }
                            if sandboxFocused {
                                Button("完成") {
                                    sandboxFocused = false
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NBTheme.primaryInk)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 16)
                        .padding(.bottom, 8)

                        ZStack(alignment: .topLeading) {
                            if model.sandboxText.isEmpty {
                                Text("点这里试说，或按住右下角「✦ AI」改写与提问…")
                                    .font(.body)
                                    .foregroundStyle(.tertiary)
                                    .lineSpacing(5)
                                    .padding(.horizontal, 18)
                                    .padding(.top, 8)
                                    .allowsHitTesting(false)
                            }
                            TextEditor(text: $model.sandboxText)
                                .font(.body)
                                .lineSpacing(4)
                                .scrollContentBackground(.hidden)
                                .background(Color.clear)
                                .padding(.horizontal, 13)
                                .frame(minHeight: 156, maxHeight: 240)
                                .focused($sandboxFocused)
                        }

                        Divider().opacity(0.28)
                            .padding(.horizontal, 18)

                        HStack(spacing: 14) {
                            GestureHintPill(symbol: "←", title: "全删")
                            GestureHintPill(symbol: "→", title: "撤销")
                            GestureHintPill(symbol: "↵", title: "换行")
                            Spacer()
                            if !model.sandboxText.isEmpty {
                                Text("\(model.sandboxText.count) 字")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(NBTheme.surface)
                            .shadow(color: Color.black.opacity(sandboxFocused ? 0.05 : 0.035), radius: 12, x: 0, y: 4)
                    )
                    .overlay(
                        NBIntelligenceGlowBorder(cornerRadius: 22, isActive: sandboxFocused)
                    )
                    .padding(.top, 4)
                    .id("sandboxCard")

                    // 4. 听写日志与缺失工具日志收拢为安静整洁的原生分组卡
                    NBCard(padding: 0, radius: 22) {
                        VStack(spacing: 0) {
                            NavigationLink {
                                NBHistoryDetailView(model: model)
                            } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(NBTheme.primaryInk)
                                        .frame(width: 34, height: 34)
                                        .background(Circle().fill(NBTheme.surfaceSubtle))

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("听写记录")
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(NBTheme.primaryInk)
                                        if let latest = model.history.first {
                                            Text(latest.final)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer(minLength: 8)

                                    if !model.history.isEmpty {
                                        Text("\(model.history.count)")
                                            .font(.subheadline.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 15)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Divider().opacity(0.24).padding(.leading, 66)

                            NavigationLink {
                                NBMissingToolsLogView(model: model)
                            } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: "wrench.and.screwdriver")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(NBTheme.primaryInk)
                                        .frame(width: 34, height: 34)
                                        .background(Circle().fill(NBTheme.surfaceSubtle))

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("AI 未处理日志")
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(NBTheme.primaryInk)
                                        if let latest = model.missingToolLogs.first {
                                            Text(latest.isUnsupportedTask ? "最近：无法处理的任务" : "最近缺「\(latest.toolTitle)」")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer(minLength: 8)

                                    if !model.missingToolLogs.isEmpty {
                                        Text("\(model.missingToolLogs.count)")
                                            .font(.subheadline.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 15)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // 聚焦时预留底部滚动行程，确保试说卡片 100% 丝滑顶到键盘上方
                    Color.clear
                        .frame(height: sandboxFocused ? 200 : 8)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: sandboxFocused) { _, focused in
                guard focused else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                        scrollProxy.scrollTo("sandboxCard", anchor: .top)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.90)) {
                        scrollProxy.scrollTo("sandboxCard", anchor: .top)
                    }
                }
            }
            }
            .background(NBTheme.canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showDiagnostics) {
                DiagnosticsSheet(model: model)
                    .presentationDetents([.medium])
            }
            .navigationDestination(isPresented: $model.openMissingToolsDeepLink) {
                NBMissingToolsLogView(model: model)
            }
        }
    }

    private var statusLabel: String {
        if model.asrConnected && model.polishOK == true {
            return model.asrLatencyMs.map { "在线 \($0)ms" } ?? "在线"
        }
        if model.isProbing { return "检测中" }
        return "查看状态"
    }
}

private struct MetricColumn: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct GestureHintPill: View {
    let symbol: String
    let title: String

    var body: some View {
        HStack(spacing: 4) {
            Text(symbol)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }
}

/// Apple Intelligence 风格流动七彩边缘光效（仅在聚焦时缓缓流转，失焦时恢复极简细边）
private struct NBIntelligenceGlowBorder: View {
    let cornerRadius: CGFloat
    let isActive: Bool
    @State private var angle: Double = 0

    private var spectrum: AngularGradient {
        AngularGradient(
            gradient: Gradient(colors: [
                Color(red: 0.26, green: 0.57, blue: 1.00), // 蓝
                Color(red: 0.24, green: 0.78, blue: 0.94), // 青
                Color(red: 0.23, green: 0.79, blue: 0.48), // 绿
                Color(red: 1.00, green: 0.81, blue: 0.16), // 暖黄
                Color(red: 1.00, green: 0.38, blue: 0.28), // 珊瑚
                Color(red: 0.66, green: 0.46, blue: 1.00), // 紫
                Color(red: 0.26, green: 0.57, blue: 1.00)  // 首尾无缝闭合
            ]),
            center: .center,
            angle: .degrees(angle)
        )
    }

    var body: some View {
        ZStack {
            // 非聚焦时的极简发丝描边
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(NBTheme.hairline, lineWidth: 0.5)
                .opacity(isActive ? 0 : 1)

            // 聚焦时柔和外溢微光
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(spectrum, lineWidth: 3.5)
                .blur(radius: 6)
                .opacity(isActive ? 0.42 : 0)

            // 聚焦时清晰细腻的流光边缘
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(spectrum, lineWidth: 1.6)
                .opacity(isActive ? 0.92 : 0)
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.28), value: isActive)
        .onAppear {
            if isActive { startRotation() }
        }
        .onChange(of: isActive) { _, active in
            if active {
                startRotation()
            } else {
                withAnimation(.linear(duration: 0.2)) {
                    angle = 0
                }
            }
        }
    }

    private func startRotation() {
        angle = 0
        withAnimation(.linear(duration: 4.5).repeatForever(autoreverses: false)) {
            angle = 360
        }
    }
}

/// 二级页面：Agent 缺失工具需求日志（频次排行 + 触发明细 + 一键导出 Markdown 清单）
private struct NBMissingToolsLogView: View {
    @ObservedObject var model: NBAppModel
    @State private var copiedExport = false

    private var summaries: [NBMissingToolSummary] {
        NBMissingToolLogStore.summarize(model.missingToolLogs)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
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
                            Text("暂无未处理记录")
                                .font(.subheadline.weight(.medium))
                            Text("当向 AI 提出需要实时汇率、设闹钟、查天气等未接入工具，或当前无法处理的任务类型时，AI 会拒绝编造并自动记到这里。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        NBSectionHeader(title: "类型频次排行")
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
                        NBSectionHeader(title: "触发明细")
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
                        model.clearMissingToolLogs()
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            model.missingToolLogs = NBMissingToolLogStore.load()
        }
    }
}

/// 二级页面：完整听写与改稿日志（精密等宽耗时 + 一键复制 + 清空）
private struct NBHistoryDetailView: View {
    @ObservedObject var model: NBAppModel
    @State private var copiedId: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if model.history.isEmpty {
                    NBCard(padding: 28, radius: 20) {
                        VStack(spacing: 10) {
                            Image(systemName: "text.alignleft")
                                .font(.title3)
                                .foregroundStyle(.tertiary)
                            Text("暂无听写日志")
                                .font(.subheadline.weight(.medium))
                            Text("使用 NB 键盘说话或改稿后，这里将记录每轮正文与毫秒耗时")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    NBCard(padding: 0, radius: 20) {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(model.history.enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 {
                                    Divider()
                                        .opacity(0.32)
                                        .padding(.leading, 16)
                                }
                                LogEntryRow(item: item, isCopied: copiedId == item.id) {
                                    UIPasteboard.general.string = item.final
                                    copiedId = item.id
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
        .navigationTitle("听写日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !model.history.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空") {
                        model.clearHistory()
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct DiagnosticsSheet: View {
    @ObservedObject var model: NBAppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                NBCard(padding: 18, radius: 18) {
                    VStack(spacing: 14) {
                        DiagRow(title: "麦克风权限", ok: model.micGranted, detail: model.micGranted ? "已授权" : "未授权")
                        Divider().opacity(0.3)
                        DiagRow(title: "NB 系统键盘", ok: model.keyboardEnabled, detail: model.keyboardEnabled ? "已启用" : "未启用")
                        Divider().opacity(0.3)
                        DiagRow(
                            title: "语音识别 (WS)",
                            ok: model.asrConnected,
                            detail: model.asrConnected ? (model.asrLatencyMs.map { "在线 · \($0)ms" } ?? "在线") : (model.isProbing ? "检测中…" : "未连接")
                        )
                        Divider().opacity(0.3)
                        DiagRow(
                            title: "润色（\(model.config.polishProvider.title)）",
                            ok: model.polishOK == true,
                            detail: model.polishOK == true ? "就绪" : (model.polishOK == nil ? "检测中…" : "未连接")
                        )
                    }
                }

                Button {
                    model.probeServices()
                } label: {
                    Text(model.isProbing ? "正在检测…" : "重新检测连接")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(NBTheme.primaryButtonBg))
                        .foregroundStyle(NBTheme.primaryButtonFg)
                }
                .disabled(model.isProbing)

                Spacer()
            }
            .padding(20)
            .background(NBTheme.canvas.ignoresSafeArea())
            .navigationTitle("连接与权限状态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

private struct DiagRow: View {
    let title: String
    let ok: Bool
    let detail: String

    var body: some View {
        HStack {
            Circle().fill(ok ? NBTheme.mint : NBTheme.amber).frame(width: 8, height: 8)
            Text(title).font(.subheadline.weight(.medium))
            Spacer()
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct LogEntryRow: View {
    let item: NBHistoryItem
    let isCopied: Bool
    let onCopy: () -> Void

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private var timingLine: String {
        if let tail = item.tailMs, let total = item.totalMs {
            return "松手至定稿 \(tail + total) ms"
        }
        if let total = item.totalMs {
            return "\(total)ms"
        }
        if let asr = item.asrMs {
            return "\(asr + (item.polishMs ?? 0))ms"
        }
        return ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 第一行：精密等宽时间轴与耗时指标
            HStack(alignment: .center, spacing: 8) {
                Text(Self.timeFormatter.string(from: item.date))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.tertiary)

                Text(item.providerTag)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)

                if !timingLine.isEmpty {
                    Text(timingLine)
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button(action: onCopy) {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isCopied ? NBTheme.mint : Color.secondary.opacity(0.6))
                }
                .buttonStyle(.plain)
            }

            if let asr = item.asrMs, let polish = item.polishMs {
                let tail = item.tailMs.map { "收尾 \($0) · " } ?? ""
                let detail = item.serverMs.map { "（服务端 \($0)）" } ?? ""
                let action = item.providerTag == "改稿" ? "改稿" : "润色"
                Text("\(tail)识别 \(asr)\(detail) · \(action) \(polish) ms")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let transfer = item.transfer {
                let size = ByteCountFormatter.string(fromByteCount: Int64(transfer.bytes), countStyle: .decimal)
                let recovery = transfer.recoveries > 0 ? " · 重连 \(transfer.recoveries) 次" : ""
                Text("\(transfer.transport) · 语音上行约 \(size)\(recovery)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 第二行：干净最终正文
            Text(item.final)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            // 第三行（仅润色有改写时）：极淡无框副注，绝不套评论框
            if item.wasPolished {
                Text("原 · \(item.raw)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }
}

// MARK: - 2. 记忆页（对齐桌面端 0.4.0：纯个人记忆两卡结构，无手动热词规则）

private struct MemoryTab: View {
    @ObservedObject var model: NBAppModel
    @State private var isEditing = false
    @State private var editingRule: NBSceneRule?
    @State private var showingNewRule = false

    private var sanitizedText: String { NBMemoryStore.sanitize(model.memoryText) }
    private var charCount: Int { sanitizedText.count }

    private static let syncFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack {
                        Text("记忆")
                            .font(.system(size: 28, weight: .bold))
                            .tracking(-0.5)
                        Spacer()
                        Button(isEditing ? "完成" : "编辑") {
                            if isEditing { model.saveMemory() }
                            isEditing.toggle()
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 13)
                        .frame(height: 32)
                        .background(Capsule().fill(isEditing ? NBTheme.primaryButtonBg : NBTheme.surface))
                        .foregroundStyle(isEditing ? NBTheme.primaryButtonFg : NBTheme.primaryInk)
                        .overlay(Capsule().strokeBorder(NBTheme.hairline, lineWidth: isEditing ? 0 : 0.5))
                    }
                    .padding(.top, 8)

                    // 改稿自学习建议卡（仅在有新发现时克制浮现，一键采纳写入 memory.md 并回传 Mac）
                    if !model.suggestions.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            NBSectionHeader(title: "从最近改稿中发现")
                            NBCard(padding: 0, radius: 20) {
                                VStack(spacing: 0) {
                                    ForEach(Array(model.suggestions.enumerated()), id: \.element.id) { idx, item in
                                        if idx > 0 {
                                            Divider().opacity(0.28).padding(.leading, 16)
                                        }
                                        HStack(spacing: 10) {
                                            HStack(spacing: 6) {
                                                Text(item.wrong)
                                                    .font(.subheadline)
                                                    .foregroundStyle(.secondary)
                                                    .strikethrough(true, color: .secondary.opacity(0.5))
                                                Image(systemName: "arrow.right")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(.tertiary)
                                                Text(item.right)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(NBTheme.primaryInk)
                                            }
                                            .lineLimit(1)

                                            Spacer(minLength: 6)

                                            Button("忽略") {
                                                withAnimation(.easeOut(duration: 0.2)) {
                                                    model.ignoreSuggestion(item)
                                                }
                                            }
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)

                                            Button("采纳") {
                                                withAnimation(.easeOut(duration: 0.2)) {
                                                    model.acceptSuggestion(item)
                                                }
                                            }
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 11)
                                            .frame(height: 28)
                                            .background(Capsule().fill(NBTheme.primaryButtonBg))
                                            .foregroundStyle(NBTheme.primaryButtonFg)
                                        }
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 12)
                                    }
                                }
                            }
                        }
                    }

                    // 输入习惯（自然语言展示，点进去可按住说话让 AI 直接调整策略）
                    VStack(alignment: .leading, spacing: 12) {
                        NBSectionHeader(title: "输入习惯", trailing: "新增") {
                            showingNewRule = true
                        }
                        if model.sceneRules.isEmpty {
                            Button {
                                showingNewRule = true
                            } label: {
                                NBCard(padding: 20, radius: 22) {
                                    HStack(spacing: 14) {
                                        Image(systemName: "sparkles")
                                            .font(.system(size: 18, weight: .semibold))
                                            .foregroundStyle(Color(red: 0.44, green: 0.36, blue: 0.96))
                                            .frame(width: 40, height: 40)
                                            .background(Circle().fill(Color(red: 0.44, green: 0.36, blue: 0.96).opacity(0.11)))
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("教输入法记住你的格式")
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(NBTheme.primaryInk)
                                            Text("按住说一句话，AI 自动生成策略")
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        } else {
                            NBCard(padding: 0, radius: 22) {
                                VStack(spacing: 0) {
                                    ForEach(Array(model.sceneRules.enumerated()), id: \.element.id) { idx, rule in
                                        if idx > 0 {
                                            Divider().opacity(0.24).padding(.leading, 18)
                                        }
                                        VStack(alignment: .leading, spacing: 10) {
                                            HStack(alignment: .center, spacing: 10) {
                                                Button {
                                                    editingRule = rule
                                                } label: {
                                                    HStack(spacing: 8) {
                                                        Image(systemName: "sparkles")
                                                            .font(.system(size: 13, weight: .semibold))
                                                            .foregroundStyle(rule.enabled ? Color(red: 0.44, green: 0.36, blue: 0.96) : .secondary)
                                                        Text(rule.name)
                                                            .font(.body.weight(.semibold))
                                                            .foregroundStyle(NBTheme.primaryInk)
                                                    }
                                                }
                                                .buttonStyle(.plain)

                                                Spacer()

                                                Toggle("", isOn: Binding(
                                                    get: { rule.enabled },
                                                    set: { _ in model.toggleSceneRule(rule) }
                                                ))
                                                .labelsHidden()
                                                .tint(Color(red: 0.44, green: 0.36, blue: 0.96))
                                            }

                                            Button {
                                                editingRule = rule
                                            } label: {
                                                VStack(alignment: .leading, spacing: 8) {
                                                    if !rule.cleanTrigger.isEmpty {
                                                        Text("\(rule.cleanTrigger) →")
                                                            .font(.subheadline)
                                                            .foregroundStyle(.secondary)
                                                            .lineLimit(1)
                                                    }
                                                    let preview = rule.exampleOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                                                    if !preview.isEmpty {
                                                        Text(preview)
                                                            .font(.subheadline.weight(.medium))
                                                            .foregroundStyle(NBTheme.primaryInk)
                                                            .lineLimit(2)
                                                            .padding(.horizontal, 12)
                                                            .padding(.vertical, 9)
                                                            .frame(maxWidth: .infinity, alignment: .leading)
                                                            .background(
                                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                                    .fill(NBTheme.surfaceSubtle)
                                                            )
                                                    }
                                                }
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(.horizontal, 18)
                                        .padding(.vertical, 16)
                                    }
                                }
                            }
                        }
                    }

                    // 上卡：当前记忆（透明只读展示 / 点击编辑热生效）
                    NBCard(padding: 18, radius: 20) {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("当前记忆")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text("\(charCount) / \(NBMemoryStore.maxChars) 字")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }

                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(NBTheme.surfaceSubtle)
                                    Capsule()
                                        .fill(NBTheme.primaryInk)
                                        .frame(width: geo.size.width * min(1, CGFloat(charCount) / CGFloat(NBMemoryStore.maxChars)))
                                }
                            }
                            .frame(height: 4)

                            if isEditing {
                                TextEditor(text: $model.memoryText)
                                    .font(.subheadline)
                                    .frame(minHeight: 260)
                                    .scrollContentBackground(.hidden)
                                    .onChange(of: model.memoryText) { _, _ in model.saveMemory() }
                            } else if sanitizedText.isEmpty {
                                Text("暂无个人记忆，点下方「同步最新记忆」从 Mac 拉取。")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .padding(.vertical, 12)
                            } else {
                                Text(sanitizedText)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineSpacing(5)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }

                    // 下卡：与桌面端 Agent 同步
                    NBCard(padding: 18, radius: 20) {
                        HStack(alignment: .center, spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("与 Mac 同步记忆")
                                    .font(.subheadline.weight(.semibold))
                                Text(syncSubtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                model.syncFromMac(silent: false)
                            } label: {
                                Text(model.isSyncing ? "同步中" : "同步")
                                    .font(.caption.weight(.semibold))
                                    .frame(width: 68, height: 32)
                                    .background(Capsule().fill(NBTheme.primaryButtonBg))
                                    .foregroundStyle(NBTheme.primaryButtonFg)
                            }
                            .disabled(model.isSyncing)
                        }
                    }

                    Text("个人记忆由桌面端 Agent 定期迭代，同步到本机后下次听写立即生效。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(NBTheme.canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $editingRule) { rule in
                NBHabitStrategySheet(
                    rule: rule,
                    config: model.config,
                    onSave: { updated in
                        model.saveSceneRule(updated)
                        editingRule = nil
                    },
                    onDelete: {
                        model.deleteSceneRule(id: rule.id)
                        editingRule = nil
                    }
                )
            }
            .sheet(isPresented: $showingNewRule) {
                NBHabitStrategySheet(
                    rule: nil,
                    config: model.config,
                    onSave: { created in
                        model.saveSceneRule(created)
                        showingNewRule = false
                    },
                    onDelete: nil
                )
            }
        }
    }

    private var syncSubtitle: String {
        if let dt = model.config.lastSyncedAt {
            return "上次同步：\(Self.syncFormatter.string(from: dt))"
        }
        return "从桌面端拉取最新 memory.md"
    }
}

// MARK: - 3. 设置页（原生移动空气感 + 减法去噪 + 大触控区）

private struct SettingsTab: View {
    @ObservedObject var model: NBAppModel

    private var aiSummaryDetail: String {
        switch NBAIClient.resolveRoute(config: model.config) {
        case .direct(_, _, let modelName):
            return modelName == "deepseek-flash" ? "V4 Flash" : modelName
        case .serverProxy:
            return "内置 V4 Flash"
        case .unconfigured:
            return "未配置"
        }
    }

    private var cloudCardSubtitle: String {
        switch NBAIClient.resolveRoute(config: model.config) {
        case .direct(_, _, let modelName):
            return modelName
        case .serverProxy:
            return "内置 V4 Flash"
        case .unconfigured:
            return "待配置"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("设置")
                        .font(.system(size: 30, weight: .bold))
                        .tracking(-0.6)
                        .padding(.top, 10)

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("润色模式")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 4)
                            Spacer()
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(model.polishOK == true ? NBTheme.mint : (model.polishOK == false ? NBTheme.amber : .gray))
                                    .frame(width: 7, height: 7)
                                Text(model.polishOK == true ? "就绪" : (model.polishOK == false ? "未连接" : "检测中"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        HStack(spacing: 12) {
                            ProviderCard(
                                title: "本地离线",
                                subtitle: "显卡机推理",
                                icon: "cpu",
                                selected: model.config.polishProvider == .local
                            ) {
                                model.config.polishProvider = .local
                                model.probeServices()
                            }

                            ProviderCard(
                                title: "云端智能",
                                subtitle: cloudCardSubtitle,
                                icon: "sparkles",
                                selected: model.config.polishProvider == .flash
                            ) {
                                model.config.polishProvider = .flash
                                model.probeServices()
                            }
                        }
                    }

                    // 第一组：常用体验
                    NBCard(padding: 0, radius: 22) {
                        VStack(spacing: 0) {
                            NavigationLink {
                                NBAISettingsView(model: model)
                            } label: {
                                SettingsNavRow(
                                    icon: "sparkles",
                                    title: "云端模型",
                                    detail: aiSummaryDetail
                                )
                            }
                            .buttonStyle(.plain)

                            Divider().opacity(0.24).padding(.leading, 66)

                            NavigationLink {
                                NBSkinCenterView(model: model)
                            } label: {
                                SettingsNavRow(
                                    icon: "paintpalette",
                                    title: "键盘外观",
                                    detail: model.config.activeSkin == .default
                                        ? (model.config.activeDefaultSkinStyle.matchedPreset?.title ?? "自定义")
                                        : model.config.activeSkin.shortName
                                )
                            }
                            .buttonStyle(.plain)

                            Divider().opacity(0.24).padding(.leading, 66)

                            NavigationLink {
                                NBGestureSettingsView(model: model)
                            } label: {
                                SettingsNavRow(
                                    icon: "hand.draw",
                                    title: "快捷手势",
                                    detail: "\(model.config.enabledGestureCount) 项"
                                )
                            }
                            .buttonStyle(.plain)

                            Divider().opacity(0.24).padding(.leading, 66)

                            NavigationLink {
                                NBTypingKeyboardSettingsView(model: model)
                            } label: {
                                SettingsNavRow(
                                    icon: "keyboard",
                                    title: "打字键盘",
                                    detail: model.config.activeTypingLayout.shortLabel
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // 第二组：细节与连接
                    NBCard(padding: 0, radius: 22) {
                        VStack(spacing: 0) {
                            NavigationLink {
                                NBInputExperienceSettingsView(model: model)
                            } label: {
                                SettingsNavRow(
                                    icon: "slider.horizontal.3",
                                    title: "润色与反馈",
                                    detail: model.config.polishClean.title
                                )
                            }
                            .buttonStyle(.plain)

                            Divider().opacity(0.24).padding(.leading, 66)

                            NavigationLink {
                                NBServerSettingsView(model: model)
                            } label: {
                                SettingsNavRow(
                                    icon: "network",
                                    title: "服务连接",
                                    detail: model.config.usesGateway ? "加密远程" : (model.config.usesSSH ? "加密远程" : model.config.serverHost)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(NBTheme.canvas.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $model.openAISettingsDeepLink) {
                NBAISettingsView(model: model)
            }
        }
    }
}

/// 二级配置页：云端模型（二选一直觉卡：默认内置 V4 Flash 零配置可用，选自定义时再平滑展开接口项）
private struct NBAISettingsView: View {
    @ObservedObject var model: NBAppModel
    @State private var showKey = false

    private var isCustomMode: Bool {
        switch model.config.activeAIProviderMode {
        case .direct:
            return true
        case .serverProxy:
            return false
        case .auto:
            return !model.aiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func selectCustom(_ custom: Bool) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            model.config.activeAIProviderMode = custom ? .direct : .serverProxy
            model.aiTestOK = nil
            model.aiTestDetail = ""
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    NBSectionHeader(title: "模型来源")
                    HStack(spacing: 12) {
                        ProviderCard(
                            title: "内置 V4 Flash",
                            subtitle: "免配密钥 · 开箱可用",
                            icon: "sparkles",
                            selected: !isCustomMode
                        ) {
                            selectCustom(false)
                        }

                        ProviderCard(
                            title: "自定义接口",
                            subtitle: "OpenAI 兼容",
                            icon: "key",
                            selected: isCustomMode
                        ) {
                            selectCustom(true)
                        }
                    }
                }

                if isCustomMode {
                    VStack(alignment: .leading, spacing: 12) {
                        NBSectionHeader(title: "接口信息")
                        NBCard(padding: 0, radius: 22) {
                            VStack(spacing: 0) {
                                FieldRow(label: "接口地址", text: $model.config.activeAIBaseURL)
                                    .padding(.horizontal, 18)
                                    .frame(minHeight: 54)
                                Divider().opacity(0.24).padding(.leading, 18)
                                FieldRow(label: "模型名", text: $model.config.activeAIModel)
                                    .padding(.horizontal, 18)
                                    .frame(minHeight: 54)
                                Divider().opacity(0.24).padding(.leading, 18)

                                HStack(spacing: 12) {
                                    Text("API Key")
                                        .font(.body)
                                    Spacer()
                                    Group {
                                        if showKey {
                                            TextField("sk-...", text: $model.aiAPIKey)
                                        } else {
                                            SecureField("sk-...", text: $model.aiAPIKey)
                                        }
                                    }
                                    .font(.subheadline.monospaced())
                                    .multilineTextAlignment(.trailing)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .onChange(of: model.aiAPIKey) { _, _ in
                                        model.saveAIAPIKey()
                                    }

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
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                VStack(alignment: .leading, spacing: 12) {
                    NBSectionHeader(title: "智能配合")
                    NBCard(padding: 0, radius: 22) {
                        VStack(spacing: 0) {
                            Toggle("参考剪贴板内容", isOn: $model.config.activeAIIncludeClipboard)
                                .padding(.horizontal, 18)
                                .frame(minHeight: 54)
                            Divider().opacity(0.24).padding(.leading, 18)
                            Toggle("听写自动套用输入习惯", isOn: $model.config.activeAISceneRulesEnabled)
                                .padding(.horizontal, 18)
                                .frame(minHeight: 54)
                        }
                        .font(.body)
                        .tint(Color(red: 0.44, green: 0.36, blue: 0.96))
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        model.testAIConnection()
                    } label: {
                        Text(model.isTestingAI ? "检测中…" : "测试连接")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(NBTheme.primaryButtonBg))
                            .foregroundStyle(NBTheme.primaryButtonFg)
                    }
                    .disabled(model.isTestingAI)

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
        .navigationTitle("云端模型")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SettingsNavRow: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(NBTheme.primaryInk)
                .frame(width: 34, height: 34)
                .background(Circle().fill(NBTheme.surfaceSubtle))

            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(NBTheme.primaryInk)

            Spacer(minLength: 8)

            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
        .contentShape(Rectangle())
    }
}

/// 二级配置页：皮肤中心（可视化主题预览卡，一键切换并实时同步键盘）
private struct NBSkinCenterView: View {
    @ObservedObject var model: NBAppModel
    @Environment(\.colorScheme) private var colorScheme
    @GestureState private var pressingDefault = false
    @GestureState private var pressingFish = false
    @GestureState private var pressingDragon = false
    @State private var previewListening = false
    @State private var showCustomize = false

    private var defaultStyle: NBDefaultSkinStyle {
        model.config.activeDefaultSkinStyle
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(NBKeyboardSkin.allCases) { skin in
                    let isSelected = model.config.activeSkin == skin
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            skinPreviewBanner(for: skin)
                                .frame(height: 122)
                                .contentShape(Rectangle())

                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(skin.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(NBTheme.primaryInk)
                                    Text(skin == .default ? defaultStyleSubtitle : skin.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(isSelected ? NBTheme.primaryInk : Color.secondary.opacity(0.38))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                        }
                        .contentShape(Rectangle())
                        .simultaneousGesture(
                            TapGesture().onEnded {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    model.config.keyboardSkin = skin
                                }
                            }
                        )

                        if skin == .default && isSelected {
                            defaultSkinCustomizationArea
                        }
                    }
                    .background(NBTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(
                                isSelected
                                    ? NBTheme.activeBorder
                                    : Color.primary.opacity(colorScheme == .dark ? 0.15 : 0.12),
                                lineWidth: isSelected ? 1.8 : 1.0
                            )
                    )
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.055),
                        radius: 10, x: 0, y: 4
                    )
                }

                Text("轻点卡片切换皮肤，按住预览区可体验光晕、琴谱或宠物的实时反应。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 32)
        }
        .background(NBTheme.canvas.ignoresSafeArea())
        .navigationTitle("皮肤中心")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var defaultStyleSubtitle: String {
        "按住微光轻衬 · 琴谱随声而动"
    }

    private var defaultSkinCustomizationArea: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider().opacity(0.35)

            // 1. 四套精选光影模板（纯图形等宽缩略卡，无黑边柔和选中态）
            HStack(spacing: 8) {
                ForEach(NBDefaultSkinPreset.allCases) { preset in
                    let active = (defaultStyle == preset.style)
                    let accentHex = preset.style.palette.haloHexes.first ?? 0xF59E0B
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            model.config.activeDefaultSkinStyle = preset.style
                        }
                    } label: {
                        NBDefaultSkinMiniCanvas(
                            style: preset.style,
                            isDark: colorScheme == .dark
                        )
                        .opacity(active ? 1.0 : 0.62)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(
                                    active
                                        ? nbColor(accentHex, opacity: colorScheme == .dark ? 0.65 : 0.48)
                                        : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                                    lineWidth: active ? 1.3 : 0.7
                                )
                        )
                        .overlay(alignment: .topTrailing) {
                            if active {
                                Circle()
                                    .fill(nbColor(accentHex, opacity: 0.95))
                                    .frame(width: 6, height: 6)
                                    .padding(5)
                            }
                        }
                        .shadow(
                            color: active ? nbColor(accentHex, opacity: colorScheme == .dark ? 0.22 : 0.16) : .clear,
                            radius: 6, x: 0, y: 2
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(preset.title)
                }
            }
            .padding(.horizontal, 16)

            // 2. 极简图形化微调开关（点击展开纯图形组合器）
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showCustomize.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(defaultStyle.matchedPreset == nil ? NBTheme.primaryInk : .secondary)
                    if defaultStyle.matchedPreset == nil {
                        Circle()
                            .fill(nbColor(defaultStyle.palette.haloHexes.first ?? 0xF59E0B))
                            .frame(width: 5, height: 5)
                    }
                    Spacer()
                    Image(systemName: showCustomize ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("个性微调")

            if showCustomize {
                let accentHex = defaultStyle.palette.haloHexes.first ?? 0xF59E0B
                VStack(alignment: .leading, spacing: 12) {
                    // 行 1：配色色球（选中时居中轻柔小白点 + 微放大，无黑圈）
                    graphicOptionRow(icon: "paintpalette", accessibilityTitle: "配色") {
                        ForEach(NBVoicePalette.allCases) { pal in
                            let selected = defaultStyle.palette == pal
                            let colors = (colorScheme == .dark ? pal.stringDarkHexes : pal.stringLightHexes).map { nbColor($0) }
                            let glowHex = pal.haloHexes.first ?? 0xF59E0B
                            Button {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    var next = defaultStyle
                                    next.palette = pal
                                    model.config.activeDefaultSkinStyle = next
                                }
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(LinearGradient(
                                            colors: colors,
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ))
                                        .frame(width: selected ? 26 : 22, height: selected ? 26 : 22)
                                        .opacity(selected ? 1.0 : 0.62)
                                        .shadow(
                                            color: selected ? nbColor(glowHex, opacity: 0.35) : .clear,
                                            radius: 5, x: 0, y: 2
                                        )
                                    if selected {
                                        Circle()
                                            .fill(Color.white.opacity(0.95))
                                            .frame(width: 7, height: 7)
                                    }
                                }
                                .frame(width: 30, height: 30)
                                .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(pal.title)
                        }
                    }

                    // 行 2：按压光晕形态 + 右侧轻淡/柔和图形强度开关
                    graphicOptionRow(icon: "sparkle", accessibilityTitle: "按压光晕") {
                        ForEach(NBPressHaloStyle.allCases) { halo in
                            let selected = defaultStyle.haloStyle == halo
                            Button {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    var next = defaultStyle
                                    next.haloStyle = halo
                                    model.config.activeDefaultSkinStyle = next
                                }
                            } label: {
                                NBHaloStyleGlyph(
                                    haloStyle: halo,
                                    palette: defaultStyle.palette,
                                    isDark: colorScheme == .dark
                                )
                                .opacity(selected ? 1.0 : 0.45)
                                .frame(width: 44, height: 30)
                                .modifier(NBGraphicTileModifier(selected: selected, accentHex: accentHex, isDark: colorScheme == .dark))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(halo.title)
                        }

                        if defaultStyle.haloStyle != .none {
                            Spacer(minLength: 4)
                            HStack(spacing: 3) {
                                ForEach(NBHaloStrength.allCases) { strength in
                                    let selected = defaultStyle.haloStrength == strength
                                    let dotSize: CGFloat = strength == .subtle ? 7 : 12
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.15)) {
                                            var next = defaultStyle
                                            next.haloStrength = strength
                                            model.config.activeDefaultSkinStyle = next
                                        }
                                    } label: {
                                        ZStack {
                                            Circle()
                                                .fill(nbColor(accentHex, opacity: strength == .subtle ? 0.55 : 0.95))
                                                .frame(width: dotSize, height: dotSize)
                                                .blur(radius: strength == .subtle ? 0.8 : 1.5)
                                                .opacity(selected ? 1.0 : 0.45)
                                        }
                                        .frame(width: 24, height: 24)
                                        .background(
                                            Circle()
                                                .fill(selected ? (colorScheme == .dark ? Color(white: 0.22) : Color.white) : Color.clear)
                                                .shadow(color: selected ? Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08) : .clear, radius: 3, x: 0, y: 1)
                                        )
                                        .contentShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(strength.title)
                                }
                            }
                            .padding(3)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(NBTheme.surfaceSubtle)
                            )
                        }
                    }

                    // 行 3：声音琴谱形态（真实缩略波形）
                    graphicOptionRow(icon: "waveform.path", accessibilityTitle: "声音琴谱") {
                        ForEach(NBVoiceStaffStyle.allCases) { staff in
                            let selected = defaultStyle.staffStyle == staff
                            Button {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    var next = defaultStyle
                                    next.staffStyle = staff
                                    model.config.activeDefaultSkinStyle = next
                                }
                            } label: {
                                NBStaffStyleGlyph(
                                    staffStyle: staff,
                                    palette: defaultStyle.palette,
                                    isDark: colorScheme == .dark
                                )
                                .opacity(selected ? 1.0 : 0.45)
                                .frame(width: 60, height: 30)
                                .modifier(NBGraphicTileModifier(selected: selected, accentHex: accentHex, isDark: colorScheme == .dark))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(staff.title)
                        }
                    }

                    // 行 4：琴谱位置示意图（顶栏 vs 画布中上）
                    graphicOptionRow(icon: "arrow.up.and.down", accessibilityTitle: "琴谱位置") {
                        ForEach(NBVoiceStaffPosition.allCases) { pos in
                            let selected = defaultStyle.staffPosition == pos
                            Button {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    var next = defaultStyle
                                    next.staffPosition = pos
                                    model.config.activeDefaultSkinStyle = next
                                }
                            } label: {
                                NBStaffPositionGlyph(
                                    position: pos,
                                    palette: defaultStyle.palette,
                                    isDark: colorScheme == .dark
                                )
                                .opacity(selected ? 1.0 : 0.45)
                                .frame(width: 60, height: 30)
                                .modifier(NBGraphicTileModifier(selected: selected, accentHex: accentHex, isDark: colorScheme == .dark))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(pos.title)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.bottom, 14)
    }

    private func graphicOptionRow<Content: View>(
        icon: String,
        accessibilityTitle: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 22, alignment: .center)
                .accessibilityLabel(accessibilityTitle)
            HStack(spacing: 8) {
                content()
            }
            Spacer(minLength: 0)
        }
    }

    private func nbColor(_ hex: UInt32, opacity: Double = 1) -> Color {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >> 8) & 0xFF) / 255
        let b = Double(hex & 0xFF) / 255
        return Color(red: r, green: g, blue: b).opacity(opacity)
    }

    @ViewBuilder
    private func skinPreviewBanner(for skin: NBKeyboardSkin) -> some View {
        switch skin {
        case .default:
            NBDefaultSkinBannerPreview(style: defaultStyle, listening: pressingDefault, isDark: colorScheme == .dark)
                .simultaneousGesture(LongPressGesture(minimumDuration: 30, maximumDistance: 24)
                    .updating($pressingDefault) { value, state, _ in state = value })

        case .azeroth:
            NBMurlocPreview(listening: pressingFish)
                .simultaneousGesture(LongPressGesture(minimumDuration: 30, maximumDistance: 24)
                    .updating($pressingFish) { value, state, _ in state = value })

        case .jellyDragon:
            ZStack {
                Image(uiImage: NBRoseArt.nest).resizable()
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

/// 图形选项统一圆角画布样式（无黑边：未选中轻退、选中亮面微浮 + 极淡同色微光）
private struct NBGraphicTileModifier: ViewModifier {
    let selected: Bool
    let accentHex: UInt32
    let isDark: Bool

    private var accentColor: Color {
        Color(
            red: Double((accentHex >> 16) & 0xFF) / 255,
            green: Double((accentHex >> 8) & 0xFF) / 255,
            blue: Double(accentHex & 0xFF) / 255
        )
    }

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        selected
                            ? (isDark ? Color(white: 0.19) : Color.white)
                            : NBTheme.surfaceSubtle
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(
                        selected
                            ? accentColor.opacity(isDark ? 0.55 : 0.40)
                            : Color.clear,
                        lineWidth: 1.0
                    )
            )
            .shadow(
                color: selected
                    ? (isDark ? Color.black.opacity(0.32) : accentColor.opacity(0.14))
                    : .clear,
                radius: 5, x: 0, y: 2
            )
    }
}

/// 4 套精选预设的迷你光影琴谱画布（纯图形无文字）
private struct NBDefaultSkinMiniCanvas: View {
    let style: NBDefaultSkinStyle
    let isDark: Bool

    private func rgb(_ hex: UInt32, alpha: Double = 1) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        ).opacity(alpha)
    }

    var body: some View {
        let hexes = style.palette.haloHexes
        let lineHexes = isDark ? style.palette.stringDarkHexes : style.palette.stringLightHexes
        let lineColors = lineHexes.map { rgb($0, alpha: 0.92) }

        ZStack {
            LinearGradient(
                colors: isDark
                    ? [Color(red: 0.10, green: 0.11, blue: 0.14), Color(red: 0.14, green: 0.15, blue: 0.20)]
                    : [Color.white, Color(red: 0.965, green: 0.970, blue: 0.980)],
                startPoint: .top,
                endPoint: .bottom
            )

            // 微缩光晕
            switch style.haloStyle {
            case .thumbSoft:
                Circle()
                    .fill(rgb(hexes[0], alpha: isDark ? 0.55 : 0.45))
                    .frame(width: 28, height: 22)
                    .offset(y: 10)
                    .blur(radius: 7)
            case .thumbRing:
                ZStack {
                    Circle()
                        .fill(rgb(hexes[1], alpha: 0.28))
                        .frame(width: 22, height: 22)
                        .blur(radius: 5)
                    Circle()
                        .stroke(rgb(hexes[1], alpha: 0.72), lineWidth: 1.1)
                        .frame(width: 14, height: 14)
                }
                .offset(y: 9)
            case .bottomShore:
                Ellipse()
                    .fill(LinearGradient(colors: [rgb(hexes[0], alpha: 0.65), rgb(hexes[1], alpha: 0.65)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 68, height: 14)
                    .offset(y: 20)
                    .blur(radius: 5)
            case .none:
                EmptyView()
            }

            // 微缩琴谱
            Canvas { ctx, size in
                let left: CGFloat = 7
                let right = size.width - 7
                let midY: CGFloat = style.staffPosition == .topBar ? 12 : size.height * 0.48
                let grad = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: lineColors),
                    startPoint: CGPoint(x: left, y: midY),
                    endPoint: CGPoint(x: right, y: midY)
                )

                func wave(_ amp: CGFloat, _ phase: Double, _ width: CGFloat, _ opacity: Double, _ yOff: CGFloat = 0) {
                    var p = Path()
                    for i in 0...24 {
                        let u = CGFloat(i) / 24.0
                        let x = left + (right - left) * u
                        let env = sin(.pi * Double(u))
                        let y = midY + yOff - CGFloat(env * sin(Double(u) * 10.0 + phase)) * amp
                        if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                    }
                    ctx.opacity = opacity
                    ctx.stroke(p, with: grad, style: StrokeStyle(lineWidth: width, lineCap: .round))
                }

                switch style.staffStyle {
                case .prismSilk:
                    wave(3.0, 1.2, 1.0, 0.45)
                    wave(4.5, 0.0, 1.7, 1.0)
                case .fiveStaff:
                    for idx in -1...1 {
                        wave(idx == 0 ? 4.2 : 2.4, Double(idx) * 0.8, idx == 0 ? 1.5 : 0.9, idx == 0 ? 1.0 : 0.48, CGFloat(idx) * 2.5)
                    }
                case .ribbonGlow:
                    wave(4.0, 0.0, 1.5, 0.95, -1.2)
                    wave(-3.5, 0.6, 1.2, 0.65, 1.2)
                }
            }
        }
    }
}

/// 按压光晕形态图形缩略图标
private struct NBHaloStyleGlyph: View {
    let haloStyle: NBPressHaloStyle
    let palette: NBVoicePalette
    let isDark: Bool

    private func rgb(_ hex: UInt32, alpha: Double = 1) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        ).opacity(alpha)
    }

    var body: some View {
        let hexes = palette.haloHexes
        ZStack {
            switch haloStyle {
            case .thumbSoft:
                Circle()
                    .fill(rgb(hexes[0], alpha: 0.72))
                    .frame(width: 18, height: 15)
                    .offset(x: -3, y: 2)
                    .blur(radius: 4.5)
                Circle()
                    .fill(rgb(hexes[1], alpha: 0.65))
                    .frame(width: 15, height: 13)
                    .offset(x: 4, y: 0)
                    .blur(radius: 4.5)
            case .thumbRing:
                Circle()
                    .fill(rgb(hexes[1], alpha: 0.25))
                    .frame(width: 16, height: 16)
                    .blur(radius: 3)
                Circle()
                    .stroke(rgb(hexes[1], alpha: 0.9), lineWidth: 1.4)
                    .frame(width: 12, height: 12)
                Circle()
                    .stroke(rgb(hexes[0], alpha: 0.45), lineWidth: 1.0)
                    .frame(width: 19, height: 19)
            case .bottomShore:
                Ellipse()
                    .fill(LinearGradient(
                        colors: [rgb(hexes[0], alpha: 0.85), rgb(hexes[1], alpha: 0.85)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ))
                    .frame(width: 36, height: 10)
                    .offset(y: 12)
                    .blur(radius: 3.5)
            case .none:
                Image(systemName: "slash.circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.75))
            }
        }
    }
}

/// 声音琴谱形态图形缩略图标
private struct NBStaffStyleGlyph: View {
    let staffStyle: NBVoiceStaffStyle
    let palette: NBVoicePalette
    let isDark: Bool

    private func rgb(_ hex: UInt32, alpha: Double = 1) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        ).opacity(alpha)
    }

    var body: some View {
        let lineHexes = isDark ? palette.stringDarkHexes : palette.stringLightHexes
        let colors = lineHexes.map { rgb($0, alpha: 0.95) }

        Canvas { ctx, size in
            let left: CGFloat = 6
            let right = size.width - 6
            let midY = size.height * 0.5
            let grad = GraphicsContext.Shading.linearGradient(
                Gradient(colors: colors),
                startPoint: CGPoint(x: left, y: midY),
                endPoint: CGPoint(x: right, y: midY)
            )

            func drawWave(amp: CGFloat, phase: Double, width: CGFloat, opacity: Double, yOff: CGFloat = 0) {
                var p = Path()
                for i in 0...28 {
                    let u = CGFloat(i) / 28.0
                    let x = left + (right - left) * u
                    let env = sin(.pi * Double(u))
                    let y = midY + yOff - CGFloat(env * sin(Double(u) * 11.0 + phase)) * amp
                    if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.opacity = opacity
                ctx.stroke(p, with: grad, style: StrokeStyle(lineWidth: width, lineCap: .round))
            }

            switch staffStyle {
            case .prismSilk:
                drawWave(amp: 3.5, phase: 1.6, width: 1.0, opacity: 0.35)
                drawWave(amp: 5.0, phase: 0.8, width: 1.2, opacity: 0.60)
                drawWave(amp: 6.8, phase: 0.0, width: 1.9, opacity: 1.0)
            case .fiveStaff:
                let offs: [CGFloat] = [-5.5, -2.75, 0, 2.75, 5.5]
                let amps: [CGFloat] = [2.0, 3.6, 5.2, 3.6, 2.0]
                let ops: [Double] = [0.28, 0.55, 1.0, 0.55, 0.28]
                for i in 0..<5 {
                    drawWave(amp: amps[i], phase: Double(i) * 0.7, width: i == 2 ? 1.6 : 0.9, opacity: ops[i], yOff: offs[i])
                }
            case .ribbonGlow:
                drawWave(amp: 5.8, phase: 0.0, width: 1.7, opacity: 0.95, yOff: -1.6)
                drawWave(amp: -5.2, phase: 0.6, width: 1.3, opacity: 0.68, yOff: 1.6)
            }
        }
    }
}

/// 琴谱位置示意图（顶栏 vs 画布中上）
private struct NBStaffPositionGlyph: View {
    let position: NBVoiceStaffPosition
    let palette: NBVoicePalette
    let isDark: Bool

    private func rgb(_ hex: UInt32, alpha: Double = 1) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        ).opacity(alpha)
    }

    var body: some View {
        let lineHexes = isDark ? palette.stringDarkHexes : palette.stringLightHexes
        let colors = lineHexes.map { rgb($0, alpha: 0.95) }

        Canvas { ctx, size in
            let left: CGFloat = 10
            let right = size.width - 10
            let waveY: CGFloat = position == .topBar ? 8.5 : size.height * 0.52

            // 极淡顶栏参考线
            var divider = Path()
            divider.move(to: CGPoint(x: 6, y: 12.5))
            divider.addLine(to: CGPoint(x: size.width - 6, y: 12.5))
            ctx.opacity = isDark ? 0.14 : 0.10
            ctx.stroke(divider, with: .color(.primary), style: StrokeStyle(lineWidth: 0.6))

            // 彩色琴谱波浪所在位置
            let grad = GraphicsContext.Shading.linearGradient(
                Gradient(colors: colors),
                startPoint: CGPoint(x: left, y: waveY),
                endPoint: CGPoint(x: right, y: waveY)
            )
            var wave = Path()
            for i in 0...24 {
                let u = CGFloat(i) / 24.0
                let x = left + (right - left) * u
                let env = sin(.pi * Double(u))
                let y = waveY - CGFloat(env * sin(Double(u) * 10.0)) * 3.2
                if i == 0 { wave.move(to: CGPoint(x: x, y: y)) } else { wave.addLine(to: CGPoint(x: x, y: y)) }
            }
            ctx.opacity = 1.0
            ctx.stroke(wave, with: grad, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))

            // 底部微弱按压指示点
            let dotRect = CGRect(x: size.width * 0.5 - 2.5, y: size.height - 7.5, width: 5, height: 5)
            ctx.opacity = isDark ? 0.25 : 0.18
            ctx.fill(Path(ellipseIn: dotRect), with: .color(.primary))
        }
    }
}

/// 默认「光影琴谱」实时缩略预览（按住可看当前光晕与琴谱共振）
private struct NBDefaultSkinBannerPreview: View {
    let style: NBDefaultSkinStyle
    let listening: Bool
    let isDark: Bool

    private func rgb(_ hex: UInt32, alpha: Double = 1) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        ).opacity(alpha)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !listening)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let hexes = style.palette.haloHexes
            let lineHexes = isDark ? style.palette.stringDarkHexes : style.palette.stringLightHexes
            let lineColors = [rgb(lineHexes.first ?? 0xF59E0B, alpha: 0)]
                + lineHexes.map { rgb($0, alpha: listening ? 0.95 : 0.72) }
                + [rgb(lineHexes.last ?? 0xFB7185, alpha: 0)]
            let strength = Double(style.haloStrength.factor) * (listening ? 1.15 : 0.55)

            ZStack {
                // 柔和舞台底色（与页面 canvas 区分层次，避免未选中时看起来缺少卡片边缘）
                LinearGradient(
                    colors: isDark
                        ? [Color(red: 0.11, green: 0.12, blue: 0.155), Color(red: 0.145, green: 0.155, blue: 0.20)]
                        : [Color.white, Color(red: 0.968, green: 0.972, blue: 0.982)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // 极淡环境色雾，让不同配色在静止态也有完整质感
                RadialGradient(
                    colors: [rgb(hexes[0], alpha: isDark ? 0.10 : 0.065), .clear],
                    center: .top,
                    startRadius: 8,
                    endRadius: 150
                )

                // 按压光晕层
                if style.haloStyle == .thumbSoft {
                    ZStack {
                        Circle().fill(rgb(hexes[0], alpha: strength)).frame(width: 66, height: 52).offset(x: -10, y: 18).blur(radius: 16)
                        Circle().fill(rgb(hexes[1], alpha: strength * 0.85)).frame(width: 58, height: 46).offset(x: 12, y: 14).blur(radius: 16)
                    }
                } else if style.haloStyle == .thumbRing {
                    ZStack {
                        Circle().fill(rgb(hexes[1], alpha: strength * 0.55)).frame(width: 54, height: 54).blur(radius: 14)
                        Circle().stroke(rgb(hexes[1], alpha: min(0.55, strength * 1.6)), lineWidth: 1.4).frame(width: 34, height: 34)
                        Circle().stroke(rgb(hexes[0], alpha: min(0.30, strength * 0.9)), lineWidth: 1.0).frame(width: 48, height: 48)
                    }
                    .offset(y: 18)
                } else if style.haloStyle == .bottomShore {
                    ZStack {
                        Ellipse().fill(rgb(hexes[0], alpha: strength)).frame(width: 150, height: 32).offset(x: -44, y: 52).blur(radius: 14)
                        Ellipse().fill(rgb(hexes[1], alpha: strength * 1.1)).frame(width: 140, height: 28).offset(x: 32, y: 52).blur(radius: 14)
                    }
                }

                // 声音琴谱层
                Canvas { ctx, size in
                    let left: CGFloat = 20
                    let right = size.width - 20
                    let midY: CGFloat = style.staffPosition == .topBar ? 28 : size.height * 0.44
                    let baseAmp: CGFloat = listening ? (style.staffPosition == .topBar ? 10 : 14) : 2.5
                    let grad = GraphicsContext.Shading.linearGradient(
                        Gradient(colors: lineColors),
                        startPoint: CGPoint(x: left, y: midY),
                        endPoint: CGPoint(x: right, y: midY)
                    )

                    func drawWave(scale: CGFloat, phase: Double, width: CGFloat, opacity: Double, yOff: CGFloat = 0) {
                        var path = Path()
                        let steps = 48
                        for i in 0...steps {
                            let u = CGFloat(i) / CGFloat(steps)
                            let x = left + (right - left) * u
                            let env = sin(.pi * Double(u))
                            let wave = sin(Double(u) * 14.0 - t * 8.0 + phase) * 0.7
                                     + sin(Double(u) * 24.0 - t * 13.0 + phase * 1.4) * 0.3
                            let y = midY + yOff - CGFloat(env * wave) * baseAmp * scale
                            if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                        }
                        ctx.opacity = opacity
                        ctx.stroke(path, with: grad, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                    }

                    switch style.staffStyle {
                    case .prismSilk:
                        drawWave(scale: 0.55, phase: 2.0, width: 1.1, opacity: 0.32)
                        drawWave(scale: 0.78, phase: 1.0, width: 1.4, opacity: 0.55)
                        drawWave(scale: 1.0, phase: 0.0, width: 2.2, opacity: 1.0)
                    case .fiveStaff:
                        let offs: [CGFloat] = [-6, -3, 0, 3, 6]
                        let scales: [CGFloat] = [0.42, 0.72, 1.0, 0.72, 0.42]
                        let ops: [Double] = [0.24, 0.50, 1.0, 0.50, 0.24]
                        for i in 0..<5 {
                            drawWave(scale: scales[i], phase: Double(i) * 0.9, width: i == 2 ? 2.1 : 1.1, opacity: ops[i], yOff: offs[i])
                        }
                    case .ribbonGlow:
                        drawWave(scale: 0.95, phase: 0.0, width: 2.0, opacity: 0.95, yOff: -1.5)
                        drawWave(scale: -0.82, phase: 0.7, width: 1.5, opacity: 0.65, yOff: 1.5)
                        drawWave(scale: 0.52, phase: 1.8, width: 1.0, opacity: 0.32, yOff: 0)
                    }
                }

                Text(listening ? "上滑取消" : "按住预览效果")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary.opacity(listening ? 0.65 : 0.85))
                    .offset(y: style.staffPosition == .stageCenter ? 28 : 16)
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.primary.opacity(isDark ? 0.08 : 0.05))
                    .frame(height: 0.5)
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

/// 二级配置页：打字键盘（高频布局与手感优先，进阶开关收拢折叠，告别桌面开关墙）
private struct NBTypingKeyboardSettingsView: View {
    @ObservedObject var model: NBAppModel
    @State private var showMoreOptions = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    NBSectionHeader(title: "布局")
                    NBCard(padding: 0, radius: 22) {
                        VStack(spacing: 0) {
                            HStack {
                                Text("默认布局")
                                    .font(.body)
                                Spacer()
                                Picker("", selection: $model.config.activeTypingLayout) {
                                    Text("26 键").tag(NBTypingLayout.qwertyZh)
                                    Text("九宫格").tag(NBTypingLayout.t9Zh)
                                    Text("英文").tag(NBTypingLayout.qwertyEn)
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 196)
                            }
                            .padding(.horizontal, 18)
                            .frame(minHeight: 56)

                            Divider().opacity(0.24).padding(.leading, 18)

                            HStack {
                                Text("键盘高度")
                                    .font(.body)
                                Spacer()
                                Picker("", selection: $model.config.activeTypingHeightPreset) {
                                    ForEach(NBTypingHeightPreset.allCases, id: \.self) { preset in
                                        Text(preset.title).tag(preset)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 196)
                            }
                            .padding(.horizontal, 18)
                            .frame(minHeight: 56)

                            Divider().opacity(0.24).padding(.leading, 18)

                            HStack {
                                Text("单手模式")
                                    .font(.body)
                                Spacer()
                                Picker("", selection: $model.config.activeTypingOneHandedMode) {
                                    ForEach(NBOneHandedMode.allCases, id: \.self) { mode in
                                        Text(mode.title).tag(mode)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 196)
                            }
                            .padding(.horizontal, 18)
                            .frame(minHeight: 56)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    NBSectionHeader(title: "手感与快捷")
                    NBCard(padding: 0, radius: 22) {
                        VStack(spacing: 0) {
                            HStack {
                                Text("按键震动")
                                    .font(.body)
                                Spacer()
                                Picker("", selection: $model.config.activeTypingHapticStrength) {
                                    ForEach(NBHapticStrength.allCases, id: \.self) { strength in
                                        Text(strength.title).tag(strength)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 196)
                            }
                            .padding(.horizontal, 18)
                            .frame(minHeight: 56)

                            Divider().opacity(0.24).padding(.leading, 18)
                            Toggle("上滑直出数字与标点", isOn: $model.config.activeTypingSwipeUpSymbols)
                                .padding(.horizontal, 18)
                                .frame(minHeight: 54)
                            Divider().opacity(0.24).padding(.leading, 18)
                            Toggle("空格左右滑移光标", isOn: $model.config.activeTypingSpaceTrackpad)
                                .padding(.horizontal, 18)
                                .frame(minHeight: 54)
                            Divider().opacity(0.24).padding(.leading, 18)
                            Toggle("剪贴板快捷提醒", isOn: $model.config.activeTypingClipboardPrompt)
                                .padding(.horizontal, 18)
                                .frame(minHeight: 54)
                        }
                        .font(.body)
                        .tint(NBTheme.primaryInk)
                    }
                }

                // 进阶项默认折叠，保持页面呼吸感
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showMoreOptions.toggle()
                        }
                    } label: {
                        HStack {
                            Text("更多细项")
                                .font(.body.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: showMoreOptions ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 52)
                        .background(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(NBTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(NBTheme.hairline, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)

                    if showMoreOptions {
                        NBCard(padding: 0, radius: 22) {
                            VStack(spacing: 0) {
                                Toggle("按键音", isOn: $model.config.activeTypingKeySound)
                                    .padding(.horizontal, 18).frame(minHeight: 52)
                                Divider().opacity(0.24).padding(.leading, 18)
                                Toggle("按键气泡", isOn: $model.config.activeTypingKeyPopup)
                                    .padding(.horizontal, 18).frame(minHeight: 52)
                                Divider().opacity(0.24).padding(.leading, 18)
                                Toggle("双击空格出句号", isOn: $model.config.activeTypingDoubleSpacePeriod)
                                    .padding(.horizontal, 18).frame(minHeight: 52)
                                Divider().opacity(0.24).padding(.leading, 18)
                                Toggle("英文句首大写", isOn: $model.config.activeTypingAutoCapitalize)
                                    .padding(.horizontal, 18).frame(minHeight: 52)
                                Divider().opacity(0.24).padding(.leading, 18)
                                Toggle("数字密码框自动切换", isOn: $model.config.activeTypingAutoSwitchContext)
                                    .padding(.horizontal, 18).frame(minHeight: 52)
                                Divider().opacity(0.24).padding(.leading, 18)
                                Toggle("中英免切混输", isOn: $model.config.activeTypingMixedEnglish)
                                    .padding(.horizontal, 18).frame(minHeight: 52)
                                Divider().opacity(0.24).padding(.leading, 18)
                                Toggle("模糊音辅助", isOn: $model.config.activeTypingFuzzyPinyin)
                                    .padding(.horizontal, 18).frame(minHeight: 52)
                            }
                            .font(.body)
                            .tint(NBTheme.primaryInk)
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 36)
        }
        .background(NBTheme.canvas.ignoresSafeArea())
        .navigationTitle("打字键盘")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 二级配置页：润色力度与输入反馈
private struct NBInputExperienceSettingsView: View {
    @ObservedObject var model: NBAppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    NBSectionHeader(title: "润色力度")
                    NBCard(padding: 0, radius: 22) {
                        VStack(spacing: 0) {
                            LevelRow(title: "去口误", selection: $model.config.polishClean)
                                .padding(.horizontal, 18)
                                .frame(minHeight: 58)
                            Divider().opacity(0.24).padding(.leading, 18)
                            LevelRow(title: "理排版", selection: $model.config.polishFormat)
                                .padding(.horizontal, 18)
                                .frame(minHeight: 58)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    NBSectionHeader(title: "标点与震动")
                    NBCard(padding: 0, radius: 22) {
                        VStack(spacing: 0) {
                            Toggle("短句去句末句号", isOn: $model.config.stripShortTrailingPeriod)
                                .padding(.horizontal, 18).frame(minHeight: 54)
                            Divider().opacity(0.24).padding(.leading, 18)
                            Toggle("续说自动补逗号", isOn: $model.config.commaBetween)
                                .padding(.horizontal, 18).frame(minHeight: 54)
                            Divider().opacity(0.24).padding(.leading, 18)
                            Toggle("触觉震动反馈", isOn: $model.config.haptics)
                                .padding(.horizontal, 18).frame(minHeight: 54)
                        }
                        .font(.body)
                        .tint(NBTheme.primaryInk)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 36)
        }
        .background(NBTheme.canvas.ignoresSafeArea())
        .navigationTitle("润色与反馈")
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

                Button {
                    model.probeServices()
                } label: {
                    Text(model.isProbing ? "检测中…" : "测试服务连接")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(NBTheme.primaryButtonBg))
                        .foregroundStyle(NBTheme.primaryButtonFg)
                }
                .disabled(model.isProbing)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(NBTheme.canvas.ignoresSafeArea())
        .navigationTitle("服务端连接")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 二级配置页：极简优雅的「手势与法术」面板（清爽单行扫描 + 半屏精工 2 列网格点选）
private struct NBGestureSettingsView: View {
    @ObservedObject var model: NBAppModel
    @State private var editingGesture: NBGestureKind?

    private func badgeColor(for gesture: NBGestureKind) -> Color {
        switch gesture {
        case .swipeLeft: return Color(red: 1.00, green: 0.34, blue: 0.26)
        case .swipeRight: return Color(red: 0.22, green: 0.76, blue: 0.94)
        case .swipeUp: return Color(red: 0.18, green: 0.80, blue: 0.48)
        case .swipeDown: return Color(red: 0.96, green: 0.64, blue: 0.08)
        case .mirrorL: return Color(red: 0.50, green: 0.46, blue: 0.98)
        case .forwardL: return Color(red: 0.24, green: 0.64, blue: 0.98)
        case .circle: return Color(red: 0.85, green: 0.34, blue: 0.94)
        case .triangleUp: return Color(red: 0.96, green: 0.72, blue: 0.16)
        case .triangleDown: return Color(red: 0.92, green: 0.34, blue: 0.60)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                gestureGroup(title: "方向手势", kinds: NBGestureKind.allCases.filter(\.isDirectional))
                gestureGroup(title: "几何手势", kinds: NBGestureKind.allCases.filter { !$0.isDirectional })

                Text("待机划动触发专属微光动效；修改后切回键盘即刻生效。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 32)
        }
        .background(NBTheme.canvas.ignoresSafeArea())
        .navigationTitle("手势与法术")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("重置") {
                    model.config.resetGestureBindings()
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .sheet(item: $editingGesture) { gesture in
            NBGestureActionSheet(
                gesture: gesture,
                accentColor: badgeColor(for: gesture),
                selected: model.config.action(for: gesture),
                initialCustomText: model.config.customText(for: gesture)
            ) { action, customText in
                model.config.setAction(action, for: gesture)
                if action == .customText {
                    model.config.setCustomText(customText, for: gesture)
                }
                editingGesture = nil
            }
            .presentationDetents([.fraction(0.68), .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func gestureGroup(title: String, kinds: [NBGestureKind]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            NBSectionHeader(title: title)
            NBCard(padding: 0, radius: 20) {
                VStack(spacing: 0) {
                    ForEach(Array(kinds.enumerated()), id: \.element.id) { idx, kind in
                        if idx > 0 {
                            Divider().opacity(0.28).padding(.leading, 54)
                        }
                        let current = model.config.action(for: kind)
                        let color = badgeColor(for: kind)
                        Button {
                            editingGesture = kind
                        } label: {
                            HStack(spacing: 12) {
                                Text(kind.symbol)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(current == .none ? Color.secondary.opacity(0.6) : color)
                                    .frame(width: 28, height: 28)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(current == .none ? NBTheme.surfaceSubtle : color.opacity(0.11))
                                    )

                                Text(kind.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(NBTheme.primaryInk)

                                Spacer()

                                let actionLabel: String = {
                                    if current == .none { return "未绑定" }
                                    if current == .customText {
                                        let custom = model.config.customText(for: kind).trimmingCharacters(in: .whitespacesAndNewlines)
                                        if custom.isEmpty { return "自定义文字（未填）" }
                                        let preview = custom.count > 8 ? String(custom.prefix(8)) + "…" : custom
                                        return "「\(preview)」"
                                    }
                                    return current.title
                                }()
                                Text(actionLabel)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(current == .none ? .tertiary : .secondary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(NBTheme.surfaceSubtle))

                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.quaternary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// 精工 2 列手势动作选择面板（支持自定义快捷文字编辑，一点即选）
private struct NBGestureActionSheet: View {
    let gesture: NBGestureKind
    let accentColor: Color
    let selected: NBGestureAction
    let initialCustomText: String
    let onSave: (NBGestureAction, String) -> Void

    @State private var currentSelection: NBGestureAction
    @State private var customTextDraft: String
    @FocusState private var customFieldFocused: Bool

    init(
        gesture: NBGestureKind,
        accentColor: Color,
        selected: NBGestureAction,
        initialCustomText: String,
        onSave: @escaping (NBGestureAction, String) -> Void
    ) {
        self.gesture = gesture
        self.accentColor = accentColor
        self.selected = selected
        self.initialCustomText = initialCustomText
        self.onSave = onSave
        _currentSelection = State(initialValue: selected)
        _customTextDraft = State(initialValue: initialCustomText)
    }

    private func icon(for action: NBGestureAction) -> String {
        switch action {
        case .deleteAll: return "trash"
        case .undo: return "arrow.uturn.backward"
        case .send: return "paperplane"
        case .pasteText: return "doc.on.clipboard"
        case .newline: return "return"
        case .copyAll: return "doc.on.doc"
        case .cutAll: return "scissors"
        case .replaceWithClipboard: return "arrow.triangle.2.circlepath.doc.on.clipboard"
        case .cursorToStart: return "arrow.left.to.line"
        case .cursorToEnd: return "arrow.right.to.line"
        case .insertTimestamp: return "clock"
        case .customText: return "text.quote"
        case .pasteImage: return "photo"
        case .switchEngine: return "bolt"
        case .dismissKeyboard: return "chevron.down"
        case .none: return "slash.circle"
        }
    }

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Text(gesture.symbol)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(accentColor)
                        .frame(width: 40, height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(accentColor.opacity(0.13))
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(gesture.title)
                            .font(.headline)
                        Text(gesture.hint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.top, 8)

                if currentSelection == .customText {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("快捷上屏文字")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("输入邮箱、地址、常用回复等…", text: $customTextDraft, axis: .vertical)
                            .lineLimit(2...4)
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(NBTheme.surfaceSubtle)
                            )
                            .focused($customFieldFocused)

                        Button {
                            onSave(.customText, customTextDraft)
                        } label: {
                            Text("保存自定义文字")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NBTheme.primaryButtonFg)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(NBTheme.primaryButtonBg)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(customTextDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .opacity(customTextDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(NBTheme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(NBTheme.hairline, lineWidth: 0.5)
                    )
                }

                LazyVGrid(columns: columns, spacing: 9) {
                    ForEach(NBGestureAction.allCases) { act in
                        let isSelected = act == currentSelection
                        Button {
                            if act == .customText {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    currentSelection = .customText
                                }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                    customFieldFocused = true
                                }
                            } else {
                                onSave(act, customTextDraft)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: icon(for: act))
                                    .font(.system(size: 13.5, weight: .medium))
                                Text(act.title)
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                    .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 42)
                        .foregroundStyle(isSelected ? NBTheme.primaryButtonFg : NBTheme.primaryInk)
                        .background(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(isSelected ? NBTheme.primaryButtonBg : NBTheme.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(isSelected ? Color.clear : NBTheme.hairline, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(NBTheme.canvas.ignoresSafeArea())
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

private struct LevelRow: View {
    let title: String
    @Binding var selection: NBPolishLevel

    var body: some View {
        HStack {
            Text(title).font(.body)
            Spacer()
            HStack(spacing: 4) {
                ForEach(NBPolishLevel.allCases, id: \.self) { level in
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selection = level
                        }
                    } label: {
                        Text(level.title)
                            .font(.subheadline.weight(selection == level ? .semibold : .regular))
                            .foregroundStyle(selection == level ? NBTheme.primaryButtonFg : .secondary)
                            .padding(.horizontal, 14)
                            .frame(height: 34)
                            .background(Capsule().fill(selection == level ? NBTheme.primaryButtonBg : Color.clear))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Capsule().fill(NBTheme.surfaceSubtle))
        }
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
