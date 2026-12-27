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
        starShapeLayer.frame = starHost.bounds
        starShapeLayer.path = Self.cleanStarPath(in: starHost.bounds).cgPath
        drainBeamLayer.frame = drainBeamHost.bounds
        CATransaction.commit()
    }

    func show(message: String, isError: Bool = false, actionTitle: String? = nil, duration: TimeInterval = 4.2) {
        hideWorkItem?.cancel()
        isWarningMode = isError
        textLabel.text = message

        if let actionTitle, !actionTitle.isEmpty {
            actionButton.setTitle(actionTitle, for: .normal)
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
        starHost.layer.addSublayer(starShapeLayer)

        // 3. 克制高可读文案
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        textLabel.font = .systemFont(ofSize: 13.5, weight: .medium)
        textLabel.numberOfLines = 2
        textLabel.lineBreakMode = .byTruncatingTail

        // 4. 极轻无框操作胶囊
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .semibold)
        actionButton.layer.cornerRadius = 13
        actionButton.layer.cornerCurve = .continuous
        actionButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        actionButton.isHidden = true
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionButton.addTarget(self, action: #selector(tapAction), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [starHost, textLabel, actionButton])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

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
            starHost.widthAnchor.constraint(equalToConstant: 14),
            starHost.heightAnchor.constraint(equalToConstant: 14),

            actionButton.heightAnchor.constraint(equalToConstant: 26),

            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),

            drainBeamHost.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            drainBeamHost.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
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

        actionButton.setTitleColor(fg, for: .normal)
        actionButton.backgroundColor = accent.withAlphaComponent(dark ? 0.16 : 0.08)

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

/// 极简记忆与使用习惯确认卡（一眼扫懂版）：
/// - 实色卡片、无 UIScrollView（彻底消除 iOS 顶部边缘模糊遮挡与底层图标透出）；
/// - 只向用户呈现「触发 → 效果」，底层 Prompt 细节沉淀在后台与主 App 详情页；
/// - 严格锚定在底栏上方，底栏「✦ AI」键永远可按住继续语音确认或调整。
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

    private let bodyStack = UIStackView()
    private let cueLabel = UILabel()
    private let previewBox = UIView()
    private let previewLabel = UILabel()

    private let footerStack = UIStackView()
    private let confirmButton = UIButton(type: .system)
    private let ignoreButton = UIButton(type: .system)
    private let voiceHintLabel = UILabel()

    private static let aiAccent = UIColor(red: 0.44, green: 0.36, blue: 0.96, alpha: 1.0)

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

        switch proposal {
        case .rule(let draft, let summary):
            titleLabel.text = "✦ \(draft.name)"
            let cleanTrigger = draft.trigger
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "。，,：:"))
            let shortTrigger = cleanTrigger.count > 22 ? String(cleanTrigger.prefix(22)) + "…" : cleanTrigger
            cueLabel.text = "\(shortTrigger) →"
            cueLabel.isHidden = shortTrigger.isEmpty

            let output = draft.exampleOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !output.isEmpty {
                previewLabel.text = output
            } else {
                previewLabel.text = summary.isEmpty ? draft.instruction : summary
            }
            previewBox.isHidden = false
            confirmButton.setTitle("记住", for: .normal)

        case .memory(let entry, let summary, _):
            titleLabel.text = "✦ 记住习惯"
            let cleanedEntry = entry
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^[-*•]\s*"#, with: "", options: .regularExpression)
            if let note = textFixNote, !note.isEmpty {
                cueLabel.text = note
                cueLabel.isHidden = false
            } else if !summary.isEmpty && summary != cleanedEntry {
                cueLabel.text = summary
                cueLabel.isHidden = false
            } else {
                cueLabel.isHidden = true
            }
            previewLabel.text = cleanedEntry
            previewBox.isHidden = false
            confirmButton.setTitle("记住", for: .normal)

        case .deleteRule(let ruleName, let summary):
            titleLabel.text = "✦ 删除「\(ruleName)」"
            cueLabel.text = summary
            cueLabel.isHidden = summary.isEmpty
            previewBox.isHidden = true
            confirmButton.setTitle("删除", for: .normal)

        case .confirmPending, .dismissPending:
            break
        }
    }

    /// 按住底栏 AI 键对当前确认卡进行语音互动时，右上显示实时语音状态
    func setVoiceStatus(_ text: String?, isError: Bool = false) {
        if let text, !text.isEmpty {
            voiceBadgeLabel.text = text
            voiceBadgeLabel.textColor = isError ? .systemRed : Self.aiAccent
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
        titleLabel.textColor = Self.aiAccent
        titleLabel.lineBreakMode = .byTruncatingTail

        voiceBadgeLabel.font = .systemFont(ofSize: 12, weight: .medium)
        voiceBadgeLabel.lineBreakMode = .byTruncatingMiddle
        voiceBadgeLabel.isHidden = true

        closeButton.setImage(
            UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)),
            for: .normal
        )
        closeButton.tintColor = .tertiaryLabel
        closeButton.accessibilityLabel = "关闭"
        closeButton.addTarget(self, action: #selector(tapDismiss), for: .touchUpInside)
        NSLayoutConstraint.activate([
            closeButton.widthAnchor.constraint(equalToConstant: 34),
            closeButton.heightAnchor.constraint(equalToConstant: 34),
        ])

        let hSpacer = UIView()
        hSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        headerStack.axis = .horizontal
        headerStack.alignment = .center
        headerStack.spacing = 6
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headerStack.addArrangedSubview(titleLabel)
        headerStack.addArrangedSubview(hSpacer)
        headerStack.addArrangedSubview(voiceBadgeLabel)
        headerStack.addArrangedSubview(closeButton)

        // 中央核心内容区：极简两段（触发一句话 + 高亮效果预览盒），留足空气感
        bodyStack.axis = .vertical
        bodyStack.spacing = 9
        bodyStack.alignment = .fill
        bodyStack.translatesAutoresizingMaskIntoConstraints = false

        cueLabel.font = .systemFont(ofSize: 13, weight: .medium)
        cueLabel.textColor = .secondaryLabel
        cueLabel.numberOfLines = 1
        cueLabel.lineBreakMode = .byTruncatingTail

        previewBox.translatesAutoresizingMaskIntoConstraints = false
        previewBox.layer.cornerRadius = 14
        previewBox.layer.cornerCurve = .continuous

        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        previewLabel.font = .systemFont(ofSize: 15, weight: .medium)
        previewLabel.textColor = .label
        previewLabel.numberOfLines = 3
        previewLabel.lineBreakMode = .byTruncatingTail
        previewBox.addSubview(previewLabel)

        NSLayoutConstraint.activate([
            previewLabel.topAnchor.constraint(equalTo: previewBox.topAnchor, constant: 12),
            previewLabel.bottomAnchor.constraint(equalTo: previewBox.bottomAnchor, constant: -12),
            previewLabel.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor, constant: 14),
            previewLabel.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor, constant: -14),
        ])

        bodyStack.addArrangedSubview(cueLabel)
        bodyStack.addArrangedSubview(previewBox)

        // 底部原生级大拇指操作栏（42pt 高）
        confirmButton.setTitle("记住", for: .normal)
        confirmButton.titleLabel?.font = .systemFont(ofSize: 14.5, weight: .semibold)
        confirmButton.setTitleColor(.white, for: .normal)
        confirmButton.backgroundColor = Self.aiAccent
        confirmButton.layer.cornerRadius = 13
        confirmButton.layer.cornerCurve = .continuous
        confirmButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 22, bottom: 0, right: 22)
        confirmButton.addTarget(self, action: #selector(tapConfirm), for: .touchUpInside)

        ignoreButton.setTitle("不用", for: .normal)
        ignoreButton.titleLabel?.font = .systemFont(ofSize: 14.5, weight: .medium)
        ignoreButton.layer.cornerRadius = 13
        ignoreButton.layer.cornerCurve = .continuous
        ignoreButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 18, bottom: 0, right: 18)
        ignoreButton.addTarget(self, action: #selector(tapDismiss), for: .touchUpInside)

        voiceHintLabel.text = "按住 AI 可改"
        voiceHintLabel.font = .systemFont(ofSize: 12, weight: .regular)
        voiceHintLabel.textColor = .tertiaryLabel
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
        cardView.addSubview(bodyStack)
        cardView.addSubview(footerStack)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            cardView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            cardView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),

            headerStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 12),
            headerStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 16),
            headerStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -10),
            headerStack.heightAnchor.constraint(equalToConstant: 30),

            bodyStack.centerYAnchor.constraint(equalTo: cardView.centerYAnchor, constant: -4),
            bodyStack.topAnchor.constraint(greaterThanOrEqualTo: headerStack.bottomAnchor, constant: 8),
            bodyStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 16),
            bodyStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -16),
            bodyStack.bottomAnchor.constraint(lessThanOrEqualTo: footerStack.topAnchor, constant: -10),

            footerStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 16),
            footerStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -16),
            footerStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -14),
            footerStack.heightAnchor.constraint(equalToConstant: 42),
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
        ignoreButton.setTitleColor(.secondaryLabel, for: .normal)
        previewBox.backgroundColor = dark ? UIColor(white: 1, alpha: 0.08) : UIColor(white: 0, alpha: 0.045)
    }

    @objc private func tapConfirm() {
        guard let p = currentProposal else { return }
        onConfirm?(p)
    }

    @objc private func tapDismiss() {
        onDismiss?()
    }
}
