// 词库规范化与归并模型：把 hotwords.txt 里的普通热词、固定替换（=）和读音别名（~=）按标准词归并，
// 自动识别重复添加、大小写分裂和拆散的同目标规则，并支持无损整理回兼容格式。

import Foundation

enum HotwordLexicon {
    struct Entry: Equatable {
        var term: String
        var replacements: [String] = []   // 固定替换左侧错法（=）
        var aliases: [String] = []        // 读音别名左侧写法（~=）

        var hasRules: Bool { !replacements.isEmpty || !aliases.isEmpty }
    }

    struct Snapshot: Equatable {
        let entries: [Entry]
        let invalidLines: [String]
        /// 冗余或拆散的行数（例如同一标准词拆成多条 ~= 规则、既有纯热词又有同词规则、大小写重复等）
        let redundantCount: Int

        var totalTerms: Int { entries.count }
        var replacementRuleCount: Int { entries.filter { !$0.replacements.isEmpty }.count }
        var aliasRuleCount: Int { entries.filter { !$0.aliases.isEmpty }.count }
        var needsCleanup: Bool { redundantCount > 0 || !invalidLines.isEmpty }
    }

    /// 按标准词归并所有行；大小写只差一格时优先采用显式热词或首次出现的写法。
    static func parse(_ lines: [String]) -> Snapshot {
        var order: [String] = []                 // lowercased key -> insertion order
        var entries: [String: Entry] = [:]
        var explicitPlain = Set<String>()        // 有单独热词行的 key
        var invalid: [String] = []
        var validLineCount = 0

        func ensureEntry(_ term: String, preferCasing: Bool) -> String {
            let key = term.lowercased()
            if var existing = entries[key] {
                if preferCasing && !explicitPlain.contains(key) {
                    existing.term = term
                    entries[key] = existing
                }
            } else {
                order.append(key)
                entries[key] = Entry(term: term)
            }
            return key
        }

        func appendUnique(_ item: String, to list: inout [String], excluding target: String) {
            let key = item.lowercased()
            guard key != target.lowercased() else { return }
            if !list.contains(where: { $0.lowercased() == key }) {
                list.append(item)
            }
        }

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if ReplaceRule.isRule(line) {
                guard let rule = ReplaceRule.parse(line) else {
                    invalid.append(line)
                    continue
                }
                validLineCount += 1
                let key = ensureEntry(rule.to, preferCasing: false)
                var entry = entries[key]!
                if rule.isPronunciationAlias {
                    for alias in rule.from { appendUnique(alias, to: &entry.aliases, excluding: entry.term) }
                } else {
                    for wrong in rule.from { appendUnique(wrong, to: &entry.replacements, excluding: entry.term) }
                }
                entries[key] = entry
            } else {
                validLineCount += 1
                let key = ensureEntry(line, preferCasing: true)
                explicitPlain.insert(key)
            }
        }

        let orderedEntries = order.compactMap { entries[$0] }
        let normalizedValidCount = serializeEntries(orderedEntries).count
        let redundant = max(0, validLineCount - normalizedValidCount)
        return Snapshot(entries: orderedEntries, invalidLines: invalid, redundantCount: redundant)
    }

    /// 输出规范化、去重、合并后的 hotwords.txt 行（保留 100% 向后兼容格式）。
    /// 已有规则（= 或 ~=）的词条不再重复输出单独热词行，因为 Settings.hotwordList() 会自动提取规则右侧。
    static func normalize(_ lines: [String], dropInvalid: Bool = false) -> [String] {
        let snap = parse(lines)
        var out = serializeEntries(snap.entries)
        if !dropInvalid {
            out.append(contentsOf: snap.invalidLines)
        }
        return out
    }

    /// 把单个新词或规则安全合入现有词库（自动去重、按标准词合并）。
    static func adding(_ input: String, to lines: [String]) -> (lines: [String], addedTerm: String?) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return (lines, nil) }
        var combined = lines
        combined.append(trimmed)
        let normalized = normalize(combined)
        let term = ReplaceRule.parse(trimmed)?.to ?? trimmed
        return (normalized, term)
    }

    /// 删除某个标准词及其关联的所有替换/别名规则。
    static func removing(term: String, from lines: [String]) -> [String] {
        let key = term.lowercased()
        let snap = parse(lines)
        let kept = snap.entries.filter { $0.term.lowercased() != key }
        return serializeEntries(kept) + snap.invalidLines
    }

    private static func serializeEntries(_ entries: [Entry]) -> [String] {
        var plain: [String] = []
        var rules: [String] = []
        var aliases: [String] = []
        for entry in entries {
            if !entry.hasRules {
                plain.append(entry.term)
            } else {
                if !entry.replacements.isEmpty {
                    rules.append(entry.replacements.joined(separator: "、") + "=" + entry.term)
                }
                if !entry.aliases.isEmpty {
                    aliases.append(entry.aliases.joined(separator: "、") + ReplaceRule.aliasSeparator + entry.term)
                }
            }
        }
        return plain + rules + aliases
    }
}
