import Foundation
import Rime

/// 单条 Rime 候选词
public struct NBRimeCandidate: Equatable, Sendable {
    public let text: String
    public let comment: String?

    public init(text: String, comment: String? = nil) {
        self.text = text
        self.comment = comment
    }
}

/// Rime 当前组字与候选快照
public struct NBRimeSnapshot: Equatable, Sendable {
    public let preedit: String
    public let candidates: [NBRimeCandidate]
    public let committed: String?

    public init(preedit: String = "", candidates: [NBRimeCandidate] = [], committed: String? = nil) {
        self.preedit = preedit
        self.candidates = candidates
        self.committed = committed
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

    private init() {}

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isInitialized && sessionId != 0
    }

    /// 后台异步预热 librime 并选中目标方案，避免首次按键在主线程卡顿。
    public func prewarmAsync(sharedDataDir: String, userDataDir: String, schemaId: String, completion: ((Bool) -> Void)? = nil) {
        if isRunning {
            prewarmQueue.async {
                let ok = self.selectSchema(schemaId)
                completion?(ok)
            }
            return
        }
        prewarmQueue.async {
            let started = self.start(sharedDataDir: sharedDataDir, userDataDir: userDataDir, fullDeploy: false)
            let ok = started && self.selectSchema(schemaId)
            completion?(ok)
        }
    }

    /// 启动 librime：
    /// - sharedDataDir: 只读预编译数据目录（App Bundle 中的 RimeData，含 build/*.bin）
    /// - userDataDir: 可写用户数据目录（App Group 中，用于存放用户词频与自定义热词）
    /// - fullDeploy: iOS 键盘扩展应传 false（直接读取预编译二进制，毫秒启动且极低内存）；
    ///               macOS 预编译工具传 true 以生成 build/*.bin。
    public func start(sharedDataDir: String, userDataDir: String, fullDeploy: Bool = false) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if isInitialized, sessionId != 0 {
            return true
        }

        try? FileManager.default.createDirectory(atPath: userDataDir, withIntermediateDirectories: true)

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
        return true
    }

    public func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized, let rimeApi = api else { return }
        if sessionId != 0 {
            _ = rimeApi.pointee.destroy_session(sessionId)
            sessionId = 0
        }
        rimeApi.pointee.finalize()
        isInitialized = false
        currentSchema = ""
    }

    public func selectSchema(_ schemaId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized, sessionId != 0, let rimeApi = api else { return false }
        if currentSchema == schemaId { return true }
        let ok = schemaId.withCString { cstr in
            rimeApi.pointee.select_schema(sessionId, cstr)
        }
        if ok {
            currentSchema = schemaId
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
        let snap = readSnapshotLocked(rimeApi: rimeApi, maxCandidates: maxCandidates)
        return (handled, snap)
    }

    /// 选中全局第 index 个候选词（跨页自动计算，直接由 librime select_candidate 处理）
    public func selectCandidate(at index: Int, maxCandidates: Int = 32) -> NBRimeSnapshot {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized, sessionId != 0, let rimeApi = api else {
            return NBRimeSnapshot()
        }
        _ = rimeApi.pointee.select_candidate(sessionId, index)
        return readSnapshotLocked(rimeApi: rimeApi, maxCandidates: maxCandidates)
    }

    /// 清空当前组字
    public func clearComposition() {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized, sessionId != 0, let rimeApi = api else { return }
        rimeApi.pointee.clear_composition(sessionId)
    }

    /// 提交当前组字并返回已提交文本
    public func commitComposition() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard isInitialized, sessionId != 0, let rimeApi = api else { return nil }
        _ = rimeApi.pointee.commit_composition(sessionId)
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

    private func readSnapshotLocked(rimeApi: UnsafeMutablePointer<RimeApi>, maxCandidates: Int) -> NBRimeSnapshot {
        let committed = readCommitLocked(rimeApi: rimeApi)

        var context = RimeContext()
        context.data_size = Int32(MemoryLayout<RimeContext>.size - MemoryLayout<Int32>.size)
        guard rimeApi.pointee.get_context(sessionId, &context) else {
            return NBRimeSnapshot(preedit: "", candidates: [], committed: committed)
        }
        defer { _ = rimeApi.pointee.free_context(&context) }

        let preedit: String
        if let preeditPtr = context.composition.preedit {
            preedit = String(cString: preeditPtr)
        } else {
            preedit = ""
        }

        // 用 candidate_list_begin 一次性拉取最多 maxCandidates 条候选，供横向滚动和展开网格使用
        var candidates: [NBRimeCandidate] = []
        var iterator = RimeCandidateListIterator()
        if rimeApi.pointee.candidate_list_begin(sessionId, &iterator) {
            defer { rimeApi.pointee.candidate_list_end(&iterator) }
            while candidates.count < maxCandidates, rimeApi.pointee.candidate_list_next(&iterator) {
                if let textPtr = iterator.candidate.text {
                    let text = String(cString: textPtr)
                    let comment = iterator.candidate.comment.map { String(cString: $0) }
                    candidates.append(NBRimeCandidate(text: text, comment: comment))
                }
            }
        }

        return NBRimeSnapshot(preedit: preedit, candidates: candidates, committed: committed)
    }
}
