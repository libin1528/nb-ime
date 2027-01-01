import Foundation

/// 普通听写的保真检查。只决定是否接受模型结果，不自行写入改口或补字。
enum PolishFidelity {
    private static func matches(_ pattern: NSRegularExpression, in text: String) -> [String] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    private static let quotes = try! NSRegularExpression(pattern:
        #"“[^”]*(?:”|$)|「[^」]*(?:」|$)|『[^』]*(?:』|$)|《[^》]*(?:》|$)|‘[^’]*(?:’|$)|"[^"]*(?:"|$)|`[^`]*(?:`|$)|'[^'\n]+'"#)
    private static let verbatim = ["原话", "原样保留", "保留原文", "逐字", "一字不漏", "保留口误", "原文是",
                                   "比如我说", "举个例子", "这句话怎么", "他说的是", "她说的是"]
    private static let clauses = CharacterSet(charactersIn: "，。！？；,!?;\n\r")
    private static let breaks = clauses.union(CharacterSet(charactersIn: "、： \t"))

    static func preservesQuotes(_ raw: String, _ out: String) -> Bool {
        let quoted = matches(quotes, in: raw)
        // 比较原文中已有的完整引文。允许模型给未加引号的正文加引号。
        if !quoted.isEmpty && quoted != matches(quotes, in: out) { return false }
        if verbatim.contains(where: raw.contains) ||
            (quoted.isEmpty && ["他说", "她说", "例如我说"].contains(where: raw.contains)) {
            // 没有可靠边界，或用户明确要求照录，连引号外的限定一起保护。
            return compact(raw) == compact(out)
        }
        return true
    }

    private static func compact(_ text: String) -> String {
        text.components(separatedBy: breaks).joined()
    }

    // 技术串保留大小写、路径分隔符、选项前缀和内部标点。金额、精度、符号、单位按整体比较。
    private static let unit = #"毫秒|分钟|小时|万元|亿元|秒|分|天|周|月|年|点|次|个|项|份|元|万|亿|米|度|%|％|℃|°C|GB|MB|ms"#
    private static let hanNumber = #"[零〇一二两三四五六七八九十百千万亿]+"#
    private static let number = #"[+±−-]?[0-9]+(?:[.:][0-9]+)*"#
    private static let path = #"(?:[A-Za-z]:|~|\.{1,2})?[/\\][A-Za-z0-9_./\\~-]+"#
    private static let identifier = #"[A-Za-z_][A-Za-z0-9_]*(?:[.-][A-Za-z0-9_]+)*"#
    private static let literals = try! NSRegularExpression(pattern:
        #"(?:[A-Za-z]:|~|\.{1,2})?[/\\][\p{Han}A-Za-z0-9_./\\~-]+|"# +
        "-+\(identifier)|\(identifier)(?:[/\\\\]\(identifier))*|" +
        "(?:\(number)|\(hanNumber))[ \\t]*(?:\(unit))|\(number)|\(hanNumber)|[/\\\\]|--")
    private static let limits = try! NSRegularExpression(pattern:
        #"不要|不能|不得|不许|不用|不允许|没有|无需|禁止|除非|至少|最多|必须|只有|仅限|不|没|别|勿|未|无|非|只|仅|才|方可|负(?=\s*[0-9零一二两三四五六七八九十])"#)

    private static let nonNumericYi = try! NSRegularExpression(pattern:
        #"一下子?|一样|一般|一直|一起|一边|一定|一些|一切|一会儿?|一方面|一并|一致|一旦|一开始|一直以来"#)
    private static let stutterOneUnit = try! NSRegularExpression(pattern: #"一个(?=一[轮次个份项遍段套步批])"#)
    /// ASR 常把口语连读的两位数（如「五六」「五一」）误规整为带波浪号的区间「5~6」「5~1」。
    private static let tildeDigitPair = try! NSRegularExpression(pattern: #"(?<![0-9])([1-9])~([0-9])(?![0-9])"#)
    /// ASR 常把连续英文缩写拼读成带空格的单字母（如 `A P I`、`C P U`）。
    private static let spacedAcronym = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])([A-Za-z](?:[ \t]+[A-Za-z]){1,4})(?![A-Za-z0-9_])"#)
    /// 口语「一个」前如果紧邻强计数限定词（只/仅/至少/最多/每/共/差/少/多/第/剩/总共/买/加/减/增/送/给/换/留/选/删），则属于真实数量，不可静默删掉。
    private static let strictCountBeforeOne = try! NSRegularExpression(pattern: #"(?:只|仅|至少|最多|每|共|差|少|多|第|剩|总共|一共|买|加|减|增|送|给|换|留|选|删|缺|漏|补|保|要|来|拿|带|装|开|写|做|改|发|提|放)了?一个"#)

    static func hasTildeDigitPair(_ text: String) -> Bool {
        tildeDigitPair.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// 极克制的英文缩写/热词去空格对齐：
    /// 1) 将原文中的 `A P I` 对齐为输出中已合并的 `API`；
    /// 2) 将原文中拆开的已知热词（如 `Live Ware`）对齐为输出中已合并的 `Liveware`。
    static func applySpacedAcronymAllowance(raw: String, out: String, hotwords: [String] = []) -> String {
        guard raw != out else { return raw }
        var adjusted = raw
        let ns = adjusted as NSString
        let found = spacedAcronym.matches(in: adjusted, range: NSRange(location: 0, length: ns.length))
        for m in found.reversed() {
            guard let fullRange = Range(m.range, in: adjusted) else { continue }
            let spaced = String(adjusted[fullRange])
            let joined = spaced.filter { !$0.isWhitespace }
            guard joined.count >= 2,
                  !out.contains(spaced),
                  out.range(of: joined, options: .caseInsensitive) != nil else { continue }
            adjusted.replaceSubrange(fullRange, with: joined)
        }
        for hw in hotwords where hw.count >= 4 && !hw.contains(" ") && hw.allSatisfy({ $0.isASCII }) {
            guard out.localizedCaseInsensitiveContains(hw),
                  !adjusted.localizedCaseInsensitiveContains(hw) else { continue }
            let pattern = hw.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[ \\t]*")
            guard let re = try? NSRegularExpression(pattern: "(?i)(?<![A-Za-z0-9_])\(pattern)(?![A-Za-z0-9_])") else { continue }
            let nsAdj = adjusted as NSString
            let matches = re.matches(in: adjusted, range: NSRange(location: 0, length: nsAdj.length))
            for m in matches.reversed() {
                guard let r = Range(m.range, in: adjusted) else { continue }
                if adjusted[r].contains(where: \.isWhitespace) {
                    adjusted.replaceSubrange(r, with: hw)
                }
            }
        }
        return adjusted
    }

    /// 极克制的 Cloud → Claw 记忆对齐：仅当个人记忆明确要求将误识别的 Cloud 写作 Claw，
    /// 且输出中 Cloud 减少的同时 Claw 等量增加时，将参照文本中的 Cloud 对齐为 Claw。
    static func applyMemoryCloudToClawAllowance(raw: String, out: String, enabled: Bool) -> String {
        guard enabled, raw != out else { return raw }
        guard let cloudRe = try? NSRegularExpression(pattern: #"(?i)(?<![A-Za-z0-9_])Cloud(?![A-Za-z0-9_])"#),
              let clawRe = try? NSRegularExpression(pattern: #"(?i)(?<![A-Za-z0-9_])Claw(?![A-Za-z0-9_])"#) else { return raw }
        let rawClouds = cloudRe.matches(in: raw, range: NSRange(raw.startIndex..., in: raw))
        let outClouds = cloudRe.matches(in: out, range: NSRange(out.startIndex..., in: out))
        let rawClaws = clawRe.numberOfMatches(in: raw, range: NSRange(raw.startIndex..., in: raw))
        let outClaws = clawRe.numberOfMatches(in: out, range: NSRange(out.startIndex..., in: out))
        let delta = rawClouds.count - outClouds.count
        guard delta > 0, (outClaws - rawClaws) >= delta else { return raw }
        var adjusted = raw
        var remaining = delta
        for m in rawClouds.reversed() where remaining > 0 {
            guard let r = Range(m.range, in: adjusted) else { continue }
            adjusted.replaceSubrange(r, with: "Claw")
            remaining -= 1
        }
        return adjusted
    }

    /// 检查数值列表差异是否仅仅是删掉了若干个非计数口语「一个」。
    private static func onlyDroppedCasualOne(source: String, before: [String], after: [String]) -> Bool {
        guard before.count > after.count else { return false }
        // 若原文里存在强计数语境的「一个」（如「买了一个」「至少一个」），则保守拦截。
        if strictCountBeforeOne.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) != nil {
            return false
        }
        var i = 0, j = 0, dropped = 0
        while i < before.count {
            if j < after.count && before[i] == after[j] {
                i += 1
                j += 1
            } else if before[i] == "一个" {
                dropped += 1
                i += 1
            } else {
                return false
            }
        }
        return j == after.count && dropped > 0
    }

    /// 极克制的波浪号两位数对齐：仅当 raw 中的 `a~b`（如 `5~6`）在 out 中减少，且完全相同的连续两位数 `ab`（如 `56`）在 out 中增多时，
    /// 才将参照文本里的 `a~b` 对齐为 `ab`。任何改错数字（如 `5~6` → `58`）仍会被保真护栏拦截。
    static func applyTildeDigitAllowance(raw: String, out: String) -> String {
        guard raw != out, raw.contains("~") else { return raw }
        let ns = raw as NSString
        let found = tildeDigitPair.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !found.isEmpty else { return raw }

        var adjusted = raw
        var changed = false
        for m in found.reversed() {
            guard let fullRange = Range(m.range, in: adjusted),
                  let aRange = Range(m.range(at: 1), in: adjusted),
                  let bRange = Range(m.range(at: 2), in: adjusted) else { continue }
            let pair = String(adjusted[fullRange])
            let joined = String(adjusted[aRange]) + String(adjusted[bRange])
            let rawPairCount = raw.components(separatedBy: pair).count - 1
            let outPairCount = out.components(separatedBy: pair).count - 1
            let rawJoinedCount = raw.components(separatedBy: joined).count - 1
            let outJoinedCount = out.components(separatedBy: joined).count - 1
            if outPairCount < rawPairCount && outJoinedCount > rawJoinedCount {
                adjusted.replaceSubrange(fullRange, with: joined)
                changed = true
            }
        }
        return changed ? adjusted : raw
    }

    private static func values(_ text: String, hotwords: [String] = []) -> [String] {
        // 排除「一下 / 一样 / 一直」等非数值口语词里的汉字「一」，避免删口语词被误判成改数值。
        let scrubbed = nonNumericYi.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " "
        )
        var hotwordMap: [String: String] = [:]
        for hw in hotwords where !hw.isEmpty && !hw.contains(" ") {
            hotwordMap[hw.lowercased()] = hw
        }
        return matches(literals, in: scrubbed).map { token in
            let t = token.filter { !$0.isWhitespace }
            if let canonical = hotwordMap[t.lowercased()] {
                return canonical
            }
            // 沿用 2 天/两天、15 个/十五个的读法等价。前导零、符号和小数均不折算。
            let digits = t.prefix(while: \.isNumber)
            if !digits.isEmpty, !t.contains("."), !t.contains(":"),
               !(digits.count > 1 && digits.first == "0") {
                // 只能归一化读数，content 会把 % 和 ° 等单位符号去掉。
                return String(Polish.content(String(digits))) + t.dropFirst(digits.count)
            }
            return t
        }
    }

    // 只验证一个相邻值替换。前后动作、单位、额外条件都必须能够原样拼回。
    private static let cue = try! NSRegularExpression(pattern:
        #"[，,。；;]\s*(?:[呃嗯哦][，,]?\s*)?(?:不对|不是|我是说)[，,：:]\s*"#)
    private static let value = try! NSRegularExpression(pattern:
        "\(path)|\(identifier)|周[一二三四五六日天](?:上午|下午|晚上)?|(?:\(number)|\(hanNumber))(?:[ \\t]*(?:\(unit)))?")
    private static let contrast = try! NSRegularExpression(pattern:
        #"^不是(周[一二三四五六日天]|[0-9]+(?:秒|天|元)?)[，,]是(周[一二三四五六日天]|[0-9]+(?:秒|天|元)?)[。.]?$"#)

    static func correctedReference(_ raw: String, _ out: String) -> String? {
        guard raw.contains("不对") || raw.contains("不是") || raw.contains("我是说"),
              matches(quotes, in: raw).isEmpty else { return nil }
        if let m = contrast.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let a = Range(m.range(at: 1), in: raw), let b = Range(m.range(at: 2), in: raw),
           sameKind(String(raw[a]), String(raw[b])), compact(out) == raw[b] {
            return String(raw[b])
        }
        let found = cue.matches(in: raw, range: NSRange(raw.startIndex..., in: raw))
        let r: Range<String.Index>
        if found.count == 1, let match = found.first, let range = Range(match.range, in: raw) {
            r = range
        } else if found.isEmpty, let range = raw.range(of: "不对"), !raw[range.upperBound...].contains("不对") {
            // 无标点只尝试数值等结构化替换，不能把“密码不对”当成口误。
            r = range
        } else { return nil }
        let before = String(raw[..<r.lowerBound]), after = String(raw[r.upperBound...])
        guard let oldMatch = value.matches(in: before, range: NSRange(before.startIndex..., in: before)).last,
              let newMatch = value.firstMatch(in: after, range: NSRange(after.startIndex..., in: after)),
              let old = Range(oldMatch.range, in: before), let new = Range(newMatch.range, in: after) else { return nil }
        let lhs = String(before[old]).trimmingCharacters(in: .whitespaces)
        let rhs = String(after[new]).trimmingCharacters(in: .whitespaces)
        let verb = compact(String(before[old.upperBound...]))
        let lead = compact(String(after[..<new.lowerBound]))
        let suffix = String(after[new.upperBound...])
        guard lhs != rhs, sameKind(lhs, rhs) else { return nil }
        // 缺少停顿标点时只认紧邻的数值或带明确指示的替换，避免吞掉“A 不对 B 开放”中的主语。
        if found.isEmpty && lead.isEmpty && !lhs.contains(where: \.isNumber) { return nil }
        var expected = String(before[..<old.lowerBound]) + rhs
        if verb.isEmpty {
            guard ["", "是", "改成", "改为", "应该是"].contains(lead),
                  !raw[r].contains("不是") else { return nil }
        } else if (lhs.contains("/") || lhs.contains("\\")) && verb.count <= 4 && !lead.isEmpty {
            // “把 /a 删掉，不是，删 /b”：只允许同一动作前移。
            let deletion = ["删", "删除", "删掉"]
            guard verb == lead || (deletion.contains(verb) && deletion.contains(lead)) else { return nil }
            expected += String(before[old.upperBound...])
        } else {
            // “十点见，不对，十一点见”：动作必须在新值后完整复现。
            guard lead.isEmpty && suffix.hasPrefix(verb) else { return nil }
        }
        expected += suffix
        return compact(expected) == compact(out) ? expected : nil
    }

    private static func sameKind(_ a: String, _ b: String) -> Bool {
        func kind(_ value: String) -> String {
            if value.contains("/") || value.contains("\\") { return "path" }
            if value.hasPrefix("周") { return "weekday" }
            if value.first?.isLetter == true && value.first?.isASCII == true { return "identifier" }
            return "number:" + value.drop(while: { $0.isNumber || "-+±−.".contains($0) }).filter { !$0.isWhitespace }
        }
        return kind(a) == kind(b)
    }

    // 非结构化改口仍走旧的删减上限，并要求后文完整，前面的独立条件不得一并消失。
    private static func preservesRestatement(before: String, after: String, output: String) -> Bool {
        let result = compact(output)
        var tail = compact(after)
        if let lead = ["改为", "改成", "应该是", "是"].first(where: tail.hasPrefix) {
            tail.removeFirst(lead.count)
        }
        guard !tail.isEmpty, result.hasSuffix(tail) else { return false }
        let parts = before.components(separatedBy: clauses).map(compact).filter { !$0.isEmpty }
        let prefix = parts.dropLast().joined()
        if result.hasPrefix(prefix) { return true }
        // “先发邮件，再开会。不对，先开会，再发邮件。” 两个动作均还在。
        return parts.allSatisfy { part in
            let body = part.drop(while: { "先再".contains($0) })
            return body.count >= 2 && result.contains(body)
        }
    }

    static func problem(_ raw: String, _ out: String, clean: Polish.Level, hotwords: [String] = []) -> String? {
        if raw == out { return nil }
        var source = applyTildeDigitAllowance(raw: raw, out: out)
        source = applySpacedAcronymAllowance(raw: source, out: out, hotwords: hotwords)
        if source == out { return nil }
        if clean != .off, raw.contains("不对"), !out.contains("不对"),
           let marker = cue.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let r = Range(marker.range, in: raw), raw[r].contains("不对") {
            let before = String(raw[..<r.lowerBound]), after = String(raw[r.upperBound...])
            guard preservesRestatement(before: before, after: after, output: out) else { return "改口遗漏条件" }
            // 改口后整句重说时，允许“一份”等同一个量跟着重说一次。仍须通过原有删减检查。
            if compact(out) == compact(after), values(before, hotwords: hotwords) == values(after.components(separatedBy: clauses).first ?? "", hotwords: hotwords),
               matches(limits, in: before).isEmpty {
                source = after
            } else {
                source.replaceSubrange(r, with: "，")
            }
        }
        var valueSource = source
        if clean != .off {
            valueSource = stutterOneUnit.stringByReplacingMatches(
                in: valueSource, range: NSRange(valueSource.startIndex..., in: valueSource), withTemplate: ""
            )
        }
        let beforeValues = values(valueSource, hotwords: hotwords)
        let afterValues = values(out, hotwords: hotwords)
        if beforeValues != afterValues {
            let casualOneAllowed = clean != .off && onlyDroppedCasualOne(source: valueSource, before: beforeValues, after: afterValues)
            if !casualOneAllowed { return "改动了数值、单位或技术内容" }
        }
        let outputLimits = matches(limits, in: out)
        if matches(limits, in: source) == outputLimits { return nil }
        if clean != .off {
            for word in ["不要", "不能", "只", "别"] {
                source = source.replacingOccurrences(of: word + word, with: word)
            }
        }
        if matches(limits, in: source) != outputLimits { return "改动了否定或限定条件" }
        return nil
    }
}
