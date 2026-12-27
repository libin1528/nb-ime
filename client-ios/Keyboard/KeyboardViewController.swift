import UIKit

/// NB 输入法 iPhone 键盘扩展（v0.8 · 大厂极简精工布局 + 按住全框改稿）：
/// - 顶栏：左无框引擎切换 + 中等宽数字流式预览 + 右并排「退格删除 / 收起键盘」
/// - 中央纯净画布：按住任意处 0ms 说话（拇指触点七彩光晕）；快捷手势（← 全删 / → 撤销 / ↵ 换行）
/// - 底栏黄金四键（42pt 原生级键帽高度 + 精工微影与按压回弹）：
///   `[，|。|？]`  `[✦ 改稿（按住即改，松手全框生效）]`  `[空格]`  `[发送/换行]`
final class KeyboardViewController: UIInputViewController {

    private enum CanvasPhase {
        case idle
        case arming      // 110ms 蓄力判别期：0ms 预热收音，区分快捷手势与按住说话
        case gesturing   // 正在划动快捷手势
        case listening
        case cancelling
        case processing
    }

    private enum RecordingIntent {
        case dictate
        case aiCommand(snapshot: String)
    }

    private enum UndoAction {
        case removeInserted(String)
        case restoreDeleted(String)
        case replaceAll(previous: String, current: String)
        case revertFormatted(inserted: String, raw: String)
    }

    private let bridge = NBWebAudioBridge()
    private let asr = NBASRClient()
    private var config = NBConfig.load()
    private var agc = NBAudioPreprocess.SoftAGC()
    private var tail = AdaptiveTail()

    private var phase: CanvasPhase = .idle
    private var recordingIntent: RecordingIntent = .dictate
    private var editTouchStartPoint: CGPoint = .zero
    private var editTouchDownAt: Date?
    /// 改稿完成但尚未发送的暂存样本：仅在用户点击/上滑发送（且未右滑撤销）后才入记忆学习队列
    private var pendingConfirmedEdit: (before: String, instruction: String, after: String)?
    /// 全框清空任务的代际令牌：新任务启动或键盘收起时递增，取消尚未结束的旧异步清空批次
    private var clearAllGeneration: Int = 0
    /// 正在进行中的全框清空回调（由 textDidChange 驱动加速下一批，超时定时器兜底）
    private var clearAllNextTick: (() -> Void)?
    private var clearAllFallbackWorkItem: DispatchWorkItem?

    private var currentTaskId: String? {
        didSet {
            if currentTaskId == nil {
                asr.discardAudio()
                destination = nil
                hotwordContext = ""
                waitingForNetwork = false
            }
        }
    }
    private struct Destination: Equatable {
        let document: UUID
        let before: String?
        let after: String?
        let selected: String?
        init(_ proxy: UITextDocumentProxy) {
            document = proxy.documentIdentifier
            before = proxy.documentContextBeforeInput
            after = proxy.documentContextAfterInput
            selected = proxy.selectedText
        }
    }
    private var destination: Destination?
    private var deliveryID: String?
    private var hotwordContext = ""
    private var waitingForNetwork = false
    private var taskStartTime: TimeInterval = 0
    private var releasedAt: Date?
    private var finalSentAt: Date?
    private var maxLevelInSession: Float = 0
    private var preRollSamples: [Float] = []
    private var pendingFinalTaskId: String?
    private var touchDownAt: Date?
    private var touchStartPoint: CGPoint = .zero
    private var gesturePoints: [CGPoint] = []
    private var armingWorkItem: DispatchWorkItem?
    private var undoStack: [UndoAction] = []
    private var deleteRepeatTimer: Timer?
    private var feedbackResetWorkItem: DispatchWorkItem?

    // UI 元素
    private let azerothBackdrop = NBMurlocView()
    private let jellyDragonBackdrop = NBJellyDragonBackdropView()
    private let haloView = NBAntigravityHaloView()
    private let voiceTopBar = NBPassthroughStackView()
    private let voiceStageView = UIView()
    private let voiceBottomBar = UIStackView()
    private let modeChipButton = NBModeChipButton()
    private let previewLabel = UILabel()
    private let voiceClipboardBanner = NBClipboardBannerView()
    private let topDeleteButton = NBTopIconButton(symbol: "delete.left")
    private let dismissButton = NBTopIconButton(symbol: "chevron.down")
    private let mainVoiceStringRibbon = NBVoiceParticleRibbonView()
    private var ribbonTopBarConstraints: [NSLayoutConstraint] = []
    private var ribbonStageCenterConstraints: [NSLayoutConstraint] = []
    private var invitePromptCenterYConstraint: NSLayoutConstraint?

    private let invitePromptView = NBInvitePromptView()

    private let nextKeyboardButton = NBKeyButton(style: .regular)
    private let punctContainer = NBKeySurfaceView()
    private var punctButtons: [UIButton] = []
    private let spaceButton = NBKeyButton(style: .regular)
    private let editButton = NBKeyButton(style: .edit)
    private let returnButton = NBKeyButton(style: .primary)
    private var heightConstraint: NSLayoutConstraint?

    // 补充打字键盘（26 键中/英 + 中文九宫格 + 123 符号）
    private let typingKeyboardView = NBTypingKeyboardView()
    private var isTypingMode = false

    // 顶部轻结果气泡 + 记忆/使用习惯修改确认卡（仅记忆/习惯变动时浮现，且底栏 AI 键始终露在外面可继续按住互动）
    private let aiToastBubble = NBAIToastBubbleView()
    private let memoryProposalView = NBMemoryProposalView()
    private var pendingProposal: NBAILearningProposal?
    private var isMemoryProposalVisible: Bool { pendingProposal != nil }
    private var activeAIRequestId: UUID?

    private let impactMedium = UIImpactFeedbackGenerator(style: .medium)
    private let impactLight = UIImpactFeedbackGenerator(style: .light)
    private let impactSoft = UIImpactFeedbackGenerator(style: .soft)
    private let notifyHaptic = UINotificationFeedbackGenerator()

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        hasDictationKey = true
        setupUI()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: KeyboardViewController, _) in
            UIView.performWithoutAnimation {
                self.applySkin(self.config.activeSkin)
                self.view.layoutIfNeeded()
            }
        }
        // 首帧合成前即按当前配置与系统键盘窗口外观完成上妆，避免先闪出默认皮肤或浅色底。
        // 注意：不要根据 textDocumentProxy.keyboardAppearance 覆写 overrideUserInterfaceStyle——
        // 微信等宿主在切后台再切回前台后可能错报 keyboardAppearance = .dark，而系统键盘窗口与背板仍是 .light，
        // 强行覆写会导致明亮模式下浅色底板配白色字体。自然继承系统键盘窗口的 traitCollection 即可与背板始终一致。
        UIView.performWithoutAnimation {
            applySkin(config.activeSkin)
            view.layoutIfNeeded()
        }
        setupBridge()
        setupASR()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        bridge.setHostVisible(true)
        config = NBConfig.load()
        NBPersonalLexiconIndex.shared.reloadIfNeededAsync()
        typingKeyboardView.applyConfig(config)
        UIView.performWithoutAnimation {
            typingKeyboardView.setLayout(config.activeTypingLayout, notify: false)
            applySkin(config.activeSkin)
            applyHostInputContextIfNeeded()
            updateKeyboardHeight()
            if !isTypingMode {
                invitePromptView.resumePet()
            }
            updateModeLabel()
            updateReturnButtonState()
            view.layoutIfNeeded()
        }
        refreshClipboardBanners()
        if !hasFullAccess {
            setPreview("请开启允许完全访问", isMuted: true)
        } else if !isTypingMode {
            connectASRIfNeeded()
            bridge.warmUp()
        } else {
            typingKeyboardView.prewarmActiveEngine()
        }
        if phase == .idle {
            invitePromptView.showIdleInvite()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        clearAllGeneration &+= 1
        clearAllNextTick = nil
        clearAllFallbackWorkItem?.cancel()
        clearAllFallbackWorkItem = nil
        stopDeleteRepeat()
        armingWorkItem?.cancel()
        armingWorkItem = nil
        activeAIRequestId = nil
        aiToastBubble.dismiss(animated: false)
        feedbackResetWorkItem?.cancel()
        feedbackResetWorkItem = nil
        pendingFinalTaskId = nil
        preRollSamples.removeAll()
        haloView.fadeOutTrail()
        if phase == .listening || phase == .cancelling || phase == .arming {
            cancelListening(silent: true)
        } else {
            transition(to: .idle)
        }
        currentTaskId = nil
        deliveryID = nil
        destination = nil
        waitingForNetwork = false
        asr.stop()
        bridge.setHostVisible(false)
        voiceClipboardBanner.hideBanner(animated: false)
        typingKeyboardView.clipboardBanner.hideBanner(animated: false)
        haloView.stopAnimating()
        invitePromptView.stopBreathing()
        invitePromptView.suspendPet()
        typingKeyboardView.resetComposition()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        if let tick = clearAllNextTick {
            clearAllNextTick = nil
            clearAllFallbackWorkItem?.cancel()
            clearAllFallbackWorkItem = nil
            DispatchQueue.main.async(execute: tick)
            return
        }
        applyHostInputContextIfNeeded()
        updateReturnButtonState()
        refreshClipboardBanners()
        if isTypingMode {
            typingKeyboardView.updateEnglishContext(beforeInput: textDocumentProxy.documentContextBeforeInput)
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { [weak self] _ in
            self?.updateKeyboardHeight(forWidth: size.width)
        })
    }

    private func isLandscapeLayout(forWidth width: CGFloat? = nil) -> Bool {
        let w = width ?? view.bounds.width
        if w > 0 {
            return w > 500
        }
        return UIScreen.main.bounds.width > UIScreen.main.bounds.height
    }

    private func updateKeyboardHeight(forWidth width: CGFloat? = nil) {
        let landscape = isLandscapeLayout(forWidth: width)
        // 语音界面、26 键、九宫格三界面完全共用同一高度，切换时外框 0 像素跳动
        let preset = config.activeTypingHeightPreset
        heightConstraint?.constant = landscape ? preset.landscapeHeight : preset.portraitHeight
    }

    /// 宿主输入框上下文自适应：密码框、数字/验证码/电话框、网址/邮箱框自动切换至最合适的应急面板
    private func applyHostInputContextIfNeeded() {
        guard config.activeTypingAutoSwitchContext else { return }
        let kType = textDocumentProxy.keyboardType ?? .default
        let isSecure = textDocumentProxy.isSecureTextEntry ?? false
        let isNumeric: Bool
        switch kType {
        case .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad:
            isNumeric = true
        default:
            isNumeric = false
        }

        if isSecure || isNumeric {
            if !isTypingMode {
                setTypingMode(true)
            }
            typingKeyboardView.applyInputContext(
                keyboardType: kType,
                isSecure: isSecure,
                beforeInput: textDocumentProxy.documentContextBeforeInput
            )
        } else if isTypingMode {
            typingKeyboardView.applyInputContext(
                keyboardType: kType,
                isSecure: false,
                beforeInput: textDocumentProxy.documentContextBeforeInput
            )
        }
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        if phase == .idle {
            bridge.releaseAudio()
            asr.stop()
        }
        if !isTypingMode {
            NBRimeInputEngine.releaseMemoryIfIdle()
        }
    }

    deinit {
        bridge.teardown()
        asr.stop()
    }

    // MARK: - UI 搭建（旗舰级比例、呼吸感与精工键帽）

    private func setupUI() {
        view.backgroundColor = .clear

        let h = view.heightAnchor.constraint(equalToConstant: config.activeTypingHeightPreset.portraitHeight)
        h.priority = UILayoutPriority(999)
        h.isActive = true
        heightConstraint = h

        azerothBackdrop.translatesAutoresizingMaskIntoConstraints = false
        azerothBackdrop.isUserInteractionEnabled = false
        azerothBackdrop.fadesVerticalEdges = true
        azerothBackdrop.isHidden = true
        view.addSubview(azerothBackdrop)
        invitePromptView.fish = azerothBackdrop

        jellyDragonBackdrop.translatesAutoresizingMaskIntoConstraints = false
        jellyDragonBackdrop.isUserInteractionEnabled = false
        jellyDragonBackdrop.isHidden = true
        view.addSubview(jellyDragonBackdrop)

        haloView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(haloView)

        // 1. 极简顶栏：左键盘切换微胶囊（轻点切键盘 / 长按进设置）+ 中状态/剪贴板胶囊 + 右「删除 / 收起」
        let topBar = voiceTopBar
        topBar.axis = .horizontal
        topBar.alignment = .center
        topBar.spacing = 8
        topBar.translatesAutoresizingMaskIntoConstraints = false

        modeChipButton.translatesAutoresizingMaskIntoConstraints = false
        modeChipButton.onForgivingTap = { [weak self] in self?.tapSwitchToTypingKeyboard() }
        modeChipButton.accessibilityLabel = "切换打字键盘，长按打开设置"
        let chipLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPressOpenSettings(_:)))
        chipLongPress.minimumPressDuration = 0.45
        chipLongPress.cancelsTouchesInView = false
        modeChipButton.addGestureRecognizer(chipLongPress)
        modeChipButton.setContentHuggingPriority(.required, for: .horizontal)
        modeChipButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            modeChipButton.widthAnchor.constraint(equalToConstant: 44),
            modeChipButton.heightAnchor.constraint(equalToConstant: 52),
        ])

        previewLabel.font = .systemFont(ofSize: 14, weight: .medium)
        previewLabel.textColor = .secondaryLabel
        previewLabel.textAlignment = .center
        previewLabel.numberOfLines = 1
        previewLabel.lineBreakMode = .byTruncatingHead
        previewLabel.text = ""
        previewLabel.isUserInteractionEnabled = false
        previewLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(cancelPendingVoice)))
        previewLabel.translatesAutoresizingMaskIntoConstraints = false

        voiceClipboardBanner.translatesAutoresizingMaskIntoConstraints = false
        voiceClipboardBanner.onPaste = { [weak self] text in
            self?.pasteTextFromClipboardBanner(text)
        }
        voiceClipboardBanner.onDismiss = { [weak self] in
            self?.updateVoiceClipboardVisibility()
        }
        voiceClipboardBanner.onSwipeDown = { [weak self] in
            guard let self else { return }
            if self.config.activeSkin == .azeroth {
                self.azerothBackdrop.react(to: .swipeDown)
            }
            self.performPasteTextGesture(spell: .pasteText, endPoint: nil)
        }

        let topMiddleHost = NBPassthroughView()
        topMiddleHost.translatesAutoresizingMaskIntoConstraints = false
        topMiddleHost.addSubview(previewLabel)
        NSLayoutConstraint.activate([
            previewLabel.leadingAnchor.constraint(equalTo: topMiddleHost.leadingAnchor),
            previewLabel.trailingAnchor.constraint(equalTo: topMiddleHost.trailingAnchor),
            previewLabel.centerYAnchor.constraint(equalTo: topMiddleHost.centerYAnchor),
        ])

        topDeleteButton.addTarget(self, action: #selector(deleteDown), for: .touchDown)
        topDeleteButton.addTarget(self, action: #selector(deleteUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        topDeleteButton.accessibilityLabel = "删除"

        dismissButton.addTarget(self, action: #selector(tapDismissKeyboard), for: .touchUpInside)
        dismissButton.accessibilityLabel = "收起键盘"

        let topRightActions = UIStackView(arrangedSubviews: [topDeleteButton, dismissButton])
        topRightActions.axis = .horizontal
        topRightActions.alignment = .center
        topRightActions.spacing = 0
        topRightActions.setContentHuggingPriority(.required, for: .horizontal)
        topRightActions.setContentCompressionResistancePriority(.required, for: .horizontal)

        topBar.addArrangedSubview(modeChipButton)
        topBar.addArrangedSubview(topMiddleHost)
        topBar.addArrangedSubview(topRightActions)

        // 2. 中央纯净全画布触控区（放大且克制的呼吸引力邀请焦点）
        let voiceStage = voiceStageView
        voiceStage.translatesAutoresizingMaskIntoConstraints = false
        voiceStage.backgroundColor = .clear

        invitePromptView.translatesAutoresizingMaskIntoConstraints = false
        invitePromptView.isUserInteractionEnabled = false
        voiceStage.addSubview(invitePromptView)

        let touchControl = UIControl()
        touchControl.translatesAutoresizingMaskIntoConstraints = false
        // iOS 键盘扩展在系统合成层按像素 Alpha 做触摸命中检测：
        // 默认皮肤待机时光晕不绘制，若触控层完全透明（alpha == 0），除中央图标外其余区域会漏触。
        // 铺设肉眼不可见的 0.01 非零透明度承接层，保证整张面板任意位置 100% 命中触摸。
        touchControl.backgroundColor = UIColor(white: 0.5, alpha: 0.01)
        touchControl.addTarget(self, action: #selector(stageTouchDown(_:with:)), for: .touchDown)
        touchControl.addTarget(self, action: #selector(stageTouchDrag(_:with:)), for: [.touchDragInside, .touchDragOutside])
        touchControl.addTarget(self, action: #selector(stageTouchUp(_:with:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        voiceStage.addSubview(touchControl)

        // 3. 底栏精工四键功能坞（46pt 原生大拇指键帽高度 + 舒展留白与柔和圆角）：
        //    左 [，|。|？] · 中 [空格] · 中右 [✦ AI] (78pt) · 最右 [发送/换行] (76pt)
        let bottomBar = voiceBottomBar
        bottomBar.axis = .horizontal
        bottomBar.alignment = .fill
        bottomBar.spacing = 8
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        // Leave space for punctuation on 320 pt layouts that also require the globe.
        func keyWidth(_ key: UIView, preferred: CGFloat, minimum: CGFloat, priority: Float) {
            let width = key.widthAnchor.constraint(equalToConstant: preferred)
            width.priority = UILayoutPriority(rawValue: priority)
            NSLayoutConstraint.activate([width, key.widthAnchor.constraint(greaterThanOrEqualToConstant: minimum)])
        }

        // 老机型地球键（Face ID 机型自动隐藏）
        nextKeyboardButton.setImage(
            UIImage(systemName: "globe", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)),
            for: .normal
        )
        keyWidth(nextKeyboardButton, preferred: 40, minimum: 32, priority: 996)
        nextKeyboardButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)

        // 左侧：3 个标点符号胶囊（每个 37.5pt，总宽 ~114pt）
        let punctStack = UIStackView(arrangedSubviews: [
            makePunctKey("，"),
            makePunctDivider(),
            makePunctKey("。"),
            makePunctDivider(),
            makePunctKey("？")
        ])
        // Activate sibling constraints only after the stack owns all three buttons.
        if let first = punctButtons.first {
            NSLayoutConstraint.activate(punctButtons.dropFirst().map { $0.widthAnchor.constraint(equalTo: first.widthAnchor) })
        }
        punctStack.axis = .horizontal
        punctStack.alignment = .center
        punctStack.translatesAutoresizingMaskIntoConstraints = false
        punctContainer.translatesAutoresizingMaskIntoConstraints = false
        punctContainer.addSubview(punctStack)
        NSLayoutConstraint.activate([
            punctStack.topAnchor.constraint(equalTo: punctContainer.topAnchor),
            punctStack.bottomAnchor.constraint(equalTo: punctContainer.bottomAnchor),
            punctStack.leadingAnchor.constraint(equalTo: punctContainer.leadingAnchor),
            punctStack.trailingAnchor.constraint(equalTo: punctContainer.trailingAnchor)
        ])

        // 中央：宽裕弹性空格键
        spaceButton.setTitle("空格", for: .normal)
        spaceButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        spaceButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spaceButton.titleLabel?.font = .systemFont(ofSize: 14.5, weight: .regular)
        spaceButton.setTitleColor(.label, for: .normal)
        spaceButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spaceButton.addTarget(self, action: #selector(tapSpace), for: .touchUpInside)

        // 中右：「✦ AI」智能入口键（按住直接说话，更宽更稳的拇指热区）
        editButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        editButton.setImage(
            UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))?
                .withRenderingMode(.alwaysTemplate),
            for: .normal
        )
        editButton.setTitle(" AI", for: .normal)
        editButton.accessibilityLabel = "AI 助手，按住直接说话"
        keyWidth(editButton, preferred: 78, minimum: 60, priority: 998)
        editButton.addTarget(self, action: #selector(editTouchDown(_:with:)), for: .touchDown)
        editButton.addTarget(self, action: #selector(editTouchDrag(_:with:)), for: [.touchDragInside, .touchDragOutside])
        editButton.addTarget(self, action: #selector(editTouchUp(_:with:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        // 最右下角黄金终结位：宽裕舒适的发送/换行主按钮
        returnButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        keyWidth(returnButton, preferred: 76, minimum: 56, priority: 997)
        returnButton.addTarget(self, action: #selector(tapReturn), for: .touchUpInside)

        if needsInputModeSwitchKey {
            bottomBar.addArrangedSubview(nextKeyboardButton)
        }
        bottomBar.addArrangedSubview(punctContainer)
        bottomBar.addArrangedSubview(spaceButton)
        bottomBar.addArrangedSubview(editButton)
        bottomBar.addArrangedSubview(returnButton)

        view.addSubview(voiceStage)
        view.addSubview(topBar)
        view.addSubview(voiceClipboardBanner)
        mainVoiceStringRibbon.translatesAutoresizingMaskIntoConstraints = false
        mainVoiceStringRibbon.isHidden = true
        view.addSubview(mainVoiceStringRibbon)
        view.addSubview(bottomBar)

        typingKeyboardView.translatesAutoresizingMaskIntoConstraints = false
        typingKeyboardView.isHidden = true
        typingKeyboardView.delegate = self
        view.addSubview(typingKeyboardView)

        memoryProposalView.translatesAutoresizingMaskIntoConstraints = false
        memoryProposalView.isHidden = true
        memoryProposalView.alpha = 0
        configureAICallbacks()
        view.addSubview(memoryProposalView)

        aiToastBubble.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(aiToastBubble)

        NSLayoutConstraint.activate([
            typingKeyboardView.topAnchor.constraint(equalTo: view.topAnchor),
            typingKeyboardView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            typingKeyboardView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            typingKeyboardView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            // 记忆/习惯确认卡严格锚定在底栏上方，保证底栏「✦ AI」键永远可按住直接语音互动
            memoryProposalView.topAnchor.constraint(equalTo: view.topAnchor),
            memoryProposalView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),
            memoryProposalView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            memoryProposalView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            // 方案 A · 极光流雾：原地铺满顶栏（候选词区），高度 0 跳动
            aiToastBubble.topAnchor.constraint(equalTo: topBar.topAnchor),
            aiToastBubble.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            aiToastBubble.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            aiToastBubble.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            azerothBackdrop.topAnchor.constraint(equalTo: view.topAnchor),
            azerothBackdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            azerothBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            azerothBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            jellyDragonBackdrop.topAnchor.constraint(equalTo: view.topAnchor),
            jellyDragonBackdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            jellyDragonBackdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            jellyDragonBackdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            haloView.topAnchor.constraint(equalTo: view.topAnchor),
            haloView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            haloView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            haloView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            topBar.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            topBar.heightAnchor.constraint(equalToConstant: 54),

            // 剪贴板胶囊直接锚定在屏幕绝对水平正中，与 26 键 / 九宫格 100% 像素对齐不跳动
            voiceClipboardBanner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            voiceClipboardBanner.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            voiceClipboardBanner.heightAnchor.constraint(equalToConstant: 30),

            voiceStage.topAnchor.constraint(equalTo: view.topAnchor),
            voiceStage.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            voiceStage.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            invitePromptView.centerXAnchor.constraint(equalTo: voiceStage.centerXAnchor),

            touchControl.topAnchor.constraint(equalTo: voiceStage.topAnchor),
            touchControl.bottomAnchor.constraint(equalTo: voiceStage.bottomAnchor),
            touchControl.leadingAnchor.constraint(equalTo: voiceStage.leadingAnchor),
            touchControl.trailingAnchor.constraint(equalTo: voiceStage.trailingAnchor),

            bottomBar.topAnchor.constraint(equalTo: voiceStage.bottomAnchor),
            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
            bottomBar.heightAnchor.constraint(equalToConstant: 46)
        ])

        let promptCenterY = invitePromptView.centerYAnchor.constraint(equalTo: voiceStage.centerYAnchor, constant: 16)
        promptCenterY.isActive = true
        invitePromptCenterYConstraint = promptCenterY

        ribbonTopBarConstraints = [
            mainVoiceStringRibbon.topAnchor.constraint(equalTo: topBar.topAnchor),
            mainVoiceStringRibbon.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            mainVoiceStringRibbon.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            mainVoiceStringRibbon.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
        ]
        ribbonStageCenterConstraints = [
            mainVoiceStringRibbon.centerYAnchor.constraint(equalTo: voiceStage.centerYAnchor, constant: 12),
            mainVoiceStringRibbon.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            mainVoiceStringRibbon.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            mainVoiceStringRibbon.heightAnchor.constraint(equalToConstant: 66),
        ]
        updateRibbonLayout(for: config.activeDefaultSkinStyle.staffPosition)

        bridge.attach(to: view)
    }

    private func makePunctKey(_ punct: String) -> UIButton {
        let btn = UIButton(type: .system)
        btn.setTitle(punct, for: .normal)
        btn.setTitleColor(.label, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 18, weight: .medium)
        let preferred = btn.widthAnchor.constraint(equalToConstant: 38.5)
        preferred.priority = .defaultHigh
        preferred.isActive = true
        btn.widthAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 46).isActive = true
        btn.addAction(UIAction { [weak self] _ in
            self?.textDocumentProxy.insertText(punct)
            self?.updateReturnButtonState()
            if self?.config.haptics == true { self?.impactSoft.impactOccurred() }
        }, for: .touchUpInside)
        punctButtons.append(btn)
        return btn
    }

    private func updateRibbonLayout(for position: NBVoiceStaffPosition) {
        NSLayoutConstraint.deactivate(ribbonTopBarConstraints)
        NSLayoutConstraint.deactivate(ribbonStageCenterConstraints)
        switch position {
        case .topBar:
            NSLayoutConstraint.activate(ribbonTopBarConstraints)
        case .stageCenter:
            NSLayoutConstraint.activate(ribbonStageCenterConstraints)
        }
    }

    private func applySkin(_ skin: NBKeyboardSkin) {
        let defaultStyle = config.activeDefaultSkinStyle
        azerothBackdrop.isHidden = isTypingMode || (skin != .azeroth)
        jellyDragonBackdrop.isHidden = isTypingMode || (skin != .jellyDragon)
        jellyDragonBackdrop.setNeedsDisplay()
        haloView.skin = skin
        haloView.defaultStyle = defaultStyle
        mainVoiceStringRibbon.skinStyle = defaultStyle
        typingKeyboardView.applyVoiceSkinStyle(defaultStyle)
        updateRibbonLayout(for: defaultStyle.staffPosition)
        invitePromptView.setSkin(skin)
        invitePromptView.setPalette(defaultStyle.palette)
        modeChipButton.skin = skin
        voiceClipboardBanner.skin = skin
        voiceClipboardBanner.iconOnly = (skin == .default)
        voiceClipboardBanner.showsSwipeDownHint = (config.action(for: .swipeDown) == .pasteText)
        typingKeyboardView.skin = skin
        memoryProposalView.skin = skin
        aiToastBubble.skin = skin
        topDeleteButton.skin = skin
        dismissButton.skin = skin
        punctContainer.skin = skin
        punctDividers.forEach { $0.alpha = skin == .azeroth ? 0 : 1 }
        for button in punctButtons {
            RoseKeys.dress(button, skin)
            if skin == .azeroth { FishKeys.dress(button, image: FishKeys.finish(traitCollection).punctuation) }
            // 中文全角逗号/句号自带右侧留白，默认皮肤也做轻微视觉居中修正
            let lower = button.currentTitle == "，" || button.currentTitle == "。"
            if skin == .jellyDragon || (skin == .azeroth && lower) {
                button.titleLabel?.transform = CGAffineTransform(translationX: 4.3, y: lower ? -4 : 0)
            } else if skin == .default && lower {
                let yShift: CGFloat = (button.currentTitle == "。") ? -2.6 : -1.4
                button.titleLabel?.transform = CGAffineTransform(translationX: 3.2, y: yShift)
            } else {
                button.titleLabel?.transform = .identity
            }
        }
        nextKeyboardButton.skin = skin
        spaceButton.skin = skin
        editButton.skin = skin
        returnButton.skin = skin

        switch skin {
        case .azeroth:
            spaceButton.setImage(nil, for: .normal)
            spaceButton.setTitle("空格", for: .normal)
            editButton.setImage(
                UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))?
                    .withRenderingMode(.alwaysTemplate),
                for: .normal
            )
            editButton.setTitle(" AI", for: .normal)
            previewLabel.textColor = FishKeys.ink
        case .jellyDragon:
            spaceButton.setImage(nil, for: .normal)
            spaceButton.setTitle("空格", for: .normal)
            spaceButton.setTitleColor(RoseKeys.berry, for: .normal)
            editButton.setImage(
                UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))?
                    .withRenderingMode(.alwaysTemplate),
                for: .normal
            )
            editButton.setTitle(" AI", for: .normal)
            previewLabel.textColor = RoseKeys.ink
        case .default:
            for btn in punctButtons { btn.setTitleColor(DefaultKeys.ink, for: .normal) }
            // 默认输入界面：空格保持极简图标，AI 键以「✦ AI」微光标识突出核心 AI 入口
            spaceButton.setTitle(nil, for: .normal)
            spaceButton.setImage(
                UIImage(systemName: "space", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular))?
                    .withRenderingMode(.alwaysTemplate),
                for: .normal
            )
            spaceButton.accessibilityLabel = "空格"
            editButton.setTitle(" AI", for: .normal)
            editButton.setImage(
                UIImage(systemName: "sparkles", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold))?
                    .withRenderingMode(.alwaysTemplate),
                for: .normal
            )
            editButton.accessibilityLabel = "AI 助手，轻点打开面板，按住说话"
            previewLabel.textColor = DefaultKeys.mutedInk
        }
        updateReturnButtonState()
    }

    private var punctDividers: [UIView] = []

    private func makePunctDivider() -> UIView {
        let d = UIView()
        d.translatesAutoresizingMaskIntoConstraints = false
        d.backgroundColor = UIColor { t in
            t.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 0, alpha: 0.08)
        }
        NSLayoutConstraint.activate([
            d.widthAnchor.constraint(equalToConstant: 0.5),
            d.heightAnchor.constraint(equalToConstant: 14)
        ])
        punctDividers.append(d)
        return d
    }

    private func updateModeLabel() {
        modeChipButton.configureIconOnly(symbol: "keyboard")
    }

    @objc private func tapSwitchToTypingKeyboard() {
        if config.haptics { impactLight.impactOccurred() }
        setTypingMode(true)
    }

    @objc private func handleLongPressOpenSettings(_ gr: UILongPressGestureRecognizer) {
        guard gr.state == .began else { return }
        modeChipButton.suppressNextTap()
        if config.haptics { impactMedium.impactOccurred() }
        openHostApp(path: "settings")
    }

    private func setTypingMode(_ typing: Bool) {
        guard isTypingMode != typing else { return }
        isTypingMode = typing

        if typing {
            if isMemoryProposalVisible { hideMemoryProposal(animated: false) }
            aiToastBubble.dismiss(animated: false)
            if phase == .listening || phase == .cancelling || phase == .arming {
                cancelListening(silent: true)
            }
            // 打字模式下暂停并释放宠物动画帧，给拼音词库腾出键盘扩展内存空间，同时断开空闲 ASR 长连接省电
            haloView.stopAnimating()
            invitePromptView.stopBreathing()
            invitePromptView.suspendPet()
            if phase == .idle {
                bridge.releaseAudio()
                asr.stop()
            }
            typingKeyboardView.applyConfig(config)
            typingKeyboardView.setLayout(config.activeTypingLayout, notify: false)
            typingKeyboardView.prewarmActiveEngine()
            typingKeyboardView.updateEnglishContext(beforeInput: textDocumentProxy.documentContextBeforeInput)
        } else {
            typingKeyboardView.resetComposition()
            invitePromptView.resumePet()
            if phase == .idle {
                invitePromptView.showIdleInvite()
                if hasFullAccess {
                    connectASRIfNeeded()
                    bridge.warmUp()
                }
            }
        }

        voiceTopBar.isHidden = typing
        if typing {
            mainVoiceStringRibbon.setMode(.hidden)
            voiceTopBar.alpha = 1
        }
        voiceStageView.isHidden = typing
        voiceBottomBar.isHidden = typing
        haloView.isHidden = typing
        azerothBackdrop.isHidden = typing || (config.activeSkin != .azeroth)
        jellyDragonBackdrop.isHidden = typing || (config.activeSkin != .jellyDragon)
        typingKeyboardView.isHidden = !typing

        updateKeyboardHeight()
        updateModeLabel()
        updateReturnButtonState()
        refreshClipboardBanners()
    }

    private func refreshClipboardBanners() {
        let isSecure = textDocumentProxy.isSecureTextEntry ?? false
        let allowClipboard = hasFullAccess && !isSecure && config.activeTypingClipboardPrompt
        voiceClipboardBanner.showsSwipeDownHint = (config.action(for: .swipeDown) == .pasteText)
        voiceClipboardBanner.checkForNewClipboard(hasFullAccess: allowClipboard)
        typingKeyboardView.refreshClipboard(hasFullAccess: allowClipboard)
        updateVoiceClipboardVisibility()
    }

    private func updateVoiceClipboardVisibility() {
        let hasPreview = !(previewLabel.text ?? "").isEmpty
        let shouldShow = !isTypingMode && !isMemoryProposalVisible && !aiToastBubble.isShowing && phase == .idle && feedbackResetWorkItem == nil && !hasPreview && voiceClipboardBanner.isShowingPrompt
        voiceClipboardBanner.alpha = shouldShow ? 1 : 0
        voiceClipboardBanner.isUserInteractionEnabled = shouldShow
        invitePromptView.setIdleTitleSuppressed(false)
    }

    private func pasteTextFromClipboardBanner(_ text: String) {
        guard !text.isEmpty else { return }
        textDocumentProxy.insertText(text)
        pushUndo(.removeInserted(text))
        voiceClipboardBanner.markCurrentClipboardConsumed()
        typingKeyboardView.clipboardBanner.markCurrentClipboardConsumed()
        updateReturnButtonState()
        updateVoiceClipboardVisibility()
        if config.haptics { impactLight.impactOccurred() }
    }

    /// 从键盘扩展安全唤起主 App（例如 nbime://settings），兼容 iOS 18+ 与 APPLICATION_EXTENSION_API_ONLY
    private func openHostApp(path: String) {
        guard let url = URL(string: "nbime://\(path)") else { return }
        // iOS 18+ 起旧的 openURL: 已被静默废弃，须走现代 openURL:options:completionHandler:
        let modernSelector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if let app = current as? UIApplication, app.responds(to: modernSelector) {
                typealias OpenFunc = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, ((Bool) -> Void)?) -> Void
                let imp = app.method(for: modernSelector)
                let fn = unsafeBitCast(imp, to: OpenFunc.self)
                fn(app, modernSelector, url as NSURL, NSDictionary(), nil)
                return
            }
            responder = current.next
        }
        extensionContext?.open(url, completionHandler: nil)
    }

    private func normalizedTouchFocus(from event: UIEvent?) -> CGPoint {
        guard let pt = event?.allTouches?.first?.location(in: view),
              view.bounds.width > 0, view.bounds.height > 0 else {
            return NBAntigravityHalo.defaultFocus
        }
        return CGPoint(
            x: min(0.95, max(0.05, pt.x / view.bounds.width)),
            y: min(0.92, max(0.10, pt.y / view.bounds.height))
        )
    }

    private func buttonNormalizedCenter(_ button: UIView) -> CGPoint {
        guard view.bounds.width > 0, view.bounds.height > 0 else { return NBAntigravityHalo.defaultFocus }
        let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: view)
        return CGPoint(
            x: min(0.92, max(0.08, center.x / view.bounds.width)),
            y: min(0.88, max(0.16, center.y / view.bounds.height))
        )
    }

    // MARK: - 全框正文读取与安全整框替换

    private func readFullInputText() -> String {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        return before + after
    }

    /// 工业级全框清空并可选插入新正文（事件驱动 + 轻量批次 + 超时兜底）：
    /// - 每批轻量节流（<= 24 字），不堵死 SwiftUI TextEditor / 微信等重型宿主的 XPC 队列；
    /// - 依赖系统 textDidChange 回调立刻推进下一批，并用 65ms 超时定时器兜底；
    /// - 兼容长文本滑动窗口截断、多行换行符边界及光标位于文首/文中的情况。
    private func replaceAllInputText(with newText: String) {
        clearAllGeneration &+= 1
        clearAllNextTick = nil
        clearAllFallbackWorkItem?.cancel()
        clearAllFallbackWorkItem = nil
        let generation = clearAllGeneration
        clearAllInputText(
            generation: generation,
            remainingRounds: 180,
            consecutiveAfterStalls: 0,
            lastAfterSnapshot: nil,
            stagnantRounds: 0,
            lastContextSnapshot: nil
        ) { [weak self] in
            guard let self, self.clearAllGeneration == generation else { return }
            self.clearAllNextTick = nil
            self.clearAllFallbackWorkItem?.cancel()
            self.clearAllFallbackWorkItem = nil
            if !newText.isEmpty {
                self.textDocumentProxy.insertText(newText)
            }
            self.updateReturnButtonState()
        }
    }

    private func scheduleNextClearStep(generation: Int, delay: TimeInterval, action: @escaping () -> Void) {
        clearAllFallbackWorkItem?.cancel()
        let wrapped: () -> Void = { [weak self] in
            guard let self, self.clearAllGeneration == generation else { return }
            self.clearAllNextTick = nil
            self.clearAllFallbackWorkItem?.cancel()
            self.clearAllFallbackWorkItem = nil
            action()
        }
        clearAllNextTick = wrapped
        let work = DispatchWorkItem(block: wrapped)
        clearAllFallbackWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func clearAllInputText(
        generation: Int,
        remainingRounds: Int,
        consecutiveAfterStalls: Int,
        lastAfterSnapshot: String?,
        stagnantRounds: Int,
        lastContextSnapshot: String?,
        completion: @escaping () -> Void
    ) {
        guard clearAllGeneration == generation else { return }

        // 0. 若存在选区，先单次删掉选区
        if let selected = textDocumentProxy.selectedText, !selected.isEmpty {
            textDocumentProxy.deleteBackward()
            if remainingRounds > 0 {
                scheduleNextClearStep(generation: generation, delay: 0.065) { [weak self] in
                    self?.clearAllInputText(
                        generation: generation,
                        remainingRounds: remainingRounds - 1,
                        consecutiveAfterStalls: 0,
                        lastAfterSnapshot: nil,
                        stagnantRounds: 0,
                        lastContextSnapshot: nil,
                        completion: completion
                    )
                }
                return
            }
        }

        // 1. 光标后方有文字时先逐步移向末尾（每步 <= 120 UTF-16，允许最多 6 次停滞等待宿主回包）
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        if !after.isEmpty && consecutiveAfterStalls < 6 {
            let offset = min(after.utf16.count, 120)
            if offset > 0 {
                textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
            }
            let nextAfterStalls = (after == lastAfterSnapshot) ? (consecutiveAfterStalls + 1) : 0
            if remainingRounds > 0 {
                scheduleNextClearStep(generation: generation, delay: 0.065) { [weak self] in
                    self?.clearAllInputText(
                        generation: generation,
                        remainingRounds: remainingRounds - 1,
                        consecutiveAfterStalls: nextAfterStalls,
                        lastAfterSnapshot: after,
                        stagnantRounds: stagnantRounds,
                        lastContextSnapshot: lastContextSnapshot,
                        completion: completion
                    )
                }
                return
            }
        }

        // 2. 分批删除光标前文本：每批 <= 24 字，防止一次性灌爆 SwiftUI TextEditor / 微信的 XPC 队列
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let maxBatch = 24
        let currentSnapshot = "\(before.count)|\(after.count)|\(textDocumentProxy.hasText)|\(before.suffix(12))"
        let canJudgeStagnation = before.count < maxBatch
        let nextStagnantRounds: Int
        if canJudgeStagnation && currentSnapshot == lastContextSnapshot {
            nextStagnantRounds = stagnantRounds + 1
        } else {
            nextStagnantRounds = 0
        }

        if !before.isEmpty {
            let count = min(before.count, maxBatch)
            for _ in 0..<count {
                textDocumentProxy.deleteBackward()
            }
        } else if textDocumentProxy.hasText {
            // 光标停在换行边界且 before 短暂为空：小步删穿换行符并等待窗口刷新
            for _ in 0..<8 {
                guard textDocumentProxy.hasText else { break }
                textDocumentProxy.deleteBackward()
            }
        }

        // 3. 等待 textDidChange 立即驱动下一批（或 65ms 超时兜底）
        if remainingRounds > 0 && nextStagnantRounds < 6 {
            scheduleNextClearStep(generation: generation, delay: 0.065) { [weak self] in
                guard let self, self.clearAllGeneration == generation else { return }
                let stillHasText = self.textDocumentProxy.hasText
                    || !(self.textDocumentProxy.documentContextBeforeInput ?? "").isEmpty
                    || !(self.textDocumentProxy.documentContextAfterInput ?? "").isEmpty
                    || !(self.textDocumentProxy.selectedText ?? "").isEmpty
                if stillHasText {
                    self.clearAllInputText(
                        generation: generation,
                        remainingRounds: remainingRounds - 1,
                        consecutiveAfterStalls: consecutiveAfterStalls,
                        lastAfterSnapshot: lastAfterSnapshot,
                        stagnantRounds: nextStagnantRounds,
                        lastContextSnapshot: currentSnapshot,
                        completion: completion
                    )
                } else {
                    completion()
                }
            }
        } else {
            completion()
        }
    }

    // MARK: - 极简「按住 AI」交互（直接输出内容 + 轻气泡；仅记忆/习惯变动浮现确认卡，且全程可按底栏 AI 键语音互动）

    private var aiToastActionPath = "ai-settings"

    private func configureAICallbacks() {
        memoryProposalView.onConfirm = { [weak self] proposal in
            self?.applyLearningProposal(proposal)
        }
        memoryProposalView.onDismiss = { [weak self] in
            guard let self else { return }
            if self.config.haptics { self.impactSoft.impactOccurred() }
            self.hideMemoryProposal(animated: true)
        }
        aiToastBubble.onTapAction = { [weak self] in
            guard let self else { return }
            self.openHostApp(path: self.aiToastActionPath)
        }
        aiToastBubble.onVisibilityChange = { [weak self] showing in
            guard let self else { return }
            self.updateVoiceClipboardVisibility()
            let shouldHideTopBar = showing || self.isMemoryProposalVisible
            self.voiceTopBar.isUserInteractionEnabled = !shouldHideTopBar
            if self.phase == .idle || self.phase == .arming || self.phase == .gesturing {
                UIView.animate(withDuration: 0.20, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                    self.voiceTopBar.alpha = shouldHideTopBar ? 0 : 1
                }
            }
        }
    }

    private func showMemoryProposal(_ proposal: NBAILearningProposal, textFixNote: String? = nil) {
        aiToastBubble.dismiss(animated: false)
        pendingProposal = proposal
        memoryProposalView.skin = config.activeSkin
        memoryProposalView.present(proposal, textFixNote: textFixNote)
        voiceTopBar.alpha = 0
        voiceTopBar.isUserInteractionEnabled = false
        voiceStageView.alpha = 0
        updateVoiceClipboardVisibility()
        guard memoryProposalView.isHidden else { return }
        memoryProposalView.isHidden = false
        memoryProposalView.alpha = 0
        memoryProposalView.transform = CGAffineTransform(translationX: 0, y: 10).scaledBy(x: 0.985, y: 0.985)
        UIView.animate(withDuration: 0.20, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0.25, options: [.curveEaseOut, .allowUserInteraction]) {
            self.memoryProposalView.alpha = 1
            self.memoryProposalView.transform = .identity
        }
    }

    private func hideMemoryProposal(animated: Bool) {
        pendingProposal = nil
        memoryProposalView.setVoiceStatus(nil)
        let hideTopBar = aiToastBubble.isShowing
        voiceTopBar.alpha = hideTopBar ? 0 : 1
        voiceTopBar.isUserInteractionEnabled = !hideTopBar
        voiceStageView.alpha = 1
        updateVoiceClipboardVisibility()
        guard !memoryProposalView.isHidden else { return }
        if animated {
            UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseIn]) {
                self.memoryProposalView.alpha = 0
                self.memoryProposalView.transform = CGAffineTransform(translationX: 0, y: 8)
            } completion: { _ in
                if self.pendingProposal == nil {
                    self.memoryProposalView.isHidden = true
                    self.memoryProposalView.transform = .identity
                }
            }
        } else {
            memoryProposalView.alpha = 0
            memoryProposalView.isHidden = true
            memoryProposalView.transform = .identity
        }
    }

    private func applyLearningProposal(_ proposal: NBAILearningProposal) {
        switch proposal {
        case .rule(let draft, _):
            let saved = NBSceneRuleStore.upsert(draft: draft)
            if config.haptics { notifyHaptic.notificationOccurred(.success) }
            hideMemoryProposal(animated: true)
            aiToastBubble.show(message: "已记住「\(saved.name)」· 今后听写自动生效", duration: 3.4)

        case .memory(let entry, _, let hotwords):
            NBMemoryStore.appendEntry(entry)
            if !hotwords.isEmpty {
                NBHotwordsStore.addIfMissing(hotwords)
            }
            if config.haptics { notifyHaptic.notificationOccurred(.success) }
            hideMemoryProposal(animated: true)
            aiToastBubble.show(message: "已沉淀至个人记忆", duration: 3.0)

        case .deleteRule(let ruleName, _):
            let removed = NBSceneRuleStore.delete(named: ruleName)
            if config.haptics { impactLight.impactOccurred() }
            hideMemoryProposal(animated: true)
            let msg = removed != nil ? "已删除规则「\(removed!.name)」" : "未找到规则「\(ruleName)」"
            aiToastBubble.show(message: msg, duration: 3.0)

        case .confirmPending:
            if let existing = pendingProposal {
                applyLearningProposal(existing)
            }

        case .dismissPending:
            hideMemoryProposal(animated: true)
            aiToastBubble.show(message: "已忽略", duration: 2.0)
        }
    }

    @objc private func editTouchDown(_ sender: UIButton, with event: UIEvent?) {
        guard phase == .idle else { return }
        guard hasFullAccess else {
            setPreview("请开启允许完全访问", isMuted: true)
            return
        }

        aiToastBubble.dismiss(animated: false)
        let snapshot = readFullInputText().trimmingCharacters(in: .whitespacesAndNewlines)
        editTouchDownAt = Date()
        editTouchStartPoint = event?.allTouches?.first?.location(in: view)
            ?? sender.convert(CGPoint(x: sender.bounds.midX, y: sender.bounds.midY), to: view)

        preRollSamples.removeAll()
        maxLevelInSession = 0
        agc.reset()
        tail.reset()

        recordingIntent = .aiCommand(snapshot: snapshot)
        mainVoiceStringRibbon.isAITone = true
        if !isMemoryProposalVisible {
            haloView.isEditingTone = true
            haloView.touchFocus = buttonNormalizedCenter(editButton)
            haloView.startAnimating()
        }

        // 0ms 立即进入 AI 收音（无论输入框是否为空、无论是否在记忆确认卡界面，都可直接按住说）
        bridge.startCapture()
        promoteArmingToListening()
    }

    @objc private func editTouchDrag(_ sender: UIButton, with event: UIEvent?) {
        guard case .aiCommand = recordingIntent,
              phase == .listening || phase == .cancelling,
              let pt = event?.allTouches?.first?.location(in: view) else { return }

        if !isMemoryProposalVisible {
            haloView.touchFocus = normalizedTouchFocus(from: event)
        }
        let dy = editTouchStartPoint.y - pt.y
        if dy > 52 && phase != .cancelling {
            if config.haptics { impactLight.impactOccurred() }
            transition(to: .cancelling)
        } else if dy <= 40 && phase == .cancelling {
            transition(to: .listening)
        }
    }

    @objc private func editTouchUp(_ sender: UIButton, with event: UIEvent?) {
        let held = editTouchDownAt.map { Date().timeIntervalSince($0) } ?? 0
        editTouchDownAt = nil

        guard case .aiCommand = recordingIntent else { return }

        if phase == .cancelling {
            cancelListening(silent: false)
            return
        }

        if phase == .listening {
            if held < 0.18 {
                cancelListening(silent: true)
                let tip = isMemoryProposalVisible
                    ? "按住「✦ AI」说「记住」「不用」或调整规则"
                    : "按住「✦ AI」直接说话（问答输出、改写、记习惯）"
                aiToastBubble.show(message: tip, duration: 2.6)
            } else {
                finishListening()
            }
        }
    }

    // MARK: - 快捷操作与安全撤销栈

    @objc private func tapDismissKeyboard() {
        if config.haptics { impactSoft.impactOccurred() }
        dismissKeyboard()
    }

    @objc private func tapSpace() {
        textDocumentProxy.insertText(" ")
        updateReturnButtonState()
        if config.haptics { impactSoft.impactOccurred() }
    }

    @objc private func cyclePolishMode() {
        if config.polishClean == .off && config.polishFormat == .off {
            config.polishClean = .strong
            config.polishFormat = .mid
            config.polishProvider = .flash
        } else if config.polishProvider == .flash {
            config.polishProvider = .local
        } else {
            config.polishClean = .off
            config.polishFormat = .off
        }
        config.save()
        updateModeLabel()
        if config.haptics { impactSoft.impactOccurred() }
    }

    private func pushUndo(_ action: UndoAction) {
        undoStack.append(action)
        if undoStack.count > 20 { undoStack.removeFirst() }
    }

    private func spellKind(for gesture: NBGestureKind) -> NBAntigravityHaloView.SpellKind {
        switch gesture {
        case .swipeLeft: return .deleteAll
        case .swipeRight: return .undo
        case .swipeUp: return .send
        case .swipeDown: return .pasteText
        case .mirrorL: return .newline
        case .forwardL: return .forwardL
        case .circle: return .circle
        case .triangleUp: return .triangleUp
        case .triangleDown: return .triangleDown
        }
    }

    private func triggerFizzle(at pt: CGPoint? = nil) {
        let origin: CGPoint
        if let pt, view.bounds.width > 0, view.bounds.height > 0 {
            origin = CGPoint(
                x: min(0.86, max(0.14, pt.x / view.bounds.width)),
                y: min(0.76, max(0.24, pt.y / view.bounds.height))
            )
        } else {
            origin = CGPoint(x: 0.5, y: 0.5)
        }
        if config.haptics { notifyHaptic.notificationOccurred(.warning) }
        haloView.triggerSpell(.fizzle, at: origin)
    }

    private func executeGesture(_ gesture: NBGestureKind, endPoint: CGPoint?) {
        // React to the recognized path independently of the user-configurable action.
        if config.activeSkin == .azeroth && gesture.isDirectional {
            azerothBackdrop.react(to: gesture)
        }
        let action = config.action(for: gesture)
        let spell = spellKind(for: gesture)
        switch action {
        case .deleteAll: performDeleteAll(spell: spell, endPoint: endPoint)
        case .undo: performUndo(spell: spell, endPoint: endPoint)
        case .newline: performNewlineGesture(spell: spell, endPoint: endPoint)
        case .send: performSendGesture(spell: spell, endPoint: endPoint)
        case .pasteText: performPasteTextGesture(spell: spell, endPoint: endPoint)
        case .copyAll: performCopyAllGesture(spell: spell, endPoint: endPoint)
        case .cutAll: performCutAllGesture(spell: spell, endPoint: endPoint)
        case .replaceWithClipboard: performReplaceWithClipboardGesture(spell: spell, endPoint: endPoint)
        case .cursorToStart: performMoveCursorToEdge(toEnd: false, spell: spell)
        case .cursorToEnd: performMoveCursorToEdge(toEnd: true, spell: spell)
        case .insertTimestamp: performInsertTimestampGesture(spell: spell)
        case .customText: performCustomTextGesture(for: gesture, spell: spell, endPoint: endPoint)
        case .pasteImage: performCirclePasteImageGesture(spell: spell, endPoint: endPoint)
        case .switchEngine:
            cyclePolishMode()
            haloView.triggerSpell(spell)
        case .dismissKeyboard:
            haloView.triggerSpell(spell)
            tapDismissKeyboard()
        case .none:
            triggerFizzle(at: endPoint)
        }
    }

    private func commitPendingEditIfNeeded() {
        guard let item = pendingConfirmedEdit else { return }
        pendingConfirmedEdit = nil
        NBLearningStore.recordConfirmedEdit(
            before: item.before,
            instruction: item.instruction,
            after: item.after
        )
    }

    private func performSendGesture(spell: NBAntigravityHaloView.SpellKind, endPoint: CGPoint?) {
        let hasContent = textDocumentProxy.hasText || !readFullInputText().isEmpty
        guard isSubmitReturnKey, hasContent else {
            triggerFizzle(at: endPoint)
            return
        }
        commitPendingEditIfNeeded()
        textDocumentProxy.insertText("\n")
        undoStack.removeAll()
        if config.haptics { impactMedium.impactOccurred() }
        haloView.triggerSpell(spell)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.updateReturnButtonState()
        }
    }

    private func performPasteTextGesture(spell: NBAntigravityHaloView.SpellKind, endPoint: CGPoint?) {
        guard hasFullAccess, let text = UIPasteboard.general.string, !text.isEmpty else {
            triggerFizzle(at: endPoint)
            return
        }
        textDocumentProxy.insertText(text)
        pushUndo(.removeInserted(text))
        voiceClipboardBanner.markCurrentClipboardConsumed()
        typingKeyboardView.clipboardBanner.markCurrentClipboardConsumed()
        updateReturnButtonState()
        updateVoiceClipboardVisibility()
        if config.haptics { impactLight.impactOccurred() }
        haloView.triggerSpell(spell)
    }

    private func performCopyAllGesture(spell: NBAntigravityHaloView.SpellKind, endPoint: CGPoint?) {
        guard hasFullAccess else {
            triggerFizzle(at: endPoint)
            return
        }
        let fullText = readFullInputText()
        guard !fullText.isEmpty else {
            triggerFizzle(at: endPoint)
            return
        }
        UIPasteboard.general.string = fullText
        voiceClipboardBanner.markCurrentClipboardConsumed()
        typingKeyboardView.clipboardBanner.markCurrentClipboardConsumed()
        updateVoiceClipboardVisibility()
        if config.haptics { impactLight.impactOccurred() }
        haloView.triggerSpell(spell)
    }

    private func performCutAllGesture(spell: NBAntigravityHaloView.SpellKind, endPoint: CGPoint?) {
        guard hasFullAccess else {
            triggerFizzle(at: endPoint)
            return
        }
        let fullText = readFullInputText()
        guard !fullText.isEmpty || textDocumentProxy.hasText else {
            triggerFizzle(at: endPoint)
            return
        }
        if !fullText.isEmpty {
            UIPasteboard.general.string = fullText
            pushUndo(.restoreDeleted(fullText))
        }
        replaceAllInputText(with: "")
        voiceClipboardBanner.markCurrentClipboardConsumed()
        typingKeyboardView.clipboardBanner.markCurrentClipboardConsumed()
        updateVoiceClipboardVisibility()
        if config.haptics { impactMedium.impactOccurred() }
        haloView.triggerSpell(spell)
    }

    private func performReplaceWithClipboardGesture(spell: NBAntigravityHaloView.SpellKind, endPoint: CGPoint?) {
        guard hasFullAccess, let clip = UIPasteboard.general.string, !clip.isEmpty else {
            triggerFizzle(at: endPoint)
            return
        }
        let previous = readFullInputText()
        replaceAllInputText(with: clip)
        if !previous.isEmpty {
            pushUndo(.replaceAll(previous: previous, current: clip))
        } else {
            pushUndo(.removeInserted(clip))
        }
        voiceClipboardBanner.markCurrentClipboardConsumed()
        typingKeyboardView.clipboardBanner.markCurrentClipboardConsumed()
        updateVoiceClipboardVisibility()
        if config.haptics { impactMedium.impactOccurred() }
        haloView.triggerSpell(spell)
    }

    private func performMoveCursorToEdge(toEnd: Bool, spell: NBAntigravityHaloView.SpellKind) {
        func step(remaining: Int) {
            guard remaining > 0 else { return }
            let text = toEnd
                ? (textDocumentProxy.documentContextAfterInput ?? "")
                : (textDocumentProxy.documentContextBeforeInput ?? "")
            guard !text.isEmpty else { return }
            let count = min(text.utf16.count, 160)
            textDocumentProxy.adjustTextPosition(byCharacterOffset: toEnd ? count : -count)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                self?.performMoveCursorStep(toEnd: toEnd, remaining: remaining - 1)
            }
        }
        step(remaining: 20)
        if config.haptics { impactSoft.impactOccurred() }
        haloView.triggerSpell(spell)
    }

    private func performMoveCursorStep(toEnd: Bool, remaining: Int) {
        guard remaining > 0 else { return }
        let text = toEnd
            ? (textDocumentProxy.documentContextAfterInput ?? "")
            : (textDocumentProxy.documentContextBeforeInput ?? "")
        guard !text.isEmpty else { return }
        let count = min(text.utf16.count, 160)
        textDocumentProxy.adjustTextPosition(byCharacterOffset: toEnd ? count : -count)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            self?.performMoveCursorStep(toEnd: toEnd, remaining: remaining - 1)
        }
    }

    private func performInsertTimestampGesture(spell: NBAntigravityHaloView.SpellKind) {
        let df = DateFormatter()
        df.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        df.dateFormat = "yyyy-MM-dd HH:mm"
        let stamp = df.string(from: Date())
        textDocumentProxy.insertText(stamp)
        pushUndo(.removeInserted(stamp))
        updateReturnButtonState()
        if config.haptics { impactSoft.impactOccurred() }
        haloView.triggerSpell(spell)
    }

    private func performCustomTextGesture(for gesture: NBGestureKind, spell: NBAntigravityHaloView.SpellKind, endPoint: CGPoint?) {
        let text = config.customText(for: gesture)
        guard !text.isEmpty else {
            triggerFizzle(at: endPoint)
            flashCanvasFeedback("请在设置中填写自定义文字", icon: nil)
            return
        }
        textDocumentProxy.insertText(text)
        pushUndo(.removeInserted(text))
        updateReturnButtonState()
        if config.haptics { impactLight.impactOccurred() }
        haloView.triggerSpell(spell)
    }

    private func performCirclePasteImageGesture(spell: NBAntigravityHaloView.SpellKind, endPoint: CGPoint?) {
        guard hasFullAccess, UIPasteboard.general.hasImages else {
            triggerFizzle(at: endPoint)
            return
        }
        if config.haptics { impactMedium.impactOccurred() }
        haloView.triggerSpell(spell)
        setPreview("剪贴板图片已就绪 · 轻点输入框粘贴", isMuted: true)
    }

    private func performDeleteAll(spell: NBAntigravityHaloView.SpellKind, endPoint: CGPoint?) {
        let deleted = readFullInputText()
        let hasSelected = !(textDocumentProxy.selectedText ?? "").isEmpty
        guard !deleted.isEmpty || hasSelected || textDocumentProxy.hasText else {
            triggerFizzle(at: endPoint)
            return
        }
        replaceAllInputText(with: "")
        if !deleted.isEmpty {
            pushUndo(.restoreDeleted(deleted))
        }
        if config.haptics { impactMedium.impactOccurred() }
        haloView.triggerSpell(spell)
    }

    private func performUndo(spell: NBAntigravityHaloView.SpellKind, endPoint: CGPoint?) {
        guard let action = undoStack.popLast() else {
            triggerFizzle(at: endPoint)
            return
        }
        switch action {
        case .removeInserted(let text):
            for _ in 0..<text.count { textDocumentProxy.deleteBackward() }
            updateReturnButtonState()
            if config.haptics { impactLight.impactOccurred() }
            haloView.triggerSpell(spell)
        case .restoreDeleted(let text):
            textDocumentProxy.insertText(text)
            pushUndo(.removeInserted(text))
            updateReturnButtonState()
            if config.haptics { impactLight.impactOccurred() }
            haloView.triggerSpell(spell)
        case .replaceAll(let previous, let current):
            // 用户右滑还原了改稿原文，说明不满意本次改稿，丢弃待学习样本
            pendingConfirmedEdit = nil
            replaceAllInputText(with: previous)
            pushUndo(.replaceAll(previous: current, current: previous))
            if config.haptics { impactLight.impactOccurred() }
            haloView.triggerSpell(spell)
        case .revertFormatted(let inserted, let raw):
            // 规则格式化后第一次右滑：还原为听写原话；再右滑一次可彻底删除
            for _ in 0..<inserted.count { textDocumentProxy.deleteBackward() }
            textDocumentProxy.insertText(raw)
            pushUndo(.removeInserted(raw))
            updateReturnButtonState()
            if config.haptics { impactLight.impactOccurred() }
            haloView.triggerSpell(spell)
            flashCanvasFeedback("已还原听写原话", icon: "arrow.uturn.backward")
        }
    }

    private func performNewlineGesture(spell: NBAntigravityHaloView.SpellKind, endPoint: CGPoint?) {
        switch textDocumentProxy.returnKeyType {
        case .send:
            let sep = "\u{2028}"
            textDocumentProxy.insertText(sep)
            pushUndo(.removeInserted(sep))
            updateReturnButtonState()
            if config.haptics { impactLight.impactOccurred() }
            haloView.triggerSpell(spell)
        case .search, .google, .yahoo, .go, .join, .route, .emergencyCall:
            triggerFizzle(at: endPoint)
        default:
            textDocumentProxy.insertText("\n")
            pushUndo(.removeInserted("\n"))
            updateReturnButtonState()
            if config.haptics { impactLight.impactOccurred() }
            haloView.triggerSpell(spell)
        }
    }

    private func flashCanvasFeedback(_ msg: String, icon: String?) {
        feedbackResetWorkItem?.cancel()
        invitePromptView.showStatus(msg, icon: icon, color: .label, alpha: 0.90)

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .idle else { return }
            self.feedbackResetWorkItem = nil
            self.invitePromptView.showIdleInvite()
            self.updateVoiceClipboardVisibility()
        }
        feedbackResetWorkItem = work
        updateVoiceClipboardVisibility()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15, execute: work)
    }

    private var isSubmitReturnKey: Bool {
        isSubmitKey(textDocumentProxy.returnKeyType)
    }

    private func isSubmitKey(_ type: UIReturnKeyType?) -> Bool {
        switch type {
        case .send, .search, .google, .yahoo, .go, .join, .route:
            return true
        default:
            return false
        }
    }

    private func updateReturnButtonState() {
        let type = textDocumentProxy.returnKeyType
        let title: String
        switch type {
        case .send: title = "发送"
        case .search, .google, .yahoo: title = "搜索"
        case .go: title = "前往"
        case .done: title = "完成"
        case .next: title = "下一项"
        default: title = "换行"
        }

        let hasContent = textDocumentProxy.hasText || !readFullInputText().isEmpty
        editButton.hasAIContext = hasContent
        if config.activeSkin == .default {
            let symbolName: String
            switch type {
            case .send: symbolName = hasContent ? "paperplane.fill" : "paperplane"
            case .search, .google, .yahoo: symbolName = "magnifyingglass"
            case .go, .next, .continue: symbolName = "arrow.right"
            case .done: symbolName = "checkmark"
            default: symbolName = "return"
            }
            returnButton.setTitle(nil, for: .normal)
            returnButton.setImage(
                UIImage(systemName: symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))?
                    .withRenderingMode(.alwaysTemplate),
                for: .normal
            )
            returnButton.accessibilityLabel = title
        } else {
            returnButton.setImage(nil, for: .normal)
            if returnButton.currentTitle != title { returnButton.setTitle(title, for: .normal) }
        }

        if isSubmitKey(type) {
            // 发送 / 搜索 / 前往：输入框为空时明确禁用不可点；有内容时点亮高对比主按钮
            returnButton.isPrimaryProminent = true
            returnButton.isEnabled = hasContent
            typingKeyboardView.updateReturnKey(title: title, prominent: hasContent)
        } else {
            // 普通换行 / 完成 / 下一项：使用克制常规键帽外观，与高对比「发送」形成一眼可辨的语义区分
            returnButton.isPrimaryProminent = (type == .done)
            returnButton.isEnabled = true
            typingKeyboardView.updateReturnKey(title: title, prominent: type == .done)
        }
    }

    private func setPreview(_ text: String, isMuted: Bool = false) {
        previewLabel.text = text
        previewLabel.isUserInteractionEnabled = !text.isEmpty && waitingForNetwork
        switch config.activeSkin {
        case .azeroth:
            previewLabel.textColor = FishKeys.ink.withAlphaComponent(isMuted ? 0.68 : 1)
        case .jellyDragon:
            previewLabel.textColor = isMuted ? RoseKeys.mutedInk : RoseKeys.ink
        case .default:
            previewLabel.textColor = isMuted ? .tertiaryLabel : .label
        }
        updateVoiceClipboardVisibility()
    }

    // MARK: - 音频桥与 ASR 链路

    @objc private func cancelPendingVoice() {
        guard phase == .processing, currentTaskId != nil, waitingForNetwork else { return }
        cancelListening(silent: false)
        setPreview("已取消", isMuted: true)
    }

    private func showRecovery() {
        guard currentTaskId != nil else { return }
        waitingForNetwork = true
        if phase == .processing {
            setPreview("已暂存 · 等待网络 · 点此取消", isMuted: true)
        } else if phase == .listening {
            setPreview("网络恢复中，继续说", isMuted: true)
        }
    }

    private func setupBridge() {
        bridge.onCaptureStarted = { [weak self] in
            guard let self, self.phase == .listening else { return }
            if self.waitingForNetwork { self.showRecovery(); return }
            if case .aiCommand(let snapshot) = self.recordingIntent {
                if self.isMemoryProposalVisible {
                    self.memoryProposalView.setVoiceStatus("正在听… 说「记住」「不用」或调整")
                } else {
                    self.setPreview(snapshot.isEmpty ? "请向 AI 说出需求…" : "AI 已关联输入框 · 请说要求…", isMuted: true)
                }
            } else {
                self.setPreview("正在听…", isMuted: true)
            }
        }
        bridge.onAudioChunk = { [weak self] rawSamples, level in
            guard let self else { return }
            if level > self.maxLevelInSession { self.maxLevelInSession = level }
            self.tail.observe(level: level, at: Date().timeIntervalSinceReferenceDate)

            if self.phase == .arming {
                self.preRollSamples.append(contentsOf: rawSamples)
                return
            }

            // 松手后 UI 已进入处理态，采集仍在送尾音，直到最后一次 flush 完成。
            guard let taskId = self.currentTaskId,
                  self.phase == .listening || self.phase == .cancelling ||
                    (self.phase == .processing && self.finalSentAt == nil) else { return }

            self.haloView.targetLevel = self.phase == .cancelling ? 0.08 : level
            self.invitePromptView.sound(level)
            if self.isTypingMode {
                self.typingKeyboardView.updateVoiceLevel(self.phase == .cancelling ? 0.04 : level)
            } else if self.config.activeSkin == .default {
                self.mainVoiceStringRibbon.targetLevel = CGFloat(self.phase == .cancelling ? 0.04 : level)
            }
            let processed = self.agc.process(rawSamples)
            self.asr.sendAudioChunk(
                taskId: taskId,
                samples: processed,
                isFinal: false,
                timeStart: self.taskStartTime,
                context: self.hotwordContext,
                language: self.config.language
            )
        }
        bridge.onCaptureStopped = { [weak self] in
            guard let self, let taskId = self.pendingFinalTaskId else { return }
            self.sendFinalFrameNow(taskId: taskId)
        }
        bridge.onError = { [weak self] msg in
            guard let self else { return }
            self.currentTaskId = nil
            self.pendingFinalTaskId = nil
            self.preRollSamples.removeAll()
            self.recordingIntent = .dictate
            self.transition(to: .idle)
            self.setPreview(msg, isMuted: true)
            if self.isMemoryProposalVisible {
                self.memoryProposalView.setVoiceStatus(msg, isError: true)
            }
        }
    }

    private func setupASR() {
        asr.onReconnecting = { [weak self] in self?.invitePromptView.setConnectionState(.connecting) }
        asr.onUnavailable = { [weak self] in self?.invitePromptView.setConnectionState(.offline) }
        asr.onRecovering = { [weak self] in self?.showRecovery() }
        asr.onInterrupted = { [weak self] message in
            guard let self, self.currentTaskId != nil else { return }
            self.cancelListening(silent: true)
            self.setPreview(message, isMuted: true)
            if self.isMemoryProposalVisible {
                self.memoryProposalView.setVoiceStatus(message, isError: true)
            }
        }
        asr.onState = { [weak self] connected in
            guard let self else { return }
            if connected {
                self.invitePromptView.setConnectionState(.online)
                if self.waitingForNetwork, self.currentTaskId != nil {
                    self.setPreview(self.phase == .processing ? "正在恢复 · 点此取消" : "正在听…", isMuted: true)
                }
            } else if self.currentTaskId != nil {
                self.showRecovery()
            }
        }
        asr.onResult = { [weak self] taskId, isFinal, text, serverMs, transfer in
            guard let self, taskId == self.currentTaskId else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !isFinal {
                if self.config.streamPreview, !trimmed.isEmpty, self.phase == .listening {
                    self.setPreview(trimmed, isMuted: false)
                    if self.isMemoryProposalVisible, case .aiCommand = self.recordingIntent {
                        self.memoryProposalView.setVoiceStatus("「\(trimmed)」")
                    }
                }
                return
            }
            self.handleFinalTranscript(trimmed, serverMs: serverMs, transfer: transfer)
        }
    }

    private func connectASRIfNeeded() {
        asr.connect(config)
        // A retry can still be offline. Starting another utterance isn't a new connection event.
        if asr.connected { invitePromptView.setConnectionState(.online) }
        else if !asr.recovering { invitePromptView.beginConnecting() }
    }

    // MARK: - 主画布触摸控制（按住说话 / 快捷手势）

    @objc private func stageTouchDown(_ sender: UIControl, with event: UIEvent?) {
        if phase == .processing { return }
        if phase == .listening {
            finishListening()
            return
        }

        let pt = event?.allTouches?.first?.location(in: view) ?? CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        touchDownAt = Date()
        touchStartPoint = pt
        gesturePoints = [pt]
        preRollSamples.removeAll()
        maxLevelInSession = 0
        agc.reset()
        tail.reset()
        recordingIntent = .dictate
        haloView.isEditingTone = false
        mainVoiceStringRibbon.isAITone = false
        let focus = normalizedTouchFocus(from: event)
        haloView.snapTouchFocus(focus)
        haloView.setMode(.listening)
        haloView.gestureTrail = [pt]
        haloView.startAnimating()

        phase = .arming
        if hasFullAccess {
            bridge.startCapture()
        }

        armingWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .arming else { return }
            guard self.hasFullAccess else {
                self.transition(to: .idle)
                self.setPreview("请开启允许完全访问", isMuted: true)
                return
            }
            self.haloView.fadeOutTrail()
            self.recordingIntent = .dictate
            self.promoteArmingToListening()
        }
        armingWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11, execute: work)
    }

    @objc private func stageTouchDrag(_ sender: UIControl, with event: UIEvent?) {
        guard let pt = event?.allTouches?.first?.location(in: view) else { return }

        switch phase {
        case .arming:
            gesturePoints.append(pt)
            haloView.gestureTrail = gesturePoints
            let dist = hypot(pt.x - touchStartPoint.x, pt.y - touchStartPoint.y)
            if dist >= 18 {
                armingWorkItem?.cancel()
                armingWorkItem = nil
                preRollSamples.removeAll()
                bridge.stopCapture()
                haloView.setMode(.idle)
                phase = .gesturing
            }

        case .gesturing:
            gesturePoints.append(pt)
            haloView.gestureTrail = gesturePoints
            haloView.touchFocus = normalizedTouchFocus(from: event)

        case .listening, .cancelling:
            haloView.touchFocus = normalizedTouchFocus(from: event)
            let dy = touchStartPoint.y - pt.y
            if dy > 44 && phase != .cancelling {
                if config.haptics { impactLight.impactOccurred() }
                transition(to: .cancelling)
            } else if dy <= 34 && phase == .cancelling {
                transition(to: .listening)
            }

        case .idle, .processing:
            break
        }
    }

    @objc private func stageTouchUp(_ sender: UIControl, with event: UIEvent?) {
        armingWorkItem?.cancel()
        armingWorkItem = nil
        let duration = touchDownAt.map { Date().timeIntervalSince($0) } ?? 0
        touchDownAt = nil

        switch phase {
        case .gesturing:
            if let pt = event?.allTouches?.first?.location(in: view) {
                gesturePoints.append(pt)
            }
            let points = gesturePoints
            gesturePoints = []
            haloView.fadeOutTrail()
            transition(to: .idle)

            if let gesture = NBCanvasGesture.recognize(points: points, duration: duration) {
                executeGesture(gesture, endPoint: points.last)
            } else {
                // 画了手势但未能识别：触发有趣的“魔杖哑火”施法失败动效
                triggerFizzle(at: points.last)
            }

        case .arming:
            let points = gesturePoints
            gesturePoints = []
            haloView.fadeOutTrail()
            if let gesture = NBCanvasGesture.recognize(points: points, duration: duration) {
                preRollSamples.removeAll()
                bridge.stopCapture()
                transition(to: .idle)
                executeGesture(gesture, endPoint: points.last)
            } else {
                guard hasFullAccess else {
                    bridge.stopCapture()
                    transition(to: .idle)
                    setPreview("请开启允许完全访问", isMuted: true)
                    return
                }
                recordingIntent = .dictate
                promoteArmingToListening()
                invitePromptView.showStatus("轻点结束", icon: nil, color: .secondaryLabel, alpha: 0.72)
            }

        case .cancelling:
            cancelListening(silent: false)

        case .listening:
            finishListening()

        case .idle, .processing:
            break
        }
    }

    // MARK: - 录音与改稿/听写分流

    private func promoteArmingToListening() {
        config = NBConfig.load()
        updateModeLabel()
        let wasIdleSleeping = asr.isIdleSleeping
        connectASRIfNeeded()
        currentTaskId = UUID().uuidString
        deliveryID = currentTaskId
        destination = Destination(textDocumentProxy)
        waitingForNetwork = false
        hotwordContext = NBHotwordsStore.contextString()
        taskStartTime = Date().timeIntervalSince1970

        if config.haptics { impactMedium.impactOccurred() }
        transition(to: .listening)
        if !asr.connected && !wasIdleSleeping { showRecovery() }
        let recording = currentTaskId
        DispatchQueue.main.asyncAfter(deadline: .now() + 280) { [weak self] in
            guard let self, self.currentTaskId == recording, self.phase == .listening else { return }
            self.setPreview("本段还可说 15 秒，随后自动识别", isMuted: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 295) { [weak self] in
            guard let self, self.currentTaskId == recording else { return }
            if self.phase == .listening { self.finishListening() }
            else if self.phase == .cancelling { self.cancelListening(silent: false) }
        }

        if !preRollSamples.isEmpty, let taskId = currentTaskId {
            let processed = agc.process(preRollSamples)
            preRollSamples.removeAll()
            asr.sendAudioChunk(
                taskId: taskId,
                samples: processed,
                isFinal: false,
                timeStart: taskStartTime,
                context: self.hotwordContext,
                language: config.language
            )
        }
    }

    private func cancelListening(silent: Bool) {
        waitingForNetwork = false
        deliveryID = nil
        destination = nil
        touchDownAt = nil
        editTouchDownAt = nil
        currentTaskId = nil
        pendingFinalTaskId = nil
        preRollSamples.removeAll()
        recordingIntent = .dictate
        bridge.stopCapture()
        transition(to: .idle)
        if !silent { flashCanvasFeedback("已取消", icon: nil) }
    }

    private func finishListening() {
        guard phase == .listening else { return }
        if config.haptics { impactLight.impactOccurred() }
        let now = Date().timeIntervalSinceReferenceDate
        // WebAudio posts its final chunk before "stopped". No extra fixed sleep is needed.
        let waitSeconds = tail.waitDuration(releasedAt: now, configuredTail: 0.28)

        guard let taskId = currentTaskId else {
            bridge.stopCapture()
            recordingIntent = .dictate
            transition(to: .idle)
            return
        }

        transition(to: .processing)
        releasedAt = Date()
        finalSentAt = nil

        DispatchQueue.main.asyncAfter(deadline: .now() + waitSeconds) { [weak self] in
            guard let self, self.currentTaskId == taskId else { return }
            self.pendingFinalTaskId = taskId
            self.bridge.stopCapture()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
                guard let self, self.pendingFinalTaskId == taskId else { return }
                self.sendFinalFrameNow(taskId: taskId)
            }
        }
    }

    private func sendFinalFrameNow(taskId: String) {
        guard pendingFinalTaskId == taskId, currentTaskId == taskId else { return }
        pendingFinalTaskId = nil
        guard maxLevelInSession >= AdaptiveTail.voiceThreshold else {
            currentTaskId = nil
            recordingIntent = .dictate
            transition(to: .idle)
            if isMemoryProposalVisible {
                memoryProposalView.setVoiceStatus("未检测到人声", isError: true)
            } else {
                flashCanvasFeedback("未检测到人声", icon: nil)
            }
            return
        }
        finalSentAt = Date()
        if !asr.connected { showRecovery() }
        asr.sendAudioChunk(
            taskId: taskId,
            samples: [],
            isFinal: true,
            timeStart: taskStartTime,
            context: self.hotwordContext,
            language: config.language
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.phase == .processing, self.currentTaskId == taskId else { return }
            self.waitingForNetwork = true
            self.setPreview("已暂存 · 等待结果 · 点此取消", isMuted: true)
        }
    }

    private func canDeliver(_ id: String, target: Destination) -> Bool {
        deliveryID == id && viewIfLoaded?.window != nil && Destination(textDocumentProxy) == target
    }

    private func keepForReview(_ text: String, id: String) {
        NBHistoryStore.enqueueAppend(raw: text, final: text, providerTag: "待确认", note: "输入位置已变，未自动输入")
        guard deliveryID == id else { return }
        deliveryID = nil
        transition(to: .idle)
        setPreview("输入位置已变，结果已存入历史", isMuted: true)
    }

    private func handleFinalTranscript(_ raw: String, serverMs: Int?, transfer: NBVoiceTransfer?) {
        guard let id = currentTaskId, let target = destination else { return }
        waitingForNetwork = false
        currentTaskId = nil
        pendingFinalTaskId = nil
        let intent = recordingIntent
        recordingIntent = .dictate

        guard !raw.isEmpty else {
            transition(to: .idle)
            setPreview("", isMuted: true)
            if isMemoryProposalVisible { memoryProposalView.setVoiceStatus(nil) }
            return
        }

        let hotwords = NBHotwordsStore.hotwords()
        let rules = NBHotwordsStore.rules()
        if HotwordEcho.resolve(raw, words: hotwords, retry: false) != .accept(raw) {
            transition(to: .idle)
            setPreview("", isMuted: true)
            if isMemoryProposalVisible { memoryProposalView.setVoiceStatus(nil) }
            return
        }

        let asrReturnedAt = Date()
        let tailMs = releasedAt.flatMap { release in
            finalSentAt.map { max(0, Int(($0.timeIntervalSince(release) * 1000).rounded())) }
        }
        let asrStart = finalSentAt ?? releasedAt ?? asrReturnedAt
        let asrMs = max(0, Int((asrReturnedAt.timeIntervalSince(asrStart) * 1000).rounded()))
        let memory = NBMemoryStore.loadSanitized()

        switch intent {
        case .aiCommand(let snapshot):
            deliveryID = nil
            executeAIInstruction(
                raw,
                snapshot: snapshot,
                asrMs: asrMs,
                tailMs: tailMs,
                serverMs: serverMs,
                transfer: transfer
            )

        case .dictate:
            setPreview(raw, isMuted: false)
            let beforeInput = config.commaBetween ? textDocumentProxy.documentContextBeforeInput : nil
            let candidates = config.activeAISceneRulesEnabled ? NBSceneRuleStore.candidateRules(for: raw) : []
            if !candidates.isEmpty {
                setPreview("匹配输入规则中…", isMuted: true)
                NBAIClient.shared.applySceneRulesIfMatched(
                    rawText: raw,
                    candidates: candidates,
                    config: config,
                    memory: memory,
                    hotwords: hotwords
                ) { [weak self] matchResult in
                    guard let self else { return }
                    switch matchResult {
                    case .matched(let ruleName, let output, let ruleMs):
                        guard self.canDeliver(id, target: target) else {
                            self.keepForReview(output, id: id)
                            return
                        }
                        self.deliveryID = nil
                        self.textDocumentProxy.insertText(output)
                        self.pushUndo(.revertFormatted(inserted: output, raw: raw))
                        self.updateReturnButtonState()
                        NBHistoryStore.enqueueAppend(
                            raw: raw,
                            final: output,
                            providerTag: "规则",
                            note: "命中「\(ruleName)」",
                            tailMs: tailMs,
                            serverMs: serverMs.flatMap { $0 <= asrMs ? $0 : nil },
                            asrMs: asrMs,
                            polishMs: ruleMs,
                            totalMs: asrMs + ruleMs,
                            transfer: transfer
                        )
                        if self.config.haptics { self.impactMedium.impactOccurred() }
                        self.setPreview("", isMuted: true)
                        self.flashCanvasFeedback("✦ 已按「\(ruleName)」格式化 · 右滑还原", icon: "sparkles")
                        self.transition(to: .idle, completed: true)

                    case .notMatched:
                        self.deliverDictationViaStandardPolish(
                            raw: raw,
                            id: id,
                            target: target,
                            beforeInput: beforeInput,
                            hotwords: hotwords,
                            rules: rules,
                            memory: memory,
                            asrReturnedAt: asrReturnedAt,
                            asrMs: asrMs,
                            tailMs: tailMs,
                            serverMs: serverMs,
                            transfer: transfer
                        )
                    }
                }
            } else {
                deliverDictationViaStandardPolish(
                    raw: raw,
                    id: id,
                    target: target,
                    beforeInput: beforeInput,
                    hotwords: hotwords,
                    rules: rules,
                    memory: memory,
                    asrReturnedAt: asrReturnedAt,
                    asrMs: asrMs,
                    tailMs: tailMs,
                    serverMs: serverMs,
                    transfer: transfer
                )
            }
        }
    }

    private func deliverDictationViaStandardPolish(
        raw: String,
        id: String,
        target: Destination,
        beforeInput: String?,
        hotwords: [String],
        rules: [ReplaceRule],
        memory: String,
        asrReturnedAt: Date,
        asrMs: Int,
        tailMs: Int?,
        serverMs: Int?,
        transfer: NBVoiceTransfer?
    ) {
        let providerTag: String
        if config.polishClean == .off && config.polishFormat == .off {
            providerTag = "原样"
        } else if config.polishProvider == .flash {
            providerTag = NBAIClient.resolveRoute(config: config).tag
        } else {
            providerTag = config.polishProvider.shortTag
        }
        NBPolishClient.shared.processAndPolish(
            raw,
            config: config,
            hotwords: hotwords,
            rules: rules,
            memory: memory
        ) { [weak self] polished, note in
            guard let self else { return }
            guard self.canDeliver(id, target: target) else {
                self.keepForReview(polished, id: id)
                return
            }
            self.deliveryID = nil
            let doneAt = Date()
            let polishMs = max(0, Int((doneAt.timeIntervalSince(asrReturnedAt) * 1000).rounded()))
            let totalMs = asrMs + polishMs
            let final = NBDeliveryFormat.finalize(polished, beforeInput: beforeInput, config: self.config)
            if !final.isEmpty {
                self.textDocumentProxy.insertText(final)
                self.pushUndo(.removeInserted(final))
                self.updateReturnButtonState()
                NBHistoryStore.enqueueAppend(
                    raw: raw,
                    final: final,
                    providerTag: providerTag,
                    note: note,
                    tailMs: tailMs,
                    serverMs: serverMs.flatMap { $0 <= asrMs ? $0 : nil },
                    asrMs: asrMs,
                    polishMs: polishMs,
                    totalMs: totalMs,
                    transfer: transfer
                )
                if self.config.haptics { self.impactSoft.impactOccurred() }
                self.setPreview("", isMuted: true)
            } else {
                self.setPreview("", isMuted: true)
            }
            self.transition(to: .idle, completed: !final.isEmpty)
        }
    }

    private func hostReturnKeyTitle() -> String {
        switch textDocumentProxy.returnKeyType {
        case .send: return "发送"
        case .search, .google, .yahoo: return "搜索"
        case .go: return "前往"
        case .done: return "完成"
        case .next: return "下一项"
        default: return "换行"
        }
    }

    /// 统一 AI 能力执行入口：内容输出直接上屏 + 轻气泡；记忆/习惯修改可与内容改写并行触发
    private func executeAIInstruction(
        _ instruction: String,
        snapshot: String,
        asrMs: Int,
        tailMs: Int?,
        serverMs: Int?,
        transfer: NBVoiceTransfer?
    ) {
        config = NBConfig.load()
        let reqId = UUID()
        activeAIRequestId = reqId
        let clipText: String? = (hasFullAccess && config.activeAIIncludeClipboard)
            ? UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil

        let context = NBAIContext(
            inputText: snapshot,
            selectedText: textDocumentProxy.selectedText,
            clipboardText: clipText,
            memory: NBMemoryStore.loadSanitized(),
            sceneRules: NBSceneRuleStore.load(),
            hotwords: NBHotwordsStore.hotwords(),
            currentTime: NBAIContext.shanghaiNowString(),
            hostReturnKey: hostReturnKeyTitle(),
            pendingProposal: pendingProposal
        )

        if isMemoryProposalVisible {
            memoryProposalView.setVoiceStatus("AI 处理中…")
        } else {
            setPreview("AI：\(instruction)", isMuted: true)
        }

        NBAIClient.shared.execute(instruction: instruction, context: context, config: config) { [weak self] result in
            guard let self, self.activeAIRequestId == reqId else { return }
            self.activeAIRequestId = nil
            self.transition(to: .idle, completed: true)
            self.setPreview("", isMuted: true)

            switch result {
            case .failure(let err):
                if self.isMemoryProposalVisible {
                    self.memoryProposalView.setVoiceStatus(err.localizedDescription, isError: true)
                } else {
                    self.aiToastActionPath = "ai-settings"
                    self.aiToastBubble.show(message: err.localizedDescription, isError: true, actionTitle: "去配置", duration: 5.0)
                }

            case .success(let exec):
                let resp = exec.response
                let totalMs = asrMs + exec.latencyMs

                // 0) 轻量化 Agent 诚实边界：缺少所需工具或无法处理的任务类型时，绝不幻觉写入输入框，如实气泡汇报并持久化日志
                if let missing = resp.missingTool {
                    NBMissingToolLogStore.record(report: missing, instruction: instruction, inputSnippet: snapshot)
                    NBHistoryStore.enqueueAppend(
                        raw: "[AI] \(instruction)",
                        final: missing.isUnsupportedTask
                            ? "无法处理的任务类型：\(missing.reason)"
                            : "缺少工具「\(missing.toolTitle)」(\(missing.toolName))：\(missing.reason)",
                        providerTag: missing.isUnsupportedTask ? "未处理" : "缺工具",
                        note: missing.toolTitle,
                        tailMs: tailMs,
                        serverMs: serverMs.flatMap { $0 <= asrMs ? $0 : nil },
                        asrMs: asrMs > 0 ? asrMs : nil,
                        polishMs: exec.latencyMs,
                        totalMs: totalMs,
                        transfer: transfer
                    )
                    if self.config.haptics { self.notifyHaptic.notificationOccurred(.warning) }
                    self.aiToastActionPath = "missing-tools"
                    let defaultToast = missing.isUnsupportedTask
                        ? NBMissingToolReport.unsupportedTaskToast
                        : "暂缺「\(missing.toolTitle)」工具，已记录需求"
                    self.aiToastBubble.show(
                        message: resp.toast.isEmpty ? defaultToast : resp.toast,
                        isError: true,
                        actionTitle: "日志",
                        duration: 4.8
                    )
                    return
                }

                var didMutateInput = false
                var textFixNote: String? = nil

                // 1) 优先直接完成输入框内容输出（改对错字 / 润色 / 填入换算结果或起草文案）
                switch resp.textOp {
                case .replaceInput(let newText):
                    let liveText = self.readFullInputText().trimmingCharacters(in: .whitespacesAndNewlines)
                    if !newText.isEmpty && (liveText == snapshot || liveText.isEmpty) {
                        self.replaceAllInputText(with: newText)
                        self.pushUndo(.replaceAll(previous: snapshot, current: newText))
                        self.pendingConfirmedEdit = (before: snapshot, instruction: instruction, after: newText)
                        didMutateInput = true
                        textFixNote = resp.toast
                        NBHistoryStore.enqueueAppend(
                            raw: "[AI · \(instruction)] \(snapshot)",
                            final: newText,
                            providerTag: exec.channelTag,
                            note: resp.toast,
                            tailMs: tailMs,
                            serverMs: serverMs.flatMap { $0 <= asrMs ? $0 : nil },
                            asrMs: asrMs > 0 ? asrMs : nil,
                            polishMs: exec.latencyMs,
                            totalMs: totalMs,
                            transfer: transfer
                        )
                    }

                case .insertText(let newText):
                    if !newText.isEmpty {
                        self.textDocumentProxy.insertText(newText)
                        self.pushUndo(.removeInserted(newText))
                        self.updateReturnButtonState()
                        didMutateInput = true
                        textFixNote = resp.toast
                        NBHistoryStore.enqueueAppend(
                            raw: "[AI] \(instruction)",
                            final: newText,
                            providerTag: exec.channelTag,
                            note: resp.toast,
                            tailMs: tailMs,
                            serverMs: serverMs.flatMap { $0 <= asrMs ? $0 : nil },
                            asrMs: asrMs > 0 ? asrMs : nil,
                            polishMs: exec.latencyMs,
                            totalMs: totalMs,
                            transfer: transfer
                        )
                    }

                case .none:
                    break
                }

                // 2) 若同时伴随记忆或输入习惯变更，浮现记忆/规则确认卡（底栏 AI 键保持露出，随时可语音确认或修改）
                if let proposal = resp.proposal {
                    switch proposal {
                    case .confirmPending:
                        if let existing = self.pendingProposal {
                            self.applyLearningProposal(existing)
                        }
                    case .dismissPending:
                        self.hideMemoryProposal(animated: true)
                        if !resp.toast.isEmpty {
                            self.aiToastBubble.show(message: resp.toast, duration: 2.2)
                        }
                    case .rule, .memory, .deleteRule:
                        if self.config.haptics { self.impactMedium.impactOccurred() }
                        self.showMemoryProposal(proposal, textFixNote: textFixNote)
                    }
                    return
                }

                // 3) 无记忆/习惯变更：直接弹出轻结果气泡（如「500 人民币 ≈ 545 港币」），零多余对话面板
                if self.config.haptics {
                    if didMutateInput { self.impactMedium.impactOccurred() }
                    else { self.impactLight.impactOccurred() }
                }
                if !resp.toast.isEmpty {
                    self.aiToastBubble.show(message: resp.toast, duration: 4.5)
                }
            }
        }
    }

    private func transition(to newPhase: CanvasPhase, completed: Bool = false) {
        phase = newPhase
        let isEditingActive: Bool
        if case .aiCommand = recordingIntent, newPhase == .listening || newPhase == .processing {
            isEditingActive = true
        } else {
            isEditingActive = false
        }
        editButton.isEditEngaged = isEditingActive
        haloView.isEditingTone = isEditingActive
        mainVoiceStringRibbon.isAITone = isEditingActive
        updateVoiceClipboardVisibility()

        let useMainVoiceString = !isTypingMode && !isMemoryProposalVisible && config.activeSkin == .default
        let isCenterStaff = useMainVoiceString && config.activeDefaultSkinStyle.staffPosition == .stageCenter

        switch newPhase {
        case .idle, .arming, .gesturing:
            if isTypingMode {
                typingKeyboardView.updateVoiceRibbon(mode: .hidden)
            }
            mainVoiceStringRibbon.setMode(.hidden)
            let hideTopBar = isMemoryProposalVisible || aiToastBubble.isShowing
            voiceTopBar.alpha = hideTopBar ? 0 : 1
            voiceTopBar.isUserInteractionEnabled = !hideTopBar
            invitePromptCenterYConstraint?.constant = 16
            invitePromptView.setActivity(.resting, completed: completed)
            haloView.setMode(.idle)
            haloView.targetLevel = 0
            if newPhase == .idle && feedbackResetWorkItem == nil {
                invitePromptView.showIdleInvite()
            }
        case .listening:
            aiToastBubble.dismiss(animated: false)
            if isMemoryProposalVisible, case .aiCommand = recordingIntent {
                memoryProposalView.setVoiceStatus("正在听… 上滑取消")
                return
            }
            if isTypingMode {
                typingKeyboardView.updateVoiceRibbon(mode: .listening)
            } else if useMainVoiceString {
                voiceTopBar.alpha = isCenterStaff ? 0.35 : 0
                invitePromptCenterYConstraint?.constant = isCenterStaff ? 60 : 16
                mainVoiceStringRibbon.setMode(.listening)
            }
            feedbackResetWorkItem?.cancel()
            feedbackResetWorkItem = nil
            invitePromptView.setActivity(.listening)
            haloView.setMode(.listening)
            if case .aiCommand(let snapshot) = recordingIntent {
                let promptText = snapshot.isEmpty ? "向 AI 说出需求 · 上滑取消" : "AI 已关联输入框 · 说出要求"
                invitePromptView.showStatus(
                    promptText,
                    icon: "sparkles",
                    color: config.activeSkin == .azeroth ? FishKeys.edit : UIColor(red: 0.43, green: 0.37, blue: 0.96, alpha: 1.0),
                    alpha: 0.94
                )
            } else {
                let listenColor: UIColor
                switch config.activeSkin {
                case .azeroth:
                    listenColor = FishKeys.accent
                case .jellyDragon:
                    listenColor = UIColor { t in
                        t.userInterfaceStyle == .dark
                            ? UIColor(red: 0.98, green: 0.84, blue: 0.90, alpha: 0.82)
                            : UIColor(red: 0.52, green: 0.30, blue: 0.40, alpha: 0.78)
                    }
                case .default:
                    listenColor = .secondaryLabel
                }
                invitePromptView.showStatus(
                    "上滑取消",
                    icon: nil,
                    color: listenColor,
                    alpha: 0.72
                )
            }
        case .cancelling:
            if isMemoryProposalVisible {
                memoryProposalView.setVoiceStatus("松手取消", isError: true)
                return
            }
            if isTypingMode {
                typingKeyboardView.updateVoiceRibbon(mode: .cancelling)
            } else if useMainVoiceString {
                voiceTopBar.alpha = isCenterStaff ? 0.35 : 0
                invitePromptCenterYConstraint?.constant = isCenterStaff ? 60 : 16
                mainVoiceStringRibbon.setMode(.cancelling)
            }
            invitePromptView.setActivity(.cancelling)
            haloView.setMode(.cancelling)
            invitePromptView.showStatus("松手取消", icon: nil, color: .systemRed, alpha: 1.0)
        case .processing:
            if isMemoryProposalVisible {
                memoryProposalView.setVoiceStatus("AI 处理中…")
                return
            }
            if isTypingMode {
                typingKeyboardView.updateVoiceRibbon(mode: .processing)
            } else if useMainVoiceString {
                voiceTopBar.alpha = isCenterStaff ? 0.35 : 0
                invitePromptCenterYConstraint?.constant = isCenterStaff ? 60 : 16
                mainVoiceStringRibbon.setMode(.processing)
            }
            invitePromptView.setActivity(.thinking)
            haloView.setMode(.processing)
            let skin = config.activeSkin
            if case .aiCommand = recordingIntent {
                let editText: String
                let editColor: UIColor
                switch skin {
                case .azeroth:
                    editText = "AI 处理中…"
                    editColor = FishKeys.accent
                case .jellyDragon:
                    editText = "AI 星绒处理中…"
                    editColor = UIColor { t in
                        t.userInterfaceStyle == .dark
                            ? UIColor(red: 0.98, green: 0.70, blue: 0.86, alpha: 1.0)
                            : UIColor(red: 0.78, green: 0.34, blue: 0.56, alpha: 1.0)
                    }
                case .default:
                    editText = "AI 处理中…"
                    editColor = UIColor(red: 0.43, green: 0.37, blue: 0.96, alpha: 1.0)
                }
                invitePromptView.showStatus(editText, icon: "sparkles", color: editColor, alpha: 0.94)
            } else {
                let procText: String
                let procColor: UIColor
                switch skin {
                case .azeroth:
                    procText = "整理中…"
                    procColor = FishKeys.ink
                case .jellyDragon:
                    procText = "绒云整理中…"
                    procColor = UIColor { t in
                        t.userInterfaceStyle == .dark
                            ? UIColor(red: 0.98, green: 0.82, blue: 0.88, alpha: 0.92)
                            : UIColor(red: 0.58, green: 0.32, blue: 0.44, alpha: 0.90)
                    }
                case .default:
                    procText = "整理中…"
                    procColor = .secondaryLabel
                }
                invitePromptView.showStatus(procText, icon: nil, color: procColor, alpha: 0.88)
            }
        }
    }

    // MARK: - 快捷操作

    @objc private func tapReturn() {
        if isSubmitReturnKey {
            let hasContent = textDocumentProxy.hasText || !readFullInputText().isEmpty
            guard hasContent else {
                updateReturnButtonState()
                return
            }
            commitPendingEditIfNeeded()
            textDocumentProxy.insertText("\n")
            undoStack.removeAll()
            if config.haptics { impactLight.impactOccurred() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.updateReturnButtonState()
            }
        } else {
            textDocumentProxy.insertText("\n")
            pushUndo(.removeInserted("\n"))
            updateReturnButtonState()
            if config.haptics { impactSoft.impactOccurred() }
        }
    }

    @objc private func deleteDown() {
        textDocumentProxy.deleteBackward()
        updateReturnButtonState()
        if config.haptics { impactSoft.impactOccurred() }
        stopDeleteRepeat()
        deleteRepeatTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            self?.deleteRepeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                self?.textDocumentProxy.deleteBackward()
                self?.updateReturnButtonState()
            }
        }
    }

    @objc private func deleteUp() { stopDeleteRepeat() }

    private func stopDeleteRepeat() {
        deleteRepeatTimer?.invalidate()
        deleteRepeatTimer = nil
    }
}

// MARK: - 旗舰精工组件（原生级键帽微影 + 物理按压微缩 + 顶栏轻图标）

/// 默认皮肤动态语义色：由 UIKit 在绘制时按实时 traitCollection 解析，避免因外观切换时序导致的静态白字残留。
private enum DefaultKeys {
    private static func dynamic(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }

    static let ink = dynamic(light: UIColor(white: 0.08, alpha: 1), dark: UIColor(white: 0.97, alpha: 1))
    static let mutedInk = dynamic(light: UIColor(white: 0.38, alpha: 1), dark: UIColor(white: 0.66, alpha: 1))
    static let disabledMutedInk = dynamic(light: UIColor(white: 0.38, alpha: 0.55), dark: UIColor(white: 0.66, alpha: 0.55))
    static let keyFace = dynamic(light: UIColor(white: 1.0, alpha: 0.96), dark: UIColor(white: 1.0, alpha: 0.25))
    static let functionFace = dynamic(light: UIColor(white: 0.0, alpha: 0.125), dark: UIColor(white: 1.0, alpha: 0.11))
    static let primaryFace = dynamic(light: UIColor(white: 0.13, alpha: 1), dark: UIColor(white: 0.94, alpha: 1))
    static let primaryInk = dynamic(light: .white, dark: UIColor(white: 0.08, alpha: 1))
    static let chipFace = dynamic(light: UIColor(white: 0.0, alpha: 0.055), dark: UIColor(white: 1.0, alpha: 0.10))
    static let idleTouchTint = dynamic(light: UIColor(white: 0.10, alpha: 0.28), dark: UIColor(white: 1.0, alpha: 0.30))

    static func idleTitleInk(online: Bool) -> UIColor {
        dynamic(
            light: UIColor(red: 0.14, green: 0.16, blue: 0.24, alpha: online ? 0.56 : 0.38),
            dark: UIColor(white: 1.0, alpha: online ? 0.64 : 0.42)
        )
    }

    static func jellyIdleTitleInk(online: Bool) -> UIColor {
        dynamic(
            light: UIColor(red: 0.44, green: 0.24, blue: 0.33, alpha: online ? 1 : 0.86),
            dark: UIColor(red: 1.00, green: 0.90, blue: 0.94, alpha: online ? 0.98 : 0.82)
        )
    }
}

private struct FishKeys {
    static let ink = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.96, alpha: 1)
            : UIColor(red: 0.155, green: 0.19, blue: 0.20, alpha: 1)
    }
    static let accent = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.46, green: 0.90, blue: 0.69, alpha: 1)
            : UIColor(red: 0.09, green: 0.49, blue: 0.305, alpha: 1)
    }
    static let edit = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.79, green: 0.72, blue: 1, alpha: 1)
            : UIColor(red: 0.40, green: 0.22, blue: 0.78, alpha: 1)
    }

    private static let light = FishKeys(dark: false)
    private static let dark = FishKeys(dark: true)
    static func finish(_ traits: UITraitCollection) -> FishKeys {
        traits.userInterfaceStyle == .dark ? dark : light
    }

    let regular, send, punctuation, icon, mode: UIImage
    let sendInk: UIColor

    private init(dark: Bool) {
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let green = Self.accent.resolvedColor(with: traits)
        let face: [UIColor] = dark
            ? [UIColor(white: 0.29, alpha: 1), UIColor(white: 0.23, alpha: 1)]
            : [.white, UIColor(red: 0.95, green: 0.96, blue: 0.968, alpha: 1)]
        let primary = dark
            ? [green, UIColor(red: 0.32, green: 0.79, blue: 0.58, alpha: 1)]
            : [UIColor(red: 0.17, green: 0.57, blue: 0.358, alpha: 1), green]
        let edge = Self.ink.resolvedColor(with: traits).withAlphaComponent(dark ? 0.12 : 0.15)
        regular = Self.key(face, edge)
        send = Self.key(primary, edge)
        sendInk = dark ? UIColor(red: 0.04, green: 0.16, blue: 0.11, alpha: 1) : .white
        punctuation = Self.key(face, edge, inset: 2.35)
        icon = Self.key(face, edge, inset: 2.35, vertical: 2)
        mode = Self.key(face, edge, radius: 9.5)
    }

    // Render each finish once. Stretch only the center so narrow keys retain their bevel.
    private static func key(_ face: [UIColor], _ edge: UIColor, inset: CGFloat = 0, vertical: CGFloat = 0, radius: CGFloat = 11) -> UIImage {
        let size = CGSize(width: 38, height: 38)
        let image = UIGraphicsImageRenderer(size: size).image { renderer in
            let ctx = renderer.cgContext
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: vertical)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: radius)
            path.addClip()
            let colors = face.map(\.cgColor)
            if let ramp = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil) {
                ctx.drawLinearGradient(ramp, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            edge.setStroke()
            path.lineWidth = 1.3
            path.stroke()
        }
        let x = ceil(radius + inset), y = ceil(radius + vertical)
        return image.resizableImage(withCapInsets: UIEdgeInsets(top: y, left: x, bottom: y, right: x), resizingMode: .stretch)
    }

    static func dress(_ button: UIButton, image: UIImage, tint: UIColor = ink) {
        button.backgroundColor = .clear
        button.layer.borderWidth = 0
        button.layer.shadowOpacity = 0
        button.setBackgroundImage(image, for: .normal)
        button.setTitleColor(tint, for: .normal)
        button.tintColor = tint
    }
}

/// The lighter center lets the system keyboard material show through.
private final class NBJellyDragonBackdropView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: NBJellyDragonBackdropView, _) in
            self.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        let dark = traitCollection.userInterfaceStyle == .dark
        let base = dark ? UIColor(red: 0.19, green: 0.09, blue: 0.17, alpha: 0.94)
                        : UIColor(red: 1, green: 0.93, blue: 0.96, alpha: 0.35)
        base.setFill()
        UIRectFill(bounds)
        NBRoseArt.nest.draw(in: bounds, blendMode: .normal, alpha: dark ? 0.26 : 0.86)
    }
}

private enum RoseKeys {
    static let berry = UIColor(red: 0.36, green: 0.14, blue: 0.24, alpha: 1)
    static let ink = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .white : berry
    }
    static let mutedInk = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.92, blue: 0.96, alpha: 1)
            : UIColor(red: 0.45, green: 0.23, blue: 0.32, alpha: 1)
    }
    static let warning = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.89, blue: 0.86, alpha: 1)
            : UIColor(red: 0.68, green: 0.04, blue: 0.18, alpha: 1)
    }
    static func dress(_ button: UIButton, _ skin: NBKeyboardSkin) {
        guard skin == .jellyDragon else {
            button.setBackgroundImage(nil, for: .normal)
            return
        }
        button.setBackgroundImage(NBRoseArt.key, for: .normal)
        button.backgroundColor = .clear
        button.layer.borderWidth = 0
        button.tintColor = berry
        button.setTitleColor(berry, for: .normal)
    }
}

private final class NBKeySurfaceView: UIView {
    var skin: NBKeyboardSkin = .default {
        didSet { applyAppearance() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 8.5
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: NBKeySurfaceView, _) in
            self.applyAppearance()
        }
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func applyAppearance() {
        guard skin == .default else {
            backgroundColor = .clear
            layer.borderWidth = 0
            layer.shadowOpacity = 0
            return
        }
        let dark = traitCollection.userInterfaceStyle == .dark
        layer.cornerRadius = 12.5
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 2.0
        backgroundColor = DefaultKeys.keyFace
        layer.borderWidth = 0
        layer.shadowOpacity = dark ? 0.28 : 0.13
    }
}

private final class NBKeyButton: UIButton {
    enum Style {
        case regular
        case edit
        case primary
    }

    private let style: Style
    private let aiRimLayer = CAGradientLayer()
    private let aiRimMask = CAShapeLayer()
    private let aiContextDot = CALayer()

    var skin: NBKeyboardSkin = .default {
        didSet { applyAppearance() }
    }
    var isPrimaryProminent: Bool = true {
        didSet {
            guard oldValue != isPrimaryProminent else { return }
            applyAppearance()
        }
    }
    var isEditEngaged: Bool = false {
        didSet {
            guard oldValue != isEditEngaged else { return }
            UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.applyAppearance()
            }
        }
    }
    /// 输入框非空时为 true，AI 按钮呈现微光挂载上下文指示态
    var hasAIContext: Bool = false {
        didSet {
            guard oldValue != hasAIContext else { return }
            applyAppearance()
        }
    }

    override var isEnabled: Bool {
        didSet {
            guard oldValue != isEnabled else { return }
            UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.applyAppearance()
            }
        }
    }

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = 11
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.shadowOffset = CGSize(width: 0, height: 1.5)
        layer.shadowRadius = 1.5
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: NBKeyButton, _) in
            self.applyAppearance()
        }

        if style == .edit {
            aiRimLayer.colors = [
                UIColor(red: 0.22, green: 0.72, blue: 0.98, alpha: 1.0).cgColor,
                UIColor(red: 0.44, green: 0.36, blue: 0.96, alpha: 1.0).cgColor,
                UIColor(red: 0.88, green: 0.38, blue: 0.85, alpha: 1.0).cgColor,
            ]
            aiRimLayer.startPoint = CGPoint(x: 0, y: 0)
            aiRimLayer.endPoint = CGPoint(x: 1, y: 1)
            aiRimMask.fillColor = UIColor.clear.cgColor
            aiRimMask.strokeColor = UIColor.white.cgColor
            aiRimMask.lineWidth = 1.25
            aiRimLayer.mask = aiRimMask
            layer.addSublayer(aiRimLayer)

            aiContextDot.cornerRadius = 2.5
            aiContextDot.backgroundColor = UIColor(red: 0.44, green: 0.36, blue: 0.96, alpha: 1.0).cgColor
            aiContextDot.isHidden = true
            layer.addSublayer(aiContextDot)
        }

        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let iv = imageView { bringSubviewToFront(iv) }
        if let tl = titleLabel { bringSubviewToFront(tl) }
        if style == .edit {
            aiRimLayer.frame = bounds
            let inset = bounds.insetBy(dx: 0.7, dy: 0.7)
            aiRimMask.path = UIBezierPath(roundedRect: inset, cornerRadius: max(4, layer.cornerRadius - 0.5)).cgPath
            aiContextDot.frame = CGRect(x: bounds.width - 9, y: 5, width: 5, height: 5)
        }
    }

    override var isHighlighted: Bool {
        didSet {
            let scale: CGFloat = isHighlighted ? 0.955 : 1.0
            UIView.animate(withDuration: 0.11, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.transform = CGAffineTransform(scaleX: scale, y: scale)
                self.alpha = self.isHighlighted ? 0.90 : 1.0
            }
        }
    }

    private func applyAppearance() {
        let dark = traitCollection.userInterfaceStyle == .dark
        layer.cornerRadius = skin == .jellyDragon ? 14 : (skin == .azeroth ? 11 : 12.5)
        layer.shadowColor = UIColor.black.cgColor
        imageView?.tintColor = nil

        RoseKeys.dress(self, skin)
        if style == .edit {
            aiRimLayer.isHidden = (skin != .default || isEditEngaged)
            // 去掉零碎角落圆点，改用柔和的整键微光底色表达「已挂载输入框上下文」
            aiContextDot.isHidden = true
        }
        if skin == .jellyDragon {
            let prominent = (style == .primary && isPrimaryProminent && isEnabled) || isEditEngaged
            if prominent {
                setTitleColor(UIColor(red: 0.64, green: 0.05, blue: 0.25, alpha: 1), for: .normal)
            }
            setTitleColor(RoseKeys.berry.withAlphaComponent(0.42), for: .disabled)
            layer.shadowColor = UIColor(red: 0.64, green: 0.18, blue: 0.34, alpha: 1).cgColor
            layer.shadowOpacity = prominent ? 0.58 : 0.20
            layer.shadowRadius = prominent ? 5 : 2
            return
        }
        setTitleColor(nil, for: .disabled)

        if skin == .azeroth {
            let prominent = (style == .primary && isPrimaryProminent && isEnabled) || isEditEngaged
            let keys = FishKeys.finish(traitCollection)
            FishKeys.dress(self, image: prominent ? keys.send : keys.regular, tint: prominent ? keys.sendInk : FishKeys.ink)
            setTitleColor(FishKeys.ink.withAlphaComponent(0.38), for: .disabled)
            if style == .edit && !prominent { tintColor = FishKeys.edit }
            layer.shadowOpacity = 0.065
            layer.shadowRadius = 1
            return
        }

        // 默认皮肤：原生现代大圆角微浮键帽质感（柔和散射阴影，有空气感不死板）
        let keyShadow: Float = dark ? 0.28 : 0.13

        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 2.0
        layer.borderWidth = 0
        layer.borderColor = UIColor.clear.cgColor

        switch style {
        case .regular:
            backgroundColor = DefaultKeys.keyFace
            tintColor = DefaultKeys.ink
            setTitleColor(DefaultKeys.ink, for: .normal)
            layer.shadowOpacity = keyShadow

        case .edit:
            let aiAccent = UIColor(red: 0.42, green: 0.36, blue: 0.88, alpha: 1.0)
            let aiLightTint = UIColor(red: 0.70, green: 0.65, blue: 0.98, alpha: 1.0)
            if isEditEngaged {
                backgroundColor = aiAccent
                tintColor = .white
                setTitleColor(.white, for: .normal)
                layer.shadowColor = aiAccent.cgColor
                layer.shadowOffset = CGSize(width: 0, height: 2)
                layer.shadowRadius = 5
                layer.shadowOpacity = 0.24
            } else {
                // 极简克制的 AI 键：去掉彩虹边框，空框时纯净融入键帽，有字时仅轻染一抹柔紫底色
                backgroundColor = hasAIContext
                    ? (dark ? aiAccent.withAlphaComponent(0.18) : aiAccent.withAlphaComponent(0.08))
                    : DefaultKeys.keyFace
                let fg = dark ? (hasAIContext ? .white : aiLightTint) : aiAccent
                tintColor = fg
                setTitleColor(fg, for: .normal)
                aiRimLayer.opacity = 0
                layer.shadowOpacity = keyShadow
            }

        case .primary:
            if !isEnabled {
                backgroundColor = DefaultKeys.functionFace
                tintColor = DefaultKeys.disabledMutedInk
                setTitleColor(DefaultKeys.disabledMutedInk, for: .normal)
                setTitleColor(DefaultKeys.disabledMutedInk, for: .disabled)
                layer.shadowOpacity = keyShadow * 0.5
            } else if isPrimaryProminent {
                backgroundColor = DefaultKeys.primaryFace
                tintColor = DefaultKeys.primaryInk
                setTitleColor(DefaultKeys.primaryInk, for: .normal)
                layer.shadowOpacity = keyShadow
            } else {
                backgroundColor = DefaultKeys.functionFace
                tintColor = DefaultKeys.ink
                setTitleColor(DefaultKeys.ink, for: .normal)
                layer.shadowOpacity = keyShadow
            }
        }
    }
}

private final class NBTopIconButton: UIButton {
    var skin: NBKeyboardSkin = .default {
        didSet { updateTint() }
    }

    init(symbol: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: NBTopIconButton, _) in
            self.updateTint()
        }
        updateTint()
        setSymbol(symbol)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 44),
            heightAnchor.constraint(equalToConstant: 52)
        ])
    }

    func setSymbol(_ symbol: String) {
        setImage(
            UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)),
            for: .normal
        )
    }

    private func updateTint() {
        RoseKeys.dress(self, skin)
        switch skin {
        case .azeroth:
            FishKeys.dress(self, image: FishKeys.finish(traitCollection).icon)
        case .jellyDragon:
            tintColor = RoseKeys.berry
        case .default:
            tintColor = isHighlighted ? .label : DefaultKeys.mutedInk
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -6, dy: -8).contains(point)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.10, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.91, y: 0.91) : .identity
                self.backgroundColor = self.isHighlighted
                    ? (self.skin == .azeroth
                        ? FishKeys.accent.withAlphaComponent(0.08)
                        : (self.skin == .jellyDragon
                            ? UIColor(red: 0.96, green: 0.64, blue: 0.78, alpha: 0.18)
                            : UIColor.label.withAlphaComponent(0.06)))
                    : .clear
                self.updateTint()
            }
        }
    }
}

/// 左上角精工引擎微胶囊（去掉生硬工程绿点，参考 iOS 原生仪表标签，克制轻盈）
private final class NBModeChipButton: UIButton {
    var skin: NBKeyboardSkin = .default {
        didSet { applyAppearance() }
    }
    var onForgivingTap: (() -> Void)?
    private var tapSuppressed = false

    func suppressNextTap() {
        tapSuppressed = true
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        contentEdgeInsets = UIEdgeInsets(top: 5, left: 9, bottom: 5, right: 9)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: NBModeChipButton, _) in
            self.applyAppearance()
        }
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(symbol: String, title: String) {
        setImage(
            UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)),
            for: .normal
        )
        setTitle(" " + title, for: .normal)
    }

    func configureIconOnly(symbol: String) {
        setImage(
            UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)),
            for: .normal
        )
        setTitle(nil, for: .normal)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -10, dy: -12).contains(point)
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
            if let pt = touches.first?.location(in: self), bounds.insetBy(dx: -28, dy: -28).contains(pt) {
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
            UIView.animate(withDuration: 0.10, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
                self.alpha = self.isHighlighted ? 0.72 : 1.0
            }
        }
    }

    private func applyAppearance() {
        RoseKeys.dress(self, skin)
        let isIconOnly = (currentTitle ?? "").isEmpty
        if isIconOnly {
            contentEdgeInsets = UIEdgeInsets(top: 14, left: 10, bottom: 14, right: 10)
            layer.cornerRadius = 10
        } else {
            contentEdgeInsets = skin == .jellyDragon ? UIEdgeInsets(top: 10, left: 13, bottom: 10, right: 13)
                                                    : UIEdgeInsets(top: 5, left: 9, bottom: 5, right: 9)
            layer.cornerRadius = 12
        }
        if skin == .jellyDragon { return }
        if skin == .azeroth {
            FishKeys.dress(self, image: FishKeys.finish(traitCollection).icon)
            return
        }
        layer.borderWidth = 0
        backgroundColor = isIconOnly ? .clear : DefaultKeys.chipFace
        tintColor = DefaultKeys.mutedInk
        setTitleColor(DefaultKeys.mutedInk, for: .normal)
    }
}

/// 中央画布呼吸引力邀请焦点：
/// - 待机态：文字背后/中心一团克制通透的小型七彩光晕（极缓呼吸与微旋，纯 GPU 合成层 0 CPU 占用）+ 柔和「按住说话」
/// - 互动/反馈态：平滑收敛为克制单行状态提示，把舞台完全让给手指下绽放的大光晕
private final class NBInvitePromptView: UIView {
    enum ConnectionState {
        case online
        case connecting
        case offline
    }

    private let idleContainer = UIView()
    private let miniHaloView = NBMiniRainbowHaloView()
    weak var fish: NBMurlocView?
    private let leftMeter = FishMeter()
    private let rightMeter = FishMeter()
    private let dragon = NBDragonView()
    private let idleTitleLabel = UILabel()
    private let idleTouchIcon = UIImageView()

    private let statusStack = UIStackView()
    private let statusIcon = UIImageView()
    private let statusLabel = UILabel()

    private var isBreathing = false
    private var connectionState: ConnectionState = .online
    private var activity: NBDragonView.Mood = .resting
    private var suspended = false
    private var idleTitleSuppressed = false
    private var skin: NBKeyboardSkin = .default

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        isUserInteractionEnabled = false

        idleContainer.translatesAutoresizingMaskIntoConstraints = false

        miniHaloView.translatesAutoresizingMaskIntoConstraints = false
        miniHaloView.isHidden = true
        idleContainer.addSubview(miniHaloView)

        dragon.translatesAutoresizingMaskIntoConstraints = false
        dragon.isHidden = true
        addSubview(dragon)

        idleTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        idleTitleLabel.attributedText = NSAttributedString(
            string: "按住说话",
            attributes: [
                .font: UIFont.systemFont(ofSize: 15.5, weight: .medium),
                .kern: 1.0
            ]
        )
        idleTitleLabel.textAlignment = .center
        idleContainer.addSubview(idleTitleLabel)

        idleTouchIcon.translatesAutoresizingMaskIntoConstraints = false
        idleTouchIcon.contentMode = .scaleAspectFit
        idleTouchIcon.image = UIImage(
            systemName: "hand.tap",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 23, weight: .ultraLight)
        )
        idleTouchIcon.isHidden = true
        idleContainer.addSubview(idleTouchIcon)

        // 状态反馈态（单行精炼提示）
        statusStack.axis = .horizontal
        statusStack.alignment = .center
        statusStack.spacing = 6
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusStack.alpha = 0

        statusIcon.contentMode = .scaleAspectFit
        statusLabel.font = .systemFont(ofSize: 14.5, weight: .medium)
        statusLabel.textAlignment = .center
        statusStack.addArrangedSubview(leftMeter)
        statusStack.addArrangedSubview(statusIcon)
        statusStack.addArrangedSubview(statusLabel)
        statusStack.addArrangedSubview(rightMeter)

        addSubview(idleContainer)
        addSubview(statusStack)

        NSLayoutConstraint.activate([
            idleContainer.topAnchor.constraint(equalTo: topAnchor),
            idleContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
            idleContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            idleContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            idleContainer.widthAnchor.constraint(equalToConstant: 160),
            idleContainer.heightAnchor.constraint(equalToConstant: 96),

            miniHaloView.centerXAnchor.constraint(equalTo: idleContainer.centerXAnchor),
            miniHaloView.centerYAnchor.constraint(equalTo: idleContainer.centerYAnchor),
            miniHaloView.widthAnchor.constraint(equalToConstant: 152),
            miniHaloView.heightAnchor.constraint(equalToConstant: 86),

            dragon.centerXAnchor.constraint(equalTo: idleContainer.centerXAnchor),
            dragon.centerYAnchor.constraint(equalTo: idleContainer.centerYAnchor, constant: -13),
            dragon.widthAnchor.constraint(equalToConstant: 244),
            dragon.heightAnchor.constraint(equalToConstant: 130),

            idleTitleLabel.centerXAnchor.constraint(equalTo: idleContainer.centerXAnchor),
            idleTitleLabel.centerYAnchor.constraint(equalTo: idleContainer.centerYAnchor),

            idleTouchIcon.centerXAnchor.constraint(equalTo: idleContainer.centerXAnchor),
            idleTouchIcon.centerYAnchor.constraint(equalTo: idleContainer.centerYAnchor),

            statusStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: NBInvitePromptView, _) in
            self.applyColors()
        }
        updateIdleTitleText()
        applyColors()
        showIdleInvite()
    }

    func setSkin(_ newSkin: NBKeyboardSkin) {
        guard skin != newSkin else {
            applyColors()
            return
        }
        skin = newSkin
        // 待机态保持画布绝对纯净，不再长期显示橘色光晕
        miniHaloView.isHidden = true
        leftMeter.isHidden = true
        rightMeter.isHidden = true
        let rose = newSkin == .jellyDragon
        dragon.show(rose && !suspended)
        fish?.show(newSkin == .azeroth && !suspended)
        updatePet()
        let offset: CGFloat = rose ? 59 : (skin == .azeroth ? 61 : 0)
        idleTitleLabel.transform = CGAffineTransform(translationX: 0, y: offset)
        statusStack.transform = idleTitleLabel.transform
        updateIdleTitleText()
        applyColors()
        if isBreathing {
            stopBreathing()
            startBreathing()
        }
    }

    func setPalette(_ palette: NBVoicePalette) {
        miniHaloView.palette = palette
    }

    private func updateIdleTitleText() {
        let useMinimalTouchIcon = (skin == .default && connectionState == .online)
        idleTouchIcon.isHidden = !useMinimalTouchIcon
        idleTitleLabel.isHidden = useMinimalTouchIcon

        let text: String
        switch connectionState {
        case .online:
            switch skin {
            case .azeroth: text = "按住说话"
            case .jellyDragon: text = "按住轻声说"
            case .default: text = "按住说话"
            }
        case .connecting:
            switch skin {
            case .azeroth: text = "正在连接…"
            case .jellyDragon: text = "正在连接…"
            case .default: text = "连接中…"
            }
        case .offline:
            text = "未连接服务"
        }
        let size: CGFloat = (skin == .azeroth) ? 15 : 15.5
        let kern: CGFloat = (skin == .azeroth) ? 1.1 : (skin == .jellyDragon ? 1.3 : 1.0)
        idleTitleLabel.attributedText = NSAttributedString(
            string: text,
            attributes: [
                .font: UIFont.systemFont(ofSize: size, weight: .medium),
                .kern: kern
            ]
        )
    }

    func setConnectionState(_ state: ConnectionState) {
        guard connectionState != state else { return }
        connectionState = state
        updatePet()
        updateIdleTitleText()
        applyColors()
        if state == .offline {
            stopBreathing()
        } else if idleContainer.alpha > 0.5 {
            startBreathing()
        }
    }

    private func applyColors() {
        miniHaloView.state = connectionState
        miniHaloView.setNeedsDisplay()

        switch skin {
        case .azeroth:
            idleTitleLabel.textColor = connectionState == .offline ? .systemRed : FishKeys.ink
        case .jellyDragon:
            idleTitleLabel.textColor = DefaultKeys.jellyIdleTitleInk(online: connectionState == .online)
        case .default:
            idleTitleLabel.textColor = DefaultKeys.idleTitleInk(online: connectionState == .online)
            idleTouchIcon.tintColor = DefaultKeys.idleTouchTint
        }
    }

    func beginConnecting() {
        if skin == .default || connectionState != .offline { setConnectionState(.connecting) }
    }

    func setActivity(_ mood: NBDragonView.Mood, completed: Bool = false) {
        activity = mood
        updatePet(completed: completed)
    }

    private func updatePet(completed: Bool = false) {
        guard skin != .default, !suspended else { return }
        let mood: NBDragonView.Mood
        if connectionState == .offline {
            mood = .offline
        } else if connectionState == .connecting && activity == .resting {
            mood = .searching
        } else {
            mood = activity
        }
        if skin == .azeroth {
            fish?.setMood(mood, completed: completed)
        } else {
            dragon.setMood(mood, completed: completed)
        }
    }

    func sound(_ level: Float) {
        if skin == .jellyDragon { dragon.sound(level) }
        if skin == .azeroth && activity == .listening && !UIAccessibility.isReduceMotionEnabled {
            leftMeter.level(level)
            rightMeter.level(level)
        }
    }

    func suspendPet() {
        suspended = true
        dragon.show(false)
        fish?.show(false)
    }

    func resumePet() {
        suspended = false
        dragon.show(skin == .jellyDragon)
        fish?.show(skin == .azeroth)
        updatePet()
    }

    func setIdleTitleSuppressed(_ suppressed: Bool) {
        guard idleTitleSuppressed != suppressed else { return }
        idleTitleSuppressed = suppressed
        UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.idleTitleLabel.alpha = suppressed ? 0 : 1
        }
    }

    func showIdleInvite() {
        UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.statusStack.alpha = 0
            self.idleContainer.alpha = 1
            self.idleContainer.transform = .identity
            self.idleTitleLabel.alpha = self.idleTitleSuppressed ? 0 : 1
        }
        startBreathing()
    }

    func showStatus(_ text: String, icon: String?, color: UIColor, alpha: CGFloat) {
        stopBreathing()
        if let icon {
            statusIcon.image = UIImage(
                systemName: icon,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
            )
            statusIcon.tintColor = color
            statusIcon.isHidden = false
        } else {
            statusIcon.isHidden = true
        }
        let listening = skin == .azeroth && activity == .listening && icon == nil
        leftMeter.isHidden = !listening
        rightMeter.isHidden = !listening
        statusLabel.text = text
        statusLabel.textColor = skin == .jellyDragon
            ? (color == .systemRed ? RoseKeys.warning : RoseKeys.ink) : color
        if skin == .azeroth {
            statusLabel.textColor = color == .systemRed ? .systemRed : (listening ? FishKeys.accent : FishKeys.ink)
        }

        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.idleContainer.alpha = 0
            self.idleContainer.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            self.statusStack.alpha = self.skin == .default ? alpha : 1
        }
    }

    func startBreathing() {
        isBreathing = true
    }

    func stopBreathing() {
        isBreathing = false
        miniHaloView.layer.removeAnimation(forKey: "nbMiniHaloScale")
        miniHaloView.layer.removeAnimation(forKey: "nbMiniHaloOpacity")
    }
}

private final class FishMeter: UIView {
    private let bars = (0..<5).map { _ in CALayer() }
    private var volume: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        for bar in bars {
            bar.cornerRadius = 1
            layer.addSublayer(bar)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: FishMeter, _) in
            view.updateBarColor()
        }
        updateBarColor()
        level(0)
    }

    private func updateBarColor() {
        let color = FishKeys.accent.resolvedColor(with: traitCollection).cgColor
        for bar in bars { bar.backgroundColor = color }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: CGSize { CGSize(width: 19, height: 18) }

    func level(_ input: Float) {
        volume = max(CGFloat(min(1, max(0, input))), volume * 0.74)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            let weight = CGFloat(3 - abs(2 - i))
            let h = 2 + weight * (1.5 + volume * 3.5)
            bar.frame = CGRect(x: CGFloat(i) * 4.2, y: 9 - h / 2, width: 2, height: h)
        }
        CATransaction.commit()
    }
}

/// 待机态小型七彩光晕（1x 离屏光栅一次绘制，极柔羽化无边界，与按住后的大光晕同源）
private final class NBMiniRainbowHaloView: UIView {
    var state: NBInvitePromptView.ConnectionState = .online
    var palette: NBVoicePalette = .sunset {
        didSet {
            if oldValue != palette { setNeedsDisplay() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentScaleFactor = 1.0
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func softGlow(_ hex: UInt32, peak: CGFloat) -> CGGradient {
        let r = CGFloat((hex >> 16) & 0xFF) / 255
        let g = CGFloat((hex >> 8) & 0xFF) / 255
        let b = CGFloat(hex & 0xFF) / 255
        let color = UIColor(red: r, green: g, blue: b, alpha: 1)
        let stops = [peak, peak * 0.55, peak * 0.14, 0.0].map { color.withAlphaComponent($0).cgColor }
        return CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: stops as CFArray,
            locations: [0, 0.38, 0.74, 1]
        )!
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let dark = traitCollection.userInterfaceStyle == .dark

        func blob(_ hex: UInt32, _ nx: CGFloat, _ ny: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ peak: CGFloat) {
            ctx.saveGState()
            ctx.translateBy(x: rect.minX + nx * rect.width, y: rect.minY + ny * rect.height)
            ctx.scaleBy(x: rx * rect.width, y: ry * rect.height)
            ctx.drawRadialGradient(
                Self.softGlow(hex, peak: peak),
                startCenter: .zero, startRadius: 0,
                endCenter: .zero, endRadius: 1,
                options: []
            )
            ctx.restoreGState()
        }

        switch state {
        case .online:
            // 与当前配色同源的极淡待机柔雾，待机到按住过渡浑然一体
            let p: CGFloat = dark ? 0.18 : 0.14
            let hexes = palette.haloHexes
            let c0 = hexes.count > 0 ? hexes[0] : 0xF59E0B
            let c1 = hexes.count > 1 ? hexes[1] : c0
            let c2 = hexes.count > 2 ? hexes[2] : c1
            blob(c0, 0.36, 0.50, 0.38, 0.42, p)
            blob(c1, 0.52, 0.48, 0.34, 0.40, p * 0.90)
            blob(c2, 0.64, 0.52, 0.34, 0.38, p * 0.70)
        case .connecting:
            blob(0xF59E0B, 0.50, 0.50, 0.42, 0.44, dark ? 0.22 : 0.16)
        case .offline:
            break
        }
    }
}

// MARK: - NBTypingKeyboardDelegate

extension KeyboardViewController: NBTypingKeyboardDelegate {
    func typingKeyboardDidRequestVoiceMode(_ view: NBTypingKeyboardView) {
        setTypingMode(false)
    }

    func typingKeyboardDidRequestOpenSettings(_ view: NBTypingKeyboardView) {
        openHostApp(path: "settings")
    }

    func typingKeyboardDidRequestDismiss(_ view: NBTypingKeyboardView) {
        dismissKeyboard()
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didInsertText text: String) {
        textDocumentProxy.insertText(text)
        updateReturnButtonState()
        typingKeyboardView.updateEnglishContext(beforeInput: textDocumentProxy.documentContextBeforeInput)
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didInsertPairedText text: String, cursorOffset: Int) {
        textDocumentProxy.insertText(text)
        if cursorOffset != 0 {
            textDocumentProxy.adjustTextPosition(byCharacterOffset: cursorOffset)
        }
        updateReturnButtonState()
        typingKeyboardView.updateEnglishContext(beforeInput: textDocumentProxy.documentContextBeforeInput)
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didReplaceWordOfLength length: Int, with text: String) {
        for _ in 0..<length {
            textDocumentProxy.deleteBackward()
        }
        textDocumentProxy.insertText(text)
        updateReturnButtonState()
        typingKeyboardView.updateEnglishContext(beforeInput: textDocumentProxy.documentContextBeforeInput)
    }

    func typingKeyboardDidBackspace(_ view: NBTypingKeyboardView) {
        textDocumentProxy.deleteBackward()
        updateReturnButtonState()
        typingKeyboardView.updateEnglishContext(beforeInput: textDocumentProxy.documentContextBeforeInput)
    }

    func typingKeyboardDidDeleteWord(_ view: NBTypingKeyboardView) {
        guard let before = textDocumentProxy.documentContextBeforeInput, !before.isEmpty else {
            textDocumentProxy.deleteBackward()
            updateReturnButtonState()
            return
        }
        // 向前智能删除一个英文单词、连续空格或最多 4 个中文字符/标点段
        var deleteCount = 0
        var trimmed = before
        if trimmed.last?.isWhitespace == true {
            while trimmed.last?.isWhitespace == true {
                trimmed.removeLast()
                deleteCount += 1
            }
        }
        if let last = trimmed.last {
            if last.isASCII && (last.isLetter || last.isNumber || last == "_") {
                while let c = trimmed.last, c.isASCII && (c.isLetter || c.isNumber || c == "_") {
                    trimmed.removeLast()
                    deleteCount += 1
                }
            } else {
                // 中文按短词块（最多 4 字）回删，避免误删整段
                var cjkCount = 0
                while let c = trimmed.last, !c.isWhitespace, cjkCount < 4 {
                    trimmed.removeLast()
                    deleteCount += 1
                    cjkCount += 1
                    if "，。！？；：、,.!?;:\n".contains(c) { break }
                }
            }
        }
        for _ in 0..<max(1, deleteCount) {
            textDocumentProxy.deleteBackward()
        }
        updateReturnButtonState()
        typingKeyboardView.updateEnglishContext(beforeInput: textDocumentProxy.documentContextBeforeInput)
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didMoveCursorBy offset: Int) {
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        typingKeyboardView.updateEnglishContext(beforeInput: textDocumentProxy.documentContextBeforeInput)
    }

    func typingKeyboardDidReturn(_ view: NBTypingKeyboardView) {
        tapReturn()
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didChangeLayout layout: NBTypingLayout) {
        config.activeTypingLayout = layout
        config.save()
        updateModeLabel()
        if layout == .qwertyEn {
            typingKeyboardView.updateEnglishContext(beforeInput: textDocumentProxy.documentContextBeforeInput)
        }
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didChangeOneHandedMode mode: NBOneHandedMode) {
        config.activeTypingOneHandedMode = mode
        config.save()
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didPasteClipboard text: String) {
        pasteTextFromClipboardBanner(text)
    }

    func typingKeyboardDidBeginSpaceVoice(_ view: NBTypingKeyboardView) {
        guard phase == .idle else { return }
        guard hasFullAccess else {
            typingKeyboardView.updateVoiceRibbon(mode: .hidden, errorNotice: "请开启允许完全访问")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.phase == .idle else { return }
                self.typingKeyboardView.updateVoiceRibbon(mode: .hidden)
            }
            return
        }
        preRollSamples.removeAll()
        maxLevelInSession = 0
        agc.reset()
        tail.reset()
        recordingIntent = .dictate
        bridge.startCapture()
        promoteArmingToListening()
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didUpdateSpaceVoiceCancelling cancelling: Bool) {
        guard phase == .listening || phase == .cancelling else { return }
        transition(to: cancelling ? .cancelling : .listening)
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didEndSpaceVoiceCancelled cancelled: Bool) {
        if cancelled || phase == .cancelling {
            cancelListening(silent: false)
        } else if phase == .listening {
            finishListening()
        } else {
            typingKeyboardView.updateVoiceRibbon(mode: .hidden)
        }
    }
}

/// 空白区域透传触摸事件的容器：确保顶栏空白处也能直接按下触发说话
private final class NBPassthroughStackView: UIStackView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

private final class NBPassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}
