// 同一份源文件参与 macOS 和 iOS 主应用构建。键盘扩展不读取聊天记录。
import Foundation

enum NBChatRoute: String, Codable {
    case history, settings, tools, appearance, connection
    var title: String {
        switch self {
        case .history: return "听写记录"
        case .settings: return "设置"
        case .tools: return "AI 未处理日志"
        case .appearance: return "外观"
        case .connection: return "连接与权限"
        }
    }
}

enum NBChatKind: String, Codable {
    case memory, lexicon, habit, record, suggestion
}

struct NBChatItem: Identifiable, Equatable, Codable {
    var id: String
    var kind: NBChatKind
    var title: String
    var text: String
    var detail: String = ""
}

struct NBChatRuntime: Equatable, Codable {
    var autoPolishEnabled: Bool
    var polishClean: String
    var polishFormat: String
    var polishProvider: String
    var stripShortTrailingPeriod: Bool
    var commaBetween: Bool
    var sceneRulesEnabled: Bool
    var memoryUsedChars: Int
    var memoryMaxChars: Int
}

struct NBChatDictationTrace: Equatable, Codable {
    var raw: String
    var final: String
    var note: String
    var edited: String?
    var when: String
}

struct NBChatVerification: Equatable, Codable {
    var passed: Bool
    var prefix: String = ""
    var removed: String = ""
    var inserted: String = ""
    var suffix: String = ""
    var note: String = ""
    var fallbackText: String = ""
}

struct NBChatSimulation: Equatable {
    var input: String
    var output: String
    var note: String
    var deterministic: Bool
    var changed: Bool { output != input }

    /// 提取精炼的局部变化片段，避免把整段长听写重复展示两遍。
    var detail: NBChatVerification {
        guard changed else {
            return NBChatVerification(passed: false, note: note, fallbackText: Self.clip(input, limit: 48))
        }
        let a = Array(input)
        let b = Array(output)
        let minLen = min(a.count, b.count)
        var p = 0
        while p < minLen && a[p] == b[p] { p += 1 }
        var s = 0
        while s < (minLen - p) && a[a.count - 1 - s] == b[b.count - 1 - s] { s += 1 }

        let removed = String(a[p ..< (a.count - s)])
        let inserted = String(b[p ..< (b.count - s)])
        if removed.count + inserted.count > 44 {
            return NBChatVerification(passed: true, note: note, fallbackText: Self.clip(output, limit: 56))
        }

        let rawPrefix = Array(a[0 ..< p])
        let prefix: String
        if rawPrefix.count > 10 {
            let tail = String(rawPrefix.suffix(8)).trimmingCharacters(in: .whitespaces)
            prefix = tail.isEmpty ? "" : "…\(tail)"
        } else {
            prefix = String(rawPrefix)
        }

        let rawSuffix = Array(a[(a.count - s) ..< a.count])
        let suffix: String
        if rawSuffix.count > 10 {
            let head = String(rawSuffix.prefix(8)).trimmingCharacters(in: .whitespaces)
            suffix = head.isEmpty ? "" : "\(head)…"
        } else {
            suffix = String(rawSuffix)
        }

        return NBChatVerification(
            passed: true,
            prefix: prefix,
            removed: removed,
            inserted: inserted,
            suffix: suffix,
            note: note
        )
    }

    var summaryLine: String {
        let d = detail
        if d.passed {
            let body = d.fallbackText.isEmpty ? "\(d.prefix)\(d.inserted)\(d.suffix)" : d.fallbackText
            return "实测生效：\(body)"
        }
        return "实测未生效" + (note.isEmpty ? "" : "（\(note)）")
    }

    private static func clip(_ s: String, limit: Int) -> String {
        guard s.count > limit else { return s }
        return String(s.prefix(limit - 1)) + "…"
    }
}

struct NBChatMessage: Identifiable, Equatable, Codable {
    var id = UUID()
    var user: Bool
    var text: String
    var reference: String?
    var sources: [String] = []
    var status: String?
    var verification: String?
    var verificationDetail: NBChatVerification?
    var error = false
    var canUndo = false
    var pendingConfirm = false
    var pendingDestructive = false
    var route: NBChatRoute?

    enum CodingKeys: String, CodingKey {
        case id, user, text, reference, sources, status, verification, verificationDetail
        case error, canUndo, pendingConfirm, pendingDestructive, route
    }

    init(
        id: UUID = UUID(),
        user: Bool,
        text: String,
        reference: String? = nil,
        sources: [String] = [],
        status: String? = nil,
        verification: String? = nil,
        verificationDetail: NBChatVerification? = nil,
        error: Bool = false,
        canUndo: Bool = false,
        pendingConfirm: Bool = false,
        pendingDestructive: Bool = false,
        route: NBChatRoute? = nil
    ) {
        self.id = id
        self.user = user
        self.text = text
        self.reference = reference
        self.sources = sources
        self.status = status
        self.verification = verification
        self.verificationDetail = verificationDetail
        self.error = error
        self.canUndo = canUndo
        self.pendingConfirm = pendingConfirm
        self.pendingDestructive = pendingDestructive
        self.route = route
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        user = try c.decode(Bool.self, forKey: .user)
        text = try c.decode(String.self, forKey: .text)
        reference = try c.decodeIfPresent(String.self, forKey: .reference)
        sources = try c.decodeIfPresent([String].self, forKey: .sources) ?? []
        status = try c.decodeIfPresent(String.self, forKey: .status)
        verification = try c.decodeIfPresent(String.self, forKey: .verification)
        verificationDetail = try c.decodeIfPresent(NBChatVerification.self, forKey: .verificationDetail)
        error = try c.decodeIfPresent(Bool.self, forKey: .error) ?? false
        canUndo = try c.decodeIfPresent(Bool.self, forKey: .canUndo) ?? false
        pendingConfirm = try c.decodeIfPresent(Bool.self, forKey: .pendingConfirm) ?? false
        pendingDestructive = try c.decodeIfPresent(Bool.self, forKey: .pendingDestructive) ?? false
        route = try c.decodeIfPresent(NBChatRoute.self, forKey: .route)
    }
}

struct NBChatAction: Identifiable, Equatable {
    let id: String
    let title: String
    var destructive = false
}
