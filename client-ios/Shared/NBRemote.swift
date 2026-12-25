import CryptoKit
import Foundation
import NBTunnel
import Security

/// No SSH credentials are distributed with the app. Both targets share the device-only key.
enum NBDeviceIdentity {
    static func load(gateway: Bool = false) throws -> Curve25519.Signing.PrivateKey {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: gateway ? "io.clawling.nbime.voice-v2" : "io.clawling.nbime.ssh",
            kSecAttrAccount: "voice", kSecAttrAccessGroup: NBSharedStore.appGroupID
        ]
        var item: CFTypeRef?
        var lookup = query
        lookup[kSecReturnData] = true
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecSuccess, let bytes = item as? Data {
            return try Curve25519.Signing.PrivateKey(rawRepresentation: bytes)
        }
        guard status == errSecItemNotFound else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        let key = Curve25519.Signing.PrivateKey()
        var add = query
        add[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecValueData] = key.rawRepresentation
        let result = SecItemAdd(add as CFDictionary, nil)
        if result == errSecDuplicateItem { return try load(gateway: gateway) }
        guard result == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
        return key
    }
}

/// A configured phone uses SSH for every voice request, including on untrusted Wi-Fi.
/// A broken profile or pin must never send audio or memory to a plain LAN endpoint.
final class NBRemote {
    static let shared = NBRemote()
    static var profile: URL { NBSharedStore.containerURL.appendingPathComponent("remote.json") }
    static var provisioned: Bool { FileManager.default.fileExists(atPath: profile.path) }

    /// An initial pairing supplied by the local development installer. No private key,
    /// word list or history is accepted. Never replace an existing pairing.
    static func pairIndependentDevice(_ encoded: String) throws {
        guard !provisioned,
              let raw = Data(base64Encoded: encoded),
              let endpoint = try? JSONDecoder().decode(Destination.self, from: raw),
              !endpoint.host.isEmpty, !endpoint.user.isEmpty, (1...65535).contains(endpoint.port),
              endpoint.hostKey.hasPrefix("ssh-ed25519 ") else { return }
        NBSharedStore.ensureDirectory()
        var prefs = NBConfig.load()
        prefs.useSSH = true
        prefs.independentProfile = true
        prefs.polishProvider = .local
        prefs.keyboardSkin = .jellyDragon
        prefs.save()
        if NBHotwordsStore.loadRaw() == NBHotwordsStore.defaultContent {
            NBHotwordsStore.saveRaw("")
        }
        let key = try NBDeviceIdentity.load()
        let export = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("voice.pub")
        try publicKey(for: key).write(to: export, atomically: true, encoding: .utf8)
        try JSONEncoder().encode(endpoint).write(to: profile, options: .withoutOverwriting)
    }

    private let worker = DispatchQueue(label: "io.clawling.nbime.tunnel", qos: .userInitiated)
    private var tunnel: Tunnel?
    private var generation = 0
    private var pending: [(Bool) -> Void] = []
    private(set) var detail = "等待连接"

    func url(_ service: Int, path: String = "") -> URL? {
        guard let tunnel, tunnel.isOpen, let port = tunnel.port(for: service) else { return nil }
        let scheme = service == 6016 ? "ws" : "http"
        return URL(string: "\(scheme)://127.0.0.1:\(port)\(path)")
    }

    func reset() {
        generation += 1
        tunnel?.close()
        tunnel = nil
        let callbacks = pending
        pending.removeAll()
        callbacks.forEach { $0(false) }
    }

    func prepare(_ config: NBConfig, completion: @escaping (Bool) -> Void) {
        guard config.usesSSH else { completion(true); return }
        if tunnel?.isOpen == true { completion(true); return }
        pending.append(completion)
        guard pending.count == 1 else { return }
        detail = "正在建立加密连接…"
        let ticket = generation
        worker.async {
            let opened: Tunnel?
            let message: String
            do {
                let profile = try JSONDecoder().decode(Destination.self, from: Data(contentsOf: Self.profile))
                guard (1...65535).contains(profile.port), !profile.host.isEmpty, !profile.user.isEmpty else {
                    throw TunnelError.disconnected
                }
                let key = try NBDeviceIdentity.load()
                let exported = NBSharedStore.containerURL.appendingPathComponent("voice.pub")
                try publicKey(for: key).write(to: exported, atomically: true, encoding: .utf8)
                opened = try Tunnel(profile, key: key)
                message = "已连接 · SSH"
            } catch TunnelError.wrongHost {
                opened = nil
                message = "服务器身份不匹配，已停止连接"
            } catch TunnelError.unauthorized {
                opened = nil
                message = "请在显卡机授权本机公钥"
            } catch {
                opened = nil
                message = "无法建立 SSH 连接"
            }
            DispatchQueue.main.async {
                guard self.generation == ticket else { return }
                self.tunnel = opened
                self.detail = message
                let callbacks = self.pending
                self.pending.removeAll()
                callbacks.forEach { $0(opened != nil) }
            }
        }
    }
}
