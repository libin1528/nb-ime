// 设置窗口、引导窗口共用的极简设计系统与小部件：纯净白卡、精密细边框、清晰字阶、键帽与闭包回调。

import Cocoa

enum UI {
    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    // MARK: 极简工具色板（浅色纯白画布 + 极浅灰侧栏 + 1pt 细边框；深色哑光炭灰）
    static let windowBG = dynamic(light: .white, dark: NSColor(hex: 0x1C1D21))
    static let sidebarBG = dynamic(light: NSColor(hex: 0xF9FAFB), dark: NSColor(hex: 0x15161A))
    static let cardBG = dynamic(light: .white, dark: NSColor(hex: 0x22242A))
    static let cardBorder = dynamic(light: NSColor(hex: 0xE5E7EB), dark: NSColor(white: 1, alpha: 0.09))
    static let hairline = dynamic(light: NSColor(hex: 0xECEEF2), dark: NSColor(white: 1, alpha: 0.08))
    static let rowDivider = dynamic(light: NSColor(hex: 0xF1F2F5), dark: NSColor(white: 1, alpha: 0.065))
    static let wellBG = dynamic(light: NSColor(hex: 0xF6F7F9), dark: NSColor(hex: 0x16181D))
    static let groupBG = dynamic(light: NSColor(hex: 0xF6F7F9), dark: NSColor(white: 1, alpha: 0.05))
    static let groupEdge = cardBorder
    static let chipBG = dynamic(light: .white, dark: NSColor(white: 1, alpha: 0.08))
    static let titleInk = dynamic(light: NSColor(hex: 0x111318), dark: NSColor(hex: 0xF3F4F6))
    static let mutedInk = dynamic(light: NSColor(hex: 0x6B7280), dark: NSColor(hex: 0x9CA3AF))
    static let subtleInk = dynamic(light: NSColor(hex: 0x9CA3AF), dark: NSColor(hex: 0x6B7280))
    static let green = NSColor(hex: 0x30d158), orange = NSColor(hex: 0xff9f0a)

    static func label(_ s: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = titleInk) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        return l
    }

    static func wrapping(_ s: String, size: CGFloat = 12, color: NSColor = mutedInk, width: CGFloat) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .systemFont(ofSize: size)
        l.textColor = color
        l.preferredMaxLayoutWidth = width
        l.isSelectable = false
        return l
    }

    static func sectionTitle(_ s: String) -> NSView {
        pad(label(s, size: 13.5, weight: .semibold, color: titleInk), NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 0))
    }

    static func footnote(_ s: String, width: CGFloat = 520) -> NSView {
        pad(wrapping(s, size: 11.5, color: subtleInk, width: width), NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2))
    }

    static func pad(_ v: NSView, _ e: NSEdgeInsets) -> NSView {
        let box = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: e.left),
            v.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -e.right),
            v.topAnchor.constraint(equalTo: box.topAnchor, constant: e.top),
            v.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -e.bottom),
        ])
        return box
    }

    static func vstack(_ views: [NSView], spacing: CGFloat, align: NSLayoutConstraint.Attribute = .leading) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.alignment = align
        s.spacing = spacing
        return s
    }

    static func hstack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.alignment = .centerY
        s.spacing = spacing
        return s
    }

    /// 一行设置：左边清晰标题（可带灰色副说明），右边控件
    static func row(_ title: String, _ detail: String? = nil, _ accessory: NSView, detailWidth: CGFloat = 300) -> NSView {
        var left: [NSView] = [label(title, size: 13, weight: .medium, color: titleInk)]
        if let detail { left.append(wrapping(detail, size: 11.5, color: mutedInk, width: detailWidth)) }
        (accessory as? NSControl)?.setAccessibilityLabel(title)
        let l = vstack(left, spacing: 2.5)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let h = hstack([l, spacer, accessory], spacing: 14)
        if let toggle = accessory as? NSSwitch {
            let click = NSClickGestureRecognizer(target: toggle, action: #selector(NSControl.performClick(_:)))
            l.addGestureRecognizer(click)
        }
        h.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        h.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return h
    }

    static func button(_ title: String, primary: Bool = false, _ f: @escaping () -> Void) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.bezelStyle = .rounded
        b.controlSize = .regular
        if primary { b.keyEquivalent = "\r"; b.bezelColor = .controlAccentColor }
        b.onAction { _ in f() }
        return b
    }

    static func toggle(_ on: Bool, _ f: @escaping (Bool) -> Void) -> NSSwitch {
        let s = NSSwitch()
        s.controlSize = .small
        s.state = on ? .on : .off
        s.onAction { f(($0 as! NSSwitch).state == .on) }
        return s
    }

    static func segmented(_ labels: [String], selected: Int, _ f: @escaping (Int) -> Void) -> NSSegmentedControl {
        let s = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: nil, action: nil)
        for (i, label) in labels.enumerated() where label.count <= 2 { s.setWidth(42, forSegment: i) }
        s.selectedSegment = selected
        s.controlSize = .regular
        s.onAction { f(($0 as! NSSegmentedControl).selectedSegment) }
        return s
    }
}

// MARK: - 极简白卡分组：纯白底 + 1pt 精密细描边 + 行间极淡分隔线

final class GroupView: NSView {
    let stack = NSStackView()
    var fillColor: NSColor = UI.cardBG

    init(_ rows: [NSView], fill: NSColor = UI.cardBG) {
        self.fillColor = fill
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        for r in rows { add(r) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func add(_ r: NSView) {
        stack.addArrangedSubview(r)
        r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirty: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        fillColor.setFill()
        p.fill()
        UI.cardBorder.setStroke()
        p.lineWidth = 1
        p.stroke()
        UI.rowDivider.setFill()
        for v in stack.arrangedSubviews.dropFirst() where !v.isHidden {
            let y = convert(v.frame, from: stack).minY
            NSRect(x: 16, y: y, width: max(0, bounds.width - 32), height: 1 / (window?.backingScaleFactor ?? 2)).fill()
        }
    }

    override func layout() {
        super.layout()
        needsDisplay = true
    }
}

// MARK: - 键帽：「⌥ 右 Option」

final class KeyCap: NSView {
    var text: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var font: NSFont { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var recording = false { didSet { needsDisplay = true } }
    var pad: CGFloat

    init(_ text: String, size: CGFloat = 11, pad: CGFloat = 6) {
        self.text = text
        self.font = .systemFont(ofSize: size, weight: .medium)
        self.pad = pad
        super.init(frame: .zero)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let s = (text as NSString).size(withAttributes: [.font: font])
        return NSSize(width: ceil(s.width) + pad * 2, height: ceil(s.height) + pad * 0.6 + 2)
    }

    override func draw(_ dirty: NSRect) {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius = min(7, r.height * 0.28)
        let p = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        if recording {
            NSColor.controlAccentColor.withAlphaComponent(0.28).setStroke()
            let halo = NSBezierPath(roundedRect: bounds.insetBy(dx: -2, dy: -2), xRadius: radius + 3, yRadius: radius + 3)
            halo.lineWidth = 2.5
            halo.stroke()
        }
        UI.wellBG.setFill()
        p.fill()
        (recording ? NSColor.controlAccentColor : UI.cardBorder).setStroke()
        p.lineWidth = 1
        p.stroke()
        let color: NSColor = recording ? .controlAccentColor : UI.titleInk
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let s = (text as NSString).size(withAttributes: a)
        (text as NSString).draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2), withAttributes: a)
    }
}

// MARK: - 控件用闭包回调

private final class ActionBox: NSObject {
    let f: (NSControl) -> Void
    init(_ f: @escaping (NSControl) -> Void) { self.f = f }
    @objc func run(_ sender: NSControl) { f(sender) }
}

private var actionKey = 0

extension NSControl {
    func onAction(_ f: @escaping (NSControl) -> Void) {
        let box = ActionBox(f)
        objc_setAssociatedObject(self, &actionKey, box, .OBJC_ASSOCIATION_RETAIN)
        target = box
        action = #selector(ActionBox.run(_:))
    }
}
