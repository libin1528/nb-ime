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
    case memory, habit, record, suggestion
}

struct NBChatItem: Identifiable, Equatable, Codable {
    var id: String
    var kind: NBChatKind
    var title: String
    var text: String
    var detail: String = ""
}

struct NBChatMessage: Identifiable, Equatable, Codable {
    var id = UUID()
    var user: Bool
    var text: String
    var reference: String?
    var sources: [String] = []
    var status: String?
    var error = false
    var canUndo = false
    var route: NBChatRoute?
}

struct NBChatAction: Identifiable, Equatable {
    let id: String
    let title: String
    var destructive = false
}
