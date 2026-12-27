# Build your own NB

[Back to NB Voice Input](../README.md)

NB is a source project for **macOS 26+** and **iOS 17+**. Both clients need a speech recognition service. You can run it on a computer you control. The apps and most of the detailed setup notes are in Chinese.

## Where your data goes

**Speech.** Your Mac or iPhone sends audio and vocabulary hints to the speech service you configure. To keep audio on hardware you control, host that service and any gateway yourself. On Mac, hints can include terms from the current app or nearby text. Final dictation still requires a speech service.

**Transport.** Direct LAN connections can use plain WebSockets and HTTP. For remote speech, NB supports SSH tunnels and Voice V2. Voice V2 streams Opus over WSS, acknowledges chunks and can resume interrupted uploads. The gateway decodes audio before passing it to the recognizer. Any proxy that terminates TLS is part of that trust boundary.

**Text.** A language model can receive transcripts for cleanup. AI requests can also include selected or nearby text, saved names, memories and formatting rules. A proxy can forward these to a cloud provider.

**Clipboard.** When you ask AI to draft or rewrite on Mac, the request includes up to 600 characters of available clipboard text. The iPhone keyboard can include the same amount with Full Access. Its clipboard context setting is on by default. Turn off **参考剪贴板内容** to exclude it from AI requests.

- **Mac** — Choose local Q4 and point it at your own model server for cleanup, voice edits and AI. In cloud mode, AI can fall back from your custom endpoint to the Flash proxy, then to Q4. [Check the route](../client-mac/Sources/VoiceEdit.swift)
- **iPhone** — Check both text cleanup and AI. The standard configuration starts with cloud cleanup. Choosing local cleanup alone still allows AI and saved formatting rules to use a separate API or the Flash proxy. [Check the route](../client-ios/Shared/NBAISystem.swift)

**History.** Both apps can store history and personal memory. Mac keeps up to [20 recent recordings](../client-mac/Sources/Recordings.swift) for playback. With edit tracking enabled, it logs corrections and separately keeps up to [300 clips of corrected entries](../client-mac/Sources/Edits.swift) under `edits/`. Client and server logs can contain transcripts.

**Optional sync.** The [LAN sync service](../tools/ios_sync_server.py) exchanges vocabulary, memory, preferences and edit feedback with your Mac. It uses plain HTTP without authentication. Use it only in direct mode on a trusted private network.

## Code map

The reference deployment pairs CapsWriter-Offline and Qwen3-ASR for speech with llama.cpp and Qwen3.5-4B for local text processing. Follow a request through the implementation below.

| Stage | Mac | iPhone | What to inspect |
| --- | --- | --- | --- |
| Capture and upload | [ASR client](../client-mac/Sources/Network.swift) | [ASR client](../client-ios/Shared/NBASRClient.swift) | [Voice V2 gateway](../server/voice_v2/gateway.py) decodes audio and tracks upload progress. |
| Text cleanup | [Polish](../client-mac/Sources/Polish.swift) | [Text pipeline](../client-ios/Shared/NBTextPipeline.swift) | The client chooses the provider and [checks the result](../client-mac/Sources/PolishFidelity.swift). |
| AI requests | [Context and tools](../client-mac/Sources/NBAICore.swift) | [Context and routing](../client-ios/Shared/NBAISystem.swift) | Check the fields included in the request and what the [Flash proxy](../server/transcribe_api.py) forwards. |
| Insert text | [App controller](../client-mac/Sources/AppController.swift) | [Keyboard controller](../client-ios/Keyboard/KeyboardViewController.swift) | Check where the client applies an edit or inserts a draft. |

For troubleshooting and historical measurements, see the [engineering notes](engineering.md).

## First dictation

1. **Choose a speech server.** The [reference setup](../server/README.md) runs CapsWriter-Offline with Qwen3-ASR on a GPU computer. Replace the example host names and addresses with your own. For remote access, see [SSH pairing](../client-ios/REMOTE.md) or the [Voice V2 gateway](../server/voice_v2/README.md).
2. **Build one client.** Follow the Mac or iPhone steps below. Review the speech and text endpoints before using personal material.
3. **Try a short sentence.** In an empty note, hold the shortcut or press and hold the keyboard canvas, say “Coffee at ten,” then release. Check that the sentence appears once at the cursor.

### Mac

Read the [build script](../client-mac/build.sh) first. Even with `--no-run`, it **replaces** the app at `~/Applications/NB 输入法.app`. Back up an existing install before proceeding.

```sh
cd client-mac
./build.sh --no-run
```

For repeat builds, put your signing identity in `client-mac/sign-identity.local` before building. Set your connection in `~/Library/Application Support/NBIME/config.json` before first launch. The [Mac setup notes](setup-with-agent.md#第三步配置客户端) describe the fields. Use the self-hosted server path for the existing client. The Apple Speech option in those notes requires development. Launch NB, grant microphone and Accessibility access, and hold Right Option to dictate.

### iPhone

Open the [Xcode project](../client-ios/NBIME.xcodeproj). Configure signing, bundle identifiers and a matching App Group for the app and keyboard extension. Update the [shared group ID](../client-ios/Shared/NBConfig.swift) to match. Build for your phone, configure the server in the app, enable the NB keyboard and allow Full Access. Follow the [pairing guide](../client-ios/REMOTE.md) for your own server.

## AI tools

**Available today.** Rewrite or translate text, draft a reply from the clipboard, save a name, or teach NB a recurring format. For example, try “When I dictate meeting notes, put decisions first and next steps underneath.” Results depend on your model.

- On **Mac**, select text and hold the shortcut to edit. Review the result before replacing the selection. To start a fresh draft, tap once and hold the second press.
- On **iPhone**, hold **✦ AI** with text in the field to revise it, or with an empty field to draft something new.

**What’s next.** More tools are planned. NB can log requests for missing tools. It cannot currently look up live exchange rates, search the web or set an alarm. See the tool lists for [Mac](../client-mac/Sources/NBAICore.swift) and [iPhone](../client-ios/Shared/NBAISystem.swift).

## Customize your setup

- [Mac voice waveform](../client-mac/Sources/VoiceStaff.swift)
- [iPhone gestures](../client-ios/Shared/NBConfig.swift) and the [Murloc keyboard](../client-ios/Shared/NBMurlocView.swift)
- [Remote Windows editing over RustDesk](../windows-selection/README.md), with an optional Windows helper for selections

## Credits and license

NB is a personal project with no maintenance guarantee, released under the [MIT license](../LICENSE). Its reference setup uses [CapsWriter-Offline](https://github.com/HaujetZhao/CapsWriter-Offline), [Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR), [Qwen3.5-4B](https://huggingface.co/Qwen/Qwen3.5-4B) and [llama.cpp](https://github.com/ggml-org/llama.cpp). Check their respective licenses when choosing what to deploy.
