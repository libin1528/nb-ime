import Foundation
import Rime
import Darwin

/// 单条 Rime 候选词
public struct NBRimeCandidate: Equatable, Sendable {
    public let text: String
    public let comment: String?
    /// 原生候选的绝对索引。前端去重、筛选或重排后，仍以此值选词。
    public let index: Int

    public init(text: String, comment: String? = nil, index: Int = 0) {
        self.text = text
        self.comment = comment
        self.index = index
    }
}

/// Rime 当前组字与候选快照
public struct NBRimeSnapshot: Equatable, Sendable {
    public let preedit: String
    public let candidates: [NBRimeCandidate]
    public let committed: String?
    public let rawInput: String
    public let confirmedPrefix: String
    public let hasMoreCandidates: Bool
    /// 当前高亮的转换段之后是否还有原码。例如 wifi 只转换了首字母 w。
    public fileprivate(set) var hasUnconvertedTail = false
    // 仅同一轮组字可续取，即使重打了完全相同的拼音也不复用旧候选。
    fileprivate var revision: UInt64 = 0

    public init(
        preedit: String = "", candidates: [NBRimeCandidate] = [], committed: String? = nil,
        rawInput: String = "", confirmedPrefix: String = "", hasMoreCandidates: Bool = false
    ) {
        self.preedit = preedit
        self.candidates = candidates
        self.committed = committed
        self.rawInput = rawInput
        self.confirmedPrefix = confirmedPrefix
        self.hasMoreCandidates = hasMoreCandidates
    }
}

/// 封装 librime C API 的轻量单例会话，专供 iOS 键盘扩展与 macOS 预编译/测试使用。
/// 所有 C API 调用均串行化在锁内，且支持懒加载与内存紧张时优雅卸载。
public final class NBRimeSession {
    public static let shared = NBRimeSession()

    private let lock = NSLock()
    private let prewarmQueue = DispatchQueue(label: "io.clawling.nbime.rime.prewarm", qos: .userInitiated)
    private var api: UnsafeMutablePointer<RimeApi>?
    private var sessionId: RimeSessionId = 0
    private var isInitialized = false
    private var currentSchema: String = ""
    private var revision: UInt64 = 0
    private var prewarmGeneration: UInt64 = 0
    private var primaryDirectory: String?
    private var temporaryDirectory: URL?

    private init() {}

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isInitialized && sessionId != 0
    }

    /// 只给本次预热新建的空会话选方案。排队中的旧预热不得切换前台已使用的方案。
    public func prewarmAsync(sharedDataDir: String, userDataDir: String, schemaId: String, completion: ((Bool) -> Void)? = nil) {
        lock.lock()
        let generation = prewarmGeneration
        lock.unlock()
        prewarmQueue.async {
            self.lock.lock()
            let ok: Bool
            if generation != self.prewarmGeneration {
                ok = false
            } else if self.isInitialized && self.sessionId != 0 {
                ok = self.currentSchema == schemaId
            } else {
                ok = self.startLocked(sharedDataDir: sharedDataDir, userDataDir: userDataDir, fullDeploy: false)
                    && self.selectSchemaLocked(schemaId)
            }
            self.lock.unlock()
            completion?(ok)
        }
    }

    /// 启动 librime：
    /// - sharedDataDir: 只读预编译数据目录（App Bundle 中的 RimeData，含 build/*.bin）
    /// - userDataDir: 可写用户词频目录。iOS 键盘使用扩展私有容器，避免锁住 App Group。
    /// - fullDeploy: iOS 键盘扩展应传 false（直接读取预编译二进制，毫秒启动且极低内存）；
    ///               macOS 预编译工具传 true 以生成 build/*.bin。
    public func start(sharedDataDir: String, userDataDir: String, fullDeploy: Bool = false) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return startLocked(sharedDataDir: sharedDataDir, userDataDir: userDataDir, fullDeploy: fullDeploy)
    }

    /// LevelDB 退出后仍保留 LOCK 文件。只在本进程没有打开该库时查询，避免关闭
    /// 同一文件的描述符导致本进程已持有的 POSIX 锁一并释放。
    public static func userDictionaryAvailable(at database: URL) -> Bool {
        let fd = open(database.appendingPathComponent("LOCK").path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return errno == ENOENT }
        defer { close(fd) }
        var query = flock()
        query.l_type = Int16(F_WRLCK)
        query.l_whence = Int16(SEEK_SET)
        return fcntl(fd, F_GETLK, &query) == 0 && query.l_type == F_UNLCK
    }

    private func startLocked(sharedDataDir: String, userDataDir: String, fullDeploy: Bool) -> Bool {
        if isInitialized, sessionId != 0 {
            return true
        }
        let files = FileManager.default
        try? files.createDirectory(atPath: userDataDir, withIntermediateDirectories: true)
        if fullDeploy {
            return initializeLocked(sharedDataDir: sharedDataDir, userDataDir: userDataDir, fullDeploy: true)
        }
        // 两个扩展进程同时开库会触发 librime 的恢复流程，把正在使用的库改名为 .old。
        // 私有目录仅在检查和打开期间互斥，create_session 后由 LevelDB 自己管理锁。
        let gate = open(userDataDir, O_RDONLY | O_DIRECTORY | O_EXLOCK | O_NONBLOCK)
        if gate >= 0 {
            defer { close(gate) }
            let db = URL(fileURLWithPath: userDataDir).appendingPathComponent("nb_pinyin.userdb")
            if Self.userDictionaryAvailable(at: db) {
                guard initializeLocked(sharedDataDir: sharedDataDir, userDataDir: userDataDir, fullDeploy: false) else {
                    return false
                }
                primaryDirectory = userDataDir
                return true
            }
        }
        // 不等另一个键盘、不复制活跃库。临时学习仅本会话有效，关停后重新尝试主库。
        let scratch = files.temporaryDirectory.appendingPathComponent("nb-rime-\(UUID().uuidString)", isDirectory: true)
        guard (try? files.createDirectory(at: scratch, withIntermediateDirectories: false)) != nil else { return false }
        guard initializeLocked(sharedDataDir: sharedDataDir, userDataDir: scratch.path, fullDeploy: false) else {
            try? files.removeItem(at: scratch)
            return false
        }
        temporaryDirectory = scratch
        return true
    }

    private func initializeLocked(sharedDataDir: String, userDataDir: String, fullDeploy: Bool) -> Bool {

        guard let rimeApi = rime_get_api() else {
            return false
        }
        self.api = rimeApi

        var traits = RimeTraits()
        traits.data_size = Int32(MemoryLayout<RimeTraits>.size - MemoryLayout<Int32>.size)

        let prebuiltDir = (sharedDataDir as NSString).appendingPathComponent("build")
        let stagingDir = (userDataDir as NSString).appendingPathComponent("build")

        let success: Bool = sharedDataDir.withCString { sharedCStr in
            userDataDir.withCString { userCStr in
                prebuiltDir.withCString { prebuiltCStr in
                    stagingDir.withCString { stagingCStr in
                        "".withCString { emptyLogCStr in
                            "NBIME".withCString { distName in
                                "nbime".withCString { distCode in
                                    "1.0".withCString { distVer in
                                        "nbime.rime".withCString { appName in
                                            traits.shared_data_dir = sharedCStr
                                            traits.user_data_dir = userCStr
                                            traits.prebuilt_data_dir = prebuiltCStr
                                            traits.staging_dir = stagingCStr
                                            traits.log_dir = emptyLogCStr
                                            traits.distribution_name = distName
                                            traits.distribution_code_name = distCode
                                            traits.distribution_version = distVer
                                            traits.app_name = appName
                                            traits.min_log_level = 3 // FATAL only

                                            rimeApi.pointee.setup(&traits)
                                            rimeApi.pointee.initialize(&traits)
                                            if fullDeploy {
                                                _ = rimeApi.pointee.start_maintenance(true)
                                                rimeApi.pointee.join_maintenance_thread()
                                            }
                                            return true
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        guard success else { return false }

        let sid = rimeApi.pointee.create_session()
        guard sid != 0 else {
            rimeApi.pointee.finalize()
            return false
        }

        self.sessionId = sid
        self.isInitialized = true
        self.currentSchema = ""
        revision &+= 1
        return true
    }

    public func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        // 即使尚未启动，也要使已入队的预热失效，避免扩展挂起前重新打开用户库。
        prewarmGeneration &+= 1
        guard isInitialized, let rimeApi = api else { return }
        if sessionId != 0 {
            _ = rimeApi.pointee.destroy_session(sessionId)
            sessionId = 0
        }
        rimeApi.pointee.finalize()
        isInitialized = false
        currentSchema = ""
        primaryDirectory = nil
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
            self.temporaryDirectory = nil
        }
    }

    public func selectSchema(_ schemaId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return selectSchemaLocked(schemaId)
    }

    private func selectSchemaLocked(_ schemaId: String) -> Bool {
        guard isInitialized, sessionId != 0, let rimeApi = api else { return false }
        if currentSchema == schemaId { return true }
        // 切方案也会短暂关闭再打开同一个用户库，保护这段间隙。
        let gate = primaryDirectory.map { open($0, O_RDONLY | O_DIRECTORY | O_EXLOCK) } ?? -1
        guard primaryDirectory == nil || gate >= 0 else { return false }
        defer { if gate >= 0 { close(gate) } }
        let ok = schemaId.withCString { cstr in
            rimeApi.pointee.select_schema(sessionId, cstr)
        }
        if ok {
            currentSchema = schemaId
            revision &+= 1
        }
        return ok
    }

    /// 模拟单键输入（ASCII 字符或 X11 KeySym，例如 0xff08 BackSpace, 0xff0d Return, 0xff1b Escape）
    public func processKey(_ keycode: Int32, mask: Int32 = 0, maxCandidates: Int = 32) -> (handled: Bool, snapshot: NBRimeSnapshot) {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized, sessionId != 0, let rimeApi = api else {
            return (false, NBRimeSnapshot())
        }
        let handled = rimeApi.pointee.process_key(sessionId, keycode, mask)
        revision &+= 1
        let snap = readSnapshotLocked(rimeApi: rimeApi, maxCandidates: maxCandidates)
        return (handled, snap)
    }

    /// 一次替换原码，保留分段选字和全串候选。直接移动 Rime 的光标会把候选截到光标左侧，
    /// 而模拟退格会先撤销已选字。编辑仅允许基于当前快照，撤销清空仅允许在空会话执行。
    public func replaceInput(_ input: String, after snapshot: NBRimeSnapshot?, maxCandidates: Int) -> NBRimeSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized, sessionId != 0, let rimeApi = api,
              let setInput = rimeApi.pointee.set_input, !input.utf8.contains(0) else { return nil }
        let current = rawInputLocked(rimeApi)
        if let snapshot {
            guard snapshot.revision == revision, current == snapshot.rawInput else { return nil }
        } else if !current.isEmpty {
            return nil
        }
        guard input.withCString({ setInput(sessionId, $0) }) else { return nil }
        revision &+= 1
        return readSnapshotLocked(rimeApi: rimeApi, maxCandidates: maxCandidates, consumeCommit: false)
    }

    /// 选中全局第 index 个候选词（跨页自动计算，直接由 librime select_candidate 处理）
    public func selectCandidate(at index: Int, maxCandidates: Int = 32, matching snapshot: NBRimeSnapshot? = nil) -> NBRimeSnapshot {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized, sessionId != 0, let rimeApi = api else {
            return NBRimeSnapshot()
        }
        // 关闭重开后，即使原码相同也不能用旧页里的下标选词。
        if let snapshot, snapshot.revision != revision || snapshot.rawInput != rawInputLocked(rimeApi) {
            return NBRimeSnapshot()
        }
        guard index >= 0, index <= Int(Int32.max), rimeApi.pointee.select_candidate(sessionId, index) else {
            return readSnapshotLocked(rimeApi: rimeApi, maxCandidates: maxCandidates, consumeCommit: false)
        }
        revision &+= 1
        return readSnapshotLocked(rimeApi: rimeApi, maxCandidates: maxCandidates)
    }

    /// 续读当前组字的候选，绝不重复提交文本。会话已过期时返回空快照。
    public func moreCandidates(after snapshot: NBRimeSnapshot, count: Int) -> NBRimeSnapshot {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized, sessionId != 0, let rimeApi = api,
              snapshot.revision == revision, snapshot.rawInput == rawInputLocked(rimeApi) else {
            return NBRimeSnapshot()
        }
        let (items, hasMore) = snapshot.hasMoreCandidates && count > 0
            ? readCandidatesLocked(rimeApi, after: snapshot.candidates, count: count)
            : (snapshot.candidates, snapshot.hasMoreCandidates)
        var next = NBRimeSnapshot(
            preedit: snapshot.preedit, candidates: items, rawInput: snapshot.rawInput,
            confirmedPrefix: snapshot.confirmedPrefix, hasMoreCandidates: hasMore
        )
        next.hasUnconvertedTail = snapshot.hasUnconvertedTail
        next.revision = revision
        return next
    }

    /// 清空当前组字
    public func clearComposition() {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized, sessionId != 0, let rimeApi = api else { return }
        rimeApi.pointee.clear_composition(sessionId)
        revision &+= 1
    }

    /// 提交当前组字并返回已提交文本
    public func commitComposition() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized, sessionId != 0, let rimeApi = api else { return nil }
        guard rimeApi.pointee.commit_composition(sessionId) else { return nil }
        revision &+= 1
        return readCommitLocked(rimeApi: rimeApi)
    }

    public func currentSnapshot(maxCandidates: Int = 32) -> NBRimeSnapshot {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized, sessionId != 0, let rimeApi = api else {
            return NBRimeSnapshot()
        }
        return readSnapshotLocked(rimeApi: rimeApi, maxCandidates: maxCandidates)
    }

    /// 读取原始输入码（例如 "nihao"）
    public func rawInput() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized, sessionId != 0, let rimeApi = api else { return "" }
        return rawInputLocked(rimeApi)
    }

    private func rawInputLocked(_ rimeApi: UnsafeMutablePointer<RimeApi>) -> String {
        guard let ptr = rimeApi.pointee.get_input(sessionId) else { return "" }
        return String(cString: ptr)
    }

    // MARK: - Internal Helpers

    private func readCommitLocked(rimeApi: UnsafeMutablePointer<RimeApi>) -> String? {
        var commit = RimeCommit()
        commit.data_size = Int32(MemoryLayout<RimeCommit>.size - MemoryLayout<Int32>.size)
        guard rimeApi.pointee.get_commit(sessionId, &commit) else { return nil }
        defer { _ = rimeApi.pointee.free_commit(&commit) }
        guard let textPtr = commit.text else { return nil }
        let text = String(cString: textPtr)
        return text.isEmpty ? nil : text
    }

    private func readSnapshotLocked(
        rimeApi: UnsafeMutablePointer<RimeApi>, maxCandidates: Int, consumeCommit: Bool = true
    ) -> NBRimeSnapshot {
        let committed = consumeCommit ? readCommitLocked(rimeApi: rimeApi) : nil
        let raw = rawInputLocked(rimeApi)

        var context = RimeContext()
        context.data_size = Int32(MemoryLayout<RimeContext>.size - MemoryLayout<Int32>.size)
        guard rimeApi.pointee.get_context(sessionId, &context) else {
            return NBRimeSnapshot(committed: committed, rawInput: raw)
        }
        defer { _ = rimeApi.pointee.free_context(&context) }

        let preedit: String
        if let preeditPtr = context.composition.preedit {
            preedit = String(cString: preeditPtr)
        } else {
            preedit = ""
        }

        // sel_start 是 UTF-8 字节偏移。越界或处在多字节字符中间时，不猜测已选前缀。
        let offset = Int(context.composition.sel_start)
        let confirmed: String
        if offset > 0, offset <= preedit.utf8.count {
            confirmed = String(bytes: preedit.utf8.prefix(offset), encoding: .utf8) ?? ""
        } else {
            confirmed = ""
        }

        let page = readCandidatesLocked(rimeApi, after: [], count: maxCandidates)
        var snapshot = NBRimeSnapshot(
            preedit: preedit, candidates: page.items, committed: committed, rawInput: raw,
            confirmedPrefix: confirmed, hasMoreCandidates: page.hasMore
        )
        let end = Int(context.composition.sel_end)
        snapshot.hasUnconvertedTail = end > offset && end < preedit.utf8.count
        snapshot.revision = revision
        return snapshot
    }

    private func readCandidatesLocked(
        _ rimeApi: UnsafeMutablePointer<RimeApi>, after previous: [NBRimeCandidate], count: Int
    ) -> (items: [NBRimeCandidate], hasMore: Bool) {
        guard let start = Int32(exactly: (previous.last?.index ?? -1) + 1) else { return (previous, false) }
        var iterator = RimeCandidateListIterator()
        guard rimeApi.pointee.candidate_list_from_index(sessionId, &iterator, start) else {
            return (previous, false)
        }
        defer { rimeApi.pointee.candidate_list_end(&iterator) }
        var items = previous
        while rimeApi.pointee.candidate_list_next(&iterator) {
            guard let textPtr = iterator.candidate.text else { continue }
            // 多探一项即可确认是否还有下一页。下次从已保存的末项之后开始。
            guard items.count - previous.count < count else { return (items, true) }
            let text = String(cString: textPtr)
            let comment = iterator.candidate.comment.map { String(cString: $0) }
            items.append(NBRimeCandidate(text: text, comment: comment, index: Int(iterator.index)))
        }
        return (items, false)
    }
}
