import Foundation

/// App message bytes handed to WebSocket, including replay attempts.
/// Excludes response traffic, transport headers, keepalives and post-result cleanup.
struct NBVoiceTransfer: Codable, Equatable {
    let transport: String
    let bytes: Int
    let recoveries: Int
}

/// A turn survives socket replacement. Only the main queue advances its send cursor.
final class NBVoiceTurn {
    typealias Message = URLSessionWebSocketTask.Message
    enum Failure: Error { case invalid, tooLong }
    let id: String
    let start: TimeInterval
    let context: String
    let language: String
    let usesGateway: Bool
    // Only the serial audio queue touches the converter. All socket state stays on main.
    private static let audioQueue = DispatchQueue(label: "io.clawling.nbime.opus", qos: .userInitiated)
    private var encoder: NBOpus?
    private var inputClosed = false
    private let identifier: UUID
    private var blocks: [Data] = []
    private var sampleCount = 0
    private(set) var began = false
    private var ready = false
    private var cursor = 0
    private var acknowledged = 0
    private(set) var wireID: String
    private(set) var finished = false
    private(set) var committed = false
    private(set) var progress = 0
    private(set) var uploadBytes = 0
    private(set) var recoveries = 0
    var sending = false

    init(id: String, start: TimeInterval, context: String, language: String, gateway: Bool) throws {
        guard let uuid = UUID(uuidString: id), !gateway || context.utf8.count <= 32768 else { throw Failure.invalid }
        self.id = id
        self.identifier = uuid
        self.start = start
        self.context = context
        self.language = language
        self.wireID = id
        self.usesGateway = gateway
    }

    func disconnect() {
        if began || cursor > 0 || committed { recoveries += 1 }
        if !usesGateway { wireID = UUID().uuidString }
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
        guard usesGateway else {
            if !samples.isEmpty { blocks.append(samples.withUnsafeBytes { Data($0) }) }
            finished = final
            completion(nil)
            return
        }
        Self.audioQueue.async { [weak self] in
            guard let self else { return }
            let result = Result { () throws -> [Data] in
                let codec = try self.encoder ?? NBOpus()
                self.encoder = codec
                return try codec.append(samples, final: final)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                do {
                    self.blocks += try result.get()
                    self.finished = final
                    completion(nil)
                } catch { completion(error) }
            }
        }
    }

    func accept(_ type: String, next: Int) throws {
        guard usesGateway, began, (0...blocks.count).contains(next) else { throw Failure.invalid }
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
        if usesGateway {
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
            // The socket delivers frames in order. The gateway verifies count before
            // recognition. Keep all blocks until the result, even after commit.
            guard finished else { return nil }
            committed = true
            return try control("commit", ["count": cursor])
        }
        let final = cursor == blocks.count
        guard !final || finished else { return nil }
        let payload: [String: Any] = [
            "task_id": wireID, "source": "mic", "data": final ? "" : blocks[cursor].base64EncodedString(),
            "is_final": final, "time_start": start, "seg_duration": 60.0, "seg_overlap": 4.0,
            "context": context, "language": language
        ]
        if final { committed = true } else { cursor += 1 }
        return .string(String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self))
    }

    var needsAcknowledgement: Bool {
        usesGateway && began && (!ready || cursor > acknowledged)
    }
}
