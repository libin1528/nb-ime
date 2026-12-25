// Voice V2 协议：32 kbps Opus 压缩编码、分片确认与断线续传、Ed25519 设备签名网关。
// 与 client-ios/Shared/NBOpus.swift、NBVoiceTurn.swift、NBVoiceGateway.swift 保持同一协议，直接复用 server/voice_v2 网关。

import AVFoundation
import CryptoKit
import Foundation

// MARK: - Opus 编码器（每轮独立实例，32 kbps / 16 kHz / 20 ms 帧）

final class OpusEncoder {
    enum Failure: Error { case unavailable, conversion }
    private let converter: AVAudioConverter
    private let pcm: AVAudioPCMBuffer
    private let compressed: AVAudioCompressedBuffer
    private static let frame = 320
    private var buffer: [Float] = []

    init() throws {
        var description = AudioStreamBasicDescription(
            mSampleRate: 16000, mFormatID: kAudioFormatOpus,
            mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 320, mBytesPerFrame: 0,
            mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0
        )
        guard let input = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let output = AVAudioFormat(streamDescription: &description),
              let converter = AVAudioConverter(from: input, to: output),
              let pcm = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(Self.frame)) else {
            throw Failure.unavailable
        }
        self.converter = converter
        converter.bitRate = 32000
        self.pcm = pcm
        self.compressed = AVAudioCompressedBuffer(
            format: output, packetCapacity: 1,
            maximumPacketSize: max(1275, converter.maximumOutputPacketSize)
        )
    }

    func append(_ samples: [Float], final: Bool) throws -> [Data] {
        buffer.append(contentsOf: samples)
        var blocks: [Data] = []
        let frame = Self.frame
        guard let channel = pcm.floatChannelData?[0] else { throw Failure.conversion }
        if final && !buffer.isEmpty {
            buffer += Array(repeating: 0, count: (frame - buffer.count % frame) % frame)
        }
        var offset = 0
        var block = Data()
        var packetCount = 0
        while offset + frame <= buffer.count || final {
            let end = offset == buffer.count
            if !end {
                pcm.frameLength = AVAudioFrameCount(frame)
                buffer.withUnsafeBufferPointer { channel.update(from: $0.baseAddress! + offset, count: frame) }
            }
            compressed.packetCount = 0
            compressed.byteLength = 0
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: compressed, error: &error) { [pcm] _, state in
                if end { state.pointee = .endOfStream; return nil }
                if supplied { state.pointee = .noDataNow; return nil }
                supplied = true
                state.pointee = .haveData
                return pcm
            }
            if supplied { offset += frame }
            if let error { throw error }
            guard status != .error else { throw Failure.conversion }
            if compressed.packetCount == 1 {
                let length = Int(compressed.byteLength)
                guard (1...1275).contains(length) else { throw Failure.conversion }
                block.append(UInt8(length >> 8))
                block.append(UInt8(truncatingIfNeeded: length))
                block.append(compressed.data.assumingMemoryBound(to: UInt8.self), count: length)
                packetCount += 1
                if packetCount == 10 {
                    blocks.append(block)
                    block = Data()
                    packetCount = 0
                }
            } else if !supplied {
                guard end && status == .endOfStream else { throw Failure.conversion }
                break
            }
        }
        buffer.removeFirst(offset)
        if !block.isEmpty { blocks.append(block) }
        return blocks
    }
}

// MARK: - 可续传语音轮次（跨 WebSocket 断线保留分片）

final class VoiceTurn {
    typealias Message = URLSessionWebSocketTask.Message
    enum Failure: Error { case invalid, tooLong }

    let id: String
    let start: TimeInterval
    let context: String
    let language: String
    private static let audioQueue = DispatchQueue(label: "io.clawling.nbime.mac.opus", qos: .userInitiated)
    private var encoder: OpusEncoder?
    private var inputClosed = false
    private let identifier: UUID
    private var blocks: [Data] = []
    private var sampleCount = 0
    private(set) var began = false
    private var ready = false
    private var cursor = 0
    private var acknowledged = 0
    private(set) var finished = false
    private(set) var committed = false
    private(set) var progress = 0
    private(set) var uploadBytes = 0
    private(set) var recoveries = 0
    var sending = false

    init(id: String, start: TimeInterval, context: String, language: String) throws {
        guard let uuid = UUID(uuidString: id) else { throw Failure.invalid }
        // 网关限制热词上下文不超过 32 KiB
        var trimmed = context
        while trimmed.utf8.count > 32768 {
            if let cut = trimmed.lastIndex(of: "，") {
                trimmed = String(trimmed[..<cut])
            } else {
                trimmed = String(trimmed.prefix(trimmed.count / 2))
            }
        }
        self.id = uuid.uuidString.uppercased()
        self.identifier = uuid
        self.start = start
        self.context = trimmed
        self.language = language
    }

    func disconnect() {
        if began || cursor > 0 || committed { recoveries += 1 }
        began = false
        ready = false
        cursor = 0
        acknowledged = 0
        committed = false
        sending = false
        progress += 1
    }

    func append(_ samples: [Float], final: Bool, completion: @escaping (Error?) -> Void) throws {
        guard !inputClosed else { return }
        sampleCount += samples.count
        guard sampleCount <= 16000 * 300 else { throw Failure.tooLong }
        inputClosed = final
        Self.audioQueue.async { [weak self] in
            guard let self else { return }
            let result = Result { () throws -> [Data] in
                let codec = try self.encoder ?? OpusEncoder()
                self.encoder = codec
                return try codec.append(samples, final: final)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                do {
                    self.blocks += try result.get()
                    self.finished = final
                    completion(nil)
                } catch {
                    completion(error)
                }
            }
        }
    }

    func accept(_ type: String, next: Int) throws {
        guard began, (0...blocks.count).contains(next) else { throw Failure.invalid }
        if type == "ready", !ready {
            ready = true
            cursor = next
        } else if type != "ack" || !ready || next > cursor || next < acknowledged {
            throw Failure.invalid
        }
        acknowledged = next
        progress += 1
    }

    func control(_ type: String, _ extra: [String: Any] = [:]) throws -> Message {
        var frame = extra
        frame["type"] = type
        frame["task_id"] = id
        return .string(String(decoding: try JSONSerialization.data(withJSONObject: frame), as: UTF8.self))
    }

    func nextMessage() throws -> Message? {
        guard let message = try makeMessage() else { return nil }
        switch message {
        case .string(let value): uploadBytes += value.utf8.count
        case .data(let data): uploadBytes += data.count
        @unknown default: break
        }
        return message
    }

    private func makeMessage() throws -> Message? {
        guard !committed else { return nil }
        if !began {
            began = true
            return try control("begin", ["context": context, "language": language])
        }
        guard ready else { return nil }
        if cursor < blocks.count {
            guard cursor - acknowledged < 24 else { return nil }
            var uuid = identifier.uuid
            var seq = UInt32(cursor).bigEndian
            var packet = withUnsafeBytes(of: &uuid) { Data($0) }
            withUnsafeBytes(of: &seq) { packet.append(contentsOf: $0) }
            packet.append(blocks[cursor])
            cursor += 1
            return .data(packet)
        }
        guard finished else { return nil }
        // 若全程无有效音频分片，网关不允许 count == 0 的 commit
        guard cursor > 0 else { return nil }
        committed = true
        return try control("commit", ["count": cursor])
    }

    var needsAcknowledgement: Bool {
        began && (!ready || cursor > acknowledged)
    }
}

// MARK: - 网关地址校验、Ed25519 设备身份与请求签名

enum VoiceGateway {
    static let defaultOrigin = "https://voice-app.newbaselab.com:21001"
    static let prefix = "/nb/v2/"

    private static let lock = NSLock()
    private static var cachedKey: Curve25519.Signing.PrivateKey?

    static var keyURL: URL { Settings.dir.appendingPathComponent("voice-v2.key") }
    static var pubURL: URL { Settings.dir.appendingPathComponent("voice-v2.pub") }

    static func origin(_ string: String) -> String? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed), parts.scheme == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, parts.path.isEmpty,
              (1...65535).contains(parts.port ?? 443), parts.url?.absoluteString == trimmed else { return nil }
        return trimmed
    }

    static func loadKey() throws -> Curve25519.Signing.PrivateKey {
        lock.lock()
        defer { lock.unlock() }
        if let cachedKey { return cachedKey }
        let fm = FileManager.default
        try fm.createDirectory(at: Settings.dir, withIntermediateDirectories: true)
        let key: Curve25519.Signing.PrivateKey
        if let data = try? Data(contentsOf: keyURL), data.count == 32,
           let loaded = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) {
            key = loaded
        } else {
            key = Curve25519.Signing.PrivateKey()
            try key.rawRepresentation.write(to: keyURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
        }
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        if (try? String(contentsOf: pubURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) != pub {
            try? (pub + "\n").write(to: pubURL, atomically: true, encoding: .utf8)
        }
        cachedKey = key
        return key
    }

    static func publicKeyBase64() -> String? {
        try? loadKey().publicKey.rawRepresentation.base64EncodedString()
    }

    static func fingerprint() -> String? {
        guard let key = try? loadKey() else { return nil }
        return SHA256.hash(data: key.publicKey.rawRepresentation).map { String(format: "%02x", $0) }.joined()
    }

    static func sign(_ request: inout URLRequest) throws {
        guard let url = request.url, let scheme = url.scheme, ["https", "wss"].contains(scheme),
              url.path.hasPrefix(prefix) else { throw URLError(.badURL) }
        let key = try loadKey()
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

    @discardableResult
    static func authorize(_ request: inout URLRequest) -> Bool {
        do { try sign(&request); return true }
        catch {
            Log.w("V2 签名失败：\(error.localizedDescription)")
            return false
        }
    }

    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
