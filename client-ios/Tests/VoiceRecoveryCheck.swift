import Foundation

// Loopback-only dependencies for the standalone check. No app profile or Keychain access.
struct NBConfig {
    let connectionKey = "loopback"
    let usesGateway = true
    let usesSSH = false
    let asrURL = URL(string: "ws://127.0.0.1:\(Int(CommandLine.arguments[1])!)/")
    func authorize(_ request: inout URLRequest) -> Bool { request.url == asrURL }
}

final class NBRemote {
    static let shared = NBRemote()
    func reset() {}
    func prepare(_ config: NBConfig, completion: @escaping (Bool) -> Void) { completion(true) }
}

@main
enum VoiceRecoveryCheck {
    static func main() {
        let client = NBASRClient()
        let id = UUID().uuidString
        let scenario = CommandLine.arguments[2]
        var opens = 0
        var results = 0
        func submit(_ task: String) {
            client.sendAudioChunk(taskId: task, samples: Array(repeating: 0, count: 32511),
                                  isFinal: true, timeStart: Date().timeIntervalSince1970,
                                  context: "", language: "auto")
        }
        client.onInterrupted = { fatalError($0) }
        client.onOpen = {
            opens += 1
            if scenario == "cancel", opens == 1 {
                submit(UUID().uuidString)
                client.discardAudio()
                submit(id)
            }
        }
        client.onResult = { task, final, text, _, transfer in
            precondition(task == id && final && text == "ok")
            results += 1
            let retries = ["resume", "silent"].contains(scenario) ? 1 : 0
            precondition(transfer?.recoveries == retries && opens == retries + 1)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                precondition(results == 1)
                client.stop()
                exit(0)
            }
        }
        client.connect(NBConfig())
        // Queue and finish the turn before the WebSocket handshake completes.
        if scenario != "cancel" { submit(id) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 13) { fatalError("No final result") }
        RunLoop.main.run()
    }
}
