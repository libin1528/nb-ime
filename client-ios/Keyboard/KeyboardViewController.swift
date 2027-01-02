import UIKit

/// 语音画布与补充打字键盘共用一套收音、AI 和恢复状态。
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
    private var agc = AudioPreprocess.SoftAGC()
    private var voiceActivity = AudioPreprocess.VoiceActivity()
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
                setVoiceNotice(nil)
            }
        }
    }
    private struct Destination: Equatable {
        let document: UUID?
        let before: String?
        let after: String?
        let selected: String?
        init(_ proxy: UITextDocumentProxy) {
            document = NBKeyboardDocumentID(proxy)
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
    private var proposalNoticeReset: DispatchWorkItem?

    // UI 元素
    private let azerothBackdrop = NBMurlocView()
    private let jellyDragonBackdrop = NBJellyDragonBackdropView()
    private let haloView = NBAntigravityHaloView()
    private let voiceTopBar = NBPassthroughStackView()
    private let voiceStageView = UIView()
    private let voiceBottomBar = UIStackView()
    private var voiceHeaderHeight: NSLayoutConstraint!
    private var voiceClipboardCenterY: NSLayoutConstraint!
    private var voiceBottomHeight: NSLayoutConstraint!
    private var voiceBottomInset: NSLayoutConstraint!
    private var promptCenterY: NSLayoutConstraint!
    private var transcriptCenterY: NSLayoutConstraint!
    private let modeChipButton = NBModeChipButton()
    private let previewLabel = UILabel()
    private let stageTranscript = UILabel()
    // 等待网络时仍可操作，独立于会淡出的语音顶栏与打字键盘候选栏。
    private let voiceNoticeButton = UIButton(type: .system)
    private var voiceNotice: String?
    private var noticeCenterX: NSLayoutConstraint!
    private var noticeCenterY: NSLayoutConstraint!
    private let voiceClipboardBanner = NBClipboardBannerView()
    private let topDeleteButton = NBTopIconButton(symbol: "delete.left")
    private let dismissButton = NBTopIconButton(symbol: "chevron.down")
    private let mainVoiceStringRibbon = NBVoiceParticleRibbonView()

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
    private var keyboardVisible = false
    private var hostInBackground = false
    private var temporaryTypingMode = false
    private var hostInput: HostInput?
    private var pendingDraft: (anchor: Int, layout: NBTypingLayout, expires: Date, restore: () -> Void)?
    private var draftExpiry: DispatchWorkItem?

    /// 只记录输入框的身份与特征，不缓存输入内容。
    private struct HostInput: Equatable {
        let document: UUID?
        let numberPad: Bool
        let sensitive: Bool
        let english: Bool
        let allowsCapitalization: Bool

        @MainActor init(_ proxy: UITextDocumentProxy) {
            document = NBKeyboardDocumentID(proxy)
            let type = proxy.keyboardType ?? .default
            let content: UITextContentType? = proxy.textContentType ?? nil
            switch type {
            case .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad:
                numberPad = true
            default:
                numberPad = false
            }
            sensitive = (proxy.isSecureTextEntry ?? false)
                || content == .password || content == .newPassword || content == .oneTimeCode
                || content == .creditCardNumber || content == .creditCardSecurityCode
            // 数字面板底部的「ABC」也应能直接进入英文，且不覆盖用户的中文布局。
            english = numberPad || sensitive || type == .emailAddress || type == .URL || type == .asciiCapable
                || content == .emailAddress || content == .URL || content == .username
            allowsCapitalization = !english && proxy.autocapitalizationType != UITextAutocapitalizationType.none
        }
    }

    // 顶部轻结果气泡 + 记忆/使用习惯修改确认卡（仅记忆/习惯变动时浮现，且底栏 AI 键始终露在外面可继续按住互动）
    private let aiToastBubble = NBAIToastBubbleView()
    private let memoryProposalView = NBMemoryProposalView()
    private var pendingProposal: NBAILearningProposal?
    private var isMemoryProposalVisible: Bool { pendingProposal != nil }
    private var activeAIRequestId: UUID?

    private let standardImpact = UIImpactFeedbackGenerator(style: .medium)
    private var impactMedium: UIImpactFeedbackGenerator {
        config.keyboardFeedback == .light ? impactLight : standardImpact
    }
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
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(hostWillResignActive),
                           name: .NSExtensionHostWillResignActive, object: nil)
        center.addObserver(self, selector: #selector(hostDidEnterBackground),
                           name: .NSExtensionHostDidEnterBackground, object: nil)
        center.addObserver(self, selector: #selector(hostDidBecomeActive),
                           name: .NSExtensionHostDidBecomeActive, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        keyboardVisible = true
        hostInBackground = false
        bridge.setHostVisible(true)
        config = NBConfig.load()
        NBPersonalLexiconIndex.shared.reloadIfNeededAsync()
        typingKeyboardView.applyConfig(config)
        UIView.performWithoutAnimation {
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
            if !isTypingMode { setPreview("请开启「允许完全访问」", isMuted: true) }
        } else if !isTypingMode {
            connectASRIfNeeded()
            bridge.warmUp()
        }
        if phase == .idle {
            invitePromptView.showIdleInvite()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if !hostInBackground, pendingDraft == nil { captureDraftIfNeeded() }
        keyboardVisible = false
        hostInput = nil
        cancelClearAll()
        stopDeleteRepeat()
        armingWorkItem?.cancel()
        armingWorkItem = nil
        activeAIRequestId = nil
        typingNoticeReset?.cancel()
        aiToastBubble.dismiss(animated: false)
        feedbackResetWorkItem?.cancel()
        feedbackResetWorkItem = nil
        clearProposalNotice()
        pendingFinalTaskId = nil
        preRollSamples.removeAll()
        haloView.fadeOutTrail()
        if phase == .listening || phase == .cancelling || phase == .arming {
            cancelListening(silent: true)
        } else {
            transition(to: .idle)
        }
        currentTaskId = nil
        setPreview("")
        deliveryID = nil
        destination = nil
        waitingForNetwork = false
        asr.stop()
        bridge.setHostVisible(false)
        voiceClipboardBanner.hideBanner(animated: false)
        typingKeyboardView.clipboardBanner.hideBanner(animated: false)
        haloView.stopAnimating()
        invitePromptView.suspendPet()
        typingKeyboardView.resetComposition()
        NBRimeInputEngine.releaseMemoryIfIdle()
    }

    // 只在内存中短暂保留组字。离开前、回来后都需核对同一普通输入框和光标上下文。
    private func discardDraft() {
        draftExpiry?.cancel()
        draftExpiry = nil
        pendingDraft = nil
    }

    private func captureDraftIfNeeded() {
        guard isTypingMode, typingKeyboardView.hasPendingChinese else { return }
        guard hostInput?.sensitive == false, hostInput?.numberPad == false,
              let anchor = typingKeyboardInsertionAnchor(typingKeyboardView, after: ""),
              let restore = typingKeyboardView.makeDraftRestore() else { return }
        discardDraft()
        pendingDraft = (anchor, typingKeyboardView.layout, Date().addingTimeInterval(120), restore)
        let expiry = DispatchWorkItem { [weak self] in self?.discardDraft() }
        draftExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: expiry)
    }

    private func restoreDraftIfPossible(for input: HostInput) {
        guard let draft = pendingDraft else { return }
        guard draft.expires > Date(), !input.sensitive, !input.numberPad,
              isTypingMode, !typingKeyboardView.hasPendingChinese else {
            discardDraft()
            return
        }
        guard input.document != nil else { return }
        discardDraft()
        guard typingKeyboardInsertionAnchor(typingKeyboardView, after: "") == draft.anchor else { return }
        if typingKeyboardView.layout != draft.layout { typingKeyboardView.setLayout(draft.layout) }
        draft.restore()
    }

    // 短暂失焦时先取快照。若没有进入后台，继续用原会话。
    @objc private func hostWillResignActive() {
        guard keyboardVisible, !hostInBackground else { return }
        if typingKeyboardView.hasPendingChinese { captureDraftIfNeeded() }
        else { NBRimeInputEngine.releaseMemoryIfIdle() }
    }

    // 宿主进入后台时不一定会收起键盘。挂起前同步关库，旧的候选索引不能带入新会话。
    @objc private func hostDidEnterBackground() {
        guard keyboardVisible, !hostInBackground else { return }
        if pendingDraft == nil { captureDraftIfNeeded() }
        hostInBackground = true
        stopDeleteRepeat()
        cancelClearAll()
        typingKeyboardView.resetComposition()
        NBRimeInputEngine.releaseMemoryIfIdle()
    }

    @objc private func hostDidBecomeActive() {
        hostInBackground = false
        guard keyboardVisible else { return }
        applyHostInputContextIfNeeded()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        guard !hostInBackground else { return }
        if let tick = clearAllNextTick {
            clearAllNextTick = nil
            clearAllFallbackWorkItem?.cancel()
            clearAllFallbackWorkItem = nil
            DispatchQueue.main.async(execute: tick)
            return
        }
        guard keyboardVisible else { return }
        typingKeyboardView.checkQuickActionContext()
        let previousInput = hostInput
        applyHostInputContextIfNeeded()
        updateReturnButtonState()
        refreshClipboardBanners()
        if isTypingMode && previousInput == hostInput {
            typingKeyboardView.updateEnglishContext(beforeInput: textDocumentProxy.documentContextBeforeInput)
        }
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        if keyboardVisible, isTypingMode { typingKeyboardView.checkQuickActionContext() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutVoiceBars()
        invitePromptView.updateStatusPosition()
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

    /// 只在进入输入框时选择面板，同一输入框内尊重用户之后的手动切换。
    private func applyHostInputContextIfNeeded() {
        guard keyboardVisible, !hostInBackground else { return }
        let input = HostInput(textDocumentProxy)
        typingKeyboardView.setInputTraits(sensitive: input.sensitive, allowsCapitalization: input.allowsCapitalization)
        if input.sensitive || input.numberPad { discardDraft() }
        // 不因宿主焦点变化取消听写，回到空闲状态后再适配。
        guard phase == .idle, !isMemoryProposalVisible else {
            if input.sensitive, typingKeyboardView.hasPendingChinese { typingKeyboardView.resetComposition() }
            return
        }
        defer { restoreDraftIfPossible(for: input) }
        // 大写、邮箱等提示可以在同一输入框内瞬变，不能因此清空组字或覆盖用户手动选的键面。
        if let previous = hostInput, previous.sensitive == input.sensitive,
           previous.numberPad == input.numberPad,
           (input.document == nil || previous.document == input.document || previous.document == nil) {
            if input.document != nil { hostInput = input }
            return
        }
        hostInput = input
        let needsTyping = config.activeTypingAutoSwitchContext && (input.sensitive || input.numberPad)
        if needsTyping && !isTypingMode {
            setTypingMode(true, temporary: true)
        } else if !needsTyping && temporaryTypingMode {
            setTypingMode(false)
        } else if isTypingMode {
            typingKeyboardView.resetComposition()
            configureTypingLayout(for: input)
        }
    }

    private func configureTypingLayout(for input: HostInput) {
        let automatic = config.activeTypingAutoSwitchContext
        let layout = automatic && input.english ? NBTypingLayout.qwertyEn : config.activeTypingLayout
        typingKeyboardView.setLayout(layout, numberPad: automatic && input.numberPad)
        typingKeyboardView.updateEnglishContext(beforeInput: textDocumentProxy.documentContextBeforeInput)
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
        view.isOpaque = false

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
            topMiddleHost.heightAnchor.constraint(equalToConstant: 44),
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

        // 琴谱固定在顶栏，画布中央只显示真实的流式草稿，不承接触摸。
        stageTranscript.translatesAutoresizingMaskIntoConstraints = false
        stageTranscript.isUserInteractionEnabled = false
        stageTranscript.font = previewLabel.font
        stageTranscript.textAlignment = .center
        stageTranscript.lineBreakMode = .byTruncatingHead
        stageTranscript.textColor = DefaultKeys.ink
        stageTranscript.isHidden = true
        voiceStage.addSubview(stageTranscript)
        transcriptCenterY = stageTranscript.centerYAnchor.constraint(equalTo: voiceStage.centerYAnchor)
        NSLayoutConstraint.activate([
            stageTranscript.leadingAnchor.constraint(equalTo: voiceStage.leadingAnchor, constant: 18),
            stageTranscript.trailingAnchor.constraint(equalTo: voiceStage.trailingAnchor, constant: -18),
            transcriptCenterY,
        ])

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
        bottomBar.spacing = 6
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
        for button in punctButtons { button.heightAnchor.constraint(equalTo: punctContainer.heightAnchor).isActive = true }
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
        editButton.accessibilityLabel = "AI 助手，按住说话"
        spaceButton.accessibilityLabel = "空格"
        keyWidth(editButton, preferred: 78, minimum: 60, priority: 998)
        editButton.addTarget(self, action: #selector(editTouchDown(_:with:)), for: .touchDown)
        editButton.addTarget(self, action: #selector(editTouchDrag(_:with:)), for: [.touchDragInside, .touchDragOutside])
        editButton.addTarget(self, action: #selector(editTouchUp(_:with:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        // 最右下角黄金终结位：宽裕舒适的发送/换行主按钮
        returnButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        keyWidth(returnButton, preferred: NBKeyboardMetrics.returnWidth, minimum: 56, priority: 997)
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
        mainVoiceStringRibbon.showsCancelLabel = false  // 语音画布已有「松手取消」，完整键盘仍由琴谱提示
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

        voiceNoticeButton.isHidden = true
        voiceNoticeButton.translatesAutoresizingMaskIntoConstraints = false
        voiceNoticeButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        voiceNoticeButton.titleLabel?.numberOfLines = 2
        voiceNoticeButton.titleLabel?.textAlignment = .center
        voiceNoticeButton.titleLabel?.lineBreakMode = .byCharWrapping
        voiceNoticeButton.addTarget(self, action: #selector(cancelPendingVoice), for: .touchUpInside)
        view.addSubview(voiceNoticeButton)
        noticeCenterX = voiceNoticeButton.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        noticeCenterY = voiceNoticeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor)
        let metrics = NBKeyboardMetrics(height: view.bounds.height)
        voiceTopBar.isLayoutMarginsRelativeArrangement = true
        voiceTopBar.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: -metrics.toolbarOffsetY * 2, right: 0)
        voiceHeaderHeight = topBar.heightAnchor.constraint(equalToConstant: metrics.headerHeight)
        voiceClipboardCenterY = voiceClipboardBanner.centerYAnchor.constraint(equalTo: topBar.centerYAnchor, constant: metrics.toolbarOffsetY)
        voiceBottomHeight = bottomBar.heightAnchor.constraint(equalToConstant: metrics.bottomKeyHeight)
        voiceBottomInset = bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -metrics.bottomInset)

        NSLayoutConstraint.activate([
            mainVoiceStringRibbon.topAnchor.constraint(equalTo: topBar.topAnchor),
            mainVoiceStringRibbon.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            mainVoiceStringRibbon.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            mainVoiceStringRibbon.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),

            noticeCenterX, noticeCenterY,
            voiceNoticeButton.heightAnchor.constraint(equalToConstant: 44),
            voiceNoticeButton.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 60),
            voiceNoticeButton.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -60),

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

            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: NBKeyboardMetrics.sideInset),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -NBKeyboardMetrics.sideInset),
            voiceHeaderHeight,

            // 剪贴板胶囊直接锚定在屏幕绝对水平正中，与 26 键 / 九宫格 100% 像素对齐不跳动
            voiceClipboardBanner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            voiceClipboardCenterY,
            voiceClipboardBanner.heightAnchor.constraint(equalToConstant: NBKeyboardMetrics.clipboardHeight),

            voiceStage.topAnchor.constraint(equalTo: view.topAnchor),
            voiceStage.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            voiceStage.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            invitePromptView.centerXAnchor.constraint(equalTo: voiceStage.centerXAnchor),
            invitePromptView.widthAnchor.constraint(equalTo: voiceStage.widthAnchor, constant: -36),

            touchControl.topAnchor.constraint(equalTo: voiceStage.topAnchor),
            touchControl.bottomAnchor.constraint(equalTo: voiceStage.bottomAnchor),
            touchControl.leadingAnchor.constraint(equalTo: voiceStage.leadingAnchor),
            touchControl.trailingAnchor.constraint(equalTo: voiceStage.trailingAnchor),

            bottomBar.topAnchor.constraint(equalTo: voiceStage.bottomAnchor),
            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: NBKeyboardMetrics.sideInset),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -NBKeyboardMetrics.sideInset),
            voiceBottomInset,
            voiceBottomHeight,
        ])

        promptCenterY = invitePromptView.centerYAnchor.constraint(equalTo: voiceStage.centerYAnchor)
        promptCenterY.priority = .defaultHigh
        promptCenterY.isActive = true
        invitePromptView.centerYAnchor.constraint(lessThanOrEqualTo: voiceStage.bottomAnchor, constant: -18).isActive = true

        bridge.attach(to: view)
    }

    private func layoutVoiceBars() {
        let metrics = NBKeyboardMetrics(height: view.bounds.height)
        voiceHeaderHeight.constant = metrics.headerHeight
        voiceTopBar.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: -metrics.toolbarOffsetY * 2, right: 0)
        voiceClipboardCenterY.constant = metrics.toolbarOffsetY
        voiceBottomHeight.constant = metrics.bottomKeyHeight
        voiceBottomInset.constant = -metrics.bottomInset
        // 手势区保留整块画布，默认皮肤的图标和两行听写反馈在上下栏之间居中。
        let center = metrics.headerHeight / 2
        promptCenterY.constant = config.activeSkin == .default ? center : 16
        transcriptCenterY.constant = config.activeSkin == .default ? center - 14 : -10
        if !voiceNoticeButton.isHidden { noticeCenterY.constant = isMemoryProposalVisible ? 28 - center : 0 }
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
        btn.addAction(UIAction { [weak self] _ in
            self?.textDocumentProxy.insertText(punct)
            self?.updateReturnButtonState()
            if self?.config.haptics == true { self?.impactSoft.impactOccurred() }
        }, for: .touchUpInside)
        punctButtons.append(btn)
        return btn
    }

    private func applySkin(_ skin: NBKeyboardSkin) {
        view.backgroundColor = .clear
        view.isOpaque = false
        azerothBackdrop.isHidden = isTypingMode || (skin != .azeroth)
        jellyDragonBackdrop.isHidden = isTypingMode || (skin != .jellyDragon)
        jellyDragonBackdrop.setNeedsDisplay()
        haloView.skin = skin
        invitePromptView.setSkin(skin)
        modeChipButton.skin = skin
        voiceClipboardBanner.skin = skin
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
                button.titleLabel?.transform = DefaultKeys.punctuationOffset(button.currentTitle)
            } else {
                button.titleLabel?.transform = .identity
            }
        }
        nextKeyboardButton.skin = skin
        spaceButton.skin = skin
        editButton.skin = skin
        returnButton.skin = skin

        // AI 的操作与标记不随皮肤改变。角色键帽保留原有文字和材质。
        let iconSpace = skin == .default
        spaceButton.setTitle(iconSpace ? nil : "空格", for: .normal)
        spaceButton.setImage(iconSpace ? UIImage(
            systemName: "space", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        )?.withRenderingMode(.alwaysTemplate) : nil, for: .normal)
        if iconSpace {
            for btn in punctButtons { btn.setTitleColor(DefaultKeys.ink, for: .normal) }
        }
        layoutVoiceBars()
        applyPreviewColor()
        if phase != .idle { updateVoiceIndicators() }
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

    private func setTypingMode(_ typing: Bool, temporary: Bool = false) {
        guard isTypingMode != typing else { return }
        discardDraft()
        isTypingMode = typing
        temporaryTypingMode = typing && temporary
        typingNoticeReset?.cancel()

        if typing {
            let input = HostInput(textDocumentProxy)
            hostInput = input
            if isMemoryProposalVisible { hideMemoryProposal(animated: false) }
            aiToastBubble.dismiss(animated: false)
            if phase == .listening || phase == .cancelling || phase == .arming {
                cancelListening(silent: true)
            }
            // 打字模式下暂停并释放宠物动画帧，给拼音词库腾出键盘扩展内存空间，同时断开空闲 ASR 长连接省电
            haloView.stopAnimating()
            invitePromptView.suspendPet()
            if phase == .idle {
                bridge.releaseAudio()
                asr.stop()
            }
            typingKeyboardView.applyConfig(config)
            typingKeyboardView.setInputTraits(sensitive: input.sensitive, allowsCapitalization: input.allowsCapitalization)
            configureTypingLayout(for: input)
        } else {
            typingKeyboardView.resetComposition()
            NBRimeInputEngine.releaseMemoryIfIdle()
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
        voiceStageView.isHidden = typing
        voiceBottomBar.isHidden = typing
        haloView.isHidden = typing
        azerothBackdrop.isHidden = typing || (config.activeSkin != .azeroth)
        jellyDragonBackdrop.isHidden = typing || (config.activeSkin != .jellyDragon)
        typingKeyboardView.isHidden = !typing
        if !typing { typingKeyboardView.updateVoiceRibbon(mode: .hidden) }
        updateVoiceIndicators()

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
        let hasPreview = !(previewLabel.text ?? "").isEmpty || voiceNotice != nil
        let shouldShow = !isTypingMode && !isMemoryProposalVisible && !aiToastBubble.isShowing && phase == .idle && feedbackResetWorkItem == nil && !hasPreview && voiceClipboardBanner.isShowingPrompt
        voiceClipboardBanner.alpha = shouldShow ? 1 : 0
        voiceClipboardBanner.isUserInteractionEnabled = shouldShow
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

    private func cancelClearAll() {
        clearAllGeneration &+= 1
        clearAllNextTick = nil
        clearAllFallbackWorkItem?.cancel()
        clearAllFallbackWorkItem = nil
    }

    /// 工业级全框清空并可选插入新正文（事件驱动 + 轻量批次 + 超时兜底）：
    /// - 每批轻量节流（<= 24 字），不堵死 SwiftUI TextEditor / 微信等重型宿主的 XPC 队列；
    /// - 依赖系统 textDidChange 回调立刻推进下一批，并用 65ms 超时定时器兜底；
    /// - 兼容长文本滑动窗口截断、多行换行符边界及光标位于文首/文中的情况。
    private func replaceAllInputText(with newText: String) {
        cancelClearAll()
        guard keyboardVisible, !hostInBackground, let document = NBKeyboardDocumentID(textDocumentProxy) else { return }
        let generation = clearAllGeneration
        clearAllInputText(
            document: document,
            generation: generation,
            remainingRounds: 180,
            consecutiveAfterStalls: 0,
            lastAfterSnapshot: nil,
            stagnantRounds: 0,
            lastContextSnapshot: nil
        ) { [weak self] in
            guard let self, self.clearAllGeneration == generation,
                  NBKeyboardDocumentID(self.textDocumentProxy) == document else { return }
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
        document: UUID,
        generation: Int,
        remainingRounds: Int,
        consecutiveAfterStalls: Int,
        lastAfterSnapshot: String?,
        stagnantRounds: Int,
        lastContextSnapshot: String?,
        completion: @escaping () -> Void
    ) {
        guard clearAllGeneration == generation, NBKeyboardDocumentID(textDocumentProxy) == document else { return }

        // 0. 若存在选区，先单次删掉选区
        if let selected = textDocumentProxy.selectedText, !selected.isEmpty {
            textDocumentProxy.deleteBackward()
            if remainingRounds > 0 {
                scheduleNextClearStep(generation: generation, delay: 0.065) { [weak self] in
                    self?.clearAllInputText(
                        document: document,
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
                        document: document,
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
                        document: document,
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
        clearProposalNotice()
        memoryProposalView.setVoiceStatus(nil)
        let hideTopBar = aiToastBubble.isShowing
        voiceTopBar.alpha = hideTopBar ? 0 : 1
        voiceTopBar.isUserInteractionEnabled = !hideTopBar
        voiceStageView.alpha = 1
        if phase != .idle && !isTypingMode { transition(to: phase) }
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
            aiToastBubble.show(message: "已保存到个人记忆", duration: 3.0)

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
            setPreview("请开启「允许完全访问」", isMuted: true)
            return
        }

        aiToastBubble.dismiss(animated: false)
        let snapshot = readFullInputText().trimmingCharacters(in: .whitespacesAndNewlines)
        editTouchDownAt = Date()
        editTouchStartPoint = event?.allTouches?.first?.location(in: view)
            ?? sender.convert(CGPoint(x: sender.bounds.midX, y: sender.bounds.midY), to: view)

        resetVoiceInput()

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
                if isMemoryProposalVisible {
                    showProposalNotice("说记住或不用", isError: false)
                } else {
                    aiToastBubble.show(message: "按住 AI 提问、改写或记住习惯", duration: 2.6)
                }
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

    private func toggleAutoPolish() {
        // 手势沿用已有绑定，不切换用户选定的服务。
        config = NBConfig.load()
        config.autoPolishEnabled.toggle()
        config.save()
        flashCanvasFeedback(config.autoPolishEnabled ? "自动润色已开启" : "自动润色已关闭", icon: nil)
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
            toggleAutoPolish()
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
            guard let self else { return }
            self.feedbackResetWorkItem = nil
            // 若提示在手势判别期间过期，回到 idle 时也能正常恢复提示和剪贴板入口。
            guard self.phase == .idle else { return }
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
        let title = hostReturnKeyTitle()

        let hasContent = textDocumentProxy.hasText || !readFullInputText().isEmpty
        editButton.hasAIContext = hasContent
        editButton.accessibilityValue = hasContent ? "已关联输入框" : nil
        returnButton.accessibilityLabel = title
        if config.activeSkin == .default {
            let symbolName: String
            switch type {
            case .send: symbolName = hasContent ? "paperplane.fill" : "paperplane"
            case .search, .google, .yahoo: symbolName = "magnifyingglass"
            case .go, .next, .continue, .join, .route: symbolName = "arrow.right"
            case .done: symbolName = "checkmark"
            default: symbolName = "return"
            }
            returnButton.setTitle(nil, for: .normal)
            returnButton.setImage(
                UIImage(systemName: symbolName, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))?
                    .withRenderingMode(.alwaysTemplate),
                for: .normal
            )
        } else {
            returnButton.setImage(nil, for: .normal)
            if returnButton.currentTitle != title { returnButton.setTitle(title, for: .normal) }
        }

        if isSubmitKey(type) {
            // 发送 / 搜索 / 前往：输入框为空时明确禁用不可点；有内容时点亮高对比主按钮
            returnButton.isPrimaryProminent = true
            returnButton.isEnabled = hasContent
            typingKeyboardView.updateReturnKey(title: title, prominent: hasContent, icon: returnButton.currentImage)
        } else {
            // 普通换行 / 完成 / 下一项：使用克制常规键帽外观，与高对比「发送」形成一眼可辨的语义区分
            returnButton.isPrimaryProminent = (type == .done)
            returnButton.isEnabled = true
            typingKeyboardView.updateReturnKey(title: title, prominent: type == .done, icon: returnButton.currentImage)
        }
    }

    private var isPreviewMuted = false

    private var typingNoticeReset: DispatchWorkItem?

    private func showTypingNotice(_ text: String) {
        typingNoticeReset?.cancel()
        typingKeyboardView.updateVoiceRibbon(mode: .hidden, errorNotice: text)
        let reset = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .idle, self.isTypingMode else { return }
            self.typingKeyboardView.updateVoiceRibbon(mode: .hidden)
        }
        typingNoticeReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: reset)
    }

    private func setPreview(_ text: String, isMuted: Bool = false) {
        if isTypingMode, isMuted, !text.isEmpty, phase == .idle {
            previewLabel.text = nil
            showTypingNotice(text)
            return
        }
        previewLabel.text = text
        isPreviewMuted = isMuted
        updateStageTranscript()
        applyPreviewColor()
        updateVoiceClipboardVisibility()
    }

    private func updateStageTranscript() {
        let visible = !isTypingMode && !isMemoryProposalVisible && !isPreviewMuted
            && config.streamPreview && config.activeSkin == .default
            && (phase == .listening || phase == .processing)
            && !(textDocumentProxy.isSecureTextEntry ?? false)
        stageTranscript.text = visible ? previewLabel.text : nil
        stageTranscript.isHidden = !visible
    }

    private func applyPreviewColor() {
        let isMuted = isPreviewMuted
        switch config.activeSkin {
        case .azeroth:
            previewLabel.textColor = FishKeys.ink.withAlphaComponent(isMuted ? 0.68 : 1)
        case .jellyDragon:
            previewLabel.textColor = isMuted ? RoseKeys.mutedInk : RoseKeys.ink
        case .default:
            previewLabel.textColor = isMuted ? DefaultKeys.mutedInk : DefaultKeys.ink
        }
    }

    // MARK: - 音频桥与 ASR 链路

    /// 三个入口都在开始采集前重置，包括先进入手势判别期的语音画布。
    private func resetVoiceInput() {
        preRollSamples.removeAll()
        maxLevelInSession = 0
        voiceActivity.reset()
        agc.reset()
        tail.reset()
        clearProposalNotice()
    }

    private func clearProposalNotice() {
        guard let reset = proposalNoticeReset else { return }
        reset.cancel()
        proposalNoticeReset = nil
        memoryProposalView.setVoiceStatus(nil)
    }

    private func showProposalNotice(_ message: String, isError: Bool) {
        clearProposalNotice()
        memoryProposalView.setVoiceStatus(message, isError: isError)
        let reset = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .idle, self.isMemoryProposalVisible else { return }
            self.proposalNoticeReset = nil
            self.memoryProposalView.setVoiceStatus(nil)
        }
        proposalNoticeReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: reset)
    }

    private func finishWithoutSpeech(_ message: String) {
        deliveryID = nil
        transition(to: .idle)
        setPreview("", isMuted: true)
        if isTypingMode {
            showTypingNotice(message)
        } else if isMemoryProposalVisible {
            showProposalNotice(message, isError: true)
        } else {
            flashCanvasFeedback(message, icon: nil)
        }
    }

    private func prepareAudio(_ samples: [Float]) -> [Float] {
        agc.process(samples, quietSpeech: voiceActivity.containsQuietSpeech(inLast: samples.count))
    }

    @objc private func cancelPendingVoice() {
        guard phase == .processing, currentTaskId != nil, waitingForNetwork else { return }
        cancelListening(silent: false)
    }

    private func setVoiceNotice(_ text: String?) {
        guard voiceNotice != text else { return }
        voiceNotice = text
        updateVoiceIndicators()
    }

    private func showRecovery() {
        guard currentTaskId != nil else { return }
        waitingForNetwork = true
        if phase == .processing {
            setVoiceNotice("已暂存 · 等待网络 · 点此取消")
        } else if phase == .listening {
            setVoiceNotice("网络恢复中，可以继续说")
        }
    }

    private func setupBridge() {
        bridge.onCaptureStarted = { [weak self] in
            guard let self, self.phase == .listening else { return }
            if self.waitingForNetwork { self.showRecovery(); return }
            if self.isMemoryProposalVisible, case .aiCommand = self.recordingIntent {
                self.memoryProposalView.setVoiceStatus("正在听…")
            }
        }
        bridge.onAudioChunk = { [weak self] rawSamples, rawLevel in
            guard let self, self.phase == .arming || self.currentTaskId != nil else { return }
            // 显示用电平不参与阈值判断。尾音和增益只参考最近短窗的轻声证据。
            let level = self.voiceActivity.observe(rawSamples, level: rawLevel)
            if rawLevel > self.maxLevelInSession { self.maxLevelInSession = rawLevel }
            self.tail.observe(level: rawLevel, at: Date().timeIntervalSinceReferenceDate,
                              quietSpeech: self.voiceActivity.recentQuietSpeech)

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
            let processed = self.prepareAudio(rawSamples)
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
                    if self.phase == .processing {
                        self.setVoiceNotice("正在恢复 · 点此取消")
                    } else {
                        self.waitingForNetwork = false
                        self.setVoiceNotice(nil)
                    }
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
        resetVoiceInput()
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
                self.setPreview("请开启「允许完全访问」", isMuted: true)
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
                    setPreview("请开启「允许完全访问」", isMuted: true)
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
        setPreview("")
        transition(to: .listening)
        if !asr.connected && !wasIdleSleeping { showRecovery() }
        let recording = currentTaskId
        DispatchQueue.main.asyncAfter(deadline: .now() + 280) { [weak self] in
            guard let self, self.currentTaskId == recording, self.phase == .listening else { return }
            if self.voiceNotice == nil { self.setVoiceNotice("还可说 15 秒，随后自动识别") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 295) { [weak self] in
            guard let self, self.currentTaskId == recording else { return }
            if self.phase == .listening { self.finishListening() }
            else if self.phase == .cancelling { self.cancelListening(silent: false) }
        }

        if !preRollSamples.isEmpty, let taskId = currentTaskId {
            let processed = prepareAudio(preRollSamples)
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
        setPreview("")
        transition(to: .idle)
        if isMemoryProposalVisible { memoryProposalView.setVoiceStatus(nil) }
        if !silent {
            if isTypingMode {
                if !typingKeyboardView.hasPendingChinese { showTypingNotice("已取消") }
            } else {
                flashCanvasFeedback("已取消", icon: nil)
            }
        }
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

        voiceNotice = waitingForNetwork ? (asr.connected ? "正在恢复 · 点此取消" : "已暂存 · 等待网络 · 点此取消") : nil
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
        guard maxLevelInSession >= AdaptiveTail.voiceThreshold || voiceActivity.hasQuietSpeech else {
            currentTaskId = nil
            recordingIntent = .dictate
            if !voiceActivity.hasSamples {
                finishWithoutSpeech("未收到录音，请重试")
            } else if !voiceActivity.hasSignal {
                finishWithoutSpeech("没听到声音")
            } else {
                finishWithoutSpeech("声音太轻，靠近一点说")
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
            self.setVoiceNotice(self.asr.connected ? "已暂存 · 等待结果 · 点此取消" : "已暂存 · 等待网络 · 点此取消")
        }
    }

    private func canDeliver(_ id: String, target: Destination) -> Bool {
        target.document != nil && deliveryID == id && !hostInBackground
            && viewIfLoaded?.window != nil && Destination(textDocumentProxy) == target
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
            finishWithoutSpeech("没听清，再说一次")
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
            let memory = config.autoPolishEnabled ? NBMemoryStore.loadSanitized() : ""
            let beforeInput = config.commaBetween ? textDocumentProxy.documentContextBeforeInput : nil
            let candidates = config.applyHabitsDuringDictation ? NBSceneRuleStore.candidateRules(for: raw) : []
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
                        guard self.canDeliver(id, target: target),
                              output.isEmpty || !self.isTypingMode || self.typingKeyboardView.prepareToInsertDictation() else {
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
        if !config.autoPolishEnabled {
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
            let doneAt = Date()
            let polishMs = max(0, Int((doneAt.timeIntervalSince(asrReturnedAt) * 1000).rounded()))
            let totalMs = asrMs + polishMs
            let final = NBDeliveryFormat.finalize(polished, beforeInput: beforeInput, config: self.config)
            guard final.isEmpty || !self.isTypingMode || self.typingKeyboardView.prepareToInsertDictation() else {
                self.keepForReview(final, id: id)
                return
            }
            self.deliveryID = nil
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
        case .continue: return "继续"
        case .join: return "加入"
        case .route: return "路线"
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

    // 同一时间顶栏只承担一种反馈。网络等待与时限提示优先于装饰性琴谱，
    // 打字键盘保留录音状态以免候选栏抢占，提案卡保留右侧关闭键。
    private func updateVoiceIndicators() {
        let mode: NBTypingKeyboardView.VoiceRibbonMode
        switch phase {
        case .listening: mode = .listening
        case .cancelling: mode = .cancelling
        case .processing: mode = .processing
        case .idle, .arming, .gesturing: mode = .hidden
        }

        let notice = (phase == .listening || phase == .processing) ? voiceNotice : nil
        let hasNotice = notice != nil
        let proposal = isMemoryProposalVisible
        let staff = mode != .hidden && !isTypingMode && !proposal && config.activeSkin == .default
        let hideBar = proposal || aiToastBubble.isShowing || staff
        voiceTopBar.alpha = hideBar ? 0 : 1
        voiceTopBar.isUserInteractionEnabled = !hideBar
        previewLabel.isHidden = hasNotice || phase == .cancelling
        updateStageTranscript()
        mainVoiceStringRibbon.setMode(staff && !hasNotice ? mode : .hidden)
        if isTypingMode {
            typingKeyboardView.updateVoiceRibbon(mode: mode, obscured: hasNotice)
        }
        memoryProposalView.setHeaderObscured(proposal && hasNotice)
        voiceNoticeButton.isHidden = !hasNotice
        guard let notice else { return }
        let canCancel = phase == .processing && waitingForNetwork && currentTaskId != nil
        voiceNoticeButton.isUserInteractionEnabled = canCancel
        voiceNoticeButton.accessibilityTraits = canCancel ? .button : .staticText
        voiceNoticeButton.setTitle(notice, for: .normal)
        voiceNoticeButton.setTitleColor(.label, for: .normal)
        // 语音顶栏左边一个 44pt 按钮，右边两个。使用中间空位，不占用两侧操作。
        noticeCenterX.constant = (!isTypingMode && !hideBar) ? -22 : 0
        let toolbarOffsetY = NBKeyboardMetrics(height: view.bounds.height).toolbarOffsetY
        noticeCenterY.constant = proposal ? 28 - voiceHeaderHeight.constant / 2 : toolbarOffsetY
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
        if newPhase == .listening {
            typingNoticeReset?.cancel()
            aiToastBubble.dismiss(animated: false)
        }
        updateVoiceClipboardVisibility()

        updateVoiceIndicators()
        if isTypingMode && newPhase != .idle { return }
        switch newPhase {
        case .idle, .arming, .gesturing:
            invitePromptView.setActivity(.resting, completed: completed)
            haloView.setMode(.idle)
            haloView.targetLevel = 0
            if newPhase == .idle && feedbackResetWorkItem == nil {
                invitePromptView.showIdleInvite()
            }
        case .listening:
            if isMemoryProposalVisible, case .aiCommand = recordingIntent {
                memoryProposalView.setVoiceStatus("正在听… 上滑取消")
                return
            }
            feedbackResetWorkItem?.cancel()
            feedbackResetWorkItem = nil
            invitePromptView.setActivity(.listening)
            haloView.setMode(.listening)
            if case .aiCommand(let snapshot) = recordingIntent {
                let text = snapshot.isEmpty ? "向 AI 提问 · 上滑取消" : "已关联输入框 · 上滑取消"
                invitePromptView.showStatus(text, icon: "sparkles", color: DefaultKeys.aiInk, alpha: 1)
            } else {
                invitePromptView.showStatus("上滑取消", icon: nil, color: DefaultKeys.mutedInk, alpha: 1)
            }
        case .cancelling:
            if isMemoryProposalVisible {
                memoryProposalView.setVoiceStatus("松手取消", isError: true)
                return
            }
            invitePromptView.setActivity(.cancelling)
            haloView.setMode(.cancelling)
            invitePromptView.showStatus("松手取消", icon: nil, color: .systemRed, alpha: 1)
        case .processing:
            if isMemoryProposalVisible {
                memoryProposalView.setVoiceStatus("AI 处理中…")
                return
            }
            invitePromptView.setActivity(.thinking)
            haloView.setMode(.processing)
            if case .aiCommand = recordingIntent {
                invitePromptView.showStatus("AI 处理中…", icon: "sparkles", color: DefaultKeys.aiInk, alpha: 1)
            } else {
                invitePromptView.showStatus("整理中…", icon: nil, color: DefaultKeys.mutedInk, alpha: 1)
            }
        }
        if newPhase == .idle { applyHostInputContextIfNeeded() }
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
enum DefaultKeys {
    private static func dynamic(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }

    static let aiInk = dynamic(light: UIColor(red: 0.42, green: 0.36, blue: 0.88, alpha: 1),
                               dark: UIColor(red: 0.70, green: 0.65, blue: 0.98, alpha: 1))
    static let ink = dynamic(light: UIColor(white: 0.08, alpha: 1), dark: UIColor(white: 0.97, alpha: 1))
    static let mutedInk = dynamic(light: UIColor(white: 0.33, alpha: 1), dark: UIColor(white: 0.79, alpha: 1))
    static let disabledMutedInk = dynamic(light: UIColor(white: 0.38, alpha: 0.55), dark: UIColor(white: 0.66, alpha: 0.55))
    static let keyFace = dynamic(light: UIColor(white: 1.0, alpha: 1), dark: UIColor(white: 0.29, alpha: 1))
    static let functionFace = dynamic(light: UIColor(red: 0.855, green: 0.867, blue: 0.890, alpha: 1),
                                      dark: UIColor(red: 0.20, green: 0.20, blue: 0.22, alpha: 1))
    static let pressedFace = dynamic(light: UIColor(red: 0.76, green: 0.78, blue: 0.81, alpha: 1),
                                     dark: UIColor(red: 0.43, green: 0.43, blue: 0.46, alpha: 1))
    static let primaryFace = dynamic(light: UIColor(white: 0.13, alpha: 1), dark: UIColor(white: 0.94, alpha: 1))
    static let primaryInk = dynamic(light: .white, dark: UIColor(white: 0.08, alpha: 1))
    static let chipFace = dynamic(light: UIColor(red: 0.855, green: 0.867, blue: 0.890, alpha: 1),
                                  dark: UIColor(red: 0.24, green: 0.24, blue: 0.26, alpha: 1))
    static let idleTouchTint = dynamic(light: UIColor(white: 0.10, alpha: 0.38), dark: UIColor(white: 1.0, alpha: 0.42))
    static let selectionFace = dynamic(light: UIColor(white: 1, alpha: 1),
                                       dark: UIColor(red: 0.36, green: 0.36, blue: 0.39, alpha: 1))
    static let popupFace = dynamic(light: .white, dark: UIColor(white: 0.35, alpha: 1))

    static func punctuationOffset(_ text: String?) -> CGAffineTransform {
        switch text {
        case "，", "。", "、": return CGAffineTransform(translationX: 4, y: -4)
        case "：", "；": return CGAffineTransform(translationX: 4, y: 0)
        default: return .identity
        }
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

    private var lastShadowBounds: CGRect = .zero
    private var lastShadowRadius: CGFloat = -1

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds != lastShadowBounds || layer.cornerRadius != lastShadowRadius {
            lastShadowBounds = bounds
            lastShadowRadius = layer.cornerRadius
            layer.shadowPath = bounds.isEmpty ? nil : UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        }
    }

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
        layer.shadowOpacity = dark ? 0.14 : 0.055
    }
}

private final class NBKeyButton: UIButton {
    enum Style {
        case regular
        case edit
        case primary
    }

    private let style: Style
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

        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let iv = imageView { bringSubviewToFront(iv) }
        if bounds != lastShadowBounds || layer.cornerRadius != lastShadowRadius {
            lastShadowBounds = bounds
            lastShadowRadius = layer.cornerRadius
            layer.shadowPath = bounds.isEmpty ? nil : UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        }
        if let tl = titleLabel { bringSubviewToFront(tl) }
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

    private var lastShadowBounds: CGRect = .zero
    private var lastShadowRadius: CGFloat = -1

    private func applyAppearance() {
        let dark = traitCollection.userInterfaceStyle == .dark
        layer.cornerRadius = skin == .jellyDragon ? 14 : (skin == .azeroth ? 11 : 12.5)
        layer.shadowColor = UIColor.black.cgColor
        imageView?.tintColor = nil

        RoseKeys.dress(self, skin)
        if skin == .jellyDragon {
            let prominent = (style == .primary && isPrimaryProminent && isEnabled) || isEditEngaged
            if prominent {
                setTitleColor(UIColor(red: 0.64, green: 0.05, blue: 0.25, alpha: 1), for: .normal)
            }
            setTitleColor(RoseKeys.berry.withAlphaComponent(0.42), for: .disabled)
            layer.shadowColor = UIColor(red: 0.64, green: 0.18, blue: 0.34, alpha: 1).cgColor
            layer.shadowOpacity = prominent ? 0.32 : 0.16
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
        let keyShadow: Float = dark ? 0.14 : 0.055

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
            if isEditEngaged {
                backgroundColor = aiAccent
                tintColor = .white
                setTitleColor(.white, for: .normal)
                layer.shadowColor = aiAccent.cgColor
                layer.shadowOffset = CGSize(width: 0, height: 2)
                layer.shadowRadius = 5
                layer.shadowOpacity = 0.16
            } else {
                // 极简克制的 AI 键：去掉彩虹边框，空框时纯净融入键帽，有字时仅轻染一抹柔紫底色
                backgroundColor = hasAIContext
                    ? (dark ? aiAccent.withAlphaComponent(0.18) : aiAccent.withAlphaComponent(0.08))
                    : DefaultKeys.keyFace
                let fg: UIColor = dark && hasAIContext ? .white : DefaultKeys.aiInk
                tintColor = fg
                setTitleColor(fg, for: .normal)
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
        backgroundColor = UIColor(white: 0.5, alpha: 0.006)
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
        backgroundColor = UIColor(white: 0.5, alpha: 0.006)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: NBModeChipButton, _) in
            self.applyAppearance()
        }
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    func configureIconOnly(symbol: String) {
        setImage(
            UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)),
            for: .normal
        )
        setTitle(nil, for: .normal)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -16, dy: -14).contains(point)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        tapSuppressed = false
        if onForgivingTap != nil {
            isHighlighted = true
            let gen = UIImpactFeedbackGenerator(style: .rigid)
            gen.impactOccurred(intensity: 0.45)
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
        layer.cornerRadius = 10
        if skin == .jellyDragon { return }
        if skin == .azeroth {
            FishKeys.dress(self, image: FishKeys.finish(traitCollection).icon)
            return
        }
        layer.borderWidth = 0
        backgroundColor = .clear
        tintColor = DefaultKeys.mutedInk
        setTitleColor(DefaultKeys.mutedInk, for: .normal)
    }
}

/// 待机时显示轻触图标或角色，收音后只显示一条当前状态。
private final class NBInvitePromptView: UIView {
    enum ConnectionState {
        case online
        case connecting
        case offline
    }

    private let idleContainer = UIView()
    weak var fish: NBMurlocView?
    private let leftMeter = FishMeter()
    private let rightMeter = FishMeter()
    private let dragon = NBDragonView()
    private let idleTitleLabel = UILabel()
    private let idleTouchIcon = UIImageView()

    private let statusStack = UIStackView()
    private let statusIcon = UIImageView()
    private let statusLabel = UILabel()

    private var connectionState: ConnectionState = .online
    private var activity: NBDragonView.Mood = .resting
    private var suspended = false
    private var skin: NBKeyboardSkin = .default

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setup() {
        isUserInteractionEnabled = false

        idleContainer.translatesAutoresizingMaskIntoConstraints = false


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
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 25, weight: .thin)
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
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
            idleContainer.heightAnchor.constraint(equalToConstant: 96),

            dragon.centerXAnchor.constraint(equalTo: idleContainer.centerXAnchor),
            dragon.centerYAnchor.constraint(equalTo: idleContainer.centerYAnchor, constant: -13),
            dragon.widthAnchor.constraint(equalToConstant: 244),
            dragon.heightAnchor.constraint(equalToConstant: 130),

            idleTitleLabel.centerXAnchor.constraint(equalTo: idleContainer.centerXAnchor),
            idleTitleLabel.centerYAnchor.constraint(equalTo: idleContainer.centerYAnchor),

            idleTouchIcon.centerXAnchor.constraint(equalTo: idleContainer.centerXAnchor),
            idleTouchIcon.centerYAnchor.constraint(equalTo: idleContainer.centerYAnchor),

            statusStack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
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
        leftMeter.isHidden = true
        rightMeter.isHidden = true
        let rose = newSkin == .jellyDragon
        dragon.show(rose && !suspended)
        fish?.show(newSkin == .azeroth && !suspended)
        updatePet()
        updateStatusPosition()
        updateIdleTitleText()
        applyColors()
    }

    func updateStatusPosition() {
        guard let stage = superview, stage.bounds.height > 0 else { return }
        let ideal: CGFloat = skin == .jellyDragon ? 59 : (skin == .azeroth ? 61 : 14)
        let offset = min(ideal, max(0, stage.bounds.maxY - center.y - 18))
        guard statusStack.transform.ty != offset else { return }
        idleTitleLabel.transform = skin == .default ? .identity : CGAffineTransform(translationX: 0, y: offset)
        statusStack.transform = CGAffineTransform(translationX: 0, y: offset)
    }

    private func updateIdleTitleText() {
        let useMinimalTouchIcon = (skin == .default && connectionState == .online)
        idleTouchIcon.isHidden = !useMinimalTouchIcon
        idleTitleLabel.isHidden = useMinimalTouchIcon

        let text: String
        switch connectionState {
        case .online: text = "按住说话"
        case .connecting: text = "正在连接…"
        case .offline: text = "未连接服务"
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
    }

    private func applyColors() {
        switch skin {
        case .azeroth:
            idleTitleLabel.textColor = connectionState == .offline ? .systemRed : FishKeys.ink
        case .jellyDragon:
            idleTitleLabel.textColor = DefaultKeys.jellyIdleTitleInk(online: connectionState == .online)
        case .default:
            idleTitleLabel.textColor = connectionState == .offline ? .systemRed : DefaultKeys.mutedInk
            idleTouchIcon.tintColor = DefaultKeys.idleTouchTint
        }
    }

    func beginConnecting() {
        setConnectionState(.connecting)
    }

    func setActivity(_ mood: NBDragonView.Mood, completed: Bool = false) {
        activity = mood
        updatePet(completed: completed)
    }

    private func updatePet(completed: Bool = false) {
        guard skin != .default, !suspended else { return }
        let mood: NBDragonView.Mood
        if connectionState == .offline && activity == .resting {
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

    func showIdleInvite() {
        UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.statusStack.alpha = 0
            self.idleContainer.alpha = 1
            self.idleContainer.transform = .identity
        }
    }

    func showStatus(_ text: String, icon: String?, color: UIColor, alpha: CGFloat) {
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
        if icon == "sparkles" {
            statusIcon.tintColor = skin == .azeroth ? FishKeys.edit : DefaultKeys.aiInk
        }

        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.idleContainer.alpha = 0
            self.idleContainer.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            self.statusStack.alpha = self.skin == .default ? alpha : 1
        }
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
        view.didCommit(text)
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

    /// 只在手势开始时确定边界。按下已删一个字，左滑仅补删同一段的余下部分。
    func typingKeyboardBeginDelete(_ view: NBTypingKeyboardView) -> (() -> Void)? {
        let proxy = textDocumentProxy
        guard hostInput?.sensitive == false, let doc = NBKeyboardDocumentID(proxy),
              doc == hostInput?.document, (proxy.selectedText ?? "").isEmpty,
              let before = proxy.documentContextBeforeInput, !before.isEmpty else {
            typingKeyboardDidBackspace(view)
            return nil
        }
        let extra = Self.deletionLength(before: before) - 1
        let expected = before.dropLast().suffix(max(12, extra))
        typingKeyboardDidBackspace(view)
        guard extra > 0 else { return nil }
        return { [weak self] in
            guard let self, NBKeyboardDocumentID(self.textDocumentProxy) == doc,
                  (self.textDocumentProxy.selectedText ?? "").isEmpty,
                  self.textDocumentProxy.documentContextBeforeInput?.hasSuffix(expected) == true else { return }
            for _ in 0..<extra { self.textDocumentProxy.deleteBackward() }
            self.updateReturnButtonState()
            self.typingKeyboardView.updateEnglishContext(beforeInput: self.textDocumentProxy.documentContextBeforeInput)
        }
    }

    static func deletionLength(before text: String) -> Int {
        var rest = text[...]
        while let ch = rest.last, ch.isWhitespace && !ch.isNewline { rest.removeLast() }
        let spaces = text.distance(from: rest.endIndex, to: text.endIndex)
        guard let last = rest.last else { return spaces }
        func word(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "_") }
        if word(last) {
            return spaces + rest.reversed().prefix(while: word).count
        }
        // 标点、换行、表情各自止步，中文至多删四个字，不穿过前一个词界。
        guard last.isLetter else { return max(1, spaces) }
        return spaces + rest.reversed().prefix(4).prefix(while: { $0.isLetter && !$0.isASCII }).count
    }

    /// 临时操作只保留位置指纹。焦点、光标或周围文字变化时，不能替换正文。
    func typingKeyboardInsertionAnchor(_ view: NBTypingKeyboardView, after text: String) -> Int? {
        let proxy = textDocumentProxy
        guard isTypingMode, hostInput?.sensitive == false, let doc = NBKeyboardDocumentID(proxy),
              doc == hostInput?.document,
              (proxy.selectedText ?? "").isEmpty else { return nil }
        let before = proxy.documentContextBeforeInput ?? ""
        guard text.isEmpty || before.hasSuffix(text) else { return nil }
        var anchor = Hasher()
        anchor.combine(doc)
        anchor.combine(before.suffix(32))
        anchor.combine(proxy.documentContextAfterInput?.prefix(12))
        return anchor.finalize()
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didMoveCursorBy offset: Int) {
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        typingKeyboardView.updateEnglishContext(beforeInput: textDocumentProxy.documentContextBeforeInput)
    }

    func typingKeyboardDidReturn(_ view: NBTypingKeyboardView) {
        tapReturn()
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didChangeLayout layout: NBTypingLayout) {
        temporaryTypingMode = false
        discardDraft()
        config = NBConfig.load()
        config.activeTypingLayout = layout
        config.save()
        updateModeLabel()
        if layout == .qwertyEn {
            typingKeyboardView.updateEnglishContext(beforeInput: textDocumentProxy.documentContextBeforeInput)
        }
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didChangeOneHandedMode mode: NBOneHandedMode) {
        config = NBConfig.load()
        config.activeTypingOneHandedMode = mode
        config.save()
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didPasteClipboard text: String) {
        pasteTextFromClipboardBanner(text)
    }

    func typingKeyboardDidBeginSpaceVoice(_ view: NBTypingKeyboardView) {
        guard phase == .idle else { return }
        guard hasFullAccess else {
            showTypingNotice("请开启「允许完全访问」")
            return
        }
        resetVoiceInput()
        recordingIntent = .dictate
        bridge.startCapture()
        promoteArmingToListening()
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didUpdateSpaceVoiceCancelling cancelling: Bool) {
        guard phase == .listening || phase == .cancelling else { return }
        transition(to: cancelling ? .cancelling : .listening)
    }

    func typingKeyboard(_ view: NBTypingKeyboardView, didEndSpaceVoiceCancelled cancelled: Bool) {
        // 处理上一句时，新的空格长按不会开始录音，松手也不能取消上一句。
        guard phase == .listening || phase == .cancelling else { return }
        if cancelled || phase == .cancelling {
            cancelListening(silent: false)
        } else {
            finishListening()
        }
    }
}

/// 空白区域透传触摸事件的容器：确保顶栏空白处也能直接按下触发说话
private final class NBPassthroughStackView: UIStackView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // 向外扩展 14pt 水平 / 10pt 垂直承接语音顶栏四周外边距，确保左上角切键盘与右上角删除/收起零漏触
        bounds.insetBy(dx: -14, dy: -10).contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled, self.point(inside: point, with: event) else {
            return nil
        }
        if let hit = super.hitTest(point, with: event), hit !== self {
            return hit
        }
        // 外边距/按钮间隙容错吸附：只吸附真实可交互按钮（忽略中间透传区）
        var best: UIView?
        var bestDist: CGFloat = 22
        func scan(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            if view is UIControl {
                let rect = view.convert(view.bounds, to: self)
                let cx = max(rect.minX, min(point.x, rect.maxX))
                let cy = max(rect.minY, min(point.y, rect.maxY))
                let d = hypot(point.x - cx, point.y - cy)
                if d < bestDist {
                    bestDist = d
                    best = view
                }
                return
            }
            for sub in view.subviews { scan(sub) }
        }
        for sub in subviews { scan(sub) }
        return best
    }
}

private final class NBPassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}
