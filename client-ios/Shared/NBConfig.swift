import CoreGraphics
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
    static var editFeedbackURL: URL { containerURL.appendingPathComponent("edit_feedback.json") }
    static var ignoredSuggestionsURL: URL { containerURL.appendingPathComponent("ignored_suggestions.json") }
    static var sceneRulesURL: URL { containerURL.appendingPathComponent("scene_rules.json") }
    static var missingToolsURL: URL { containerURL.appendingPathComponent("missing_tools.json") }
    static var aiSecretURL: URL { containerURL.appendingPathComponent("ai_secret.bin") }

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
        case .flash: return "云端模型"
        }
    }

    var shortTag: String {
        switch self {
        case .local: return "Q4"
        case .flash: return "云端"
        }
    }

    var summary: String {
        switch self {
        case .local: return "显卡机本地 Q4 离线润色（录音与文本由自建服务处理）"
        case .flash: return "润色与 AI 助手统一绑定云端模型配置（默认内置 DeepSeek V4 Flash）"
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

/// 键盘主题皮肤（默认光影琴谱 / 魔兽世界 · 毛绒鱼人 / 绒云粉龙 · 梦境）
enum NBKeyboardSkin: String, CaseIterable, Codable, Identifiable {
    case `default`
    case azeroth
    case jellyDragon

    var id: String { rawValue }

    var title: String {
        switch self {
        case .default: return "光影琴谱"
        case .azeroth: return "魔兽世界 · 毛绒鱼人"
        case .jellyDragon: return "绒云粉龙 · 梦境"
        }
    }

    var subtitle: String {
        switch self {
        case .default: return "按住微光轻衬 · 琴谱随声而动"
        case .azeroth: return "按住说话，小鱼人会歪头听你说"
        case .jellyDragon: return "按住说话，发呆的小龙会抬头看你"
        }
    }

    var shortName: String {
        switch self {
        case .default: return "光影琴谱"
        case .azeroth: return "魔兽世界"
        case .jellyDragon: return "粉龙梦境"
        }
    }
}

/// 光影琴谱配色主题（光晕与琴谱同源协调）
enum NBVoicePalette: String, CaseIterable, Codable, Identifiable {
    case sunset
    case prism
    case glacier
    case aurora

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sunset: return "暮光暖金"
        case .prism: return "棱镜虹彩"
        case .glacier: return "霜白冰蓝"
        case .aurora: return "森氧极光"
        }
    }

    /// 供光晕绘制的 3 个同源 RGB hex
    var haloHexes: [UInt32] {
        switch self {
        case .sunset:  return [0xF59E0B, 0xFB7185, 0xFCD34D]
        case .prism:   return [0x4391FF, 0x3CC2F6, 0x9E7BFF]
        case .glacier: return [0x94A3B8, 0x60A5FA, 0xCBD5E1]
        case .aurora:  return [0x34D399, 0x2DD4BF, 0x60A5FA]
        }
    }

    /// 浅色模式下的琴谱渐变色
    var stringLightHexes: [UInt32] {
        switch self {
        case .sunset:  return [0xD97706, 0xEA580C, 0xDB2777]
        case .prism:   return [0x2580F5, 0x18B7A6, 0xF2A918, 0xF25C4D]
        case .glacier: return [0x1D4ED8, 0x0284C7, 0x4F46E5]
        case .aurora:  return [0x059669, 0x0D9488, 0x0284C7]
        }
    }

    /// 深色模式下的琴谱渐变色
    var stringDarkHexes: [UInt32] {
        switch self {
        case .sunset:  return [0xFDE047, 0xFB923C, 0xF472B6]
        case .prism:   return [0x5CC8FF, 0x56E39F, 0xFFD95A, 0xFF7E6B]
        case .glacier: return [0x7DD3FC, 0xF0F9FF, 0xA5B4FC]
        case .aurora:  return [0x6EE7B7, 0x5EEAD4, 0x7DD3FC]
        }
    }
}

/// 按压光晕形态（克制表达「已按住」，不再随声音乱跳）
enum NBPressHaloStyle: String, CaseIterable, Codable, Identifiable {
    case thumbSoft
    case thumbRing
    case bottomShore
    case none

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thumbSoft: return "指尖微晕"
        case .thumbRing: return "呼吸环"
        case .bottomShore: return "底岸微澜"
        case .none: return "关闭"
        }
    }
}

/// 光晕全局可见度档位（保持整体克制）
enum NBHaloStrength: String, CaseIterable, Codable, Identifiable {
    case subtle
    case soft

    var id: String { rawValue }

    var title: String {
        switch self {
        case .subtle: return "轻淡"
        case .soft: return "柔和"
        }
    }

    var factor: CGFloat {
        switch self {
        case .subtle: return 0.44
        case .soft: return 0.64
        }
    }
}

/// 声音琴谱形态（视觉绝对主角，随人声物理共振）
enum NBVoiceStaffStyle: String, CaseIterable, Codable, Identifiable {
    case prismSilk
    case fiveStaff
    case ribbonGlow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .prismSilk: return "三弦丝绸"
        case .fiveStaff: return "五线琴谱"
        case .ribbonGlow: return "双轨声带"
        }
    }
}

/// 声音琴谱显示位置
enum NBVoiceStaffPosition: String, CaseIterable, Codable, Identifiable {
    case topBar
    case stageCenter

    var id: String { rawValue }

    var title: String {
        switch self {
        case .topBar: return "顶栏"
        case .stageCenter: return "画布中上"
        }
    }
}

/// 默认「光影琴谱」皮肤的完整可自定义组合
struct NBDefaultSkinStyle: Codable, Equatable {
    var palette: NBVoicePalette = .sunset
    var haloStyle: NBPressHaloStyle = .thumbSoft
    var haloStrength: NBHaloStrength = .subtle
    var staffStyle: NBVoiceStaffStyle = .prismSilk
    var staffPosition: NBVoiceStaffPosition = .topBar

    /// 默认方案：方案 D · 暮光暖韵
    static let `default` = NBDefaultSkinPreset.sunset.style

    /// 若当前组合正好命中某套预设，返回对应预设
    var matchedPreset: NBDefaultSkinPreset? {
        NBDefaultSkinPreset.allCases.first { $0.style == self }
    }
}

/// 4 套开箱即用的精选光影模板
enum NBDefaultSkinPreset: String, CaseIterable, Identifiable {
    case sunset
    case prism
    case frost
    case aurora

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sunset: return "暮光暖韵"
        case .prism: return "棱镜虹彩"
        case .frost: return "霜白琴谱"
        case .aurora: return "森氧极光"
        }
    }

    var badge: String? {
        self == .sunset ? "默认" : nil
    }

    var style: NBDefaultSkinStyle {
        switch self {
        case .sunset:
            return NBDefaultSkinStyle(
                palette: .sunset,
                haloStyle: .thumbSoft,
                haloStrength: .subtle,
                staffStyle: .prismSilk,
                staffPosition: .topBar
            )
        case .prism:
            return NBDefaultSkinStyle(
                palette: .prism,
                haloStyle: .thumbSoft,
                haloStrength: .subtle,
                staffStyle: .prismSilk,
                staffPosition: .topBar
            )
        case .frost:
            return NBDefaultSkinStyle(
                palette: .glacier,
                haloStyle: .thumbRing,
                haloStrength: .subtle,
                staffStyle: .fiveStaff,
                staffPosition: .topBar
            )
        case .aurora:
            return NBDefaultSkinStyle(
                palette: .aurora,
                haloStyle: .bottomShore,
                haloStrength: .soft,
                staffStyle: .ribbonGlow,
                staffPosition: .stageCenter
            )
        }
    }
}

/// 补充打字键盘的布局模式（支持中英 26 键与中文九宫格）
enum NBTypingLayout: String, CaseIterable, Codable {
    case qwertyZh
    case qwertyEn
    case t9Zh

    var isChinese: Bool {
        self != .qwertyEn
    }

    var isT9: Bool {
        self == .t9Zh
    }

    var shortLabel: String {
        switch self {
        case .qwertyZh: return "26键"
        case .qwertyEn: return "EN"
        case .t9Zh: return "九宫格"
        }
    }

    var title: String {
        switch self {
        case .qwertyZh: return "26 键拼音"
        case .qwertyEn: return "英文 26 键"
        case .t9Zh: return "中文九宫格"
        }
    }
}

/// 补充键盘高度档位
enum NBTypingHeightPreset: String, CaseIterable, Codable {
    case compact
    case standard
    case comfortable

    var title: String {
        switch self {
        case .compact: return "紧凑"
        case .standard: return "标准"
        case .comfortable: return "舒适"
        }
    }

    var portraitHeight: CGFloat {
        switch self {
        case .compact: return 268
        case .standard: return 290
        case .comfortable: return 312
        }
    }

    var landscapeHeight: CGFloat {
        switch self {
        case .compact: return 196
        case .standard: return 212
        case .comfortable: return 228
        }
    }
}

/// 单手模式
enum NBOneHandedMode: String, CaseIterable, Codable {
    case off
    case left
    case right

    var title: String {
        switch self {
        case .off: return "关闭"
        case .left: return "左手"
        case .right: return "右手"
        }
    }
}

/// 按键震动强度
enum NBHapticStrength: String, CaseIterable, Codable {
    case off
    case light
    case medium

    var title: String {
        switch self {
        case .off: return "关"
        case .light: return "轻柔"
        case .medium: return "标准"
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
    case cutAll
    case replaceWithClipboard
    case cursorToStart
    case cursorToEnd
    case insertTimestamp
    case customText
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
        case .cutAll: return "剪切全文"
        case .replaceWithClipboard: return "粘贴覆盖"
        case .cursorToStart: return "光标到开头"
        case .cursorToEnd: return "光标到末尾"
        case .insertTimestamp: return "插入时间"
        case .customText: return "自定义文字"
        case .pasteImage: return "剪贴板图像"
        case .switchEngine: return "切换润色引擎"
        case .dismissKeyboard: return "收起键盘"
        case .none: return "关闭"
        }
    }
}

/// AI 助手调用通道（支持直连 OpenAI 兼容 API 与 ITX 服务端 DeepSeek V3 转发双通道）
enum NBAIProviderMode: String, CaseIterable, Codable, Identifiable {
    case auto
    case direct
    case serverProxy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动"
        case .direct: return "自定义 API"
        case .serverProxy: return "内置 Flash"
        }
    }

    var subtitle: String {
        switch self {
        case .auto: return "默认开箱即用项目内置 DeepSeek V4 Flash；填写自定义 API Key 后自动切到你的模型"
        case .direct: return "直连任意 OpenAI 兼容模型接口（DeepSeek / OpenAI / Gemini 等）"
        case .serverProxy: return "始终使用项目内置的 DeepSeek V4 Flash 接口（免配 Key）"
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
    var useSSH: Bool?
    var independentProfile: Bool?
    var gatewayOrigin: String?
    var useGateway: Bool?
    var usesSSH: Bool { !usesGateway && (useSSH ?? NBRemote.provisioned) }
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
    /// 每个手势对应的自定义快捷文字（当绑定为 .customText 时触发上屏）
    var gestureCustomTexts: [String: String]? = nil
    /// 键盘皮肤主题（缺省自动回落为默认皮肤）
    var keyboardSkin: NBKeyboardSkin? = nil
    /// 默认「光影琴谱」皮肤的可自定义组合（缺省自动回落为方案 D · 暮光暖韵）
    var defaultSkinStyle: NBDefaultSkinStyle? = nil
    /// 上次使用的补充打字键盘布局（缺省为中文 26 键）
    var lastTypingLayout: NBTypingLayout? = nil
    /// 补充键盘按键音（跟随系统键盘音效）
    var typingKeySound: Bool? = nil
    /// 补充键盘按键放大气泡
    var typingKeyPopup: Bool? = nil
    /// 26 键上滑直出数字与常用标点
    var typingSwipeUpSymbols: Bool? = nil
    /// 空格键左右滑动移动光标
    var typingSpaceTrackpad: Bool? = nil
    /// 双击空格输入句号
    var typingDoubleSpacePeriod: Bool? = nil
    /// 英文句首自动大写
    var typingAutoCapitalize: Bool? = nil
    /// 根据输入框类型自动切换数字/英文面板
    var typingAutoSwitchContext: Bool? = nil
    /// 中文 26 键下免切键盘直接带出英文原词候选
    var typingMixedEnglish: Bool? = nil
    /// 常用模糊音辅助（平翘舌 / 前后鼻音 / n-l）
    var typingFuzzyPinyin: Bool? = nil
    /// 补充键盘高度档位
    var typingHeightPreset: NBTypingHeightPreset? = nil
    /// 补充键盘单手模式
    var typingOneHandedMode: NBOneHandedMode? = nil
    /// 补充键盘震动强度
    var typingHapticStrength: NBHapticStrength? = nil
    /// 剪贴板主动提醒胶囊
    var typingClipboardPrompt: Bool? = nil
    /// AI 助手调用通道（默认自动：有直连 Key 优先直连，否则走 ITX DeepSeek V3 转发）
    var aiProviderMode: NBAIProviderMode? = nil
    /// 直连模式下的 OpenAI 兼容 Base URL（默认 DeepSeek 官方接口）
    var aiBaseURL: String? = nil
    /// 直连模式下的模型名（默认 deepseek-flash / DeepSeek V4 Flash，支持任意 OpenAI 兼容模型）
    var aiModel: String? = nil
    /// 是否将剪贴板内容作为 AI 参考上下文
    var aiIncludeClipboard: Bool? = nil
    /// 普通听写时是否自动检测并应用已保存的场景输入规则
    var aiSceneRulesEnabled: Bool? = nil

    var activeTypingLayout: NBTypingLayout {
        get { lastTypingLayout ?? .qwertyZh }
        set { lastTypingLayout = newValue }
    }

    var activeTypingKeySound: Bool {
        get { typingKeySound ?? false }
        set { typingKeySound = newValue }
    }

    var activeTypingKeyPopup: Bool {
        get { typingKeyPopup ?? true }
        set { typingKeyPopup = newValue }
    }

    var activeTypingSwipeUpSymbols: Bool {
        get { typingSwipeUpSymbols ?? true }
        set { typingSwipeUpSymbols = newValue }
    }

    var activeTypingSpaceTrackpad: Bool {
        get { typingSpaceTrackpad ?? true }
        set { typingSpaceTrackpad = newValue }
    }

    var activeTypingDoubleSpacePeriod: Bool {
        get { typingDoubleSpacePeriod ?? true }
        set { typingDoubleSpacePeriod = newValue }
    }

    var activeTypingAutoCapitalize: Bool {
        get { typingAutoCapitalize ?? true }
        set { typingAutoCapitalize = newValue }
    }

    var activeTypingAutoSwitchContext: Bool {
        get { typingAutoSwitchContext ?? true }
        set { typingAutoSwitchContext = newValue }
    }

    var activeTypingMixedEnglish: Bool {
        get { typingMixedEnglish ?? true }
        set { typingMixedEnglish = newValue }
    }

    var activeTypingFuzzyPinyin: Bool {
        get { typingFuzzyPinyin ?? false }
        set { typingFuzzyPinyin = newValue }
    }

    var activeTypingHeightPreset: NBTypingHeightPreset {
        get { typingHeightPreset ?? .standard }
        set { typingHeightPreset = newValue }
    }

    var activeTypingOneHandedMode: NBOneHandedMode {
        get { typingOneHandedMode ?? .off }
        set { typingOneHandedMode = newValue }
    }

    var activeTypingHapticStrength: NBHapticStrength {
        get { typingHapticStrength ?? (haptics ? .light : .off) }
        set { typingHapticStrength = newValue }
    }

    var activeTypingClipboardPrompt: Bool {
        get { typingClipboardPrompt ?? true }
        set { typingClipboardPrompt = newValue }
    }

    var activeAIProviderMode: NBAIProviderMode {
        get { aiProviderMode ?? .auto }
        set { aiProviderMode = newValue }
    }

    var activeAIBaseURL: String {
        get {
            let raw = (aiBaseURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? "https://api.deepseek.com/v1" : raw
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            aiBaseURL = trimmed.isEmpty ? nil : trimmed
        }
    }

    var activeAIModel: String {
        get {
            let raw = (aiModel ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return raw.isEmpty ? "deepseek-flash" : raw
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            aiModel = trimmed.isEmpty ? nil : trimmed
        }
    }

    var activeAIIncludeClipboard: Bool {
        get { aiIncludeClipboard ?? true }
        set { aiIncludeClipboard = newValue }
    }

    var activeAISceneRulesEnabled: Bool {
        get { aiSceneRulesEnabled ?? true }
        set { aiSceneRulesEnabled = newValue }
    }

    var activeSkin: NBKeyboardSkin {
        keyboardSkin ?? .default
    }

    var activeDefaultSkinStyle: NBDefaultSkinStyle {
        get { defaultSkinStyle ?? .default }
        set { defaultSkinStyle = newValue }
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
        gestureCustomTexts = nil
    }

    func customText(for gesture: NBGestureKind) -> String {
        gestureCustomTexts?[gesture.rawValue] ?? ""
    }

    mutating func setCustomText(_ text: String, for gesture: NBGestureKind) {
        var map = gestureCustomTexts ?? [:]
        let trimmed = text
        if trimmed.isEmpty {
            map.removeValue(forKey: gesture.rawValue)
        } else {
            map[gesture.rawValue] = trimmed
        }
        gestureCustomTexts = map.isEmpty ? nil : map
    }

    var enabledGestureCount: Int {
        NBGestureKind.allCases.filter { action(for: $0) != .none }.count
    }

    /// 仅包含网络与引擎相关字段，用于连接探测防竞态（不受 lastSyncedAt 影响）。
    var connectionKey: String {
        "\(usesGateway)|\(gatewayOrigin ?? "")|\(usesSSH)|\(serverHost)|\(serverPort)|\(polishPort)|\(transcribePort)|\(polishProvider.rawValue)"
    }

    var asrURL: URL? {
        if usesGateway { return gatewayURL("stream") }
        if usesSSH { return NBRemote.shared.url(6016) }
        let host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        if host.hasPrefix("ws://") || host.hasPrefix("wss://") {
            return URL(string: host)
        }
        return URL(string: "ws://\(host):\(serverPort)")
    }

    func polishURL(path: String, localOnly: Bool = false) -> URL? {
        let flash = !localOnly && polishProvider == .flash
        if usesGateway {
            let status = path == "/health" || path.hasSuffix("/status")
            return gatewayURL((flash ? "flash" : "local") + (status ? "/status" : ""))
        }
        if usesSSH { return NBRemote.shared.url(flash ? 6018 : 6017, path: path) }
        let host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        let port = flash ? transcribePort : polishPort
        if host.hasPrefix("http://") || host.hasPrefix("https://") {
            return URL(string: host.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path)
        }
        return URL(string: "http://\(host):\(port)\(path)")
    }

    /// 服务端 DeepSeek V4 Flash AI 转发地址（复用已放行的 /nb/v2/flash 与 /nb/polish/flash 通道，V2 公网与 SSH/局域网开箱即通）
    func aiProxyURL(status: Bool = false) -> URL? {
        let path = status ? "/nb/polish/flash/status" : "/nb/polish/flash"
        if usesGateway {
            return gatewayURL(status ? "flash/status" : "flash")
        }
        if usesSSH {
            return NBRemote.shared.url(6018, path: path)
        }
        let host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        if host.hasPrefix("http://") || host.hasPrefix("https://") {
            return URL(string: host.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path)
        }
        return URL(string: "http://\(host):\(transcribePort)\(path)")
    }

    var syncProfileURL: URL? {
        guard !encryptedRemote, independentProfile != true else { return nil }
        let host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        if host.hasPrefix("http://") || host.hasPrefix("https://") {
            return URL(string: host.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/nb/sync/profile")
        }
        return URL(string: "http://\(host):\(syncPort)/nb/sync/profile")
    }

    var syncFeedbackURL: URL? {
        guard !encryptedRemote, independentProfile != true else { return nil }
        let host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        if host.hasPrefix("http://") || host.hasPrefix("https://") {
            return URL(string: host.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/nb/sync/feedback")
        }
        return URL(string: "http://\(host):\(syncPort)/nb/sync/feedback")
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
            if cfg.useSSH == nil && NBRemote.provisioned {
                cfg.useSSH = true
                cfg.save()
            }
            return cfg
        }
        var initial = NBConfig()
        if NBRemote.provisioned { initial.useSSH = true }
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

    /// 将 AI 确认沉淀的人名/专名自动补充进热词表（去重），从 ASR 识别源头提高命中率。
    static func addIfMissing(_ words: [String]) {
        let existing = Set(hotwords().map { $0.lowercased() })
        let additions = words
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 && $0.count <= 16 && !existing.contains($0.lowercased()) }
        guard !additions.isEmpty else { return }
        var raw = loadRaw()
        if !raw.isEmpty && !raw.hasSuffix("\n") { raw += "\n" }
        for w in additions {
            raw += w + "\n"
        }
        saveRaw(raw)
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

    /// 从「人名 / 角色」小节提取登记的标准名称，供 PolishFidelity 放行同槽位近音纠错（纯后台护栏，不展示在 UI）。
    static func entityNames(from memory: String) -> [String] {
        var inPeople = false
        var seen = Set<String>()
        var out: [String] = []
        let quotedRegex = try? NSRegularExpression(pattern: #"「([^」]{1,12})」"#)
        // 切掉「不要写成 / 易误识别为 / 容易听错成 / 不是」等反例片段，避免把错字放进白名单
        let negativeTailRegex = try? NSRegularExpression(
            pattern: #"[，,（(\s]*(?:不要写成|别写成|不要写|易误识别为|容易误识别为|容易听错成|容易写成|常听错为|不是)[\s\S]*$"#
        )
        for rawLine in memory.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                inPeople = line.contains("人名") || line.contains("人物") || line.contains("角色")
                continue
            }
            let positivePart: String
            if let neg = negativeTailRegex {
                positivePart = neg.stringByReplacingMatches(
                    in: line,
                    range: NSRange(location: 0, length: (line as NSString).length),
                    withTemplate: ""
                )
            } else {
                positivePart = line
            }
            if let regex = quotedRegex {
                let ns = positivePart as NSString
                for m in regex.matches(in: positivePart, range: NSRange(location: 0, length: ns.length)) {
                    let token = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if token.count >= 1, seen.insert(token.lowercased()).inserted {
                        out.append(token)
                    }
                }
            }
            guard inPeople else { continue }
            var body = positivePart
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

    /// 将 AI 提炼的记忆条目追加保存，并确保落在受保真护栏识别的标题下。
    static func appendEntry(_ rawEntry: String) {
        let trimmed = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let normalized = (trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ")) ? trimmed : "- \(trimmed)"
        var current = loadRaw()
        if current.contains(normalized) { return }
        if !current.contains("# 常用人名与习惯") && !current.contains("人名") {
            if !current.isEmpty && !current.hasSuffix("\n") { current += "\n" }
            if !current.isEmpty { current += "\n" }
            current += "# 常用人名与习惯\n"
        } else if !current.isEmpty && !current.hasSuffix("\n") {
            current += "\n"
        }
        current += normalized + "\n"
        saveRaw(current)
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
    let tailMs: Int?
    let serverMs: Int?
    let asrMs: Int?
    let polishMs: Int?
    let totalMs: Int?
    let transfer: NBVoiceTransfer?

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

    // Dictation and full-text edits share the same read/modify/write queue.
    private static let writer = DispatchQueue(label: "nb.history.write", qos: .utility)

    static func enqueueAppend(
        raw: String,
        final: String,
        providerTag: String,
        note: String,
        tailMs: Int? = nil,
        serverMs: Int? = nil,
        asrMs: Int? = nil,
        polishMs: Int? = nil,
        totalMs: Int? = nil,
        transfer: NBVoiceTransfer? = nil
    ) {
        let trimmed = final.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let item = NBHistoryItem(
            id: UUID(), date: Date(), raw: raw, final: trimmed,
            providerTag: providerTag, note: note, tailMs: tailMs,
            serverMs: serverMs, asrMs: asrMs, polishMs: polishMs, totalMs: totalMs, transfer: transfer
        )
        writer.async {
            var items = load()
            items.insert(item, at: 0)
            save(Array(items.prefix(maxItems)))
        }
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

    static func pullFromMac(config: NBConfig, persist: Bool = true, completion: @escaping (Swift.Result<Result, Error>) -> Void) {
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
            if persist {
                if !hotwords.isEmpty { NBHotwordsStore.saveRaw(hotwords) }
                if !memory.isEmpty { NBMemoryStore.saveRaw(memory) }
                next.save()
            }
            DispatchQueue.main.async {
                completion(.success(Result(hotwords: hotwords, memory: memory, updatedConfig: next)))
            }
        }.resume()
    }

    /// 反向回传：将手机端已确认发送的改稿学习样本与新采纳的记忆条目同步回 Mac
    static func pushFeedback(
        config: NBConfig,
        edits: [NBEditFeedbackItem],
        memoryLines: [String],
        completion: @escaping (Bool) -> Void
    ) {
        guard let url = config.syncFeedbackURL else {
            DispatchQueue.main.async { completion(false) }
            return
        }
        let iso = ISO8601DateFormatter()
        let editDicts: [[String: Any]] = edits.map {
            [
                "time": iso.string(from: $0.date),
                "before": $0.before,
                "instruction": $0.instruction,
                "after": $0.after
            ]
        }
        let payload: [String: Any] = [
            "edits": editDicts,
            "memoryLines": memoryLines
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 4
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        URLSession.shared.dataTask(with: req) { data, response, err in
            let ok = err == nil && (response as? HTTPURLResponse)?.statusCode == 200
                && (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["status"] as? String == "ok")
            DispatchQueue.main.async { completion(ok) }
        }.resume()
    }
}

// MARK: - 手机端改稿自学习与记忆建议闭环（复用桌面端 EditLearner 词级纠错提取逻辑）

struct NBEditFeedbackItem: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let before: String
    let instruction: String
    let after: String
    var syncedToMac: Bool
}

struct NBMemorySuggestion: Codable, Identifiable, Equatable {
    var id: String { key }
    let wrong: String
    let right: String
    let count: Int
    var key: String { "\(wrong.lowercased())=>\(right)" }
}

enum NBLearningStore {
    private static let stopHan = Set("的了是在把和也都就这那呢吗吧啊哦嗯呃与及或并被让给对从到向为有没不很更最")
    private static let sentenceBreaks = CharacterSet(charactersIn: "。！？!?；;\r\n")
    private static let trimChars = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "，,、。！？!?；;：:\"'“”‘’()（）[]【】"))
    private static let creativePattern = #"文艺|火星文|古风|诗意|幽默|风趣|俏皮|浪漫|翻译|英文|英语|日语|日文|韩语|法语|德语|小红书|朋友圈|分点|分段|总结|扩写"#

    static func loadFeedbacks() -> [NBEditFeedbackItem] {
        NBSharedStore.ensureDirectory()
        guard let data = try? Data(contentsOf: NBSharedStore.editFeedbackURL),
              let items = try? JSONDecoder().decode([NBEditFeedbackItem].self, from: data) else {
            return []
        }
        return items
    }

    private static func saveFeedbacks(_ items: [NBEditFeedbackItem]) {
        NBSharedStore.ensureDirectory()
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: NBSharedStore.editFeedbackURL, options: .atomic)
        }
    }

    static func recordConfirmedEdit(before: String, instruction: String, after: String) {
        let b = before.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = after.trimmingCharacters(in: .whitespacesAndNewlines)
        let inst = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b.isEmpty, !a.isEmpty, b != a else { return }

        var items = loadFeedbacks()
        items.insert(
            NBEditFeedbackItem(id: UUID(), date: Date(), before: b, instruction: inst, after: a, syncedToMac: false),
            at: 0
        )
        if items.count > 120 { items = Array(items.prefix(120)) }
        saveFeedbacks(items)
    }

    static func unsyncedFeedbacks() -> [NBEditFeedbackItem] {
        loadFeedbacks().filter { !$0.syncedToMac }
    }

    static func markSynced(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        var items = loadFeedbacks()
        for i in items.indices where ids.contains(items[i].id) {
            items[i].syncedToMac = true
        }
        saveFeedbacks(items)
    }

    static func loadIgnoredKeys() -> Set<String> {
        guard let data = try? Data(contentsOf: NBSharedStore.ignoredSuggestionsURL),
              let list = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Set(list)
    }

    static func ignoreSuggestion(key: String) {
        var set = loadIgnoredKeys()
        set.insert(key)
        NBSharedStore.ensureDirectory()
        if let data = try? JSONEncoder().encode(Array(set)) {
            try? data.write(to: NBSharedStore.ignoredSuggestionsURL, options: .atomic)
        }
    }

    /// 从已确认发送的改稿样本中提取值得沉淀到个人记忆的局部词级纠错建议（自动过滤一次性创意改写与已有记忆）。
    static func pendingSuggestions(memoryText: String, hotwordsText: String, limit: Int = 5) -> [NBMemorySuggestion] {
        let ignored = loadIgnoredKeys()
        var counts: [String: (wrong: String, right: String, count: Int)] = [:]

        for item in loadFeedbacks() {
            // 过滤明显的一次性风格/翻译/结构重写，只保留真实专名/用词纠错
            if item.instruction.range(of: creativePattern, options: .regularExpression) != nil {
                continue
            }
            guard let pair = extractCorrection(typed: item.before, final: item.after) else { continue }
            let key = "\(pair.wrong.lowercased())=>\(pair.right)"
            if ignored.contains(key) { continue }
            if memoryText.contains(pair.right) || hotwordsText.localizedCaseInsensitiveContains(pair.right) { continue }
            let cur = counts[key]
            counts[key] = (pair.wrong, pair.right, (cur?.count ?? 0) + 1)
        }

        return counts.values
            .map { NBMemorySuggestion(wrong: $0.wrong, right: $0.right, count: $0.count) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.right.count > $1.right.count }
            .prefix(limit)
            .map { $0 }
    }

    /// 精确复用桌面端 EditLearner.extractCorrection 词级 diff 算法。
    static func extractCorrection(typed: String, final: String) -> (wrong: String, right: String)? {
        let a = Array(typed.trimmingCharacters(in: .whitespacesAndNewlines))
        let b = Array(final.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !a.isEmpty, !b.isEmpty, a != b else { return nil }

        var p = 0
        while p < a.count, p < b.count, a[p] == b[p] { p += 1 }
        var sa = a.count, sb = b.count
        while sa > p, sb > p, a[sa - 1] == b[sb - 1] { sa -= 1; sb -= 1 }

        func isASCIIWord(_ c: Character) -> Bool {
            c.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") }
        }
        while p > 0, (p < a.count && isASCIIWord(a[p]) || p < b.count && isASCIIWord(b[p]) || isASCIIWord(a[p - 1])) && isASCIIWord(a[p - 1]) {
            p -= 1
        }
        while sa < a.count, sb < b.count, isASCIIWord(a[sa]) && isASCIIWord(b[sb]) {
            sa += 1; sb += 1
        }

        func isContentHan(_ c: Character) -> Bool {
            c.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) } && !stopHan.contains(c)
        }
        if sa - p == 1, sb - p == 1, isContentHan(a[p]), isContentHan(b[p]) {
            if sa < a.count, sb < b.count, a[sa] == b[sb], isContentHan(a[sa]) {
                sa += 1; sb += 1
            } else if p > 0, isContentHan(a[p - 1]) {
                p -= 1
            }
        }

        let wrong = String(a[p..<sa]).trimmingCharacters(in: trimChars)
        let right = String(b[p..<sb]).trimmingCharacters(in: trimChars)
        guard wrong.count >= 2, wrong.count <= 12,
              right.count >= 2, right.count <= 20,
              wrong != right else { return nil }
        if wrong.rangeOfCharacter(from: sentenceBreaks) != nil || right.rangeOfCharacter(from: sentenceBreaks) != nil { return nil }
        if wrong.filter({ $0 == " " }).count > 2 || right.filter({ $0 == " " }).count > 2 { return nil }
        if a.count >= 8, b.count >= 8, min(wrong.count, right.count) >= 4,
           Double(wrong.count) / Double(a.count) > 0.65, Double(right.count) / Double(b.count) > 0.65 {
            return nil
        }
        return (wrong, right)
    }
}
