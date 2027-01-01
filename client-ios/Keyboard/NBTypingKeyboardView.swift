import AudioToolbox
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
    func typingKeyboardDidDeleteWord(_ view: NBTypingKeyboardView)
    func typingKeyboard(_ view: NBTypingKeyboardView, didMoveCursorBy offset: Int)
    func typingKeyboardDidReturn(_ view: NBTypingKeyboardView)
    func typingKeyboard(_ view: NBTypingKeyboardView, didChangeLayout layout: NBTypingLayout)
    func typingKeyboard(_ view: NBTypingKeyboardView, didChangeOneHandedMode mode: NBOneHandedMode)
    func typingKeyboard(_ view: NBTypingKeyboardView, didPasteClipboard text: String)
    func typingKeyboardDidBeginSpaceVoice(_ view: NBTypingKeyboardView)
    func typingKeyboard(_ view: NBTypingKeyboardView, didUpdateSpaceVoiceCancelling cancelling: Bool)
    func typingKeyboard(_ view: NBTypingKeyboardView, didEndSpaceVoiceCancelled cancelled: Bool)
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

    private enum ShiftState {
        case lower
        case upperOnce
        case capsLock
    }

    private var panelPage: PanelPage = .letters
    private var shiftState: ShiftState = .lower
    private var lastShiftTapTime: TimeInterval = 0
    private var lastSpaceTapTime: TimeInterval = 0
    private var isCandidateDrawerOpen = false
    private var returnTitle = "换行"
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

    private static let bottomRowHeight: CGFloat = 42
    private static let bottomRowSpacing: CGFloat = 11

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

    // 顶栏（工具栏态 / 候选词态 / 光标移动提示态）
    private let topBar = UIView()
    private let toolbarContainer = UIView()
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
    private let composingLabel = UILabel()
    private var candidateCollectionView: UICollectionView!
    private let expandCandidatesButton = UIButton(type: .system)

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

    // 展开候选词抽屉（原生毛玻璃 + UICollectionView 复用网格）
    private let candidateDrawer = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private var candidateDrawerCollectionView: UICollectionView!

    // 按压放大气泡（抬手滞留 55ms，给快打清晰的视觉确认）
    private let keyPopup = NBKeyPopupView()
    private var popupHideWorkItem: DispatchWorkItem?

    // 动态键引用
    private var letterButtons: [(button: NBTypingKeyButton, lower: String)] = []
    private var shiftButton: NBTypingKeyButton?
    private var spaceButtonRef: NBTypingKeyButton?
    private var returnButtonRef: NBTypingKeyButton?
    private var t9SyllableScroll: UIScrollView?
    private var t9SyllableStack: UIStackView?
    private var t9SideButtonPool: [UIButton] = []
    private var t9SideCurrentItems: [String] = []
    private var t9SideIsSyllableMode: Bool = false
    private var t9ResetButton: NBTypingKeyButton?
    private var allKeyButtons: [NBTypingKeyButton] = []

    // 退格长按分段加速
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
        rebuildKeyGrid()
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
        swipeUpSymbolsEnabled = config.activeTypingSwipeUpSymbols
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
        if swipeChanged && panelPage == .letters {
            rebuildKeyGrid()
        }
        if !clipboardPromptEnabled {
            clipboardBanner.isHidden = true
        }
        prepareHaptics()
    }

    func setInputTraits(sensitive: Bool, allowsCapitalization: Bool) {
        if sensitive && !isSensitiveField { hideKeyPopup() }
        isSensitiveField = sensitive
        self.allowsCapitalization = allowsCapitalization
    }

    func setLayout(_ newLayout: NBTypingLayout, numberPad: Bool = false, notify: Bool = false, animated: Bool = false) {
        if layout != newLayout {
            activeEngine.reset()
            layout = newLayout
        }
        panelPage = numberPad ? .numberPad : .letters
        shiftState = .lower
        lastShiftTapTime = 0
        lastSpaceTapTime = 0
        isCandidateDrawerOpen = false
        candidateDrawer.isHidden = true
        updateLayoutSegmentUI()
        rebuildKeyGrid(animated: animated)
        refreshCandidateUI()
        if newLayout.isChinese && !numberPad {
            NBRimeInputEngine.prewarmAsync(isT9: newLayout.isT9)
        }
        if notify {
            if newLayout.isChinese { preferredChineseLayout = newLayout }
            delegate?.typingKeyboard(self, didChangeLayout: newLayout)
        }
    }

    func updateReturnKey(title: String, prominent: Bool) {
        guard returnTitle != title || returnProminent != prominent else { return }
        returnTitle = title
        returnProminent = prominent
        returnButtonRef?.setTitle(title, for: .normal)
        returnButtonRef?.isPrimaryProminent = prominent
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
        voiceRibbonMode = mode

        if let errorNotice, !errorNotice.isEmpty {
            guard !isTrackpadHintVisible else { return }
            voiceParticleRibbon.setMode(.hidden)
            trackpadHintLabel.text = errorNotice
            trackpadHintLabel.textColor = .systemRed
            trackpadHintLabel.isHidden = false
            toolbarContainer.isHidden = true
            candidateBar.isHidden = true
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

    func resetComposition() {
        englishEngine.reset()
        qwertyZhEngine.reset()
        t9ZhEngine.reset()
        isCandidateDrawerOpen = false
        candidateDrawer.isHidden = true
        hideKeyPopup()
        hideTrackpadHint()
        stopDeleteRepeat()
        keyGridRouter.cancelAllTouches()
        refreshCandidateUI()
    }

    func refreshClipboard(hasFullAccess: Bool) {
        guard clipboardPromptEnabled else {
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
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 46),
                btn.heightAnchor.constraint(equalToConstant: 48),
            ])
        }

        // 顶栏全部 5 枚图标均采用「按下即刻响应（triggersOnTouchDown = true）」，零延迟、零漏触
        configureToolbarIcon(voiceBackButton, symbol: "mic", size: 17.5, label: "返回语音输入")
        voiceBackButton.triggersOnTouchDown = true
        voiceBackButton.onForgivingTap = { [weak self] in self?.tapVoiceBack() }

        configureToolbarIcon(qwertyModeButton, symbol: "keyboard", size: 17, label: "26键键盘")
        qwertyModeButton.tag = 0
        qwertyModeButton.triggersOnTouchDown = true
        qwertyModeButton.onForgivingTap = { [weak self, weak qwertyModeButton] in
            guard let self, let btn = qwertyModeButton else { return }
            self.tapLayoutSegment(btn)
        }

        configureToolbarIcon(t9ModeButton, symbol: "square.grid.3x3", size: 16.5, label: "九宫格拼音")
        t9ModeButton.tag = 1
        t9ModeButton.triggersOnTouchDown = true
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
            self.delegate?.typingKeyboard(self, didPasteClipboard: text)
        }

        configureToolbarIcon(settingsButton, symbol: "gearshape", size: 16.5, label: "打开设置")
        settingsButton.triggersOnTouchDown = true
        settingsButton.onForgivingTap = { [weak self] in self?.tapOpenSettings() }

        configureToolbarIcon(dismissButton, symbol: "chevron.down", size: 17, label: "收起键盘")
        dismissButton.triggersOnTouchDown = true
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
        composingLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        composingLabel.setContentHuggingPriority(.required, for: .horizontal)
        composingLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let hLayout = UICollectionViewFlowLayout()
        hLayout.scrollDirection = .horizontal
        hLayout.minimumInteritemSpacing = 4
        hLayout.minimumLineSpacing = 4
        hLayout.sectionInset = UIEdgeInsets(top: 0, left: 4, bottom: 0, right: 8)

        candidateCollectionView = UICollectionView(frame: .zero, collectionViewLayout: hLayout)
        candidateCollectionView.translatesAutoresizingMaskIntoConstraints = false
        candidateCollectionView.backgroundColor = .clear
        candidateCollectionView.showsHorizontalScrollIndicator = false
        candidateCollectionView.alwaysBounceHorizontal = true
        candidateCollectionView.delaysContentTouches = false
        candidateCollectionView.canCancelContentTouches = true
        candidateCollectionView.dataSource = self
        candidateCollectionView.delegate = self
        candidateCollectionView.register(NBCandidateChipCell.self, forCellWithReuseIdentifier: NBCandidateChipCell.reuseID)
        disableScrollEdgeBlur(candidateCollectionView)

        expandCandidatesButton.translatesAutoresizingMaskIntoConstraints = false
        expandCandidatesButton.setImage(
            UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)),
            for: .normal
        )
        expandCandidatesButton.widthAnchor.constraint(equalToConstant: 38).isActive = true
        expandCandidatesButton.heightAnchor.constraint(equalToConstant: 38).isActive = true
        expandCandidatesButton.addTarget(self, action: #selector(toggleCandidateDrawer), for: .touchUpInside)

        candidateBar.addSubview(composingLabel)
        candidateBar.addSubview(candidateCollectionView)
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

        let drawerLayout = UICollectionViewFlowLayout()
        drawerLayout.scrollDirection = .vertical
        drawerLayout.minimumInteritemSpacing = 6
        drawerLayout.minimumLineSpacing = 8
        drawerLayout.sectionInset = UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)

        candidateDrawerCollectionView = UICollectionView(frame: .zero, collectionViewLayout: drawerLayout)
        candidateDrawerCollectionView.translatesAutoresizingMaskIntoConstraints = false
        candidateDrawerCollectionView.backgroundColor = .clear
        candidateDrawerCollectionView.showsVerticalScrollIndicator = true
        candidateDrawerCollectionView.delaysContentTouches = false
        candidateDrawerCollectionView.canCancelContentTouches = true
        candidateDrawerCollectionView.dataSource = self
        candidateDrawerCollectionView.delegate = self
        candidateDrawerCollectionView.register(NBCandidateDrawerCell.self, forCellWithReuseIdentifier: NBCandidateDrawerCell.reuseID)
        disableScrollEdgeBlur(candidateDrawerCollectionView)
        candidateDrawer.contentView.addSubview(candidateDrawerCollectionView)

        // 5. 按压放大气泡
        keyPopup.isHidden = true
        addSubview(keyPopup)

        gridLeadingConstraint = keyGridRouter.leadingAnchor.constraint(equalTo: gridAreaHost.leadingAnchor, constant: 3)
        gridTrailingConstraint = keyGridRouter.trailingAnchor.constraint(equalTo: gridAreaHost.trailingAnchor, constant: -3)
        sideBarLeadingConstraint = oneHandedSideBar.leadingAnchor.constraint(equalTo: gridAreaHost.leadingAnchor, constant: 4)
        sideBarTrailingConstraint = oneHandedSideBar.trailingAnchor.constraint(equalTo: gridAreaHost.trailingAnchor, constant: -4)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            topBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            topBar.heightAnchor.constraint(equalToConstant: 48),

            toolbarContainer.topAnchor.constraint(equalTo: topBar.topAnchor),
            toolbarContainer.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            toolbarContainer.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            toolbarContainer.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),

            leftModesStack.leadingAnchor.constraint(equalTo: toolbarContainer.leadingAnchor),
            leftModesStack.centerYAnchor.constraint(equalTo: toolbarContainer.centerYAnchor),

            rightActionsStack.trailingAnchor.constraint(equalTo: toolbarContainer.trailingAnchor),
            rightActionsStack.centerYAnchor.constraint(equalTo: toolbarContainer.centerYAnchor),

            clipboardBanner.leadingAnchor.constraint(greaterThanOrEqualTo: leftModesStack.trailingAnchor, constant: 6),
            clipboardBanner.trailingAnchor.constraint(lessThanOrEqualTo: rightActionsStack.leadingAnchor, constant: -6),
            clipboardBanner.centerYAnchor.constraint(equalTo: toolbarContainer.centerYAnchor),
            clipboardBanner.heightAnchor.constraint(equalToConstant: 28),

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

            composingLabel.topAnchor.constraint(equalTo: candidateBar.topAnchor, constant: 1),
            composingLabel.leadingAnchor.constraint(equalTo: candidateBar.leadingAnchor, constant: 8),
            composingLabel.trailingAnchor.constraint(lessThanOrEqualTo: expandCandidatesButton.leadingAnchor, constant: -4),
            composingLabel.heightAnchor.constraint(equalToConstant: 16),

            candidateCollectionView.topAnchor.constraint(equalTo: composingLabel.bottomAnchor, constant: 1),
            candidateCollectionView.leadingAnchor.constraint(equalTo: candidateBar.leadingAnchor, constant: 2),
            candidateCollectionView.trailingAnchor.constraint(equalTo: expandCandidatesButton.leadingAnchor, constant: -2),
            candidateCollectionView.bottomAnchor.constraint(equalTo: candidateBar.bottomAnchor),

            expandCandidatesButton.trailingAnchor.constraint(equalTo: candidateBar.trailingAnchor),
            expandCandidatesButton.centerYAnchor.constraint(equalTo: candidateCollectionView.centerYAnchor),

            gridAreaHost.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 4),
            gridAreaHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            gridAreaHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            gridAreaHost.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),

            keyGridRouter.topAnchor.constraint(equalTo: gridAreaHost.topAnchor),
            keyGridRouter.bottomAnchor.constraint(equalTo: gridAreaHost.bottomAnchor),
            gridLeadingConstraint,
            gridTrailingConstraint,

            oneHandedSideBar.centerYAnchor.constraint(equalTo: gridAreaHost.centerYAnchor),
            oneHandedSideBar.widthAnchor.constraint(equalToConstant: 46),

            candidateDrawer.topAnchor.constraint(equalTo: gridAreaHost.topAnchor),
            candidateDrawer.leadingAnchor.constraint(equalTo: leadingAnchor),
            candidateDrawer.trailingAnchor.constraint(equalTo: trailingAnchor),
            candidateDrawer.bottomAnchor.constraint(equalTo: bottomAnchor),

            candidateDrawerCollectionView.topAnchor.constraint(equalTo: candidateDrawer.contentView.topAnchor),
            candidateDrawerCollectionView.bottomAnchor.constraint(equalTo: candidateDrawer.contentView.bottomAnchor),
            candidateDrawerCollectionView.leadingAnchor.constraint(equalTo: candidateDrawer.contentView.leadingAnchor),
            candidateDrawerCollectionView.trailingAnchor.constraint(equalTo: candidateDrawer.contentView.trailingAnchor),
        ])

        let clipCenterX = clipboardBanner.centerXAnchor.constraint(equalTo: toolbarContainer.centerXAnchor)
        clipCenterX.priority = .defaultHigh
        clipCenterX.isActive = true

        updateOneHandedConstraints(animated: false)
        updateLayoutSegmentUI()
    }

    private func setupRouterCallbacks() {
        keyGridRouter.onKeyPressBegan = { [weak self] btn in
            guard let self else { return }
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
            if self.keyPopupEnabled && btn.showsPopup {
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
            if isSwipeUp, let upText = btn.swipeUpText {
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
            self.stopDeleteRepeat()
            self.hapticLight()
            if self.activeEngine.state.isComposing {
                self.activeEngine.reset()
                self.refreshCandidateUI()
            } else {
                self.delegate?.typingKeyboardDidDeleteWord(self)
            }
        }

        keyGridRouter.onSpaceTrackpadBegan = { [weak self] in
            guard let self else { return }
            self.hapticLight()
            self.showTrackpadHint()
        }

        keyGridRouter.onSpaceTrackpadStep = { [weak self] delta in
            guard let self else { return }
            self.hapticSelection()
            self.delegate?.typingKeyboard(self, didMoveCursorBy: delta)
        }

        keyGridRouter.onSpaceTrackpadEnded = { [weak self] in
            self?.hideTrackpadHint()
        }

        keyGridRouter.onSpaceVoiceBegan = { [weak self] in
            guard let self else { return }
            self.commitPendingIfNeeded()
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

    /// 全域零死区触控路由：保证整个备用键盘矩形内（含外边距、顶栏缝隙、按钮间隙、键间空白）任意点击 100% 均有明确归属与反馈。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled, bounds.contains(point) else {
            return super.hitTest(point, with: event)
        }

        // 1. 候选词抽屉展开时，优先交由抽屉及其顶栏处理
        if isCandidateDrawerOpen, !candidateDrawer.isHidden {
            let pDrawer = convert(point, to: candidateDrawer)
            if candidateDrawer.bounds.contains(pDrawer) {
                return candidateDrawer.hitTest(pDrawer, with: event) ?? candidateDrawerCollectionView
            }
        }

        // 2. 顶栏区域（包含顶部 2pt 外边距及下方 2pt 过渡区）
        let topBarBottom = topBar.frame.maxY + 2
        if point.y <= topBarBottom {
            // 候选栏显示态：吸附到展开按钮或候选列表
            if !candidateBar.isHidden {
                let expandFrame = expandCandidatesButton.convert(expandCandidatesButton.bounds, to: self)
                if point.x >= expandFrame.minX - 8 {
                    return expandCandidatesButton
                }
                return candidateCollectionView
            }
            // 工具栏显示态：彻底消灭按钮之间、边缘留白、以及切换区周边的死区
            if !toolbarContainer.isHidden {
                if !clipboardBanner.isHidden {
                    let clipFrame = clipboardBanner.convert(clipboardBanner.bounds, to: self)
                    if clipFrame.insetBy(dx: -8, dy: -8).contains(point) {
                        let pClip = convert(point, to: clipboardBanner)
                        return clipboardBanner.hitTest(pClip, with: event) ?? clipboardBanner
                    }
                }
                let leftButtons = [voiceBackButton, qwertyModeButton, t9ModeButton]
                let rightButtons = [settingsButton, dismissButton]
                let leftBound = leftModesStack.convert(leftModesStack.bounds, to: self).maxX + 18
                let rightBound = rightActionsStack.convert(rightActionsStack.bounds, to: self).minX - 18

                if point.x <= leftBound {
                    return nearestView(to: point, among: leftButtons)
                }
                if point.x >= rightBound {
                    return nearestView(to: point, among: rightButtons)
                }
                // 中间空白区：偏下方归属主键区第一排（方便按上排字母时偏高兜底），偏上方吸附最近顶栏按钮
                if point.y >= topBar.frame.midY + 6 {
                    return keyGridRouter
                }
                return nearestView(to: point, among: leftButtons + rightButtons)
            }
        }

        // 3. 单手模式侧边栏
        if !oneHandedSideBar.isHidden {
            let sideFrame = oneHandedSideBar.convert(oneHandedSideBar.bounds, to: self)
            if sideFrame.insetBy(dx: -6, dy: -16).contains(point) {
                return nearestView(to: point, among: [oneHandedExpandButton, oneHandedFlipButton])
            }
        }

        // 4. 九宫格左侧滚动栏（音节/常用标点）
        if let scroll = t9SyllableScroll, !scroll.isHidden, scroll.window != nil {
            let scrollFrame = scroll.convert(scroll.bounds, to: self)
            if scrollFrame.insetBy(dx: -4, dy: -4).contains(point) {
                let pScroll = convert(point, to: scroll)
                if let hit = scroll.hitTest(pScroll, with: event) {
                    return hit
                }
                let visibleSideButtons = t9SideButtonPool.filter { !$0.isHidden }
                if let nearest = nearestView(to: point, among: visibleSideButtons) {
                    return nearest
                }
                return scroll
            }
        }

        // 5. 其余全域（主键区 + 所有外边距、行间缝隙、第二行左右缩进留白）100% 路由至集中式 Voronoi 触摸引擎
        return keyGridRouter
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
        let sideInset: CGFloat = 56
        sideBarLeadingConstraint.isActive = false
        sideBarTrailingConstraint.isActive = false

        switch oneHandedMode {
        case .off:
            gridLeadingConstraint.constant = 3
            gridTrailingConstraint.constant = -3
            oneHandedSideBar.isHidden = true
        case .left:
            gridLeadingConstraint.constant = 3
            gridTrailingConstraint.constant = -sideInset
            sideBarTrailingConstraint.isActive = true
            oneHandedSideBar.isHidden = false
        case .right:
            gridLeadingConstraint.constant = sideInset
            gridTrailingConstraint.constant = -3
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
        let isT9 = layout == .t9Zh

        qwertyModeButton.pillColor = isT9 ? .clear : pal.accentSoft
        qwertyModeButton.tintColor = isT9 ? pal.mutedInk : pal.ink
        qwertyModeButton.setImage(
            UIImage(systemName: "keyboard", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16.5, weight: isT9 ? .regular : .semibold)),
            for: .normal
        )

        t9ModeButton.pillColor = isT9 ? pal.accentSoft : .clear
        t9ModeButton.tintColor = isT9 ? pal.ink : pal.mutedInk
        t9ModeButton.setImage(
            UIImage(systemName: "square.grid.3x3", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: isT9 ? .semibold : .regular)),
            for: .normal
        )
    }

    // MARK: - 动态构建按键网格

    private func rebuildKeyGrid(animated: Bool = false) {
        if animated {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.10
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            keyGridRouter.layer.add(fade, forKey: "nb.grid.switch")
        }
        keyGridRouter.cancelAllTouches()
        keyGridRouter.subviews.forEach { $0.removeFromSuperview() }
        letterButtons.removeAll()
        allKeyButtons.removeAll()
        shiftButton = nil
        spaceButtonRef = nil
        returnButtonRef = nil
        t9SyllableScroll = nil
        t9SyllableStack = nil
        t9SideButtonPool.removeAll()
        t9SideCurrentItems.removeAll()
        t9ResetButton = nil

        switch panelPage {
        case .letters:
            if layout == .t9Zh {
                buildT9Grid()
            } else {
                buildQwertyGrid()
            }
        case .symbols1:
            buildSymbolsGrid(page2: false)
        case .symbols2:
            buildSymbolsGrid(page2: true)
        case .numberPad:
            buildNumberPadGrid()
        }
        keyGridRouter.registerKeys(allKeyButtons)
        applyTheme()
    }

    // 26 键布局（中/英共用，固定底栏高度 44pt 与九宫格像素对齐，彻底消除切换跳跃感）
    private func buildQwertyGrid() {
        let root = UIStackView()
        root.axis = .vertical
        root.spacing = Self.bottomRowSpacing
        root.translatesAutoresizingMaskIntoConstraints = false
        keyGridRouter.addSubview(root)
        pinFill(root, in: keyGridRouter)

        let upperRows = UIStackView()
        upperRows.axis = .vertical
        upperRows.distribution = .fillEqually
        upperRows.spacing = 11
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
            r2.leadingAnchor.constraint(equalTo: r2Container.leadingAnchor, constant: 18),
            r2.trailingAnchor.constraint(equalTo: r2Container.trailingAnchor, constant: -18),
        ])
        upperRows.addArrangedSubview(r2Container)

        let r3 = UIStackView()
        r3.axis = .horizontal
        r3.alignment = .fill
        r3.spacing = 6

        let shift = makeActionKey(symbol: layout.isChinese ? nil : "shift", role: .function)
        if layout.isChinese {
            shift.setTitle("，", for: .normal)
            shift.titleLabel?.font = .systemFont(ofSize: 18, weight: .regular)
            shift.onCommitAction = { [weak self] in self?.tapChineseApostrophe() }
        } else {
            shift.onCommitAction = { [weak self] in self?.tapShift() }
        }
        shiftButton = shift

        let mid3 = makeHorizontalRow(spacing: 6)
        for k in row3Keys { mid3.addArrangedSubview(makeLetterKey(k)) }

        let del = makeDeleteKey()

        r3.addArrangedSubview(shift)
        r3.addArrangedSubview(mid3)
        r3.addArrangedSubview(del)
        NSLayoutConstraint.activate([
            shift.widthAnchor.constraint(equalToConstant: 44),
            del.widthAnchor.constraint(equalToConstant: 44),
        ])
        upperRows.addArrangedSubview(r3)

        let bottom = makeBottomRow(isT9: false)
        root.addArrangedSubview(upperRows)
        root.addArrangedSubview(bottom)
        NSLayoutConstraint.activate([
            bottom.heightAnchor.constraint(equalToConstant: Self.bottomRowHeight),
        ])
        updateShiftVisuals()
    }

    // 中文九宫格（T9）布局（底栏高度与间距与 26 键 100% 对齐）
    private func buildT9Grid() {
        let root = UIStackView()
        root.axis = .vertical
        root.spacing = Self.bottomRowSpacing
        root.translatesAutoresizingMaskIntoConstraints = false
        keyGridRouter.addSubview(root)
        pinFill(root, in: keyGridRouter)

        let upper = UIStackView()
        upper.axis = .horizontal
        upper.alignment = .fill
        upper.spacing = 6

        let sidePanel = UIView()
        sidePanel.layer.cornerRadius = 8
        sidePanel.layer.cornerCurve = .continuous
        sidePanel.clipsToBounds = true

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsVerticalScrollIndicator = false
        scroll.delaysContentTouches = false
        scroll.canCancelContentTouches = true
        disableScrollEdgeBlur(scroll)
        sidePanel.addSubview(scroll)
        pinFill(scroll, in: sidePanel)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
        t9SyllableScroll = scroll
        t9SyllableStack = stack

        let pad = UIStackView()
        pad.axis = .vertical
        pad.distribution = .fillEqually
        pad.spacing = 8

        let t9Rows: [[(digit: String, letters: String)]] = [
            [("1", "分词"), ("2", "ABC"), ("3", "DEF")],
            [("4", "GHI"), ("5", "JKL"), ("6", "MNO")],
            [("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ")],
        ]

        for row in t9Rows {
            let r = makeHorizontalRow(spacing: 6)
            for item in row {
                let btn = NBTypingKeyButton(role: .letter, kind: .letter)
                btn.configureT9(digit: item.digit, letters: item.letters)
                btn.showsPopup = false
                if swipeUpSymbolsEnabled {
                    btn.swipeUpText = item.digit
                }
                btn.onCommitAction = { [weak self] in
                    self?.handleT9Tap(digit: item.digit)
                }
                allKeyButtons.append(btn)
                r.addArrangedSubview(btn)
            }
            pad.addArrangedSubview(r)
        }

        let rightCol = UIStackView()
        rightCol.axis = .vertical
        rightCol.distribution = .fillEqually
        rightCol.spacing = 8

        let del = makeDeleteKey()
        let resetBtn = makeActionKey(title: "。", role: .function)
        resetBtn.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        resetBtn.onCommitAction = { [weak self] in
            self?.tapT9Reset()
        }
        t9ResetButton = resetBtn

        let commaBtn = makeActionKey(title: "，", role: .function)
        commaBtn.titleLabel?.font = .systemFont(ofSize: 17, weight: .regular)
        commaBtn.onCommitAction = { [weak self] in
            guard let self else { return }
            self.delegate?.typingKeyboard(self, didInsertText: "，")
        }

        rightCol.addArrangedSubview(del)
        rightCol.addArrangedSubview(resetBtn)
        rightCol.addArrangedSubview(commaBtn)

        upper.addArrangedSubview(sidePanel)
        upper.addArrangedSubview(pad)
        upper.addArrangedSubview(rightCol)

        NSLayoutConstraint.activate([
            sidePanel.widthAnchor.constraint(equalTo: upper.widthAnchor, multiplier: 0.17),
            rightCol.widthAnchor.constraint(equalTo: upper.widthAnchor, multiplier: 0.17),
        ])

        let bottom = makeBottomRow(isT9: true)

        root.addArrangedSubview(upper)
        root.addArrangedSubview(bottom)
        NSLayoutConstraint.activate([
            bottom.heightAnchor.constraint(equalToConstant: Self.bottomRowHeight),
        ])

        rebuildT9SideColumn()
    }

    // 独立数字九宫格面板（供验证码、手机号、纯数字框自动切入）
    private func buildNumberPadGrid() {
        let root = UIStackView()
        root.axis = .vertical
        root.distribution = .fillEqually
        root.spacing = 7
        root.translatesAutoresizingMaskIntoConstraints = false
        keyGridRouter.addSubview(root)
        pinFill(root, in: keyGridRouter)

        let rows: [[String]] = [
            ["1", "2", "3"],
            ["4", "5", "6"],
            ["7", "8", "9"],
        ]

        for row in rows {
            let h = makeHorizontalRow(spacing: 7)
            for digit in row {
                let btn = NBTypingKeyButton(role: .letter, kind: .symbol)
                btn.setTitle(digit, for: .normal)
                btn.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 24, weight: .regular)
                btn.showsPopup = false
                btn.onCommitAction = { [weak self] in
                    guard let self else { return }
                    self.delegate?.typingKeyboard(self, didInsertText: digit)
                }
                allKeyButtons.append(btn)
                h.addArrangedSubview(btn)
            }
            root.addArrangedSubview(h)
        }

        let bottom = makeHorizontalRow(spacing: 7)

        let backToLetters = makeActionKey(title: "ABC", role: .function)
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
        allKeyButtons.append(zeroBtn)

        let del = makeDeleteKey()

        bottom.addArrangedSubview(backToLetters)
        bottom.addArrangedSubview(zeroBtn)
        bottom.addArrangedSubview(del)
        root.addArrangedSubview(bottom)
    }

    // 数字符号双页（固定底栏高度 44pt，与 26 键和九宫格无缝衔接）
    private func buildSymbolsGrid(page2: Bool) {
        let root = UIStackView()
        root.axis = .vertical
        root.spacing = Self.bottomRowSpacing
        root.translatesAutoresizingMaskIntoConstraints = false
        keyGridRouter.addSubview(root)
        pinFill(root, in: keyGridRouter)

        let upperRows = UIStackView()
        upperRows.axis = .vertical
        upperRows.distribution = .fillEqually
        upperRows.spacing = 11
        upperRows.translatesAutoresizingMaskIntoConstraints = false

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

        let r1 = makeHorizontalRow(spacing: 5)
        for s in r1Symbols { r1.addArrangedSubview(makeSymbolKey(s)) }
        upperRows.addArrangedSubview(r1)

        let r2 = makeHorizontalRow(spacing: 5)
        for s in r2Symbols { r2.addArrangedSubview(makeSymbolKey(s)) }
        upperRows.addArrangedSubview(r2)

        let r3 = UIStackView()
        r3.axis = .horizontal
        r3.alignment = .fill
        r3.spacing = 5

        let togglePage = makeActionKey(title: page2 ? "123" : "#+=", role: .function)
        togglePage.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        togglePage.onCommitAction = { [weak self] in self?.tapToggleSymbolPage() }

        let mid3 = makeHorizontalRow(spacing: 5)
        for s in r3Symbols { mid3.addArrangedSubview(makeSymbolKey(s)) }

        let del = makeDeleteKey()

        r3.addArrangedSubview(togglePage)
        r3.addArrangedSubview(mid3)
        r3.addArrangedSubview(del)
        NSLayoutConstraint.activate([
            togglePage.widthAnchor.constraint(equalToConstant: 44),
            del.widthAnchor.constraint(equalToConstant: 44),
        ])
        upperRows.addArrangedSubview(r3)

        let r4 = UIStackView()
        r4.axis = .horizontal
        r4.alignment = .fill
        r4.spacing = 6

        let back = makeActionKey(title: "返回", role: .function)
        back.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        back.onCommitAction = { [weak self] in self?.tapReturnToLetters() }

        let lang = makeActionKey(title: zh ? "中/英" : "En/中", role: .function)
        lang.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .medium)
        lang.onCommitAction = { [weak self] in self?.tapToggleLanguage() }

        let space = makeSpaceKey()
        let ret = makeReturnKey()

        r4.addArrangedSubview(back)
        r4.addArrangedSubview(lang)
        r4.addArrangedSubview(space)
        r4.addArrangedSubview(ret)
        NSLayoutConstraint.activate([
            back.widthAnchor.constraint(equalToConstant: 52),
            lang.widthAnchor.constraint(equalToConstant: 54),
            ret.widthAnchor.constraint(equalToConstant: 74),
            r4.heightAnchor.constraint(equalToConstant: Self.bottomRowHeight),
        ])

        root.addArrangedSubview(upperRows)
        root.addArrangedSubview(r4)
    }

    private func makeBottomRow(isT9: Bool) -> UIStackView {
        let r4 = UIStackView()
        r4.axis = .horizontal
        r4.alignment = .fill
        r4.spacing = 6

        let sym = makeActionKey(title: "123", role: .function)
        sym.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        sym.onCommitAction = { [weak self] in self?.tapOpenSymbols() }

        let lang = makeActionKey(title: layout.isChinese ? "中/英" : "En/中", role: .function)
        lang.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .medium)
        lang.onCommitAction = { [weak self] in self?.tapToggleLanguage() }

        let space = makeSpaceKey()
        let ret = makeReturnKey()

        r4.addArrangedSubview(sym)
        r4.addArrangedSubview(lang)
        r4.addArrangedSubview(space)
        r4.addArrangedSubview(ret)
        NSLayoutConstraint.activate([
            sym.widthAnchor.constraint(equalToConstant: 44),
            lang.widthAnchor.constraint(equalToConstant: 44),
            ret.widthAnchor.constraint(equalToConstant: 72),
        ])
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
        btn.titleLabel?.font = .systemFont(ofSize: 22, weight: .regular)
        btn.showsPopup = true
        if swipeUpSymbolsEnabled {
            let map = layout.isChinese ? Self.zhSwipeUpMap : Self.enSwipeUpMap
            btn.configureSwipeHint(map[lower])
        }
        btn.onCommitAction = { [weak self] in
            self?.handleQwertyLetter(lower)
        }
        letterButtons.append((btn, lower))
        allKeyButtons.append(btn)
        return btn
    }

    private func makeSymbolKey(_ symbol: String) -> NBTypingKeyButton {
        let btn = NBTypingKeyButton(role: .letter, kind: .symbol)
        btn.setTitle(symbol, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: symbol.count > 1 ? 15 : 18, weight: .regular)
        btn.showsPopup = true
        btn.onCommitAction = { [weak self] in
            guard let self else { return }
            if symbol == "（）" || symbol == "“”" || symbol == "《》" {
                self.delegate?.typingKeyboard(self, didInsertPairedText: symbol, cursorOffset: -1)
            } else {
                self.delegate?.typingKeyboard(self, didInsertText: symbol)
            }
        }
        allKeyButtons.append(btn)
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
        allKeyButtons.append(btn)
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
        spaceButtonRef = space
        return space
    }

    private func makeReturnKey() -> NBTypingKeyButton {
        let ret = makeActionKey(title: returnTitle, role: .primary, kind: .action)
        ret.titleLabel?.font = .systemFont(ofSize: 14.5, weight: .semibold)
        ret.isPrimaryProminent = returnProminent
        ret.onCommitAction = { [weak self] in self?.tapReturn() }
        returnButtonRef = ret
        return ret
    }

    // MARK: - 按键交互逻辑

    private func handleSwipeUpCommit(_ text: String) {
        if layout.isChinese && activeEngine.state.isComposing {
            if let first = activeEngine.selectCandidate(at: 0) {
                delegate?.typingKeyboard(self, didInsertText: first)
            } else if let raw = activeEngine.commitRaw() {
                delegate?.typingKeyboard(self, didInsertText: raw)
            }
            refreshCandidateUI()
        }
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
            // 即时用刚敲的字母刷新英文概率热区，不等宿主 textDidChange 回调
            let nextPrefix = currentEnglishPrefix + lower
            currentEnglishPrefix = String(nextPrefix.suffix(12))
            updateKeyProbabilityWeights()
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
            if activeEngine.state.isComposing {
                _ = activeEngine.handleKey("'")
                refreshCandidateUI()
            } else {
                delegate?.typingKeyboard(self, didInsertText: "，")
            }
            return
        }
        if let committed = activeEngine.handleKey(digit) {
            delegate?.typingKeyboard(self, didInsertText: committed)
        }
        refreshCandidateUI()
    }

    private func tapChineseApostrophe() {
        if activeEngine.state.isComposing {
            _ = activeEngine.handleKey("'")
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
            if let first = activeEngine.selectCandidate(at: 0) {
                delegate?.typingKeyboard(self, didInsertText: first)
            } else if let raw = activeEngine.commitRaw() {
                delegate?.typingKeyboard(self, didInsertText: raw)
            }
            refreshCandidateUI()
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        if doubleSpacePeriodEnabled && !isSensitiveField && (now - lastSpaceTapTime) < 0.38 {
            lastSpaceTapTime = 0
            let period = layout.isChinese ? "。" : ". "
            delegate?.typingKeyboard(self, didReplaceWordOfLength: 1, with: period)
            return
        }
        lastSpaceTapTime = now
        englishEngine.reset()
        delegate?.typingKeyboard(self, didInsertText: " ")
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

    private func tapT9Reset() {
        if activeEngine.state.isComposing {
            activeEngine.reset()
            refreshCandidateUI()
        } else {
            delegate?.typingKeyboard(self, didInsertText: "。")
        }
    }

    // 退格长按分段加速
    private func startDeleteHold() {
        performSingleBackspace()
        stopDeleteRepeat()
        deleteHoldStartedAt = ProcessInfo.processInfo.systemUptime
        deleteRepeatInterval = 0.075
        deleteRepeatTimer = Timer.scheduledTimer(withTimeInterval: 0.34, repeats: false) { [weak self] _ in
            self?.scheduleNextDeleteTick()
        }
    }

    private func scheduleNextDeleteTick() {
        let elapsed = ProcessInfo.processInfo.systemUptime - deleteHoldStartedAt
        deleteRepeatInterval = elapsed > 1.25 ? 0.042 : 0.075
        deleteRepeatTimer = Timer.scheduledTimer(withTimeInterval: deleteRepeatInterval, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.performSingleBackspace()
            self.scheduleNextDeleteTick()
        }
    }

    private func performSingleBackspace() {
        lastSpaceTapTime = 0
        if activeEngine.handleBackspace() {
            refreshCandidateUI()
        } else {
            delegate?.typingKeyboardDidBackspace(self)
        }
    }

    private func stopDeleteRepeat() {
        deleteRepeatTimer?.invalidate()
        deleteRepeatTimer = nil
    }

    private func tapOpenSymbols() {
        commitPendingIfNeeded()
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
        commitPendingIfNeeded()
        let next: NBTypingLayout = layout.isChinese ? .qwertyEn : preferredChineseLayout
        setLayout(next, notify: true)
    }

    @objc private func tapLayoutSegment(_ sender: UIButton) {
        hapticSoft()
        commitPendingIfNeeded()
        let next: NBTypingLayout = (sender.tag == 1) ? .t9Zh : (layout == .qwertyEn ? .qwertyEn : .qwertyZh)
        guard next != layout || panelPage != .letters else { return }
        setLayout(next, notify: next != layout, animated: true)
    }

    @objc private func tapVoiceBack() {
        hapticLight()
        commitPendingIfNeeded()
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
        commitPendingIfNeeded()
        delegate?.typingKeyboardDidRequestOpenSettings(self)
    }

    @objc private func tapDismiss() {
        hapticSoft()
        commitPendingIfNeeded()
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
        hapticSoft()
        isCandidateDrawerOpen.toggle()
        candidateDrawer.isHidden = !isCandidateDrawerOpen
        expandCandidatesButton.setImage(
            UIImage(
                systemName: isCandidateDrawerOpen ? "chevron.up" : "chevron.down",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            ),
            for: .normal
        )
        if isCandidateDrawerOpen {
            candidateDrawerCollectionView.reloadData()
            candidateDrawerCollectionView.setContentOffset(.zero, animated: false)
        }
    }

    private func commitPendingIfNeeded() {
        if layout.isChinese, let raw = activeEngine.commitRaw() {
            delegate?.typingKeyboard(self, didInsertText: raw)
        }
        activeEngine.reset()
        refreshCandidateUI()
    }

    // MARK: - 候选词与 T9 音节栏刷新（复用池零重建）

    private func refreshCandidateUI() {
        let st = activeEngine.state
        displayedCandidates = st.candidates
        let isVoiceActive = (voiceRibbonMode != .hidden)
        let showCandidates = st.isComposing && !isTrackpadHintVisible && !isVoiceActive
        if showCandidates { trackpadHintLabel.isHidden = true }

        toolbarContainer.isHidden = showCandidates || !trackpadHintLabel.isHidden || isVoiceActive
        candidateBar.isHidden = !showCandidates

        if !st.isComposing {
            isCandidateDrawerOpen = false
            candidateDrawer.isHidden = true
            expandCandidatesButton.setImage(
                UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)),
                for: .normal
            )
        }

        composingLabel.text = st.composingText
        composingLabel.isHidden = st.composingText.isEmpty

        candidateCollectionView.reloadData()
        if !displayedCandidates.isEmpty {
            candidateCollectionView.setContentOffset(.zero, animated: false)
        }

        if layout == .qwertyZh && panelPage == .letters {
            shiftButton?.setTitle(st.isComposing ? "’" : "，", for: .normal)
        }
        updateKeyProbabilityWeights()

        if isCandidateDrawerOpen {
            candidateDrawerCollectionView.reloadData()
        }
        if layout == .t9Zh && panelPage == .letters {
            rebuildT9SideColumn()
            t9ResetButton?.setTitle(st.isComposing ? "重输" : "。", for: .normal)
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
        let isSyllable = !syllables.isEmpty
        let items = isSyllable ? syllables : ["，", "。", "？", "！", "、", "："]
        let rowHeight: CGFloat = isSyllable ? 34 : 38

        t9SideCurrentItems = items
        t9SideIsSyllableMode = isSyllable

        // 复用按钮池，避免九宫格每敲一键销毁/重建整列 UIButton 与约束导致掉帧
        while t9SideButtonPool.count < items.count {
            let idx = t9SideButtonPool.count
            let btn = UIButton(type: .system)
            btn.tag = idx
            btn.layer.cornerRadius = 6
            btn.layer.cornerCurve = .continuous
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 36).isActive = true
            btn.addTarget(self, action: #selector(handleT9SideButtonTap(_:)), for: .touchUpInside)
            t9SideButtonPool.append(btn)
            stack.addArrangedSubview(btn)
        }

        for (idx, btn) in t9SideButtonPool.enumerated() {
            guard idx < items.count else {
                btn.isHidden = true
                continue
            }
            btn.isHidden = false
            let title = items[idx]
            let isSelected = isSyllable && (selectedSyl == idx)
            btn.setTitle(title, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: isSyllable ? 14 : 18, weight: isSelected ? .bold : .regular)
            btn.setTitleColor(isSelected ? pal.primaryInk : pal.ink, for: .normal)
            btn.backgroundColor = isSelected ? pal.primaryFace : .clear
            if let h = btn.constraints.first(where: { $0.firstAttribute == .height }) {
                h.constant = rowHeight
            }
        }
        t9SyllableScroll?.setContentOffset(.zero, animated: false)
    }

    @objc private func handleT9SideButtonTap(_ sender: UIButton) {
        let idx = sender.tag
        guard t9SideCurrentItems.indices.contains(idx) else { return }
        hapticSoft()
        if t9SideIsSyllableMode {
            activeEngine.selectSyllable(at: idx)
            refreshCandidateUI()
        } else {
            delegate?.typingKeyboard(self, didInsertText: t9SideCurrentItems[idx])
        }
    }

    private func handleSelectCandidate(at index: Int) {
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
        isCandidateDrawerOpen = false
        candidateDrawer.isHidden = true
        refreshCandidateUI()
    }

    // MARK: - 气泡与触控板提示

    private func showKeyPopup(for button: UIButton, text: String, isSwipeAccent: Bool) {
        guard !isSensitiveField else { return }
        popupHideWorkItem?.cancel()
        popupHideWorkItem = nil
        let frameInSelf = button.convert(button.bounds, to: self)
        let popupWidth = max(48, frameInSelf.width + 16)
        let popupHeight: CGFloat = 54
        keyPopup.frame = CGRect(
            x: max(4, min(bounds.width - popupWidth - 4, frameInSelf.midX - popupWidth / 2)),
            y: frameInSelf.minY - popupHeight - 3,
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

    private static func dynamicColor(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }

    private static let dynamicKeyFace = dynamicColor(
        light: UIColor(white: 1.0, alpha: 0.96),
        dark: UIColor(white: 1.0, alpha: 0.25)
    )
    private static let dynamicFunctionFace = dynamicColor(
        light: UIColor(white: 0.0, alpha: 0.125),
        dark: UIColor(white: 1.0, alpha: 0.11)
    )
    private static let dynamicPrimaryFace = dynamicColor(
        light: UIColor(white: 0.13, alpha: 1),
        dark: UIColor(white: 0.94, alpha: 1)
    )
    private static let dynamicPrimaryInk = dynamicColor(
        light: .white,
        dark: UIColor(white: 0.08, alpha: 1)
    )
    private static let dynamicInk = dynamicColor(
        light: UIColor(white: 0.08, alpha: 1),
        dark: UIColor(white: 0.97, alpha: 1)
    )
    private static let dynamicMutedInk = dynamicColor(
        light: UIColor(white: 0.38, alpha: 1),
        dark: UIColor(white: 0.66, alpha: 1)
    )
    private static let dynamicAccentInk = dynamicColor(
        light: UIColor(white: 0.06, alpha: 1),
        dark: UIColor(white: 1.0, alpha: 1)
    )
    private static let dynamicAccentSoft = dynamicColor(
        light: UIColor(white: 0.0, alpha: 0.075),
        dark: UIColor(white: 1.0, alpha: 0.14)
    )

    fileprivate func palette() -> Palette {
        let dark = traitCollection.userInterfaceStyle == .dark
        return Palette(
            backdrop: UIColor(white: 0.5, alpha: 0.006),
            keyFace: Self.dynamicKeyFace,
            functionFace: Self.dynamicFunctionFace,
            primaryFace: Self.dynamicPrimaryFace,
            primaryInk: Self.dynamicPrimaryInk,
            ink: Self.dynamicInk,
            mutedInk: Self.dynamicMutedInk,
            accentInk: Self.dynamicAccentInk,
            accentSoft: Self.dynamicAccentSoft,
            border: .clear,
            shadowOpacity: dark ? 0.34 : 0.24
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
        composingLabel.textColor = pal.mutedInk
        trackpadHintLabel.textColor = pal.mutedInk
        expandCandidatesButton.tintColor = pal.mutedInk

        t9SyllableScroll?.superview?.backgroundColor = pal.functionFace
        for btn in allKeyButtons {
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
            case .action, .space:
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

    private func pinFill(_ child: UIView, in parent: UIView) {
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: parent.topAnchor),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
        ])
    }
}

// MARK: - 候选词 UICollectionView 数据源与代理

extension NBTypingKeyboardView: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        displayedCandidates.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let item = displayedCandidates[indexPath.item]
        let pal = palette()
        if collectionView === candidateCollectionView {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: NBCandidateChipCell.reuseID, for: indexPath) as! NBCandidateChipCell
            cell.configure(text: item.text, isFirst: indexPath.item == 0, showLeadingDivider: indexPath.item > 0, palette: pal)
            return cell
        } else {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: NBCandidateDrawerCell.reuseID, for: indexPath) as! NBCandidateDrawerCell
            cell.configure(text: item.text, isFirst: indexPath.item == 0, palette: pal)
            return cell
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        handleSelectCandidate(at: indexPath.item)
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        if collectionView === candidateCollectionView {
            let text = displayedCandidates[indexPath.item].text
            let font = UIFont.systemFont(ofSize: indexPath.item == 0 ? 20.5 : 19.5, weight: indexPath.item == 0 ? .semibold : .regular)
            let width = ceil((text as NSString).size(withAttributes: [.font: font]).width) + 28
            return CGSize(width: max(46, width), height: max(36, collectionView.bounds.height - 2))
        } else {
            let totalWidth = max(120, collectionView.bounds.width - 20 - 18)
            return CGSize(width: floor(totalWidth / 4.0), height: 44)
        }
    }
}

// MARK: - 候选词复用 Cell

private final class NBCandidateChipCell: UICollectionViewCell {
    static let reuseID = "NBCandidateChipCell"

    private let divider = UIView()
    private let pill = UIView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        divider.translatesAutoresizingMaskIntoConstraints = false
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.layer.cornerRadius = 7
        pill.layer.cornerCurve = .continuous

        label.translatesAutoresizingMaskIntoConstraints = false
        label.textAlignment = .center

        contentView.addSubview(divider)
        contentView.addSubview(pill)
        pill.addSubview(label)

        NSLayoutConstraint.activate([
            divider.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            divider.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            divider.widthAnchor.constraint(equalToConstant: 0.5),
            divider.heightAnchor.constraint(equalToConstant: 18),

            pill.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 1),
            pill.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -1),
            pill.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 3),
            pill.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -1),

            label.centerXAnchor.constraint(equalTo: pill.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(text: String, isFirst: Bool, showLeadingDivider: Bool, palette: NBTypingKeyboardView.Palette) {
        label.text = text
        label.font = .systemFont(ofSize: isFirst ? 20.5 : 19.5, weight: isFirst ? .semibold : .regular)
        label.textColor = isFirst ? palette.accentInk : palette.ink
        pill.backgroundColor = isFirst ? palette.accentSoft : .clear
        divider.isHidden = !showLeadingDivider
        divider.backgroundColor = palette.mutedInk.withAlphaComponent(0.22)
    }

    override var isHighlighted: Bool {
        didSet {
            pill.alpha = isHighlighted ? 0.55 : 1.0
        }
    }
}

private final class NBCandidateDrawerCell: UICollectionViewCell {
    static let reuseID = "NBCandidateDrawerCell"
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 8
        contentView.layer.cornerCurve = .continuous
        label.translatesAutoresizingMaskIntoConstraints = false
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingTail
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(text: String, isFirst: Bool, palette: NBTypingKeyboardView.Palette) {
        label.text = text
        label.font = .systemFont(ofSize: 18.5, weight: isFirst ? .semibold : .regular)
        label.textColor = palette.ink
        contentView.backgroundColor = palette.keyFace
    }

    override var isHighlighted: Bool {
        didSet {
            contentView.alpha = isHighlighted ? 0.65 : 1.0
        }
    }
}

// MARK: - 集中式多点触摸路由（双指快打 Rollover + 滑键改选 + 上滑符号 + 空格移光标 + 退格左滑）

private final class NBKeyGridRouterView: UIView {
    var swipeUpEnabled = true
    var spaceTrackpadEnabled = true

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
        for (_, session) in sessions {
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
        sessions.removeAll()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // 向下/左右/向上扩展承接边界，消除所有边缘与行间漏点
        bounds.insetBy(dx: -16, dy: -16).contains(point)
    }

    /// 全域零死区 + 双语概率 Voronoi 命中引擎：
    /// 1) 只要存在可见按键，永不返回 nil（杜绝点在缝隙/缩进空白处无响应）；
    /// 2) 明确点在功能键内部时直接锁定功能键，防止删除/空格/回车被旁边高频字母吸走；
    /// 3) 在字母区及任意四键交界（如 G/H/V/B 中间），用各向异性空间距离 + 语言概率偏置联合决策。
    private func hitKey(at rawPoint: CGPoint, preferLettersOnly: Bool = false) -> NBTypingKeyButton? {
        // 人眼俯视按屏存在约 2.5pt 向下视觉偏差，向上微调补偿
        let point = CGPoint(x: rawPoint.x, y: rawPoint.y - 2.5)
        let visibleKeys = keys.filter { !$0.isHidden && $0.alpha > 0.01 }
        guard !visibleKeys.isEmpty else { return nil }

        let candidates = preferLettersOnly
            ? visibleKeys.filter { $0.keyKind == .letter || $0.keyKind == .symbol }
            : visibleKeys
        let pool = candidates.isEmpty ? visibleKeys : candidates

        // 若手指明确落在功能键（空格/删除/回车/123/中英）实体矩形内，直接命中不参与字母概率抢夺
        if !preferLettersOnly {
            for btn in pool where btn.keyKind != .letter && btn.keyKind != .symbol {
                let rect = frame(of: btn)
                if rect.contains(rawPoint) || rect.contains(point) {
                    return btn
                }
            }
        }

        var best: NBTypingKeyButton?
        var bestScore = CGFloat.greatestFiniteMagnitude
        let hasProbModel = !letterWeights.isEmpty

        for btn in pool {
            let rect = frame(of: btn)
            // 边缘距离（在键内为 0）与归一化中心距离组合，形成平滑无断层的 Voronoi 场
            let clampedX = max(rect.minX, min(point.x, rect.maxX))
            let clampedY = max(rect.minY, min(point.y, rect.maxY))
            let edgeDist = hypot(point.x - clampedX, point.y - clampedY)
            // 水平容错略宽、垂直略严（降低上下串行），与边缘距离叠加
            let centerDist = hypot((point.x - rect.midX) * 0.85, (point.y - rect.midY) * 1.10)
            var score = edgeDist * 1.25 + centerDist * 0.45

            if hasProbModel, btn.keyKind == .letter, let letter = btn.keyLetter {
                let w = letterWeights[letter] ?? 0.35
                // 仅在落点处于近邻竞争带（边缘外 26pt 内）才施加概率偏置，
                // 高频合法字母获得最多 -9.5pt 虚拟距离优势，不可能字母（如中文首字 v）施加 +9pt 惩罚
                if edgeDist <= 26 {
                    let probBias = (w - 0.5) * 19.0
                    score -= probBias
                }
            }

            if score < bestScore {
                bestScore = score
                best = btn
            }
        }
        return best
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if cachedFrames.count != keys.count { rebuildFrameCache() }
        for touch in touches {
            let pt = touch.location(in: self)
            guard let key = hitKey(at: pt) else { continue }

            // 全链路双指快打 Rollover：无论新按的是字母、空格、退格还是回车，
            // 只要前一根手指还按在字母/符号键上未抬起，立刻先结算前一键，杜绝吞最后一个字母！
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

            key.isKeyPressed = true
            let touchID = ObjectIdentifier(touch)
            var session = TouchSession(
                initialKey: key,
                currentKey: key,
                startPoint: pt,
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
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard var session = sessions[id] else { continue }
            let pt = touch.location(in: self)
            let dx = pt.x - session.startPoint.x
            let dy = pt.y - session.startPoint.y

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
                }
                if session.isTrackpadActive {
                    let stepWidth: CGFloat = 11
                    let deltaX = pt.x - session.trackpadLastX
                    let steps = Int(deltaX / stepWidth)
                    if steps != 0 {
                        session.trackpadLastX += CGFloat(steps) * stepWidth
                        onSpaceTrackpadStep?(steps)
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
                }
                sessions[id] = session
                continue
            }

            // 3. 26 键 / T9 上滑直出数字或符号（提高至 28pt + 1.35x 纵向比，防止快打扫过误触）
            if swipeUpEnabled, session.initialKey.swipeUpText != nil {
                let wantSwipeUp = dy < -28 && abs(dy) > abs(dx) * 1.35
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
                if movedDist >= 10, let hovered = hitKey(at: pt, preferLettersOnly: true), hovered !== session.currentKey {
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
            // 极度宽容抬手提交：只要没有明确向上滑出键盘超过 80pt（主动取消意图），一律提交当前高亮键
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
    }

    let keyRole: Role
    let keyKind: Kind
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

    private let t9DigitLabel = UILabel()
    private let t9LettersLabel = UILabel()
    private let swipeHintLabel = UILabel()
    private let spaceTitleLabel = UILabel()
    private let spaceMicView = UIImageView()
    private var isT9Style = false
    private var isSpaceVoiceStyled = false

    init(role: Role, kind: Kind = .action) {
        self.keyRole = role
        self.keyKind = kind
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = 8.5
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0
        layer.borderWidth = 0
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 空格键极简语音标识：居中「空格」+ 右侧轻淡麦克风小图标，一眼可知长按可语音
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
        swipeUpText = hint
        guard let hint else { return }
        swipeHintLabel.text = hint
        swipeHintLabel.font = .systemFont(ofSize: 9.5, weight: .medium)
        swipeHintLabel.textAlignment = .right
        swipeHintLabel.isUserInteractionEnabled = false
        swipeHintLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(swipeHintLabel)
        NSLayoutConstraint.activate([
            swipeHintLabel.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            swipeHintLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3.5),
        ])
    }

    func configureT9(digit: String, letters: String) {
        isT9Style = true
        t9DigitLabel.text = digit
        t9DigitLabel.font = .systemFont(ofSize: 10, weight: .medium)
        t9DigitLabel.textAlignment = .center
        t9DigitLabel.translatesAutoresizingMaskIntoConstraints = false

        t9LettersLabel.text = letters
        t9LettersLabel.font = .systemFont(ofSize: digit == "1" ? 14.5 : 17.5, weight: .medium)
        t9LettersLabel.textAlignment = .center
        t9LettersLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [t9DigitLabel, t9LettersLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 0
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func applyPalette(_ pal: NBTypingKeyboardView.Palette) {
        layer.borderColor = pal.border.cgColor
        layer.shadowOpacity = pal.shadowOpacity
        swipeHintLabel.textColor = pal.mutedInk.withAlphaComponent(0.62)

        switch keyRole {
        case .letter:
            normalFaceColor = pal.keyFace
            pressedFaceColor = pal.functionFace
            setTitleColor(pal.ink, for: .normal)
            tintColor = pal.ink
        case .function:
            normalFaceColor = pal.functionFace
            pressedFaceColor = pal.keyFace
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
                pressedFaceColor = pal.keyFace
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
        backgroundColor = isAccent ? palette.primaryFace : palette.keyFace
        layer.borderColor = palette.border.cgColor
    }
}

/// 应急键盘顶栏图标按钮：宽大触控热区 + 宽松抬手判定，视觉底色收敛在居中 38×34pt 圆角胶囊内
private final class NBToolbarIconButton: UIButton {
    private let pillLayer = CALayer()
    var onForgivingTap: (() -> Void)?
    /// 设为 true 时在手指按下瞬间（touchesBegan）即刻触发，高频连点 0 漏触
    var triggersOnTouchDown: Bool = false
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
        let w: CGFloat = min(bounds.width, 38)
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
        if let tap = onForgivingTap {
            isHighlighted = true
            if triggersOnTouchDown {
                tap()
            }
            return
        }
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let tap = onForgivingTap {
            isHighlighted = false
            if triggersOnTouchDown { return }
            guard !tapSuppressed else {
                tapSuppressed = false
                return
            }
            if let pt = touches.first?.location(in: self), bounds.insetBy(dx: -24, dy: -24).contains(pt) {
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
    private static let stringReach: Double = 320.0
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
        let envelope = pow(sin(Double.pi * u), 0.8) * exp(-d / Self.stringReach)
        let wave = 0.68 * sin(d * 0.066 - t * 15.0 + phase) +
                   0.34 * sin(d * 0.125 - t * 23.0 + phase * 1.6)
        let activeSwing = then * (1.0 - stillness * 0.92) * scale * min(1.0, stringVisible * 2.0) * (1.0 - stringDanger) * envelope * wave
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
            let width = line.offset == 0 ? (line.width - still * 0.75) : line.width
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
