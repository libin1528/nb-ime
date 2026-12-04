import Foundation

/// 只记录同一轮的相对时间和状态。重连重认仍沿用起始轮次。
final class DictationTiming {
    let id: UUID
    private let pressed: TimeInterval
    private let previewEnabled: Bool
    private(set) var voice: TimeInterval?
    private var draft: TimeInterval?
    private(set) var released: TimeInterval?
    private var asr: TimeInterval?
    private var polished: TimeInterval?
    private var posted: TimeInterval?

    init(id: UUID, pressed: TimeInterval, previewEnabled: Bool) {
        self.id = id
        self.pressed = pressed
        self.previewEnabled = previewEnabled
    }

    func heardVoice(at time: TimeInterval) { if voice == nil { voice = time } }
    func showedDraft() { if draft == nil { draft = Self.now } }
    func release(at time: TimeInterval) { released = time }
    func recognized() { asr = Self.now }
    func finalized() { polished = Self.now }

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var releaseMilliseconds: Int { released.map { Int((Self.now - $0) * 1000) } ?? -1 }

    func report(_ outcome: String, console: Bool = false) {
        if outcome == "posted" { posted = Self.now }
        if outcome == "observed" {
            output("DICTATION_OBSERVED id=\(id.uuidString) observed_ms=\(ms(Self.now))", console: console)
            return
        }
        let line = "DICTATION_TIMING id=\(id.uuidString) outcome=\(outcome) preview=\(previewEnabled ? "on" : "off")"
            + " pressed_ms=0 voice_ms=\(ms(voice)) draft_ms=\(ms(draft)) released_ms=\(ms(released))"
            + " asr_ms=\(ms(asr)) polished_ms=\(ms(polished)) posted_ms=\(ms(posted))"
        output(line, console: console)
    }

    private func ms(_ stamp: TimeInterval?) -> String {
        stamp.map { String(Int((($0 - pressed) * 1_000).rounded())) } ?? "-"
    }

    private func output(_ line: String, console: Bool) {
        Log.w(line)
        if console { print(line) }
    }
}
