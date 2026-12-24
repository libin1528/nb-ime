import Foundation

/// 主 App 与键盘扩展共用的配置、热词、个人记忆与听写历史存储。
/// 通过 App Group 在两个进程间实时共享。
enum NBSharedStore {
    static let appGroupID = "group.io.clawling.nbime"

    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    static var containerURL: URL {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            return url
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("NBIME", isDirectory: true)
    }

    static var configURL: URL { containerURL.appendingPathComponent("config.json") }
    static var hotwordsURL: URL { containerURL.appendingPathComponent("hotwords.txt") }
    static var memoryURL: URL { containerURL.appendingPathComponent("memory.md") }
    static var historyURL: URL { containerURL.appendingPathComponent("history.json") }

    static func ensureDirectory() {
        try? FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
    }
}

enum NBPolishProvider: String, CaseIterable, Codable {
    case local
    case flash

    var title: String {
        switch self {
        case .local: return "本地 Q4"
        case .flash: return "云端 Flash"
        }
    }

    var shortTag: String {
        switch self {
        case .local: return "Q4"
        case .flash: return "Flash"
        }
    }

    var summary: String {
        switch self {
        case .local: return "显卡机本地 Q4 离线润色（录音与文本全留局域网）"
        case .flash: return "经 ITX 调用云端 DeepSeek Flash（仅发文本，录音留本地）"
        }
    }
}

enum NBPolishLevel: String, CaseIterable, Codable {
    case off
    case mid
    case strong

    var title: String {
        switch self {
        case .off: return "关"
        case .mid: return "中"
        case .strong: return "强"
        }
    }

    var desktopLevel: Polish.Level {
        switch self {
        case .off: return .off
        case .mid: return .mid
        case .strong: return .strong
        }
    }
}

/// 键盘主题皮肤（默认虹彩极简 / 魔兽世界 · 艾泽拉斯奥术）
enum NBKeyboardSkin: String, CaseIterable, Codable, Identifiable {
    case `default`
    case azeroth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .default: return "虹彩极简"
        case .azeroth: return "艾泽拉斯 · 奥术"
        }
    }

    var subtitle: String {
        switch self {
        case .default: return "通透原生质感 · 七彩光学呼吸"
        case .azeroth: return "魔兽世界主题 · 达拉然法阵与奥术施法"
        }
    }

    var shortName: String {
        switch self {
        case .default: return "默认"
        case .azeroth: return "魔兽世界"
        }
    }
}

/// 键盘画布支持的 9 大手势槽位
enum NBGestureKind: String, CaseIterable, Codable, Identifiable {
    case swipeLeft
    case swipeRight
    case swipeUp
    case swipeDown
    case mirrorL
    case forwardL
    case circle
    case triangleUp
    case triangleDown

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .swipeLeft: return "←"
        case .swipeRight: return "→"
        case .swipeUp: return "↑"
        case .swipeDown: return "↓"
        case .mirrorL: return "↵"
        case .forwardL: return "∟"
        case .circle: return "○"
        case .triangleUp: return "△"
        case .triangleDown: return "▽"
        }
    }

    var title: String {
        switch self {
        case .swipeLeft: return "左滑"
        case .swipeRight: return "右滑"
        case .swipeUp: return "上滑"
        case .swipeDown: return "下滑"
        case .mirrorL: return "镜像 L"
        case .forwardL: return "正 L"
        case .circle: return "画圆圈"
        case .triangleUp: return "正三角"
        case .triangleDown: return "倒三角"
        }
    }

    var hint: String {
        switch self {
        case .swipeLeft: return "快速向左划"
        case .swipeRight: return "快速向右划"
        case .swipeUp: return "快速向上划"
        case .swipeDown: return "快速向下划"
        case .mirrorL: return "先下再左折"
        case .forwardL: return "先下再右折"
        case .circle: return "顺/逆时针一圈"
        case .triangleUp: return "尖顶朝上三角"
        case .triangleDown: return "尖底朝下三角"
        }
    }

    var isDirectional: Bool {
        switch self {
        case .swipeLeft, .swipeRight, .swipeUp, .swipeDown: return true
        default: return false
        }
    }

    var defaultAction: NBGestureAction {
        switch self {
        case .swipeLeft: return .deleteAll
        case .swipeRight: return .undo
        case .swipeUp: return .send
        case .swipeDown: return .pasteText
        case .mirrorL: return .newline
        case .forwardL: return .copyAll
        case .circle: return .pasteImage
        case .triangleUp: return .switchEngine
        case .triangleDown: return .dismissKeyboard
        }
    }
}

/// 每个手势可自由绑定的功能动作
enum NBGestureAction: String, CaseIterable, Codable, Identifiable {
    case deleteAll
    case undo
    case send
    case pasteText
    case newline
    case copyAll
    case pasteImage
    case switchEngine
    case dismissKeyboard
    case none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .deleteAll: return "全部删除"
        case .undo: return "撤销 / 恢复"
        case .send: return "发送消息"
        case .pasteText: return "粘贴文字"
        case .newline: return "换行"
        case .copyAll: return "复制全文"
        case .pasteImage: return "剪贴板图像"
        case .switchEngine: return "切换润色引擎"
        case .dismissKeyboard: return "收起键盘"
        case .none: return "关闭"
        }
    }
}

/// 与桌面端 config.json 保持一致的配置字段。
struct NBConfig: Codable, Equatable {
    var serverHost: String = "192.168.2.147"
    var serverPort: Int = 16116
    var polishPort: Int = 16117
    var transcribePort: Int = 16118
    var syncPort: Int = 16119
    var language: String = "auto"
    var polishProvider: NBPolishProvider = .flash
    var polishClean: NBPolishLevel = .strong
    var polishFormat: NBPolishLevel = .mid
    var streamPreview: Bool = true
    var stripShortTrailingPeriod: Bool = true
    var commaBetween: Bool = true
    var haptics: Bool = true
    var lastSyncedAt: Date? = nil
    /// 手势法术绑定表（key: NBGestureKind.rawValue, value: NBGestureAction.rawValue），缺省项自动使用 defaultAction
    var gestureBindings: [String: String]? = nil
    /// 键盘皮肤主题（缺省自动回落为默认皮肤）
    var keyboardSkin: NBKeyboardSkin? = nil

    var activeSkin: NBKeyboardSkin {
        keyboardSkin ?? .default
    }

    func action(for gesture: NBGestureKind) -> NBGestureAction {
        if let raw = gestureBindings?[gesture.rawValue], let act = NBGestureAction(rawValue: raw) {
            return act
        }
        return gesture.defaultAction
    }

    mutating func setAction(_ action: NBGestureAction, for gesture: NBGestureKind) {
        var map = gestureBindings ?? [:]
        map[gesture.rawValue] = action.rawValue
        gestureBindings = map
    }

    mutating func resetGestureBindings() {
        gestureBindings = nil
    }

    var enabledGestureCount: Int {
        NBGestureKind.allCases.filter { action(for: $0) != .none }.count
    }

    /// 仅包含网络与引擎相关字段，用于连接探测防竞态（不受 lastSyncedAt 影响）。
    var connectionKey: String {
        "\(serverHost)|\(serverPort)|\(polishPort)|\(transcribePort)|\(polishProvider.rawValue)"
    }

    var asrURL: URL? {
        let host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        if host.hasPrefix("ws://") || host.hasPrefix("wss://") {
            return URL(string: host)
        }
        return URL(string: "ws://\(host):\(serverPort)")
    }

    func polishURL(path: String) -> URL? {
        let host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        let port = polishProvider == .flash ? transcribePort : polishPort
        if host.hasPrefix("http://") || host.hasPrefix("https://") {
            return URL(string: host.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path)
        }
        return URL(string: "http://\(host):\(port)\(path)")
    }

    var syncProfileURL: URL? {
        let host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        if host.hasPrefix("http://") || host.hasPrefix("https://") {
            return URL(string: host.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/nb/sync/profile")
        }
        return URL(string: "http://\(host):\(syncPort)/nb/sync/profile")
    }

    static func load() -> NBConfig {
        NBSharedStore.ensureDirectory()
        let loaded: NBConfig?
        if let data = try? Data(contentsOf: NBSharedStore.configURL),
           let cfg = try? JSONDecoder().decode(NBConfig.self, from: data) {
            loaded = cfg
        } else if let data = NBSharedStore.defaults.data(forKey: "nb_config_v1"),
                  let cfg = try? JSONDecoder().decode(NBConfig.self, from: data) {
            loaded = cfg
        } else {
            loaded = nil
        }
        if var cfg = loaded {
            if cfg.serverHost == "192.168.2.207" && cfg.serverPort == 6016 {
                cfg.serverHost = "192.168.2.147"
                cfg.serverPort = 16116
                cfg.polishPort = 16117
                cfg.transcribePort = 16118
                cfg.syncPort = 16119
                cfg.save()
            }
            return cfg
        }
        let initial = NBConfig()
        initial.save()
        return initial
    }

    func save() {
        NBSharedStore.ensureDirectory()
        if let data = try? JSONEncoder().encode(self) {
            try? data.write(to: NBSharedStore.configURL, options: .atomic)
            NBSharedStore.defaults.set(data, forKey: "nb_config_v1")
            NBSharedStore.defaults.synchronize()
        }
    }
}

// MARK: - 热词与规则存储（复用桌面端 ReplaceRule / HotwordLexicon 格式）

enum NBHotwordsStore {
    static let defaultContent = """
    # NB 输入法热词与固定替换规则
    # 每行一个词；「错词=正词」强制替换；「读音~=正词」读音别名
    ClawChat
    Antigravity
    NB 输入法
    """

    static func loadRaw() -> String {
        NBSharedStore.ensureDirectory()
        if let text = try? String(contentsOf: NBSharedStore.hotwordsURL, encoding: .utf8) {
            return text
        }
        if let text = NBSharedStore.defaults.string(forKey: "nb_hotwords_v1") {
            return text
        }
        saveRaw(defaultContent)
        return defaultContent
    }

    static func saveRaw(_ text: String) {
        NBSharedStore.ensureDirectory()
        try? text.write(to: NBSharedStore.hotwordsURL, atomically: true, encoding: .utf8)
        NBSharedStore.defaults.set(text, forKey: "nb_hotwords_v1")
        NBSharedStore.defaults.synchronize()
    }

    static func lines() -> [String] {
        loadRaw()
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    static func hotwords() -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for line in lines() {
            if let rule = ReplaceRule.parse(line) {
                if seen.insert(rule.to.lowercased()).inserted { out.append(rule.to) }
            } else if !ReplaceRule.isRule(line) {
                if seen.insert(line.lowercased()).inserted { out.append(line) }
            }
        }
        return out
    }

    static func rules() -> [ReplaceRule] {
        lines().compactMap(ReplaceRule.parse)
    }

    static func lexiconEntries() -> [HotwordLexicon.Entry] {
        HotwordLexicon.parse(lines()).entries
    }

    static func contextString() -> String {
        hotwords().joined(separator: "，")
    }
}

// MARK: - 个人记忆存储（复用桌面端 MemoryStore 规则与人名抽取）

enum NBMemoryStore {
    static let maxChars = 800

    static func loadRaw() -> String {
        NBSharedStore.ensureDirectory()
        if let text = try? String(contentsOf: NBSharedStore.memoryURL, encoding: .utf8) {
            return text
        }
        return NBSharedStore.defaults.string(forKey: "nb_memory_v1") ?? ""
    }

    static func saveRaw(_ text: String) {
        NBSharedStore.ensureDirectory()
        try? text.write(to: NBSharedStore.memoryURL, atomically: true, encoding: .utf8)
        NBSharedStore.defaults.set(text, forKey: "nb_memory_v1")
        NBSharedStore.defaults.synchronize()
    }

    static func loadSanitized() -> String {
        sanitize(loadRaw(), maxChars: maxChars)
    }

    static func sanitize(_ raw: String, maxChars: Int = maxChars) -> String {
        let withoutComments = raw.replacingOccurrences(
            of: #"<!--[\s\S]*?-->"#,
            with: "",
            options: .regularExpression
        )
        let lines = withoutComments
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let joined = lines.joined(separator: "\n")
        guard joined.count > maxChars else { return joined }
        return String(joined.prefix(maxChars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 从「人名 / 角色」小节提取登记的标准名称，供 PolishFidelity 放行同槽位近音纠错。
    static func entityNames(from memory: String) -> [String] {
        var inPeople = false
        var seen = Set<String>()
        var out: [String] = []
        for rawLine in memory.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                inPeople = line.contains("人名") || line.contains("人物") || line.contains("角色")
                continue
            }
            guard inPeople else { continue }
            var body = line
            if body.hasPrefix("- ") || body.hasPrefix("* ") { body.removeFirst(2) }
            if let colon = body.firstIndex(where: { $0 == "：" || $0 == ":" }) {
                body = String(body[..<colon])
            }
            body = body.replacingOccurrences(of: #"（[^）]*）|\([^)]*\)"#, with: "", options: .regularExpression)
            for part in body.components(separatedBy: CharacterSet(charactersIn: "、，,/|")) {
                let name = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard name.count >= 2, seen.insert(name.lowercased()).inserted else { continue }
                out.append(name)
            }
        }
        return out
    }
}

// MARK: - 听写历史与效率统计（App Group 共享，供主 App 工作台展示）

struct NBHistoryItem: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let raw: String
    let final: String
    let providerTag: String
    let note: String
    let asrMs: Int?
    let polishMs: Int?
    let totalMs: Int?

    var charCount: Int { final.count }
    var wasPolished: Bool { raw != final }
}

enum NBHistoryStore {
    static let maxItems = 200

    static func load() -> [NBHistoryItem] {
        NBSharedStore.ensureDirectory()
        guard let data = try? Data(contentsOf: NBSharedStore.historyURL),
              let items = try? JSONDecoder().decode([NBHistoryItem].self, from: data) else {
            return []
        }
        return items
    }

    static func append(
        raw: String,
        final: String,
        providerTag: String,
        note: String,
        asrMs: Int? = nil,
        polishMs: Int? = nil,
        totalMs: Int? = nil
    ) {
        let trimmed = final.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var items = load()
        items.insert(
            NBHistoryItem(
                id: UUID(),
                date: Date(),
                raw: raw,
                final: trimmed,
                providerTag: providerTag,
                note: note,
                asrMs: asrMs,
                polishMs: polishMs,
                totalMs: totalMs
            ),
            at: 0
        )
        if items.count > maxItems {
            items = Array(items.prefix(maxItems))
        }
        save(items)
    }

    static func clear() {
        save([])
    }

    static func save(_ items: [NBHistoryItem]) {
        NBSharedStore.ensureDirectory()
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: NBSharedStore.historyURL, options: .atomic)
        }
    }

    static func stats(from items: [NBHistoryItem]) -> (todayChars: Int, totalChars: Int, avgTotalMs: Int?) {
        let cal = Calendar.current
        let todayChars = items.filter { cal.isDateInToday($0.date) }.reduce(0) { $0 + $1.charCount }
        let totalChars = items.reduce(0) { $0 + $1.charCount }
        let timings = items.compactMap(\.totalMs).prefix(20)
        let avgMs = timings.isEmpty ? nil : timings.reduce(0, +) / timings.count
        return (todayChars, totalChars, avgMs)
    }
}

// MARK: - Mac → iPhone 一键同步客户端

enum NBProfileSync {
    struct Result {
        let hotwords: String
        let memory: String
        let updatedConfig: NBConfig
    }

    static func pullFromMac(config: NBConfig, completion: @escaping (Swift.Result<Result, Error>) -> Void) {
        guard let url = config.syncProfileURL else {
            completion(.failure(NSError(domain: "NBProfileSync", code: -1, userInfo: [NSLocalizedDescriptionKey: "未配置主机地址"])))
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 4
        URLSession.shared.dataTask(with: req) { data, _, err in
            if let err {
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["status"] as? String == "ok" else {
                let e = NSError(domain: "NBProfileSync", code: -2, userInfo: [NSLocalizedDescriptionKey: "同步服务响应异常"])
                DispatchQueue.main.async { completion(.failure(e)) }
                return
            }
            let hotwords = json["hotwords"] as? String ?? ""
            let memory = json["memory"] as? String ?? ""
            var next = config
            if let prefs = json["preferences"] as? [String: Any] {
                if let p = prefs["polishProvider"] as? String, let provider = NBPolishProvider(rawValue: p) {
                    next.polishProvider = provider
                }
                if let c = prefs["polishClean"] as? String, let level = NBPolishLevel(rawValue: c) {
                    next.polishClean = level
                }
                if let f = prefs["polishFormat"] as? String, let level = NBPolishLevel(rawValue: f) {
                    next.polishFormat = level
                }
                if let strip = prefs["stripShortTrailingPeriod"] as? Bool {
                    next.stripShortTrailingPeriod = strip
                }
                if let comma = prefs["commaBetween"] as? Bool {
                    next.commaBetween = comma
                }
                if let lang = prefs["language"] as? String, !lang.isEmpty {
                    next.language = lang
                }
            }
            next.lastSyncedAt = Date()
            if !hotwords.isEmpty { NBHotwordsStore.saveRaw(hotwords) }
            if !memory.isEmpty { NBMemoryStore.saveRaw(memory) }
            next.save()
            DispatchQueue.main.async {
                completion(.success(Result(hotwords: hotwords, memory: memory, updatedConfig: next)))
            }
        }.resume()
    }
}
