import AudioToolbox
import CoreText
import UIKit

/// 补充打字键盘的对外事件代理（由 KeyboardViewController 承接上屏、删字、移光标、切回语音与打开设置）
protocol NBTypingKeyboardDelegate: AnyObject {
    func typingKeyboardDidRequestVoiceMode(_ view: NBTypingKeyboardView)
    func typingKeyboardDidRequestOpenSettings(_ view: NBTypingKeyboardView)
    func typingKeyboardDidRequestDismiss(_ view: NBTypingKeyboardView)
    func typingKeyboard(_ view: NBTypingKeyboardView, didInsertText text: String)
    func typingKeyboard(_ view: NBTypingKeyboardView, didInsertPairedText text: String, cursorOffset: Int)
    func typingKeyboard(_ view: NBTypingKeyboardView, didReplaceWordOfLength length: Int, with text: String)
    func typingKeyboardDidBackspace(_ view: NBTypingKeyboardView)
    func typingKeyboardBeginDelete(_ view: NBTypingKeyboardView) -> (() -> Void)?
    func typingKeyboardInsertionAnchor(_ view: NBTypingKeyboardView, after text: String) -> Int?
    func typingKeyboard(_ view: NBTypingKeyboardView, didMoveCursorBy offset: Int)
    func typingKeyboardDidReturn(_ view: NBTypingKeyboardView)
    func typingKeyboard(_ view: NBTypingKeyboardView, didChangeLayout layout: NBTypingLayout)
    func typingKeyboard(_ view: NBTypingKeyboardView, didChangeOneHandedMode mode: NBOneHandedMode)
    func typingKeyboard(_ view: NBTypingKeyboardView, didPasteClipboard text: String)
    func typingKeyboardDidBeginSpaceVoice(_ view: NBTypingKeyboardView)
    func typingKeyboard(_ view: NBTypingKeyboardView, didUpdateSpaceVoiceCancelling cancelling: Bool)
    func typingKeyboard(_ view: NBTypingKeyboardView, didEndSpaceVoiceCancelled cancelled: Bool)
}

/// 按宿主实际给出的高度排版，语音、打字和符号页共用相同的上下边界。
struct NBKeyboardMetrics: Equatable {
    let inlinePreedit: Bool
    let headerHeight: CGFloat
    let toolbarOffsetY: CGFloat
    let bottomInset: CGFloat
    let bottomKeyHeight: CGFloat
    let rowSpacing: CGFloat
    static let sideInset: CGFloat = 6
    static let returnWidth: CGFloat = 76
    static let clipboardHeight: CGFloat = 32

    init(height: CGFloat) {
        let h = height > 0 ? height : NBTypingHeightPreset.standard.portraitHeight
        inlinePreedit = h < 240
        headerHeight = inlinePreedit ? 52 : 64
        toolbarOffsetY = inlinePreedit ? 0 : -6
        bottomInset = inlinePreedit ? 5 : 8
        rowSpacing = inlinePreedit ? 4 : (h < 280 ? 8 : 10)
        let available = h - headerHeight - 2 - bottomInset - 3 * rowSpacing
        bottomKeyHeight = inlinePreedit ? 34 : min(48, max(42, (available / 4).rounded()))
    }
}

/// 原生精工补充打字键盘（v2）：
/// - 性能：UICollectionView 候选词复用池 + 后台异步预热 Rime + 按压 0ms 触觉/听觉响应
/// - 手感：集中式触摸路由（双指快打 Rollover + 滑键改选 + 26 键上滑直出数字/符号 + T9 上滑直出数字）
/// - 提效：空格键左右滑移光标、退格左滑整词/清空删除、分段加速连删、双击空格出句号、英文句首自动大写
/// - 场景：独立数字九宫格面板、单手模式（左/右缩进）、深浅色 Liquid Glass 自适应
final class NBTypingKeyboardView: UIView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
    weak var delegate: NBTypingKeyboardDelegate?

    var skin: NBKeyboardSkin = .default {
        didSet {
            clipboardBanner.skin = skin
            applyTheme()
        }
    }

    var hapticStrength: NBHapticStrength = .light
    var keySoundEnabled: Bool = false
    var keyPopupEnabled: Bool = true
    var swipeUpSymbolsEnabled: Bool = true
    private var showSwipeHints = true
    var spaceTrackpadEnabled: Bool = true
    var doubleSpacePeriodEnabled: Bool = true
    var autoCapitalizeEnabled: Bool = true
    var clipboardPromptEnabled: Bool = true
    private(set) var oneHandedMode: NBOneHandedMode = .off

    private(set) var layout: NBTypingLayout = .qwertyZh
    private var preferredChineseLayout: NBTypingLayout = .qwertyZh
    private var isSensitiveField = false
    private var allowsCapitalization = true

    private enum PanelPage {
        case letters
        case symbols1
        case symbols2
        case numberPad
    }

    // 各种键面只需四种排布。中英文、两页符号和上滑提示都能原地更新。
    private enum GridKind { case qwerty, t9, symbols, numberPad }

    private struct GridConfiguration: Equatable {
        let layout: NBTypingLayout
        let page: PanelPage
        let sensitive: Bool
        let swipeEnabled: Bool
        let showHints: Bool

        var kind: GridKind {
            switch page {
            case .letters: return layout.isT9 ? .t9 : .qwerty
            case .symbols1, .symbols2: return .symbols
            case .numberPad: return .numberPad
            }
        }
    }

    @MainActor private final class KeyGrid {
        let root = UIStackView()
        var top: NSLayoutConstraint?
        var rows: [UIStackView] = []
        var bottomHeight: NSLayoutConstraint?
        var keys: [NBTypingKeyButton] = []
        var language: NBTypingKeyButton?
        var space: NBTypingKeyButton?
        var enter: NBTypingKeyButton?
        var symbolToggle: NBTypingKeyButton?
    }

    private var grids: [GridKind: KeyGrid] = [:]
    private var gridConfiguration: GridConfiguration?
    private var grid = KeyGrid()

    private enum ShiftState {
        case lower
        case upperOnce
        case capsLock
    }

    private var panelPage: PanelPage = .letters
    private var shiftState: ShiftState = .lower
    private var lastShiftTapTime: TimeInterval = 0
    private var lastSpaceTapTime: TimeInterval = 0
    private var lastSpaceAnchor: Int?
    private var isCandidateDrawerOpen = false
    private var returnTitle = "换行"
    private var returnIcon: UIImage?
    private var returnProminent = false
    enum VoiceRibbonMode: Equatable {
        case hidden
        case listening
        case cancelling
        case processing
    }

    private var isTrackpadHintVisible = false
    private var voiceRibbonMode: VoiceRibbonMode = .hidden
    private var currentEnglishPrefix: String = ""

    private var metrics = NBKeyboardMetrics(height: 0)

    // 引擎：英文原生 UITextChecker + 中文 librime（雾凇裁剪词库 26 键与九宫格 T9）
    private let englishEngine = NBEnglishInputEngine()
    private let qwertyZhEngine = NBRimeInputEngine(isT9: false)
    private let t9ZhEngine = NBRimeInputEngine(isT9: true)

    private var activeEngine: NBInputEngine {
        switch layout {
        case .qwertyEn: return englishEngine
        case .qwertyZh: return qwertyZhEngine
        case .t9Zh: return t9ZhEngine
        }
    }

    private var displayedCandidates: [NBCandidateItem] = []
    private var candidateWidthCache: [String: CGFloat] = [:]
    private var hasMoreCandidates = false
    private var candidateGeneration = 0
    private var pendingPageGeneration: Int?
    private var pressedCandidate: (view: UICollectionView, path: IndexPath, generation: Int)?
    private var drawerEntry: (generation: Int, stripX: CGFloat, drawerY: CGFloat)?
    private var headerHeight: NSLayoutConstraint!
    private var toolbarLeftCenterY: NSLayoutConstraint!
    private var toolbarRightCenterY: NSLayoutConstraint!
    private var toolbarClipboardCenterY: NSLayoutConstraint!
    private var gridBottom: NSLayoutConstraint!

    // 顶栏（工具栏态 / 候选词态 / 光标移动提示态）
    private let topBar = UIView()
    private let toolbarContainer = UIView()
    private let quickBar = UIStackView()
    private var quickExpiry: DispatchWorkItem?
    private var quickAnchor: (suffix: String, fingerprint: Int)?
    private let leftModesStack = UIStackView()
    private let voiceBackButton = NBToolbarIconButton()
    private let qwertyModeButton = NBToolbarIconButton()
    private let t9ModeButton = NBToolbarIconButton()
    let clipboardBanner = NBClipboardBannerView()
    private let rightActionsStack = UIStackView()
    private let settingsButton = NBToolbarIconButton()
    private let dismissButton = NBToolbarIconButton()
    private let trackpadHintLabel = UILabel()
    private let voiceParticleRibbon = NBVoiceParticleRibbonView()

    private let candidateBar = UIView()
    private let composingLabel = NBPreeditView(frame: .zero)
    private let noMatchHint = UILabel()
    private var voiceStartGeneration: Int?
    private var navigatingComposition = false
    private var preeditCenter: NSLayoutConstraint!
    private var inlinePreeditWidth: NSLayoutConstraint!
    private var candidateCenter: NSLayoutConstraint!
    private var candidateLeading: NSLayoutConstraint!
    private var inlineCandidateLeading: NSLayoutConstraint!
    private var candidateCollectionView: UICollectionView!
    private let expandCandidatesButton = UIButton(type: .system)
    private let expandDivider = UIView()

    // 单手模式包装 + 主键区集中式触摸路由容器
    private let gridAreaHost = UIView()
    private let oneHandedSideBar = UIStackView()
    private let oneHandedExpandButton = NBToolbarIconButton()
    private let oneHandedFlipButton = NBToolbarIconButton()
    private let keyGridRouter = NBKeyGridRouterView()
    private var gridLeadingConstraint: NSLayoutConstraint!
    private var gridTrailingConstraint: NSLayoutConstraint!
    private var sideBarLeadingConstraint: NSLayoutConstraint!
    private var sideBarTrailingConstraint: NSLayoutConstraint!

    // 展开时用一张连续网格替换横条和键区，保留顶部拼音与收起键。
    private let candidateDrawer = UIView()
    private var drawerTop: NSLayoutConstraint!
    private var candidateDrawerCollectionView: UICollectionView!
    private let drawerActions = UIStackView()
    private let drawerPrevious = UIButton(type: .system)
    private let drawerNext = UIButton(type: .system)
    private let drawerBackspace = UIButton(type: .system)

    // 按压放大气泡（抬手滞留 55ms，给快打清晰的视觉确认）
    private let keyPopup = NBKeyPopupView()
    private var popupHideWorkItem: DispatchWorkItem?

    // 动态键引用
    private var letterButtons: [(button: NBTypingKeyButton, lower: String)] = []
    private var shiftButton: NBTypingKeyButton?
    private var spaceButtonRef: NBTypingKeyButton? { grid.space }
    private var returnButtonRef: NBTypingKeyButton? { grid.enter }
    private var t9SyllableScroll: NBSyllableScrollView?
    private var t9SyllableStack: UIStackView?
    private var t9SideButtonPool: [UIButton] = []
    private var t9SideCurrentItems: [String] = []
    private var t9SideIsSyllableMode: Bool = false
    private var t9SeparatorButton: NBTypingKeyButton?

    // 退格长按分段加速
    private var deleteStartedInComposition = false
    private var extendDeletion: (() -> Void)?
    private var restoreOnClear: (() -> Void)?
    private var deleteDidRepeat = false
    private var deleteRepeatTimer: Timer?
    private var deleteHoldStartedAt: TimeInterval = 0
    private var deleteRepeatInterval: TimeInterval = 0.075

    // 震动生成器（.rigid 低强度打出清脆干爽的机械确认感，提前 prepare 消除首次延迟）
    private let impactSoft = UIImpactFeedbackGenerator(style: .rigid)
    private let impactLight = UIImpactFeedbackGenerator(style: .rigid)
    private let impactMedium = UIImpactFeedbackGenerator(style: .medium)
    private let selectionFeedback = UISelectionFeedbackGenerator()

    // 26 键上滑映射表（借鉴仓输入法：第一排 1-0，中下排高频符号）
    private static let zhSwipeUpMap: [String: String] = [
        "q": "1", "w": "2", "e": "3", "r": "4", "t": "5",
        "y": "6", "u": "7", "i": "8", "o": "9", "p": "0",
        "a": "@", "s": "#", "d": "¥", "f": "%", "g": "&",
        "h": "*", "j": "（", "k": "）", "l": "：",
        "z": "？", "x": "！", "c": "、", "v": "—", "b": "～",
        "n": "；", "m": "。",
    ]

    private static let enSwipeUpMap: [String: String] = [
        "q": "1", "w": "2", "e": "3", "r": "4", "t": "5",
        "y": "6", "u": "7", "i": "8", "o": "9", "p": "0",
        "a": "@", "s": "#", "d": "$", "f": "%", "g": "&",
        "h": "*", "j": "(", "k": ")", "l": ":",
        "z": "?", "x": "!", "c": ",", "v": "-", "b": "_",
        "n": ";", "m": ".",
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
        setupRouterCallbacks()
        // 语音页不预建默认 26 键。首次进入打字时由 setLayout 装载实际键面。
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: NBTypingKeyboardView, _) in
            self.applyTheme()
            self.updateSpaceKeyVoiceVisual()
        }
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        stopDeleteRepeat()
    }

    // MARK: - 公开控制与配置同步

    func applyConfig(_ config: NBConfig) {
        preferredChineseLayout = config.preferredChineseLayout
        hapticStrength = config.activeTypingHapticStrength
        keySoundEnabled = config.activeTypingKeySound
        keyPopupEnabled = config.activeTypingKeyPopup
        let swipeChanged = swipeUpSymbolsEnabled != config.activeTypingSwipeUpSymbols
            || showSwipeHints != config.activeTypingShowSwipeHints
        swipeUpSymbolsEnabled = config.activeTypingSwipeUpSymbols
        showSwipeHints = config.activeTypingShowSwipeHints
        spaceTrackpadEnabled = config.activeTypingSpaceTrackpad
        doubleSpacePeriodEnabled = config.activeTypingDoubleSpacePeriod
        autoCapitalizeEnabled = config.activeTypingAutoCapitalize
        clipboardPromptEnabled = config.activeTypingClipboardPrompt
        qwertyZhEngine.mixedEnglishEnabled = config.activeTypingMixedEnglish
        qwertyZhEngine.fuzzyPinyinEnabled = config.activeTypingFuzzyPinyin
        t9ZhEngine.fuzzyPinyinEnabled = config.activeTypingFuzzyPinyin

        keyGridRouter.swipeUpEnabled = swipeUpSymbolsEnabled
        keyGridRouter.spaceTrackpadEnabled = spaceTrackpadEnabled

        if oneHandedMode != config.activeTypingOneHandedMode {
            oneHandedMode = config.activeTypingOneHandedMode
            updateOneHandedConstraints(animated: false)
        }
        if swipeChanged && panelPage == .letters && gridConfiguration != nil {
            rebuildKeyGrid()
        }
        if !clipboardPromptEnabled {
            clipboardBanner.isHidden = true
        }
        prepareHaptics()
    }

    func setInputTraits(sensitive: Bool, allowsCapitalization: Bool) {
        if sensitive && !isSensitiveField {
            clearQuickActions()
            hideKeyPopup()
            currentEnglishPrefix = ""
            englishEngine.reset()
        }
        isSensitiveField = sensitive
        self.allowsCapitalization = allowsCapitalization
    }

    func setLayout(_ requestedLayout: NBTypingLayout, numberPad: Bool = false, notify: Bool = false, animated: Bool = false) {
        clearQuickActions()
        let newLayout: NBTypingLayout = isSensitiveField ? .qwertyEn : requestedLayout
        if layout != newLayout {
            activeEngine.reset()
            layout = newLayout
        }
        panelPage = numberPad ? .numberPad : .letters
        shiftState = .lower
        lastShiftTapTime = 0
        lastSpaceTapTime = 0
        setCandidateDrawer(open: false)
        updateLayoutSegmentUI()
        rebuildKeyGrid(animated: animated)
        refreshCandidateUI()
        if newLayout.isChinese && !numberPad {
            NBRimeInputEngine.prewarmAsync(isT9: newLayout.isT9)
        }
        if notify && !isSensitiveField {
            if newLayout.isChinese { preferredChineseLayout = newLayout }
            delegate?.typingKeyboard(self, didChangeLayout: newLayout)
        }
    }

    func updateReturnKey(title: String, prominent: Bool, icon: UIImage?) {
        guard returnTitle != title || returnProminent != prominent || returnIcon != icon else { return }
        returnTitle = title
        returnIcon = icon
        returnProminent = prominent
        updateCompositionKeys()
    }

    private func updateCompositionKeys() {
        let composing = layout.isChinese && activeEngine.state.isComposing
        let title = composing ? (layout.isT9 ? "数字" : "拼音") : returnTitle
        let icon = composing ? nil : returnIcon
        returnButtonRef?.setImage(icon, for: .normal)
        returnButtonRef?.setTitle(icon == nil ? title : nil, for: .normal)
        returnButtonRef?.accessibilityLabel = title
        returnButtonRef?.isPrimaryProminent = !composing && returnProminent
        var spaceTitle = layout.isChinese ? "空格" : "space"
        if composing {
            if !activeEngine.state.candidates.isEmpty { spaceTitle = "选首词" }
            else if layout.isT9 { spaceTitle = "待选" }
        }
        spaceButtonRef?.updateSpaceTitle(spaceTitle)
        returnButtonRef?.applyPalette(palette())
    }

    func updateEnglishContext(beforeInput: @autoclosure () -> String?) {
        guard layout == .qwertyEn, panelPage == .letters, !isSensitiveField else { return }
        let context = beforeInput()
        let wordChars = (context ?? "").reversed().prefix(while: { $0.isASCII && $0.isLetter })
        currentEnglishPrefix = String(wordChars.reversed()).lowercased()
        englishEngine.updateContext(beforeInput: context)
        applyAutoCapitalizationIfNeeded(beforeInput: context)
        refreshCandidateUI()
    }

    func updateVoiceRibbon(mode: VoiceRibbonMode, errorNotice: String? = nil, obscured: Bool = false) {
        if mode != .hidden && voiceRibbonMode == .hidden {
            voiceStartGeneration = hasPendingChinese ? candidateGeneration : nil
            clearQuickActions()
        } else if mode == .hidden {
            voiceStartGeneration = nil
        }
        voiceRibbonMode = mode

        if let errorNotice, !errorNotice.isEmpty {
            guard !isTrackpadHintVisible else { return }
            voiceParticleRibbon.setMode(.hidden)
            trackpadHintLabel.text = errorNotice
            trackpadHintLabel.textColor = .systemRed
            trackpadHintLabel.isHidden = false
            toolbarContainer.isHidden = true
            candidateBar.isHidden = true
            setCandidateDrawer(open: false)
            updateSpaceKeyVoiceVisual()
            return
        }

        switch mode {
        case .hidden:
            voiceParticleRibbon.setMode(.hidden)
            if !isTrackpadHintVisible {
                trackpadHintLabel.isHidden = true
                refreshCandidateUI()
            }
        case .listening, .cancelling, .processing:
            toolbarContainer.isHidden = true
            candidateBar.isHidden = true
            setCandidateDrawer(open: false)
            trackpadHintLabel.isHidden = true
            voiceParticleRibbon.setMode(obscured ? .hidden : mode)
        }

        updateSpaceKeyVoiceVisual()
    }

    func updateVoiceLevel(_ level: Float) {
        guard voiceRibbonMode == .listening else { return }
        voiceParticleRibbon.targetLevel = CGFloat(max(0, min(1, level)))
    }

    private func updateSpaceKeyVoiceVisual() {
        guard let space = spaceButtonRef else { return }
        let pal = palette()
        let dark = traitCollection.userInterfaceStyle == .dark
        // 保持空格键文字不变，仅做极克制的素雅微边反馈
        switch voiceRibbonMode {
        case .hidden:
            space.applyPalette(pal)
            space.layer.borderWidth = 0
            space.layer.borderColor = UIColor.clear.cgColor
        case .listening:
            space.applyPalette(pal)
            space.layer.borderWidth = 1.2
            space.layer.borderColor = (dark
                ? UIColor(red: 0.49, green: 0.82, blue: 0.99, alpha: 0.42)
                : UIColor(red: 0.23, green: 0.51, blue: 0.96, alpha: 0.34)).cgColor
        case .cancelling:
            space.applyPalette(pal)
            space.layer.borderWidth = 1.2
            space.layer.borderColor = UIColor.systemRed.withAlphaComponent(0.58).cgColor
        case .processing:
            space.applyPalette(pal)
            space.layer.borderWidth = 1.0
            space.layer.borderColor = (dark
                ? UIColor(red: 0.49, green: 0.82, blue: 0.99, alpha: 0.26)
                : UIColor(red: 0.23, green: 0.51, blue: 0.96, alpha: 0.22)).cgColor
        }
    }

    func makeDraftRestore() -> (() -> Void)? {
        guard !isSensitiveField, hasPendingChinese,
              let engine = activeEngine as? NBRimeInputEngine,
              let restore = engine.makeCompositionRestore(includingSelectedParts: true) else { return nil }
        return { [weak self, weak engine] in
            guard let self, let engine, self.activeEngine === engine,
                  !self.isSensitiveField, !engine.state.isComposing else { return }
            restore()
            self.refreshCandidateUI()
        }
    }

    func resetComposition() {
        clearQuickActions()
        voiceStartGeneration = nil
        englishEngine.reset()
        qwertyZhEngine.reset()
        t9ZhEngine.reset()
        setCandidateDrawer(open: false)
        hideKeyPopup()
        hideTrackpadHint()
        stopDeleteRepeat()
        keyGridRouter.cancelAllTouches()
        refreshCandidateUI()
    }

    func refreshClipboard(hasFullAccess: Bool) {
        guard clipboardPromptEnabled, quickBar.isHidden else {
            clipboardBanner.isHidden = true
            return
        }
        clipboardBanner.checkForNewClipboard(hasFullAccess: hasFullAccess)
    }

    // MARK: - UI 搭建

    private func setupUI() {
        clipsToBounds = false

        topBar.translatesAutoresizingMaskIntoConstraints = false
        // 铺设肉眼不可见的 0.006 透明度承接层，防止 iOS 键盘扩展合成层对透明区域漏触
        topBar.backgroundColor = UIColor(white: 0.5, alpha: 0.006)
        addSubview(topBar)

        // 1. 顶栏工具条
        toolbarContainer.translatesAutoresizingMaskIntoConstraints = false
        toolbarContainer.backgroundColor = UIColor(white: 0.5, alpha: 0.006)
        topBar.addSubview(toolbarContainer)

        func configureToolbarIcon(_ btn: NBToolbarIconButton, symbol: String, size: CGFloat, weight: UIImage.SymbolWeight = .regular, label: String) {
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.setImage(
                UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight)),
                for: .normal
            )
            btn.accessibilityLabel = label
            let width = btn.widthAnchor.constraint(equalToConstant: 46)
            width.priority = .init(999)
            NSLayoutConstraint.activate([
                width,
                btn.heightAnchor.constraint(equalToConstant: 48),
            ])
        }

        // 顶栏按下高亮、原位松手执行，滑出可取消。
        configureToolbarIcon(voiceBackButton, symbol: "mic", size: 17.5, label: "返回语音输入")
        voiceBackButton.onForgivingTap = { [weak self] in self?.tapVoiceBack() }

        configureToolbarIcon(qwertyModeButton, symbol: "keyboard", size: 17, label: "26 键拼音")
        qwertyModeButton.tag = 0
        qwertyModeButton.onForgivingTap = { [weak self, weak qwertyModeButton] in
            guard let self, let btn = qwertyModeButton else { return }
            self.tapLayoutSegment(btn)
        }

        configureToolbarIcon(t9ModeButton, symbol: "square.grid.3x3", size: 16.5, label: "九宫格拼音")
        t9ModeButton.tag = 1
        t9ModeButton.onForgivingTap = { [weak self, weak t9ModeButton] in
            guard let self, let btn = t9ModeButton else { return }
            self.tapLayoutSegment(btn)
        }

        leftModesStack.axis = .horizontal
        leftModesStack.alignment = .center
        leftModesStack.spacing = 0
        leftModesStack.translatesAutoresizingMaskIntoConstraints = false
        leftModesStack.addArrangedSubview(voiceBackButton)
        leftModesStack.addArrangedSubview(qwertyModeButton)
        leftModesStack.addArrangedSubview(t9ModeButton)

        clipboardBanner.translatesAutoresizingMaskIntoConstraints = false
        clipboardBanner.monochrome = true
        clipboardBanner.onPaste = { [weak self] text in
            guard let self else { return }
            self.clearQuickActions()
            self.delegate?.typingKeyboard(self, didPasteClipboard: text)
        }

        configureToolbarIcon(settingsButton, symbol: "gearshape", size: 16.5, label: "打开设置")
        settingsButton.onForgivingTap = { [weak self] in self?.tapOpenSettings() }

        configureToolbarIcon(dismissButton, symbol: "chevron.down", size: 17, label: "收起键盘")
        dismissButton.onForgivingTap = { [weak self] in self?.tapDismiss() }

        rightActionsStack.axis = .horizontal
        rightActionsStack.alignment = .center
        rightActionsStack.spacing = 0
        rightActionsStack.translatesAutoresizingMaskIntoConstraints = false
        rightActionsStack.addArrangedSubview(settingsButton)
        rightActionsStack.addArrangedSubview(dismissButton)

        toolbarContainer.addSubview(leftModesStack)
        toolbarContainer.addSubview(clipboardBanner)
        toolbarContainer.addSubview(rightActionsStack)
        setupQuickActions()

        // 空格滑移光标提示条与顶栏琴谱
        trackpadHintLabel.translatesAutoresizingMaskIntoConstraints = false
        trackpadHintLabel.text = "◀  滑动移动光标  ▶"
        trackpadHintLabel.font = .systemFont(ofSize: 13, weight: .medium)
        trackpadHintLabel.textAlignment = .center
        trackpadHintLabel.numberOfLines = 2
        trackpadHintLabel.lineBreakMode = .byTruncatingTail
        trackpadHintLabel.isHidden = true
        topBar.addSubview(trackpadHintLabel)

        voiceParticleRibbon.translatesAutoresizingMaskIntoConstraints = false
        voiceParticleRibbon.isHidden = true
        topBar.addSubview(voiceParticleRibbon)

        // 2. 候选词栏（UICollectionView 复用）
        candidateBar.translatesAutoresizingMaskIntoConstraints = false
        candidateBar.isHidden = true
        topBar.addSubview(candidateBar)

        composingLabel.translatesAutoresizingMaskIntoConstraints = false
        disableScrollEdgeBlur(composingLabel)
        composingLabel.onPosition = { [weak self] offset in
            guard let self, let engine = self.activeEngine as? NBRimeInputEngine else { return }
            let changed: Bool
            if self.layout == .t9Zh {
                guard let i = engine.state.lockedSyllableRanges.firstIndex(where: {
                    offset >= $0.location && offset <= NSMaxRange($0)
                }) else { return }
                changed = engine.reopenSyllable(at: i)
            } else {
                changed = engine.setCompositionCaret(at: offset)
            }
            if changed {
                self.hapticSelection()
                self.refreshCandidateUI()
            }
        }
        composingLabel.setContentHuggingPriority(.required, for: .horizontal)
        composingLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        let hLayout = UICollectionViewFlowLayout()
        hLayout.scrollDirection = .horizontal
        hLayout.minimumInteritemSpacing = 0
        hLayout.minimumLineSpacing = 0

        candidateCollectionView = NBCandidateStrip(frame: .zero, collectionViewLayout: hLayout)
        candidateCollectionView.translatesAutoresizingMaskIntoConstraints = false
        candidateCollectionView.backgroundColor = .clear
        candidateCollectionView.showsHorizontalScrollIndicator = false
        candidateCollectionView.alwaysBounceHorizontal = false
        candidateCollectionView.isDirectionalLockEnabled = true
        candidateCollectionView.delaysContentTouches = false
        candidateCollectionView.canCancelContentTouches = true
        candidateCollectionView.dataSource = self
        candidateCollectionView.delegate = self
        candidateCollectionView.register(NBCandidateChipCell.self, forCellWithReuseIdentifier: NBCandidateChipCell.reuseID)
        disableScrollEdgeBlur(candidateCollectionView)

        expandCandidatesButton.translatesAutoresizingMaskIntoConstraints = false
        expandCandidatesButton.setImage(
            dismissButton.image(for: .normal),
            for: .normal
        )
        expandCandidatesButton.accessibilityLabel = "展开候选词"
        expandCandidatesButton.addTarget(self, action: #selector(toggleCandidateDrawer), for: .touchUpInside)
        expandDivider.isUserInteractionEnabled = false
        expandDivider.translatesAutoresizingMaskIntoConstraints = false
        expandDivider.backgroundColor = .separator
        expandCandidatesButton.addSubview(expandDivider)

        candidateBar.addSubview(composingLabel)
        candidateBar.addSubview(candidateCollectionView)
        noMatchHint.translatesAutoresizingMaskIntoConstraints = false
        noMatchHint.isHidden = true
        noMatchHint.text = "继续输入或退格修改"
        noMatchHint.font = .systemFont(ofSize: 15)
        noMatchHint.textColor = DefaultKeys.mutedInk
        candidateBar.addSubview(noMatchHint)
        candidateBar.addSubview(expandCandidatesButton)

        // 3. 单手模式宿主 + 侧边快捷还原栏 + 集中式按键路由容器
        gridAreaHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(gridAreaHost)

        oneHandedSideBar.axis = .vertical
        oneHandedSideBar.alignment = .center
        oneHandedSideBar.distribution = .equalSpacing
        oneHandedSideBar.spacing = 12
        oneHandedSideBar.translatesAutoresizingMaskIntoConstraints = false
        oneHandedSideBar.isHidden = true

        configureToolbarIcon(oneHandedExpandButton, symbol: "arrow.up.left.and.arrow.down.right", size: 15, label: "恢复全宽键盘")
        oneHandedExpandButton.addTarget(self, action: #selector(tapExitOneHanded), for: .touchUpInside)

        configureToolbarIcon(oneHandedFlipButton, symbol: "arrow.left.arrow.right", size: 15, label: "切换单手方向")
        oneHandedFlipButton.addTarget(self, action: #selector(tapFlipOneHanded), for: .touchUpInside)

        oneHandedSideBar.addArrangedSubview(oneHandedExpandButton)
        oneHandedSideBar.addArrangedSubview(oneHandedFlipButton)
        gridAreaHost.addSubview(oneHandedSideBar)

        keyGridRouter.translatesAutoresizingMaskIntoConstraints = false
        keyGridRouter.backgroundColor = UIColor(white: 0.5, alpha: 0.006)
        gridAreaHost.backgroundColor = UIColor(white: 0.5, alpha: 0.006)
        gridAreaHost.addSubview(keyGridRouter)

        // 4. 展开候选词抽屉（UICollectionView 复用网格）
        candidateDrawer.translatesAutoresizingMaskIntoConstraints = false
        candidateDrawer.isHidden = true
        addSubview(candidateDrawer)

        let drawerLayout = NBCandidateDrawerLayout()
        drawerLayout.scrollDirection = .vertical
        drawerLayout.minimumInteritemSpacing = 0
        drawerLayout.minimumLineSpacing = 0
        drawerLayout.sectionInset = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)

        candidateDrawerCollectionView = UICollectionView(frame: .zero, collectionViewLayout: drawerLayout)
        candidateDrawerCollectionView.translatesAutoresizingMaskIntoConstraints = false
        candidateDrawerCollectionView.backgroundColor = .clear
        candidateDrawerCollectionView.showsVerticalScrollIndicator = true
        candidateDrawerCollectionView.delaysContentTouches = false
        candidateDrawerCollectionView.canCancelContentTouches = true
        candidateDrawerCollectionView.dataSource = self
        candidateDrawerCollectionView.delegate = self
        candidateDrawerCollectionView.register(NBCandidateChipCell.self, forCellWithReuseIdentifier: NBCandidateChipCell.reuseID)
        disableScrollEdgeBlur(candidateDrawerCollectionView)
        candidateDrawer.addSubview(candidateDrawerCollectionView)
        drawerActions.axis = .vertical
        drawerActions.spacing = 6
        drawerActions.distribution = .fillEqually
        drawerActions.translatesAutoresizingMaskIntoConstraints = false
        candidateDrawer.addSubview(drawerActions)
        for (button, symbol, title) in [(drawerPrevious, "chevron.up.2", "上一页候选词"),
                                        (drawerNext, "chevron.down.2", "下一页候选词"),
                                        (drawerBackspace, "delete.left", "退回上一步组字")] {
            button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)), for: .normal)
            button.layer.cornerRadius = 11
            button.layer.cornerCurve = .continuous
            button.accessibilityLabel = title
            button.addTarget(self, action: #selector(tapDrawerAction(_:)), for: .touchUpInside)
            drawerActions.addArrangedSubview(button)
        }

        // 5. 按压放大气泡
        keyPopup.isHidden = true
        addSubview(keyPopup)

        headerHeight = topBar.heightAnchor.constraint(equalToConstant: metrics.headerHeight)
        toolbarLeftCenterY = leftModesStack.centerYAnchor.constraint(equalTo: toolbarContainer.centerYAnchor, constant: metrics.toolbarOffsetY)
        toolbarRightCenterY = rightActionsStack.centerYAnchor.constraint(equalTo: toolbarContainer.centerYAnchor, constant: metrics.toolbarOffsetY)
        toolbarClipboardCenterY = clipboardBanner.centerYAnchor.constraint(equalTo: toolbarContainer.centerYAnchor, constant: metrics.toolbarOffsetY)
        gridBottom = gridAreaHost.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -metrics.bottomInset)
        preeditCenter = composingLabel.centerYAnchor.constraint(equalTo: candidateBar.centerYAnchor)
        inlinePreeditWidth = composingLabel.widthAnchor.constraint(lessThanOrEqualTo: candidateBar.widthAnchor, multiplier: 0.28)
        candidateCenter = candidateCollectionView.centerYAnchor.constraint(equalTo: candidateBar.centerYAnchor, constant: metrics.inlinePreedit ? 0 : 11)
        drawerTop = candidateDrawer.topAnchor.constraint(equalTo: candidateBar.topAnchor, constant: 26)
        candidateLeading = candidateCollectionView.leadingAnchor.constraint(equalTo: candidateBar.leadingAnchor)
        inlineCandidateLeading = candidateCollectionView.leadingAnchor.constraint(equalTo: composingLabel.trailingAnchor, constant: 12)
        gridLeadingConstraint = keyGridRouter.leadingAnchor.constraint(equalTo: gridAreaHost.leadingAnchor)
        gridTrailingConstraint = keyGridRouter.trailingAnchor.constraint(equalTo: gridAreaHost.trailingAnchor)
        sideBarLeadingConstraint = oneHandedSideBar.leadingAnchor.constraint(equalTo: gridAreaHost.leadingAnchor, constant: 4)
        sideBarTrailingConstraint = oneHandedSideBar.trailingAnchor.constraint(equalTo: gridAreaHost.trailingAnchor, constant: -4)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: topAnchor),
            topBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            headerHeight,

            toolbarContainer.topAnchor.constraint(equalTo: topBar.topAnchor),
            toolbarContainer.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            toolbarContainer.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            toolbarContainer.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),

            leftModesStack.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            toolbarLeftCenterY,

            rightActionsStack.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            toolbarRightCenterY,

            clipboardBanner.leadingAnchor.constraint(greaterThanOrEqualTo: leftModesStack.trailingAnchor, constant: 6),
            clipboardBanner.trailingAnchor.constraint(lessThanOrEqualTo: rightActionsStack.leadingAnchor, constant: -6),
            toolbarClipboardCenterY,
            clipboardBanner.heightAnchor.constraint(equalToConstant: NBKeyboardMetrics.clipboardHeight),

            trackpadHintLabel.leadingAnchor.constraint(greaterThanOrEqualTo: topBar.leadingAnchor, constant: 10),
            trackpadHintLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            trackpadHintLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            voiceParticleRibbon.topAnchor.constraint(equalTo: topBar.topAnchor),
            voiceParticleRibbon.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            voiceParticleRibbon.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            voiceParticleRibbon.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),

            candidateBar.topAnchor.constraint(equalTo: topBar.topAnchor),
            candidateBar.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            candidateBar.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            candidateBar.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),

            preeditCenter,
            composingLabel.leadingAnchor.constraint(equalTo: candidateBar.leadingAnchor, constant: 14),
            composingLabel.trailingAnchor.constraint(lessThanOrEqualTo: expandCandidatesButton.leadingAnchor, constant: -4),
            composingLabel.heightAnchor.constraint(equalToConstant: 18),

            candidateCenter,
            candidateLeading,
            candidateCollectionView.trailingAnchor.constraint(equalTo: expandCandidatesButton.leadingAnchor),
            candidateCollectionView.heightAnchor.constraint(equalToConstant: 40),
            noMatchHint.leadingAnchor.constraint(equalTo: candidateCollectionView.leadingAnchor, constant: 14),
            noMatchHint.trailingAnchor.constraint(lessThanOrEqualTo: candidateBar.trailingAnchor, constant: -10),
            noMatchHint.centerYAnchor.constraint(equalTo: candidateCollectionView.centerYAnchor),

            expandCandidatesButton.widthAnchor.constraint(equalTo: dismissButton.widthAnchor),
            expandCandidatesButton.heightAnchor.constraint(equalTo: dismissButton.heightAnchor),
            expandCandidatesButton.trailingAnchor.constraint(equalTo: dismissButton.trailingAnchor),
            expandCandidatesButton.centerYAnchor.constraint(equalTo: candidateCollectionView.centerYAnchor),
            expandDivider.leadingAnchor.constraint(equalTo: expandCandidatesButton.leadingAnchor),
            expandDivider.centerYAnchor.constraint(equalTo: expandCandidatesButton.centerYAnchor),
            expandDivider.widthAnchor.constraint(equalToConstant: 0.5),
            expandDivider.heightAnchor.constraint(equalToConstant: 28),

            gridAreaHost.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 2),
            gridAreaHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            gridAreaHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            gridBottom,

            keyGridRouter.topAnchor.constraint(equalTo: gridAreaHost.topAnchor),
            keyGridRouter.bottomAnchor.constraint(equalTo: gridAreaHost.bottomAnchor),
            gridLeadingConstraint,
            gridTrailingConstraint,

            oneHandedSideBar.centerYAnchor.constraint(equalTo: gridAreaHost.centerYAnchor),
            oneHandedSideBar.widthAnchor.constraint(equalToConstant: 46),

            drawerTop,
            candidateDrawer.leadingAnchor.constraint(equalTo: leadingAnchor),
            candidateDrawer.trailingAnchor.constraint(equalTo: trailingAnchor),
            candidateDrawer.bottomAnchor.constraint(equalTo: gridAreaHost.bottomAnchor),

            candidateDrawerCollectionView.topAnchor.constraint(equalTo: candidateDrawer.topAnchor),
            candidateDrawerCollectionView.bottomAnchor.constraint(equalTo: candidateDrawer.bottomAnchor),
            candidateDrawerCollectionView.leadingAnchor.constraint(equalTo: candidateDrawer.leadingAnchor),
            candidateDrawerCollectionView.trailingAnchor.constraint(equalTo: drawerActions.leadingAnchor),
            drawerActions.widthAnchor.constraint(equalToConstant: 48),
            drawerActions.topAnchor.constraint(equalTo: gridAreaHost.topAnchor),
            drawerActions.bottomAnchor.constraint(equalTo: candidateDrawer.bottomAnchor),
            drawerActions.trailingAnchor.constraint(equalTo: candidateDrawer.trailingAnchor, constant: -6),
        ])

        let clipCenterX = clipboardBanner.centerXAnchor.constraint(equalTo: toolbarContainer.centerXAnchor)
        clipCenterX.priority = .defaultHigh
        clipCenterX.isActive = true

        updateOneHandedConstraints(animated: false)
        updateLayoutSegmentUI()
    }

    private func setupRouterCallbacks() {
        keyGridRouter.isComposingChinese = { [weak self] in self?.hasPendingChinese == true }
        keyGridRouter.onKeyPressBegan = { [weak self] btn in
            guard let self else { return }
            // 顶栏按钮独立接管触摸，避免另一指敲字后旧按压松手仍切换输入模式。
            for mode in [self.voiceBackButton, self.qwertyModeButton, self.t9ModeButton] where mode.isHighlighted {
                mode.suppressNextTap()
                mode.isHighlighted = false
            }
            self.clearQuickActions()
            self.triggerKeyDownFeedback(for: btn)
            if self.keyPopupEnabled && btn.showsPopup {
                self.showKeyPopup(for: btn, text: btn.popupDisplayText, isSwipeAccent: false)
            }
            if btn.keyKind == .delete {
                self.startDeleteHold()
            }
        }

        keyGridRouter.onKeyHighlightChanged = { [weak self] btn, isSwipeUp in
            guard let self else { return }
            if isSwipeUp {
                self.hapticSelection()
            }
            if self.keyPopupEnabled && (btn.showsPopup || isSwipeUp) {
                let text = isSwipeUp ? (btn.swipeUpText ?? btn.popupDisplayText) : btn.popupDisplayText
                self.showKeyPopup(for: btn, text: text, isSwipeAccent: isSwipeUp)
            } else {
                self.hideKeyPopup()
            }
        }

        keyGridRouter.onKeyCommit = { [weak self] btn, isSwipeUp in
            guard let self else { return }
            self.hideKeyPopup(delayed: true)
            if btn.keyKind == .delete {
                self.stopDeleteRepeat()
                return
            }
            // 快打结算时再查一次，防止按下后另一指才开始组字。
            if isSwipeUp, self.swipeUpSymbolsEnabled, !self.hasPendingChinese, let upText = btn.swipeUpText {
                self.handleSwipeUpCommit(upText)
                return
            }
            btn.onCommitAction?()
        }

        keyGridRouter.onKeyCancel = { [weak self] btn in
            guard let self else { return }
            self.hideKeyPopup(delayed: false)
            if btn.keyKind == .delete {
                self.stopDeleteRepeat()
            }
        }

        keyGridRouter.onDeleteSwipeLeft = { [weak self] in
            guard let self else { return }
            guard !self.deleteDidRepeat else {
                self.stopDeleteRepeat()
                return
            }
            let restore = self.restoreOnClear
            let extend = self.extendDeletion
            self.stopDeleteRepeat()
            self.hapticLight()
            if self.deleteStartedInComposition {
                guard let restore else { return }
                self.activeEngine.reset()
                self.refreshCandidateUI()
                self.offerUndo(restore)
            } else {
                extend?()
            }
        }

        keyGridRouter.onSpaceTrackpadBegan = { [weak self] in
            guard let self else { return }
            self.hapticLight()
            self.navigatingComposition = self.layout.isChinese && self.activeEngine.state.isComposing
            if !self.navigatingComposition { self.showTrackpadHint() }
        }

        keyGridRouter.onSpaceTrackpadStep = { [weak self] delta in
            guard let self else { return }
            self.hapticSelection()
            if self.navigatingComposition {
                if self.layout == .qwertyZh, self.qwertyZhEngine.moveCompositionCaret(by: delta) {
                    self.refreshCandidateUI()
                } else if self.layout == .t9Zh {
                    self.composingLabel.panBy(delta)
                }
            } else {
                self.delegate?.typingKeyboard(self, didMoveCursorBy: delta)
            }
        }

        keyGridRouter.onSpaceTrackpadEnded = { [weak self] in
            self?.navigatingComposition = false
            self?.hideTrackpadHint()
        }

        keyGridRouter.onSpaceVoiceBegan = { [weak self] in
            guard let self else { return }
            self.lastSpaceTapTime = 0
            self.hapticLight()
            self.delegate?.typingKeyboardDidBeginSpaceVoice(self)
        }

        keyGridRouter.onSpaceVoiceCancelChanged = { [weak self] cancelling in
            guard let self else { return }
            self.hapticLight()
            self.delegate?.typingKeyboard(self, didUpdateSpaceVoiceCancelling: cancelling)
        }

        keyGridRouter.onSpaceVoiceEnded = { [weak self] cancelled in
            guard let self else { return }
            self.delegate?.typingKeyboard(self, didEndSpaceVoiceCancelled: cancelled)
        }
    }

    // 候选的按下、拖动取消和抬手选择全部交给 UIKit。键区的缝隙容错止于键区。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled, bounds.contains(point) else { return nil }
        if isCandidateDrawerOpen, point.y >= candidateDrawer.frame.minY {
            // 网格首行和收起键共用原横条所在的高度，分别交给各自的 UIKit 控件处理。
            if expandCandidatesButton.bounds.contains(convert(point, to: expandCandidatesButton)) {
                return expandCandidatesButton
            }
            return candidateDrawer.hitTest(convert(point, to: candidateDrawer), with: event) ?? candidateDrawer
        }
        if point.y < gridAreaHost.frame.minY {
            if !candidateBar.isHidden {
                if !composingLabel.isHidden {
                    let p = convert(point, to: composingLabel)
                    // 只扩展顶部留白，不覆盖下方候选。
                    if p.y >= -8, p.y < composingLabel.bounds.height,
                       p.x >= composingLabel.bounds.minX - 4, p.x < composingLabel.bounds.maxX + 4 {
                        return composingLabel
                    }
                }
                return candidateBar.hitTest(convert(point, to: candidateBar), with: event) ?? topBar
            }
            guard !toolbarContainer.isHidden else { return topBar }
            if !quickBar.isHidden {
                let p = convert(point, to: quickBar)
                if quickBar.bounds.contains(p), let hit = quickBar.hitTest(p, with: event) { return hit }
            }
            if !clipboardBanner.isHidden {
                let p = convert(point, to: clipboardBanner)
                if let hit = clipboardBanner.hitTest(p, with: event) { return hit }
            }
            // 只向按钮组外延少许，空白中段不应切换布局、开设置或键入第一排字符。
            let buttons = [voiceBackButton, qwertyModeButton, t9ModeButton, settingsButton, dismissButton]
                .filter { !$0.isHidden && $0.convert($0.bounds, to: self).insetBy(dx: -6, dy: -6).contains(point) }
            return nearestView(to: point, among: buttons) ?? topBar
        }
        // 3. 单手模式侧边栏
        if !oneHandedSideBar.isHidden {
            let sideFrame = oneHandedSideBar.convert(oneHandedSideBar.bounds, to: self)
            if sideFrame.insetBy(dx: -6, dy: -16).contains(point) {
                return nearestView(to: point, among: [oneHandedExpandButton, oneHandedFlipButton])
            }
        }

        if gridConfiguration?.kind == .t9, let scroll = t9SyllableScroll, !scroll.isHidden {
            let p = convert(point, to: scroll)
            if scroll.bounds.insetBy(dx: -4, dy: -2).contains(p) {
                return scroll.hitTest(p, with: event) ?? scroll
            }
        }
        // 单手侧栏上下的空白不属于键面，不应就近命中退格、回车或 123。
        let keyPoint = convert(point, to: keyGridRouter)
        return keyGridRouter.point(inside: keyPoint, with: event) ? keyGridRouter : gridAreaHost
    }

    private func nearestView(to point: CGPoint, among views: [UIView]) -> UIView? {
        var best: UIView?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for v in views where !v.isHidden && v.alpha > 0.01 {
            let rect = v.convert(v.bounds, to: self)
            let dx = point.x - rect.midX
            let dy = point.y - rect.midY
            let dist = dx * dx + dy * dy
            if dist < bestDist {
                bestDist = dist
                best = v
            }
        }
        return best
    }

    private func updateOneHandedConstraints(animated: Bool) {
        let oneHandedInset: CGFloat = 56
        sideBarLeadingConstraint.isActive = false
        sideBarTrailingConstraint.isActive = false

        switch oneHandedMode {
        case .off:
            gridLeadingConstraint.constant = NBKeyboardMetrics.sideInset
            gridTrailingConstraint.constant = -NBKeyboardMetrics.sideInset
            oneHandedSideBar.isHidden = true
        case .left:
            gridLeadingConstraint.constant = NBKeyboardMetrics.sideInset
            gridTrailingConstraint.constant = -oneHandedInset
            sideBarTrailingConstraint.isActive = true
            oneHandedSideBar.isHidden = false
        case .right:
            gridLeadingConstraint.constant = oneHandedInset
            gridTrailingConstraint.constant = -NBKeyboardMetrics.sideInset
            sideBarLeadingConstraint.isActive = true
            oneHandedSideBar.isHidden = false
        }

        if animated {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut]) {
                self.layoutIfNeeded()
            }
        }
    }

    private func updateLayoutSegmentUI() {
        let pal = palette()
        func configure(_ button: NBToolbarIconButton, title: String, selected: Bool) {
            button.setImage(nil, for: .normal)
            button.setTitle(title, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 13, weight: selected ? .semibold : .regular)
            button.pillColor = selected ? pal.accentSoft : .clear
            button.setTitleColor(selected ? pal.accentInk : pal.mutedInk, for: .normal)
            button.accessibilityTraits = selected ? [.button, .selected] : .button
        }
        configure(qwertyModeButton, title: isSensitiveField ? "ABC" : "26键",
                  selected: layout == .qwertyZh && panelPage == .letters)
        qwertyModeButton.accessibilityLabel = isSensitiveField ? "英文" : "26 键拼音"
        t9ModeButton.isHidden = isSensitiveField
        configure(t9ModeButton, title: "九键", selected: layout == .t9Zh && panelPage == .letters)
    }

    private func layoutCandidateHeader() {
        let hasPair = !composingLabel.isHidden && (!displayedCandidates.isEmpty || !noMatchHint.isHidden)
        let inline = metrics.inlinePreedit && hasPair && !isCandidateDrawerOpen
        if inline != inlineCandidateLeading.isActive {
            candidateLeading.isActive = false
            inlinePreeditWidth.isActive = inline
            inlineCandidateLeading.isActive = inline
            candidateLeading.isActive = !inline
        }
        // 横屏展开后也把拼音放到网格上方，长拼音可用完整的标题宽度。
        let stacked = !metrics.inlinePreedit && !composingLabel.isHidden
        preeditCenter.constant = stacked ? -21 : (isCandidateDrawerOpen && hasPair ? -10 : 0)
        candidateCenter.constant = metrics.inlinePreedit ? 0 : 11
        drawerTop.constant = composingLabel.isHidden ? 8 : 26
        candidateCollectionView.isHidden = isCandidateDrawerOpen || displayedCandidates.isEmpty
        expandDivider.isHidden = isCandidateDrawerOpen
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let next = NBKeyboardMetrics(height: bounds.height)
        if next != metrics {
            metrics = next
            headerHeight.constant = metrics.headerHeight
            toolbarLeftCenterY.constant = metrics.toolbarOffsetY
            toolbarRightCenterY.constant = metrics.toolbarOffsetY
            toolbarClipboardCenterY.constant = metrics.toolbarOffsetY
            gridBottom.constant = -metrics.bottomInset
            updateRowSpacing()
            clearQuickActions()
            layoutCandidateHeader()
        }
    }

    private func updateRowSpacing() {
        // 旋转时也更新尚未切回的页面。九键的三排字母上下各增加 1pt。
        for (kind, page) in grids {
            let inset: CGFloat = kind == .t9 && !metrics.inlinePreedit ? 1 : 0
            page.top?.constant = -inset
            page.bottomHeight?.constant = metrics.bottomKeyHeight
            for (i, row) in page.rows.enumerated() {
                row.spacing = metrics.rowSpacing - (i == 0 ? inset : 2 * inset)
            }
        }
    }

    // MARK: - 动态构建按键网格

    private func rebuildKeyGrid(animated: Bool = false) {
        let next = GridConfiguration(layout: layout, page: panelPage, sensitive: isSensitiveField,
                                     swipeEnabled: swipeUpSymbolsEnabled, showHints: showSwipeHints)
        guard next != gridConfiguration else {
            // 进入同类输入框仍会重置英文 Shift，但不必再装载整页按键。
            if next.kind == .qwerty && layout == .qwertyEn { updateShiftVisuals() }
            return
        }
        keyGridRouter.cancelAllTouches()
        hideKeyPopup()
        if gridConfiguration?.kind == .t9 {
            for button in t9SideButtonPool where button.isTracking { button.cancelTracking(with: nil) }
        }
        if animated {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.10
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            keyGridRouter.layer.add(fade, forKey: "nb.grid.switch")
        }

        // 不在触摸回调里卸载嵌套 UIStackView。各页首次使用时才挂载，
        // 此后只切可见性，避免移除旧视图时 CoreAutoLayout 迁移整棵约束树。
        if let previous = gridConfiguration, previous.kind != next.kind {
            grid.root.isHidden = true
        }
        let existing = grids[next.kind]
        if let existing {
            grid = existing
        } else {
            if !grids.isEmpty { grid = KeyGrid() }
            grids[next.kind] = grid
            grid.root.axis = .vertical
            grid.root.spacing = metrics.rowSpacing
            grid.root.translatesAutoresizingMaskIntoConstraints = false
            keyGridRouter.addSubview(grid.root)
            grid.top = pinFill(grid.root, in: keyGridRouter)
        }
        gridConfiguration = next
        switch next.kind {
        case .qwerty:
            if grid.keys.isEmpty { buildQwertyGrid() }
            let map = layout.isChinese ? Self.zhSwipeUpMap : Self.enSwipeUpMap
            for (key, lower) in letterButtons {
                key.swipeUpText = swipeUpSymbolsEnabled ? map[lower] : nil
                key.configureSwipeHint(showSwipeHints ? key.swipeUpText : nil)
            }
            shiftButton?.setImage(nil, for: .normal)
            shiftButton?.setTitle(layout.isChinese ? "，" : nil, for: .normal)
            updateShiftVisuals()
        case .t9:
            if grid.keys.isEmpty { buildT9Grid() }
            rebuildT9SideColumn()
            t9SeparatorButton?.updateT9Separator(composing: activeEngine.state.isComposing)
        case .symbols:
            configureSymbolsGrid(page2: panelPage == .symbols2)
        case .numberPad:
            if grid.keys.isEmpty { buildNumberPadGrid() }
        }
        grid.language?.setTitle(layout.isChinese ? "中/英" : "En/中", for: .normal)
        grid.language?.isHidden = isSensitiveField
        grid.root.isHidden = false
        keyGridRouter.registerKeys(grid.keys)
        if existing == nil { updateRowSpacing() }
        updateCompositionKeys()
        setNeedsLayout()
        applyTheme()
        updateSpaceKeyVoiceVisual()
    }

    // 26 键布局（中/英共用，对齐底栏高度 与九宫格像素对齐，彻底消除切换跳跃感）
    private func buildQwertyGrid() {
        let root = grid.root

        let upperRows = UIStackView()
        upperRows.axis = .vertical
        upperRows.distribution = .fillEqually
        upperRows.spacing = metrics.rowSpacing
        grid.rows = [root, upperRows]
        upperRows.translatesAutoresizingMaskIntoConstraints = false

        let row1Keys = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
        let row2Keys = ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
        let row3Keys = ["z", "x", "c", "v", "b", "n", "m"]

        let r1 = makeHorizontalRow(spacing: 6)
        for k in row1Keys { r1.addArrangedSubview(makeLetterKey(k)) }
        upperRows.addArrangedSubview(r1)

        let r2Container = UIView()
        let r2 = makeHorizontalRow(spacing: 6)
        for k in row2Keys { r2.addArrangedSubview(makeLetterKey(k)) }
        r2Container.addSubview(r2)
        NSLayoutConstraint.activate([
            r2.topAnchor.constraint(equalTo: r2Container.topAnchor),
            r2.bottomAnchor.constraint(equalTo: r2Container.bottomAnchor),
            // 每侧内收半个键距。十键一行的键距为 (行宽 + 间隔) / 10。
            r2.centerXAnchor.constraint(equalTo: r2Container.centerXAnchor),
            r2.widthAnchor.constraint(equalTo: r2Container.widthAnchor, multiplier: 0.9, constant: -0.1 * r2.spacing),
        ])
        upperRows.addArrangedSubview(r2Container)

        let r3 = UIStackView()
        r3.axis = .horizontal
        r3.alignment = .fill
        r3.spacing = 6

        let shift = makeActionKey(role: .function)
        shift.titleLabel?.font = .systemFont(ofSize: 18)
        shift.onCommitAction = { [weak self] in
            guard let self else { return }
            if self.layout.isChinese { self.tapChineseApostrophe() } else { self.tapShift() }
        }
        shiftButton = shift

        let mid3 = makeHorizontalRow(spacing: 6)
        for k in row3Keys { mid3.addArrangedSubview(makeLetterKey(k)) }

        let del = makeDeleteKey()

        fillThirdRow(r3, leading: shift, letters: mid3, delete: del)
        upperRows.addArrangedSubview(r3)

        let bottom = makeBottomRow()
        root.addArrangedSubview(upperRows)
        root.addArrangedSubview(bottom)
        grid.bottomHeight = bottom.heightAnchor.constraint(equalToConstant: metrics.bottomKeyHeight)
        grid.bottomHeight?.isActive = true
    }

    // 中文九宫格（T9）布局（底栏高度与间距与 26 键 100% 对齐）
    private func buildT9Grid() {
        let root = grid.root

        let upper = UIStackView()
        upper.axis = .horizontal
        upper.alignment = .fill
        upper.spacing = 6

        let sidePanel = UIView()
        sidePanel.layer.cornerRadius = 11
        sidePanel.layer.cornerCurve = .continuous
        sidePanel.clipsToBounds = true

        let scroll = NBSyllableScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsVerticalScrollIndicator = false
        scroll.delaysContentTouches = false
        scroll.canCancelContentTouches = true
        disableScrollEdgeBlur(scroll)
        sidePanel.addSubview(scroll)
        pinFill(scroll, in: sidePanel)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -2),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -4),
        ])
        t9SyllableScroll = scroll
        t9SyllableStack = stack

        let pad = UIStackView()
        pad.axis = .vertical
        pad.distribution = .fillEqually
        pad.spacing = metrics.rowSpacing

        let t9Rows: [[(digit: String, letters: String)]] = [
            [("1", "，。？！"), ("2", "ABC"), ("3", "DEF")],
            [("4", "GHI"), ("5", "JKL"), ("6", "MNO")],
            [("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ")],
        ]

        for row in t9Rows {
            let r = makeHorizontalRow(spacing: 6)
            for item in row {
                let btn = NBTypingKeyButton(role: .letter, kind: .letter)
                btn.configureT9(digit: item.digit, letters: item.letters)
                if item.digit == "1" { t9SeparatorButton = btn }
                btn.showsPopup = false
                // 是否允许上滑由路由器的 swipeUpEnabled 控制。
                btn.swipeUpText = item.digit
                btn.onCommitAction = { [weak self] in
                    self?.handleT9Tap(digit: item.digit)
                }
                grid.keys.append(btn)
                r.addArrangedSubview(btn)
            }
            pad.addArrangedSubview(r)
        }

        let rightCol = UIStackView()
        rightCol.axis = .vertical
        rightCol.distribution = .fillEqually
        rightCol.spacing = metrics.rowSpacing
        grid.rows = [root, pad, rightCol]

        let del = makeDeleteKey()
        let periodBtn = makeActionKey(title: "。", role: .function)
        periodBtn.titleLabel?.font = .systemFont(ofSize: 18)
        periodBtn.onCommitAction = { [weak self] in self?.handleSwipeUpCommit("。") }

        let commaBtn = makeActionKey(title: "，", role: .function)
        commaBtn.titleLabel?.font = .systemFont(ofSize: 18)
        commaBtn.onCommitAction = { [weak self] in
            guard let self else { return }
            self.handleSwipeUpCommit("，")
        }

        rightCol.addArrangedSubview(del)
        rightCol.addArrangedSubview(periodBtn)
        rightCol.addArrangedSubview(commaBtn)

        upper.addArrangedSubview(sidePanel)
        upper.addArrangedSubview(pad)
        upper.addArrangedSubview(rightCol)

        NSLayoutConstraint.activate([
            sidePanel.widthAnchor.constraint(equalTo: upper.widthAnchor, multiplier: 0.17),
            rightCol.widthAnchor.constraint(equalTo: upper.widthAnchor, multiplier: 0.17),
        ])

        let bottom = makeBottomRow()

        root.addArrangedSubview(upper)
        root.addArrangedSubview(bottom)
        grid.bottomHeight = bottom.heightAnchor.constraint(equalToConstant: metrics.bottomKeyHeight)
        grid.bottomHeight?.isActive = true
    }

    // 独立数字九宫格面板（供验证码、手机号、纯数字框自动切入）
    private func buildNumberPadGrid() {
        let root = grid.root
        root.distribution = .fillEqually
        grid.rows = [root]

        let rows: [[String]] = [
            ["1", "2", "3"],
            ["4", "5", "6"],
            ["7", "8", "9"],
        ]

        for row in rows {
            let h = makeHorizontalRow(spacing: 6)
            for digit in row {
                let btn = NBTypingKeyButton(role: .letter, kind: .symbol)
                btn.setTitle(digit, for: .normal)
                btn.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 24, weight: .regular)
                btn.showsPopup = false
                btn.onCommitAction = { [weak self] in
                    guard let self else { return }
                    self.delegate?.typingKeyboard(self, didInsertText: digit)
                }
                grid.keys.append(btn)
                h.addArrangedSubview(btn)
            }
            root.addArrangedSubview(h)
        }

        let bottom = makeHorizontalRow(spacing: 6)

        let backToLetters = makeActionKey(title: "ABC", role: .function, kind: .command)
        backToLetters.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        backToLetters.onCommitAction = { [weak self] in self?.tapReturnToLetters() }

        let zeroBtn = NBTypingKeyButton(role: .letter, kind: .symbol)
        zeroBtn.setTitle("0", for: .normal)
        zeroBtn.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 24, weight: .regular)
        zeroBtn.showsPopup = false
        zeroBtn.swipeUpText = "."
        zeroBtn.onCommitAction = { [weak self] in
            guard let self else { return }
            self.delegate?.typingKeyboard(self, didInsertText: "0")
        }
        grid.keys.append(zeroBtn)

        let del = makeDeleteKey()

        bottom.addArrangedSubview(backToLetters)
        bottom.addArrangedSubview(zeroBtn)
        bottom.addArrangedSubview(del)
        root.addArrangedSubview(bottom)
    }

    // 数字符号双页（对齐底栏高度，与 26 键和九宫格无缝衔接）
    private func configureSymbolsGrid(page2: Bool) {
        let zh = layout.isChinese
        let r1Symbols: [String]
        let r2Symbols: [String]
        let r3Symbols: [String]

        if !page2 {
            r1Symbols = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
            r2Symbols = zh
                ? ["，", "。", "？", "！", "：", "；", "（）", "“”", "《》", "、"]
                : ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""]
            r3Symbols = zh
                ? ["—", "…", "～", "·", "（", "）", "#"]
                : [".", ",", "?", "!", "'", "_", "#"]
        } else {
            r1Symbols = ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="]
            r2Symbols = ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"]
            r3Symbols = [".", ",", "?", "!", "'", "@", "/"]
        }

        if !grid.keys.isEmpty {
            let symbols = grid.keys.filter { $0.keyKind == .symbol }
            for (key, title) in zip(symbols, r1Symbols + r2Symbols + r3Symbols) {
                configureSymbolKey(key, title: title)
            }
            grid.symbolToggle?.setTitle(page2 ? "123" : "#+=", for: .normal)
            return
        }
        let root = grid.root
        let upperRows = UIStackView()
        upperRows.axis = .vertical
        upperRows.distribution = .fillEqually
        upperRows.spacing = metrics.rowSpacing
        grid.rows = [root, upperRows]
        upperRows.translatesAutoresizingMaskIntoConstraints = false

        let r1 = makeHorizontalRow(spacing: 6)
        for s in r1Symbols { r1.addArrangedSubview(makeSymbolKey(s)) }
        upperRows.addArrangedSubview(r1)

        let r2 = makeHorizontalRow(spacing: 6)
        for s in r2Symbols { r2.addArrangedSubview(makeSymbolKey(s)) }
        upperRows.addArrangedSubview(r2)

        let r3 = UIStackView()
        r3.axis = .horizontal
        r3.alignment = .fill
        r3.spacing = 6

        let togglePage = makeActionKey(title: page2 ? "123" : "#+=", role: .function, kind: .command)
        grid.symbolToggle = togglePage
        togglePage.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        togglePage.onCommitAction = { [weak self] in self?.tapToggleSymbolPage() }

        let mid3 = makeHorizontalRow(spacing: 6)
        for s in r3Symbols { mid3.addArrangedSubview(makeSymbolKey(s)) }

        let del = makeDeleteKey()

        fillThirdRow(r3, leading: togglePage, letters: mid3, delete: del)
        upperRows.addArrangedSubview(r3)

        let bottom = makeBottomRow(symbols: true)
        root.addArrangedSubview(upperRows)
        root.addArrangedSubview(bottom)
        grid.bottomHeight = bottom.heightAnchor.constraint(equalToConstant: metrics.bottomKeyHeight)
        grid.bottomHeight?.isActive = true
    }

    private func fillThirdRow(_ row: UIStackView, leading: UIView, letters: UIView, delete: UIView) {
        row.addArrangedSubview(leading)
        row.addArrangedSubview(letters)
        row.addArrangedSubview(delete)
        // 中间七键沿用第一排键距，两端各占一个半键距。单手模式给功能键保留最小宽度。
        let width = leading.widthAnchor.constraint(equalTo: row.widthAnchor, multiplier: 0.15, constant: -0.85 * row.spacing)
        width.priority = .init(999)
        NSLayoutConstraint.activate([
            width,
            leading.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
            delete.widthAnchor.constraint(equalTo: leading.widthAnchor),
        ])
    }

    private func makeBottomRow(symbols: Bool = false) -> UIStackView {
        let r4 = UIStackView()
        r4.axis = .horizontal
        r4.alignment = .fill
        r4.spacing = 6

        let sym = makeActionKey(title: symbols ? "返回" : "123", role: .function, kind: .command)
        sym.titleLabel?.font = .systemFont(ofSize: symbols ? 15 : 16.5, weight: .regular)
        sym.onCommitAction = { [weak self] in
            if symbols { self?.tapReturnToLetters() } else { self?.tapOpenSymbols() }
        }

        let lang = makeActionKey(role: .function, kind: .command)
        grid.language = lang
        lang.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        lang.onCommitAction = { [weak self] in self?.tapToggleLanguage() }

        let space = makeSpaceKey()
        let ret = makeReturnKey()

        r4.addArrangedSubview(sym)
        r4.addArrangedSubview(lang)
        r4.addArrangedSubview(space)
        r4.addArrangedSubview(ret)
        let languageWidth = lang.widthAnchor.constraint(equalToConstant: 48)
        languageWidth.priority = .init(999) // 敏感输入框中由 UIStackView 折叠。
        NSLayoutConstraint.activate([
            sym.widthAnchor.constraint(equalToConstant: 48),
            languageWidth,
            ret.widthAnchor.constraint(equalToConstant: NBKeyboardMetrics.returnWidth),
        ])
        for button in [sym, lang, space, ret] { button.layer.cornerRadius = 10 }
        return r4
    }

    // MARK: - 按键工厂

    private func makeHorizontalRow(spacing: CGFloat) -> UIStackView {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.alignment = .fill
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func makeLetterKey(_ lower: String) -> NBTypingKeyButton {
        let btn = NBTypingKeyButton(role: .letter, kind: .letter)
        btn.keyLetter = lower
        btn.setTitle(lower, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 23, weight: .regular)
        btn.showsPopup = true
        btn.onCommitAction = { [weak self] in
            self?.handleQwertyLetter(lower)
        }
        letterButtons.append((btn, lower))
        grid.keys.append(btn)
        return btn
    }

    private func configureSymbolKey(_ key: NBTypingKeyButton, title: String) {
        key.setTitle(title, for: .normal)
        key.titleLabel?.font = .systemFont(ofSize: title.count > 1 ? 15 : 18)
    }

    private func makeSymbolKey(_ symbol: String) -> NBTypingKeyButton {
        let btn = NBTypingKeyButton(role: .letter, kind: .symbol)
        configureSymbolKey(btn, title: symbol)
        btn.showsPopup = true
        btn.onCommitAction = { [weak self, weak btn] in
            guard let self, let symbol = btn?.currentTitle, !symbol.isEmpty else { return }
            if symbol == "（）" || symbol == "“”" || symbol == "《》" {
                self.delegate?.typingKeyboard(self, didInsertPairedText: symbol, cursorOffset: -1)
            } else {
                self.delegate?.typingKeyboard(self, didInsertText: symbol)
            }
        }
        grid.keys.append(btn)
        return btn
    }

    private func makeActionKey(title: String? = nil, symbol: String? = nil, role: NBTypingKeyButton.Role, kind: NBTypingKeyButton.Kind = .action) -> NBTypingKeyButton {
        let btn = NBTypingKeyButton(role: role, kind: kind)
        if let title { btn.setTitle(title, for: .normal) }
        if let symbol {
            btn.setImage(
                UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)),
                for: .normal
            )
        }
        grid.keys.append(btn)
        return btn
    }

    private func makeDeleteKey() -> NBTypingKeyButton {
        let del = makeActionKey(symbol: "delete.left", role: .function, kind: .delete)
        del.accessibilityLabel = "删除，左滑整词删除"
        return del
    }

    private func makeSpaceKey() -> NBTypingKeyButton {
        let space = makeActionKey(title: nil, role: .letter, kind: .space)
        space.configureSpaceWithVoiceBadge(title: layout.isChinese ? "空格" : "space")
        space.onCommitAction = { [weak self] in self?.tapSpace() }
        grid.space = space
        return space
    }

    private func makeReturnKey() -> NBTypingKeyButton {
        let ret = makeActionKey(title: returnTitle, role: .primary, kind: .command)
        ret.titleLabel?.font = .systemFont(ofSize: 14.5, weight: .semibold)
        ret.isPrimaryProminent = returnProminent
        ret.onCommitAction = { [weak self] in self?.tapReturn() }
        grid.enter = ret
        return ret
    }

    // 只有本次键入的逗号可以被替换，候选联想只根据刚上屏的词本地匹配。
    private static let localContinuations: [String: [String]] = [
        "你好": ["呀", "👋", "！"], "谢谢": ["你", "啦", "🙏"], "好的": ["👌", "谢谢"],
        "辛苦": ["了", "啦"], "晚安": ["🌙", "啦"], "早上": ["好"], "没问题": ["👌", "！"],
        "明天": ["见", "早上", "下午"], "生日": ["快乐", "🎂"], "周末": ["快乐", "见"],
        "收到": ["👌", "谢谢"], "回头": ["见", "聊"], "一会": ["儿", "见"]
    ]

    private func setupQuickActions() {
        quickBar.axis = .horizontal
        quickBar.alignment = .fill
        quickBar.spacing = 2
        quickBar.translatesAutoresizingMaskIntoConstraints = false
        quickBar.isHidden = true
        toolbarContainer.addSubview(quickBar)
        let center = quickBar.centerXAnchor.constraint(equalTo: toolbarContainer.centerXAnchor)
        center.priority = .defaultHigh
        NSLayoutConstraint.activate([
            quickBar.centerYAnchor.constraint(equalTo: leftModesStack.centerYAnchor),
            quickBar.leadingAnchor.constraint(greaterThanOrEqualTo: leftModesStack.trailingAnchor, constant: 3),
            quickBar.trailingAnchor.constraint(lessThanOrEqualTo: rightActionsStack.leadingAnchor, constant: -3),
            quickBar.heightAnchor.constraint(equalToConstant: 44), center,
        ])
    }

    private func clearQuickActions() {
        guard !quickBar.isHidden else { return }
        quickExpiry?.cancel()
        quickExpiry = nil
        quickAnchor = nil
        quickBar.isHidden = true
        quickBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
    }

    func checkQuickActionContext() {
        if let (suffix, anchor) = quickAnchor,
           delegate?.typingKeyboardInsertionAnchor(self, after: suffix) != anchor {
            clearQuickActions()
        }
    }

    private func offerQuickActions(_ items: [String], suffix: String, action: @escaping (String) -> Void) {
        clearQuickActions()
        guard !isSensitiveField, !items.isEmpty, layout.isChinese, panelPage == .letters,
              voiceRibbonMode == .hidden, !activeEngine.state.isComposing,
              let anchor = delegate?.typingKeyboardInsertionAnchor(self, after: suffix) else { return }
        let width = max(0, bounds.width - 12 - 5 * 46 - 6)
        var used: CGFloat = 0
        for title in items {
            let buttonWidth: CGFloat = title.count > 2 ? 72 : 46
            guard used + buttonWidth <= width else { break }
            used += buttonWidth + quickBar.spacing
            let button = NBToolbarIconButton()
            button.setTitle(title, for: .normal)
            button.setTitleColor(DefaultKeys.ink, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: title.count > 2 ? 13 : 17, weight: .medium)
            button.titleLabel?.transform = DefaultKeys.punctuationOffset(title)
            button.pillColor = DefaultKeys.selectionFace
            button.widthAnchor.constraint(equalToConstant: buttonWidth).isActive = true
            button.onForgivingTap = { [weak self, weak button] in
                guard let self, let button, button.superview === self.quickBar,
                      !self.quickBar.isHidden, !self.isSensitiveField else { return }
                self.clearQuickActions()
                guard self.delegate?.typingKeyboardInsertionAnchor(self, after: suffix) == anchor else { return }
                self.hapticSoft()
                action(title)
            }
            quickBar.addArrangedSubview(button)
        }
        guard !quickBar.arrangedSubviews.isEmpty else { return }
        quickAnchor = (suffix, anchor)
        if !clipboardBanner.isHidden { clipboardBanner.hideBanner(animated: false) }
        quickBar.isHidden = false
        let expiry = DispatchWorkItem { [weak self] in self?.clearQuickActions() }
        quickExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: expiry)
    }

    private func offerUndo(_ restore: @escaping () -> Void) {
        offerQuickActions(["撤销清空"], suffix: "") { [weak self] _ in
            guard let self, !self.activeEngine.state.isComposing else { return }
            restore()
            self.refreshCandidateUI()
        }
    }

    func didCommit(_ text: String) {
        clearQuickActions()
        if text == "，" {
            offerQuickActions(["。", "？", "！"], suffix: text) { [weak self] mark in
                guard let self else { return }
                self.delegate?.typingKeyboard(self, didReplaceWordOfLength: 1, with: mark)
            }
        } else if let words = Self.localContinuations[text] {
            offerQuickActions(words, suffix: text) { [weak self] word in
                guard let self else { return }
                self.delegate?.typingKeyboard(self, didInsertText: word)
            }
        }
    }

    var hasPendingChinese: Bool { layout.isChinese && activeEngine.state.isComposing }

    /// 开始听写时不碰 Rime，等到有结果且宿主仍匹配后才确认原先的首选。
    func prepareToInsertDictation() -> Bool {
        guard hasPendingChinese else { return true }
        guard voiceStartGeneration == candidateGeneration else { return false }
        return acceptFirstCandidate(finish: true, allowRaw: false)
    }

    // MARK: - 按键交互逻辑

    /// 空格只推进一段。标点要排在整串组字之后，不能把已选前缀退回原码。
    private func acceptFirstCandidate(finish: Bool, allowRaw: Bool = true) -> Bool {
        guard layout.isChinese, activeEngine.state.isComposing else { return true }
        defer { refreshCandidateUI() }
        repeat {
            let previous = activeEngine.state
            guard let first = previous.candidates.first, !first.requiresExplicitSelection else {
                // 九键数字是待选的拼音编码，只有明确点「数字」才能原样上屏。
                guard !layout.isT9, allowRaw, !previous.hasMoreCandidates, previous.selectedSyllableIndex == nil,
                      let raw = activeEngine.commitRaw() else { return false }
                delegate?.typingKeyboard(self, didInsertText: raw)
                return true
            }
            if let text = activeEngine.selectCandidate(at: 0) {
                delegate?.typingKeyboard(self, didInsertText: text)
                return true
            }
            guard activeEngine.state.isComposing, previous != activeEngine.state else { return false }
        } while finish
        return true
    }

    private func handleSwipeUpCommit(_ text: String) {
        lastSpaceTapTime = 0
        guard acceptFirstCandidate(finish: true) else { return }
        delegate?.typingKeyboard(self, didInsertText: text)
    }

    private func handleQwertyLetter(_ lower: String) {
        lastSpaceTapTime = 0
        if layout == .qwertyEn {
            let output = (shiftState == .lower) ? lower : lower.uppercased()
            delegate?.typingKeyboard(self, didInsertText: output)
            if shiftState == .upperOnce {
                shiftState = .lower
                updateShiftVisuals()
            }
            // delegate 已同步回读宿主上下文；此处重复拼接会把末字计算两次。
            return
        }

        if let committed = activeEngine.handleKey(lower) {
            delegate?.typingKeyboard(self, didInsertText: committed)
        }
        refreshCandidateUI()
    }

    private func handleT9Tap(digit: String) {
        lastSpaceTapTime = 0
        if digit == "1" {
            tapChineseApostrophe()
            return
        }
        if let committed = activeEngine.handleKey(digit) {
            delegate?.typingKeyboard(self, didInsertText: committed)
        }
        refreshCandidateUI()
    }

    private func tapChineseApostrophe() {
        lastSpaceTapTime = 0
        if activeEngine.state.isComposing {
            if let committed = activeEngine.handleKey("'") {
                delegate?.typingKeyboard(self, didInsertText: committed)
            }
            refreshCandidateUI()
        } else {
            delegate?.typingKeyboard(self, didInsertText: "，")
        }
    }

    private func tapShift() {
        let now = ProcessInfo.processInfo.systemUptime
        if shiftState == .upperOnce && (now - lastShiftTapTime) < 0.35 {
            shiftState = .capsLock
        } else if shiftState == .lower {
            shiftState = .upperOnce
        } else {
            shiftState = .lower
        }
        lastShiftTapTime = now
        updateShiftVisuals()
    }

    private func applyAutoCapitalizationIfNeeded(beforeInput: String?) {
        guard autoCapitalizeEnabled, allowsCapitalization, layout == .qwertyEn, shiftState != .capsLock else { return }
        guard let before = beforeInput, !before.isEmpty else {
            if shiftState == .lower {
                shiftState = .upperOnce
                updateShiftVisuals()
            }
            return
        }
        let shouldCap = before.hasSuffix(". ") || before.hasSuffix("! ") || before.hasSuffix("? ") || before.hasSuffix("\n")
        if shouldCap && shiftState == .lower {
            shiftState = .upperOnce
            updateShiftVisuals()
        }
    }

    private func updateShiftVisuals() {
        guard layout == .qwertyEn else {
            for item in letterButtons { item.button.setTitle(item.lower, for: .normal) }
            return
        }
        let upper = shiftState != .lower
        for item in letterButtons {
            item.button.setTitle(upper ? item.lower.uppercased() : item.lower, for: .normal)
        }
        let symbol: String
        switch shiftState {
        case .lower: symbol = "shift"
        case .upperOnce: symbol = "shift.fill"
        case .capsLock: symbol = "capslock.fill"
        }
        shiftButton?.setImage(
            UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)),
            for: .normal
        )
    }

    private func tapSpace() {
        if layout.isChinese && activeEngine.state.isComposing {
            lastSpaceTapTime = 0
            _ = acceptFirstCandidate(finish: false)
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        if doubleSpacePeriodEnabled && !isSensitiveField && (now - lastSpaceTapTime) < 0.38,
           let anchor = lastSpaceAnchor, delegate?.typingKeyboardInsertionAnchor(self, after: " ") == anchor {
            lastSpaceTapTime = 0
            let period = layout.isChinese ? "。" : ". "
            delegate?.typingKeyboard(self, didReplaceWordOfLength: 1, with: period)
            return
        }
        lastSpaceTapTime = now
        englishEngine.reset()
        delegate?.typingKeyboard(self, didInsertText: " ")
        lastSpaceAnchor = doubleSpacePeriodEnabled && !isSensitiveField
            ? delegate?.typingKeyboardInsertionAnchor(self, after: " ") : nil
        refreshCandidateUI()
    }

    private func tapReturn() {
        lastSpaceTapTime = 0
        if layout.isChinese && activeEngine.state.isComposing {
            if let raw = activeEngine.commitRaw() {
                delegate?.typingKeyboard(self, didInsertText: raw)
            }
            refreshCandidateUI()
        } else {
            englishEngine.reset()
            refreshCandidateUI()
            delegate?.typingKeyboardDidReturn(self)
        }
    }

    // 退格长按分段加速
    private func startDeleteHold() {
        stopDeleteRepeat()
        deleteDidRepeat = false
        lastSpaceTapTime = 0
        deleteStartedInComposition = layout.isChinese && activeEngine.state.isComposing
        if deleteStartedInComposition {
            restoreOnClear = (activeEngine as? NBRimeInputEngine)?.makeCompositionRestore()
            performSingleBackspace()
        } else {
            extendDeletion = delegate?.typingKeyboardBeginDelete(self)
        }
        deleteHoldStartedAt = ProcessInfo.processInfo.systemUptime
        deleteRepeatInterval = 0.075
        deleteRepeatTimer = Timer.scheduledTimer(withTimeInterval: 0.34, repeats: false) { [weak self] _ in
            self?.scheduleNextDeleteTick()
        }
    }

    private func scheduleNextDeleteTick() {
        if deleteStartedInComposition && !activeEngine.state.isComposing { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - deleteHoldStartedAt
        deleteRepeatInterval = elapsed > 1.25 ? 0.042 : 0.075
        deleteRepeatTimer = Timer.scheduledTimer(withTimeInterval: deleteRepeatInterval, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.deleteDidRepeat = true
            self.performSingleBackspace()
            self.scheduleNextDeleteTick()
        }
    }

    private func performSingleBackspace() {
        lastSpaceTapTime = 0
        if activeEngine.handleBackspace() {
            refreshCandidateUI()
        } else if !deleteStartedInComposition {
            delegate?.typingKeyboardDidBackspace(self)
        }
    }

    private func stopDeleteRepeat() {
        deleteRepeatTimer?.invalidate()
        deleteRepeatTimer = nil
        restoreOnClear = nil
        extendDeletion = nil
    }

    private func tapOpenSymbols() {
        guard acceptFirstCandidate(finish: true) else { return }
        if !layout.isChinese {
            englishEngine.reset()
            refreshCandidateUI()
        }
        panelPage = .symbols1
        rebuildKeyGrid()
    }

    private func tapToggleSymbolPage() {
        panelPage = (panelPage == .symbols1) ? .symbols2 : .symbols1
        rebuildKeyGrid()
    }

    private func tapReturnToLetters() {
        panelPage = .letters
        rebuildKeyGrid()
    }

    private func tapToggleLanguage() {
        guard commitPendingIfNeeded() else { return }
        let next: NBTypingLayout = layout.isChinese ? .qwertyEn : preferredChineseLayout
        setLayout(next, notify: true)
    }

    @objc private func tapLayoutSegment(_ sender: UIButton) {
        let next: NBTypingLayout = isSensitiveField ? .qwertyEn : (sender.tag == 1 ? .t9Zh : .qwertyZh)
        guard next != layout || panelPage != .letters else { return }
        hapticSoft()
        guard commitPendingIfNeeded() else { return }
        setLayout(next, notify: next != layout, animated: true)
    }

    @objc private func tapVoiceBack() {
        hapticLight()
        guard commitPendingIfNeeded() else { return }
        delegate?.typingKeyboardDidRequestVoiceMode(self)
    }

    @objc private func handleLongPressSettings(_ gr: UILongPressGestureRecognizer) {
        guard gr.state == .began else { return }
        voiceBackButton.suppressNextTap()
        hapticLight()
        delegate?.typingKeyboardDidRequestOpenSettings(self)
    }

    @objc private func tapOpenSettings() {
        hapticLight()
        guard commitPendingIfNeeded() else { return }
        delegate?.typingKeyboardDidRequestOpenSettings(self)
    }

    @objc private func tapDismiss() {
        hapticSoft()
        guard commitPendingIfNeeded() else { return }
        delegate?.typingKeyboardDidRequestDismiss(self)
    }

    @objc private func tapExitOneHanded() {
        hapticSoft()
        oneHandedMode = .off
        updateOneHandedConstraints(animated: true)
        delegate?.typingKeyboard(self, didChangeOneHandedMode: .off)
    }

    @objc private func tapFlipOneHanded() {
        hapticSoft()
        oneHandedMode = (oneHandedMode == .left) ? .right : .left
        updateOneHandedConstraints(animated: true)
        delegate?.typingKeyboard(self, didChangeOneHandedMode: oneHandedMode)
    }

    @objc private func toggleCandidateDrawer() {
        guard !displayedCandidates.isEmpty else { return }
        hapticSoft()
        setCandidateDrawer(open: !isCandidateDrawerOpen)
    }

    @objc private func tapDrawerAction(_ sender: UIButton) {
        guard isCandidateDrawerOpen else { return }
        if sender === drawerBackspace {
            // 仅撤销音节或组字，不把展开区的退格传给宿主。
            guard layout.isChinese, activeEngine.handleBackspace() else { return }
            hapticSoft()
            refreshCandidateUI()
            return
        }
        let list = candidateDrawerCollectionView!
        // 整行翻页，保留一行上下文。长候选占多行时也从完整的词开始。
        let forward = sender === drawerNext
        let step = max(44, list.bounds.height - 44)
        let limit = max(0, list.contentSize.height - list.bounds.height)
        let target = list.contentOffset.y + (forward ? step : -step)
        var offset = min(limit, max(0, target))
        if offset > 0, offset < limit {
            let area = CGRect(x: 0, y: max(0, offset - 52), width: list.bounds.width, height: 104)
            let starts = list.collectionViewLayout.layoutAttributesForElements(in: area)?.map { $0.frame.minY } ?? []
            if let closest = starts.filter({ forward ? $0 > list.contentOffset.y : $0 < list.contentOffset.y })
                .min(by: { abs($0 - target) < abs($1 - target) }), abs(closest - target) <= 32 {
                offset = min(limit, closest)
            }
        }
        guard offset != list.contentOffset.y else { return }
        hapticSelection()
        list.setContentOffset(CGPoint(x: 0, y: offset), animated: true)
    }

    private func updateDrawerActions() {
        guard isCandidateDrawerOpen, let list = candidateDrawerCollectionView else { return }
        drawerPrevious.isEnabled = list.contentOffset.y > 0.5
        drawerNext.isEnabled = list.contentOffset.y + list.bounds.height < list.contentSize.height - 0.5
    }

    /// 用原始候选索引衔接两种排版。边缘只露出一点的字不作为起点。
    private func visibleCandidateAnchor(in list: UICollectionView) -> IndexPath? {
        let horizontal = list === candidateCollectionView
        let paths = list.indexPathsForVisibleItems.sorted()
        return paths.first { path in
            guard let frame = list.layoutAttributesForItem(at: path)?.frame else { return false }
            let visible = frame.intersection(list.bounds)
            return horizontal ? visible.width >= 22 : visible.height >= 22
        } ?? paths.first
    }

    private func setCandidateDrawer(open: Bool) {
        guard open != isCandidateDrawerOpen else { return }
        let source = open ? candidateCollectionView! : candidateDrawerCollectionView!
        source.setContentOffset(source.contentOffset, animated: false)
        let offset = source.contentOffset
        let resumeStrip = !open && drawerEntry?.generation == candidateGeneration
            && abs(offset.y - (drawerEntry?.drawerY ?? 0)) <= 0.5
        let showing = open || (!candidateBar.isHidden && !activeEngine.state.candidates.isEmpty)
        let anchor = showing && !resumeStrip ? visibleCandidateAnchor(in: source) : nil
        isCandidateDrawerOpen = open
        candidateDrawer.isHidden = !open
        gridAreaHost.isHidden = open
        pressedCandidate = nil
        layoutCandidateHeader()
        expandCandidatesButton.accessibilityLabel = open ? "收起候选词" : "展开候选词"
        expandCandidatesButton.setImage(
            open ? UIImage(systemName: "chevron.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)) : dismissButton.image(for: .normal),
            for: .normal
        )
        if open {
            drawerBackspace.isHidden = !layout.isChinese
            keyGridRouter.cancelAllTouches()
            hideKeyPopup()
        }
        // 只有当前列表持有候选，另一份不参与触摸、分页或布局。
        candidateCollectionView.reloadData()
        candidateDrawerCollectionView.reloadData()
        if showing {
            layoutIfNeeded()
            let destination = open ? candidateDrawerCollectionView! : candidateCollectionView!
            destination.layoutIfNeeded()
            if let anchor, displayedCandidates.indices.contains(anchor.item) {
                destination.scrollToItem(at: anchor, at: open ? .top : .left, animated: false)
            } else {
                // 若只展开看了一眼，收起时精确保留横条原本的偏移，避免按整行回跳。
                let limit = max(0, destination.contentSize.width - destination.bounds.width)
                let x = resumeStrip ? min(limit, max(0, drawerEntry?.stripX ?? 0)) : 0
                destination.setContentOffset(CGPoint(x: x, y: 0), animated: false)
            }
        }
        if open {
            drawerEntry = (candidateGeneration, offset.x, candidateDrawerCollectionView.contentOffset.y)
            updateDrawerActions()
        } else {
            drawerEntry = nil
        }
    }

    private func commitPendingIfNeeded() -> Bool {
        if layout.isChinese { return acceptFirstCandidate(finish: true, allowRaw: false) }
        englishEngine.reset()
        refreshCandidateUI()
        return true
    }

    // MARK: - 候选词与 T9 音节栏刷新（复用池零重建）

    private func refreshCandidateUI() {
        let st = activeEngine.state
        let showCandidates = st.isComposing && !isSensitiveField && !isTrackpadHintVisible && voiceRibbonMode == .hidden
        if showCandidates { trackpadHintLabel.isHidden = true }
        toolbarContainer.isHidden = showCandidates || !trackpadHintLabel.isHidden || voiceRibbonMode != .hidden
        candidateBar.isHidden = !showCandidates
        if !showCandidates || st.candidates.isEmpty { setCandidateDrawer(open: false) }
        expandCandidatesButton.isHidden = st.candidates.isEmpty
        noMatchHint.isHidden = !(layout.isT9 && st.isComposing && st.candidates.isEmpty && !st.hasMoreCandidates)
        let preeditChanged = composingLabel.display(st)
        if displayedCandidates != st.candidates || preeditChanged
            || hasMoreCandidates != st.hasMoreCandidates {
            candidateGeneration &+= 1
            hasMoreCandidates = st.hasMoreCandidates
            displayedCandidates = st.candidates
            layoutCandidateHeader()
            if layout.isT9 && hasMoreCandidates && !st.candidates.isEmpty && st.selectedSyllableIndex == nil {
                // 例如 94664 的 xi 在第 100 项之后。停键再找低频音，不让每次敲键都查三页。
                let generation = candidateGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
                    guard let self, self.candidateGeneration == generation,
                          self.displayedCandidates.count == st.candidates.count else { return }
                    self.scheduleNextCandidatePage(pages: 2)
                }
            }
            candidateCollectionView.reloadData()
            candidateCollectionView.setContentOffset(.zero, animated: false)
            if isCandidateDrawerOpen {
                candidateDrawerCollectionView.reloadData()
                candidateDrawerCollectionView.setContentOffset(.zero, animated: false)
                candidateDrawerCollectionView.layoutIfNeeded()
                updateDrawerActions()
            }
        }
        if showCandidates && displayedCandidates.isEmpty && hasMoreCandidates {
            scheduleNextCandidatePage()
        }
        if layout == .qwertyZh && panelPage == .letters {
            shiftButton?.setTitle(st.isComposing ? "分词" : "，", for: .normal)
            shiftButton?.titleLabel?.font = .systemFont(ofSize: st.isComposing ? 14 : 18)
        }
        updateCompositionKeys()
        updateKeyProbabilityWeights()
        if layout == .t9Zh && panelPage == .letters {
            rebuildT9SideColumn()
            t9SeparatorButton?.updateT9Separator(composing: st.isComposing)
        }
    }

    // willDisplay 发生在布局期间，下一次主循环只为同一串输入追加。追加不清空高亮或滚动位置。
    private func scheduleNextCandidatePage(pages: Int = 1) {
        guard hasMoreCandidates, pendingPageGeneration != candidateGeneration, !candidateBar.isHidden,
              let engine = activeEngine as? NBRimeInputEngine else { return }
        let generation = candidateGeneration
        pendingPageGeneration = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.candidateGeneration == generation else { return }
            self.pendingPageGeneration = nil
            guard !self.candidateBar.isHidden, self.activeEngine === engine else { return }
            let oldCount = self.displayedCandidates.count
            engine.loadMoreCandidates(pages: pages)
            let next = engine.state
            if oldCount == 0 {
                self.refreshCandidateUI()
                return
            }
            if self.layout.isT9 {
                self.composingLabel.display(next)
                self.rebuildT9SideColumn()
            }
            let list = self.isCandidateDrawerOpen ? self.candidateDrawerCollectionView! : self.candidateCollectionView!
            // 翻页请求可能与展开、收起交错，先让列表读取追加前的项数。
            let canAppend = list.numberOfItems(inSection: 0) == oldCount
            self.displayedCandidates = next.candidates
            self.hasMoreCandidates = next.hasMoreCandidates
            if next.candidates.count > oldCount {
                let paths = (oldCount..<next.candidates.count).map { IndexPath(item: $0, section: 0) }
                UIView.performWithoutAnimation {
                    if canAppend { list.insertItems(at: paths) } else { list.reloadData() }
                    if self.isCandidateDrawerOpen {
                        list.layoutIfNeeded()
                        self.updateDrawerActions()
                    }
                }
            } else if next.hasMoreCandidates {
                // 锁音时整页可能都不匹配。分次找下一页，期间可以继续打字或取消。
                self.scheduleNextCandidatePage()
            }
        }
    }

    private func updateKeyProbabilityWeights() {
        guard panelPage == .letters else {
            keyGridRouter.letterWeights = [:]
            return
        }
        switch layout {
        case .qwertyZh:
            keyGridRouter.letterWeights = NBKeyProbabilityModel.chineseWeights(for: activeEngine.state.composingText)
        case .qwertyEn:
            keyGridRouter.letterWeights = NBKeyProbabilityModel.englishWeights(for: currentEnglishPrefix)
        case .t9Zh:
            keyGridRouter.letterWeights = [:]
        }
    }

    private func rebuildT9SideColumn() {
        guard let stack = t9SyllableStack else { return }
        let pal = palette()
        let syllables = activeEngine.state.syllables
        let selectedSyl = activeEngine.state.selectedSyllableIndex
        let isSyllable = activeEngine.state.isComposing
        let items = isSyllable ? syllables : ["？", "！", "、", "：", "；", "…", "～"]
        let appended = !t9SideCurrentItems.isEmpty && items.starts(with: t9SideCurrentItems)
        let itemsChanged = t9SideCurrentItems != items && !appended
        t9SideCurrentItems = items
        t9SideIsSyllableMode = isSyllable

        // 复用按钮池，避免九宫格每敲一键销毁/重建整列 UIButton 与约束导致掉帧
        while t9SideButtonPool.count < items.count {
            let idx = t9SideButtonPool.count
            let btn = NBSyllableButton(type: .system)
            btn.tag = idx
            btn.layer.cornerRadius = 9
            btn.layer.cornerCurve = .continuous
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.titleLabel?.adjustsFontSizeToFitWidth = true
            btn.titleLabel?.minimumScaleFactor = 0.70
            let height = btn.heightAnchor.constraint(equalToConstant: t9SyllableScroll?.itemHeight ?? 40)
            t9SyllableScroll?.itemHeights.append(height)
            height.priority = .init(999)  // 让隐藏的复用按钮可以折叠到零高。
            height.isActive = true
            btn.addTarget(self, action: #selector(handleT9SideButtonTap(_:)), for: .touchUpInside)
            t9SideButtonPool.append(btn)
            stack.addArrangedSubview(btn)
        }

        for (idx, btn) in t9SideButtonPool.enumerated() {
            if btn.isTracking, !items.indices.contains(idx) || btn.currentTitle != items[idx] {
                btn.cancelTracking(with: nil)
            }
            guard idx < items.count else {
                btn.isHidden = true
                continue
            }
            btn.isHidden = false
            let title = items[idx]
            let isSelected = isSyllable && (selectedSyl == idx)
            btn.setTitle(title, for: .normal)
            btn.titleLabel?.transform = isSyllable ? .identity : DefaultKeys.punctuationOffset(title)
            btn.titleLabel?.font = .systemFont(ofSize: isSyllable ? 16 : 18, weight: isSelected ? .bold : .regular)
            btn.setTitleColor(pal.ink, for: .normal)
            btn.backgroundColor = isSelected ? pal.keyFace : .clear
            btn.accessibilityTraits = isSelected ? [.button, .selected] : .button
        }
        if itemsChanged, let scroll = t9SyllableScroll {
            scroll.layoutIfNeeded()
            if let selectedSyl, items.indices.contains(selectedSyl) {
                let btn = t9SideButtonPool[selectedSyl]
                scroll.scrollRectToVisible(btn.convert(btn.bounds, to: scroll), animated: false)
            } else {
                scroll.setContentOffset(.zero, animated: false)
            }
        }
    }

    @objc private func handleT9SideButtonTap(_ sender: UIButton) {
        guard gridConfiguration?.kind == .t9, !isCandidateDrawerOpen else { return }
        let idx = sender.tag
        guard t9SideCurrentItems.indices.contains(idx) else { return }
        hapticSoft()
        if t9SideIsSyllableMode {
            activeEngine.selectSyllable(at: idx)
            refreshCandidateUI()
        } else {
            handleSwipeUpCommit(t9SideCurrentItems[idx])
        }
    }

    private func handleSelectCandidate(at index: Int) {
        guard displayedCandidates.indices.contains(index), activeEngine.state.candidates == displayedCandidates else { return }
        lastSpaceTapTime = 0
        hapticSoft()
        if layout == .qwertyEn {
            let wordLen = englishEngine.currentWordLength
            if let chosen = englishEngine.selectCandidate(at: index) {
                delegate?.typingKeyboard(self, didReplaceWordOfLength: wordLen, with: chosen + " ")
            }
        } else {
            if let chosen = activeEngine.selectCandidate(at: index) {
                delegate?.typingKeyboard(self, didInsertText: chosen)
            }
        }
        // 局部确认后继续在原来的候选面板选下一段。
        if !activeEngine.state.isComposing { setCandidateDrawer(open: false) }
        refreshCandidateUI()
    }

    // MARK: - 气泡与触控板提示

    private func showKeyPopup(for button: UIButton, text: String, isSwipeAccent: Bool) {
        guard !isSensitiveField else { return }
        popupHideWorkItem?.cancel()
        popupHideWorkItem = nil
        let frameInSelf = button.convert(button.bounds, to: self)
        let popupWidth = max(48, frameInSelf.width + 16)
        let popupHeight: CGFloat = metrics.inlinePreedit ? 40 : (candidateBar.isHidden ? 50 : 42)
        keyPopup.frame = CGRect(
            x: max(4, min(bounds.width - popupWidth - 4, frameInSelf.midX - popupWidth / 2)),
            y: max(4, frameInSelf.minY - popupHeight - 3),
            width: popupWidth,
            height: popupHeight
        )
        keyPopup.configure(text: text, palette: palette(), isAccent: isSwipeAccent)
        keyPopup.isHidden = false
        bringSubviewToFront(keyPopup)
    }

    private func hideKeyPopup(delayed: Bool = false) {
        popupHideWorkItem?.cancel()
        popupHideWorkItem = nil
        guard delayed else {
            keyPopup.isHidden = true
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.keyPopup.isHidden = true
            self?.popupHideWorkItem = nil
        }
        popupHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.055, execute: work)
    }

    private func showTrackpadHint() {
        isTrackpadHintVisible = true
        trackpadHintLabel.text = "◀  滑动移动光标  ▶"
        trackpadHintLabel.textColor = palette().mutedInk
        toolbarContainer.isHidden = true
        candidateBar.isHidden = true
        trackpadHintLabel.isHidden = false
    }

    private func hideTrackpadHint() {
        guard isTrackpadHintVisible else { return }
        isTrackpadHintVisible = false
        if voiceRibbonMode == .hidden {
            trackpadHintLabel.isHidden = true
            refreshCandidateUI()
        }
    }

    // MARK: - 主题配色（Liquid Glass 原生单色通透）

    struct Palette {
        let backdrop: UIColor
        let keyFace: UIColor
        let functionFace: UIColor
        let primaryFace: UIColor
        let primaryInk: UIColor
        let ink: UIColor
        let mutedInk: UIColor
        let accentInk: UIColor
        let accentSoft: UIColor
        let border: UIColor
        let shadowOpacity: Float
    }

    fileprivate func palette() -> Palette {
        let dark = traitCollection.userInterfaceStyle == .dark
        return Palette(
            backdrop: UIColor(white: 0.5, alpha: 0.006),
            keyFace: DefaultKeys.keyFace,
            functionFace: DefaultKeys.functionFace,
            primaryFace: DefaultKeys.primaryFace,
            primaryInk: DefaultKeys.primaryInk,
            ink: DefaultKeys.ink,
            mutedInk: DefaultKeys.mutedInk,
            accentInk: DefaultKeys.ink,
            accentSoft: DefaultKeys.selectionFace,
            border: .clear,
            shadowOpacity: dark ? 0.2 : 0.13
        )
    }

    private func applyTheme() {
        let pal = palette()
        backgroundColor = pal.backdrop

        voiceBackButton.pillColor = .clear
        voiceBackButton.tintColor = pal.mutedInk
        oneHandedExpandButton.tintColor = pal.mutedInk
        oneHandedFlipButton.tintColor = pal.mutedInk
        updateLayoutSegmentUI()

        settingsButton.pillColor = .clear
        settingsButton.tintColor = pal.mutedInk
        dismissButton.tintColor = pal.mutedInk
        trackpadHintLabel.textColor = pal.mutedInk
        expandCandidatesButton.tintColor = pal.mutedInk
        drawerActions.tintColor = pal.mutedInk
        for button in drawerActions.arrangedSubviews { button.backgroundColor = DefaultKeys.chipFace }

        t9SyllableScroll?.superview?.backgroundColor = pal.functionFace
        for btn in grid.keys {
            btn.applyPalette(pal)
        }
        candidateCollectionView.reloadData()
        if isCandidateDrawerOpen {
            candidateDrawerCollectionView.reloadData()
        }
    }

    private func disableScrollEdgeBlur(_ scrollView: UIScrollView) {
        scrollView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 26.0, *) {
            scrollView.topEdgeEffect.isHidden = true
            scrollView.bottomEdgeEffect.isHidden = true
            scrollView.leftEdgeEffect.isHidden = true
            scrollView.rightEdgeEffect.isHidden = true
        }
    }

    // MARK: - 触感与系统按键音（0ms 响应）

    private func prepareHaptics() {
        guard hapticStrength != .off else { return }
        impactSoft.prepare()
        impactLight.prepare()
        selectionFeedback.prepare()
    }

    private func triggerKeyDownFeedback(for btn: NBTypingKeyButton) {
        if keySoundEnabled {
            switch btn.keyKind {
            case .delete:
                AudioServicesPlaySystemSound(1155)
            case .action, .command, .space:
                AudioServicesPlaySystemSound(1156)
            case .letter, .symbol:
                // 优先走苹果为键盘扩展开放的零延迟原生按键音通路
                UIDevice.current.playInputClick()
            }
        }
        switch hapticStrength {
        case .off: break
        case .light:
            impactSoft.impactOccurred(intensity: 0.48)
            impactSoft.prepare()
        case .medium:
            if btn.keyRole == .letter {
                impactLight.impactOccurred(intensity: 0.72)
                impactLight.prepare()
            } else {
                impactMedium.impactOccurred(intensity: 0.80)
                impactMedium.prepare()
            }
        }
    }

    private func hapticSoft() {
        switch hapticStrength {
        case .off: break
        case .light: impactSoft.impactOccurred(intensity: 0.45)
        case .medium: impactLight.impactOccurred(intensity: 0.65)
        }
    }

    private func hapticLight() {
        switch hapticStrength {
        case .off: break
        case .light: impactLight.impactOccurred(intensity: 0.55)
        case .medium: impactMedium.impactOccurred(intensity: 0.78)
        }
    }

    private func hapticSelection() {
        guard hapticStrength != .off else { return }
        selectionFeedback.selectionChanged()
        selectionFeedback.prepare()
    }

    @discardableResult
    private func pinFill(_ child: UIView, in parent: UIView) -> NSLayoutConstraint {
        let top = child.topAnchor.constraint(equalTo: parent.topAnchor)
        NSLayoutConstraint.activate([
            top,
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
        ])
        return top
    }
}

// MARK: - 候选词 UICollectionView 数据源与代理

extension NBTypingKeyboardView: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === candidateDrawerCollectionView { updateDrawerActions() }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        (collectionView === candidateDrawerCollectionView) == isCandidateDrawerOpen ? displayedCandidates.count : 0
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: NBCandidateChipCell.reuseID, for: indexPath) as! NBCandidateChipCell
        let item = displayedCandidates[indexPath.item]
        cell.configure(text: item.text, isFirst: indexPath.item == 0 && !item.requiresExplicitSelection,
                       inDrawer: collectionView === candidateDrawerCollectionView, palette: palette())
        return cell
    }

    private func isActiveCandidateList(_ list: UICollectionView) -> Bool {
        !candidateBar.isHidden && list === (isCandidateDrawerOpen ? candidateDrawerCollectionView : candidateCollectionView)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        guard isActiveCandidateList(collectionView) else { return }
        if indexPath.item + (isCandidateDrawerOpen ? 8 : 5) >= displayedCandidates.count { scheduleNextCandidatePage() }
    }

    func collectionView(_ collectionView: UICollectionView, didHighlightItemAt indexPath: IndexPath) {
        guard isActiveCandidateList(collectionView) else { return }
        hideKeyPopup()
        pressedCandidate = (collectionView, indexPath, candidateGeneration)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard isActiveCandidateList(collectionView), displayedCandidates.indices.contains(indexPath.item) else { return }
        collectionView.deselectItem(at: indexPath, animated: false)
        let press = pressedCandidate
        pressedCandidate = nil
        guard !collectionView.isDragging,
              let cell = collectionView.cellForItem(at: indexPath),
              cell.accessibilityLabel == displayedCandidates[indexPath.item].text else { return }
        if let press {
            guard press.view === collectionView, press.path == indexPath, press.generation == candidateGeneration else { return }
        }
        handleSelectCandidate(at: indexPath.item)
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        guard displayedCandidates.indices.contains(indexPath.item) else { return .zero }
        let rawText = displayedCandidates[indexPath.item].text
        let isFirst = indexPath.item == 0 && !displayedCandidates[indexPath.item].requiresExplicitSelection
        let cacheKey = isFirst ? "1:\(rawText)" : "0:\(rawText)"
        let text = rawText as NSString
        let font = NBCandidateChipCell.font(first: isFirst)
        let textWidth: CGFloat
        if let cached = candidateWidthCache[cacheKey] {
            textWidth = cached
        } else {
            let measured = ceil(text.size(withAttributes: [.font: font]).width)
            if candidateWidthCache.count > 512 { candidateWidthCache.removeAll(keepingCapacity: true) }
            candidateWidthCache[cacheKey] = measured
            textWidth = measured
        }
        if collectionView === candidateCollectionView {
            let available = max(1, collectionView.bounds.width)
            let slots = max(1, floor(available / 46))
            let scale = max(1, collectionView.traitCollection.displayScale)
            let unit = floor(available * scale / slots) / scale
            let span = ceil((textWidth + 14) / unit)
            return CGSize(width: unit * span, height: max(1, collectionView.bounds.height))
        }
        // 短词共享一行，长词按实测宽度跨列。极长的整句允许折行。
        let scale = max(1, collectionView.traitCollection.displayScale)
        let available = max(1, collectionView.bounds.width - 8)
        let columns = max(1, floor(available / 51))
        let unit = available / columns
        let span = min(columns, max(1, ceil((textWidth + 10) / unit)))
        let width = max(1, floor(span * unit * scale) / scale)
        let rows = min(5, max(1, floor(collectionView.bounds.height / 44)))
        var height = max(44, floor(collectionView.bounds.height * scale / rows) / scale)
        if textWidth > width - 8 {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byCharWrapping
            let wrapped = text.boundingRect(with: CGSize(width: max(1, width - 8), height: .greatestFiniteMagnitude),
                                            options: .usesLineFragmentOrigin,
                                            attributes: [.font: font, .paragraphStyle: style], context: nil)
            height = max(height, ceil(wrapped.height) + 10)
        }
        return CGSize(width: width, height: height)
    }
}

/// 宽度决定列数，高度决定行数。旋转或切换键盘高度时一起重算。
private final class NBCandidateDrawerLayout: UICollectionViewFlowLayout {
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.size != collectionView?.bounds.size || super.shouldInvalidateLayout(forBoundsChange: newBounds)
    }

    override func invalidationContext(forBoundsChange newBounds: CGRect) -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forBoundsChange: newBounds)
        if newBounds.size != collectionView?.bounds.size {
            (context as? UICollectionViewFlowLayoutInvalidationContext)?.invalidateFlowLayoutDelegateMetrics = true
        }
        return context
    }
}

private final class NBCandidateStrip: UICollectionView {
    private let fade = CAGradientLayer()

    override func layoutSubviews() {
        super.layoutSubviews()
        applyEdgeFade(fade)
    }
}

private extension UIScrollView {
    /// 只淡出可继续滑动的一侧，避免边缘残留截断的字形。
    func applyEdgeFade(_ fade: CAGradientLayer) {
        guard bounds.width > 0, contentSize.width > bounds.width else {
            layer.mask = nil
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if layer.mask == nil {
            fade.startPoint = CGPoint(x: 0, y: 0.5)
            fade.endPoint = CGPoint(x: 1, y: 0.5)
            let clear = UIColor.clear.cgColor, opaque = UIColor.black.cgColor
            fade.colors = [clear, opaque, opaque, clear]
            layer.mask = fade
        }
        let edge = min(0.2, 18 / bounds.width)
        let left = bounds.minX > 0.5 ? edge : 0
        let right = bounds.maxX < contentSize.width - 0.5 ? 1 - edge : 1
        fade.locations = [0, NSNumber(value: Double(left)), NSNumber(value: Double(right)), 1]
        fade.frame = bounds
        CATransaction.commit()
    }
}

private final class NBSyllableButton: UIButton {
    override func layoutSubviews() {
        super.layoutSubviews()
        titleLabel?.center = CGPoint(x: bounds.midX, y: bounds.midY).applying(DefaultKeys.punctuationOffset(currentTitle))
    }
}

// 纵向滑动时 UIScrollView 可以取消按钮的触摸，松手不会误选音节。
private final class NBSyllableScrollView: UIScrollView {
    var itemHeights: [NSLayoutConstraint] = []
    private(set) var itemHeight: CGFloat = 40

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.height > 4 else { return }
        let visible = bounds.height >= 144 ? 4 : 3
        let height = (bounds.height - 4) / CGFloat(visible)
        guard height != itemHeight else { return }
        itemHeight = height
        for constraint in itemHeights { constraint.constant = height }
    }

    override func touchesShouldCancel(in view: UIView) -> Bool {
        view is UIButton || super.touchesShouldCancel(in: view)
    }
}

// MARK: - 候选词复用 Cell

private final class NBCandidateChipCell: UICollectionViewCell {
    static let reuseID = "NBCandidateChipCell"

    private let divider = UIView()
    private var idleFace: UIColor = .clear
    private let pill = UIView()

    static func font(first: Bool) -> UIFont {
        .systemFont(ofSize: 20, weight: first ? .semibold : .regular)
    }

    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.backgroundColor = .separator
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.layer.cornerRadius = 12
        pill.layer.cornerCurve = .continuous

        label.translatesAutoresizingMaskIntoConstraints = false
        label.textAlignment = .center
        label.lineBreakMode = .byCharWrapping

        contentView.addSubview(divider)
        contentView.addSubview(pill)
        contentView.addSubview(label)

        NSLayoutConstraint.activate([
            divider.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            divider.heightAnchor.constraint(equalToConstant: 0.5),

            pill.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
            pill.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),
            pill.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 3),
            pill.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -3),

            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(text: String, isFirst: Bool, inDrawer: Bool, palette: NBTypingKeyboardView.Palette) {
        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityTraits = .button
        label.text = text
        label.numberOfLines = inDrawer ? 0 : 1
        label.font = Self.font(first: isFirst)
        idleFace = isFirst ? palette.accentSoft : .clear
        updateHighlight()
        divider.isHidden = !inDrawer
    }

    override var isHighlighted: Bool {
        didSet {
            updateHighlight()
        }
    }

    private func updateHighlight() {
        pill.backgroundColor = isHighlighted ? DefaultKeys.primaryFace : idleFace
        label.textColor = isHighlighted ? DefaultKeys.primaryInk : DefaultKeys.ink
    }
}

// MARK: - 集中式多点触摸路由（双指快打 Rollover + 滑键改选 + 上滑符号 + 空格移光标 + 退格左滑）

private final class NBKeyGridRouterView: UIView {
    var swipeUpEnabled = true
    var spaceTrackpadEnabled = true
    var isComposingChinese: (() -> Bool)?

    var onKeyPressBegan: ((NBTypingKeyButton) -> Void)?
    var onKeyHighlightChanged: ((NBTypingKeyButton, Bool) -> Void)?
    var onKeyCommit: ((NBTypingKeyButton, Bool) -> Void)?
    var onKeyCancel: ((NBTypingKeyButton) -> Void)?
    var onDeleteSwipeLeft: (() -> Void)?
    var onSpaceTrackpadBegan: (() -> Void)?
    var onSpaceTrackpadStep: ((Int) -> Void)?
    var onSpaceTrackpadEnded: (() -> Void)?
    var onSpaceVoiceBegan: (() -> Void)?
    var onSpaceVoiceCancelChanged: ((Bool) -> Void)?
    var onSpaceVoiceEnded: ((Bool) -> Void)?

    private struct TouchSession {
        var initialKey: NBTypingKeyButton
        var currentKey: NBTypingKeyButton
        var startPoint: CGPoint
        var beganComposing: Bool
        var isSwipeUpActive: Bool = false
        var isTrackpadActive: Bool = false
        var isSpaceVoiceActive: Bool = false
        var isSpaceVoiceCancelling: Bool = false
        var spaceVoiceWorkItem: DispatchWorkItem?
        var trackpadLastX: CGFloat = 0
        var didTriggerDeleteSwipe: Bool = false
    }

    private var keys: [NBTypingKeyButton] = []
    private var cachedFrames: [ObjectIdentifier: CGRect] = [:]
    private var sessions: [ObjectIdentifier: TouchSession] = [:]
    private var touchGeneration = 0
    /// 全域概率热区权重表（0.02 ~ 1.0）：根据当前语言与已输前缀实时驱动 Voronoi 变形场
    var letterWeights: [String: CGFloat] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = UIColor(white: 0.5, alpha: 0.006)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        rebuildFrameCache()
    }

    func registerKeys(_ buttons: [NBTypingKeyButton]) {
        keys = buttons
        for b in buttons {
            // 由路由器统一接管触摸，保留视觉渲染
            b.isUserInteractionEnabled = false
        }
        cachedFrames.removeAll(keepingCapacity: true)
    }

    private func rebuildFrameCache() {
        var next: [ObjectIdentifier: CGRect] = [:]
        next.reserveCapacity(keys.count)
        for b in keys {
            next[ObjectIdentifier(b)] = b.convert(b.bounds, to: self)
        }
        cachedFrames = next
    }

    private func frame(of btn: NBTypingKeyButton) -> CGRect {
        if let rect = cachedFrames[ObjectIdentifier(btn)], !rect.isEmpty {
            return rect
        }
        let rect = btn.convert(btn.bounds, to: self)
        cachedFrames[ObjectIdentifier(btn)] = rect
        return rect
    }

    func cancelAllTouches() {
        // 结束语音或触控板的回调可能同步切页。先摘下旧会话，禁止重复结算。
        touchGeneration &+= 1
        let previous = sessions
        sessions.removeAll()
        for (_, session) in previous {
            session.spaceVoiceWorkItem?.cancel()
            session.currentKey.isKeyPressed = false
            if session.isTrackpadActive {
                onSpaceTrackpadEnded?()
            }
            if session.isSpaceVoiceActive {
                onSpaceVoiceEnded?(true)
            }
            onKeyCancel?(session.currentKey)
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // 仍接住全宽布局两侧 6pt 及底部 8pt 的留白。
        bounds.insetBy(dx: -6, dy: -8).contains(point)
    }

    private func accepts(_ point: CGPoint, for key: NBTypingKeyButton) -> Bool {
        frame(of: key).insetBy(dx: -6, dy: -8).contains(point)
    }

    /// 键帽内按实际落点选择。只有键帽外的间隙才使用邻键距离和语言概率。
    private func hitKey(at point: CGPoint, preferLettersOnly: Bool = false) -> NBTypingKeyButton? {
        guard self.point(inside: point, with: nil) else { return nil }
        let pool = keys.filter { key in
            !key.isHidden && key.alpha > 0.01 && !frame(of: key).isEmpty
                && (!preferLettersOnly || key.keyKind == .letter || key.keyKind == .symbol)
        }
        if let direct = pool.first(where: { frame(of: $0).contains(point) }) { return direct }

        var best: NBTypingKeyButton?
        var bestScore = CGFloat.greatestFiniteMagnitude
        let hasProbModel = !letterWeights.isEmpty

        for btn in pool {
            let rect = frame(of: btn)
            // 保留全键第二行的内缩留白，功能键和退格只在自身附近响应。
            if (btn.isActionKey || btn.keyKind == .delete) && !accepts(point, for: btn) { continue }
            // 边缘距离（在键内为 0）与归一化中心距离组合，形成平滑无断层的 Voronoi 场
            let clampedX = max(rect.minX, min(point.x, rect.maxX))
            let clampedY = max(rect.minY, min(point.y, rect.maxY))
            let edgeDist = hypot(point.x - clampedX, point.y - clampedY)
            // 水平容错略宽、垂直略严（降低上下串行），与边缘距离叠加
            let centerDist = hypot((point.x - rect.midX) * 0.85, (point.y - rect.midY) * 1.10)
            var score = edgeDist * 1.25 + centerDist * 0.45

            if hasProbModel, btn.keyKind == .letter, let letter = btn.keyLetter {
                let w = letterWeights[letter] ?? 0.35
                // 仅在相邻键的缝隙中作小幅修正。
                if edgeDist <= 8 { score -= (w - 0.5) * 4 }
            }

            if score < bestScore {
                bestScore = score
                best = btn
            }
        }
        return best
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // 栈内的按键可能在父视图 layoutSubviews 之后才完成布局（旋转、单手模式）。
        rebuildFrameCache()
        let generation = touchGeneration
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard generation == touchGeneration else { return }
            let pt = touch.location(in: self)
            // 全链路双指快打 Rollover：无论新按的是字母、空格、退格还是回车，
            // 只要前一根手指还按在字母/符号键上未抬起，立刻先结算前一键，杜绝吞最后一个字母！
            guard point(inside: pt, with: event) else { continue }
            // 另一指开始敲键时，不让悬着的切换、回车和退格在其后生效。
            let interrupted = sessions.filter {
                $0.value.initialKey.keyKind == .delete || $0.value.initialKey.keyKind == .command
            }
            for (id, held) in interrupted {
                sessions.removeValue(forKey: id)
                held.currentKey.isKeyPressed = false
                onKeyCancel?(held.currentKey)
            }
            let pendingIDs = sessions.compactMap { (id, s) -> ObjectIdentifier? in
                guard !s.isTrackpadActive, !s.isSpaceVoiceActive,
                      (s.currentKey.keyKind == .letter || s.currentKey.keyKind == .symbol) else { return nil }
                return id
            }
            for id in pendingIDs {
                if let s = sessions.removeValue(forKey: id) {
                    s.currentKey.isKeyPressed = false
                    onKeyCommit?(s.currentKey, s.isSwipeUpActive)
                }
            }

            // 双指快打结算前一键时，宿主可能同步切换了键面。
            guard generation == touchGeneration else { return }
            guard let key = hitKey(at: pt) else { continue }
            key.isKeyPressed = true
            let touchID = ObjectIdentifier(touch)
            var session = TouchSession(
                initialKey: key,
                currentKey: key,
                startPoint: pt,
                beganComposing: isComposingChinese?() == true,
                trackpadLastX: pt.x
            )

            // 长按空格键 0.32s 进入语音输入（若提前左右滑动则切换为光标触控板）
            if key.keyKind == .space {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, var active = self.sessions[touchID], !active.isTrackpadActive else { return }
                    active.isSpaceVoiceActive = true
                    active.spaceVoiceWorkItem = nil
                    self.sessions[touchID] = active
                    self.onSpaceVoiceBegan?()
                }
                session.spaceVoiceWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: work)
            }

            sessions[touchID] = session
            onKeyPressBegan?(key)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let generation = touchGeneration
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard var session = sessions[id] else { continue }
            let pt = touch.location(in: self)
            let dx = pt.x - session.startPoint.x
            let dy = pt.y - session.startPoint.y

            if session.initialKey.isActionKey {
                if !accepts(pt, for: session.initialKey) {
                    sessions.removeValue(forKey: id)
                    session.initialKey.isKeyPressed = false
                    onKeyCancel?(session.initialKey)
                }
                continue
            }

            // 0. 已进入长按空格语音态：上滑超过 46pt 切取消态，滑回恢复
            if session.isSpaceVoiceActive {
                let wantCancel = dy < -46
                let wantResume = dy > -32
                if wantCancel && !session.isSpaceVoiceCancelling {
                    session.isSpaceVoiceCancelling = true
                    sessions[id] = session
                    onSpaceVoiceCancelChanged?(true)
                } else if wantResume && session.isSpaceVoiceCancelling {
                    session.isSpaceVoiceCancelling = false
                    sessions[id] = session
                    onSpaceVoiceCancelChanged?(false)
                }
                continue
            }

            // 1. 空格键触控板移动光标
            if session.initialKey.keyKind == .space && spaceTrackpadEnabled {
                if !session.isTrackpadActive && abs(dx) > 12 && abs(dx) > abs(dy) * 1.1 {
                    session.spaceVoiceWorkItem?.cancel()
                    session.spaceVoiceWorkItem = nil
                    session.isTrackpadActive = true
                    session.trackpadLastX = pt.x
                    onSpaceTrackpadBegan?()
                    guard generation == touchGeneration else { return }
                }
                if session.isTrackpadActive {
                    let stepWidth: CGFloat = 11
                    let deltaX = pt.x - session.trackpadLastX
                    let steps = Int(deltaX / stepWidth)
                    if steps != 0 {
                        session.trackpadLastX += CGFloat(steps) * stepWidth
                        onSpaceTrackpadStep?(steps)
                        guard generation == touchGeneration else { return }
                    }
                    sessions[id] = session
                    continue
                }
            }

            // 2. 退格键左滑整词删除/清空组字
            if session.initialKey.keyKind == .delete {
                if !session.didTriggerDeleteSwipe && dx < -26 && abs(dx) > abs(dy) * 1.3 {
                    session.didTriggerDeleteSwipe = true
                    session.currentKey.isKeyPressed = false
                    onDeleteSwipeLeft?()
                    guard generation == touchGeneration else { return }
                }
                sessions[id] = session
                continue
            }

            // 3. 组字时上移仍输入原键，不能选中首词后再插入数字，也不能串到上一排。
            // 空码保留上滑直出。横向滑键和斜向改选仍按实际落点处理。
            let upward = dy < -10 && abs(dy) > abs(dx) * 1.35
            let protectInput = session.initialKey.keyKind == .letter
                && (session.beganComposing || isComposingChinese?() == true)
            if protectInput && upward {
                if session.currentKey !== session.initialKey || session.isSwipeUpActive {
                    session.currentKey.isKeyPressed = false
                    session.currentKey = session.initialKey
                    session.currentKey.isKeyPressed = true
                    session.isSwipeUpActive = false
                    onKeyHighlightChanged?(session.currentKey, false)
                }
                sessions[id] = session
                continue
            }
            if swipeUpEnabled, session.initialKey.swipeUpText != nil {
                let wantSwipeUp = upward && dy < -28
                if wantSwipeUp != session.isSwipeUpActive {
                    session.isSwipeUpActive = wantSwipeUp
                    // 上滑锁定在初始键上，避免误滑到上一行字母
                    if wantSwipeUp && session.currentKey !== session.initialKey {
                        session.currentKey.isKeyPressed = false
                        session.currentKey = session.initialKey
                        session.currentKey.isKeyPressed = true
                    }
                    onKeyHighlightChanged?(session.currentKey, wantSwipeUp)
                }
                if session.isSwipeUpActive {
                    sessions[id] = session
                    continue
                }
            }

            // 4. 滑键改选：加 10pt 移动死区，屏蔽大拇指肉垫形变与抬手微晃导致的串键
            if session.initialKey.keyKind == .letter || session.initialKey.keyKind == .symbol {
                let movedDist = hypot(dx, dy)
                let stayedOnKey = frame(of: session.currentKey).insetBy(dx: -4, dy: -5).contains(pt)
                if movedDist >= 10, !stayedOnKey,
                   let hovered = hitKey(at: pt, preferLettersOnly: true), hovered !== session.currentKey {
                    session.currentKey.isKeyPressed = false
                    session.currentKey = hovered
                    session.currentKey.isKeyPressed = true
                    onKeyHighlightChanged?(hovered, false)
                }
            }

            sessions[id] = session
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let session = sessions.removeValue(forKey: id) else { continue }
            session.spaceVoiceWorkItem?.cancel()
            session.currentKey.isKeyPressed = false

            if session.isSpaceVoiceActive {
                onSpaceVoiceEnded?(session.isSpaceVoiceCancelling)
                continue
            }
            if session.isTrackpadActive {
                onSpaceTrackpadEnded?()
                continue
            }
            if session.didTriggerDeleteSwipe {
                continue
            }

            let pt = touch.location(in: self)
            // 抬手可能没有最后一次移动回调，动作键仍需核实落点。
            if session.initialKey.isActionKey && !accepts(pt, for: session.initialKey) {
                onKeyCancel?(session.initialKey)
                continue
            }
            let draggedFarAway = pt.y < -80
            if session.isSwipeUpActive || !draggedFarAway {
                onKeyCommit?(session.currentKey, session.isSwipeUpActive)
            } else {
                onKeyCancel?(session.currentKey)
            }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let session = sessions.removeValue(forKey: id) else { continue }
            session.spaceVoiceWorkItem?.cancel()
            session.currentKey.isKeyPressed = false
            if session.isSpaceVoiceActive {
                onSpaceVoiceEnded?(true)
            }
            if session.isTrackpadActive {
                onSpaceTrackpadEnded?()
            }
            onKeyCancel?(session.currentKey)
        }
    }
}

/// 把拼音、已确认的前缀和锁定的读音放在同一可横滑行里。所有位置按 UTF-16 计算。
private final class NBPreeditView: UIScrollView {
    private let label = UILabel()
    private let caret = UIView()
    private let fade = CAGradientLayer()
    private let font = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium)
    private var line: CTLine?
    private var emphasis: [UIView] = []
    private var locks: [NSRange] = []
    private var cursor: Int?
    private var prefix = ""
    private var contentWidth: CGFloat = 0
    private var revealX: CGFloat?
    var onPosition: ((Int) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        showsHorizontalScrollIndicator = false
        alwaysBounceHorizontal = false
        clipsToBounds = true
        label.font = font
        label.textAlignment = .left
        addSubview(label)
        caret.backgroundColor = DefaultKeys.ink
        caret.layer.cornerRadius = 0.8
        caret.isHidden = true
        addSubview(caret)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(position(_:))))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { CGSize(width: contentWidth, height: 20) }

    @discardableResult
    func display(_ state: NBInputEngineState) -> Bool {
        let changed = state.composingText != label.text || locks != state.lockedSyllableRanges
            || prefix != state.confirmedPrefix
        guard changed || state.caretOffset != cursor else { return false }
        locks = state.lockedSyllableRanges
        cursor = state.caretOffset
        prefix = state.confirmedPrefix
        let attr = NSMutableAttributedString(string: state.composingText,
            attributes: [.font: font, .foregroundColor: DefaultKeys.ink])
        if !prefix.isEmpty, state.composingText.hasPrefix(prefix) {
            attr.addAttribute(.foregroundColor, value: DefaultKeys.ink,
                              range: NSRange(location: 0, length: prefix.utf16.count))
        }
        if let tail = state.composingText.range(of: "  ·  ") {
            attr.addAttribute(.foregroundColor, value: DefaultKeys.mutedInk,
                              range: NSRange(tail.lowerBound..., in: state.composingText))
        }
        for range in locks where NSMaxRange(range) <= attr.length {
            attr.addAttribute(.foregroundColor, value: DefaultKeys.ink, range: range)
            let end = NSMaxRange(range)
            if end < attr.length {
                attr.addAttribute(.kern, value: 7, range: NSRange(location: end, length: 1))
            }
        }
        label.attributedText = attr
        isHidden = attr.length == 0
        let line = CTLineCreateWithAttributedString(attr)
        self.line = line
        func x(_ index: Int) -> CGFloat {
            3 + CTLineGetOffsetForStringIndex(line, min(max(0, index), attr.length), nil)
        }
        contentWidth = ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))) + 8
        invalidateIntrinsicContentSize()
        while emphasis.count < locks.count {
            let segment = UIView()
            segment.backgroundColor = DefaultKeys.selectionFace
            segment.layer.cornerRadius = 5
            segment.layer.cornerCurve = .continuous
            insertSubview(segment, belowSubview: label)
            emphasis.append(segment)
        }
        for (i, segment) in emphasis.enumerated() {
            segment.isHidden = i >= locks.count
            if !segment.isHidden {
                let range = locks[i]
                segment.frame = CGRect(x: x(range.location) - 2, y: 0,
                                       width: x(NSMaxRange(range)) - x(range.location) + 4, height: 20)
            }
        }
        caret.isHidden = cursor == nil
        if let cursor {
            let mark = x(cursor) + (cursor == attr.length ? 1 : -0.75)
            caret.frame = CGRect(x: mark, y: 3, width: 1.6, height: 14)
            revealX = mark
        } else {
            let active = locks.last.map(NSMaxRange) ?? prefix.utf16.count
            revealX = x(active) + 30
        }
        setNeedsLayout()
        return changed
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = CGRect(x: 3, y: 0, width: max(0, contentWidth - 4), height: bounds.height)
        let size = CGSize(width: contentWidth, height: bounds.height)
        if size != contentSize { contentSize = size }
        defer { applyEdgeFade(fade) }
        guard bounds.width > 0, let x = revealX else { return }
        revealX = nil
        let margin = min(22, bounds.width / 4)
        let offset = min(x - margin, max(bounds.minX, x - bounds.width + margin))
        scroll(to: offset)
    }

    func panBy(_ steps: Int) { scroll(to: bounds.minX + CGFloat(steps) * 14) }

    private func scroll(to requested: CGFloat) {
        let x = max(0, min(contentWidth - bounds.width, requested))
        if x != bounds.minX { setContentOffset(CGPoint(x: x, y: 0), animated: false) }
    }

    @objc private func position(_ tap: UITapGestureRecognizer) {
        guard let line, let text = label.text, !text.isEmpty else { return }
        let point = tap.location(in: label)
        let index = CTLineGetStringIndexForPosition(line, CGPoint(x: max(0, point.x), y: 0))
        onPosition?(index == kCFNotFound ? text.utf16.count : index)
    }
}

// MARK: - 单个打字键帽与按压气泡

private final class NBTypingKeyButton: UIButton {
    enum Role {
        case letter
        case function
        case primary
    }

    enum Kind {
        case letter
        case symbol
        case space
        case delete
        case action
        case command
    }

    let keyRole: Role
    let keyKind: Kind
    var isActionKey: Bool { keyKind == .action || keyKind == .command }
    var keyLetter: String?
    var isPrimaryProminent: Bool = false
    var showsPopup: Bool = false
    var swipeUpText: String?
    var onCommitAction: (() -> Void)?

    private var normalFaceColor: UIColor = .clear
    private var pressedFaceColor: UIColor = .clear

    var popupDisplayText: String {
        currentTitle ?? ""
    }

    /// 0ms 瞬时变色反馈（不做缩放和渐变动画，彻底杜绝发粘感与点击 frame 抖动）
    var isKeyPressed: Bool = false {
        didSet {
            guard oldValue != isKeyPressed else { return }
            backgroundColor = isKeyPressed ? pressedFaceColor : normalFaceColor
        }
    }

    // 键面复用时只保留该键真正使用的子视图。
    private lazy var t9DigitLabel = UILabel()
    private lazy var t9LettersLabel = UILabel()
    private lazy var swipeHintLabel = UILabel()
    private lazy var spaceTitleLabel = UILabel()
    private lazy var spaceMicView = UIImageView()
    private var isT9Style = false
    private var isSpaceVoiceStyled = false

    init(role: Role, kind: Kind = .action) {
        self.keyRole = role
        self.keyKind = kind
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        titleLabel?.adjustsFontSizeToFitWidth = true
        titleLabel?.minimumScaleFactor = 0.65
        layer.cornerRadius = 9
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 1
        layer.borderWidth = 0
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateSpaceTitle(_ text: String) {
        spaceTitleLabel.text = text
        accessibilityLabel = text
    }

    func configureSpaceWithVoiceBadge(title: String) {
        isSpaceVoiceStyled = true
        spaceTitleLabel.text = title
        spaceTitleLabel.font = .systemFont(ofSize: 14.5, weight: .regular)
        spaceTitleLabel.isUserInteractionEnabled = false

        spaceMicView.image = UIImage(
            systemName: "mic",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
        )
        spaceMicView.contentMode = .scaleAspectFit
        spaceMicView.isUserInteractionEnabled = false

        let stack = UIStackView(arrangedSubviews: [spaceTitleLabel, spaceMicView])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 4
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func configureSwipeHint(_ hint: String?) {
        swipeHintLabel.isHidden = hint == nil
        guard let hint else { return }
        swipeHintLabel.text = hint
        guard swipeHintLabel.superview == nil else { return }
        swipeHintLabel.font = .systemFont(ofSize: 10, weight: .medium)
        swipeHintLabel.textAlignment = .right
        swipeHintLabel.isUserInteractionEnabled = false
        swipeHintLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(swipeHintLabel)
        NSLayoutConstraint.activate([
            swipeHintLabel.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            swipeHintLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
        ])
    }

    func updateT9Separator(composing: Bool) {
        let title = composing ? "分词" : "，。？！"
        t9LettersLabel.text = title
        t9LettersLabel.font = .systemFont(ofSize: composing ? 14.5 : 13.5, weight: .medium)
        accessibilityLabel = composing ? "分词" : "逗号，点按后可换标点"
    }

    func configureT9(digit: String, letters: String) {
        isT9Style = true
        accessibilityLabel = digit + " " + letters
        t9DigitLabel.text = digit
        t9DigitLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        t9DigitLabel.textAlignment = .center
        t9DigitLabel.translatesAutoresizingMaskIntoConstraints = false

        t9LettersLabel.text = letters
        t9LettersLabel.font = .systemFont(ofSize: digit == "1" ? 13.5 : 17, weight: .medium)
        t9LettersLabel.textAlignment = .center
        t9LettersLabel.adjustsFontSizeToFitWidth = true
        t9LettersLabel.minimumScaleFactor = 0.72
        t9LettersLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        t9LettersLabel.translatesAutoresizingMaskIntoConstraints = false

        // 数字与字母整体居中。矮键横向排，避免上下两行贴边。
        let stack = UIStackView(arrangedSubviews: [t9DigitLabel, t9LettersLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 0
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        t9Labels = stack
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -5),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    private var t9Labels: UIStackView?
    private var lastShadowBounds: CGRect = .zero
    private var lastShadowRadius: CGFloat = -1

    override func layoutSubviews() {
        super.layoutSubviews()
        if let titleLabel, currentTitle != nil {
            if keyLetter != nil {
                let size: CGFloat = bounds.width < 25 || bounds.height < 36 ? 20 : 23
                if titleLabel.font.pointSize != size { titleLabel.font = .systemFont(ofSize: size) }
            }
            let hint = keyLetter != nil && !swipeHintLabel.isHidden && bounds.height >= 38
            if keyRole == .letter {
                let radius = min(10, bounds.width * 0.29)
                if layer.cornerRadius != radius { layer.cornerRadius = radius }
            }
            // 切换「，/分词」「。/重输」时从键帽中心重新定位，避免沿用上一帧的标点偏移。
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            titleLabel.center = hint ? CGPoint(x: center.x, y: center.y + 1.5)
                                     : center.applying(DefaultKeys.punctuationOffset(currentTitle))
        }
        if let t9Labels {
            let horizontal = bounds.height < 38 && bounds.width >= 74
            let axis: NSLayoutConstraint.Axis = horizontal ? .horizontal : .vertical
            if t9Labels.axis != axis {
                t9Labels.axis = axis
                t9Labels.spacing = horizontal ? 6 : 0
            }
        }
        if bounds != lastShadowBounds || layer.cornerRadius != lastShadowRadius {
            lastShadowBounds = bounds
            lastShadowRadius = layer.cornerRadius
            layer.shadowPath = bounds.isEmpty ? nil : UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        }
    }

    func applyPalette(_ pal: NBTypingKeyboardView.Palette) {
        layer.borderColor = pal.border.cgColor
        layer.shadowOpacity = pal.shadowOpacity
        if keyLetter != nil { swipeHintLabel.textColor = pal.mutedInk }

        switch keyRole {
        case .letter:
            normalFaceColor = pal.keyFace
            pressedFaceColor = DefaultKeys.pressedFace
            setTitleColor(pal.ink, for: .normal)
            tintColor = pal.ink
        case .function:
            normalFaceColor = pal.functionFace
            pressedFaceColor = DefaultKeys.pressedFace
            setTitleColor(pal.ink, for: .normal)
            tintColor = pal.ink
        case .primary:
            if isPrimaryProminent {
                normalFaceColor = pal.primaryFace
                pressedFaceColor = pal.primaryFace.withAlphaComponent(0.75)
                setTitleColor(pal.primaryInk, for: .normal)
                tintColor = pal.primaryInk
            } else {
                normalFaceColor = pal.functionFace
                pressedFaceColor = DefaultKeys.pressedFace
                setTitleColor(pal.ink, for: .normal)
                tintColor = pal.ink
            }
        }
        backgroundColor = isKeyPressed ? pressedFaceColor : normalFaceColor
        if isT9Style {
            t9DigitLabel.textColor = pal.mutedInk
            t9LettersLabel.textColor = pal.ink
        }
        if isSpaceVoiceStyled {
            spaceTitleLabel.textColor = pal.ink
            spaceMicView.tintColor = pal.mutedInk.withAlphaComponent(0.75)
        }
    }
}

private final class NBKeyPopupView: UIView {
    private let label = UILabel()
    private var lastShadowBounds: CGRect = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds != lastShadowBounds {
            lastShadowBounds = bounds
            layer.shadowPath = bounds.isEmpty ? nil : UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 3)
        layer.shadowRadius = 6
        layer.shadowOpacity = 0.22
        layer.borderWidth = 0.5

        label.font = .systemFont(ofSize: 28, weight: .medium)
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(text: String, palette: NBTypingKeyboardView.Palette, isAccent: Bool = false) {
        label.text = text
        label.font = .systemFont(ofSize: text.count > 1 ? 22 : 28, weight: isAccent ? .semibold : .medium)
        label.textColor = isAccent ? palette.primaryInk : palette.ink
        backgroundColor = isAccent ? palette.primaryFace : DefaultKeys.popupFace
        layer.borderColor = palette.border.cgColor
    }
}

/// 应急键盘顶栏图标按钮：宽大触控热区 + 宽松抬手判定，视觉底色收敛在居中 44×34pt 圆角胶囊内
private final class NBToolbarIconButton: UIButton {
    private let pillLayer = CALayer()
    var onForgivingTap: (() -> Void)?
    private var tapSuppressed = false

    var pillColor: UIColor = .clear {
        didSet { updatePillColor() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0.5, alpha: 0.006)
        pillLayer.cornerRadius = 10
        pillLayer.cornerCurve = .continuous
        layer.insertSublayer(pillLayer, at: 0)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: NBToolbarIconButton, _) in
            self.updatePillColor()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func suppressNextTap() {
        tapSuppressed = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let w: CGFloat = min(bounds.width, (currentTitle?.count ?? 0) > 2 ? 72 : 44)
        let h: CGFloat = min(bounds.height, 34)
        pillLayer.frame = CGRect(
            x: (bounds.width - w) * 0.5,
            y: (bounds.height - h) * 0.5,
            width: w,
            height: h
        )
        CATransaction.commit()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -6, dy: -10).contains(point)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        tapSuppressed = false
        if onForgivingTap != nil {
            isHighlighted = true
            return
        }
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let tap = onForgivingTap {
            isHighlighted = false
            guard !tapSuppressed else {
                tapSuppressed = false
                return
            }
            if let pt = touches.first?.location(in: self), bounds.insetBy(dx: -6, dy: -6).contains(pt) {
                tap()
            }
            return
        }
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if onForgivingTap != nil {
            isHighlighted = false
            tapSuppressed = false
            return
        }
        super.touchesCancelled(touches, with: event)
    }

    override var isHighlighted: Bool {
        didSet {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if isHighlighted {
                let dark = traitCollection.userInterfaceStyle == .dark
                pillLayer.backgroundColor = (dark ? UIColor(white: 1.0, alpha: 0.24) : UIColor(white: 0.0, alpha: 0.14)).cgColor
            } else {
                pillLayer.backgroundColor = pillColor.resolvedColor(with: traitCollection).cgColor
            }
            CATransaction.commit()
        }
    }

    private func updatePillColor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillLayer.backgroundColor = pillColor.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }
}

// MARK: - 顶栏五线琴谱

final class NBVoiceParticleRibbonView: UIView {
    var targetLevel: CGFloat = 0
    /// 按住 AI 键说话/整理时切换为雪青色琴谱，与 AI 按钮色调呼应；普通语音保持原配色不变
    var isAITone: Bool = false {
        didSet {
            if oldValue != isAITone { setNeedsDisplay() }
        }
    }

    private var mode: NBTypingKeyboardView.VoiceRibbonMode = .hidden
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var elapsed: CGFloat = 0

    private var crown: CGFloat = 0.16

    // 120 Hz 固定步长，环形缓冲保留从中心向两侧传播的波形。
    private static let stepUs: Int = 8333
    private static let stepSec: Double = 8333.0 / 1_000_000.0
    private static let slots: Int = 256
    private static let stringSpeed: Double = 420.0
    private static let stringMurmur: Double = 0.12
    private static let stringSwing: CGFloat = 15.0
    private static let sweepPeriodUs: Int = 1_500_000
    private static let sweepHalfWidth: CGFloat = 80.0
    private static let initialWaitSec: Double = 1.4
    private static let pauseWaitSec: Double = 3.2
    private static let breathePeriodSec: Double = 4.2

    private var pastLevels = [Double](repeating: 0, count: slots)
    private var newestSlot: Int = 0
    private var totalUs: Int = 0
    private var restUs: Int = 0
    private var sweepUs: Int = 0

    private var stringLevel: Double = 0
    private var stringVisible: Double = 0
    private var stringEcho: Double = 0
    private var stringDanger: Double = 0
    private var stringSweep: Double = 0
    private var stillness: Double = 0
    private var quietElapsed: Double = 0
    private var hadVoice: Bool = false

    var showsCancelLabel = true
    private let cancelLabel = UILabel()

    private static func makeRadialGlow(_ hex: UInt32) -> CGGradient {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        let color = UIColor(red: r, green: g, blue: b, alpha: 1)
        let stops = [CGFloat(1.0), 0.58, 0.16, 0.0].map { color.withAlphaComponent($0).cgColor }
        return CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: stops as CFArray,
            locations: [0.0, 0.34, 0.72, 1.0]
        )!
    }

    private static let cancelRedGlow = makeRadialGlow(0xFF3B30)
    private static let aiPadGlow = makeRadialGlow(0x8A7CE8)
    private static let padGlow = makeRadialGlow(NBVoiceStaff.rose)
    private static let voiceMoonGlow = makeRadialGlow(0xFBBF24)
    private static let aiMoonGlow = makeRadialGlow(0xB3A6FA)

    private static func makeCachedLineGradient(hexes: [UInt32]) -> CGGradient? {
        guard !hexes.isEmpty else { return nil }
        var colors: [CGColor] = [uiColor(hexes[0], alpha: 0).cgColor]
        var locs: [CGFloat] = [0.0]
        let count = hexes.count
        for (idx, hex) in hexes.enumerated() {
            let pos: CGFloat = count == 1 ? 0.5 : (0.16 + 0.68 * CGFloat(idx) / CGFloat(count - 1))
            colors.append(uiColor(hex, alpha: 1.0).cgColor)
            locs.append(pos)
        }
        colors.append(uiColor(hexes[count - 1], alpha: 0).cgColor)
        locs.append(1.0)
        return CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locs)
    }

    private static let lightLineGradient = makeCachedLineGradient(hexes: NBVoiceStaff.stringHexes(dark: false))
    private static let darkLineGradient = makeCachedLineGradient(hexes: NBVoiceStaff.stringHexes(dark: true))

    /// AI 模式专属雪青色琴谱（与底栏「✦ AI」按钮柔紫雪青色一一对应）
    private static let aiLightLineGradient: CGGradient? = makeCachedLineGradient(hexes: [0x9A8FE8, 0x6B5CE0, 0xABA1EE])
    private static let aiDarkLineGradient: CGGradient? = makeCachedLineGradient(hexes: [0xC5BDFF, 0x9C8EFF, 0xD8D0FF])

    private static let cancelLineGradient: CGGradient? = {
        let red = UIColor.systemRed.withAlphaComponent(0.78)
        let colors: [CGColor] = [
            red.withAlphaComponent(0).cgColor,
            red.cgColor,
            red.cgColor,
            red.withAlphaComponent(0).cgColor,
        ]
        return CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0.0, 0.22, 0.78, 1.0])
    }()

    private static func uiColor(_ hex: UInt32, alpha: CGFloat) -> UIColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        return UIColor(red: r, green: g, blue: b, alpha: alpha)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        // 最高 2x 光栅化（3x 屏幕像素量直接下降 55%），柔和发光琴弦肉眼几乎无差异
        contentScaleFactor = min(UIScreen.main.scale, 2.0)

        NotificationCenter.default.addObserver(self, selector: #selector(updateMotion),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        cancelLabel.translatesAutoresizingMaskIntoConstraints = false
        cancelLabel.text = "松手取消"
        cancelLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        cancelLabel.textColor = .systemRed
        cancelLabel.textAlignment = .center
        cancelLabel.alpha = 0
        addSubview(cancelLabel)
        NSLayoutConstraint.activate([
            cancelLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            cancelLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        stopAnimation()
    }

    private func resetStringMotion() {
        pastLevels = [Double](repeating: 0, count: Self.slots)
        newestSlot = 0
        totalUs = 0
        restUs = 0
        sweepUs = 0
        stringLevel = 0
        stringVisible = 0
        stringEcho = 0
        stringDanger = 0
        stringSweep = 0
        stillness = 0
        quietElapsed = 0
        hadVoice = false
    }

    func setMode(_ newMode: NBTypingKeyboardView.VoiceRibbonMode) {
        guard mode != newMode else { return }
        let wasHidden = (mode == .hidden)
        mode = newMode
        if newMode == .hidden {
            targetLevel = 0
            UIView.animate(withDuration: 0.18, animations: {
                self.alpha = 0
            }, completion: { _ in
                if self.mode == .hidden {
                    self.isHidden = true
                    self.stopAnimation()
                    self.resetStringMotion()
                }
            })
            return
        }

        if wasHidden {
            isHidden = false
            alpha = 0
            lastTimestamp = 0
            crown = 0.22
            resetStringMotion()
            UIView.animate(withDuration: 0.18) {
                self.alpha = 1
            }
        }

        updateMotion()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateMotion()
    }

    @objc private func updateMotion() {
        guard window != nil, mode != .hidden else {
            stopAnimation()
            return
        }
        let reduced = UIAccessibility.isReduceMotionEnabled
        cancelLabel.alpha = showsCancelLabel && mode == .cancelling ? 1 : 0
        if reduced {
            // 减少动态效果时保留静态声波，松手后变为直线，不再逐帧重绘。
            stopAnimation()
            resetStringMotion()
            elapsed = 0
            stringVisible = 1
            stringDanger = mode == .cancelling ? 1 : 0
            if mode == .listening {
                stringEcho = 1
                pastLevels = [Double](repeating: 0.45, count: Self.slots)
            }
            setNeedsDisplay()
        } else {
            startAnimation()
        }
    }

    private func startAnimation() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        // 锁定 60 FPS 以内，避免触发 ProMotion 120Hz CPU 软渲染飙高功耗
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopAnimation() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard bounds.width > 20, bounds.height > 10 else { return }
        let rawDt: Double
        if lastTimestamp == 0 {
            rawDt = 1.0 / 60.0
        } else {
            rawDt = max(1.0 / 240.0, min(0.5, link.timestamp - lastTimestamp))
        }
        lastTimestamp = link.timestamp
        let dt = CGFloat(rawDt)
        elapsed += dt

        // 按声量调节琴谱后方的垫光。
        func followCG(_ value: CGFloat, _ goal: CGFloat, _ tau: CGFloat) -> CGFloat {
            value + (goal - value) * (1 - exp(-dt / tau))
        }
        let goalCrown: CGFloat
        switch mode {
        case .listening:
            let idleWave = 0.20 + 0.05 * sin(elapsed * 2.2)
            goalCrown = max(idleWave, min(1.0, targetLevel * 1.15))
        case .processing:
            goalCrown = 0.44 + 0.12 * sin(elapsed * 3.6)
        case .cancelling, .hidden:
            goalCrown = 0.14
        }
        crown = followCG(crown, goalCrown, goalCrown > crown ? 0.045 : 0.16)

        // 更新琴弦运动。
        let dtUs = Int(rawDt * 1_000_000.0)
        totalUs += dtUs
        restUs += dtUs
        let isRecording = (mode == .listening)
        let isProcessing = (mode == .processing)
        sweepUs = isProcessing ? (sweepUs + dtUs) : 0

        let heard = max(0.0, min(1.0, Double(targetLevel)))
        if isRecording {
            if heard > 0.025 {
                hadVoice = true
                quietElapsed = 0
            } else {
                quietElapsed += rawDt
            }
        } else {
            quietElapsed = 0
        }
        let waitThreshold = hadVoice ? Self.pauseWaitSec : Self.initialWaitSec
        let wantStill = isRecording && quietElapsed >= waitThreshold
        let activeMurmur = Self.stringMurmur * (1.0 - stillness * 0.92)
        let goalLevel = isRecording
            ? (activeMurmur + (1.0 - activeMurmur) * pow(heard, 0.82))
            : 0.0

        func toward(_ from: Double, _ goal: Double, _ tau: Double) -> Double {
            from + (goal - from) * (1.0 - exp(-Self.stepSec / tau))
        }

        while restUs >= Self.stepUs {
            restUs -= Self.stepUs
            // 进入静候态如深呼吸般从容沉静（0.85s），一开口立刻轻盈唤醒（0.06s）
            stillness = toward(stillness, wantStill ? 1.0 : 0.0, wantStill ? 0.85 : 0.06)
            // 起得快、落得慢，像真的被拨动的弦
            stringLevel = toward(stringLevel, goalLevel, goalLevel > stringLevel ? 0.045 : 0.13)
            stringVisible = toward(stringVisible, mode == .hidden ? 0.0 : 1.0, 0.05)
            stringEcho = toward(stringEcho, isRecording ? 1.0 : 0.0, 0.08)
            stringDanger = toward(stringDanger, mode == .cancelling ? 1.0 : 0.0, 0.04)
            stringSweep = toward(stringSweep, isProcessing ? 1.0 : 0.0, 0.08)
            newestSlot = (newestSlot - 1) & (Self.slots - 1)
            pastLevels[newestSlot] = stringLevel
        }

        setNeedsDisplay()
    }

    /// 琴弦在水平位置 x 处的垂直振幅（从中心向左右以 420pt/s 振开，双频行波叠加）
    private func stringLift(x: Double, left: Double, right: Double, origin: Double, scale: Double, phase: Double, maxSwing: CGFloat) -> CGFloat {
        guard right > left else { return 0 }
        let u = max(0.0, min(1.0, (x - left) / (right - left)))
        let d = sqrt((x - origin) * (x - origin) + 100.0) - 10.0
        let at = max(0.0, (d / Self.stringSpeed - Double(restUs) / 1_000_000.0) / Self.stepSec)
        let i = min(Int(floor(at)), Self.slots - 2)
        let near = pastLevels[(newestSlot + i) & (Self.slots - 1)]
        let far = pastLevels[(newestSlot + i + 1) & (Self.slots - 1)]
        let then = near + (far - near) * min(1.0, at - Double(i))
        let t = Double(totalUs) / 1_000_000.0
        let wave = NBVoiceStaff.ripple(u, time: t, phase: phase)
        let activeSwing = then * (1.0 - stillness * 0.92) * scale * min(1.0, stringVisible * 2.0) * (1.0 - stringDanger) * wave
        let calmTide = stillness * 0.05 * scale * (1.0 - stringDanger) * sin(Double.pi * u) * sin(t * (2.0 * Double.pi / Self.breathePeriodSec) + phase * 0.35)
        let swing = activeSwing + calmTide
        return CGFloat(max(-1.0, min(1.0, swing))) * maxSwing
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), rect.width > 20, rect.height > 10 else { return }
        ctx.clear(rect)

        let dark = traitCollection.userInterfaceStyle == .dark
        let midX = rect.midX
        let midY = rect.midY
        let halfW = rect.width * 0.5
        let halfH = rect.height * 0.5
        let cancelMix = CGFloat(stringDanger)
        let maxSwing: CGFloat = min(22.0, max(Self.stringSwing, rect.height * 0.30))

        ctx.setBlendMode(dark ? .plusLighter : .normal)

        func drawCloud(gradient: CGGradient, cx: CGFloat, cy: CGFloat, rx: CGFloat, ry: CGFloat, alpha: CGFloat) {
            guard alpha > 0.005, rx > 1, ry > 1 else { return }
            ctx.saveGState()
            ctx.setAlpha(alpha)
            ctx.translateBy(x: cx, y: cy)
            ctx.scaleBy(x: rx, y: ry)
            ctx.drawRadialGradient(
                gradient,
                startCenter: .zero,
                startRadius: 0,
                endCenter: .zero,
                endRadius: 1,
                options: [.drawsBeforeStartLocation]
            )
            ctx.restoreGState()
        }

        let padAlpha = 1.0 - cancelMix

        // 1. 极轻同源垫光：只在琴谱正后方轻柔托底，绝不抢戏
        if padAlpha > 0.01 {
            let drift: CGFloat = (mode == .processing)
                ? sin(elapsed * 2.4) * (halfW * 0.22)
                : sin(elapsed * 1.1) * (halfW * 0.04)
            drawCloud(
                gradient: isAITone ? Self.aiPadGlow : Self.padGlow,
                cx: midX + drift,
                cy: midY,
                rx: halfW * (0.48 + crown * 0.16),
                ry: halfH * (0.64 + crown * 0.22),
                alpha: (dark ? 0.15 : 0.09) * (0.55 + crown * 0.45) * padAlpha
            )
        }

        // 2. 上滑取消态柔红光晕
        if cancelMix > 0.01 {
            drawCloud(
                gradient: Self.cancelRedGlow,
                cx: midX,
                cy: midY,
                rx: halfW * 0.68,
                ry: halfH * 0.90,
                alpha: (dark ? 0.26 : 0.18) * cancelMix
            )
        }

        // 3. 前景层：声音琴谱主角（普通语音沿用皮肤配色；AI 模式切换为雪青色琴谱）
        ctx.setBlendMode(.normal)
        let left = Double(rect.minX + 16)
        let right = Double(rect.maxX - 16)
        let origin = Double(midX)
        let sweepAt = CGFloat(sweepUs % Self.sweepPeriodUs) / CGFloat(Self.sweepPeriodUs)
        let cachedLineGradient: CGGradient?
        if cancelMix > 0.5 {
            cachedLineGradient = Self.cancelLineGradient
        } else if isAITone {
            cachedLineGradient = dark ? Self.aiDarkLineGradient : Self.aiLightLineGradient
        } else {
            cachedLineGradient = dark ? Self.darkLineGradient : Self.lightLineGradient
        }
        let sampleStep = 5.0

        func drawString(alpha: CGFloat, lineWidth: CGFloat, scale: Double, phase: Double, yOffset: CGFloat) {
            guard alpha > 0.004, right > left else { return }
            let path = CGMutablePath()
            let startY = midY + yOffset - stringLift(x: left, left: left, right: right, origin: origin, scale: scale, phase: phase, maxSwing: maxSwing)
            path.move(to: CGPoint(x: left, y: Double(startY)))
            var x = left + sampleStep
            while x < right {
                let y = midY + yOffset - stringLift(x: x, left: left, right: right, origin: origin, scale: scale, phase: phase, maxSwing: maxSwing)
                path.addLine(to: CGPoint(x: x, y: Double(y)))
                x += sampleStep
            }
            let endY = midY + yOffset - stringLift(x: right, left: left, right: right, origin: origin, scale: scale, phase: phase, maxSwing: maxSwing)
            path.addLine(to: CGPoint(x: right, y: Double(endY)))

            let sweeping = stringSweep > 0.5
            let fade = CGFloat(abs(stringSweep * 2.0 - 1.0))
            let finalAlpha = alpha * fade
            guard finalAlpha > 0.004, let grad = cachedLineGradient else { return }

            let halfSpan = sweeping ? Self.sweepHalfWidth : CGFloat((right - left) * 0.5)
            let center: CGFloat = sweeping
                ? (-halfSpan * 0.5) + (rect.width + halfSpan) * sweepAt
                : midX

            ctx.saveGState()
            ctx.setAlpha(min(1.0, finalAlpha))
            ctx.addPath(path)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: center - halfSpan, y: midY),
                end: CGPoint(x: center + halfSpan, y: midY),
                options: []
            )
            ctx.restoreGState()
        }

        let vis = CGFloat(stringVisible)
        let still = CGFloat(stillness)
        let echo = CGFloat(stringEcho) * (1.0 - still * 0.80)
        let tSec = Double(totalUs) / 1_000_000.0
        let reduced = UIAccessibility.isReduceMotionEnabled
        let breathe: CGFloat = reduced ? 0.55 : CGFloat(0.5 - 0.5 * cos(tSec * (2.0 * Double.pi / Self.breathePeriodSec)))
        let primaryAlpha = vis * (cancelMix > 0.5 ? 0.55 : (0.96 - still * (0.36 - 0.14 * breathe)))

        for line in NBVoiceStaff.lines {
            let alpha = line.offset == 0 ? primaryAlpha : vis * echo * line.opacity
            let width = line.offset == 0 ? (line.width - still * 0.25) : line.width
            drawString(alpha: alpha, lineWidth: width, scale: line.scale, phase: line.phase, yOffset: line.offset)
        }

        // 4. 静候态抽象图形：与桌面端同源的慢息月光珠 + 轻柔水平涟漪 + 对称微星（无声相候）
        let waitVis = still * vis * (1.0 - cancelMix) * (1.0 - CGFloat(stringSweep))
        if waitVis > 0.015 {
            let accent = isAITone
                ? (dark ? Self.uiColor(0xB3A6FA, alpha: 1) : Self.uiColor(0x6B5CE0, alpha: 1))
                : (dark ? Self.uiColor(0xFBBF24, alpha: 1) : Self.uiColor(0xEA580C, alpha: 1))
            let moonGlow = isAITone ? Self.aiMoonGlow : Self.voiceMoonGlow

            if !reduced {
                let ripplePhase = CGFloat((tSec / Self.breathePeriodSec).truncatingRemainder(dividingBy: 1.0))
                let rippleAlpha = waitVis * sin(ripplePhase * .pi) * (dark ? 0.25 : 0.18)
                if rippleAlpha > 0.004 {
                    let rx = 8.0 + ripplePhase * min(44.0, rect.width * 0.26)
                    let ry = 3.5 + ripplePhase * min(9.5, rect.height * 0.36)
                    ctx.saveGState()
                    ctx.setStrokeColor(accent.withAlphaComponent(rippleAlpha).cgColor)
                    ctx.setLineWidth(1.0)
                    ctx.strokeEllipse(in: CGRect(x: midX - rx, y: midY - ry, width: rx * 2, height: ry * 2))
                    ctx.restoreGState()
                }
            }

            let haloR = 9.5 + 6.0 * breathe
            drawCloud(
                gradient: moonGlow,
                cx: midX,
                cy: midY,
                rx: haloR * 1.5,
                ry: haloR,
                alpha: waitVis * (dark ? 0.36 : 0.26) * (0.65 + 0.35 * breathe)
            )

            let beadR: CGFloat = 2.5 + 0.9 * breathe
            ctx.saveGState()
            ctx.setFillColor(accent.withAlphaComponent(waitVis * (0.64 + 0.30 * breathe)).cgColor)
            ctx.fillEllipse(in: CGRect(x: midX - beadR, y: midY - beadR, width: beadR * 2, height: beadR * 2))
            ctx.restoreGState()

            let maxOffset = rect.width * 0.30
            let starOffsets: [(dx: CGFloat, shift: Double, radius: CGFloat)] = [
                (-min(18.0, maxOffset * 0.48), 0.7, 1.45),
                ( min(18.0, maxOffset * 0.48), 0.7, 1.45),
                (-min(34.0, maxOffset * 0.88), 1.45, 1.15),
                ( min(34.0, maxOffset * 0.88), 1.45, 1.15),
            ]
            for s in starOffsets {
                let p: CGFloat = reduced
                    ? 0.45
                    : CGFloat(0.5 - 0.5 * cos((tSec - s.shift) * (2.0 * Double.pi / Self.breathePeriodSec)))
                let a = waitVis * (0.14 + 0.42 * p)
                let r = s.radius * (0.85 + 0.25 * p)
                ctx.saveGState()
                ctx.setFillColor(accent.withAlphaComponent(a).cgColor)
                ctx.fillEllipse(in: CGRect(x: midX + s.dx - r, y: midY - r, width: r * 2, height: r * 2))
                ctx.restoreGState()
            }
        }
    }
}

// MARK: - 中英双语上下文概率热区模型（驱动 26 键 Voronoi 变形场）

private enum NBKeyProbabilityModel {
    private static let allLetters = Array("abcdefghijklmnopqrstuvwxyz").map { String($0) }

    /// 中文 26 键全拼起手字母先验权重（v 永远不能作中文拼音首字母，i/u 极低，高频声母高权）
    private static let zhStartWeights: [String: CGFloat] = [
        "d": 0.98, "s": 0.96, "z": 0.96, "y": 0.95, "j": 0.95, "w": 0.94, "x": 0.93,
        "h": 0.92, "g": 0.91, "b": 0.90, "l": 0.90, "m": 0.88, "n": 0.88, "q": 0.86,
        "t": 0.86, "c": 0.85, "f": 0.82, "k": 0.82, "p": 0.78, "r": 0.75,
        "a": 0.72, "e": 0.72, "o": 0.65,
        "i": 0.08, "u": 0.08, "v": 0.02,
    ]

    /// 英文起手字母先验权重
    private static let enStartWeights: [String: CGFloat] = [
        "t": 1.00, "a": 0.96, "s": 0.95, "i": 0.94, "o": 0.92, "c": 0.90, "p": 0.88,
        "m": 0.86, "w": 0.86, "h": 0.85, "b": 0.84, "f": 0.82, "d": 0.82, "r": 0.80,
        "e": 0.80, "n": 0.78, "l": 0.76, "g": 0.74, "u": 0.70, "k": 0.62, "v": 0.56,
        "j": 0.52, "y": 0.58, "q": 0.45, "z": 0.30, "x": 0.25,
    ]

    /// 英文高频 2-gram 条件后继表（按频次递减）
    private static let enBigrams: [Character: [String]] = [
        "a": ["n", "t", "r", "l", "s", "c", "i", "d", "m", "p", "y", "g"],
        "b": ["e", "o", "a", "u", "i", "l", "r", "y"],
        "c": ["o", "h", "a", "e", "k", "l", "i", "r", "t", "u"],
        "d": ["e", "i", "o", "a", "s", "u", "r", "y"],
        "e": ["r", "n", "s", "d", "a", "l", "t", "c", "m", "v", "x", "e"],
        "f": ["o", "i", "e", "a", "r", "u", "l", "t"],
        "g": ["e", "o", "h", "a", "r", "i", "u", "l", "s", "n"],
        "h": ["e", "a", "i", "o", "u", "t", "y"],
        "i": ["n", "s", "t", "c", "l", "o", "g", "d", "m", "r", "f", "e"],
        "j": ["u", "o", "a", "e", "i"],
        "k": ["e", "i", "n", "s", "a", "o"],
        "l": ["e", "i", "o", "a", "l", "y", "u", "d", "s"],
        "m": ["e", "a", "o", "i", "u", "p", "b", "y"],
        "n": ["g", "d", "t", "e", "o", "i", "s", "a", "c", "k", "u"],
        "o": ["n", "r", "u", "f", "t", "m", "l", "w", "s", "p", "o", "d"],
        "p": ["e", "r", "o", "a", "l", "i", "u", "h", "p"],
        "q": ["u"],
        "r": ["e", "i", "o", "a", "s", "t", "y", "u", "d", "n"],
        "s": ["t", "e", "h", "o", "a", "i", "u", "s", "p", "c", "k", "m"],
        "t": ["h", "e", "o", "i", "a", "r", "u", "s", "y", "t"],
        "u": ["r", "s", "n", "t", "l", "p", "c", "m", "e", "g", "d"],
        "v": ["e", "i", "a", "o"],
        "w": ["h", "i", "a", "e", "o", "r"],
        "x": ["p", "t", "c", "i", "e", "a"],
        "y": ["o", "e", "s", "i", "a", "t"],
        "z": ["e", "a", "o", "i", "z"],
    ]

    /// 中文 26 键根据当前拼音串返回 26 个字母的上下文概率权重（0.02 ~ 1.0）
    static func chineseWeights(for preedit: String) -> [String: CGFloat] {
        // 只取最后一个正在拼写的音节片段（以空格/分词符 ' 切分）
        let rawTail = preedit.lowercased().split(whereSeparator: { $0 == " " || $0 == "'" || $0 == "’" }).last.map(String.init) ?? ""
        let letters = rawTail.filter { $0 >= "a" && $0 <= "z" }
        guard let last = letters.last else {
            return zhStartWeights
        }

        // 先给所有字母设置基础权重（简拼新音节的底分），再按当前音节状态拉高合法后继
        var w: [String: CGFloat] = [:]
        for ch in allLetters {
            w[ch] = (zhStartWeights[ch] ?? 0.5) * 0.42
        }
        w["v"] = 0.02

        let tail2 = String(letters.suffix(2))
        let tail3 = String(letters.suffix(3))

        // 1. 鼻韵尾 an / en / in / on → 下一个极高频是 g（ang / eng / ing / ong），如点在 GHVB 之间必中 G
        if tail2 == "an" || tail2 == "en" || tail2 == "in" || tail2 == "on" {
            w["g"] = 1.00
            // 也可能直接开启下一个音节，适当拉高声母
            for (k, base) in zhStartWeights where k != "v" && k != "i" && k != "u" {
                w[k] = max(w[k] ?? 0.3, base * 0.72)
            }
            return w
        }

        // 2. 双字母声母 zh / ch / sh → 紧接必然是韵母
        if tail2 == "zh" || tail2 == "ch" || tail2 == "sh" {
            for (k, v) in ["a": 0.98, "e": 0.98, "i": 1.00, "o": 0.90, "u": 0.98] as [String: CGFloat] {
                w[k] = v
            }
            return w
        }

        // 3. 完整后鼻音 ang / eng / ing / ong → 音节已结束，大概率开启新音节声母
        if tail3 == "ang" || tail3 == "eng" || tail3 == "ing" || tail3 == "ong" {
            return zhStartWeights
        }

        // 4. 按尾字母分流
        switch last {
        case "z", "c", "s":
            // z/c/s 之后最高频是 h（zh/ch/sh），其次是合法韵母
            w["h"] = 1.00
            for (k, v) in ["a": 0.90, "e": 0.88, "i": 0.92, "o": 0.88, "u": 0.92] as [String: CGFloat] {
                w[k] = v
            }
        case "j", "q", "x":
            // j/q/x 只能接 i / u（如 ji/qi/xi/ju/qu/xu）
            w["i"] = 1.00
            w["u"] = 0.98
            w["a"] = 0.14; w["e"] = 0.14; w["o"] = 0.14
        case "n", "l":
            // n/l 支持韵母含 v（nv/lv），同时也可以开启新音节
            for (k, v) in ["i": 0.98, "a": 0.95, "e": 0.95, "o": 0.88, "u": 0.92, "v": 0.78] as [String: CGFloat] {
                w[k] = v
            }
        case "b", "p", "m":
            for (k, v) in ["a": 0.98, "e": 0.94, "i": 0.98, "o": 0.94, "u": 0.94] as [String: CGFloat] {
                w[k] = v
            }
        case "f":
            for (k, v) in ["a": 0.98, "e": 0.96, "o": 0.90, "u": 0.98] as [String: CGFloat] {
                w[k] = v
            }
            w["i"] = 0.10
        case "d", "t", "g", "k", "h", "r":
            for (k, v) in ["a": 0.96, "e": 0.98, "i": 0.94, "o": 0.92, "u": 0.96] as [String: CGFloat] {
                w[k] = v
            }
            if last == "g" || last == "k" || last == "h" || last == "r" {
                w["i"] = 0.15
            }
        case "w":
            for (k, v) in ["o": 1.00, "e": 0.98, "a": 0.96, "u": 0.94] as [String: CGFloat] {
                w[k] = v
            }
            w["i"] = 0.10
        case "y":
            for (k, v) in ["i": 1.00, "a": 0.96, "e": 0.96, "o": 0.96, "u": 0.96] as [String: CGFloat] {
                w[k] = v
            }
        case "a":
            // a 可接 i/o/n 或开启新音节
            for (k, base) in zhStartWeights where k != "v" { w[k] = base * 0.70 }
            w["n"] = 1.00; w["i"] = 0.96; w["o"] = 0.96
        case "e":
            for (k, base) in zhStartWeights where k != "v" { w[k] = base * 0.72 }
            w["n"] = 1.00; w["i"] = 0.95; w["r"] = 0.85
        case "i":
            for (k, base) in zhStartWeights where k != "v" { w[k] = base * 0.70 }
            w["n"] = 1.00; w["a"] = 0.96; w["e"] = 0.94; w["u"] = 0.92; w["o"] = 0.88
        case "o":
            for (k, base) in zhStartWeights where k != "v" { w[k] = base * 0.70 }
            w["u"] = 0.98; w["n"] = 0.98
        case "u":
            for (k, base) in zhStartWeights where k != "v" { w[k] = base * 0.70 }
            w["a"] = 0.96; w["e"] = 0.94; w["i"] = 0.96; w["o"] = 0.96; w["n"] = 0.96
        default:
            return zhStartWeights
        }
        return w
    }

    /// 英文 26 键根据当前已输前缀返回 26 个字母的 2-gram 条件概率权重（0.15 ~ 1.0）
    static func englishWeights(for prefix: String) -> [String: CGFloat] {
        guard let last = prefix.lowercased().last else {
            return enStartWeights
        }
        var w: [String: CGFloat] = [:]
        for ch in allLetters { w[ch] = 0.22 }
        if let nexts = enBigrams[last] {
            for (idx, ch) in nexts.enumerated() {
                // 排名越靠前后继权重越高（1.00 递减至 0.62）
                let score = max(0.62, 1.00 - CGFloat(idx) * 0.045)
                w[ch] = score
            }
        }
        return w
    }
}
