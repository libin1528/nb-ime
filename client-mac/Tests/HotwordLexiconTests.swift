// swiftc -swift-version 5 Sources/Replace.swift Sources/HotwordLexicon.swift Tests/HotwordLexiconTests.swift -o /tmp/nbime-lexicon-tests
import Foundation

@main enum HotwordLexiconTests {
    static var passed = 0, failed = 0
    static func check(_ ok: @autoclosure () -> Bool, _ name: String) {
        if ok() { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }

    static func main() {
        // 1. 合并同一标准词的纯热词、多条读音别名与大小写分裂的替换规则
        let messy = [
            "ClawChat",
            "NewBase",
            "Grokbot",
            "Claude Code",
            "Grobot=Grokbot",
            "A帧、A 帧=Agent",
            "you beach、you base~=NewBase",
            "new beach~=NewBase",
            "clawcode=claude code",
        ]
        let snap = HotwordLexicon.parse(messy)
        check(snap.totalTerms == 5, "合并后共 5 个唯一标准词（实际 \(snap.totalTerms)）")
        check(snap.redundantCount == 4, "检测到 4 处冗余/分裂条目（实际 \(snap.redundantCount)）")
        check(snap.needsCleanup, "存在可清理项时标记 needsCleanup")

        let newBase = snap.entries.first { $0.term == "NewBase" }
        check(newBase?.aliases == ["you beach", "you base", "new beach"], "多条 ~=NewBase 自动合并去重")
        check(newBase?.replacements.isEmpty == true, "NewBase 仅含读音别名")

        let claudeCode = snap.entries.first { $0.term == "Claude Code" }
        check(claudeCode?.replacements == ["clawcode"], "大小写分裂的 claude code 归并到显式标准写法 Claude Code")

        // 2. normalize 输出后再次 parse 应该完全干净（redundantCount == 0）
        let normalized = HotwordLexicon.normalize(messy)
        let cleanSnap = HotwordLexicon.parse(normalized)
        check(cleanSnap.redundantCount == 0 && !cleanSnap.needsCleanup, "normalize 后零冗余")
        let byTerm = { (list: [HotwordLexicon.Entry]) in Dictionary(uniqueKeysWithValues: list.map { ($0.term, $0) }) }
        check(byTerm(cleanSnap.entries) == byTerm(snap.entries), "normalize 前后语义完全等价")
        check(normalized.contains("you beach、you base、new beach~=NewBase"), "合并后的读音别名格式兼容 hotwords.txt")
        check(normalized.contains("clawcode=Claude Code"), "合并后的固定替换沿用标准大小写")
        check(!normalized.contains("NewBase"), "已有规则的词不重复输出冗余纯热词行")
        check(normalized.contains("ClawChat"), "无规则的纯热词原样保留")

        // 3. adding 自动去重与合并
        let add1 = HotwordLexicon.adding("ClawChat", to: normalized)
        check(add1.lines == normalized, "重复添加纯热词不产生重复行")
        let add2 = HotwordLexicon.adding("cloudcode=claude code", to: normalized)
        let afterAdd = HotwordLexicon.parse(add2.lines)
        check(afterAdd.entries.first { $0.term == "Claude Code" }?.replacements == ["clawcode", "cloudcode"],
              "新增同目标替换自动并入同一标准词")

        // 4. removing 按标准词一次性移除纯词与全部关联规则
        let removed = HotwordLexicon.removing(term: "NewBase", from: messy)
        check(!HotwordLexicon.parse(removed).entries.contains { $0.term == "NewBase" }, "移除标准词同时清理其全部规则")

        // 5. 非法规则保留并报告，不会静默丢失
        let withInvalid = messy + ["张=李"]
        let invalidSnap = HotwordLexicon.parse(withInvalid)
        check(invalidSnap.invalidLines == ["张=李"], "未生效规则被识别并保留提示")
        check(HotwordLexicon.normalize(withInvalid, dropInvalid: false).contains("张=李"), "默认整理不丢失未生效行")

        print("HotwordLexicon: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
