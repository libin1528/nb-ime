import UIKit
import NBRime
import Darwin

/// 候选词条目
struct NBCandidateItem: Equatable {
    let text: String
    let comment: String?
    /// 原生候选即使调序也按真实索引确认和学习。个人词、英文直出没有索引。
    let rimeIndex: Int?
    /// 弱匹配只允许手动点选，不能由空格、标点、切换键或听写代选。
    let requiresExplicitSelection: Bool

    init(_ text: String, comment: String? = nil, rimeIndex: Int? = nil, requiresExplicitSelection: Bool = false) {
        self.text = text
        self.comment = comment
        self.rimeIndex = rimeIndex
        self.requiresExplicitSelection = requiresExplicitSelection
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
    var hasMoreCandidates = false
    /// Rime 已确认、仍未上屏的前缀，不属于可编辑的拼音。
    var confirmedPrefix: String = ""
    /// 以下位置均为 composingText 中的 UTF-16 偏移，供 UILabel / TextKit 使用。
    var caretOffset: Int? = nil
    var lockedSyllableRanges: [NSRange] = []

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

    enum Kind: Equatable { case full, initials, prefix }
    struct Hit: Equatable {
        let word: String
        let kind: Kind
    }

    private struct Entry {
        let word: String
        let fullPinyin: String
        let syllableEnds: [Int]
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

        var words: [HotwordLexicon.Entry] = []
        var seen = Set<String>()

        func addCandidate(_ entry: HotwordLexicon.Entry) {
            let term = entry.term
            guard words.count < 400, (2...16).contains(term.count),
                  term.contains(where: \.isLetter), seen.insert(term.lowercased()).inserted else { return }
            words.append(entry)
        }

        // 与设置页共用 ReplaceRule 的解析及归并规则。只有 ~= 的左侧可作额外读音。
        for entry in HotwordLexicon.parse(hotwordsRaw.components(separatedBy: .newlines)).entries {
            addCandidate(entry)
        }

        // memory.md 只收录列表项的名称，例如「- 张三：…」中的「张三」。
        for line in memoryRaw.components(separatedBy: .newlines) {
            var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty || s.hasPrefix("#") { continue }
            if s.hasPrefix("- ") || s.hasPrefix("* ") {
                s = String(s.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            for sep in ["：", ":", "（", "(", "—", " - "] {
                if let r = s.range(of: sep) {
                    let head = String(s[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
                    if head.count >= 2 && head.count <= 10 && !ReplaceRule.isRule(head) {
                        addCandidate(HotwordLexicon.Entry(term: head))
                    }
                    break
                }
            }
        }

        let built = words.flatMap { entry in
            ([entry.term] + entry.aliases).flatMap { Self.buildEntries(word: entry.term, reading: $0) }
        }
        lock.lock()
        entries = built
        lastSignature = sig
        lock.unlock()
    }

    func match(input: String, isT9: Bool) -> [Hit] {
        var key = ""
        var cuts: [Int] = []
        for ch in input.lowercased() {
            if ch == "'" || ch == " " || ch == "’" {
                guard !key.isEmpty, cuts.last != key.utf8.count else { return [] }
                cuts.append(key.utf8.count)
            } else {
                let letter: Character = ch == "ü" ? "v" : ch
                guard letter.isASCII, isT9 ? ("2"..."9").contains(letter) : (letter.isLetter || letter.isNumber)
                else { return [] }
                key.append(letter)
            }
        }
        guard key.utf8.count >= 2 else { return [] }
        lock.lock()
        let snapshot = entries
        lock.unlock()

        var fullHits: [Hit] = []
        var initialHits: [Hit] = []
        var prefixHits: [Hit] = []
        let allowPrefix = key.utf8.count >= 3
        for entry in snapshot {
            let full = isT9 ? entry.t9Full : entry.fullPinyin
            let initCode = isT9 ? entry.t9Initials : entry.initials
            // 全拼显式分界必须落在音节末尾（fan'gan 与 fang'an）。简拼每个字符都是一个音节。
            let fullMatch = full.hasPrefix(key) && cuts.allSatisfy(entry.syllableEnds.contains)
            if fullMatch && full == key {
                fullHits.append(Hit(word: entry.word, kind: .full))
            } else if initCode == key {
                initialHits.append(Hit(word: entry.word, kind: .initials))
            } else if allowPrefix && (fullMatch || initCode.hasPrefix(key)) {
                prefixHits.append(Hit(word: entry.word, kind: .prefix))
            }
        }
        // 同一标准词可对应多个读音，扫完整个索引后再按最强匹配去重、截断。
        var seen = Set<String>()
        var hits: [Hit] = []
        for group in [fullHits, initialHits, prefixHits] {
            for hit in group where seen.insert(hit.word).inserted {
                hits.append(hit)
                if hits.count == 3 { return hits }
            }
        }
        return hits
    }

    private static func buildEntries(word: String, reading: String) -> [Entry] {
        // 保留整段汉字供系统按上下文转写多音字，避免「学校AI」的末音与英文粘连。
        let source = reading.replacingOccurrences(
            of: #"(?<=\p{Han})(?=[A-Za-z0-9])|(?<=[A-Za-z0-9])(?=\p{Han})"#,
            with: " ", options: .regularExpression
        )
        let mutable = NSMutableString(string: source) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        let latin = (mutable as String).lowercased()
        // 去声调前识别 ü，保留原有 u 拼法，同时支持标准键位 v。
        let withV = String(latin.map { "üǖǘǚǜ".contains($0) ? "v" : $0 })
        return (withV == latin ? [latin] : [withV, latin]).compactMap { variant in
            let tokens = variant.folding(options: .diacriticInsensitive, locale: nil)
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
            guard !tokens.isEmpty else { return nil }
            var full = ""
            var ends: [Int] = []
            for token in tokens {
                full += token
                ends.append(full.utf8.count)
            }
            let initials = String(tokens.compactMap(\.first))
            return Entry(word: word, fullPinyin: full, syllableEnds: ends, initials: initials,
                         t9Full: toT9(full), t9Initials: toT9(initials))
        }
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
            default: out.append(ch)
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

    private var pageSize: Int { isT9 ? 48 : 36 }
    private var schemaId: String { isT9 ? "nb_t9" : "nb_pinyin" }

    private(set) var state = NBInputEngineState()
    private var lastSnapshot = NBRimeSnapshot()
    // 只保留尚未上屏的分段选择。重新开库后按文字和读音核对，不能沿用原来的候选下标。
    private struct SelectedPart {
        let raw: String
        let choice: NBCandidateItem
        let prefix: String
    }
    private var selectedParts: [SelectedPart] = []
    private var lockedSyllables: [String] = []
    // 记录点选时已输入的原码长度。简拼和全拼可混用，不能用读音长度反推。
    private var lockInputLengths: [Int] = []
    private var t9Choices = T9Choices()
    // 下标按尚未确认的原码计数，值为预编辑串中的显示位置。nil 表示未手动移动过光标。
    private var caretStops: [Int] = []
    private var editingIndex: Int?
    private let englishChecker = UITextChecker()
    private var englishWordCache: [String: Bool] = [:]

    init(isT9: Bool) {
        self.isT9 = isT9
    }

    private var lastErrorTag: String?
    private var directories: (sharedPath: String, userPath: String)?

    // LevelDB 从选方案起就持续持有写锁。两种中文布局共用扩展私有库，
    // 只有旧版词频的首次迁移读取 App Group，热词和个人记忆仍沿用共享存储。
    private static let privateUserDirectory: URL? = {
        let files = FileManager.default
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RimeUserData", isDirectory: true)
        let cache = files.urls(for: .cachesDirectory, in: .userDomainMask).first
        let legacyCache = cache?.appendingPathComponent("RimeUserData", isDirectory: true)
        let fallback = cache?.appendingPathComponent("RimePrivateFallback", isDirectory: true)
        if let support {
            do {
                try files.createDirectory(at: support, withIntermediateDirectories: true)
                let group = NBSharedStore.containerURL.appendingPathComponent("RimeUserData", isDirectory: true)
                try migrateUserDictionary(to: support, from: [group, legacyCache, fallback].compactMap { $0 })
                return support
            } catch {
                // 旧版仍在写入或拷贝失败时，不让 Rime 在目标位置建空库。下次启动可再迁移。
            }
        }
        guard let fallback, (try? files.createDirectory(at: fallback, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        return fallback
    }()

    private static func migrateUserDictionary(to directory: URL, from oldDirectories: [URL]) throws {
        let files = FileManager.default
        let name = "nb_pinyin.userdb"
        let target = directory.appendingPathComponent(name, isDirectory: true)
        guard !files.fileExists(atPath: target.path),
              let source = oldDirectories.map({ $0.appendingPathComponent(name, isDirectory: true) })
                .first(where: { files.fileExists(atPath: $0.appendingPathComponent("CURRENT").path) }) else { return }
        // 只查询锁状态，不在共享目录上加锁、启动 Rime 或删除原库。
        guard NBRimeSession.userDictionaryAvailable(at: source) else { throw CocoaError(.fileReadUnknown) }
        let staging = directory.appendingPathComponent(".migration-\(UUID().uuidString)", isDirectory: true)
        do {
            try files.copyItem(at: source, to: staging)
            try files.moveItem(at: staging, to: target)
        } catch {
            try? files.removeItem(at: staging)
            if !files.fileExists(atPath: target.path) { throw error }
        }
    }

    private static func resolveDirectories() -> (sharedPath: String, userPath: String)? {
        guard let sharedURL = Bundle.main.url(forResource: "RimeData", withExtension: nil),
              let userURL = privateUserDirectory else { return nil }
        return (sharedURL.path, userURL.path)
    }

    /// 后台异步预热 librime，彻底消除切换到补充键盘后的首键卡顿
    static func prewarmAsync(isT9: Bool) {
        guard let dirs = resolveDirectories() else { return }
        let schema = isT9 ? "nb_t9" : "nb_pinyin"
        NBRimeSession.shared.prewarmAsync(sharedDataDir: dirs.sharedPath, userDataDir: dirs.userPath, schemaId: schema)
    }

    private func ensureReady() -> Bool {
        guard let dirs = directories ?? Self.resolveDirectories() else {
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
        directories = dirs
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
        if !isT9, let index = editingIndex {
            editPending(at: index, inserting: Character(scalar))
            return nil
        }
        let result = NBRimeSession.shared.processKey(Int32(scalar.value), maxCandidates: pageSize)
        lastSnapshot = result.snapshot
        if isT9, result.snapshot.committed == nil { preserveT9Selection() }
        rebuildState()
        return result.snapshot.committed
    }

    func handleBackspace() -> Bool {
        guard state.isComposing else { return false }
        if let length = lockInputLengths.last, lastSnapshot.rawInput.count <= length {
            removeT9Locks(from: lockedSyllables.count - 1)
            rebuildState()
            return true
        }
        if !isT9, let index = editingIndex, caretStops.count > 1 {
            if index > 0 { editPending(at: index, inserting: nil) }
            return true
        }
        guard !lastSnapshot.rawInput.isEmpty, ensureReady() else {
            reset()
            return true
        }
        // 待选尾串删完后可以再次退格撤回已选段，光标回到该段拼音末尾。
        editingIndex = nil
        // 内部分隔不占一次退格。用户主动键入的分词符 ' 仍可单独删除。
        if isT9, lastSnapshot.rawInput.dropLast().last == " ",
           let shorter = NBRimeSession.shared.replaceInput(
               String(lastSnapshot.rawInput.dropLast(2)), after: lastSnapshot, maxCandidates: pageSize
           ) {
            lastSnapshot = shorter
            preserveT9Selection()
            rebuildState()
            return true
        }
        // X11 XK_BackSpace = 0xff08
        let result = NBRimeSession.shared.processKey(0xff08, maxCandidates: pageSize)
        lastSnapshot = result.snapshot
        if isT9 { preserveT9Selection() }
        rebuildState()
        // 本次退格始于组字区，绝不继续删除宿主已有文字。
        return true
    }

    func selectCandidate(at index: Int) -> String? {
        guard state.candidates.indices.contains(index) else { return nil }
        let chosen = state.candidates[index]
        guard let rimeIdx = chosen.rimeIndex else {
            reset()
            return chosen.text
        }
        guard ensureReady() else { return nil }
        let snap = NBRimeSession.shared.selectCandidate(at: rimeIdx, maxCandidates: pageSize, matching: lastSnapshot)
        // 分段选字时 committed 为空，Rime 仍持有已确认的字和后续拼音。
        guard snap.committed != nil || !snap.rawInput.isEmpty else { return nil }
        if snap.committed != nil || snap.confirmedPrefix != lastSnapshot.confirmedPrefix {
            if snap.committed == nil && snap.confirmedPrefix.count > lastSnapshot.confirmedPrefix.count {
                selectedParts.append(SelectedPart(raw: lastSnapshot.rawInput, choice: chosen, prefix: snap.confirmedPrefix))
            }
            lockedSyllables.removeAll()
            lockInputLengths.removeAll()
            editingIndex = nil
        }
        lastSnapshot = snap
        rebuildState()
        return snap.committed
    }

    /// 在尾部追加，不能重排已经显示的个人词、英文候选或改变其对应索引。
    func loadMoreCandidates(pages: Int = 1) {
        guard state.hasMoreCandidates else { return }
        let previousCount = lastSnapshot.candidates.count
        let next = NBRimeSession.shared.moreCandidates(after: lastSnapshot, count: pageSize * pages)
        guard next.candidates.count > previousCount else {
            state.hasMoreCandidates = false
            return
        }
        lastSnapshot = next
        var seen = Set(state.candidates.map(\.text))
        for c in next.candidates.dropFirst(previousCount) {
            guard !isT9 || t9Choices.include(c, locks: lockedSyllables), seen.insert(c.text).inserted else { continue }
            state.candidates.append(NBCandidateItem(c.text, comment: c.comment, rimeIndex: c.index))
        }
        state.hasMoreCandidates = next.hasMoreCandidates
        if isT9 { updateT9Display() }
    }

    func selectSyllable(at index: Int) {
        guard isT9, state.syllables.indices.contains(index) else { return }
        let syl = state.syllables[index]
        // 完整读音已选定时，左栏改为末音的备选，再点当前项即可撤销。
        if state.selectedSyllableIndex != nil {
            if state.selectedSyllableIndex == index {
                removeT9Locks(from: lockedSyllables.count - 1)
            } else {
                lockedSyllables[lockedSyllables.count - 1] = syl
                lockInputLengths[lockInputLengths.count - 1] = lastSnapshot.rawInput.count
            }
        } else {
            lockedSyllables.append(syl)
            lockInputLengths.append(lastSnapshot.rawInput.count)
        }
        rebuildState()
    }

    @discardableResult
    func reopenSyllable(at index: Int) -> Bool {
        guard isT9, lockedSyllables.indices.contains(index) else { return false }
        // 后续切分依赖这一段，保留原码，仅撤销从这里开始的读音限定。
        removeT9Locks(from: index)
        rebuildState()
        return true
    }

    @discardableResult
    func setCompositionCaret(at offset: Int) -> Bool {
        guard !isT9, !caretStops.isEmpty else { return false }
        // 自动插入的分词空格不占原码位置，显式的分词符占一位。
        let i = caretStops.lastIndex(where: { $0 <= offset }) ?? 0
        editingIndex = i
        state.caretOffset = caretStops[i]
        return true
    }

    @discardableResult
    func moveCompositionCaret(by delta: Int) -> Bool {
        guard !isT9, !caretStops.isEmpty else { return false }
        let last = caretStops.count - 1
        let current = editingIndex ?? last
        let next = current + max(-current, min(delta, last - current))
        editingIndex = next
        state.caretOffset = caretStops[next]
        return true
    }

    /// 清空撤销只需原码。后台恢复还要重新建立未上屏的已选段、锁音和光标。
    func makeCompositionRestore(includingSelectedParts: Bool = false) -> (() -> Void)? {
        let raw = lastSnapshot.rawInput
        guard !raw.isEmpty, includingSelectedParts || lastSnapshot.confirmedPrefix.isEmpty else { return nil }
        let parts = selectedParts
        let locks = lockedSyllables
        let lengths = lockInputLengths
        let cursor = editingIndex
        // 后页才出现的低频音需要重取到原位置。普通撤销只读首屏。
        let count = locks.isEmpty ? pageSize : max(pageSize, lastSnapshot.candidates.count)
        return { [weak self] in
            guard let self, !self.state.isComposing, self.ensureReady(), NBRimeSession.shared.rawInput().isEmpty else { return }
            let session = NBRimeSession.shared
            var current: NBRimeSnapshot?
            for part in parts {
                let limit = max(self.pageSize, (part.choice.rimeIndex ?? 0) + 1)
                guard let list = session.replaceInput(part.raw, after: current, maxCandidates: limit),
                      let candidate = list.candidates.first(where: {
                          $0.text == part.choice.text && $0.comment == part.choice.comment
                      }) else { break }
                let next = session.selectCandidate(at: candidate.index, maxCandidates: count, matching: list)
                guard next.committed == nil, next.confirmedPrefix == part.prefix else { break }
                current = next
            }
            // 原先选过的字已不匹配时，宁可让用户重新选字，也不代为提交错误候选。
            if current?.confirmedPrefix != parts.last?.prefix {
                session.clearComposition()
                current = nil
            }
            if current?.rawInput != raw {
                current = session.replaceInput(raw, after: current, maxCandidates: count)
            }
            guard let snap = current else {
                session.clearComposition()
                return
            }
            self.selectedParts = parts
            self.lastSnapshot = snap
            self.lockedSyllables = locks
            self.lockInputLengths = lengths
            self.editingIndex = cursor
            self.rebuildState()
        }
    }

    func commitRaw() -> String? {
        guard state.isComposing else { return nil }
        // 分段后 get_input 仍是整串原码，显式回车只把未选部分还原。
        let text = lastSnapshot.confirmedPrefix.isEmpty
            ? lastSnapshot.rawInput.replacingOccurrences(of: " ", with: "")
            : lastSnapshot.preedit.replacingOccurrences(of: " ", with: "")
        reset()
        return text.isEmpty ? nil : text
    }

    func reset() {
        selectedParts.removeAll()
        lockedSyllables.removeAll()
        lockInputLengths.removeAll()
        t9Choices = T9Choices()
        editingIndex = nil
        caretStops.removeAll()
        lastSnapshot = NBRimeSnapshot()
        state = NBInputEngineState()
        NBRimeSession.shared.clearComposition()
    }

    // MARK: - 组装候选词、T9 音节筛选与个人词调序

    private func rebuildState() {
        let rawInput = lastSnapshot.rawInput
        let hasConfirmedText = !lastSnapshot.confirmedPrefix.isEmpty
        while let part = selectedParts.last, !lastSnapshot.confirmedPrefix.hasPrefix(part.prefix) {
            selectedParts.removeLast()
        }
        t9Choices = T9Choices()
        guard !rawInput.isEmpty || !lastSnapshot.preedit.isEmpty || !lastSnapshot.candidates.isEmpty else {
            lockedSyllables.removeAll()
            lockInputLengths.removeAll()
            editingIndex = nil
            caretStops.removeAll()
            state = NBInputEngineState()
            return
        }

        var items: [NBCandidateItem] = []
        var seenText = Set<String>()

        // 按完整的读音序列过滤，再按候选文本去重。ni 不能把 ning 混进来。
        for c in lastSnapshot.candidates {
            guard !isT9 || t9Choices.include(c, locks: lockedSyllables), seenText.insert(c.text).inserted else { continue }
            items.append(NBCandidateItem(c.text, comment: c.comment, rimeIndex: c.index))
        }

        // 已确认的文字和显式选音是硬约束。整串匹配不能绕过这些约束。
        if !hasConfirmedText && lockedSyllables.isEmpty {
            mergeSuggestions(into: &items, seen: &seenText, raw: rawInput)
        }

        state = NBInputEngineState(
            composingText: lastSnapshot.preedit.isEmpty ? rawInput : lastSnapshot.preedit,
            candidates: items,
            hasMoreCandidates: lastSnapshot.hasMoreCandidates,
            confirmedPrefix: lastSnapshot.confirmedPrefix
        )
        if isT9 { updateT9Display() } else { updateCaretStops() }
    }

    /// 仅在原码改变时合并一次。分页沿用原始索引，只向尾部追加。
    private func mergeSuggestions(into items: inout [NBCandidateItem], seen: inout Set<String>, raw: String) {
        let lexicon = NBPersonalLexiconIndex.shared
        let hits = lexicon.match(input: raw, isT9: isT9)
        let nativeCount = items.count
        // 完整的引擎首选包含用户学习结果，不能被同音专名覆盖。原码只转换了一半时，
        // 可以优先给完整的个人词，例如带英文的专有名词。
        var position = lastSnapshot.hasUnconvertedTail ? 0 : min(1, nativeCount)
        for hit in hits where hit.kind == .full {
            let item: NBCandidateItem
            if seen.insert(hit.word).inserted {
                item = NBCandidateItem(hit.word, comment: "记忆")
            } else {
                guard let index = items.firstIndex(where: { $0.text == hit.word }), index >= position else { continue }
                item = items.remove(at: index)
            }
            items.insert(item, at: position)
            position += 1
        }

        // 保住前三项中文候选。简拼和前缀不能覆盖 Rime 的同文候选，也不自动上屏。
        var suggestionIndex = max(position, min(3, items.count))
        for hit in hits where hit.kind != .full && seen.insert(hit.word).inserted {
            let item = NBCandidateItem(hit.word, comment: hit.kind == .initials ? "简拼" : "补全",
                                       requiresExplicitSelection: true)
            items.insert(item, at: suggestionIndex)
            suggestionIndex += 1
        }

        if !isT9 && mixedEnglishEnabled && (2...14).contains(raw.utf8.count)
            && raw.allSatisfy({ $0.isASCII && $0.isLetter }) && seen.insert(raw).inserted {
            let word = isEnglishWord(raw)
            // 没有中文解码时保留原码入口。短英文与合法拼音重合时让出常用汉字。
            let index: Int
            if nativeCount == 0 || (word && lastSnapshot.hasUnconvertedTail) {
                index = position
            } else if word {
                index = max(suggestionIndex, min(items.count, raw.count <= 3 ? 5 : 3))
            } else {
                index = items.count
            }
            items.insert(NBCandidateItem(raw, comment: "EN"), at: index)
        }

        if !isT9 && fuzzyPinyinEnabled && items.count < 8 && !raw.contains("'") {
            for variant in Self.generateFuzzyVariants(for: raw) {
                for hit in lexicon.match(input: variant, isT9: false)
                    where hit.kind == .full && seen.insert(hit.word).inserted {
                    items.append(NBCandidateItem(hit.word, comment: "模糊", requiresExplicitSelection: true))
                }
            }
        }
    }

    private func isEnglishWord(_ raw: String) -> Bool {
        let key = raw.lowercased()
        if let cached = englishWordCache[key] { return cached }
        let range = NSRange(location: 0, length: raw.utf16.count)
        let result = englishChecker.rangeOfMisspelledWord(
            in: raw, range: range, startingAt: 0, wrap: false, language: "en_US"
        ).location == NSNotFound
        if englishWordCache.count >= 512 { englishWordCache.removeAll(keepingCapacity: true) }
        englishWordCache[key] = result
        return result
    }

    // MARK: - 九键分段选音

    /// 如 45 选 guan、li 后输入 6，Rime 可能把 56 重切为 lo。
    /// 先看补充页中是否仍有原音，确实找不到再用内部分隔保住已选段。
    private func preserveT9Selection() {
        guard let boundary = lockInputLengths.last, !lastSnapshot.rawInput.isEmpty else { return }
        var validDepth = 0
        func findMatch(maxExtraPages: Int) -> Bool {
            func matches(_ candidate: NBRimeCandidate) -> Bool {
                guard let hint = candidate.comment else { return false }
                let sounds = hint.split(maxSplits: lockedSyllables.count, whereSeparator: { $0.isWhitespace || $0 == "'" })
                for i in lockedSyllables.indices {
                    guard i < sounds.count, sounds[i] == lockedSyllables[i] else { return false }
                    validDepth = max(validDepth, i + 1)
                }
                return true
            }
            if lastSnapshot.candidates.contains(where: matches) { return true }
            // 低频读音会落到十多页以后。逐步扩大查询，找到首个匹配即停。
            var pages = 2
            while lastSnapshot.hasMoreCandidates, pages <= maxExtraPages {
                let before = lastSnapshot.candidates.count
                let next = NBRimeSession.shared.moreCandidates(after: lastSnapshot, count: pageSize * pages)
                guard next.candidates.count > before else { return false }
                lastSnapshot = next
                if next.candidates.dropFirst(before).contains(where: matches) { return true }
                pages *= 2
            }
            return false
        }
        var raw = lastSnapshot.rawInput
        guard boundary > 0, boundary <= raw.count else { return }
        let cut = raw.index(raw.startIndex, offsetBy: boundary)
        let canSplit = cut < raw.endIndex && raw[cut].isNumber && raw[raw.index(before: cut)].isNumber
        if findMatch(maxExtraPages: canSplit ? 2 : 8) { return }
        if canSplit {
            let original = lastSnapshot
            let depth = validDepth
            raw.insert(" ", at: cut)
            if let separated = NBRimeSession.shared.replaceInput(raw, after: original, maxCandidates: pageSize) {
                lastSnapshot = separated
                validDepth = 0
                if findMatch(maxExtraPages: 8) { return }
                if validDepth <= depth, let restored = NBRimeSession.shared.replaceInput(
                    original.rawInput, after: lastSnapshot, maxCandidates: original.candidates.count
                ) {
                    lastSnapshot = restored
                    validDepth = depth
                }
            }
        }
        // 单音补全（如 25 的 a li）可能只在输入末尾成立。分词后仍无此音时，
        // 只放开词库不再支持的尾部，保留仍能选字的最长读音前缀。
        lockedSyllables.removeSubrange(validDepth...)
        lockInputLengths.removeSubrange(validDepth...)
    }

    private func removeT9Locks(from index: Int) {
        guard lockedSyllables.indices.contains(index) else { return }
        let removed = Set(lockInputLengths[index...])
        lockedSyllables.removeSubrange(index...)
        lockInputLengths.removeSubrange(index...)
        // 只移除失去锁音约束的内部边界，显式分词和已确认前缀不变。
        let raw = lastSnapshot.rawInput
        guard raw.contains(" ") else { return }
        let compact = String(raw.enumerated().compactMap { position, ch in
            ch == " " && removed.contains(position) && position != lockInputLengths.last ? nil : ch
        })
        if compact != raw, let next = NBRimeSession.shared.replaceInput(compact, after: lastSnapshot, maxCandidates: pageSize) {
            lastSnapshot = next
            preserveT9Selection()
        }
    }

    /// 与候选同一遍读取注释，只列能实际选到的读音。续页只检查新增项。
    private struct T9Choices {
        private(set) var next: [String] = []
        private(set) var alternatives: [String] = []

        mutating func include(_ candidate: NBRimeCandidate, locks: [String]) -> Bool {
            guard let comment = candidate.comment else { return locks.isEmpty }
            let depth = locks.count
            let sounds = comment.split(maxSplits: depth + 1, whereSeparator: { $0.isWhitespace || $0 == "'" })
            for i in locks.indices {
                guard i < sounds.count else { return false }
                if i == depth - 1 {
                    let sound = String(sounds[i])
                    if !alternatives.contains(sound) { alternatives.append(sound) }
                }
                guard sounds[i] == locks[i] else { return false }
            }
            if sounds.count > depth {
                let sound = String(sounds[depth])
                if !next.contains(sound) { next.append(sound) }
            }
            return true
        }
    }

    private func updateT9Display() {
        // 补页和重新分词在按键时一次完成，刷新显示不改变锁音。
        if t9Choices.next.isEmpty, let last = lockedSyllables.last {
            state.syllables = t9Choices.alternatives
            if !state.syllables.contains(last) { state.syllables.append(last) }
            state.selectedSyllableIndex = state.syllables.firstIndex(of: last)
        } else {
            state.syllables = t9Choices.next
            state.selectedSyllableIndex = nil
        }
        let confirmed = lastSnapshot.confirmedPrefix
        let remaining = lastSnapshot.preedit.dropFirst(confirmed.count)
        let hint = state.candidates.first(where: { $0.rimeIndex != nil })?.comment ?? lockedSyllables.joined(separator: " ")
        guard !hint.isEmpty else { return }
        let prefix = confirmed.isEmpty ? "" : confirmed + " "
        state.composingText = prefix + hint + "  ·  " + remaining
        // 读音来自已匹配的前缀，剩余的推断拼音和数字不作为已锁定段。
        var start = prefix.utf16.count
        state.lockedSyllableRanges = lockedSyllables.map { sound in
            let length = sound.utf16.count
            defer { start += length + 1 }
            return NSRange(location: start, length: length)
        }
    }

    // MARK: - 26 键局部编辑

    private func updateCaretStops() {
        let prefix = lastSnapshot.confirmedPrefix
        let pending = state.composingText.dropFirst(prefix.count)
        let raw = lastSnapshot.rawInput
        let suffix = pending.filter { $0 != " " }
        guard raw.hasSuffix(suffix), !prefix.isEmpty || raw == suffix else {
            caretStops.removeAll()
            editingIndex = nil
            return
        }
        let start = prefix.utf16.count
        caretStops = [start]
        for (i, code) in pending.utf16.enumerated() where code != 32 {
            caretStops.append(start + i + 1)
        }
        let last = caretStops.count - 1
        if let index = editingIndex { editingIndex = min(index, last) }
        state.caretOffset = caretStops[editingIndex ?? last]
    }

    private func editPending(at index: Int, inserting character: Character?) {
        guard caretStops.indices.contains(index) else { return }
        var raw = lastSnapshot.rawInput
        let offset = raw.count - (caretStops.count - 1) + index
        let position = raw.index(raw.startIndex, offsetBy: offset)
        if let character {
            // 避免首位、连续分词符触发原码上屏或破坏已确认段。
            if character == "'" && (index == 0 || raw[..<position].last == "'" || raw[position...].first == "'") { return }
            raw.insert(character, at: position)
        } else {
            guard index > 0 else { return }
            // 删空一个音节时一并移除悬空的分词符，避免把 'an 的引号当成已确认的文字。
            let previous = raw.index(before: position)
            let orphan = raw[position...].first == "'" && (index == 1 || raw[..<previous].last == "'")
            raw.removeSubrange(previous..<(orphan ? raw.index(after: position) : position))
            if raw.isEmpty { reset(); return }
        }
        guard let snap = NBRimeSession.shared.replaceInput(raw, after: lastSnapshot, maxCandidates: pageSize) else { return }
        editingIndex = index + (character == nil ? -1 : 1)
        lastSnapshot = snap
        rebuildState()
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
