// 应用母稿见 design/app-icon/nb-wave.svg。菜单栏固定为 26 × 15 点，
// 四段音波组成 N，只有听写或需要提醒时才在右侧显示状态符号。
import Cocoa

enum Glyph {
    enum MenuState: Hashable {
        case normal
        case recording(Int)      // 0…3，取自已有听写音量
        case thinking(Int?)      // nil 为减少动态效果的静态版
        case paused
        case offline
        case permission

        var isTemplate: Bool {
            if case .recording = self { return false }
            return true
        }
    }

    static let sweepFrames = 4

    static func menuBarImage(_ state: MenuState, dark: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 26, height: 15), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.translateBy(x: rect.minX, y: rect.minY)
            drawMenuMark(state, dark: dark, in: ctx)
            return true
        }
        image.isTemplate = state.isTemplate
        image.accessibilityDescription = "NB 输入法"
        return image
    }

    // 坐标原点位于左上角。模板只使用透明度，随系统菜单栏明暗切换。
    static func drawMenuMark(_ state: MenuState, dark: Bool, in ctx: CGContext) {
        // 听写时也只用菜单栏的黑白基色，唯一的强调色留给右侧录音点。
        let ink = CGColor(gray: !state.isTemplate && dark ? 1 : 0, alpha: 1)
        func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                 _ alpha: CGFloat = 1, color: CGColor? = nil) {
            let r = min(w, h) / 2
            ctx.setFillColor(color ?? ink.copy(alpha: alpha)!)
            ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                               cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.fillPath()
        }

        func opacity(_ column: Int) -> CGFloat {
            switch state {
            case .paused, .offline, .permission: return 0.46
            case .thinking(let frame?):
                let distance = abs(column - frame)
                return distance == 0 ? 1 : distance == 1 ? 0.72 : 0.39
            case .thinking(nil): return column == 1 || column == 2 ? 0.45 : 1
            case .normal, .recording: return 1
            }
        }

        switch state {
        case .normal, .thinking:
            // 无附加符号时，将宽 19.5 点的 N 居中，对齐 Retina 像素。
            ctx.translateBy(x: 3, y: 0)
        case .recording:
            bar(20.75, 4.875, 5.25, 5.25, color: NSColor(hex: dark ? 0xFF6961 : 0xE83541).cgColor)
        case .paused:
            bar(21, 2.5, 2, 10)
            bar(24, 2.5, 2, 10)
        case .offline:
            bar(21, 6.25, 5, 2.5)
        case .permission:
            bar(22, 1.25, 3, 8)
            bar(22, 10.75, 3, 3)
        }

        bar(0, 0, 4.5, 15, opacity(0))
        bar(15, 0, 4.5, 15, opacity(3))
        switch state {
        case .recording(let level):
            let lift = CGFloat(level) * 0.75
            bar(6, 3.5 - lift, 3, 6 + 2 * lift)
            bar(10.5, 7 - lift, 3, 5 + 1.5 * lift)
        case .thinking(nil):
            bar(6, 6, 3, 3, opacity(1))
            bar(10.5, 6, 3, 3, opacity(2))
        default:
            bar(6, 3, 3, 7, opacity(1))
            bar(10.5, 6.5, 3, 7, opacity(2))
        }
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
}
