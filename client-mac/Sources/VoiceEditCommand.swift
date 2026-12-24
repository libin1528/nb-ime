import Foundation

/// 桌面端（macOS）与移动端（iOS）共享的纯 Foundation 语音改稿确定性指令解析器。
/// 优先在 0 ms 内完成字面替换与字面删除，避免小模型把「改成」写进正文，或对「删掉改成」这类元语言词产生歧义。
enum VoiceEditCommand {
    struct Option: Equatable {
        let label: String
        let text: String
        var scope: String? = nil
    }

    enum Result: Equatable {
        case choose(prompt: String, options: [Option])
        case stop(String)
        case replace(String)
        case rewrite(String)
    }

    static let quoted = try! NSRegularExpression(pattern: #"“[^”]*”|「[^」]*」|『[^』]*』|"[^"]*""#)

    /// 遮住引用，但保持 UTF-16 位置，便于在原话里切出完整替换/删除对象。
    static func unquoted(_ text: String) -> String {
        let masked = NSMutableString(string: text)
        for match in quoted.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            masked.replaceCharacters(in: match.range, with: String(repeating: "…", count: match.range.length))
        }
        return masked as String
    }

    static func unwrap(_ text: String) -> String {
        let span = NSRange(text.startIndex..., in: text)
        guard quoted.firstMatch(in: text, range: span)?.range == span else { return text }
        return String(text.dropFirst().dropLast())
    }

    /// 确定性字面删除解析：处理「删掉改成」「把改成去掉」「去掉前面的改成」「把这里的 X 全部删了」等。
    /// - Returns: 若明确命中字面删除（单处/多处）返回对应 Result；若属于结构性删除（如「删掉最后一句」「去掉标点」）返回 nil 交由模型处理。
    static func deleteAction(
        _ sentence: String,
        source: String,
        protectedRanges: [NSRange] = []
    ) -> Result? {
        let spaces = CharacterSet.whitespacesAndNewlines
        let trim = spaces.union(CharacterSet(charactersIn: "，,：: "))
        let command = sentence
            .replacingOccurrences(
                of: #"^(?:请|麻烦)?(?:帮我|给我)?[，, ]*(?:把|将)?[，, ]*(?:这段文字|这段话|这句话|这一段|这段|这句|选中内容|选中的文字|选中的内容|这里的|这里)?(?:里|中)?(?:的)?[，, ]*"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"[，, ]*(?:其[他它余]|别的)(?:内容|部分|地方|的)?(?:都)?(?:别动|不要动|不动|不变|别改|不要改|保持不变)$"#,
                with: "",
                options: .regularExpression
            )
            .trimmingCharacters(in: trim)

        guard !command.isEmpty else { return nil }
        let masked = unquoted(command)

        var rawTarget: String?
        var explicitAll = false
        var preferFirst = false
        var preferLast = false

        // 形态 A（把字句 / 宾语前置）：「改成删掉」「所有的改成全部去掉」「前面的改成删了」
        let suffixVerb = #"(?:全部都|全部|全都|都|统一|通通)?(?:删掉|删除|去掉|去除|删去|删了|删)(?:吧|掉|一下)?$"#
        // 形态 B（动宾语序）：「删掉改成」「去掉前面的改成」「删除所有的改成」
        let prefixVerb = #"^(?:删掉|删除|去掉|去除|删去|删了)(?:这里的|这里|其中的)?[，,：: ]*"#

        if let m = masked.range(of: suffixVerb, options: .regularExpression),
           let op = Range(NSRange(m, in: masked), in: command) {
            let verbText = String(command[op])
            if verbText.range(of: #"全部|全都|都|统一|通通"#, options: .regularExpression) != nil {
                explicitAll = true
            }
            rawTarget = String(command[..<op.lowerBound]).trimmingCharacters(in: trim)
        } else if let m = masked.range(of: prefixVerb, options: .regularExpression),
                  let op = Range(NSRange(m, in: masked), in: command) {
            var after = String(command[op.upperBound...]).trimmingCharacters(in: trim)
            after = after.replacingOccurrences(of: #"(?:吧|一下)$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: trim)
            rawTarget = after
        }

        guard var targetPhrase = rawTarget, !targetPhrase.isEmpty else { return nil }

        // 剥离位置/数量修饰词（仅在未加引号时剥离，保留原文字面）
        if targetPhrase == unwrap(targetPhrase) {
            // 结构性/语义性删除描述（如「最后一句」「第一段」「最后两个字」「标点」「废话」）交由模型理解，避免拆词误伤原文。
            let structuralPattern = #"^(?:(?:最?前面|开头|最?后面|结尾|末尾|最后|第[一二三四五六七八九十0-9]+|上|下|这|那)?的?[一两二三四五六七八九十0-9]*(?:句|句话|段|段话|条|行|个字|个词|字|词)|(?:所有|全部)?(?:的)?(?:标点|标点符号|空格|换行|语气词|废话|口头禅))$"#
            if targetPhrase.range(of: structuralPattern, options: .regularExpression) != nil {
                return nil
            }
            if targetPhrase.range(of: #"^(?:全部的?|所有的?|全都)"#, options: .regularExpression) != nil ||
                sentence.range(of: #"^(?:请|麻烦)?(?:帮我|给我)?(?:把|将)?(?:这里)?所有的"#, options: .regularExpression) != nil {
                explicitAll = true
                targetPhrase = targetPhrase.replacingOccurrences(of: #"^(?:全部的?|所有的?|全都)"#, with: "", options: .regularExpression)
            }
            if targetPhrase.range(of: #"^(?:最?前面的|开头的|第一个|最开始的)"#, options: .regularExpression) != nil {
                preferFirst = true
                targetPhrase = targetPhrase.replacingOccurrences(of: #"^(?:最?前面的|开头的|第一个|最开始的)"#, with: "", options: .regularExpression)
            } else if targetPhrase.range(of: #"^(?:最?后面的|结尾的|末尾的|最后的|最后一个)"#, options: .regularExpression) != nil {
                preferLast = true
                targetPhrase = targetPhrase.replacingOccurrences(of: #"^(?:最?后面的|结尾的|末尾的|最后的|最后一个)"#, with: "", options: .regularExpression)
            }
            targetPhrase = targetPhrase
                .replacingOccurrences(of: #"^(?:多余的?|多出来的?|那个|这个|那两个字|这两个字|那几个字|这几个字)"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?:这[一两二三四五六七八九十0-9]*个字|那[一两二三四五六七八九十0-9]*个字|两个字|三个字|几个字|这个词|那个词)$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: trim)
        }

        let target = unwrap(targetPhrase)
        guard !target.isEmpty else { return nil }

        // 在原文中查找字面命中；如果原文中根本没有这个字面词（例如「删掉最后一句」「去掉标点」「删掉废话」），交还给模型理解。
        let token = #"[a-zA-Z0-9_]"#
        let left = target.range(of: "^" + token, options: .regularExpression) == nil ? "" : "(?<!" + token + ")"
        let right = target.range(of: token + "$", options: .regularExpression) == nil ? "" : "(?!" + token + ")"
        let pattern = left + NSRegularExpression.escapedPattern(for: target) + right
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return nil
        }

        let hits = regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
            .map(\.range)
            .filter { hit in
                !protectedRanges.contains(where: { NSIntersectionRange($0, hit).length > 0 }) &&
                    Range(hit, in: source) != nil
            }

        guard !hits.isEmpty else { return nil }

        func deleting(_ ranges: [NSRange]) -> String {
            let updated = NSMutableString(string: source)
            for hit in ranges.reversed() {
                updated.replaceCharacters(in: hit, with: "")
            }
            return (updated as String).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if hits.count == 1 {
            let out = deleting(hits)
            return out == source ? nil : .replace(out)
        }

        if preferFirst {
            let out = deleting([hits[0]])
            return out == source ? nil : .replace(out)
        }

        if preferLast, let last = hits.last {
            let out = deleting([last])
            return out == source ? nil : .replace(out)
        }

        if explicitAll {
            let out = deleting(hits)
            return out == source ? nil : .replace(out)
        }

        guard hits.count <= 4 else { return .stop("匹配较多，请说明删哪一处或说全部删除") }
        var options = hits.enumerated().compactMap { index, hit -> Option? in
            guard let span = Range(hit, in: source) else { return nil }
            let l = source[..<span.lowerBound].suffix(12).reversed().prefix { !$0.isPunctuation && !$0.isNewline }.reversed()
            let r = source[span.upperBound...].prefix(16).prefix { !$0.isPunctuation && !$0.isNewline }
            let label = "第\(index + 1)处  \(String(l))【\(source[span])】\(r)"
            let removed = source.replacingCharacters(in: span, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            return Option(label: label, text: removed, scope: String(l) + String(r))
        }
        options.append(Option(label: "全部删除", text: deleting(hits)))
        return .choose(prompt: "删除哪一处「\(target.prefix(24))」？", options: options)
    }

    /// 完整的跨平台确定性改稿指令解析（包含：取消/空输入拦截、字面删除、字面替换/全句替换；其余交给大模型改写）。
    static func resolve(_ spoken: String, source: String, protectedRanges: [NSRange] = []) -> Result {
        let spaces = CharacterSet.whitespacesAndNewlines
        let original = spoken.trimmingCharacters(in: spaces)
        let sentence = original.trimmingCharacters(in: spaces.union(CharacterSet(charactersIn: "。！？!?")))
        guard !sentence.isEmpty, sentence.count <= 300 else { return .stop("请用简短的编辑指令") }
        guard !source.trimmingCharacters(in: spaces).isEmpty, source.count <= 1500 else {
            return .stop("请选择 1 至 1500 字")
        }

        let intent = unquoted(sentence)
        if intent.range(of: #"^[嗯呃哦啊唔哎呀哈，,、\s]+$"#, options: .regularExpression) != nil {
            return .stop("未听清 · 未修改")
        }
        if intent.range(
            of: #"^(?:请|先)?(?:停止|取消|不用改|算了|不要改|别改|撤销|随便说(?:几句|说)|试音|测试麦克风)|[，, ](?:取消|算了|不要改了)$"#,
            options: .regularExpression
        ) != nil {
            return .stop("已取消编辑")
        }
        if intent.range(of: #"^(?:他|她|我|他们|她们|对方)(?:说|写道|问|提到)[，,：: ]*…"#, options: .regularExpression) != nil {
            return .replace(original)
        }

        // 1. 优先尝试确定性字面删除（「删掉改成」「把改成去掉」等）
        if let deleted = deleteAction(sentence, source: source, protectedRanges: protectedRanges) {
            return deleted
        }

        // 2. 确定性替换 / 全句替换（「改成语音输入的速度」「把 A 改成 B」）
        let trim = spaces.union(CharacterSet(charactersIn: "，,：:"))
        let command = sentence
            .replacingOccurrences(
                of: #"^(?:请|麻烦)?(?:帮我|给我)?(?:把|将)?[，, ]*(?:这段文字|这段话|这句话|这一段|这段|这句|这个词|这个字|选中内容|选中的文字|选中的内容|这里的|这里所有的|所有的)?[，, ]*"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"[，, ]*(?:其[他它余]|别的)(?:内容|部分|地方|的)?(?:都)?(?:别动|不要动|不动|不变|别改|不要改|保持不变)$"#,
                with: "",
                options: .regularExpression
            )

        let verb = #"替换为|替换成|改成|改为|换成"#
        let masked = unquoted(command)
        guard let verbRange = masked.range(of: verb, options: .regularExpression),
              let operation = Range(NSRange(verbRange, in: masked), in: command) else {
            return .rewrite(original)
        }

        let targetPhrase = String(command[..<operation.lowerBound])
        let explicitAll = targetPhrase.range(of: #"(?:全部都|全部|全都|都|统一|通通)\s*$"#, options: .regularExpression) != nil ||
            intent.range(of: #"^(?:请|麻烦)?(?:帮我|给我)?(?:把|将)?(?:这里)?所有的"#, options: .regularExpression) != nil
        let target = unwrap(targetPhrase
            .replacingOccurrences(of: #"(?:全部都|全部|全都|都|统一|通通)\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: trim))
        var tail = command[operation.upperBound...].trimmingCharacters(in: trim)

        let outside = unquoted(tail)
        let condition = #"[，,。；;]\s*(?:(?:请|注意|记得|务必|要|一定要|还要)?(?:保留|保持|不要改|别改|别动)|[^，,。；;]{1,20}(?:别动|不要动|不动|不变|别改|不要改|保持不变))"#
        if let range = outside.range(of: condition, options: .regularExpression),
           let boundary = Range(NSRange(range, in: outside), in: tail)?.lowerBound {
            tail = String(tail[..<boundary]).trimmingCharacters(in: trim)
        }
        if let correction = outside.range(of: #"[，,。 ]+(?:哦?不对|哦不|说错了|不[，,。 ]+)[，,。 ]*(?:还是|应该是|改成|换成|是)"#, options: .regularExpression),
           let end = Range(NSRange(correction, in: outside), in: tail)?.upperBound {
            tail = String(tail[end...]).replacingOccurrences(of: #"吧$"#, with: "", options: .regularExpression)
        }

        let replacement = unwrap(tail)
        guard !replacement.isEmpty else { return .stop("请说出替换内容") }

        if tail == replacement {
            let style = #"^(?:一种|一个|比较|稍微|更|再)?(?:.{0,12}(?:一点|一些|的词|的说法|的语气|的表达|的风格|的方式|的口吻|的文风|风格|方式|语气|口吻|文风)(?:吧|吗|儿|$|，)|(?:简洁|简短|委婉|正式|温和|温柔|热情|礼貌|文艺|口语化|自然|幽默|风趣|俏皮|浪漫|古风|诗意|书面|火星文|小红书|朋友圈)(?:点|些|的|版|体|$)|(?:英文|中文|日文|英语|日语|法语|德语|韩语|繁体|简体|汉字|中文数字|阿拉伯数字|数字|大写|小写|大写汉字|大写字母|小写字母|首字母大写|拼音|全角|半角|表格|列表|编号)(?:版|字|的|，|$)|[一二三四五六七八九十0-9]+(?:个要点|条|点|段)$)"#
            let metaTarget = #"说话方式|表达方式|表达|语气|风格|文风|口吻|句式|措辞|整句|全句|整段|全文|内容|意思|格式|排版"#
            let hasMetaExplain = outside.range(of: #"[，,]\s*(?:不是|不要|别用|而不是|不用|换句话说|也就是)"#, options: .regularExpression) != nil
            let hour = #"^[零〇一二两三四五六七八九十0-9]{1,3}点$"#
            let changesHour = replacement.range(of: hour, options: .regularExpression) != nil &&
                (target.isEmpty ? source : target).range(of: hour, options: .regularExpression) != nil
            if hasMetaExplain ||
                target.range(of: metaTarget, options: .regularExpression) != nil ||
                (!changesHour && replacement.range(of: style, options: .regularExpression) != nil) ||
                target.range(of: #"能不能|可以|可不可以|我觉得|想要|能否|麻烦|是不是|[，,]"#, options: .regularExpression) != nil {
                return .rewrite(original)
            }
        }

        if target.isEmpty { return .replace(replacement) }

        let token = #"[a-zA-Z0-9_]"#
        let left = target.range(of: "^" + token, options: .regularExpression) == nil ? "" : "(?<!" + token + ")"
        let right = target.range(of: token + "$", options: .regularExpression) == nil ? "" : "(?!" + token + ")"
        let pattern = left + NSRegularExpression.escapedPattern(for: target) + right
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return .stop("请重新说出替换内容")
        }
        let hits = regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).map(\.range).filter { hit in
            !protectedRanges.contains(where: { NSIntersectionRange($0, hit).length > 0 }) && Range(hit, in: source) != nil
        }
        let updated = NSMutableString(string: source)
        for hit in hits.reversed() { updated.replaceCharacters(in: hit, with: replacement) }
        if !explicitAll, hits.count > 1, updated as String != source {
            guard hits.count <= 4 else { return .stop("匹配较多，请缩小选区或说全部替换") }
            var options = hits.enumerated().compactMap { index, hit -> Option? in
                guard let span = Range(hit, in: source) else { return nil }
                let l = source[..<span.lowerBound].suffix(12).reversed().prefix { !$0.isPunctuation && !$0.isNewline }.reversed()
                let r = source[span.upperBound...].prefix(16).prefix { !$0.isPunctuation && !$0.isNewline }
                let label = "第\(index + 1)处  \(String(l))【\(source[span])】\(r)"
                return Option(label: label, text: source.replacingCharacters(in: span, with: replacement),
                              scope: String(l) + String(r))
            }
            options.append(Option(label: "全部替换", text: updated as String))
            return .choose(prompt: "哪一处改成「\(replacement.prefix(24))」？", options: options)
        }
        return updated as String == source ? .stop("未找到可替换的文字") : .replace(updated as String)
    }
}
