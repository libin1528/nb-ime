// 输入法记忆存储：从本地数据目录读取 memory.md，供润色模型理解用户表达习惯、常用人名与近期工作背景。
// 文件按修改时间热加载，Agent 迭代 memory.md 后无需重启输入法，下一次润色立即生效。

import Foundation

enum MemoryStore {
    static var url: URL { Settings.dir.appendingPathComponent("memory.md") }

    /// 记忆正文安全上限（字符数），防止记忆膨胀拖慢推理或引发模型脑补。
    static let maxChars = 800

    private static let lock = NSLock()
    private static var cachedPath = ""
    private static var cachedModDate: Date?
    private static var cachedText = ""

    static func invalidate() {
        lock.lock()
        cachedPath = ""
        cachedModDate = nil
        lock.unlock()
    }

    /// 读取并清洗后的记忆正文；文件不存在或为空时返回空字符串。
    static func load(from fileURL: URL = url) -> String {
        let path = fileURL.path
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let modDate = attrs?[.modificationDate] as? Date

        lock.lock()
        if cachedPath == path && cachedModDate == modDate {
            let hit = cachedText
            lock.unlock()
            return hit
        }
        lock.unlock()

        let raw = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        let cleaned = sanitize(raw, maxChars: maxChars)

        lock.lock()
        cachedPath = path
        cachedModDate = modDate
        cachedText = cleaned
        lock.unlock()
        return cleaned
    }

    static func lastModified(at fileURL: URL = url) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    /// 追加一条由 AI 模式提炼的个人记忆到 memory.md（去重），并刷新缓存立即生效。
    static func appendEntry(_ rawEntry: String, to fileURL: URL = url) {
        let cleaned = rawEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let line = cleaned.hasPrefix("- ") ? cleaned : "- \(cleaned)"
        let current = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        if current.contains(cleaned) { return }
        let next: String
        if current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            next = "# 个人记忆\n\n\(line)\n"
        } else if current.hasSuffix("\n") {
            next = current + line + "\n"
        } else {
            next = current + "\n" + line + "\n"
        }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? next.write(to: fileURL, atomically: true, encoding: .utf8)
        lock.lock()
        cachedPath = ""
        cachedModDate = nil
        lock.unlock()
    }

    /// 去掉 HTML 注释、压缩多余空行并按上限截断。
    static func sanitize(_ raw: String, maxChars: Int = maxChars) -> String {
        let withoutComments = raw.replacingOccurrences(
            of: #"<!--[\s\S]*?-->"#,
            with: "",
            options: .regularExpression
        )
        let lines = withoutComments
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let joined = lines.joined(separator: "\n")
        guard joined.count > maxChars else { return joined }
        return String(joined.prefix(maxChars)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 从「人名 / 角色」小节提取登记的标准名称，供保真检查放行同槽位近音纠错。
    static func entityNames(from memory: String) -> [String] {
        var inPeople = false
        var seen = Set<String>()
        var out: [String] = []
        for rawLine in memory.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                inPeople = line.contains("人名") || line.contains("人物") || line.contains("角色")
                continue
            }
            guard inPeople else { continue }
            var body = line
            if body.hasPrefix("- ") || body.hasPrefix("* ") { body.removeFirst(2) }
            if let colon = body.firstIndex(where: { $0 == "：" || $0 == ":" }) {
                body = String(body[..<colon])
            }
            // 去掉括号里的格式备注（如「（全小写）」）
            body = body.replacingOccurrences(of: #"（[^）]*）|\([^)]*\)"#, with: "", options: .regularExpression)
            for part in body.components(separatedBy: CharacterSet(charactersIn: "、，,/|")) {
                let name = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard name.count >= 2, seen.insert(name.lowercased()).inserted else { continue }
                out.append(name)
            }
        }
        return out
    }
}
