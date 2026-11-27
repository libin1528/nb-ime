// 本机纯逻辑测试，不启动输入法、不读取使用数据、不连接识别服务。
// swiftc Sources/EditField.swift Tests/EditFieldTests.swift -o /tmp/nbime-edit-field-tests
import Foundation

@main enum EditFieldTests {
    static var passed = 0
    static var failed = 0
    static func check(_ ok: @autoclosure () -> Bool, _ name: String) {
        if ok() { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }

    static func countedPlaceholderTests() {
        let label = "和 Codex 一起工作", value = label + "\n"
        let zero = NSRange(location: 0, length: 0)
        let sent = EditField(value: value, characterCount: 13, selection: zero)
        for app in ["ChatGPT", "Codex"] {
            // poll 遇到 nil 会结束观察，将上一帧确认为正文的 latest 交给改字记录。
            for latest in ["原听写", "我已修正的正文"] {
                check(sent.segment(head: "", tail: "", app: app, latest: latest) == nil, "\(app) 发送后保留最后的正文")
            }
            check(sent.segment(head: "", tail: "", app: app, latest: label) == value, "真实听写或已确认的同名正文")
        }
        let editing = EditField(value: value, characterCount: 13, selection: NSRange(location: label.utf16.count, length: 0))
        check(editing.segment(head: "", tail: "", app: "ChatGPT", latest: "其他文字") == value, "用户手动改为同名正文，光标在末尾")
        check(!sent.isEmpty(app: "其他编辑器", latest: "正文"), "其他应用同名内容不套用 Codex 提示")
        for field in [
            EditField(value: value, characterCount: 13),
            EditField(value: value, characterCount: 13, selection: NSRange(location: 0, length: 2)),
            EditField(value: value, characterCount: 12, selection: zero),
            EditField(value: value, placeholder: "另一个提示", characterCount: 13, selection: zero),
        ] {
            check(!field.isEmpty(app: "ChatGPT", latest: "正文"), "保留缺少依据或属性矛盾的同名文字")
        }
        let custom = "🙂写点什么"
        let explicit = EditField(value: custom + "\n", placeholder: custom, characterCount: custom.utf16.count + 1, selection: zero)
        check(explicit.isEmpty(app: "其他编辑器", latest: "上一句"), "系统占位属性匹配带换行的 UTF-16 字数")
    }

    static func main() {
        countedPlaceholderTests()
        check(EditField.insertedRange(of: "正文", in: "", caret: 2) == nil, "发送清空后仍读到旧光标")
        let repeated: NSString = "前🙂字后🙂字"
        let first = NSRange(location: 1, length: 3), last = NSRange(location: 5, length: 3)
        check(EditField.insertedRange(of: "🙂字", in: repeated, caret: 4) == first, "同一句优先匹配光标处，按 UTF-16 计数")
        for caret: Int? in [repeated.length, repeated.length + 1, NSNotFound, 0, nil, 5] {
            check(EditField.insertedRange(of: "🙂字", in: repeated, caret: caret) == last, "末尾匹配或回查最后一次出现：\(String(describing: caret))")
        }
        check(EditField.insertedRange(of: "原来的长句", in: "短", caret: 100) == nil, "正文变短且已无匹配")
        check(EditField.insertedRange(of: "", in: repeated, caret: 4) == nil, "空听写不开始观察")
        let zero = NSRange(location: 0, length: 0)
        let labels = ["发送消息", "随心输入", "和 Codex 一起工作", "Work with Codex"]
        for label in labels {
            let empty = EditField(value: label + "\n", selection: zero)
            check(empty.segment(head: "", tail: "", app: "ChatGPT", latest: "测试正文") == nil, "发送后空态：\(label)")
            check(!empty.isEmpty(app: "ChatGPT", latest: label), "实际说出同名正文：\(label)")
            check(!empty.isEmpty(app: "Other", latest: "测试正文"), "其他应用不套固定提示：\(label)")
            let typed = EditField(value: label, selection: NSRange(location: label.utf16.count, length: 0))
            check(!typed.isEmpty(app: "ChatGPT", latest: "测试正文"), "手动改成同名正文：\(label)")
            let movedCaret = EditField(value: label, characterCount: label.utf16.count, selection: zero)
            check(!movedCaret.isEmpty(app: "ChatGPT", latest: "测试正文"), "正文光标移到开头：\(label)")
        }
        check(EditField(value: "\n ").isEmpty(app: "Other", latest: "正文"), "发送后只剩空白")
        check(EditField(value: "新的提示", characterCount: 0, selection: zero).isEmpty(app: "Other", latest: "正文"), "字数确认空态，不依赖固定提示")
        check(EditField(value: "任意提示\n", placeholder: "任意提示", selection: zero).isEmpty(app: "Other", latest: "正文"), "系统占位属性确认空态")
        check(!EditField(value: "发送消息").isEmpty(app: "ChatGPT", latest: "正文"), "缺少光标信息保留")
        check(!EditField(value: "发送消息", selection: NSRange(location: 0, length: 4)).isEmpty(app: "ChatGPT", latest: "正文"), "选中文字保留")
        check(!EditField(value: "发送消息", placeholder: "其他提示", selection: zero).isEmpty(app: "ChatGPT", latest: "正文"), "占位属性不吻合不套后备词表")
        check(!EditField(value: "请点击发送消息", selection: zero).isEmpty(app: "ChatGPT", latest: "正文"), "句中含提示词保留")
        check(!EditField(value: "普通正文", selection: zero).isEmpty(app: "ChatGPT", latest: "之前正文"), "普通正文保留")
        let field = EditField(value: "前🙂修改后正文尾")
        check(field.segment(head: "前🙂", tail: "尾", app: "Other", latest: "原文") == "修改后正文", "UTF-16 锚点提取")
        check(field.segment(head: "不存在", tail: "尾", app: "Other", latest: "原文") == nil, "头锚点消失")
        check(field.segment(head: "前🙂", tail: "不存在", app: "Other", latest: "原文") == nil, "尾锚点消失")
        check(field.segment(head: "", tail: "", app: "Other", latest: "原文") == field.value, "无锚点保留整个正文")
        // 与 poll 相同：观察到 nil 即结束，发送前的修订仍是最终正文。
        var latest = "原文"
        for snapshot in [EditField(value: "修订后的正文"), EditField(value: "发送消息\n", selection: zero)] {
            guard let text = snapshot.segment(head: "", tail: "", app: "ChatGPT", latest: latest) else { break }
            latest = text
        }
        check(latest == "修订后的正文", "发送结束保留最后修订")
        print("EditField: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
