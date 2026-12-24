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
        case editAll(snapshot: String)
    }

    private enum UndoAction {
        case removeInserted(String)
        case restoreDeleted(String)
        case replaceAll(previous: String, current: String)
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

    private var currentTaskId: String?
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
    private let azerothBackdrop = NBAzerothBackdropView()
    private let jellyDragonBackdrop = NBJellyDragonBackdropView()
    private let haloView = NBAntigravityHaloView()
    private let modeChipButton = NBModeChipButton()
    private let previewLabel = UILabel()
    private let topDeleteButton = NBTopIconButton(symbol: "delete.left")
    private let dismissButton = NBTopIconButton(symbol: "chevron.down")

    private let invitePromptView = NBInvitePromptView()

    private let nextKeyboardButton = NBKeyButton(style: .regular)
    private let punctContainer = NBKeySurfaceView()
    private var punctButtons: [UIButton] = []
    private let spaceButton = NBKeyButton(style: .regular)
    private let editButton = NBKeyButton(style: .edit)
    private let returnButton = NBKeyButton(style: .primary)
    private var heightConstraint: NSLayoutConstraint?

    private let impactMedium = UIImpactFeedbackGenerator(style: .medium)
    private let impactLight = UIImpactFeedbackGenerator(style: .light)
    private let impactSoft = UIImpactFeedbackGenerator(style: .soft)
    private let notifyHaptic = UINotificationFeedbackGenerator()

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        hasDictationKey = true
        setupUI()
        setupBridge()
        setupASR()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        config = NBConfig.load()
        applySkin(config.activeSkin)
        updateModeLabel()
        updateReturnButtonState()
        if !hasFullAccess {
            setPreview("请开启允许完全访问", isMuted: true)
        } else {
            connectASRIfNeeded()
            bridge.warmUp()
        }
        if phase == .idle {
            invitePromptView.showIdleInvite()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopDeleteRepeat()
        armingWorkItem?.cancel()
        armingWorkItem = nil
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
        bridge.releaseAudio()
        haloView.stopAnimating()
        invitePromptView.stopBreathing()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        updateReturnButtonState()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        if phase == .idle {
            bridge.releaseAudio()
            asr.stop()
        }
    }

    deinit {
        bridge.teardown()
        asr.stop()
    }

    // MARK: - UI 搭建（旗舰级比例、呼吸感与精工键帽）

    private func setupUI() {
        view.backgroundColor = .clear

        let h = view.heightAnchor.constraint(equalToConstant: 248)
        h.priority = UILayoutPriority(999)
        h.isActive = true
        heightConstraint = h

        azerothBackdrop.translatesAutoresizingMaskIntoConstraints = false
        azerothBackdrop.isUserInteractionEnabled = false
        azerothBackdrop.isHidden = true
        view.addSubview(azerothBackdrop)

        jellyDragonBackdrop.translatesAutoresizingMaskIntoConstraints = false
        jellyDragonBackdrop.isUserInteractionEnabled = false
        jellyDragonBackdrop.isHidden = true
        view.addSubview(jellyDragonBackdrop)

        haloView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(haloView)

        // 1. 极简顶栏：左精工引擎微胶囊 + 中等宽数字预览 + 右系统级大图标「换行 / 删除 / 收起」
        let topBar = UIStackView()
        topBar.axis = .horizontal
        topBar.alignment = .center
        topBar.spacing = 8
        topBar.translatesAutoresizingMaskIntoConstraints = false

        modeChipButton.translatesAutoresizingMaskIntoConstraints = false
        modeChipButton.addTarget(self, action: #selector(cyclePolishMode), for: .touchUpInside)
        modeChipButton.setContentHuggingPriority(.required, for: .horizontal)
        modeChipButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        previewLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        previewLabel.textColor = .secondaryLabel
        previewLabel.numberOfLines = 1
        previewLabel.lineBreakMode = .byTruncatingHead
        previewLabel.text = ""

        topDeleteButton.addTarget(self, action: #selector(deleteDown), for: .touchDown)
        topDeleteButton.addTarget(self, action: #selector(deleteUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        topDeleteButton.accessibilityLabel = "删除"

        dismissButton.addTarget(self, action: #selector(tapDismissKeyboard), for: .touchUpInside)
        dismissButton.accessibilityLabel = "收起键盘"

        let topRightActions = UIStackView(arrangedSubviews: [topDeleteButton, dismissButton])
        topRightActions.axis = .horizontal
        topRightActions.alignment = .center
        topRightActions.spacing = 2
        topRightActions.setContentHuggingPriority(.required, for: .horizontal)
        topRightActions.setContentCompressionResistancePriority(.required, for: .horizontal)

        topBar.addArrangedSubview(modeChipButton)
        topBar.addArrangedSubview(previewLabel)
        topBar.addArrangedSubview(topRightActions)

        // 2. 中央纯净全画布触控区（放大且克制的呼吸引力邀请焦点）
        let voiceStage = UIView()
        voiceStage.translatesAutoresizingMaskIntoConstraints = false
        voiceStage.backgroundColor = .clear

        invitePromptView.translatesAutoresizingMaskIntoConstraints = false
        invitePromptView.isUserInteractionEnabled = false
        voiceStage.addSubview(invitePromptView)

        let touchControl = UIControl()
        touchControl.translatesAutoresizingMaskIntoConstraints = false
        touchControl.addTarget(self, action: #selector(stageTouchDown(_:with:)), for: .touchDown)
        touchControl.addTarget(self, action: #selector(stageTouchDrag(_:with:)), for: [.touchDragInside, .touchDragOutside])
        touchControl.addTarget(self, action: #selector(stageTouchUp(_:with:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        voiceStage.addSubview(touchControl)

        // 3. 底栏精工四键功能坞（42pt 原生级键帽高度）：
        //    左 [，|。|？] (114pt) · 中 [空格] (弹性) · 中右 [✦ 改稿] (72pt) · 最右 [发送/换行] (68pt 黄金终结位)
        let bottomBar = UIStackView()
        bottomBar.axis = .horizontal
        bottomBar.alignment = .fill
        bottomBar.spacing = 6
        bottomBar.translatesAutoresizingMaskIntoConstraints = false

        // 老机型地球键（Face ID 机型自动隐藏）
        nextKeyboardButton.setImage(
            UIImage(systemName: "globe", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)),
            for: .normal
        )
        nextKeyboardButton.widthAnchor.constraint(equalToConstant: 40).isActive = true
        nextKeyboardButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)

        // 左侧：3 个标点符号胶囊（每个 37.5pt，总宽 ~114pt）
        let punctStack = UIStackView(arrangedSubviews: [
            makePunctKey("，"),
            makePunctDivider(),
            makePunctKey("。"),
            makePunctDivider(),
            makePunctKey("？")
        ])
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
        spaceButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .regular)
        spaceButton.setTitleColor(.secondaryLabel, for: .normal)
        spaceButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spaceButton.addTarget(self, action: #selector(tapSpace), for: .touchUpInside)

        // 中右：「改稿」纯按住改键（72pt，安静待命、不抢戏）
        editButton.titleLabel?.font = .systemFont(ofSize: 13.5, weight: .medium)
        editButton.setImage(
            UIImage(systemName: "wand.and.stars", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))?
                .withRenderingMode(.alwaysTemplate),
            for: .normal
        )
        editButton.setTitle(" 改稿", for: .normal)
        editButton.widthAnchor.constraint(equalToConstant: 72).isActive = true
        editButton.addTarget(self, action: #selector(editTouchDown(_:with:)), for: .touchDown)
        editButton.addTarget(self, action: #selector(editTouchDrag(_:with:)), for: [.touchDragInside, .touchDragOutside])
        editButton.addTarget(self, action: #selector(editTouchUp(_:with:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        // 最右下角黄金终结位：「发送 / 搜索 / 前往 / 完成 / 换行」主操作键
        returnButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        returnButton.widthAnchor.constraint(equalToConstant: 66).isActive = true
        returnButton.addTarget(self, action: #selector(tapReturn), for: .touchUpInside)

        if needsInputModeSwitchKey {
            bottomBar.addArrangedSubview(nextKeyboardButton)
        }
        bottomBar.addArrangedSubview(punctContainer)
        bottomBar.addArrangedSubview(spaceButton)
        bottomBar.addArrangedSubview(editButton)
        bottomBar.addArrangedSubview(returnButton)

        view.addSubview(topBar)
        view.addSubview(voiceStage)
        view.addSubview(bottomBar)

        NSLayoutConstraint.activate([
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

            topBar.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            topBar.heightAnchor.constraint(equalToConstant: 38),

            voiceStage.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            voiceStage.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            voiceStage.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            invitePromptView.centerXAnchor.constraint(equalTo: voiceStage.centerXAnchor),
            invitePromptView.centerYAnchor.constraint(equalTo: voiceStage.centerYAnchor, constant: -2),

            touchControl.topAnchor.constraint(equalTo: voiceStage.topAnchor),
            touchControl.bottomAnchor.constraint(equalTo: voiceStage.bottomAnchor),
            touchControl.leadingAnchor.constraint(equalTo: voiceStage.leadingAnchor),
            touchControl.trailingAnchor.constraint(equalTo: voiceStage.trailingAnchor),

            bottomBar.topAnchor.constraint(equalTo: voiceStage.bottomAnchor),
            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
            bottomBar.heightAnchor.constraint(equalToConstant: 42)
        ])

        bridge.attach(to: view)
    }

    private func makePunctKey(_ punct: String) -> UIButton {
        let btn = UIButton(type: .system)
        btn.setTitle(punct, for: .normal)
        btn.setTitleColor(.label, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 17.5, weight: .medium)
        btn.widthAnchor.constraint(equalToConstant: 37.5).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 42).isActive = true
        btn.addAction(UIAction { [weak self] _ in
            self?.textDocumentProxy.insertText(punct)
            self?.updateReturnButtonState()
            if self?.config.haptics == true { self?.impactSoft.impactOccurred() }
        }, for: .touchUpInside)
        punctButtons.append(btn)
        return btn
    }

    private func applySkin(_ skin: NBKeyboardSkin) {
        let dark = traitCollection.userInterfaceStyle == .dark
        overrideUserInterfaceStyle = .unspecified
        azerothBackdrop.isHidden = (skin != .azeroth)
        azerothBackdrop.setNeedsDisplay()
        jellyDragonBackdrop.isHidden = (skin != .jellyDragon)
        jellyDragonBackdrop.setNeedsDisplay()
        haloView.skin = skin
        invitePromptView.setSkin(skin)
        modeChipButton.skin = skin
        topDeleteButton.skin = skin
        dismissButton.skin = skin
        punctContainer.skin = skin
        nextKeyboardButton.skin = skin
        spaceButton.skin = skin
        editButton.skin = skin
        returnButton.skin = skin

        switch skin {
        case .azeroth:
            let ink = dark
                ? UIColor(red: 0.97, green: 0.92, blue: 0.78, alpha: 0.96)
                : UIColor(red: 0.20, green: 0.15, blue: 0.10, alpha: 0.94)
            let subInk = dark
                ? UIColor(red: 0.92, green: 0.85, blue: 0.68, alpha: 0.86)
                : UIColor(red: 0.34, green: 0.26, blue: 0.16, alpha: 0.84)
            for btn in punctButtons { btn.setTitleColor(ink, for: .normal) }
            spaceButton.setTitleColor(subInk, for: .normal)
            previewLabel.textColor = ink
        case .jellyDragon:
            let ink = dark
                ? UIColor(red: 0.99, green: 0.92, blue: 0.95, alpha: 0.95)
                : UIColor(red: 0.36, green: 0.20, blue: 0.27, alpha: 0.92)
            let subInk = dark
                ? UIColor(red: 0.96, green: 0.84, blue: 0.90, alpha: 0.80)
                : UIColor(red: 0.50, green: 0.32, blue: 0.40, alpha: 0.82)
            for btn in punctButtons { btn.setTitleColor(ink, for: .normal) }
            spaceButton.setTitleColor(subInk, for: .normal)
            previewLabel.textColor = ink
        case .default:
            for btn in punctButtons { btn.setTitleColor(.label, for: .normal) }
            spaceButton.setTitleColor(.secondaryLabel, for: .normal)
            previewLabel.textColor = .secondaryLabel
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            applySkin(config.activeSkin)
        }
    }

    private func makePunctDivider() -> UIView {
        let d = UIView()
        d.translatesAutoresizingMaskIntoConstraints = false
        d.backgroundColor = UIColor { t in
            t.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.09) : UIColor(white: 0, alpha: 0.07)
        }
        NSLayoutConstraint.activate([
            d.widthAnchor.constraint(equalToConstant: 0.5),
            d.heightAnchor.constraint(equalToConstant: 16)
        ])
        return d
    }

    private func updateModeLabel() {
        if config.polishClean == .off && config.polishFormat == .off {
            modeChipButton.configure(symbol: "text.alignleft", title: "原样")
        } else if config.polishProvider == .flash {
            modeChipButton.configure(symbol: "bolt.fill", title: "Flash")
        } else {
            modeChipButton.configure(symbol: "cpu", title: "Q4")
        }
    }

    private func normalizedTouchFocus(from event: UIEvent?) -> CGPoint {
        guard let pt = event?.allTouches?.first?.location(in: view),
              view.bounds.width > 0, view.bounds.height > 0 else {
            return NBAntigravityHalo.defaultFocus
        }
        return CGPoint(
            x: min(0.92, max(0.08, pt.x / view.bounds.width)),
            y: min(0.88, max(0.16, pt.y / view.bounds.height))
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

    /// 工业级全框清空并可选插入新正文：
    /// 解决 iOS UITextDocumentProxy 在多行换行符截断及异步 IPC 延迟下「删不干净」的经典问题。
    private func replaceAllInputText(with newText: String) {
        clearAllInputText(remainingRounds: 6) { [weak self] in
            guard let self else { return }
            if !newText.isEmpty {
                self.textDocumentProxy.insertText(newText)
            }
            self.updateReturnButtonState()
        }
    }

    private func clearAllInputText(remainingRounds: Int, completion: @escaping () -> Void) {
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        if !after.isEmpty {
            textDocumentProxy.adjustTextPosition(byCharacterOffset: after.count)
            // 给宿主 App 一个极短时间片完成光标移动，再继续删除
            if remainingRounds > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                    self?.clearAllInputText(remainingRounds: remainingRounds - 1, completion: completion)
                }
                return
            }
        }

        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        if !before.isEmpty {
            let count = min(before.count, 400)
            for _ in 0..<count {
                textDocumentProxy.deleteBackward()
            }
        } else if textDocumentProxy.hasText {
            // 光标停在多行文本的换行边界，documentContextBeforeInput 短暂为空但全局仍有文字：删穿换行符
            for _ in 0..<8 {
                guard textDocumentProxy.hasText else { break }
                textDocumentProxy.deleteBackward()
            }
        }

        let stillHasText = textDocumentProxy.hasText
            || !(textDocumentProxy.documentContextBeforeInput ?? "").isEmpty
            || !(textDocumentProxy.documentContextAfterInput ?? "").isEmpty

        if stillHasText && remainingRounds > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                self?.clearAllInputText(remainingRounds: remainingRounds - 1, completion: completion)
            }
        } else {
            completion()
        }
    }

    // MARK: - 纯「按住改」按钮交互（无状态切换，按住即改，上滑取消，松手全框生效）

    @objc private func editTouchDown(_ sender: UIButton, with event: UIEvent?) {
        guard phase == .idle else { return }
        guard hasFullAccess else {
            setPreview("请开启允许完全访问", isMuted: true)
            return
        }
        let fullText = readFullInputText().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fullText.isEmpty else {
            if config.haptics { impactSoft.impactOccurred() }
            flashCanvasFeedback("输入框为空，无法改稿", icon: "wand.and.stars")
            return
        }

        editTouchDownAt = Date()
        editTouchStartPoint = event?.allTouches?.first?.location(in: view)
            ?? sender.convert(CGPoint(x: sender.bounds.midX, y: sender.bounds.midY), to: view)

        preRollSamples.removeAll()
        maxLevelInSession = 0
        agc.reset()
        tail.reset()

        recordingIntent = .editAll(snapshot: fullText)
        haloView.isEditingTone = true
        haloView.touchFocus = buttonNormalizedCenter(editButton)
        haloView.startAnimating()

        // 0ms 立即进入改稿收音，无需等待切换
        bridge.startCapture()
        promoteArmingToListening()
    }

    @objc private func editTouchDrag(_ sender: UIButton, with event: UIEvent?) {
        guard case .editAll = recordingIntent,
              phase == .listening || phase == .cancelling,
              let pt = event?.allTouches?.first?.location(in: view) else { return }

        haloView.touchFocus = normalizedTouchFocus(from: event)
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

        guard case .editAll = recordingIntent else { return }

        if phase == .cancelling {
            cancelListening(silent: false)
            return
        }

        if phase == .listening {
            if held < 0.18 {
                // 误触轻点：不留状态，温和提示按住使用
                cancelListening(silent: true)
                flashCanvasFeedback("按住「改稿」说出修改要求", icon: "wand.and.stars")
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
        let action = config.action(for: gesture)
        let spell = spellKind(for: gesture)
        switch action {
        case .deleteAll: performDeleteAll(spell: spell, endPoint: endPoint)
        case .undo: performUndo(spell: spell, endPoint: endPoint)
        case .newline: performNewlineGesture(spell: spell, endPoint: endPoint)
        case .send: performSendGesture(spell: spell, endPoint: endPoint)
        case .pasteText: performPasteTextGesture(spell: spell, endPoint: endPoint)
        case .copyAll: performCopyAllGesture(spell: spell, endPoint: endPoint)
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
        updateReturnButtonState()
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
        guard !deleted.isEmpty || textDocumentProxy.hasText else {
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
        }
        feedbackResetWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.15, execute: work)
    }

    private var isSubmitReturnKey: Bool {
        switch textDocumentProxy.returnKeyType {
        case .send, .search, .google, .yahoo, .go, .join, .route:
            return true
        default:
            return false
        }
    }

    private func updateReturnButtonState() {
        let title: String
        switch textDocumentProxy.returnKeyType {
        case .send: title = "发送"
        case .search, .google, .yahoo: title = "搜索"
        case .go: title = "前往"
        case .done: title = "完成"
        case .next: title = "下一项"
        default: title = "换行"
        }
        returnButton.setTitle(title, for: .normal)

        let hasContent = textDocumentProxy.hasText || !readFullInputText().isEmpty
        if isSubmitReturnKey {
            // 发送 / 搜索 / 前往：输入框为空时明确禁用不可点；有内容时点亮高对比主按钮
            returnButton.isPrimaryProminent = true
            returnButton.isEnabled = hasContent
        } else {
            // 普通换行 / 完成 / 下一项：使用克制常规键帽外观，与高对比「发送」形成一眼可辨的语义区分
            returnButton.isPrimaryProminent = (textDocumentProxy.returnKeyType == .done)
            returnButton.isEnabled = true
        }
    }

    private func setPreview(_ text: String, isMuted: Bool = false) {
        previewLabel.text = text
        let dark = traitCollection.userInterfaceStyle == .dark
        switch config.activeSkin {
        case .azeroth:
            if dark {
                previewLabel.textColor = isMuted
                    ? UIColor(red: 0.84, green: 0.78, blue: 0.66, alpha: 0.68)
                    : UIColor(red: 0.98, green: 0.92, blue: 0.76, alpha: 0.96)
            } else {
                previewLabel.textColor = isMuted
                    ? UIColor(red: 0.42, green: 0.33, blue: 0.22, alpha: 0.72)
                    : UIColor(red: 0.18, green: 0.13, blue: 0.08, alpha: 0.94)
            }
        case .jellyDragon:
            if dark {
                previewLabel.textColor = isMuted
                    ? UIColor(red: 0.95, green: 0.82, blue: 0.88, alpha: 0.66)
                    : UIColor(red: 0.99, green: 0.93, blue: 0.96, alpha: 0.95)
            } else {
                previewLabel.textColor = isMuted
                    ? UIColor(red: 0.56, green: 0.38, blue: 0.46, alpha: 0.72)
                    : UIColor(red: 0.34, green: 0.19, blue: 0.26, alpha: 0.92)
            }
        case .default:
            previewLabel.textColor = isMuted ? .tertiaryLabel : .label
        }
    }

    // MARK: - 音频桥与 ASR 链路

    private func setupBridge() {
        bridge.onCaptureStarted = { [weak self] in
            guard let self, self.phase == .listening else { return }
            if case .editAll = self.recordingIntent {
                self.setPreview("请说出修改要求…", isMuted: true)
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

            guard (self.phase == .listening || self.phase == .cancelling || self.pendingFinalTaskId != nil),
                  let taskId = self.currentTaskId else { return }

            self.haloView.targetLevel = self.phase == .cancelling ? 0.08 : level
            let processed = self.agc.process(rawSamples)
            self.asr.sendAudioChunk(
                taskId: taskId,
                samples: processed,
                isFinal: false,
                timeStart: self.taskStartTime,
                context: NBHotwordsStore.contextString(),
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
        }
    }

    private func setupASR() {
        asr.onState = { [weak self] connected in
            guard let self else { return }
            self.invitePromptView.setConnectionState(connected ? .online : .connecting)
            if self.phase == .idle && self.previewLabel.text == "连接中…" && connected {
                self.setPreview("", isMuted: true)
            }
        }
        asr.onResult = { [weak self] taskId, isFinal, text in
            guard let self, taskId == self.currentTaskId else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !isFinal {
                if self.config.streamPreview, !trimmed.isEmpty, self.phase == .listening {
                    self.setPreview(trimmed, isMuted: false)
                }
                return
            }
            self.handleFinalTranscript(trimmed)
        }
    }

    private func connectASRIfNeeded() {
        guard let url = config.asrURL else {
            invitePromptView.setConnectionState(.offline)
            return
        }
        if !asr.connected || asr.url != url {
            invitePromptView.setConnectionState(.connecting)
            asr.connect(to: url)
        } else {
            invitePromptView.setConnectionState(.online)
        }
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
        haloView.touchFocus = normalizedTouchFocus(from: event)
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
        connectASRIfNeeded()
        currentTaskId = UUID().uuidString
        taskStartTime = Date().timeIntervalSince1970

        if config.haptics { impactMedium.impactOccurred() }
        transition(to: .listening)

        if !preRollSamples.isEmpty, let taskId = currentTaskId {
            let processed = agc.process(preRollSamples)
            preRollSamples.removeAll()
            asr.sendAudioChunk(
                taskId: taskId,
                samples: processed,
                isFinal: false,
                timeStart: taskStartTime,
                context: NBHotwordsStore.contextString(),
                language: config.language
            )
        }
    }

    private func cancelListening(silent: Bool) {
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
        let waitSeconds = tail.waitDuration(releasedAt: now, configuredTail: 0.28) + AdaptiveTail.flushDelay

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
            if self.maxLevelInSession < AdaptiveTail.voiceThreshold {
                self.bridge.stopCapture()
                self.currentTaskId = nil
                self.recordingIntent = .dictate
                self.transition(to: .idle)
                self.flashCanvasFeedback("未检测到人声", icon: nil)
                return
            }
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
        finalSentAt = Date()
        asr.sendAudioChunk(
            taskId: taskId,
            samples: [],
            isFinal: true,
            timeStart: taskStartTime,
            context: NBHotwordsStore.contextString(),
            language: config.language
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            guard let self, self.phase == .processing, self.currentTaskId == taskId else { return }
            self.currentTaskId = nil
            self.recordingIntent = .dictate
            self.transition(to: .idle)
            self.setPreview("识别超时", isMuted: true)
        }
    }

    private func handleFinalTranscript(_ raw: String) {
        currentTaskId = nil
        pendingFinalTaskId = nil
        let intent = recordingIntent
        recordingIntent = .dictate

        guard !raw.isEmpty else {
            transition(to: .idle)
            setPreview("", isMuted: true)
            return
        }

        let hotwords = NBHotwordsStore.hotwords()
        let rules = NBHotwordsStore.rules()
        if HotwordEcho.resolve(raw, words: hotwords, retry: false) != .accept(raw) {
            transition(to: .idle)
            setPreview("", isMuted: true)
            return
        }

        let asrReturnedAt = Date()
        let asrStart = finalSentAt ?? releasedAt ?? asrReturnedAt
        let asrMs = max(0, Int((asrReturnedAt.timeIntervalSince(asrStart) * 1000).rounded()))
        let memory = NBMemoryStore.loadSanitized()

        switch intent {
        case .editAll(let snapshot):
            setPreview("改稿：\(raw)", isMuted: true)
            NBPolishClient.shared.editFullText(
                source: snapshot,
                instruction: raw,
                config: config,
                hotwords: hotwords,
                memory: memory
            ) { [weak self] edited, note in
                guard let self else { return }
                let doneAt = Date()
                let editMs = max(0, Int((doneAt.timeIntervalSince(asrReturnedAt) * 1000).rounded()))
                let totalMs = asrMs + editMs
                if let edited, !edited.isEmpty, edited != snapshot {
                    self.replaceAllInputText(with: edited)
                    self.pushUndo(.replaceAll(previous: snapshot, current: edited))
                    self.pendingConfirmedEdit = (before: snapshot, instruction: raw, after: edited)
                    NBHistoryStore.append(
                        raw: "[\(raw)] \(snapshot)",
                        final: edited,
                        providerTag: "改稿",
                        note: note,
                        asrMs: asrMs,
                        polishMs: editMs,
                        totalMs: totalMs
                    )
                    if self.config.haptics { self.impactMedium.impactOccurred() }
                    self.setPreview("\(totalMs)ms · 已改稿", isMuted: false)
                    self.flashCanvasFeedback("已改稿 · 右滑可还原", icon: "checkmark")
                } else {
                    self.setPreview(note, isMuted: true)
                    self.flashCanvasFeedback(note, icon: nil)
                }
                self.transition(to: .idle)
            }

        case .dictate:
            setPreview(raw, isMuted: false)
            let beforeInput = textDocumentProxy.documentContextBeforeInput
            let providerTag = (config.polishClean == .off && config.polishFormat == .off) ? "原样" : config.polishProvider.shortTag

            NBPolishClient.shared.processAndPolish(
                raw,
                config: config,
                hotwords: hotwords,
                rules: rules,
                memory: memory
            ) { [weak self] polished, note in
                guard let self else { return }
                let doneAt = Date()
                let polishMs = max(0, Int((doneAt.timeIntervalSince(asrReturnedAt) * 1000).rounded()))
                let totalMs = asrMs + polishMs
                let final = NBDeliveryFormat.finalize(polished, beforeInput: beforeInput, config: self.config)
                if !final.isEmpty {
                    self.textDocumentProxy.insertText(final)
                    self.pushUndo(.removeInserted(final))
                    self.updateReturnButtonState()
                    NBHistoryStore.append(
                        raw: raw,
                        final: final,
                        providerTag: providerTag,
                        note: note,
                        asrMs: asrMs,
                        polishMs: polishMs,
                        totalMs: totalMs
                    )
                    if self.config.haptics { self.impactSoft.impactOccurred() }
                    self.setPreview("\(totalMs)ms · \(final)", isMuted: false)
                } else {
                    self.setPreview("", isMuted: true)
                }
                self.transition(to: .idle)
            }
        }
    }

    private func transition(to newPhase: CanvasPhase) {
        phase = newPhase
        let isEditingActive: Bool
        if case .editAll = recordingIntent, newPhase == .listening || newPhase == .processing {
            isEditingActive = true
        } else {
            isEditingActive = false
        }
        editButton.isEditEngaged = isEditingActive
        haloView.isEditingTone = isEditingActive

        switch newPhase {
        case .idle, .arming, .gesturing:
            haloView.setMode(.idle)
            haloView.targetLevel = 0
            if newPhase == .idle && feedbackResetWorkItem == nil {
                invitePromptView.showIdleInvite()
            }
        case .listening:
            feedbackResetWorkItem?.cancel()
            feedbackResetWorkItem = nil
            haloView.setMode(.listening)
            if case .editAll = recordingIntent {
                invitePromptView.showStatus(
                    "说出修改要求 · 上滑取消",
                    icon: "wand.and.stars",
                    color: UIColor(red: 0.43, green: 0.37, blue: 0.96, alpha: 1.0),
                    alpha: 0.92
                )
            } else {
                let dark = traitCollection.userInterfaceStyle == .dark
                let listenColor: UIColor
                switch config.activeSkin {
                case .azeroth:
                    listenColor = dark ? UIColor(red: 0.90, green: 0.84, blue: 0.70, alpha: 0.78) : UIColor(red: 0.40, green: 0.30, blue: 0.16, alpha: 0.78)
                case .jellyDragon:
                    listenColor = dark ? UIColor(red: 0.98, green: 0.84, blue: 0.90, alpha: 0.82) : UIColor(red: 0.52, green: 0.30, blue: 0.40, alpha: 0.78)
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
            haloView.setMode(.cancelling)
            invitePromptView.showStatus("松手取消", icon: nil, color: .systemRed, alpha: 1.0)
        case .processing:
            haloView.setMode(.processing)
            let skin = config.activeSkin
            let dark = traitCollection.userInterfaceStyle == .dark
            if case .editAll = recordingIntent {
                let editText: String
                let editColor: UIColor
                switch skin {
                case .azeroth:
                    editText = "奥术重铸中…"
                    editColor = dark ? UIColor(red: 0.34, green: 0.88, blue: 0.56, alpha: 1.0) : UIColor(red: 0.10, green: 0.54, blue: 0.32, alpha: 1.0)
                case .jellyDragon:
                    editText = "星绒改稿中…"
                    editColor = dark ? UIColor(red: 0.98, green: 0.70, blue: 0.86, alpha: 1.0) : UIColor(red: 0.78, green: 0.34, blue: 0.56, alpha: 1.0)
                case .default:
                    editText = "改稿中…"
                    editColor = UIColor(red: 0.43, green: 0.37, blue: 0.96, alpha: 1.0)
                }
                invitePromptView.showStatus(editText, icon: "wand.and.stars", color: editColor, alpha: 0.92)
            } else {
                let procText: String
                let procColor: UIColor
                switch skin {
                case .azeroth:
                    procText = "法术引导中…"
                    procColor = dark ? UIColor(red: 0.95, green: 0.82, blue: 0.46, alpha: 0.92) : UIColor(red: 0.52, green: 0.36, blue: 0.10, alpha: 0.92)
                case .jellyDragon:
                    procText = "绒云整理中…"
                    procColor = dark ? UIColor(red: 0.98, green: 0.82, blue: 0.88, alpha: 0.92) : UIColor(red: 0.58, green: 0.32, blue: 0.44, alpha: 0.90)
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

/// 魔兽世界游戏级双态自适应背景板：
/// - 浅色模式：暴风城 · 圣光羊皮纸法典（明亮象牙暖白径向微光 + 锻造古铜金顶线 + 暴风城金纹角标）
/// - 深色模式：达拉然 · 暗夜秘境（深邃紫蓝暗角 + 圣光锻造金线 + 四角符文角标）
private final class NBAzerothBackdropView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentScaleFactor = UIScreen.main.scale
    }

    required init?(coder: NSCoder) { fatalError() }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let dark = traitCollection.userInterfaceStyle == .dark

        // 1. 径向景深游戏面板底
        let bgColors: CFArray = dark
            ? [
                UIColor(red: 0.145, green: 0.118, blue: 0.245, alpha: 0.98).cgColor,
                UIColor(red: 0.082, green: 0.070, blue: 0.142, alpha: 0.98).cgColor,
                UIColor(red: 0.042, green: 0.036, blue: 0.072, alpha: 0.99).cgColor
            ] as CFArray
            : [
                UIColor(red: 0.992, green: 0.976, blue: 0.938, alpha: 0.96).cgColor, // 中心圣光暖白
                UIColor(red: 0.958, green: 0.928, blue: 0.862, alpha: 0.97).cgColor, // 象牙羊皮纸
                UIColor(red: 0.916, green: 0.874, blue: 0.788, alpha: 0.98).cgColor  // 边缘微暖暗角
            ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bgColors, locations: [0.0, 0.56, 1.0]) {
            let center = CGPoint(x: rect.midX, y: rect.height * 0.44)
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: 10, endCenter: center, endRadius: max(rect.width, rect.height) * 0.72, options: [.drawsAfterEndLocation])
        }

        // 2. 顶部锻造古铜金高光线
        let goldBar: CFArray = dark
            ? [
                UIColor(red: 0.52, green: 0.39, blue: 0.14, alpha: 0.20).cgColor,
                UIColor(red: 0.98, green: 0.84, blue: 0.46, alpha: 0.78).cgColor,
                UIColor(red: 0.52, green: 0.39, blue: 0.14, alpha: 0.20).cgColor
            ] as CFArray
            : [
                UIColor(red: 0.72, green: 0.55, blue: 0.22, alpha: 0.18).cgColor,
                UIColor(red: 0.82, green: 0.62, blue: 0.18, alpha: 0.72).cgColor,
                UIColor(red: 0.72, green: 0.55, blue: 0.22, alpha: 0.18).cgColor
            ] as CFArray
        if let lineGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: goldBar, locations: [0.0, 0.5, 1.0]) {
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: 0, width: rect.width, height: 1.2))
            ctx.drawLinearGradient(lineGrad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: rect.width, y: 0), options: [])
            ctx.restoreGState()
        }
        ctx.setFillColor((dark ? UIColor.black.withAlphaComponent(0.55) : UIColor.white.withAlphaComponent(0.65)).cgColor)
        ctx.fill(CGRect(x: 0, y: 1.2, width: rect.width, height: 0.8))

        // 3. 左右两侧暴风城/达拉然金属符文角标
        let filigreeColor = dark
            ? UIColor(red: 0.92, green: 0.76, blue: 0.36, alpha: 0.30).cgColor
            : UIColor(red: 0.68, green: 0.50, blue: 0.16, alpha: 0.34).cgColor
        ctx.saveGState()
        ctx.setStrokeColor(filigreeColor)
        ctx.setLineWidth(1.0)
        let pad: CGFloat = 7
        let len: CGFloat = 14
        ctx.move(to: CGPoint(x: pad, y: pad + len))
        ctx.addLine(to: CGPoint(x: pad, y: pad))
        ctx.addLine(to: CGPoint(x: pad + len, y: pad))
        ctx.move(to: CGPoint(x: rect.width - pad - len, y: pad))
        ctx.addLine(to: CGPoint(x: rect.width - pad, y: pad))
        ctx.addLine(to: CGPoint(x: rect.width - pad, y: pad + len))
        ctx.strokePath()
        ctx.restoreGState()
    }
}

/// 绒云粉龙 · 梦境半透毛绒背景（Jellycat 玫瑰龙 / 晴空龙灵感，不画具象龙，重在半透奶霜粉 + 蓬松云雾 + 玫瑰金丝绒光感）
private final class NBJellyDragonBackdropView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentScaleFactor = UIScreen.main.scale
    }

    required init?(coder: NSCoder) { fatalError() }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let dark = traitCollection.userInterfaceStyle == .dark

        // 1. 偏透明的奶霜淡粉底雾（刻意保留半透呼吸感，让系统键盘毛玻璃自然透出）
        let veilColors: CFArray = dark
            ? [
                UIColor(red: 0.21, green: 0.13, blue: 0.19, alpha: 0.78).cgColor,
                UIColor(red: 0.14, green: 0.09, blue: 0.14, alpha: 0.82).cgColor,
                UIColor(red: 0.10, green: 0.065, blue: 0.11, alpha: 0.86).cgColor
            ] as CFArray
            : [
                UIColor(red: 1.00, green: 0.955, blue: 0.972, alpha: 0.68).cgColor, // 中心奶霜白粉
                UIColor(red: 0.996, green: 0.898, blue: 0.936, alpha: 0.62).cgColor, // 玫瑰奶昔淡粉
                UIColor(red: 0.968, green: 0.848, blue: 0.908, alpha: 0.70).cgColor  // 柔焦粉紫边缘
            ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: veilColors, locations: [0.0, 0.58, 1.0]) {
            let center = CGPoint(x: rect.midX, y: rect.height * 0.42)
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: 12, endCenter: center, endRadius: max(rect.width, rect.height) * 0.74, options: [.drawsAfterEndLocation])
        }

        // 2. 四角蓬松云朵柔雾团（营造毛茸茸软绵绵的粉彩梦境空气感）
        func cloudPuff(cx: CGFloat, cy: CGFloat, rx: CGFloat, ry: CGFloat, color: UIColor) {
            let stops = [
                color.cgColor,
                color.withAlphaComponent(color.cgColor.alpha * 0.45).cgColor,
                UIColor.clear.cgColor
            ] as CFArray
            guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: stops, locations: [0, 0.48, 1]) else { return }
            ctx.saveGState()
            ctx.translateBy(x: cx, y: cy)
            ctx.scaleBy(x: rx, y: ry)
            ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
            ctx.restoreGState()
        }

        if dark {
            cloudPuff(cx: rect.width * 0.16, cy: rect.height * 0.24, rx: rect.width * 0.34, ry: rect.height * 0.38, color: UIColor(red: 1.00, green: 0.64, blue: 0.80, alpha: 0.14))
            cloudPuff(cx: rect.width * 0.84, cy: rect.height * 0.28, rx: rect.width * 0.32, ry: rect.height * 0.36, color: UIColor(red: 0.82, green: 0.68, blue: 1.00, alpha: 0.13))
            cloudPuff(cx: rect.width * 0.50, cy: rect.height * 0.88, rx: rect.width * 0.48, ry: rect.height * 0.28, color: UIColor(red: 1.00, green: 0.76, blue: 0.72, alpha: 0.10))
        } else {
            cloudPuff(cx: rect.width * 0.14, cy: rect.height * 0.22, rx: rect.width * 0.36, ry: rect.height * 0.40, color: UIColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 0.46))
            cloudPuff(cx: rect.width * 0.86, cy: rect.height * 0.26, rx: rect.width * 0.34, ry: rect.height * 0.38, color: UIColor(red: 0.90, green: 0.82, blue: 1.00, alpha: 0.26))
            cloudPuff(cx: rect.width * 0.52, cy: rect.height * 0.90, rx: rect.width * 0.52, ry: rect.height * 0.30, color: UIColor(red: 1.00, green: 0.86, blue: 0.82, alpha: 0.26))
        }

        // 3. 毛绒面料纤维质感：一次性绘制上千根极短的细绒丝（顺毛方向略微向下），营造真实的绒布 / 毛绒玩偶表面
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func rnd() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) & 0xFFFFFF) / CGFloat(0xFFFFFF)
        }
        let fiberCount = Int(rect.width * rect.height / 70)
        let fiberLight = dark ? UIColor(red: 1.00, green: 0.86, blue: 0.93, alpha: 1) : UIColor.white
        let fiberDeep = dark ? UIColor(red: 0.98, green: 0.62, blue: 0.80, alpha: 1) : UIColor(red: 0.93, green: 0.62, blue: 0.75, alpha: 1)
        ctx.saveGState()
        ctx.setLineCap(.round)
        for i in 0..<fiberCount {
            let x = rnd() * rect.width
            let y = rnd() * rect.height
            let angle = CGFloat.pi / 2 + (rnd() - 0.5) * 1.6
            let len = 1.6 + rnd() * 2.8
            let isHighlight = (i % 2 == 0)
            let alpha = isHighlight
                ? (dark ? 0.05 + rnd() * 0.07 : 0.22 + rnd() * 0.26)
                : (dark ? 0.04 + rnd() * 0.06 : 0.06 + rnd() * 0.08)
            ctx.setStrokeColor((isHighlight ? fiberLight : fiberDeep).withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(0.4 + rnd() * 0.35)
            ctx.move(to: CGPoint(x: x, y: y))
            ctx.addLine(to: CGPoint(x: x + cos(angle) * len, y: y + sin(angle) * len))
            ctx.strokePath()
        }
        ctx.restoreGState()

        // 4. 顶部玫瑰金细丝光边（呼应 Jellycat 龙翼的微闪玫瑰金光泽）
        let silkBar: CFArray = dark
            ? [
                UIColor(red: 0.96, green: 0.72, blue: 0.82, alpha: 0.10).cgColor,
                UIColor(red: 1.00, green: 0.82, blue: 0.88, alpha: 0.54).cgColor,
                UIColor(red: 0.96, green: 0.72, blue: 0.82, alpha: 0.10).cgColor
            ] as CFArray
            : [
                UIColor(red: 0.92, green: 0.68, blue: 0.78, alpha: 0.12).cgColor,
                UIColor(red: 0.94, green: 0.68, blue: 0.78, alpha: 0.58).cgColor,
                UIColor(red: 0.92, green: 0.68, blue: 0.78, alpha: 0.12).cgColor
            ] as CFArray
        if let lineGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: silkBar, locations: [0.0, 0.5, 1.0]) {
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: 0, width: rect.width, height: 1.0))
            ctx.drawLinearGradient(lineGrad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: rect.width, y: 0), options: [])
            ctx.restoreGState()
        }
    }
}

private final class NBKeySurfaceView: UIView {
    private let bevelGradient = CAGradientLayer()
    private let topHighlight = CALayer()

    var skin: NBKeyboardSkin = .default {
        didSet { applyAppearance() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 11
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5
        layer.shadowOffset = CGSize(width: 0, height: 1.5)
        layer.shadowRadius = 1.5

        bevelGradient.cornerRadius = 11
        bevelGradient.cornerCurve = .continuous
        bevelGradient.startPoint = CGPoint(x: 0.5, y: 0)
        bevelGradient.endPoint = CGPoint(x: 0.5, y: 1)
        layer.insertSublayer(bevelGradient, at: 0)

        topHighlight.backgroundColor = UIColor(red: 1.0, green: 0.89, blue: 0.58, alpha: 0.36).cgColor
        layer.addSublayer(topHighlight)
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        bevelGradient.frame = bounds
        topHighlight.frame = CGRect(x: 8, y: 0.6, width: max(0, bounds.width - 16), height: 0.7)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyAppearance()
    }

    private func applyAppearance() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let radius: CGFloat = (skin == .jellyDragon) ? 14 : 11
        layer.cornerRadius = radius
        bevelGradient.cornerRadius = radius

        if skin == .jellyDragon {
            backgroundColor = .clear
            bevelGradient.isHidden = false
            topHighlight.isHidden = false
            if dark {
                bevelGradient.colors = [
                    UIColor(red: 0.30, green: 0.19, blue: 0.27, alpha: 0.66).cgColor,
                    UIColor(red: 0.20, green: 0.12, blue: 0.19, alpha: 0.74).cgColor
                ]
                topHighlight.backgroundColor = UIColor(red: 1.00, green: 0.86, blue: 0.92, alpha: 0.28).cgColor
                layer.borderColor = UIColor(red: 0.96, green: 0.74, blue: 0.84, alpha: 0.34).cgColor
                layer.shadowColor = UIColor(red: 0.98, green: 0.64, blue: 0.80, alpha: 1.0).cgColor
                layer.shadowOpacity = 0.22
                layer.shadowRadius = 4.5
            } else {
                // 软乎乎半透奶霜粉绒键帽
                bevelGradient.colors = [
                    UIColor(red: 1.00, green: 0.985, blue: 0.992, alpha: 0.74).cgColor,
                    UIColor(red: 1.00, green: 0.920, blue: 0.952, alpha: 0.78).cgColor
                ]
                topHighlight.backgroundColor = UIColor.white.withAlphaComponent(0.92).cgColor
                layer.borderColor = UIColor(red: 0.92, green: 0.68, blue: 0.78, alpha: 0.44).cgColor
                layer.shadowColor = UIColor(red: 0.90, green: 0.56, blue: 0.70, alpha: 1.0).cgColor
                layer.shadowOpacity = 0.20
                layer.shadowRadius = 4.5
            }
            layer.borderWidth = 0.7
            return
        }

        if skin == .azeroth {
            backgroundColor = .clear
            bevelGradient.isHidden = false
            topHighlight.isHidden = false
            if dark {
                bevelGradient.colors = [
                    UIColor(red: 0.21, green: 0.18, blue: 0.34, alpha: 0.96).cgColor,
                    UIColor(red: 0.11, green: 0.095, blue: 0.19, alpha: 0.98).cgColor
                ]
                topHighlight.backgroundColor = UIColor(red: 1.0, green: 0.89, blue: 0.58, alpha: 0.36).cgColor
                layer.borderColor = UIColor(red: 0.88, green: 0.72, blue: 0.32, alpha: 0.42).cgColor
                layer.shadowOpacity = 0.55
            } else {
                // 暴风城象牙大理石锻造键帽
                bevelGradient.colors = [
                    UIColor(red: 1.00, green: 0.992, blue: 0.968, alpha: 0.98).cgColor,
                    UIColor(red: 0.935, green: 0.898, blue: 0.818, alpha: 0.98).cgColor
                ]
                topHighlight.backgroundColor = UIColor.white.withAlphaComponent(0.90).cgColor
                layer.borderColor = UIColor(red: 0.72, green: 0.55, blue: 0.22, alpha: 0.42).cgColor
                layer.shadowOpacity = 0.18
            }
            layer.borderWidth = 0.8
            layer.shadowColor = UIColor.black.cgColor
            return
        }
        bevelGradient.isHidden = true
        topHighlight.isHidden = true
        backgroundColor = dark
            ? UIColor(white: 1.0, alpha: 0.145)
            : UIColor(white: 1.0, alpha: 0.94)
        layer.borderWidth = 0.5
        layer.borderColor = dark
            ? UIColor(white: 1.0, alpha: 0.08).cgColor
            : UIColor(white: 0.0, alpha: 0.05).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = dark ? 0.28 : 0.12
    }
}

private final class NBKeyButton: UIButton {
    enum Style {
        case regular
        case edit
        case primary
    }

    private let style: Style
    private let bevelGradient = CAGradientLayer()
    private let topHighlight = CALayer()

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

        bevelGradient.cornerRadius = 11
        bevelGradient.cornerCurve = .continuous
        bevelGradient.startPoint = CGPoint(x: 0.5, y: 0)
        bevelGradient.endPoint = CGPoint(x: 0.5, y: 1)
        layer.insertSublayer(bevelGradient, at: 0)

        topHighlight.backgroundColor = UIColor(red: 1.0, green: 0.90, blue: 0.60, alpha: 0.38).cgColor
        layer.addSublayer(topHighlight)
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        bevelGradient.frame = bounds
        topHighlight.frame = CGRect(x: 8, y: 0.6, width: max(0, bounds.width - 16), height: 0.7)
        if let iv = imageView { bringSubviewToFront(iv) }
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

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyAppearance()
    }

    private func applyAppearance() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let radius: CGFloat = (skin == .jellyDragon) ? 14 : 11
        layer.cornerRadius = radius
        bevelGradient.cornerRadius = radius
        layer.shadowColor = UIColor.black.cgColor

        if skin == .jellyDragon {
            let keyTop = dark
                ? UIColor(red: 0.30, green: 0.19, blue: 0.27, alpha: 0.66).cgColor
                : UIColor(red: 1.00, green: 0.985, blue: 0.992, alpha: 0.74).cgColor
            let keyBot = dark
                ? UIColor(red: 0.20, green: 0.12, blue: 0.19, alpha: 0.74).cgColor
                : UIColor(red: 1.00, green: 0.920, blue: 0.952, alpha: 0.78).cgColor
            let roseBorder = dark
                ? UIColor(red: 0.96, green: 0.74, blue: 0.84, alpha: 0.34).cgColor
                : UIColor(red: 0.92, green: 0.68, blue: 0.78, alpha: 0.44).cgColor
            let mainInk = dark
                ? UIColor(red: 0.99, green: 0.92, blue: 0.95, alpha: 0.95)
                : UIColor(red: 0.36, green: 0.20, blue: 0.27, alpha: 0.92)
            let blushShadow = dark
                ? UIColor(red: 0.98, green: 0.64, blue: 0.80, alpha: 1.0).cgColor
                : UIColor(red: 0.90, green: 0.56, blue: 0.70, alpha: 1.0).cgColor
            topHighlight.backgroundColor = dark
                ? UIColor(red: 1.00, green: 0.86, blue: 0.92, alpha: 0.28).cgColor
                : UIColor.white.withAlphaComponent(0.92).cgColor
            backgroundColor = .clear
            layer.borderWidth = 0.7

            switch style {
            case .regular:
                bevelGradient.isHidden = false
                topHighlight.isHidden = false
                bevelGradient.colors = [keyTop, keyBot]
                tintColor = mainInk
                layer.borderColor = roseBorder
                layer.shadowColor = blushShadow
                layer.shadowOpacity = dark ? 0.22 : 0.20
                layer.shadowRadius = 4.5
            case .edit:
                bevelGradient.isHidden = false
                topHighlight.isHidden = false
                if isEditEngaged {
                    bevelGradient.colors = [
                        UIColor(red: 0.96, green: 0.54, blue: 0.76, alpha: 0.96).cgColor,
                        UIColor(red: 0.76, green: 0.52, blue: 0.96, alpha: 0.96).cgColor
                    ]
                    tintColor = .white
                    imageView?.tintColor = .white
                    setTitleColor(.white, for: .normal)
                    layer.borderColor = UIColor(red: 1.0, green: 0.88, blue: 0.94, alpha: 0.75).cgColor
                    layer.shadowColor = UIColor(red: 0.96, green: 0.54, blue: 0.78, alpha: 1.0).cgColor
                    layer.shadowOpacity = 0.44
                    layer.shadowRadius = 7.0
                } else {
                    bevelGradient.colors = [keyTop, keyBot]
                    let wandColor = dark
                        ? UIColor(red: 1.00, green: 0.72, blue: 0.86, alpha: 1.0)
                        : UIColor(red: 0.84, green: 0.40, blue: 0.62, alpha: 1.0)
                    tintColor = wandColor
                    imageView?.tintColor = wandColor
                    setTitleColor(mainInk, for: .normal)
                    layer.borderColor = roseBorder
                    layer.shadowColor = blushShadow
                    layer.shadowOpacity = dark ? 0.22 : 0.20
                    layer.shadowRadius = 4.5
                }
            case .primary:
                if !isEnabled {
                    bevelGradient.isHidden = true
                    topHighlight.isHidden = true
                    backgroundColor = dark
                        ? UIColor(red: 0.24, green: 0.15, blue: 0.22, alpha: 0.44)
                        : UIColor(red: 0.96, green: 0.86, blue: 0.90, alpha: 0.52)
                    let muted = dark
                        ? UIColor(red: 0.92, green: 0.78, blue: 0.84, alpha: 0.36)
                        : UIColor(red: 0.58, green: 0.40, blue: 0.48, alpha: 0.42)
                    tintColor = muted
                    setTitleColor(muted, for: .normal)
                    setTitleColor(muted, for: .disabled)
                    layer.borderColor = UIColor(red: 0.92, green: 0.68, blue: 0.78, alpha: 0.18).cgColor
                    layer.shadowOpacity = 0
                } else if isPrimaryProminent {
                    bevelGradient.isHidden = false
                    topHighlight.isHidden = false
                    if dark {
                        bevelGradient.colors = [
                            UIColor(red: 0.99, green: 0.72, blue: 0.84, alpha: 0.96).cgColor,
                            UIColor(red: 0.89, green: 0.50, blue: 0.68, alpha: 0.96).cgColor
                        ]
                        let berryInk = UIColor(red: 0.18, green: 0.08, blue: 0.14, alpha: 1.0)
                        tintColor = berryInk
                        setTitleColor(berryInk, for: .normal)
                        layer.borderColor = UIColor(red: 1.00, green: 0.88, blue: 0.93, alpha: 0.76).cgColor
                        layer.shadowColor = UIColor(red: 0.98, green: 0.62, blue: 0.78, alpha: 1.0).cgColor
                    } else {
                        bevelGradient.colors = [
                            UIColor(red: 0.96, green: 0.56, blue: 0.73, alpha: 0.95).cgColor,
                            UIColor(red: 0.86, green: 0.42, blue: 0.61, alpha: 0.96).cgColor
                        ]
                        let creamWhite = UIColor(red: 1.0, green: 0.98, blue: 0.99, alpha: 1.0)
                        tintColor = creamWhite
                        setTitleColor(creamWhite, for: .normal)
                        layer.borderColor = UIColor(red: 1.00, green: 0.84, blue: 0.90, alpha: 0.80).cgColor
                        layer.shadowColor = UIColor(red: 0.92, green: 0.48, blue: 0.68, alpha: 1.0).cgColor
                    }
                    layer.shadowOpacity = 0.34
                    layer.shadowRadius = 6.0
                } else {
                    bevelGradient.isHidden = false
                    topHighlight.isHidden = false
                    bevelGradient.colors = [keyTop, keyBot]
                    tintColor = mainInk
                    setTitleColor(mainInk, for: .normal)
                    layer.borderColor = roseBorder
                    layer.shadowColor = blushShadow
                    layer.shadowOpacity = dark ? 0.22 : 0.20
                    layer.shadowRadius = 4.5
                }
            }
            return
        }

        if skin == .azeroth {
            let keyTop = dark
                ? UIColor(red: 0.22, green: 0.19, blue: 0.35, alpha: 0.96).cgColor
                : UIColor(red: 1.00, green: 0.992, blue: 0.968, alpha: 0.98).cgColor
            let keyBot = dark
                ? UIColor(red: 0.11, green: 0.095, blue: 0.19, alpha: 0.98).cgColor
                : UIColor(red: 0.935, green: 0.898, blue: 0.818, alpha: 0.98).cgColor
            let goldBorder = dark
                ? UIColor(red: 0.88, green: 0.72, blue: 0.32, alpha: 0.42).cgColor
                : UIColor(red: 0.72, green: 0.55, blue: 0.22, alpha: 0.42).cgColor
            let mainInk = dark
                ? UIColor(red: 0.97, green: 0.92, blue: 0.78, alpha: 0.96)
                : UIColor(red: 0.20, green: 0.15, blue: 0.10, alpha: 0.94)
            topHighlight.backgroundColor = dark
                ? UIColor(red: 1.0, green: 0.90, blue: 0.60, alpha: 0.38).cgColor
                : UIColor.white.withAlphaComponent(0.92).cgColor
            backgroundColor = .clear
            layer.borderWidth = 0.8

            switch style {
            case .regular:
                bevelGradient.isHidden = false
                topHighlight.isHidden = false
                bevelGradient.colors = [keyTop, keyBot]
                tintColor = mainInk
                layer.borderColor = goldBorder
                layer.shadowColor = UIColor.black.cgColor
                layer.shadowOpacity = dark ? 0.55 : 0.18
                layer.shadowRadius = 2.0
            case .edit:
                bevelGradient.isHidden = false
                topHighlight.isHidden = false
                if isEditEngaged {
                    bevelGradient.colors = [
                        UIColor(red: 0.20, green: 0.80, blue: 0.50, alpha: 1.0).cgColor,
                        UIColor(red: 0.09, green: 0.48, blue: 0.30, alpha: 1.0).cgColor
                    ]
                    tintColor = .white
                    setTitleColor(.white, for: .normal)
                    layer.borderColor = UIColor(red: 0.65, green: 1.0, blue: 0.80, alpha: 0.72).cgColor
                    layer.shadowColor = UIColor(red: 0.18, green: 0.84, blue: 0.48, alpha: 1.0).cgColor
                    layer.shadowOpacity = 0.48
                    layer.shadowRadius = 6.0
                } else {
                    bevelGradient.colors = [keyTop, keyBot]
                    let wandColor = dark
                        ? UIColor(red: 0.78, green: 0.64, blue: 1.0, alpha: 1.0)
                        : UIColor(red: 0.40, green: 0.22, blue: 0.78, alpha: 1.0)
                    tintColor = wandColor
                    imageView?.tintColor = wandColor
                    setTitleColor(mainInk, for: .normal)
                    layer.borderColor = goldBorder
                    layer.shadowColor = UIColor.black.cgColor
                    layer.shadowOpacity = dark ? 0.55 : 0.18
                    layer.shadowRadius = 2.0
                }
            case .primary:
                if !isEnabled {
                    bevelGradient.isHidden = true
                    topHighlight.isHidden = true
                    backgroundColor = dark
                        ? UIColor(red: 0.13, green: 0.11, blue: 0.20, alpha: 0.55)
                        : UIColor(red: 0.86, green: 0.81, blue: 0.71, alpha: 0.55)
                    let muted = dark
                        ? UIColor(red: 0.76, green: 0.70, blue: 0.58, alpha: 0.38)
                        : UIColor(red: 0.46, green: 0.38, blue: 0.26, alpha: 0.44)
                    tintColor = muted
                    setTitleColor(muted, for: .normal)
                    setTitleColor(muted, for: .disabled)
                    layer.borderColor = UIColor(red: 0.72, green: 0.55, blue: 0.22, alpha: 0.18).cgColor
                    layer.shadowOpacity = 0
                } else if isPrimaryProminent {
                    // 浅色：暴风城皇家蔚蓝鎏金发送键；深色：熔金圣光发送键
                    bevelGradient.isHidden = false
                    topHighlight.isHidden = false
                    if dark {
                        bevelGradient.colors = [
                            UIColor(red: 0.98, green: 0.85, blue: 0.46, alpha: 1.0).cgColor,
                            UIColor(red: 0.74, green: 0.53, blue: 0.14, alpha: 1.0).cgColor
                        ]
                        let darkInk = UIColor(red: 0.11, green: 0.08, blue: 0.14, alpha: 1.0)
                        tintColor = darkInk
                        setTitleColor(darkInk, for: .normal)
                        layer.borderColor = UIColor(red: 1.0, green: 0.93, blue: 0.68, alpha: 0.80).cgColor
                        layer.shadowColor = UIColor(red: 0.98, green: 0.78, blue: 0.28, alpha: 1.0).cgColor
                    } else {
                        bevelGradient.colors = [
                            UIColor(red: 0.18, green: 0.44, blue: 0.84, alpha: 1.0).cgColor,
                            UIColor(red: 0.10, green: 0.27, blue: 0.58, alpha: 1.0).cgColor
                        ]
                        let royalGoldWhite = UIColor(red: 1.0, green: 0.96, blue: 0.84, alpha: 1.0)
                        tintColor = royalGoldWhite
                        setTitleColor(royalGoldWhite, for: .normal)
                        layer.borderColor = UIColor(red: 0.92, green: 0.74, blue: 0.30, alpha: 0.85).cgColor
                        layer.shadowColor = UIColor(red: 0.14, green: 0.38, blue: 0.78, alpha: 1.0).cgColor
                    }
                    layer.shadowOpacity = 0.38
                    layer.shadowRadius = 5.0
                } else {
                    bevelGradient.isHidden = false
                    topHighlight.isHidden = false
                    bevelGradient.colors = [keyTop, keyBot]
                    tintColor = mainInk
                    setTitleColor(mainInk, for: .normal)
                    layer.borderColor = goldBorder
                    layer.shadowColor = UIColor.black.cgColor
                    layer.shadowOpacity = dark ? 0.55 : 0.18
                    layer.shadowRadius = 2.0
                }
            }
            return
        }

        bevelGradient.isHidden = true
        topHighlight.isHidden = true
        layer.shadowRadius = 0.5
        layer.borderWidth = 0.5
        switch style {
        case .regular:
            backgroundColor = dark
                ? UIColor(white: 1.0, alpha: 0.145)
                : UIColor(white: 1.0, alpha: 0.94)
            tintColor = .label
            layer.borderColor = dark
                ? UIColor(white: 1.0, alpha: 0.08).cgColor
                : UIColor(white: 0.0, alpha: 0.05).cgColor
            layer.shadowOpacity = dark ? 0.28 : 0.12

        case .edit:
            if isEditEngaged {
                backgroundColor = UIColor(red: 0.43, green: 0.37, blue: 0.96, alpha: 1.0)
                tintColor = .white
                setTitleColor(.white, for: .normal)
                layer.borderColor = UIColor.clear.cgColor
                layer.shadowOpacity = 0.24
            } else {
                // 常态与标点、空格保持克制统一的键帽材质，安静待命不喧宾夺主
                backgroundColor = dark
                    ? UIColor(white: 1.0, alpha: 0.145)
                    : UIColor(white: 1.0, alpha: 0.94)
                let iconTint = dark
                    ? UIColor(red: 0.72, green: 0.69, blue: 0.98, alpha: 0.92)
                    : UIColor(red: 0.39, green: 0.34, blue: 0.84, alpha: 0.88)
                tintColor = iconTint
                setTitleColor(.secondaryLabel, for: .normal)
                layer.borderColor = dark
                    ? UIColor(white: 1.0, alpha: 0.08).cgColor
                    : UIColor(white: 0.0, alpha: 0.05).cgColor
                layer.shadowOpacity = dark ? 0.28 : 0.12
            }

        case .primary:
            if !isEnabled {
                backgroundColor = dark
                    ? UIColor(white: 1.0, alpha: 0.07)
                    : UIColor(white: 0.0, alpha: 0.05)
                tintColor = .tertiaryLabel
                setTitleColor(.tertiaryLabel, for: .normal)
                setTitleColor(.tertiaryLabel, for: .disabled)
                layer.borderColor = UIColor.clear.cgColor
                layer.shadowOpacity = 0
            } else if isPrimaryProminent {
                backgroundColor = dark
                    ? .white
                    : UIColor(red: 0.09, green: 0.10, blue: 0.14, alpha: 1.0)
                let fg = dark
                    ? UIColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 1.0)
                    : .white
                tintColor = fg
                setTitleColor(fg, for: .normal)
                layer.borderColor = UIColor.clear.cgColor
                layer.shadowOpacity = dark ? 0.22 : 0.16
            } else {
                backgroundColor = dark
                    ? UIColor(white: 1.0, alpha: 0.145)
                    : UIColor(white: 1.0, alpha: 0.94)
                tintColor = .label
                setTitleColor(.label, for: .normal)
                layer.borderColor = dark
                    ? UIColor(white: 1.0, alpha: 0.08).cgColor
                    : UIColor(white: 0.0, alpha: 0.05).cgColor
                layer.shadowOpacity = dark ? 0.28 : 0.12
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
        layer.cornerRadius = 18
        layer.cornerCurve = .continuous
        updateTint()
        setSymbol(symbol)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 40),
            heightAnchor.constraint(equalToConstant: 36)
        ])
    }

    func setSymbol(_ symbol: String) {
        setImage(
            UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .light)),
            for: .normal
        )
    }

    private func updateTint() {
        let dark = traitCollection.userInterfaceStyle == .dark
        switch skin {
        case .azeroth:
            if dark {
                tintColor = isHighlighted
                    ? UIColor(red: 0.98, green: 0.86, blue: 0.50, alpha: 1.0)
                    : UIColor(red: 0.84, green: 0.75, blue: 0.56, alpha: 0.58)
            } else {
                tintColor = isHighlighted
                    ? UIColor(red: 0.20, green: 0.14, blue: 0.08, alpha: 1.0)
                    : UIColor(red: 0.46, green: 0.35, blue: 0.20, alpha: 0.62)
            }
        case .jellyDragon:
            if dark {
                tintColor = isHighlighted
                    ? UIColor(red: 1.00, green: 0.86, blue: 0.92, alpha: 1.0)
                    : UIColor(red: 0.96, green: 0.78, blue: 0.86, alpha: 0.62)
            } else {
                tintColor = isHighlighted
                    ? UIColor(red: 0.36, green: 0.18, blue: 0.26, alpha: 1.0)
                    : UIColor(red: 0.56, green: 0.34, blue: 0.44, alpha: 0.64)
            }
        case .default:
            tintColor = isHighlighted ? .label : .tertiaryLabel
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateTint()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.10, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.91, y: 0.91) : .identity
                self.backgroundColor = self.isHighlighted
                    ? (self.skin == .azeroth
                        ? UIColor(red: 0.85, green: 0.69, blue: 0.30, alpha: 0.14)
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

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        contentEdgeInsets = UIEdgeInsets(top: 5, left: 9, bottom: 5, right: 9)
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

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.10, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
                self.alpha = self.isHighlighted ? 0.72 : 1.0
            }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyAppearance()
    }

    private func applyAppearance() {
        let dark = traitCollection.userInterfaceStyle == .dark
        if skin == .jellyDragon {
            if dark {
                backgroundColor = UIColor(red: 0.98, green: 0.72, blue: 0.84, alpha: 0.15)
                layer.borderColor = UIColor(red: 0.98, green: 0.78, blue: 0.88, alpha: 0.32).cgColor
                let rose = UIColor(red: 1.00, green: 0.86, blue: 0.92, alpha: 0.94)
                tintColor = rose
                setTitleColor(rose, for: .normal)
            } else {
                backgroundColor = UIColor(red: 1.00, green: 0.96, blue: 0.98, alpha: 0.62)
                layer.borderColor = UIColor(red: 0.92, green: 0.66, blue: 0.78, alpha: 0.40).cgColor
                let berry = UIColor(red: 0.46, green: 0.24, blue: 0.34, alpha: 0.90)
                tintColor = berry
                setTitleColor(berry, for: .normal)
            }
            layer.borderWidth = 0.6
            return
        }
        if skin == .azeroth {
            if dark {
                backgroundColor = UIColor(red: 0.85, green: 0.69, blue: 0.30, alpha: 0.14)
                layer.borderColor = UIColor(red: 0.85, green: 0.69, blue: 0.30, alpha: 0.32).cgColor
                let gold = UIColor(red: 0.96, green: 0.86, blue: 0.58, alpha: 0.92)
                tintColor = gold
                setTitleColor(gold, for: .normal)
            } else {
                backgroundColor = UIColor(red: 0.72, green: 0.55, blue: 0.20, alpha: 0.12)
                layer.borderColor = UIColor(red: 0.72, green: 0.55, blue: 0.20, alpha: 0.34).cgColor
                let bronze = UIColor(red: 0.36, green: 0.25, blue: 0.10, alpha: 0.92)
                tintColor = bronze
                setTitleColor(bronze, for: .normal)
            }
            layer.borderWidth = 0.6
            return
        }
        layer.borderWidth = 0
        backgroundColor = dark
            ? UIColor(white: 1.0, alpha: 0.08)
            : UIColor(white: 0.0, alpha: 0.05)
        tintColor = .secondaryLabel
        setTitleColor(.secondaryLabel, for: .normal)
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
    private let arcaneSigilView = NBArcaneSigilView()
    private let fluffyDragonAuraView = NBFluffyDragonAuraView()
    private let idleTitleLabel = UILabel()

    private let statusStack = UIStackView()
    private let statusIcon = UIImageView()
    private let statusLabel = UILabel()

    private var isBreathing = false
    private var connectionState: ConnectionState = .online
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
        idleContainer.addSubview(miniHaloView)

        arcaneSigilView.translatesAutoresizingMaskIntoConstraints = false
        arcaneSigilView.isHidden = true
        idleContainer.addSubview(arcaneSigilView)

        fluffyDragonAuraView.translatesAutoresizingMaskIntoConstraints = false
        fluffyDragonAuraView.isHidden = true
        idleContainer.addSubview(fluffyDragonAuraView)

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

        // 状态反馈态（单行精炼提示）
        statusStack.axis = .horizontal
        statusStack.alignment = .center
        statusStack.spacing = 6
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusStack.alpha = 0

        statusIcon.contentMode = .scaleAspectFit
        statusLabel.font = .systemFont(ofSize: 14.5, weight: .medium)
        statusLabel.textAlignment = .center
        statusStack.addArrangedSubview(statusIcon)
        statusStack.addArrangedSubview(statusLabel)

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
            miniHaloView.widthAnchor.constraint(equalToConstant: 132),
            miniHaloView.heightAnchor.constraint(equalToConstant: 74),

            arcaneSigilView.centerXAnchor.constraint(equalTo: idleContainer.centerXAnchor),
            arcaneSigilView.centerYAnchor.constraint(equalTo: idleContainer.centerYAnchor),
            arcaneSigilView.widthAnchor.constraint(equalToConstant: 160),
            arcaneSigilView.heightAnchor.constraint(equalToConstant: 100),

            fluffyDragonAuraView.centerXAnchor.constraint(equalTo: idleContainer.centerXAnchor),
            fluffyDragonAuraView.centerYAnchor.constraint(equalTo: idleContainer.centerYAnchor),
            fluffyDragonAuraView.widthAnchor.constraint(equalToConstant: 176),
            fluffyDragonAuraView.heightAnchor.constraint(equalToConstant: 104),

            idleTitleLabel.centerXAnchor.constraint(equalTo: idleContainer.centerXAnchor),
            idleTitleLabel.centerYAnchor.constraint(equalTo: idleContainer.centerYAnchor),

            statusStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        applyColors()
        showIdleInvite()
    }

    func setSkin(_ newSkin: NBKeyboardSkin) {
        guard skin != newSkin else { return }
        skin = newSkin
        miniHaloView.isHidden = (newSkin != .default)
        arcaneSigilView.isHidden = (newSkin != .azeroth)
        fluffyDragonAuraView.isHidden = (newSkin != .jellyDragon)
        updateIdleTitleText()
        applyColors()
        if isBreathing {
            stopBreathing()
            startBreathing()
        }
    }

    private func updateIdleTitleText() {
        let text: String
        switch connectionState {
        case .online:
            switch skin {
            case .azeroth: text = "按住吟唱"
            case .jellyDragon: text = "按住轻声说"
            case .default: text = "按住说话"
            }
        case .connecting:
            switch skin {
            case .azeroth: text = "奥术连接中…"
            case .jellyDragon: text = "粉云连接中…"
            case .default: text = "连接中…"
            }
        case .offline:
            text = "未连接服务"
        }
        let size: CGFloat = (skin == .azeroth) ? 14.5 : 15.5
        let kern: CGFloat = (skin == .azeroth) ? 1.6 : (skin == .jellyDragon ? 1.3 : 1.0)
        idleTitleLabel.attributedText = NSAttributedString(
            string: text,
            attributes: [
                .font: UIFont.systemFont(ofSize: size, weight: .medium),
                .kern: kern
            ]
        )
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColors()
    }

    func setConnectionState(_ state: ConnectionState) {
        guard connectionState != state else { return }
        connectionState = state
        updateIdleTitleText()
        applyColors()
        if state == .offline {
            stopBreathing()
        } else if idleContainer.alpha > 0.5 {
            startBreathing()
        }
    }

    private func applyColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        miniHaloView.state = connectionState
        miniHaloView.setNeedsDisplay()
        arcaneSigilView.isOnline = (connectionState == .online)
        arcaneSigilView.refreshTheme()
        fluffyDragonAuraView.isOnline = (connectionState == .online)
        fluffyDragonAuraView.refreshTheme()
        switch skin {
        case .azeroth:
            idleTitleLabel.textColor = dark
                ? UIColor(red: 0.96, green: 0.87, blue: 0.62, alpha: connectionState == .online ? 0.90 : 0.45)
                : UIColor(red: 0.30, green: 0.22, blue: 0.11, alpha: connectionState == .online ? 0.84 : 0.42)
        case .jellyDragon:
            idleTitleLabel.textColor = dark
                ? UIColor(red: 1.00, green: 0.90, blue: 0.94, alpha: connectionState == .online ? 0.90 : 0.45)
                : UIColor(red: 0.44, green: 0.24, blue: 0.33, alpha: connectionState == .online ? 0.82 : 0.42)
        case .default:
            idleTitleLabel.textColor = dark
                ? UIColor(white: 1.0, alpha: connectionState == .online ? 0.64 : 0.42)
                : UIColor(red: 0.14, green: 0.16, blue: 0.24, alpha: connectionState == .online ? 0.56 : 0.38)
        }
    }

    func showIdleInvite() {
        UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.statusStack.alpha = 0
            self.idleContainer.alpha = 1
            self.idleContainer.transform = .identity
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
        statusLabel.text = text
        statusLabel.textColor = color

        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.idleContainer.alpha = 0
            self.idleContainer.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
            self.statusStack.alpha = alpha
        }
    }

    func startBreathing() {
        guard !isBreathing, !UIAccessibility.isReduceMotionEnabled else { return }
        isBreathing = true

        if skin == .azeroth {
            arcaneSigilView.startRotating()
            return
        }
        if skin == .jellyDragon {
            fluffyDragonAuraView.startFloating()
            return
        }

        // 小型七彩光晕极缓呼吸（纯 GPU 合成层，0 CPU 消耗，温润不突兀）
        let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
        scaleAnim.fromValue = 0.92
        scaleAnim.toValue = 1.08
        scaleAnim.duration = 2.4
        scaleAnim.autoreverses = true
        scaleAnim.repeatCount = .infinity
        scaleAnim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        miniHaloView.layer.add(scaleAnim, forKey: "nbMiniHaloScale")

        let alphaAnim = CABasicAnimation(keyPath: "opacity")
        alphaAnim.fromValue = 0.68
        alphaAnim.toValue = 1.0
        alphaAnim.duration = 2.4
        alphaAnim.autoreverses = true
        alphaAnim.repeatCount = .infinity
        alphaAnim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        miniHaloView.layer.add(alphaAnim, forKey: "nbMiniHaloOpacity")
    }

    func stopBreathing() {
        guard isBreathing else { return }
        isBreathing = false
        miniHaloView.layer.removeAnimation(forKey: "nbMiniHaloScale")
        miniHaloView.layer.removeAnimation(forKey: "nbMiniHaloOpacity")
        arcaneSigilView.stopRotating()
        fluffyDragonAuraView.stopFloating()
    }
}

/// 魔兽世界 · 暴雪级秘能光晕与 GPU 粒子特效（告别生硬几何六芒星线框）：
/// - 浅色模式：暴风城圣光暖金 + 皇家蔚蓝柔焦光晕 + 缓缓升腾闪烁的金色/天蓝圣光微粒
/// - 深色模式：达拉然秘紫 + 冰霜奥术蓝涡旋光晕 + 飘散闪烁的奥术星尘粒子
/// - 全程由 CoreAnimation CAEmitterLayer 在 GPU 硬件合成，0 CPU 占用
private final class NBArcaneSigilView: UIView {
    private let auraPrimary = CAGradientLayer()
    private let auraSecondary = CAGradientLayer()
    private let emitterLayer = CAEmitterLayer()
    private var isEmitting = false

    private static let softParticleImage: CGImage? = {
        let size = CGSize(width: 24, height: 24)
        UIGraphicsBeginImageContextWithOptions(size, false, 1.0)
        defer { UIGraphicsEndImageContext() }
        guard let ctx = UIGraphicsGetCurrentContext() else { return nil }
        let colors = [
            UIColor.white.withAlphaComponent(1.0).cgColor,
            UIColor.white.withAlphaComponent(0.55).cgColor,
            UIColor.white.withAlphaComponent(0.0).cgColor
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.4, 1]) {
            let c = CGPoint(x: 12, y: 12)
            ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: 12, options: [])
        }
        return UIGraphicsGetImageFromCurrentImageContext()?.cgImage
    }()

    var isOnline: Bool = true {
        didSet { applyStyle() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        setupLayers()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupLayers() {
        let w: CGFloat = 160
        let h: CGFloat = 100

        // 1. 主柔焦秘能光晕（横向微椭圆，无任何硬边）
        auraPrimary.type = .radial
        auraPrimary.frame = CGRect(x: 4, y: 2, width: w - 8, height: h - 4)
        auraPrimary.startPoint = CGPoint(x: 0.5, y: 0.5)
        auraPrimary.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer.addSublayer(auraPrimary)

        // 2. 次层错位呼吸光晕（制造流动的魔法纵深感）
        auraSecondary.type = .radial
        auraSecondary.frame = CGRect(x: 24, y: 10, width: w - 48, height: h - 20)
        auraSecondary.startPoint = CGPoint(x: 0.5, y: 0.5)
        auraSecondary.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer.addSublayer(auraSecondary)

        // 3. GPU 硬件粒子发射器（轻柔升腾与闪烁的魔兽光尘）
        emitterLayer.frame = CGRect(x: 0, y: 0, width: w, height: h)
        emitterLayer.emitterPosition = CGPoint(x: w * 0.5, y: h * 0.56)
        emitterLayer.emitterSize = CGSize(width: 108, height: 34)
        emitterLayer.emitterShape = .rectangle
        emitterLayer.emitterMode = .volume
        emitterLayer.renderMode = .additive
        emitterLayer.birthRate = 0
        layer.addSublayer(emitterLayer)

        applyStyle()
    }

    func refreshTheme() { applyStyle() }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyStyle()
    }

    private func makeParticleCell(color: UIColor, birthRate: Float, scale: CGFloat, speed: CGFloat) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = Self.softParticleImage
        cell.color = color.cgColor
        cell.birthRate = birthRate
        cell.lifetime = 2.6
        cell.lifetimeRange = 0.9
        cell.velocity = speed
        cell.velocityRange = speed * 0.55
        cell.emissionLongitude = -.pi / 2 // 缓缓向上升腾
        cell.emissionRange = .pi * 0.45
        cell.yAcceleration = -3.5
        cell.scale = scale
        cell.scaleRange = scale * 0.45
        cell.scaleSpeed = -scale * 0.18
        cell.alphaSpeed = -0.34
        return cell
    }

    private func applyStyle() {
        let dark = traitCollection.userInterfaceStyle == .dark
        guard isOnline else {
            auraPrimary.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor]
            auraSecondary.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor]
            emitterLayer.birthRate = 0
            return
        }

        if dark {
            // 达拉然奥术星尘：秘紫 + 冰霜奥术蓝 + 圣光金粒子
            auraPrimary.colors = [
                UIColor(red: 0.56, green: 0.28, blue: 0.98, alpha: 0.34).cgColor,
                UIColor(red: 0.20, green: 0.64, blue: 0.98, alpha: 0.16).cgColor,
                UIColor.clear.cgColor
            ]
            auraSecondary.colors = [
                UIColor(red: 0.34, green: 0.84, blue: 1.00, alpha: 0.28).cgColor,
                UIColor(red: 0.98, green: 0.80, blue: 0.34, alpha: 0.10).cgColor,
                UIColor.clear.cgColor
            ]
            emitterLayer.renderMode = .additive
            emitterLayer.emitterCells = [
                makeParticleCell(color: UIColor(red: 0.48, green: 0.86, blue: 1.00, alpha: 0.88), birthRate: 5.5, scale: 0.24, speed: 12),
                makeParticleCell(color: UIColor(red: 0.78, green: 0.54, blue: 1.00, alpha: 0.82), birthRate: 4.0, scale: 0.28, speed: 9),
                makeParticleCell(color: UIColor(red: 1.00, green: 0.84, blue: 0.44, alpha: 0.85), birthRate: 2.5, scale: 0.20, speed: 14)
            ]
        } else {
            // 暴风城圣光秘能：暖金圣光 + 皇家蔚蓝柔焦晕 + 悬浮圣光微粒
            auraPrimary.colors = [
                UIColor(red: 0.98, green: 0.80, blue: 0.30, alpha: 0.30).cgColor,
                UIColor(red: 0.22, green: 0.56, blue: 0.96, alpha: 0.14).cgColor,
                UIColor.clear.cgColor
            ]
            auraSecondary.colors = [
                UIColor(red: 0.24, green: 0.62, blue: 0.98, alpha: 0.22).cgColor,
                UIColor(red: 0.96, green: 0.74, blue: 0.22, alpha: 0.12).cgColor,
                UIColor.clear.cgColor
            ]
            emitterLayer.renderMode = .unordered
            emitterLayer.emitterCells = [
                makeParticleCell(color: UIColor(red: 0.88, green: 0.66, blue: 0.16, alpha: 0.82), birthRate: 5.0, scale: 0.24, speed: 11),
                makeParticleCell(color: UIColor(red: 0.20, green: 0.56, blue: 0.96, alpha: 0.72), birthRate: 4.0, scale: 0.22, speed: 13),
                makeParticleCell(color: UIColor(red: 1.00, green: 0.94, blue: 0.72, alpha: 0.90), birthRate: 2.5, scale: 0.18, speed: 9)
            ]
        }
        auraPrimary.locations = [0.0, 0.55, 1.0]
        auraSecondary.locations = [0.0, 0.52, 1.0]
        emitterLayer.birthRate = isEmitting ? 1.0 : 0.0
    }

    func startRotating() {
        isEmitting = true
        if isOnline { emitterLayer.birthRate = 1.0 }

        let pScale = CABasicAnimation(keyPath: "transform.scale")
        pScale.fromValue = 0.92
        pScale.toValue = 1.12
        pScale.duration = 2.8
        pScale.autoreverses = true
        pScale.repeatCount = .infinity
        pScale.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        auraPrimary.add(pScale, forKey: "nbWoWAuraP")

        let sScale = CABasicAnimation(keyPath: "transform.scale")
        sScale.fromValue = 1.08
        sScale.toValue = 0.88
        sScale.duration = 3.4
        sScale.autoreverses = true
        sScale.repeatCount = .infinity
        sScale.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        auraSecondary.add(sScale, forKey: "nbWoWAuraS")

        let drift = CABasicAnimation(keyPath: "position.x")
        drift.fromValue = 74
        drift.toValue = 86
        drift.duration = 4.2
        drift.autoreverses = true
        drift.repeatCount = .infinity
        drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        auraSecondary.add(drift, forKey: "nbWoWAuraDrift")
    }

    func stopRotating() {
        isEmitting = false
        emitterLayer.birthRate = 0
        auraPrimary.removeAnimation(forKey: "nbWoWAuraP")
        auraSecondary.removeAnimation(forKey: "nbWoWAuraS")
        auraSecondary.removeAnimation(forKey: "nbWoWAuraDrift")
    }
}

/// 绒云粉龙 · 梦境毛绒光晕（GPU 合成，0 CPU 常驻）：
/// - 中央是一团带「真实绒毛边」的粉云：静态预渲染数百根极细绒毛丝，边缘毛茸茸地向外炸开，而非一团模糊色块
/// - 粒子只保留两种干净元素：蓬松绒球（像蒲公英 / 毛线球的放射状绒丝）+ 极少量玫瑰金四角星
/// - 浅色模式不用白色叠白色（避免灰脏感），统一使用干净的玫瑰粉 / 奶霜粉同色系，不混冷色
private final class NBFluffyDragonAuraView: UIView {
    private let furCloudLayer = CALayer()
    private let blushGlow = CAGradientLayer()
    private let emitterLayer = CAEmitterLayer()
    private var isEmitting = false

    private static let auraSize = CGSize(width: 176, height: 104)

    /// 可复现的伪随机数（保证每次绘制的绒毛分布一致，不闪烁）
    private struct SeededRNG {
        private var state: UInt64
        init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
        mutating func next() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((state >> 33) & 0xFFFFFF) / CGFloat(0xFFFFFF)
        }
        mutating func range(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * next() }
    }

    /// 蒲公英 / 毛线绒球粒子：中心柔核 + 放射状细绒丝（白色底图，由 cell.color 染色）
    private static let pompomImage: CGImage? = {
        let size = CGSize(width: 40, height: 40)
        UIGraphicsBeginImageContextWithOptions(size, false, 2.0)
        defer { UIGraphicsEndImageContext() }
        guard let ctx = UIGraphicsGetCurrentContext() else { return nil }
        let c = CGPoint(x: 20, y: 20)
        let core = [
            UIColor.white.withAlphaComponent(0.85).cgColor,
            UIColor.white.withAlphaComponent(0.35).cgColor,
            UIColor.white.withAlphaComponent(0.0).cgColor
        ] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: core, locations: [0, 0.5, 1]) {
            ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: 9, options: [])
        }
        var rng = SeededRNG(seed: 7)
        ctx.setLineCap(.round)
        for _ in 0..<110 {
            let a = rng.range(0, .pi * 2)
            let r0 = rng.range(2, 6)
            let len = rng.range(8, 17)
            let bend = rng.range(-0.25, 0.25)
            let p0 = CGPoint(x: c.x + cos(a) * r0, y: c.y + sin(a) * r0)
            let p1 = CGPoint(x: c.x + cos(a + bend) * (r0 + len), y: c.y + sin(a + bend) * (r0 + len))
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(rng.range(0.28, 0.75)).cgColor)
            ctx.setLineWidth(rng.range(0.35, 0.7))
            ctx.move(to: p0)
            ctx.addLine(to: p1)
            ctx.strokePath()
        }
        return UIGraphicsGetImageFromCurrentImageContext()?.cgImage
    }()

    /// 圆润四角星（极少量点缀，模拟 Jellycat 龙翼的玫瑰金微闪）
    private static let starImage: CGImage? = {
        let size = CGSize(width: 20, height: 20)
        UIGraphicsBeginImageContextWithOptions(size, false, 2.0)
        defer { UIGraphicsEndImageContext() }
        guard let ctx = UIGraphicsGetCurrentContext() else { return nil }
        let c = CGPoint(x: 10, y: 10)
        let o: CGFloat = 8
        let i: CGFloat = 1.6
        let path = UIBezierPath()
        path.move(to: CGPoint(x: c.x, y: c.y - o))
        path.addQuadCurve(to: CGPoint(x: c.x + o, y: c.y), controlPoint: CGPoint(x: c.x + i, y: c.y - i))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + o), controlPoint: CGPoint(x: c.x + i, y: c.y + i))
        path.addQuadCurve(to: CGPoint(x: c.x - o, y: c.y), controlPoint: CGPoint(x: c.x - i, y: c.y + i))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - o), controlPoint: CGPoint(x: c.x - i, y: c.y - i))
        path.close()
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.addPath(path.cgPath)
        ctx.fillPath()
        return UIGraphicsGetImageFromCurrentImageContext()?.cgImage
    }()

    /// 预渲染「绒毛边粉云」：柔和粉核 + 沿椭圆边缘向外炸开的数百根细绒毛
    private static func makeFurCloud(dark: Bool) -> CGImage? {
        let size = auraSize
        UIGraphicsBeginImageContextWithOptions(size, false, UIScreen.main.scale)
        defer { UIGraphicsEndImageContext() }
        guard let ctx = UIGraphicsGetCurrentContext() else { return nil }
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let rx: CGFloat = 54
        let ry: CGFloat = 28

        // 1. 干净的粉色绒核（同色系渐隐，不叠白，避免灰脏）
        let coreColor = dark
            ? UIColor(red: 1.00, green: 0.70, blue: 0.84, alpha: 1)
            : UIColor(red: 1.00, green: 0.76, blue: 0.86, alpha: 1)
        let coreStops = [
            coreColor.withAlphaComponent(dark ? 0.34 : 0.42).cgColor,
            coreColor.withAlphaComponent(dark ? 0.16 : 0.22).cgColor,
            coreColor.withAlphaComponent(0).cgColor
        ] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: coreStops, locations: [0, 0.6, 1]) {
            ctx.saveGState()
            ctx.translateBy(x: c.x, y: c.y)
            ctx.scaleBy(x: rx * 1.05, y: ry * 1.05)
            ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
            ctx.restoreGState()
        }

        // 2. 沿边缘向外的绒毛丝：内层密、外层稀，长短不一，略带弯曲，形成毛茸茸的轮廓
        let furA = dark
            ? UIColor(red: 1.00, green: 0.80, blue: 0.90, alpha: 1)
            : UIColor(red: 0.95, green: 0.62, blue: 0.76, alpha: 1)
        let furB = dark
            ? UIColor(red: 1.00, green: 0.92, blue: 0.95, alpha: 1)
            : UIColor(red: 1.00, green: 0.80, blue: 0.88, alpha: 1)
        var rng = SeededRNG(seed: 42)
        ctx.setLineCap(.round)
        for i in 0..<620 {
            let t = rng.range(0, .pi * 2)
            let depth = rng.range(0.55, 1.0)
            let base = CGPoint(x: c.x + cos(t) * rx * depth, y: c.y + sin(t) * ry * depth)
            // 法线方向（椭圆外法线）+ 轻微随机偏转
            var nx = cos(t) / rx
            var ny = sin(t) / ry
            let nl = max(0.0001, sqrt(nx * nx + ny * ny))
            nx /= nl; ny /= nl
            let jitter = rng.range(-0.55, 0.55)
            let dx = nx * cos(jitter) - ny * sin(jitter)
            let dy = nx * sin(jitter) + ny * cos(jitter)
            let len = rng.range(3.5, 10.5) * (0.6 + 0.6 * depth)
            let curl = rng.range(-2.2, 2.2)
            let end = CGPoint(x: base.x + dx * len, y: base.y + dy * len)
            let ctrl = CGPoint(x: (base.x + end.x) / 2 - dy * curl, y: (base.y + end.y) / 2 + dx * curl)
            let color = (i % 3 == 0) ? furB : furA
            ctx.setStrokeColor(color.withAlphaComponent(rng.range(dark ? 0.16 : 0.20, dark ? 0.46 : 0.52)).cgColor)
            ctx.setLineWidth(rng.range(0.35, 0.75))
            ctx.move(to: base)
            ctx.addQuadCurve(to: end, control: ctrl)
            ctx.strokePath()
        }
        return UIGraphicsGetImageFromCurrentImageContext()?.cgImage
    }

    private static let furCloudLight = makeFurCloud(dark: false)
    private static let furCloudDark = makeFurCloud(dark: true)

    var isOnline: Bool = true {
        didSet { applyStyle() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        setupLayers()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupLayers() {
        let w = Self.auraSize.width
        let h = Self.auraSize.height

        // 极淡的外圈腮红晕，让绒云和底色自然过渡
        blushGlow.type = .radial
        blushGlow.frame = CGRect(x: -6, y: -4, width: w + 12, height: h + 8)
        blushGlow.startPoint = CGPoint(x: 0.5, y: 0.5)
        blushGlow.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer.addSublayer(blushGlow)

        furCloudLayer.frame = CGRect(x: 0, y: 0, width: w, height: h)
        furCloudLayer.contentsScale = UIScreen.main.scale
        furCloudLayer.contentsGravity = .resize
        layer.addSublayer(furCloudLayer)

        emitterLayer.frame = CGRect(x: 0, y: 0, width: w, height: h)
        emitterLayer.emitterPosition = CGPoint(x: w * 0.5, y: h * 0.58)
        emitterLayer.emitterSize = CGSize(width: 110, height: 30)
        emitterLayer.emitterShape = .rectangle
        emitterLayer.emitterMode = .volume
        emitterLayer.renderMode = .unordered
        emitterLayer.birthRate = 0
        layer.addSublayer(emitterLayer)

        applyStyle()
    }

    func refreshTheme() { applyStyle() }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyStyle()
    }

    private func makePompomCell(color: UIColor, birthRate: Float, scale: CGFloat) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = Self.pompomImage
        cell.contentsScale = 2.0
        cell.color = color.cgColor
        cell.birthRate = birthRate
        cell.lifetime = 3.6
        cell.lifetimeRange = 0.8
        cell.velocity = 6
        cell.velocityRange = 3
        cell.emissionLongitude = -.pi / 2
        cell.emissionRange = .pi * 0.5
        cell.yAcceleration = -1.2
        cell.spin = 0.25
        cell.spinRange = 0.6
        cell.scale = scale
        cell.scaleRange = scale * 0.3
        cell.alphaRange = 0.15
        cell.alphaSpeed = -0.22
        return cell
    }

    private func makeStarCell(color: UIColor, birthRate: Float, scale: CGFloat) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = Self.starImage
        cell.contentsScale = 2.0
        cell.color = color.cgColor
        cell.birthRate = birthRate
        cell.lifetime = 2.2
        cell.lifetimeRange = 0.6
        cell.velocity = 8
        cell.velocityRange = 4
        cell.emissionLongitude = -.pi / 2
        cell.emissionRange = .pi * 0.5
        cell.yAcceleration = -1.8
        cell.spin = 0.6
        cell.spinRange = 0.8
        cell.scale = scale
        cell.scaleRange = scale * 0.35
        cell.scaleSpeed = -scale * 0.2
        cell.alphaSpeed = -0.4
        return cell
    }

    private func applyStyle() {
        let dark = traitCollection.userInterfaceStyle == .dark
        guard isOnline else {
            furCloudLayer.contents = nil
            blushGlow.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor]
            emitterLayer.birthRate = 0
            return
        }

        furCloudLayer.contents = dark ? Self.furCloudDark : Self.furCloudLight
        let blush = dark
            ? UIColor(red: 1.00, green: 0.66, blue: 0.82, alpha: 1)
            : UIColor(red: 1.00, green: 0.78, blue: 0.87, alpha: 1)
        blushGlow.colors = [
            blush.withAlphaComponent(dark ? 0.12 : 0.18).cgColor,
            blush.withAlphaComponent(0).cgColor
        ]
        blushGlow.locations = [0.0, 1.0]

        if dark {
            emitterLayer.renderMode = .additive
            emitterLayer.emitterCells = [
                makePompomCell(color: UIColor(red: 1.00, green: 0.78, blue: 0.90, alpha: 0.62), birthRate: 2.2, scale: 0.62),
                makeStarCell(color: UIColor(red: 1.00, green: 0.86, blue: 0.80, alpha: 0.78), birthRate: 1.0, scale: 0.42)
            ]
        } else {
            // 浅色：同色系干净玫瑰粉绒球，不用白色、不混冷蓝，杜绝灰脏感
            emitterLayer.renderMode = .unordered
            emitterLayer.emitterCells = [
                makePompomCell(color: UIColor(red: 0.98, green: 0.64, blue: 0.79, alpha: 0.78), birthRate: 1.6, scale: 0.62),
                makePompomCell(color: UIColor(red: 1.00, green: 0.78, blue: 0.87, alpha: 0.85), birthRate: 1.2, scale: 0.50),
                makeStarCell(color: UIColor(red: 0.93, green: 0.58, blue: 0.66, alpha: 0.85), birthRate: 0.8, scale: 0.40)
            ]
        }
        emitterLayer.birthRate = isEmitting ? 1.0 : 0.0
    }

    func startFloating() {
        isEmitting = true
        if isOnline { emitterLayer.birthRate = 1.0 }

        // 软绵绵的呆萌呼吸：横向微微压扁 / 纵向微微鼓起，像毛绒玩偶在打盹
        let squishX = CABasicAnimation(keyPath: "transform.scale.x")
        squishX.fromValue = 0.96
        squishX.toValue = 1.05
        squishX.duration = 2.8
        squishX.autoreverses = true
        squishX.repeatCount = .infinity
        squishX.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        furCloudLayer.add(squishX, forKey: "nbDragonSquishX")

        let squishY = CABasicAnimation(keyPath: "transform.scale.y")
        squishY.fromValue = 1.05
        squishY.toValue = 0.96
        squishY.duration = 2.8
        squishY.autoreverses = true
        squishY.repeatCount = .infinity
        squishY.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        furCloudLayer.add(squishY, forKey: "nbDragonSquishY")

        let bob = CABasicAnimation(keyPath: "position.y")
        bob.fromValue = Self.auraSize.height / 2 + 1.5
        bob.toValue = Self.auraSize.height / 2 - 1.5
        bob.duration = 3.6
        bob.autoreverses = true
        bob.repeatCount = .infinity
        bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        furCloudLayer.add(bob, forKey: "nbDragonBob")
    }

    func stopFloating() {
        isEmitting = false
        emitterLayer.birthRate = 0
        furCloudLayer.removeAnimation(forKey: "nbDragonSquishX")
        furCloudLayer.removeAnimation(forKey: "nbDragonSquishY")
        furCloudLayer.removeAnimation(forKey: "nbDragonBob")
    }
}

/// 待机态小型七彩光晕（1x 离屏光栅一次绘制，极柔羽化无边界，与按住后的大光晕同源）
private final class NBMiniRainbowHaloView: UIView {
    var state: NBInvitePromptView.ConnectionState = .online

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
            let p: CGFloat = dark ? 0.24 : 0.20
            blob(0x4391FF, 0.30, 0.52, 0.36, 0.44, p)         // 蓝
            blob(0x3ACA7A, 0.43, 0.46, 0.28, 0.40, p * 0.88)  // 绿
            blob(0xFFCE2A, 0.54, 0.44, 0.26, 0.38, p * 0.85)  // 暖黄
            blob(0xFF573B, 0.66, 0.50, 0.30, 0.42, p * 0.90)  // 珊瑚
            blob(0x9E7BFF, 0.50, 0.58, 0.34, 0.40, p * 0.78)  // 紫
        case .connecting:
            blob(0xF59E0B, 0.50, 0.50, 0.42, 0.44, dark ? 0.22 : 0.16)
        case .offline:
            break
        }
    }
}
