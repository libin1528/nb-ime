import Foundation

/// 同一快捷键的连击状态机：
/// - 1 次短按松开后 0.45 秒内再次按住同一键 → 双击长按（进入 AI 模式）；
/// - 3 次完整短按（1 秒内）→ 重发上一句。
final class ShortTapRepeat {
    private let now: () -> TimeInterval
    private var key: UInt16?
    private var first = 0.0
    private var pressed: TimeInterval?
    private var lastUp: TimeInterval?
    private var count = 0
    /// 本次按下是否紧接在同键首次短按之后（双击长按的起手）
    private(set) var isDoubleTapDown = false

    static let doubleTapWindow: TimeInterval = 0.45

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.now = now }

    /// 返回 true 时开始新的连击，供调用方捕获原焦点和最近结果。
    func down(_ code: UInt16) -> Bool {
        let time = now()
        if pressed != nil { cancel(); return false }
        if key != code || time - first > 1 { cancel() }
        let began = count == 0
        if began { key = code; first = time }
        isDoubleTapDown = (count == 1 && key == code && lastUp.map { time - $0 <= Self.doubleTapWindow } == true)
        pressed = time
        return began
    }

    func up(_ code: UInt16, threshold: TimeInterval) -> Bool {
        let time = now()
        isDoubleTapDown = false
        guard key == code, let start = pressed,
              time - start < threshold, time - first <= 1 else { cancel(); return false }
        pressed = nil
        lastUp = time
        count += 1
        guard count == 3 else { return false }
        cancel()
        return true
    }

    var betweenFnTaps: Bool { key == 63 && count > 0 && pressed == nil }

    func cancel() { key = nil; pressed = nil; lastUp = nil; count = 0; isDoubleTapDown = false }
}
