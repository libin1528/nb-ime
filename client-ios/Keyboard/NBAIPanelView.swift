import UIKit

/// 顶部极简静谧 AI 反馈条（方案 A · 克制版）：
/// - 原地复用键盘顶栏（候选词区），零边框、零纸片卡片、键盘高度 0 跳动；
/// - 去掉炫酷扫光、循环飘雾、跳动星芒与发光荧光条，仅保留极轻一抹静止微晕 + 单颗精致四芒星 + 1pt 发丝收束线。
final class NBAIToastBubbleView: UIView {
    var onTapAction: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onVisibilityChange: ((Bool) -> Void)?

    var skin: NBKeyboardSkin = .default {
        didSet { applyAppearance() }
    }

    private(set) var isShowing: Bool = false

    private let clipHost = UIView()
    private let softWashLayer = CAGradientLayer()

    private let starHost = UIView()
    private let starShapeLayer = CAShapeLayer()

    private let textLabel = UILabel()
    private let messageFont = UIFont.systemFont(ofSize: 13.5, weight: .medium)
    private var textWidthLimit: NSLayoutConstraint!
    private let actionButton = UIButton(type: .system)

    private let drainBeamHost = UIView()
    private let drainBeamLayer = CAGradientLayer()

    private var hideWorkItem: DispatchWorkItem?
    private var isWarningMode: Bool = false

    private static let aiAccent = UIColor(red: 0.42, green: 0.36, blue: 0.88, alpha: 1.0)
    private static let warnAccent = UIColor(red: 0.88, green: 0.47, blue: 0.16, alpha: 1.0)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: NBAIToastBubbleView, _) in
            self.applyAppearance()
        }
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clipHost.frame = bounds
        softWashLayer.frame = bounds
        drainBeamLayer.frame = drainBeamHost.bounds
        CATransaction.commit()
    }

    func show(message: String, isError: Bool = false, actionTitle: String? = nil, duration: TimeInterval = 4.2) {
        hideWorkItem?.cancel()
        isWarningMode = isError
        textLabel.text = message
        // 以单行实测宽度为首选值，先用尽剩余宽度再折行，避免 UILabel 记住上次的窄宽度。
        textWidthLimit.constant = ceil((message as NSString).size(withAttributes: [.font: messageFont]).width)

        if let actionTitle, !actionTitle.isEmpty {
            actionButton.configuration?.title = actionTitle
            actionButton.isHidden = false
        } else {
            actionButton.isHidden = true
        }

        applyAppearance()

        let wasShowing = isShowing
        isShowing = true
        isHidden = false
        if !wasShowing {
            onVisibilityChange?(true)
        }

        layoutIfNeeded()

        alpha = 0
        transform = CGAffineTransform(translationX: 0, y: -3)
        UIView.animate(
            withDuration: 0.22,
            delay: 0,
            options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
        ) {
            self.alpha = 1
            self.transform = .identity
        }

        startDrainAnimation(duration: duration)

        let work = DispatchWorkItem { [weak self] in
            self?.dismiss(animated: true)
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func dismiss(animated: Bool) {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        let wasShowing = isShowing
        isShowing = false
        drainBeamLayer.removeAllAnimations()

        guard !isHidden else {
            if wasShowing { onVisibilityChange?(false) }
            return
        }

        if animated {
            if wasShowing { onVisibilityChange?(false) }
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
                self.alpha = 0
                self.transform = CGAffineTransform(translationX: 0, y: -2)
            } completion: { _ in
                if !self.isShowing {
                    self.isHidden = true
                    self.transform = .identity
                }
            }
        } else {
            alpha = 0
            isHidden = true
            transform = .identity
            if wasShowing { onVisibilityChange?(false) }
        }
    }

    private func setupUI() {
        isHidden = true
        backgroundColor = .clear

        clipHost.backgroundColor = .clear
        clipHost.clipsToBounds = true
        addSubview(clipHost)

        // 1. 极淡静止柔雾（几乎融入键盘底色，零硬边框、零飘动干扰）
        softWashLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
        softWashLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        softWashLayer.locations = [0.0, 0.22, 0.78, 1.0]
        clipHost.layer.addSublayer(softWashLayer)

        // 2. 单颗简洁静止四芒星
        starHost.translatesAutoresizingMaskIntoConstraints = false
        starHost.isUserInteractionEnabled = false
        let iconSize: CGFloat = 14
        starShapeLayer.frame = CGRect(x: 0, y: 0, width: iconSize, height: iconSize)
        starShapeLayer.path = Self.cleanStarPath(in: starShapeLayer.bounds).cgPath
        starHost.layer.addSublayer(starShapeLayer)

        // 3. 克制高可读文案
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        textLabel.font = messageFont
        textWidthLimit = textLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 0)
        textWidthLimit.isActive = true
        textLabel.numberOfLines = 2
        textLabel.lineBreakMode = .byTruncatingTail

        // 4. 视觉上只占 32pt，点击区覆盖 44pt，避免点到旁边的关闭区域。
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        var action = UIButton.Configuration.plain()
        action.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
        action.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var result = attributes
            result.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
            return result
        }
        action.cornerStyle = .fixed
        action.background.cornerRadius = 11
        action.background.backgroundInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
        actionButton.configuration = action
        actionButton.isHidden = true
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
        actionButton.setContentCompressionResistancePriority(.init(999), for: .horizontal)
        actionButton.addTarget(self, action: #selector(tapAction), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [starHost, textLabel, actionButton])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let fill = stack.widthAnchor.constraint(equalTo: widthAnchor, constant: -36)
        fill.priority = .init(998)
        fill.isActive = true

        // 5. 底缘 1pt 发丝级柔和收束线（无发光阴影）
        drainBeamHost.translatesAutoresizingMaskIntoConstraints = false
        drainBeamHost.isUserInteractionEnabled = false
        drainBeamLayer.startPoint = CGPoint(x: 0, y: 0.5)
        drainBeamLayer.endPoint = CGPoint(x: 1, y: 0.5)
        drainBeamLayer.locations = [0.0, 0.20, 0.80, 1.0]
        drainBeamLayer.cornerRadius = 0.5
        drainBeamHost.layer.addSublayer(drainBeamLayer)
        addSubview(drainBeamHost)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapBubble))
        addGestureRecognizer(tap)

        NSLayoutConstraint.activate([
            starHost.widthAnchor.constraint(equalToConstant: iconSize),
            starHost.heightAnchor.constraint(equalToConstant: iconSize),

            actionButton.heightAnchor.constraint(equalToConstant: 44),

            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 540),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),

            drainBeamHost.centerXAnchor.constraint(equalTo: centerXAnchor),
            drainBeamHost.widthAnchor.constraint(equalTo: stack.widthAnchor),
            drainBeamHost.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            drainBeamHost.heightAnchor.constraint(equalToConstant: 1),
        ])
    }

    private func applyAppearance() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let accent = isWarningMode ? Self.warnAccent : Self.aiAccent
        let lightFg = isWarningMode
            ? UIColor(red: 0.96, green: 0.68, blue: 0.38, alpha: 1.0)
            : UIColor(red: 0.68, green: 0.63, blue: 0.98, alpha: 1.0)
        let fg = dark ? lightFg : accent

        // 极淡微染：浅色仅 5.5%，暗色仅 10%，近乎隐形却恰到好处
        let washAlpha: CGFloat = dark ? 0.10 : 0.055
        softWashLayer.colors = [
            UIColor.clear.cgColor,
            accent.withAlphaComponent(washAlpha).cgColor,
            accent.withAlphaComponent(washAlpha * 0.85).cgColor,
            UIColor.clear.cgColor,
        ]

        starShapeLayer.fillColor = fg.withAlphaComponent(0.88).cgColor

        let lineAlpha: CGFloat = dark ? 0.34 : 0.26
        drainBeamLayer.colors = [
            UIColor.clear.cgColor,
            fg.withAlphaComponent(lineAlpha).cgColor,
            fg.withAlphaComponent(lineAlpha).cgColor,
            UIColor.clear.cgColor,
        ]

        actionButton.configuration?.baseForegroundColor = fg
        actionButton.configuration?.background.backgroundColor = accent.withAlphaComponent(dark ? 0.16 : 0.08)

        switch skin {
        case .jellyDragon:
            textLabel.textColor = dark ? UIColor(red: 1.0, green: 0.93, blue: 0.96, alpha: 1) : UIColor(red: 0.32, green: 0.13, blue: 0.22, alpha: 1)
        case .azeroth:
            textLabel.textColor = dark ? UIColor(white: 0.96, alpha: 1) : UIColor(red: 0.14, green: 0.18, blue: 0.19, alpha: 1)
        case .default:
            textLabel.textColor = .label
        }
    }

    private func startDrainAnimation(duration: TimeInterval) {
        drainBeamLayer.removeAllAnimations()
        guard !UIAccessibility.isReduceMotionEnabled else { return }

        drainBeamLayer.transform = CATransform3DIdentity
        let drain = CABasicAnimation(keyPath: "transform.scale.x")
        drain.fromValue = 1.0
        drain.toValue = 0.0
        drain.duration = max(0.6, duration)
        drain.timingFunction = CAMediaTimingFunction(name: .linear)
        drain.fillMode = .forwards
        drain.isRemovedOnCompletion = false
        drainBeamLayer.add(drain, forKey: "nbDrainBeam")
    }

    /// 干净优雅的单颗四芒星矢量路径
    private static func cleanStarPath(in rect: CGRect) -> UIBezierPath {
        let cx = rect.midX
        let cy = rect.midY
        let rOuter = min(rect.width, rect.height) * 0.48
        let rInner = rOuter * 0.24

        let p = UIBezierPath()
        p.move(to: CGPoint(x: cx, y: cy - rOuter))
        p.addQuadCurve(to: CGPoint(x: cx + rOuter, y: cy), controlPoint: CGPoint(x: cx + rInner, y: cy - rInner))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy + rOuter), controlPoint: CGPoint(x: cx + rInner, y: cy + rInner))
        p.addQuadCurve(to: CGPoint(x: cx - rOuter, y: cy), controlPoint: CGPoint(x: cx - rInner, y: cy + rInner))
        p.addQuadCurve(to: CGPoint(x: cx, y: cy - rOuter), controlPoint: CGPoint(x: cx - rInner, y: cy - rInner))
        p.close()
        return p
    }

    @objc private func tapAction() {
        dismiss(animated: true)
        onTapAction?()
    }

    @objc private func tapBubble() {
        dismiss(animated: true)
        onDismiss?()
    }
}

/// 标题和操作始终可见。仅正文滚动，底栏 AI 键仍可继续语音确认或调整。
final class NBMemoryProposalView: UIView {
    var onConfirm: ((NBAILearningProposal) -> Void)?
    var onDismiss: (() -> Void)?

    var skin: NBKeyboardSkin = .default {
        didSet { applyAppearance() }
    }

    private var currentProposal: NBAILearningProposal?

    private let cardView = UIView()
    private let headerStack = UIStackView()
    private let titleLabel = UILabel()
    private let voiceBadgeLabel = UILabel()
    private let closeButton = UIButton(type: .system)

    private let bodyScroll = UIScrollView()
    private let bodyStack = UIStackView()
    private let cueLabel = UILabel()
    private let previewLabel = UILabel()
    private let detailLabel = UILabel()

    private let footerStack = UIStackView()
    private let confirmButton = UIButton(type: .system)
    private let ignoreButton = UIButton(type: .system)
    private let voiceHintLabel = UILabel()

    private static let aiAccent = UIColor(red: 0.36, green: 0.29, blue: 0.82, alpha: 1)
    private static let destructiveAccent = UIColor(red: 0.74, green: 0.13, blue: 0.18, alpha: 1)
    private static let aiInk = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.76, green: 0.73, blue: 1, alpha: 1) : aiAccent
    }
    private static let warningInk = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.59, blue: 0.62, alpha: 1) : destructiveAccent
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: NBMemoryProposalView, _) in
            self.applyAppearance()
        }
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    func present(_ proposal: NBAILearningProposal, textFixNote: String? = nil) {
        currentProposal = proposal
        setVoiceStatus(nil)
        bodyScroll.setContentOffset(.zero, animated: false)
        titleLabel.textColor = Self.aiInk
        confirmButton.backgroundColor = Self.aiAccent
        cueLabel.text = nil
        detailLabel.text = nil

        switch proposal {
        case .rule(let draft, let summary):
            titleLabel.text = "确认保存输入习惯？"
            let trigger = draft.trigger.trimmingCharacters(in: .whitespacesAndNewlines)
            cueLabel.text = trigger.isEmpty ? "「\(draft.name)」" : "「\(draft.name)」\(trigger)"

            let output = draft.exampleOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !output.isEmpty {
                previewLabel.text = output
            } else {
                previewLabel.text = summary.isEmpty ? draft.instruction : summary
            }
            confirmButton.setTitle("保存", for: .normal)
            confirmButton.accessibilityLabel = "保存输入习惯「\(draft.name)」"

        case .memory(let entry, let summary, let hotwords):
            titleLabel.text = "确认写入个人记忆？"
            let cleanedEntry = entry
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^[-*•]\s*"#, with: "", options: .regularExpression)
            if let note = textFixNote, !note.isEmpty {
                cueLabel.text = note
            } else if !summary.isEmpty && summary != cleanedEntry {
                cueLabel.text = summary
            }
            previewLabel.text = cleanedEntry
            if !hotwords.isEmpty { detailLabel.text = "热词　" + hotwords.joined(separator: "、") }
            confirmButton.setTitle("记住", for: .normal)
            confirmButton.accessibilityLabel = "记住这条个人记忆"

        case .deleteRule(let ruleName, let summary):
            titleLabel.text = "确认删除输入习惯？"
            titleLabel.textColor = Self.warningInk
            previewLabel.text = "「\(ruleName)」"
            detailLabel.text = summary
            confirmButton.setTitle("删除", for: .normal)
            confirmButton.backgroundColor = Self.destructiveAccent
            confirmButton.accessibilityLabel = "删除输入习惯「\(ruleName)」"

        case .confirmPending, .dismissPending:
            break
        }
        cueLabel.isHidden = cueLabel.text?.isEmpty ?? true
        detailLabel.isHidden = detailLabel.text?.isEmpty ?? true
    }

    /// 网络等待按钮覆在标题栏时保留原布局，关闭键始终可用。
    func setHeaderObscured(_ obscured: Bool) {
        for label in [titleLabel, voiceBadgeLabel] {
            label.alpha = obscured ? 0 : 1
            label.isAccessibilityElement = !obscured
        }
    }

    /// 按住底栏 AI 键对当前确认卡进行语音互动时，右上显示实时语音状态
    func setVoiceStatus(_ text: String?, isError: Bool = false) {
        if let text, !text.isEmpty {
            voiceBadgeLabel.text = text
            voiceBadgeLabel.textColor = isError ? Self.warningInk : Self.aiInk
            voiceBadgeLabel.isHidden = false
        } else {
            voiceBadgeLabel.isHidden = true
        }
    }

    private func setupUI() {
        backgroundColor = .clear

        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.layer.cornerRadius = 20
        cardView.layer.cornerCurve = .continuous
        cardView.layer.borderWidth = 0.5
        cardView.clipsToBounds = true
        addSubview(cardView)

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.accessibilityTraits.insert(.header)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        voiceBadgeLabel.font = .systemFont(ofSize: 12, weight: .medium)
        voiceBadgeLabel.lineBreakMode = .byTruncatingMiddle
        voiceBadgeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        voiceBadgeLabel.isHidden = true

        closeButton.setImage(
            UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)),
            for: .normal
        )
        closeButton.tintColor = .secondaryLabel
        closeButton.accessibilityLabel = "关闭确认卡"
        closeButton.addTarget(self, action: #selector(tapDismiss), for: .touchUpInside)
        NSLayoutConstraint.activate([
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
        ])

        let hSpacer = UIView()
        // 长语音预览优先截断，避免标题与状态文字重叠。
        hSpacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true

        headerStack.axis = .horizontal
        headerStack.alignment = .center
        headerStack.spacing = 6
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerStack.addArrangedSubview(titleLabel)
        headerStack.addArrangedSubview(hSpacer)
        headerStack.addArrangedSubview(voiceBadgeLabel)
        headerStack.addArrangedSubview(closeButton)

        // 让长文本决定内容高度，不挤压确认键，也不让系统的边缘模糊遮住文字。
        bodyScroll.translatesAutoresizingMaskIntoConstraints = false
        bodyScroll.contentInsetAdjustmentBehavior = .never
        bodyScroll.showsHorizontalScrollIndicator = false
        if #available(iOS 26.0, *) {
            bodyScroll.topEdgeEffect.isHidden = true
            bodyScroll.bottomEdgeEffect.isHidden = true
        }
        bodyStack.axis = .vertical
        bodyStack.spacing = 5
        bodyStack.alignment = .fill
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        bodyScroll.addSubview(bodyStack)
        for label in [cueLabel, previewLabel, detailLabel] {
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.font = .systemFont(ofSize: 13, weight: .regular)
            label.textColor = .secondaryLabel
            label.setContentCompressionResistancePriority(.required, for: .vertical)
            bodyStack.addArrangedSubview(label)
        }
        previewLabel.font = .systemFont(ofSize: 15, weight: .medium)
        previewLabel.textColor = .label

        // 保证操作区高度，短屏下让正文独立滚动。
        confirmButton.setTitle("记住", for: .normal)
        confirmButton.titleLabel?.font = .systemFont(ofSize: 14.5, weight: .semibold)
        confirmButton.setTitleColor(.white, for: .normal)
        confirmButton.backgroundColor = Self.aiAccent
        confirmButton.layer.cornerRadius = 13
        confirmButton.layer.cornerCurve = .continuous
        confirmButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        confirmButton.addTarget(self, action: #selector(tapConfirm), for: .touchUpInside)

        ignoreButton.setTitle("不用", for: .normal)
        ignoreButton.titleLabel?.font = .systemFont(ofSize: 14.5, weight: .medium)
        ignoreButton.layer.cornerRadius = 13
        ignoreButton.layer.cornerCurve = .continuous
        ignoreButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        ignoreButton.addTarget(self, action: #selector(tapDismiss), for: .touchUpInside)

        voiceHintLabel.text = "按住 AI 可改"
        voiceHintLabel.font = .systemFont(ofSize: 12, weight: .regular)
        voiceHintLabel.textColor = .secondaryLabel
        voiceHintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        voiceHintLabel.textAlignment = .right
        voiceHintLabel.lineBreakMode = .byTruncatingTail

        footerStack.axis = .horizontal
        footerStack.alignment = .fill
        footerStack.spacing = 10
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        footerStack.addArrangedSubview(confirmButton)
        footerStack.addArrangedSubview(ignoreButton)
        footerStack.addArrangedSubview(voiceHintLabel)

        cardView.addSubview(headerStack)
        cardView.addSubview(bodyScroll)
        cardView.addSubview(footerStack)

        let content = bodyScroll.contentLayoutGuide
        let viewport = bodyScroll.frameLayoutGuide
        // 短文在视口内居中，长文从首行开始滚动。
        let fitHeight = content.heightAnchor.constraint(equalTo: viewport.heightAnchor)
        fitHeight.priority = .defaultLow
        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            cardView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            cardView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),

            headerStack.topAnchor.constraint(equalTo: cardView.topAnchor),
            headerStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 16),
            headerStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -2),
            headerStack.heightAnchor.constraint(equalToConstant: 44),

            bodyScroll.topAnchor.constraint(equalTo: headerStack.bottomAnchor),
            bodyScroll.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 16),
            bodyScroll.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -6),
            bodyScroll.bottomAnchor.constraint(equalTo: footerStack.topAnchor, constant: -6),
            content.widthAnchor.constraint(equalTo: viewport.widthAnchor),
            content.heightAnchor.constraint(greaterThanOrEqualTo: viewport.heightAnchor),
            fitHeight,
            bodyStack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bodyStack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            bodyStack.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor),
            bodyStack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
            bodyStack.centerYAnchor.constraint(equalTo: content.centerYAnchor),

            footerStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 16),
            footerStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -16),
            footerStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -8),
            footerStack.heightAnchor.constraint(equalToConstant: 44),
            confirmButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
            ignoreButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 68),
        ])
    }

    private func applyAppearance() {
        let dark = traitCollection.userInterfaceStyle == .dark
        switch skin {
        case .jellyDragon:
            cardView.backgroundColor = dark
                ? UIColor(red: 0.16, green: 0.09, blue: 0.15, alpha: 1.0)
                : UIColor(red: 1.0, green: 0.975, blue: 0.988, alpha: 1.0)
        case .azeroth:
            cardView.backgroundColor = dark
                ? UIColor(red: 0.12, green: 0.15, blue: 0.15, alpha: 1.0)
                : UIColor(red: 0.965, green: 0.985, blue: 0.975, alpha: 1.0)
        case .default:
            cardView.backgroundColor = dark
                ? UIColor(red: 0.12, green: 0.13, blue: 0.16, alpha: 1.0)
                : UIColor.white
        }
        cardView.layer.borderColor = (dark
            ? UIColor(white: 1, alpha: 0.08)
            : UIColor(white: 0, alpha: 0.06)).cgColor
        ignoreButton.backgroundColor = dark ? UIColor(white: 1, alpha: 0.11) : UIColor(white: 0, alpha: 0.06)
        ignoreButton.setTitleColor(.label, for: .normal)
    }

    @objc private func tapConfirm() {
        guard let p = currentProposal else { return }
        onConfirm?(p)
    }

    @objc private func tapDismiss() {
        onDismiss?()
    }
}
