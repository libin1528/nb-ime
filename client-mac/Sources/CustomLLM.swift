// 桌面端通用 OpenAI 兼容模型接口：听写云端润色与选区改写共用。
// 留空 API Key 时自动沿用 ITX 内置 DeepSeek V4 Flash；填写后直连自定义接口，密钥仅存 macOS 钥匙串。
import Foundation
import Security

enum CustomLLM {
    static let defaultBaseURL = "https://api.deepseek.com/v1"
    static let defaultModel = "deepseek-flash"

    private static let service = "com.newbaselab.nbime.custom-llm"
    private static let account = "api-key"
    private static let lock = NSLock()
    private static var cachedKey: String?

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config, delegate: VoiceGateway.NoRedirect(), delegateQueue: nil)
    }()

    /// 读取系统钥匙串中的专属 API Key（测试环境若显式关闭钥匙串访问，仅读内存缓存）。
    static func loadAPIKey() -> String {
        lock.lock()
        if let cachedKey {
            lock.unlock()
            return cachedKey
        }
        lock.unlock()

        if ProcessInfo.processInfo.environment["NBIME_DISABLE_KEYCHAIN"] == "1" {
            return ""
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        let loaded: String
        if status == errSecSuccess, let data = result as? Data, let text = String(data: data, encoding: .utf8) {
            loaded = text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            loaded = ""
        }
        lock.lock()
        cachedKey = loaded
        lock.unlock()
        return loaded
    }

    static var hasAPIKey: Bool { !loadAPIKey().isEmpty }

    /// 供单元测试或运行时保存 API Key；空串会删除钥匙串条目。
    @discardableResult
    static func saveAPIKey(_ raw: String, persistToKeychain: Bool = true) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        lock.lock()
        cachedKey = trimmed
        lock.unlock()

        guard persistToKeychain, ProcessInfo.processInfo.environment["NBIME_DISABLE_KEYCHAIN"] != "1" else {
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
            return true
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if trimmed.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            NotificationCenter.default.post(name: .settingsChanged, object: nil)
            return status == errSecSuccess || status == errSecItemNotFound
        }

        let data = Data(trimmed.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        let ok: Bool
        if status == errSecItemNotFound {
            var attrs = query
            attrs[kSecValueData as String] = data
            attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            ok = SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
        } else {
            ok = status == errSecSuccess
        }
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
        return ok
    }

    /// 规范化 OpenAI 兼容 Base URL -> `/chat/completions` 完整地址。
    /// 仅允许 HTTPS，或本机回环 HTTP（127.0.0.1 / localhost）便于本地代理调试。
    static func chatCompletionsURL(baseURL raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { trimmed = defaultBaseURL }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(),
              let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        let isLocalLoopback = host == "127.0.0.1" || host == "localhost"
        guard scheme == "https" || (scheme == "http" && isLocalLoopback) else { return nil }
        if parts.path.lowercased().hasSuffix("/chat/completions") {
            return parts.url
        }
        var next = parts
        let basePath = next.path.hasSuffix("/") ? String(next.path.dropLast()) : next.path
        next.path = basePath + "/chat/completions"
        return next.url
    }

    static func activeURL(for settings: Settings = Settings.current) -> URL? {
        guard hasAPIKey else { return nil }
        return chatCompletionsURL(baseURL: settings.activeLLMBaseURL)
    }

    static func isCustomEndpoint(_ url: URL, for settings: Settings = Settings.current) -> Bool {
        guard let active = activeURL(for: settings) else { return false }
        return url == active
    }

    /// 构造直连 OpenAI 兼容请求体（DeepSeek 官方 deepseek-flash 自动关闭思考以保极速）。
    static func buildPayload(model: String, url: URL, messages: [[String: String]],
                             temperature: Double = 0, maxTokens: Int = 2048,
                             jsonObject: Bool = false) -> [String: Any] {
        var payload: [String: Any] = [
            "model": model,
            "messages": messages,
            "temperature": temperature,
            "max_tokens": maxTokens,
        ]
        if jsonObject {
            payload["response_format"] = ["type": "json_object"]
        }
        let host = url.host?.lowercased() ?? ""
        if host.contains("deepseek.com") && model.lowercased() == "deepseek-flash" {
            payload["thinking"] = ["type": "disabled"]
        }
        return payload
    }

    static func makeRequest(settings: Settings = Settings.current,
                            messages: [[String: String]],
                            temperature: Double = 0,
                            maxTokens: Int = 2048,
                            jsonObject: Bool = false,
                            timeout: TimeInterval = 15) -> URLRequest? {
        let key = loadAPIKey()
        guard !key.isEmpty, let url = chatCompletionsURL(baseURL: settings.activeLLMBaseURL) else { return nil }
        let model = settings.activeLLMModel
        let payload = buildPayload(model: model, url: url, messages: messages,
                                   temperature: temperature, maxTokens: maxTokens, jsonObject: jsonObject)
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.httpBody = body
        return req
    }

    /// 设置页一键测试：若填写了专属 Key 则直接探活自定义 API，否则检测 ITX 内置 Flash 状态。
    static func testConnection(settings: Settings = Settings.current,
                               done: @escaping (_ ok: Bool, _ detail: String) -> Void) {
        if hasAPIKey {
            guard let req = makeRequest(
                settings: settings,
                messages: [
                    ["role": "system", "content": "Reply with OK only."],
                    ["role": "user", "content": "ping"],
                ],
                temperature: 0,
                maxTokens: 8,
                jsonObject: false,
                timeout: 12
            ) else {
                DispatchQueue.main.async { done(false, "Base URL 格式无效（需 https:// 开头）") }
                return
            }
            let model = settings.activeLLMModel
            let started = Date()
            session.dataTask(with: req) { data, response, error in
                let ms = Int((Date().timeIntervalSince(started) * 1000).rounded())
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                let hasChoice = data
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                    .flatMap { ($0["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any] }
                    .flatMap { $0["content"] as? String } != nil
                DispatchQueue.main.async {
                    if error == nil && status == 200 && hasChoice {
                        Polish.breaker.recordSuccess()
                        done(true, "自定义接口就绪（\(model) · \(ms)ms）")
                    } else if status == 401 || status == 403 {
                        done(false, "鉴权失败（HTTP \(status)，请检查 API Key）")
                    } else if status == 404 {
                        done(false, "接口或模型不存在（HTTP 404，请检查 Base URL 与模型名）")
                    } else if status > 0 {
                        done(false, "接口返回 HTTP \(status)")
                    } else {
                        done(false, error?.localizedDescription ?? "连接失败")
                    }
                }
            }.resume()
            return
        }

        Polish.ping { ok in
            done(ok, ok ? "ITX 内置 Flash v4 就绪" : "ITX 内置 Flash 未连接")
        }
    }
}
