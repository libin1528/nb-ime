import Foundation

// Standalone Mac check. Only generated silence, no microphone or network.
@main
enum VoiceTurnCheck {
    static func makeTurn(gateway: Bool) throws -> NBVoiceTurn {
        try NBVoiceTurn(id: UUID().uuidString, start: 1, context: "", language: "auto", gateway: gateway)
    }

    static func control(_ message: NBVoiceTurn.Message?) throws -> [String: Any] {
        guard case let .string(value) = message,
              let fields = try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any]
        else { throw NBVoiceTurn.Failure.invalid }
        return fields
    }

    static func block(_ turn: NBVoiceTurn, index: Int) throws -> Data {
        guard case let .data(data) = try turn.nextMessage() else { throw NBVoiceTurn.Failure.invalid }
        precondition(data.count > 22 && data[16..<20].reduce(0) { $0 * 256 + Int($1) } == index)
        return data
    }

    static func append(_ turn: NBVoiceTurn, _ samples: [Float], final: Bool) throws {
        var done = false
        var failure: Error?
        try turn.append(samples, final: final) { error in failure = error; done = true }
        let deadline = Date().addingTimeInterval(3)
        while !done && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        precondition(done)
        if let failure { throw failure }
    }

    // Queue many callbacks before the main queue can drain any of them. Socket replacement
    // may reset the send cursor, but must not reset the codec or change the order of frames.
    static func checkQueuedCapture() throws {
        let turn = try makeTurn(gateway: true)
        let reference = try NBOpus()
        var expected: [Data] = []
        var completed = 0
        let chunks = 50
        for i in 0..<chunks {
            let samples = (0..<(i == chunks - 1 ? 87 : 1707)).map { Float(($0 + i) % 137) / 200 }
            let last = i == chunks - 1
            expected += try reference.append(samples, final: last)
            try turn.append(samples, final: last) { error in
                precondition(Thread.isMainThread && error == nil && completed == i)
                completed += 1
            }
            if i == 13 { turn.disconnect() }
        }
        precondition(!turn.finished)
        let deadline = Date().addingTimeInterval(5)
        while !turn.finished && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        precondition(completed == chunks && turn.finished)
        _ = try control(turn.nextMessage())
        try turn.accept("ready", next: 0)
        for (index, payload) in expected.enumerated() {
            let data = try block(turn, index: index)
            precondition(data.dropFirst(20) == payload)
            try turn.accept("ack", next: index + 1)
        }
        let commit = try control(turn.nextMessage())
        precondition(commit["count"] as? Int == expected.count)
        print("PASS queued capture retains byte order and final partial frame across disconnect")
    }

    static func main() throws {
        try checkQueuedCapture()
        let turn = try makeTurn(gateway: true)
        for _ in 0..<26 { try append(turn, Array(repeating: 0, count: 1707), final: false) }
        let first = try control(turn.nextMessage())
        precondition(first["type"] as? String == "begin" && first["task_id"] as? String == turn.id)
        guard try turn.nextMessage() == nil else { fatalError("sent before ready") }
        try turn.accept("ready", next: 0)
        let initial = try (0..<24).map { try block(turn, index: $0) }
        let beforeDrop = turn.uploadBytes
        precondition(beforeDrop > initial.reduce(0) { $0 + $1.count })
        guard try turn.nextMessage() == nil else { fatalError("window exceeded") }
        do {
            try turn.accept("ack", next: 25)
            fatalError("accepted unsent data")
        } catch NBVoiceTurn.Failure.invalid {}
        print("PASS ready, 24 outstanding blocks, invalid ACK")

        turn.disconnect()
        turn.disconnect() // connection attempt failed before sending anything
        precondition(turn.recoveries == 1 && turn.uploadBytes == beforeDrop)
        try append(turn, [0], final: true)
        let resumed = try control(turn.nextMessage())
        precondition(resumed["task_id"] as? String == turn.id)
        try turn.accept("ready", next: 20)
        let replay = try block(turn, index: 20)
        precondition(initial[20] == replay && turn.uploadBytes > beforeDrop + replay.count)
        var count = 21
        while let message = try turn.nextMessage() {
            if case .data = message { count += 1; continue }
            let commit = try control(message)
            precondition(commit["type"] as? String == "commit" && commit["count"] as? Int == count)
        }
        precondition(count > 26 && turn.committed && turn.needsAcknowledgement)
        try turn.accept("ack", next: count)
        guard try turn.nextMessage() == nil else { fatalError("double commit") }
        print("PASS offline finish, resume, tail, ordered commit before last ACK")

        turn.disconnect()
        _ = try control(turn.nextMessage())
        try turn.accept("ready", next: 0)
        let restarted = try block(turn, index: 0)
        precondition(restarted == initial[0])
        print("PASS replay after gateway cache expiry")

        let legacy = try makeTurn(gateway: false)
        try append(legacy, [0.5], final: true)
        let frame = try legacy.nextMessage()
        guard case let .string(text) = frame else { fatalError("legacy payload") }
        precondition(legacy.uploadBytes == text.utf8.count)
        let original = try control(frame)
        legacy.disconnect()
        let resent = try control(legacy.nextMessage())
        let end = try control(legacy.nextMessage())
        precondition(original["task_id"] as? String != resent["task_id"] as? String)
        precondition(original["data"] as? String == resent["data"] as? String && end["is_final"] as? Bool == true)
        print("PASS legacy replay under fresh wire ID")
        precondition(legacy.uploadBytes > text.utf8.count * 2 && legacy.recoveries == 1)
        print("PASS byte totals include retries and ignore empty reconnect attempts")
    }
}
