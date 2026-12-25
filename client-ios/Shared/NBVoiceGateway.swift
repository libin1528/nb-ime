import Foundation
import CryptoKit

enum NBVoiceGateway {
    static let prefix = "/nb/v2/"

    static func origin(_ string: String) -> String? {
        guard let parts = URLComponents(string: string), parts.scheme == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, parts.path.isEmpty,
              (1...65535).contains(parts.port ?? 443), parts.url?.absoluteString == string else { return nil }
        return string
    }

    /// Installer exports a separate public key. Activation remains an explicit device setting.
    static func provision(_ address: String) throws {
        guard let endpoint = origin(address), NBRemote.provisioned else { throw URLError(.badURL) }
        var config = NBConfig.load()
        guard !config.usesGateway || config.gatewayOrigin == endpoint else { throw URLError(.badURL) }
        let key = try NBDeviceIdentity.load(gateway: true)
        let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("nb-v2.pub")
        try key.publicKey.rawRepresentation.base64EncodedString().write(to: file, atomically: true, encoding: .utf8)
        config.gatewayOrigin = endpoint
        config.save()
    }

    /// Separate installer step after the owner has approved the device and the gateway has its key.
    static func activate(_ address: String, fingerprint: String) throws {
        var config = NBConfig.load()
        guard NBRemote.provisioned, let endpoint = origin(address), config.gatewayOrigin == endpoint else {
            throw URLError(.badURL)
        }
        let key = try NBDeviceIdentity.load(gateway: true)
        let device = SHA256.hash(data: key.publicKey.rawRepresentation).map { String(format: "%02x", $0) }.joined()
        guard device == fingerprint else { throw URLError(.userAuthenticationRequired) }
        config.useSSH = true
        config.useGateway = true
        config.save()
    }

    static func sign(_ request: inout URLRequest) throws {
        guard let url = request.url, ["https", "wss"].contains(url.scheme),
              url.path.hasPrefix(prefix) else { throw URLError(.badURL) }
        let key = try NBDeviceIdentity.load(gateway: true)
        func digest(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let device = digest(key.publicKey.rawRepresentation)
        let stamp = String(Int(Date().timeIntervalSince1970))
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let message = ["NB2", device, stamp, nonce, request.httpMethod ?? "GET", url.path,
                       digest(request.httpBody ?? Data())].joined(separator: "\n")
        let sig = try key.signature(for: Data(message.utf8)).base64EncodedString()
        request.setValue("NB2 \(device).\(stamp).\(nonce).\(sig)", forHTTPHeaderField: "Authorization")
    }
}

extension NBConfig {
    var usesGateway: Bool { useGateway == true }
    var encryptedRemote: Bool { usesGateway || usesSSH }

    func gatewayURL(_ endpoint: String) -> URL? {
        guard let address = gatewayOrigin, let origin = NBVoiceGateway.origin(address),
              var url = URLComponents(string: origin) else { return nil }
        if endpoint == "stream" { url.scheme = "wss" }
        url.path = NBVoiceGateway.prefix + endpoint
        return url.url
    }

    func authorize(_ request: inout URLRequest) -> Bool {
        guard usesGateway else { return true }
        do { try NBVoiceGateway.sign(&request); return true }
        catch { return false }
    }
}

final class NBNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
