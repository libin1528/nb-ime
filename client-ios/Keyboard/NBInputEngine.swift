import UIKit
import NBRime

/// 候选词条目
struct NBCandidateItem: Equatable {
    let text: String
    let comment: String?
    /// 若来自 Rime 原生候选，记录其真实索引以保持词频自学习；nil 表示来自个人热词置顶层
    let rimeIndex: Int?

    init(_ text: String, comment: String? = nil, rimeIndex: Int? = nil) {
        self.text = text
        self.comment = comment
        self.rimeIndex = rimeIndex
    }
}

/// 输入引擎的实时输出快照
struct NBInputEngineState: Equatable {
    /// 当前正在拼写的原始/分词串（例如 "ni hao"）
    var composingText: String = ""
    /// 横向与展开候选列表
    var candidates: [NBCandidateItem] = []
    /// 九宫格左侧拼音音节筛选列表（如 ["ni", "mi", "og"]）
    var syllables: [String] = []
    /// 当前已锁定的音节索引
    var selectedSyllableIndex: Int? = nil

    var isComposing: Bool {
        !composingText.isEmpty || !candidates.isEmpty
    }
}

/// 打字引擎统一协议
protocol NBInputEngine: AnyObject {
    var state: NBInputEngineState { get }
    func handleKey(_ key: String) -> String?
    func handleBackspace() -> Bool
    func selectCandidate(at index: Int) -> String?
    func selectSyllable(at index: Int)
    func commitRaw() -> String?
    func reset()
}

// MARK: - 个人热词与记忆轻量索引（毫秒级同步 hotwords.txt 与 memory.md 到 26 键与九宫格）

final class NBPersonalLexiconIndex {
    static let shared = NBPersonalLexiconIndex()

    private struct Entry {
        let word: String
        let fullPinyin: String
        let initials: String
        let t9Full: String
        let t9Initials: String
    }

    private let lock = NSLock()
    private let bgQueue = DispatchQueue(label: "io.clawling.nbime.lexicon", qos: .utility)
    private var entries: [Entry] = []
    private var lastSignature: String = ""

    private init() {}

    func reloadIfNeededAsync() {
        bgQueue.async { [weak self] in
            self?.reloadIfNeeded()
        }
    }

    func reloadIfNeeded() {
        let hotwordsRaw = NBHotwordsStore.loadRaw()
        let memoryRaw = NBMemoryStore.loadRaw()
        let sig = "\(hotwordsRaw.count):\(hotwordsRaw.hashValue):\(memoryRaw.count):\(memoryRaw.hashValue)"
        lock.lock()
        let unchanged = (sig == lastSignature)
        lock.unlock()
        guard !unchanged else { return }

        var words: [String] = []
        var seen = Set<String>()

        func addCandidate(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.count <= 16, !seen.contains(trimmed) else { return }
            // 仅索引含中文或纯英文专有名词
            let hasLetterOrCJK = trimmed.unicodeScalars.contains {
                CharacterSet.letters.contains($0) || (0x4E00...0x9FFF).contains($0.value)
            }
            guard hasLetterOrCJK else { return }
            seen.insert(trimmed)
            words.append(trimmed)
        }

        // 1. hotwords.txt：每行一个热词，支持 "正确词 -> 纠错" 或纯词条
        for line in hotwordsRaw.components(separatedBy: .newlines) {
            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty || clean.hasPrefix("#") { continue }
            if let arrow = clean.range(of: "->") {
                addCandidate(String(clean[..<arrow.lowerBound]))
            } else if let eq = clean.range(of: "=") {
                addCandidate(String(clean[..<eq.lowerBound]))
            } else {
                addCandidate(clean)
            }
        }

        // 2. memory.md：提取常见列表项/引号词/专有名词（如 "- 张三：..." 中的 "张三"）
        for line in memoryRaw.components(separatedBy: .newlines) {
            var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty || s.hasPrefix("#") { continue }
            if s.hasPrefix("- ") || s.hasPrefix("* ") {
                s = String(s.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            for sep in ["：", ":", "（", "(", "—", " - "] {
                if let r = s.range(of: sep) {
                    let head = String(s[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                    if head.count >= 2 && head.count <= 10 {
                        addCandidate(head)
                    }
                    break
                }
            }
        }

        let built = words.prefix(400).compactMap { Self.buildEntry(for: $0) }
        lock.lock()
        entries = built
        lastSignature = sig
        lock.unlock()
    }

    func match(input: String, isT9: Bool) -> [String] {
        let key = input.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: " ", with: "")
        lock.lock()
        let snapshot = entries
        lock.unlock()
        guard key.count >= 2, !snapshot.isEmpty else { return [] }

        var exact: [String] = []
        var prefix: [String] = []
        for entry in snapshot {
            let full = isT9 ? entry.t9Full : entry.fullPinyin
            let initCode = isT9 ? entry.t9Initials : entry.initials
            if full == key || initCode == key {
                exact.append(entry.word)
            } else if key.count >= 3 && (full.hasPrefix(key) || initCode.hasPrefix(key)) {
                prefix.append(entry.word)
            }
            if exact.count + prefix.count >= 4 { break }
        }
        return Array((exact + prefix).prefix(3))
    }

    private static func buildEntry(for word: String) -> Entry? {
        let mutable = NSMutableString(string: word) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        let latin = (mutable as String).lowercased()

        let tokens = latin
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }

        let fullPinyin = tokens.joined()
        let initials = tokens.compactMap { $0.first.map(String.init) }.joined()
        guard !fullPinyin.isEmpty else { return nil }

        return Entry(
            word: word,
            fullPinyin: fullPinyin,
            initials: initials,
            t9Full: toT9(fullPinyin),
            t9Initials: toT9(initials)
        )
    }

    private static func toT9(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "a", "b", "c": out.append("2")
            case "d", "e", "f": out.append("3")
            case "g", "h", "i": out.append("4")
            case "j", "k", "l": out.append("5")
            case "m", "n", "o": out.append("6")
            case "p", "q", "r", "s": out.append("7")
            case "t", "u", "v": out.append("8")
            case "w", "x", "y", "z": out.append("9")
            default: break
            }
        }
        return out
    }
}

// MARK: - 英文 26 键实时拼写建议引擎（基于系统 UITextChecker，零额外内存）

final class NBEnglishInputEngine: NBInputEngine {
    private let checker = UITextChecker()
    private var currentWord = ""
    private(set) var state = NBInputEngineState()

    func updateContext(beforeInput: String?) {
        guard let before = beforeInput, !before.isEmpty else {
            reset()
            return
        }
        var scalars: [UnicodeScalar] = []
        for scalar in before.unicodeScalars.reversed() {
            if CharacterSet.letters.contains(scalar) && scalar.isASCII {
                scalars.append(scalar)
                if scalars.count >= 24 { break }
            } else {
                break
            }
        }
        let word = String(String.UnicodeScalarView(scalars.reversed()))
        guard word != currentWord else { return }
        currentWord = word
        refreshSuggestions()
    }

    func handleKey(_ key: String) -> String? {
        return key
    }

    func handleBackspace() -> Bool {
        return false
    }

    func selectCandidate(at index: Int) -> String? {
        guard state.candidates.indices.contains(index) else { return nil }
        let chosen = state.candidates[index].text
        currentWord = ""
        state = NBInputEngineState()
        return chosen
    }

    var currentWordLength: Int { currentWord.count }

    func selectSyllable(at index: Int) {}

    func commitRaw() -> String? {
        reset()
        return nil
    }

    func reset() {
        currentWord = ""
        state = NBInputEngineState()
    }

    private var suggestionCache: [String: [NBCandidateItem]] = [:]

    private func refreshSuggestions() {
        guard currentWord.count >= 2 else {
            state = NBInputEngineState()
            return
        }
        let key = currentWord.lowercased()
        if let cached = suggestionCache[key] {
            state = NBInputEngineState(composingText: "", candidates: cached, syllables: [], selectedSyllableIndex: nil)
            return
        }
        let nsWord = currentWord as NSString
        let range = NSRange(location: 0, length: nsWord.length)
        var list: [String] = []

        if let completions = checker.completions(forPartialWordRange: range, in: currentWord, language: "en_US") {
            list.append(contentsOf: completions.prefix(5))
        }
        let misspelled = checker.rangeOfMisspelledWord(in: currentWord, range: range, startingAt: 0, wrap: false, language: "en_US")
        if misspelled.location != NSNotFound,
           let guesses = checker.guesses(forWordRange: misspelled, in: currentWord, language: "en_US") {
            for guess in guesses.prefix(4) where !list.contains(guess) {
                list.insert(guess, at: min(1, list.count))
            }
        }
        let unique = Array(NSOrderedSet(array: list)).compactMap { $0 as? String }
        let items = unique.prefix(8).map { NBCandidateItem($0) }
        if suggestionCache.count > 256 { suggestionCache.removeAll(keepingCapacity: true) }
        suggestionCache[key] = items
        state = NBInputEngineState(
            composingText: "",
            candidates: items,
            syllables: [],
            selectedSyllableIndex: nil
        )
    }
}

// MARK: - 真正的 librime 中文引擎（雾凇裁剪词库 26 键全拼 + 九宫格 T9 + 个人热词联动）

final class NBRimeInputEngine: NBInputEngine {
    let isT9: Bool
    var mixedEnglishEnabled: Bool = true
    var fuzzyPinyinEnabled: Bool = false

    private var schemaId: String { isT9 ? "nb_t9" : "nb_pinyin" }

    private(set) var state = NBInputEngineState()
    private var lastSnapshot = NBRimeSnapshot()
    private var lockedSyllable: String?
    private let englishChecker = UITextChecker()
    private var englishWordCache: [String: Bool] = [:]

    private static let t9Map: [Character: [String]] = [
        "2": ["a", "b", "c"],
        "3": ["d", "e", "f"],
        "4": ["g", "h", "i"],
        "5": ["j", "k", "l"],
        "6": ["m", "n", "o"],
        "7": ["p", "q", "r", "s"],
        "8": ["t", "u", "v"],
        "9": ["w", "x", "y", "z"],
    ]

    private static let validSyllables: Set<String> = [
        "a", "ai", "an", "ang", "ao",
        "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng", "bi", "bian", "biao", "bie", "bin", "bing", "bo", "bu",
        "ca", "cai", "can", "cang", "cao", "ce", "cen", "ceng", "cha", "chai", "chan", "chang", "chao", "che", "chen", "cheng", "chi", "chong", "chou", "chu", "chua", "chuai", "chuan", "chuang", "chui", "chun", "chuo", "ci", "cong", "cou", "cu", "cuan", "cui", "cun", "cuo",
        "da", "dai", "dan", "dang", "dao", "de", "dei", "den", "deng", "di", "dian", "diao", "die", "ding", "diu", "dong", "dou", "du", "duan", "dui", "dun", "duo",
        "e", "ei", "en", "eng", "er",
        "fa", "fan", "fang", "fei", "fen", "feng", "fo", "fou", "fu",
        "ga", "gai", "gan", "gang", "gao", "ge", "gei", "gen", "geng", "gong", "gou", "gu", "gua", "guai", "guan", "guang", "gui", "gun", "guo",
        "ha", "hai", "han", "hang", "hao", "he", "hei", "hen", "heng", "hong", "hou", "hu", "hua", "huai", "huan", "huang", "hui", "hun", "huo",
        "ji", "jia", "jian", "jiang", "jiao", "jie", "jin", "jing", "jiong", "jiu", "ju", "juan", "jue", "jun",
        "ka", "kai", "kan", "kang", "kao", "ke", "ken", "keng", "kong", "kou", "ku", "kua", "kuai", "kuan", "kuang", "kui", "kun", "kuo",
        "la", "lai", "lan", "lang", "lao", "le", "lei", "leng", "li", "lia", "lian", "liang", "liao", "lie", "lin", "ling", "liu", "long", "lou", "lu", "luan", "lue", "lun", "luo", "lv",
        "ma", "mai", "man", "mang", "mao", "me", "mei", "men", "meng", "mi", "mian", "miao", "mie", "min", "ming", "miu", "mo", "mou", "mu",
        "na", "nai", "nan", "nang", "nao", "ne", "nei", "nen", "neng", "ni", "nian", "niang", "niao", "nie", "nin", "ning", "niu", "nong", "nou", "nu", "nuan", "nue", "nuo", "nv",
        "o", "ou",
        "pa", "pai", "pan", "pang", "pao", "pei", "pen", "peng", "pi", "pian", "piao", "pie", "pin", "ping", "po", "pou", "pu",
        "qi", "qia", "qian", "qiang", "qiao", "qie", "qin", "qing", "qiong", "qiu", "qu", "quan", "que", "qun",
        "ran", "rang", "rao", "re", "ren", "reng", "ri", "rong", "rou", "ru", "ruan", "rui", "run", "ruo",
        "sa", "sai", "san", "sang", "sao", "se", "sen", "seng", "sha", "shai", "shan", "shang", "shao", "she", "shei", "shen", "sheng", "shi", "shou", "shu", "shua", "shuai", "shuan", "shuang", "shui", "shun", "shuo", "si", "song", "sou", "su", "suan", "sui", "sun", "suo",
        "ta", "tai", "tan", "tang", "tao", "te", "teng", "ti", "tian", "tiao", "tie", "ting", "tong", "tou", "tu", "tuan", "tui", "tun", "tuo",
        "wa", "wai", "wan", "wang", "wei", "wen", "weng", "wo", "wu",
        "xi", "xia", "xian", "xiang", "xiao", "xie", "xin", "xing", "xiong", "xiu", "xu", "xuan", "xue", "xun",
        "ya", "yan", "yang", "yao", "ye", "yi", "yin", "ying", "yo", "yong", "you", "yu", "yuan", "yue", "yun",
        "za", "zai", "zan", "zang", "zao", "ze", "zei", "zen", "zeng", "zha", "zhai", "zhan", "zhang", "zhao", "zhe", "zhei", "zhen", "zheng", "zhi", "zhong", "zhou", "zhu", "zhua", "zhuai", "zhuan", "zhuang", "zhui", "zhun", "zhuo", "zi", "zong", "zou", "zu", "zuan", "zui", "zun", "zuo",
    ]

    init(isT9: Bool) {
        self.isT9 = isT9
    }

    private var lastErrorTag: String?

    private static func resolveDirectories() -> (sharedPath: String, userPath: String)? {
        guard let sharedURL = Bundle.main.url(forResource: "RimeData", withExtension: nil) else {
            return nil
        }
        // 优先使用 App Group 目录保留用户词频；若无权写入则自动回退到键盘扩展自身 Caches 目录
        let preferredUserURL = NBSharedStore.containerURL.appendingPathComponent("RimeUserData", isDirectory: true)
        let fallbackUserURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RimeUserData", isDirectory: true)
        let userURL: URL
        if (try? FileManager.default.createDirectory(at: preferredUserURL, withIntermediateDirectories: true)) != nil {
            userURL = preferredUserURL
        } else {
            try? FileManager.default.createDirectory(at: fallbackUserURL, withIntermediateDirectories: true)
            userURL = fallbackUserURL
        }
        return (sharedURL.path, userURL.path)
    }

    /// 后台异步预热 librime，彻底消除切换到补充键盘后的首键卡顿
    static func prewarmAsync(isT9: Bool) {
        guard let dirs = resolveDirectories() else { return }
        let schema = isT9 ? "nb_t9" : "nb_pinyin"
        NBRimeSession.shared.prewarmAsync(sharedDataDir: dirs.sharedPath, userDataDir: dirs.userPath, schemaId: schema)
    }

    private func ensureReady() -> Bool {
        guard let dirs = Self.resolveDirectories() else {
            lastErrorTag = "RimeData缺失"
            return false
        }

        let session = NBRimeSession.shared
        guard session.start(sharedDataDir: dirs.sharedPath, userDataDir: dirs.userPath, fullDeploy: false) else {
            lastErrorTag = "Rime启动失败"
            return false
        }
        guard session.selectSchema(schemaId) else {
            lastErrorTag = "方案加载失败(\(schemaId))"
            return false
        }
        lastErrorTag = nil
        return true
    }

    static func releaseMemoryIfIdle() {
        NBRimeSession.shared.shutdown()
    }

    func handleKey(_ key: String) -> String? {
        guard let scalar = key.lowercased().unicodeScalars.first, scalar.isASCII else {
            return nil
        }
        guard ensureReady() else {
            state = NBInputEngineState(composingText: lastErrorTag ?? "Rime未就绪", candidates: [], syllables: [], selectedSyllableIndex: nil)
            return nil
        }
        // 九宫格已锁定首音节时，继续追加后续数字应保留锁定过滤，直到选词或清空
        if !isT9 {
            lockedSyllable = nil
        }
        let result = NBRimeSession.shared.processKey(Int32(scalar.value), maxCandidates: isT9 ? 48 : 36)
        lastSnapshot = result.snapshot
        rebuildState()
        return result.snapshot.committed
    }

    func handleBackspace() -> Bool {
        guard state.isComposing else { return false }
        if lockedSyllable != nil {
            lockedSyllable = nil
            rebuildState()
            return true
        }
        guard ensureReady() else {
            reset()
            return false
        }
        // X11 XK_BackSpace = 0xff08
        let result = NBRimeSession.shared.processKey(0xff08, maxCandidates: isT9 ? 48 : 36)
        lastSnapshot = result.snapshot
        rebuildState()
        return result.handled
    }

    func selectCandidate(at index: Int) -> String? {
        guard state.candidates.indices.contains(index) else { return nil }
        let chosen = state.candidates[index]
        lockedSyllable = nil

        if let rimeIdx = chosen.rimeIndex, ensureReady() {
            let snap = NBRimeSession.shared.selectCandidate(at: rimeIdx, maxCandidates: isT9 ? 48 : 36)
            lastSnapshot = snap
            rebuildState()
            return snap.committed
        } else {
            // 个人热词命中：直接上屏并清空当前 Rime 组字
            reset()
            return chosen.text
        }
    }

    func selectSyllable(at index: Int) {
        guard isT9, state.syllables.indices.contains(index) else { return }
        let syl = state.syllables[index]
        if lockedSyllable == syl {
            lockedSyllable = nil
        } else {
            lockedSyllable = syl
        }
        rebuildState()
    }

    func commitRaw() -> String? {
        guard state.isComposing else { return nil }
        let raw = NBRimeSession.shared.rawInput()
        NBRimeSession.shared.clearComposition()
        lockedSyllable = nil
        lastSnapshot = NBRimeSnapshot()
        state = NBInputEngineState()
        return raw.isEmpty ? nil : raw
    }

    func reset() {
        lockedSyllable = nil
        lastSnapshot = NBRimeSnapshot()
        state = NBInputEngineState()
        NBRimeSession.shared.clearComposition()
    }

    // MARK: - 组装候选词、T9 音节筛选与个人热词置顶

    private func rebuildState() {
        let rawInput = NBRimeSession.shared.rawInput()
        guard !rawInput.isEmpty || !lastSnapshot.preedit.isEmpty || !lastSnapshot.candidates.isEmpty else {
            state = NBInputEngineState()
            return
        }

        var items: [NBCandidateItem] = []
        var seenText = Set<String>()

        // 1. 个人热词与记忆优先置顶（未锁定音节时生效）
        if lockedSyllable == nil {
            let hotHits = NBPersonalLexiconIndex.shared.match(input: rawInput, isT9: isT9)
            for word in hotHits where !seenText.contains(word) {
                seenText.insert(word)
                items.append(NBCandidateItem(word, comment: "记忆", rimeIndex: nil))
            }
        }

        // 2. Rime 原生候选（支持九宫格左侧音节锁定过滤）
        let rimeCandidates = lastSnapshot.candidates
        if isT9, let syl = lockedSyllable {
            let prefixSpace = syl + " "
            var matched: [NBCandidateItem] = []
            var fallback: [NBCandidateItem] = []
            for (idx, c) in rimeCandidates.enumerated() {
                guard !seenText.contains(c.text) else { continue }
                let comment = (c.comment ?? "").trimmingCharacters(in: .whitespaces).lowercased()
                let item = NBCandidateItem(c.text, comment: c.comment, rimeIndex: idx)
                if comment == syl || comment.hasPrefix(prefixSpace) || comment.hasPrefix(syl) {
                    matched.append(item)
                } else {
                    fallback.append(item)
                }
                seenText.insert(c.text)
            }
            items.append(contentsOf: matched)
            if items.count < 6 {
                items.append(contentsOf: fallback.prefix(6 - items.count))
            }
        } else {
            for (idx, c) in rimeCandidates.enumerated() {
                guard !seenText.contains(c.text) else { continue }
                seenText.insert(c.text)
                items.append(NBCandidateItem(c.text, comment: c.comment, rimeIndex: idx))
            }
        }

        // 2.5 常用模糊音轻量补全（无需重编 prism，实时生效）
        if !isT9 && fuzzyPinyinEnabled && items.count < 8 {
            let fuzzyVariants = Self.generateFuzzyVariants(for: rawInput)
            for variant in fuzzyVariants where variant != rawInput {
                let extraHits = NBPersonalLexiconIndex.shared.match(input: variant, isT9: false)
                for word in extraHits where !seenText.contains(word) {
                    seenText.insert(word)
                    items.append(NBCandidateItem(word, comment: "模糊", rimeIndex: nil))
                }
            }
        }

        // 2.6 中文 26 键免切中英混输（带缓存，避免每敲一字母都在主线程阻塞查系统词典）
        if !isT9 && mixedEnglishEnabled && rawInput.count >= 2 && rawInput.count <= 14
            && rawInput.allSatisfy({ $0.isASCII && $0.isLetter }) {
            let lowerRaw = rawInput.lowercased()
            let isRealEnglish: Bool
            if let cached = englishWordCache[lowerRaw] {
                isRealEnglish = cached
            } else {
                let nsRaw = rawInput as NSString
                let range = NSRange(location: 0, length: nsRaw.length)
                let ok = englishChecker.rangeOfMisspelledWord(in: rawInput, range: range, startingAt: 0, wrap: false, language: "en_US").location == NSNotFound
                if englishWordCache.count > 512 { englishWordCache.removeAll(keepingCapacity: true) }
                englishWordCache[lowerRaw] = ok
                isRealEnglish = ok
            }
            if isRealEnglish && !seenText.contains(rawInput) {
                seenText.insert(rawInput)
                let insertPos = min(items.count, items.isEmpty ? 0 : 2)
                items.insert(NBCandidateItem(rawInput, comment: "EN", rimeIndex: nil), at: insertPos)
            } else if !seenText.contains(rawInput) {
                seenText.insert(rawInput)
                items.append(NBCandidateItem(rawInput, comment: "EN", rimeIndex: nil))
            }
        }

        // 3. 九宫格左侧音节栏与可读拼音预览
        var syllables: [String] = []
        var selectedSylIdx: Int? = nil
        var displayPreedit = lastSnapshot.preedit

        if isT9 {
            syllables = extractT9Syllables(rawDigits: rawInput, rimeCandidates: rimeCandidates)
            if let locked = lockedSyllable {
                selectedSylIdx = syllables.firstIndex(of: locked)
            }
            // 用首位候选的 comment 展示人性化拼音（如 "ni hao" 替代纯数字 "64 426"）
            if let firstComment = items.first?.comment, !firstComment.isEmpty, firstComment != "记忆" {
                displayPreedit = firstComment
            } else if let locked = lockedSyllable {
                displayPreedit = locked
            }
        }

        state = NBInputEngineState(
            composingText: displayPreedit,
            candidates: items,
            syllables: syllables,
            selectedSyllableIndex: selectedSylIdx
        )
    }

    private func extractT9Syllables(rawDigits: String, rimeCandidates: [NBRimeCandidate]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()

        // 优先从 Rime 候选词的实际首音节 comment 提取（排序最贴合词频）
        for c in rimeCandidates.prefix(24) {
            guard let comment = c.comment, !comment.isEmpty else { continue }
            if let first = comment.split(separator: " ").first {
                let syl = String(first).lowercased()
                if Self.validSyllables.contains(syl), !seen.contains(syl) {
                    seen.insert(syl)
                    result.append(syl)
                }
            }
            if result.count >= 8 { return result }
        }

        // 再用本地合法拼音表补齐可能被截断的音节
        let clean = rawDigits.filter { Self.t9Map[$0] != nil }
        let maxLen = min(clean.count, 6)
        guard maxLen > 0 else { return result }
        let chars = Array(clean.prefix(maxLen))

        for length in stride(from: maxLen, through: 1, by: -1) {
            var combos = [""]
            for i in 0..<length {
                guard let letters = Self.t9Map[chars[i]] else { break }
                var next: [String] = []
                for prefix in combos {
                    for l in letters { next.append(prefix + l) }
                }
                combos = next
            }
            for c in combos where Self.validSyllables.contains(c) && !seen.contains(c) {
                seen.insert(c)
                result.append(c)
            }
            if result.count >= 8 { break }
        }
        return Array(result.prefix(8))
    }

    private static func generateFuzzyVariants(for raw: String) -> [String] {
        let lower = raw.lowercased()
        guard lower.count >= 2, lower.count <= 16 else { return [] }
        let pairs: [(String, String)] = [
            ("zh", "z"), ("ch", "c"), ("sh", "s"),
            ("ing", "in"), ("eng", "en"), ("ang", "an"),
            ("n", "l"),
        ]
        var results: [String] = []
        for (a, b) in pairs {
            if lower.contains(a) {
                results.append(lower.replacingOccurrences(of: a, with: b))
            } else if lower.contains(b), b.count >= 2 || lower.hasPrefix(b) {
                results.append(lower.replacingOccurrences(of: b, with: a))
            }
            if results.count >= 4 { break }
        }
        return results
    }
}
