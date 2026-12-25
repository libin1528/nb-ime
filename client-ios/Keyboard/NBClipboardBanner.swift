import UIKit

/// 剪贴板主动提醒胶囊：
/// - 仅在检测到未消费的文本剪贴板（hasStrings == true 且 changeCount 未被消费）时浮现，
///   绝不主动读取正文触发 iOS 16+ 粘贴弹窗。
/// - 已消费的 changeCount 持久化在 App Group UserDefaults 中，跨键盘扩展重启后仍能准确检测新复制内容。
/// - 点击胶囊或下滑手势直接上屏并自动收起；支持右侧关闭叉号与 120 秒自动过期。
final class NBClipboardBannerView: UIView {
    private static let consumedChangeCountKey = "nb.clipboard.consumedChangeCount"

    var onPaste: ((String) -> Void)?
    var onDismiss: (() -> Void)?
    var onSwipeDown: (() -> Void)?

    var skin: NBKeyboardSkin = .default {
        didSet { applyAppearance() }
    }

    /// 在去皮肤化的补充打字键盘中使用纯中性黑灰单色风格
    var monochrome: Bool = false {
        didSet { applyAppearance() }
    }

    /// 语音界面下方且“下滑”已绑定粘贴时，展示「下滑粘贴 ↓」紧凑小标识
    var showsSwipeDownHint: Bool = false {
        didSet {
            guard oldValue != showsSwipeDownHint else { return }
            updateTitle()
        }
    }

    /// 默认皮肤极简纯图标模式（去掉文字，仅以剪贴板与下滑箭头图形示意）
    var iconOnly: Bool = false {
        didSet {
            guard oldValue != iconOnly else { return }
            updateTitle()
        }
    }

    private let contentButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)

    private var dismissTimer: Timer?
    private(set) var isShowingPrompt = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        dismissTimer?.invalidate()
    }

    private func setupUI() {
        layer.cornerRadius = 13
        layer.cornerCurve = .continuous
        clipsToBounds = true

        contentButton.translatesAutoresizingMaskIntoConstraints = false
        contentButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        contentButton.titleLabel?.lineBreakMode = .byTruncatingTail
        contentButton.contentHorizontalAlignment = .leading
        contentButton.setImage(
            UIImage(systemName: "doc.on.clipboard", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)),
            for: .normal
        )
        contentButton.contentEdgeInsets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 4)
        contentButton.addTarget(self, action: #selector(handlePasteTap), for: .touchUpInside)
        updateTitle()

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setImage(
            UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9.5, weight: .bold)),
            for: .normal
        )
        closeButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 5, bottom: 5, right: 8)
        closeButton.accessibilityLabel = "忽略剪贴板"
        closeButton.addTarget(self, action: #selector(handleDismissTap), for: .touchUpInside)

        addSubview(contentButton)
        addSubview(closeButton)

        let swipeDown = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipeDown))
        swipeDown.direction = .down
        addGestureRecognizer(swipeDown)

        NSLayoutConstraint.activate([
            contentButton.topAnchor.constraint(equalTo: topAnchor),
            contentButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            contentButton.leadingAnchor.constraint(equalTo: leadingAnchor),

            closeButton.topAnchor.constraint(equalTo: topAnchor),
            closeButton.bottomAnchor.constraint(equalTo: bottomAnchor),
            closeButton.leadingAnchor.constraint(equalTo: contentButton.trailingAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 26),
        ])

        applyAppearance()
    }

    private func updateTitle() {
        if iconOnly {
            contentButton.setImage(
                UIImage(systemName: "doc.on.clipboard", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)),
                for: .normal
            )
            if showsSwipeDownHint {
                let arrowCfg = UIImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
                let att = NSTextAttachment()
                att.image = UIImage(systemName: "arrow.down", withConfiguration: arrowCfg)?.withRenderingMode(.alwaysTemplate)
                att.bounds = CGRect(x: 0, y: -1, width: 10, height: 11)
                let attr = NSMutableAttributedString(string: " ")
                attr.append(NSAttributedString(attachment: att))
                contentButton.setAttributedTitle(attr, for: .normal)
                contentButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 3)
            } else {
                contentButton.setAttributedTitle(nil, for: .normal)
                contentButton.setTitle(nil, for: .normal)
                contentButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 10, bottom: 5, right: 2)
            }
            contentButton.accessibilityLabel = showsSwipeDownHint ? "下滑或轻点粘贴剪贴板" : "粘贴剪贴板"
        } else {
            contentButton.setAttributedTitle(nil, for: .normal)
            contentButton.setImage(
                UIImage(systemName: "doc.on.clipboard", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)),
                for: .normal
            )
            contentButton.setTitle(showsSwipeDownHint ? " 下滑粘贴 ↓" : " 粘贴剪贴板", for: .normal)
            contentButton.contentEdgeInsets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 4)
        }
    }

    private static var consumedChangeCount: Int? {
        get { NBSharedStore.defaults.object(forKey: consumedChangeCountKey) as? Int }
        set {
            if let value = newValue {
                NBSharedStore.defaults.set(value, forKey: consumedChangeCountKey)
            } else {
                NBSharedStore.defaults.removeObject(forKey: consumedChangeCountKey)
            }
        }
    }

    /// 键盘出现或宿主焦点变化时调用：仅用 changeCount + hasStrings 静默检查，不触发系统粘贴确认框。
    func checkForNewClipboard(hasFullAccess: Bool) {
        guard hasFullAccess else {
            hideBanner(animated: false)
            return
        }
        let pb = UIPasteboard.general
        guard pb.hasStrings else {
            hideBanner(animated: true)
            return
        }
        let current = pb.changeCount
        if Self.consumedChangeCount == current {
            hideBanner(animated: false)
            return
        }
        if !isShowingPrompt {
            showBanner()
        }
    }

    /// 当用户手动复制、点击胶囊或已通过手势粘贴时同步计数，避免重复提示
    func markCurrentClipboardConsumed() {
        Self.consumedChangeCount = UIPasteboard.general.changeCount
        hideBanner(animated: true)
    }

    private func showBanner() {
        isShowingPrompt = true
        isHidden = false
        alpha = 0
        transform = CGAffineTransform(translationX: 0, y: 4).scaledBy(x: 0.96, y: 0.96)
        UIView.animate(withDuration: 0.20, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.alpha = 1
            self.transform = .identity
        }
        dismissTimer?.invalidate()
        dismissTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: false) { [weak self] _ in
            self?.hideBanner(animated: true)
        }
    }

    func hideBanner(animated: Bool) {
        dismissTimer?.invalidate()
        dismissTimer = nil
        guard isShowingPrompt || !isHidden else { return }
        isShowingPrompt = false
        if animated {
            UIView.animate(withDuration: 0.16, animations: {
                self.alpha = 0
            }, completion: { _ in
                self.isHidden = true
                self.alpha = 1
                self.onDismiss?()
            })
        } else {
            isHidden = true
            alpha = 1
            onDismiss?()
        }
    }

    @objc private func handlePasteTap() {
        let text = UIPasteboard.general.string ?? ""
        markCurrentClipboardConsumed()
        guard !text.isEmpty else { return }
        onPaste?(text)
    }

    @objc private func handleDismissTap() {
        markCurrentClipboardConsumed()
    }

    @objc private func handleSwipeDown() {
        if let onSwipeDown {
            onSwipeDown()
        } else {
            handlePasteTap()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyAppearance()
    }

    private func applyAppearance() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let effectiveSkin: NBKeyboardSkin = monochrome ? .default : skin
        switch effectiveSkin {
        case .azeroth:
            backgroundColor = dark
                ? UIColor(red: 0.18, green: 0.30, blue: 0.25, alpha: 0.92)
                : UIColor(red: 0.91, green: 0.97, blue: 0.94, alpha: 0.96)
            let ink = dark ? UIColor(red: 0.56, green: 0.94, blue: 0.76, alpha: 1)
                           : UIColor(red: 0.08, green: 0.44, blue: 0.28, alpha: 1)
            contentButton.tintColor = ink
            contentButton.setTitleColor(ink, for: .normal)
            closeButton.tintColor = ink.withAlphaComponent(0.65)
            layer.borderWidth = 0.5
            layer.borderColor = ink.withAlphaComponent(0.22).cgColor
        case .jellyDragon:
            backgroundColor = dark
                ? UIColor(red: 0.32, green: 0.17, blue: 0.26, alpha: 0.92)
                : UIColor(red: 1.0, green: 0.95, blue: 0.97, alpha: 0.96)
            let ink = dark ? UIColor(red: 1.0, green: 0.86, blue: 0.93, alpha: 1)
                           : UIColor(red: 0.42, green: 0.16, blue: 0.27, alpha: 1)
            contentButton.tintColor = ink
            contentButton.setTitleColor(ink, for: .normal)
            closeButton.tintColor = ink.withAlphaComponent(0.6)
            layer.borderWidth = 0.5
            layer.borderColor = ink.withAlphaComponent(0.20).cgColor
        case .default:
            backgroundColor = dark
                ? UIColor(white: 1.0, alpha: 0.12)
                : UIColor(white: 0.0, alpha: 0.065)
            let ink: UIColor = .label
            contentButton.tintColor = ink
            contentButton.setTitleColor(ink, for: .normal)
            closeButton.tintColor = .secondaryLabel
            layer.borderWidth = 0.5
            layer.borderColor = (dark ? UIColor.white : UIColor.black).withAlphaComponent(0.08).cgColor
        }
    }
}
