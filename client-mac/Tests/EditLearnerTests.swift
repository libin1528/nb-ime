// swiftc -swift-version 5 Sources/Replace.swift Sources/Settings.swift Sources/Edits.swift Sources/EditField.swift Sources/History.swift Sources/Recordings.swift Sources/Log.swift Sources/Polish.swift Sources/DeterminerRestart.swift Sources/Spelling.swift Sources/SentenceRestart.swift Sources/InputContext.swift Sources/CapsuleSkin.swift Sources/EditLearner.swift Tests/EditLearnerTests.swift -o /tmp/nbime-editlearner-tests
import Foundation

@main enum EditLearnerTests {
    static var passed = 0, failed = 0
    static func check(_ value: @autoclosure () -> Bool, _ name: String) {
        if value() { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }

    static func row(_ typed: String, _ final: String, changed: Bool = true) -> String {
        let obj: [String: Any] = ["typed": typed, "final": final, "changed": changed]
        let data = try! JSONSerialization.data(withJSONObject: obj)
        return String(data: data, encoding: .utf8)!
    }

    static func main() {
        let c1 = EditLearner.extractCorrection(typed: "打开 Clochat 看一下", final: "打开 ClawChat 看一下")
        check(c1?.wrong == "Clochat" && c1?.right == "ClawChat", "英文局部差异扩展到完整词边界")

        let c2 = EditLearner.extractCorrection(typed: "帮我看一下登塔计划的进度", final: "帮我看一下灯塔计划的进度")
        check(c2?.wrong == "登塔" && c2?.right == "灯塔", "单字汉字纠错向右扩成二字词满足替换规则")

        let c3 = EditLearner.extractCorrection(typed: "把这个塞神关掉吧", final: "把这个session关掉吧")
        check(c3?.wrong == "塞神" && c3?.right == "session", "中文误识别改英文术语")

        let c4 = EditLearner.extractCorrection(typed: "今天天气真好。", final: "今天天气真好！")
        check(c4 == nil, "仅标点改动不生成词典建议")

        let c5 = EditLearner.extractCorrection(typed: "我想去吃火锅然后看电影", final: "算了今天直接在公司加班写代码")
        check(c5 == nil, "整句重写不生成词典建议")

        let jsonl = [
            row("打开 Clochat 看看", "打开 ClawChat 看看"),
            row("把 Clochat 升级一下", "把 ClawChat 升级一下"),
            row("打开 Clochat 设置", "打开 ClawChat 设置"),
            row("看看 IDX 的日志", "看看 ITX 的日志"),
            row("部署到 IDX 上面", "部署到 ITX 上面"),
            row("偶尔改一次凯斯翠", "偶尔改一次Kestrel"),
            row("没改的记录", "没改的记录", changed: false),
        ].joined(separator: "\n")

        let list = EditLearner.suggestions(jsonl: jsonl, existingLines: ["Liveware"], ignored: [])
        check(list.count == 2, "只返回出现至少 2 次的高频纠错（共 2 条）")
        check(list[0].wrong == "Clochat" && list[0].right == "ClawChat" && list[0].count == 3, "按频次降序排列，最高频排第一")
        check(list[1].wrong == "IDX" && list[1].right == "ITX" && list[1].count == 2, "第二条建议正确提取")

        let filtered = EditLearner.suggestions(jsonl: jsonl, existingLines: ["Clochat=ClawChat"], ignored: ["idx=>ITX"])
        check(filtered.isEmpty, "已有替换规则和已忽略项不再重复建议")

        let merged1 = EditLearner.mergeRule(wrong: "Claw Chat", right: "ClawChat", into: ["Liveware", "Clochat=ClawChat"])
        check(merged1.lines == ["Liveware", "Clochat、Claw Chat=ClawChat"], "同目标词的替换规则自动合并到左侧")

        let merged2 = EditLearner.mergeRule(wrong: "IDX", right: "ITX", into: ["Liveware"])
        check(merged2.lines == ["Liveware", "IDX=ITX"], "无已有目标规则时直接追加新行")

        print("EditLearner: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
