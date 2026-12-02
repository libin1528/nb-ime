// 图标：logo 方向 B「声音落成光标」（2026-11-01 PM 选定）：深色底上几道声波由低到高再落下，最后一道变成打字的光标。
// 应用图标和菜单栏单色版都在这里画，坐标照搬 design/homepage/logo/B-caret.svg（1024 画布里图标本体 824 见方，
// 这里换算成 100×100、y 朝下）和 design/homepage/src/logo-board.html 里的 #m-b（40×24）。

import Cocoa

enum Glyph {
    /// 把 viewBox（y 朝下）的稿子坐标映射进 rect
    private static func enter(_ ctx: CGContext, _ rect: CGRect, viewBox: CGRect = CGRect(x: 0, y: 0, width: 100, height: 100)) {
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: rect.width / viewBox.width, y: -rect.height / viewBox.height)
        ctx.translateBy(x: -viewBox.minX, y: -viewBox.minY)
    }

    /// 圆角矩形；圆角取宽的一半就是两头半圆的竖条
    private static func pill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, r: CGFloat? = nil) -> CGPath {
        let r = min(r ?? w / 2, h / 2)
        return CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
    }

    private static func gradient(_ hexes: [UInt32], _ locations: [CGFloat]) -> CGGradient {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: hexes.map { NSColor(hex: $0).cgColor } as CFArray, locations: locations)!
    }

    // MARK: 应用图标（方案 A：Optical Obsidian 旗舰光学流光）

    /// 四道黄金间距声波（x、y、高），宽 6.2，均匀间距 5.2，与右侧光标保留充足呼吸空隙
    private static let waves: [(CGFloat, CGFloat, CGFloat)] = [
        (17.5, 40.5, 19.0),
        (28.9, 31.0, 38.0),
        (40.3, 25.0, 50.0),
        (51.7, 36.0, 28.0),
    ]

    static func drawAppIcon(_ ctx: CGContext, in rect: CGRect) {
        ctx.saveGState()
        enter(ctx, rect)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let body = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 100, height: 100), cornerWidth: 22.5, cornerHeight: 22.5, transform: nil)
        ctx.addPath(body)
        ctx.clip()

        // 1. 深曜石冷灰渐变底
        ctx.drawLinearGradient(
            gradient([0x171C28, 0x10131C, 0x0B0D14], [0, 0.55, 1]),
            start: .zero, end: CGPoint(x: 100, y: 100), options: []
        )

        // 2. 顶部极轻冷色高光 + 声波后方色散氛围光
        if let topSheen = CGGradient(
            colorsSpace: space,
            colors: [NSColor(hex: 0x94C5FF, alpha: 0.14).cgColor, NSColor(hex: 0x94C5FF, alpha: 0).cgColor] as CFArray,
            locations: [0, 1]
        ) {
            ctx.drawRadialGradient(topSheen, startCenter: CGPoint(x: 34, y: 8), startRadius: 0, endCenter: CGPoint(x: 34, y: 8), endRadius: 76, options: [])
        }
        if let ambient = CGGradient(
            colorsSpace: space,
            colors: [
                NSColor(hex: 0x7C9CFF, alpha: 0.22).cgColor,
                NSColor(hex: 0xC084FC, alpha: 0.10).cgColor,
                NSColor(hex: 0xC084FC, alpha: 0).cgColor,
            ] as CFArray,
            locations: [0, 0.55, 1]
        ) {
            ctx.drawRadialGradient(ambient, startCenter: CGPoint(x: 42, y: 50), startRadius: 0, endCenter: CGPoint(x: 42, y: 50), endRadius: 44, options: [])
        }

        // 3. 四道光学色散声波（靛蓝 → 冰青 → 丁香紫 → 柔珊瑚）+ 柱体顶部玻璃高光
        ctx.saveGState()
        let bars = CGMutablePath()
        for (x, y, h) in waves { bars.addPath(pill(x, y, 6.2, h)) }
        ctx.addPath(bars)
        ctx.clip()
        ctx.drawLinearGradient(
            gradient([0x60A5FA, 0x67E8F9, 0xC084FC, 0xFB7185], [0, 0.36, 0.72, 1]),
            start: CGPoint(x: 14, y: 30), end: CGPoint(x: 64, y: 68),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        if let barSheen = CGGradient(
            colorsSpace: space,
            colors: [CGColor(gray: 1, alpha: 0.26), CGColor(gray: 1, alpha: 0)] as CFArray,
            locations: [0, 1]
        ) {
            ctx.drawLinearGradient(barSheen, start: CGPoint(x: 0, y: 24), end: CGPoint(x: 0, y: 52), options: [])
        }
        ctx.restoreGState()

        // 4. 光标背晕 + 修长高亮白光标
        if let caretGlow = CGGradient(
            colorsSpace: space,
            colors: [CGColor(gray: 1, alpha: 0.18), CGColor(gray: 1, alpha: 0)] as CFArray,
            locations: [0, 1]
        ) {
            ctx.drawRadialGradient(caretGlow, startCenter: CGPoint(x: 73.5, y: 50), startRadius: 0, endCenter: CGPoint(x: 73.5, y: 50), endRadius: 24, options: [])
        }
        ctx.setFillColor(NSColor(hex: 0xF8FAFC).cgColor)
        ctx.addPath(pill(71.4, 26.5, 4.2, 47.0))
        ctx.addPath(pill(66.8, 26.5, 13.4, 3.6))
        ctx.addPath(pill(66.8, 69.9, 13.4, 3.6))
        ctx.fillPath()

        // 5. macOS 26 方向性菲涅尔光学内高光边（纤细锐利，上亮下敛）
        ctx.saveGState()
        let rimPath = CGPath(roundedRect: CGRect(x: 0.7, y: 0.7, width: 98.6, height: 98.6), cornerWidth: 21.8, cornerHeight: 21.8, transform: nil)
        ctx.addPath(rimPath.copy(strokingWithWidth: 1.4, lineCap: .round, lineJoin: .round, miterLimit: 1))
        ctx.clip()
        if let rimGrad = CGGradient(
            colorsSpace: space,
            colors: [
                CGColor(gray: 1, alpha: 0.28),
                CGColor(gray: 1, alpha: 0.06),
                CGColor(gray: 1, alpha: 0.11),
            ] as CFArray,
            locations: [0, 0.45, 1]
        ) {
            ctx.drawLinearGradient(rimGrad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: 100), options: [])
        }
        ctx.restoreGState()

        ctx.restoreGState()
    }

    // MARK: 菜单栏单色版

    enum MenuState: Equatable {
        case normal
        case recording            // 声波变红
        case thinking(Int)        // 识别中，声波隔一道亮一道、轮流换
        case dimmed               // 连不上 / 暂停：整体变灰
    }

    /// 四道声波（x、y、高），宽 3.4
    private static let menuWaves: [(CGFloat, CGFloat, CGFloat)] = [(2, 9, 6), (8, 5.5, 13), (14, 3, 18), (20, 7, 10)]

    /// 光标：一竖加上下两横
    private static func caret() -> CGPath {
        let p = CGMutablePath()
        p.addPath(pill(30.6, 2, 2.8, 20))
        p.addPath(pill(26.8, 1.6, 10.4, 2.8))
        p.addPath(pill(26.8, 19.6, 10.4, 2.8))
        return p
    }

    /// 稿子里图形实际占的范围，菜单栏图按它裁，不留空边
    private static let menuViewBox = CGRect(x: 1.5, y: 1.5, width: 36.2, height: 21)

    static func menuBarImage(_ state: MenuState, height: CGFloat = 15) -> NSImage {
        let size = NSSize(width: (height * menuViewBox.width / menuViewBox.height).rounded(), height: height)
        let img = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            // 模板图只看透明度；录音时是彩色图，光标要跟着菜单栏的深浅色走
            let ink: CGColor = state == .recording ? NSColor.labelColor.cgColor : .black
            let alpha: CGFloat = state == .dimmed ? 0.35 : 1
            ctx.saveGState()
            enter(ctx, rect, viewBox: menuViewBox)
            for (i, (x, y, h)) in menuWaves.enumerated() {
                switch state {
                case .recording: ctx.setFillColor(NSColor.systemRed.cgColor)
                case .thinking(let f): ctx.setFillColor(ink.copy(alpha: (i + f) % 2 == 0 ? 1 : 0.3)!)
                default: ctx.setFillColor(ink.copy(alpha: alpha)!)
                }
                ctx.addPath(pill(x, y, 3.4, h))
                ctx.fillPath()
            }
            ctx.setFillColor(ink.copy(alpha: alpha)!)
            ctx.addPath(caret())
            ctx.fillPath()
            ctx.restoreGState()
            return true
        }
        img.isTemplate = state != .recording
        img.accessibilityDescription = "NB 输入法"
        return img
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
}
