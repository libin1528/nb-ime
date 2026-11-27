import Foundation

/// 同一次观察读到的输入框状态。占位文字可能出现在 AXValue 中，但不是用户正文。
struct EditField {
    let value: String
    var placeholder: String? = nil
    var characterCount: Int? = nil
    var selection: NSRange? = nil

    private static let chatGPTPlaceholders: Set<String> = [
        "发送消息", "随心输入", "和 Codex 一起工作", "Work with Codex",
    ]

    /// AX 分别返回正文和光标；发送或清空后，光标可能仍指向旧正文。
    static func insertedRange(of text: String, in value: NSString, caret: Int?) -> NSRange? {
        let length = text.utf16.count
        guard length > 0 else { return nil }
        if let caret, caret >= length, caret <= value.length {
            let range = NSRange(location: caret - length, length: length)
            if value.substring(with: range) == text { return range }
        }
        let range = value.range(of: text, options: .backwards)
        return range.location == NSNotFound ? nil : range
    }

    /// 只有正文为空的证据才结束观察；属性缺失或互相矛盾时保留文字。
    func isEmpty(app: String, latest: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return true }
        // 上一帧已经确认的正文，即使恰好与占位提示同名也保留。
        if text == latest.trimmingCharacters(in: .whitespacesAndNewlines) { return false }
        guard selection == NSRange(location: 0, length: 0) else { return false }
        if characterCount == 0 { return true }
        if let characterCount, characterCount > 0 {
            // 有些编辑器将占位文字和结尾换行一并计入 AXNumberOfCharacters。
            guard value == text + "\n", characterCount == value.utf16.count else { return false }
        }
        if let hint = placeholder?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            return text == hint
        }
        return (app == "ChatGPT" || app == "Codex") && Self.chatGPTPlaceholders.contains(text)
    }

    /// nil 表示发送、清空或锚点消失；调用方结束观察，保留上一次正文。
    func segment(head: String, tail: String, app: String, latest: String) -> String? {
        guard !isEmpty(app: app, latest: latest) else { return nil }
        let v = value as NSString
        var start = 0
        if !head.isEmpty {
            let r = v.range(of: head)
            guard r.location != NSNotFound else { return nil }
            start = NSMaxRange(r)
        }
        var end = v.length
        if !tail.isEmpty {
            let r = v.range(of: tail, options: [], range: NSRange(location: start, length: v.length - start))
            guard r.location != NSNotFound else { return nil }
            end = r.location
        }
        return v.substring(with: NSRange(location: start, length: end - start))
    }
}
