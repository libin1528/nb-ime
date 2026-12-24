<p align="center">
  <img src="design/readme/app-icon.png" width="96" alt="NB Voice Input icon">
</p>

<h1 align="center">NB Voice Input</h1>

<p align="center">
  <b>Hold to speak. Release to write.</b><br>
  A privacy-first native voice IME for <b>macOS &amp; iPhone</b> — powered by a personal memory that learns how you speak, composable local/cloud models, and gesture-driven mobile editing.
</p>

<p align="center">
  <b>English</b> · <a href="README.zh.md">简体中文</a> · <a href="README.ja.md">日本語</a>
</p>

<p align="center">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="iOS 17+" src="https://img.shields.io/badge/iOS-17%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-AppKit%20%26%20SwiftUI-111111?style=flat-square&logo=swift&logoColor=white">
  <img alt="Zero Dependencies" src="https://img.shields.io/badge/dependencies-none-111111?style=flat-square">
  <img alt="MIT License" src="https://img.shields.io/badge/license-MIT-111111?style=flat-square">
</p>

<p align="center">
  <a href="#1-personal-memory-not-word-lists">Personal Memory</a> ·
  <a href="#2-privacy-first--composable-models">Privacy &amp; Models</a> ·
  <a href="#3-iphone-edition--gesture-spells">iPhone &amp; Spells</a> ·
  <a href="#4-native-macos-craft--remote-windows">macOS &amp; Remote</a> ·
  <a href="#build-yours-with-an-ai-agent">Use with AI</a> ·
  <a href="#architecture">Architecture</a>
</p>

<br>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/ios-showcase-en-dark.png">
    <img src="design/readme/ios-showcase-en.png" width="880" alt="NB Voice Input for iPhone: Voice Dashboard & Playground, Gesture Spells & Push-to-Edit, and Azeroth Arcane adaptive theme">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/skins-showcase-en-dark.png">
    <img src="design/readme/skins-showcase-en.png" width="880" alt="Native macOS skins: Antigravity, AI Glow, Frosted Glass, and Minimal Flat">
  </picture>
</p>

---

## 1. Personal Memory, Not Word Lists

Most voice IMEs ask you to babysit endless hotword tables and brittle find-and-replace rules. **NB replaces all of them with one living, plain-text file on your machine: `memory.md`.**

- **Remembers people, tone, and active work** — Instead of blind string substitution, the model understands who you collaborate with and what you are building, disambiguating names in context without corrupting ordinary words.
- **Mac ↔ iPhone two-way learning loop** — Every confirmed *edit → send* cycle on iPhone queues a lightweight learning signal, surfaces one-tap suggestions in the **Memory** tab, and syncs back to your Mac via [`tools/ios_sync_server.py`](tools/ios_sync_server.py) so both devices evolve together.
- **Agent-maintained, zero maintenance** — Copy your local usage prompt to your AI agent whenever you like; it refines `memory.md` and hot-reloads on the very next utterance.
- **Zero latency tax** — `memory.md` sits in the fixed `system` prefix to hit prompt caching on both local Q4 and cloud Flash engines.

| | Traditional word lists | NB Personal Memory |
|---|---|---|
| **Knowledge model** | Isolated tokens & global string rules | People & roles, speaking habits, active project context |
| **Maintenance** | Manual entry, dedupe, pruning | Confirmed-edit auto-suggestions + one-click AI agent review |
| **Safety** | Blind global replacement risks false positives | Slot-level allowlist + mechanical fidelity guardrails |

---

## 2. Privacy-First & Composable Models

**Your voice stays yours — and you choose every layer of the stack.**

- **Self-hosted speech recognition** — Paired iPhones and Macs can stream audio over SSH to your own GPU box (`CapsWriter-Offline` + `Qwen3-ASR-1.7B`), or run completely offline with macOS 26's built-in on-device speech recognition.
- **Freely composable polishing** — Mix and match local **Qwen3.5-4B (Q4)** and cloud **DeepSeek Flash** with a single tap on either Mac or iPhone. Flash receives text and relevant context. Audio stays on your own infrastructure. Clean short sentences can skip the model.
- **Shared deterministic guardrails** — Both macOS and iPhone run the same 11 pure-Foundation Swift guardrails: hotword-echo retry, literal 0 ms voice-edit parsing ([`VoiceEditCommand.swift`](client-mac/Sources/VoiceEditCommand.swift)), and mechanical post-polish verification that rejects hallucinated insertions, dropped negations, or altered numbers.
- **Built for sub-second feel** — Adaptive VAD tail trimming, leading-silence crop, a 128-window LRU mel encoder cache (saving 100–345 ms on longer utterances), and deterministic `temperature = 0.0` decoding.

---

## 3. iPhone Edition & Gesture Spells

A zero-app-switching native iOS keyboard extension ([`client-ios/`](client-ios/)) built to feel as fast and playful as desktop dictation.

- **0 ms In-Keyboard Direct Capture** — A warm-standby audio bridge pre-warms the mic when the keyboard opens and keeps a 120 ms ring pre-roll buffer. Press anywhere on the canvas and speak immediately without jumping to a host app.
- **Touch-Coupled Iridescent Halo** — No floating mic button. The Antigravity spectral aura blooms directly beneath your thumb and drops to 0 FPS when idle.
- **Selection-Free Full-Box Voice Edit** — Hold **Edit** and say *"make it more concise"* or *"change 3 pm to 5 pm"* — no fiddly mobile text selection needed. Literal edits execute locally in 0 ms; stylistic rewrites route to the LLM with one-swipe undo.
- **9 Customizable Gesture Spells** — Draw directly on the idle canvas with trend-tinted luminous trails that shift color as your stroke forms:
  - **Swipes**: `←` Clear All · `→` Undo / Restore · `↑` Send · `↓` Paste Text
  - **Shapes**: `↵` Mirror-L Soft Newline · `∟` Forward-L Copy All · `○` Circle · `△` Up Triangle · `▽` Down Triangle
  - Every cast unleashes a directional stardust wave — and an endearing **"wand fizzle"** puff of smoke and sparks when a spell misses or has no target. Rebind any gesture in **Settings → Gestures & Spells**.
- **Skin Center & *Azeroth Arcane*** — Switch between the minimalist iridescent canvas and a World of Warcraft-inspired **Azeroth Arcane** theme with forged bevel keycaps, GPU `CAEmitterLayer` rising magic particles, and automatic Light (*Stormwind Parchment*) / Dark (*Dalaran Starlight*) adaptation.

---

## 4. Native macOS Craft & Remote Windows

Pure Swift & AppKit with zero third-party dependencies, tuned down to concentric corner radii, optical baselines, and critically damped motion.

- **Five Native Skins & Little Ghost** — Including **Little Ghost**, a persistent desktop companion that rests translucent in any corner, flies above your caret on key-down, expresses every state purely through motion, dashes across words as they land, and pops a mint-green `✓` ripple before gliding home.
- **Select-to-Edit by Voice** — Select text in any Mac app, hold your shortcut, and speak the change. Preview diffs inline, press `D` to compare, `←` to step back, or hold again to refine before confirming.
- **Remote Windows over RustDesk** — Keep your microphone on Mac while dictating into a remote Windows 11 field. Pair the optional [Windows selection helper](windows-selection/README.md) to preview and confirm voice edits on remote selections too.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/ghost-showcase-en-dark.png">
    <img src="design/readme/ghost-showcase-en.png" width="880" alt="Little Ghost desktop companion: translucent idle, caret-chasing listen, orbital thinking, writing dash, and done ripple">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/settings-showcase-en-dark.png">
    <img src="design/readme/settings-showcase-en.png" width="880" alt="Minimalist native AppKit Settings window with sidebar navigation and live skin preview stage">
  </picture>
</p>

> [!NOTE]
> The default runtime UI strings in the app and iteration logs in `docs/` are currently authored in Chinese, while this homepage and all visual guides are English-first. Modern AI coding agents can localize the runtime UI to any language cleanly — hand them the whole repo.

---

## Build Yours with an AI Agent

> Personal utilities don't have to be one-size-fits-all installers — they can be reference repos you hand to your AI.

Clone and hand this repo to Claude Code, Codex, or Cursor:

```text
https://github.com/libin1528/nb-ime is a native macOS & iPhone voice input method
with personal memory, composable local/cloud models, and mobile gesture spells.
Clone it, read README.md and docs/setup-with-agent.md first, ask me everything you
need in one go, then pick the simplest path for my machine (use macOS 26's built-in
offline speech recognition if I don't have a GPU box). Build, configure, and verify
each step yourself — only hand me manual steps like granting permissions.
```

| Start here | What you'll find |
|---|---|
| [`docs/setup-with-agent.md`](docs/setup-with-agent.md) | Agent setup playbook: backend choices, verification steps, pitfalls |
| [`client-mac/Sources/`](client-mac/Sources/) | Feature-per-file Swift / AppKit macOS client (zero dependencies) |
| [`client-ios/`](client-ios/) | Native iOS app & keyboard extension sharing 11 pure-Foundation guardrails |
| [`tools/ios_sync_server.py`](tools/ios_sync_server.py) | Zero-dependency LAN two-way sync bridge for `memory.md` & edit feedback |
| [`server/`](server/) | Self-hosted ASR, 128-window encoder cache, and local LLM polishing scripts |

---

## Architecture

Mac and iPhone clients handle audio capture, floating/keyboard UX, deterministic guardrails, and personal memory, connecting over LAN / SSH tunnel to optional self-hosted ASR and LLM polishing services.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/arch-en-dark.png">
    <img src="design/readme/arch-en.png" width="840" alt="Client communicates over SSH tunnel with LAN GPU box running CapsWriter-Offline (Qwen3-ASR) and llama.cpp (Qwen3.5-4B)">
  </picture>
</p>

---

## Deep Dives

<details>
<summary><b>Code map — modules worth borrowing</b></summary>

<br>

| Area | Files | Highlights |
|---|---|---|
| iPhone keyboard & spells | [`KeyboardViewController.swift`](client-ios/NBKeyboard/KeyboardViewController.swift) · [`GestureSpell.swift`](client-ios/Shared/GestureSpell.swift) · [`KeyboardSkin.swift`](client-ios/Shared/KeyboardSkin.swift) · [`NBLearningStore.swift`](client-ios/Shared/NBLearningStore.swift) | 0 ms warm-standby `WKWebView` audio capture, 9 geometric gesture spells + "wand fizzle", GPU `CAEmitterLayer` *Azeroth Arcane* skin, and confirmed-edit learning queue |
| macOS HUD & skins | [`CapsuleSkin.swift`](client-mac/Sources/CapsuleSkin.swift) · [`Capsule.swift`](client-mac/Sources/Capsule.swift) · [`GhostCompanion.swift`](client-mac/Sources/GhostCompanion.swift) · [`AppearancePane.swift`](client-mac/Sources/AppearancePane.swift) | Five native skins including 60 FPS Bézier caret-chasing **Little Ghost**, `NSGlassEffectView`, layered `NSVisualEffectView`, voice-reactive halo, and 1px hairline |
| Global hotkeys & audio | [`Hotkey.swift`](client-mac/Sources/Hotkey.swift) · [`Audio.swift`](client-mac/Sources/Audio.swift) · [`AdaptiveTail.swift`](client-mac/Sources/AdaptiveTail.swift) · [`AudioPreprocess.swift`](client-mac/Sources/AudioPreprocess.swift) | `CGEventTap` keyboard & mouse triggers, plug/unplug mic recovery, adaptive tail trimming, 150 ms pre-roll crop, and +12 dB soft-limiting AGC |
| Memory & guardrails | [`MemoryStore.swift`](client-mac/Sources/MemoryStore.swift) · [`VoiceEditCommand.swift`](client-mac/Sources/VoiceEditCommand.swift) · [`Polish.swift`](client-mac/Sources/Polish.swift) · [`PolishFidelity.swift`](client-mac/Sources/PolishFidelity.swift) · [`HotwordEcho.swift`](client-mac/Sources/HotwordEcho.swift) | Hot-reloading `memory.md`, cross-platform literal voice-edit parser, prefix-cached polishing, slot-level allowlist, and mechanical fidelity checks |
| Streaming & delivery | [`AppController.swift`](client-mac/Sources/AppController.swift) · [`encoder_cache.py`](server/encoder_cache.py) · [`NativeTextDelivery.swift`](client-mac/Sources/NativeTextDelivery.swift) | Single-upload preview/final audio sharing, 128-window LRU mel cache, and clipboard-preserving focus-verified text delivery |

</details>

<details>
<summary><b>Hard-won engineering notes & benchmarks</b></summary>

<br>

- **Hotword echo on silence/weak audio**: ASR models hallucinate their own hotword prompt when speech is quiet. Detect suspicious runs and retry once without hotwords; reject empty/suspicious retries instead of falling back.
- **"Bad recognition" is usually microphone gain**: Raising wireless mic gain from -47 dB to -30 dB eliminated most errors. Pure silence is never sent; short accidental taps (< 1.5 s) dismiss silently.
- **`AVAudioEngine` quirks**: Locks onto its creation device (rebuild on device change/wake), must tap with the mic's `inputFormat`, and must stop before removing the tap.
- **Deterministic Qwen3-ASR (`temperature = 0.0`)**: Once orphan Windows processes are cleaned up, `temperature = 0.0` runs loop-free — 20 real clips × 2 runs jumped from 85% → 100% consistency, with max latency dropping from 1.92 s → 1.70 s.
- **Small LLM polishing guardrails**: Never rely on prompts alone. Mechanically reject hallucinated insertions, dropped hotwords/pronouns, over-deletions, or timeouts — and skip the model on clean short sentences.
- **Windows server pitfalls**: Always pass `--no-mmap` to `llama.cpp` on Windows (RAM drops from 5.7 GB → 834 MB); kill child `start_server` processes explicitly since `schtasks /end` orphans GPU memory.

</details>

<details>
<summary><b>Build from source, local data & debug CLI</b></summary>

<br>

**macOS (macOS 26 + Xcode Command Line Tools)**

```bash
cd client-mac && ./build.sh
```

Installs the signed macOS app bundle to `~/Applications/` and launches it (`--no-run` builds without launching; `--icon` regenerates `AppIcon.icns`). Add your keychain developer certificate name to `client-mac/sign-identity.local` to preserve Accessibility permission across rebuilds.

**iPhone (iOS 17+ & Xcode)**

```bash
python3 client-ios/generate_project.py
open client-ios/NBIME.xcodeproj
```

Select your Apple Development Team, configure the shared App Group for both targets and install to a connected iPhone. [Pair the phone for SSH](client-ios/REMOTE.md) to use dictation, polishing and editing away from the office. For two-way memory sync, switch to direct mode on a trusted LAN and start `python3 tools/ios_sync_server.py --port 16119` on your Mac.

**Server (optional LAN GPU box)** — see [`server/README.md`](server/README.md) for `CapsWriter-Offline`, `Qwen3-ASR`, and `llama-server` setup.

**Local data** — Stored locally under `~/Library/Application Support/NBIME/` (`memory.md`, `config.json`, `history.json`, `recordings/`, `edits/edits.jsonl`) and `~/Library/Logs/NBIME.log`.

```bash
NBIME --mic-test --rounds 20                   # Mic frame & sleep/wake recovery test
NBIME --test-file clip.wav --preview on        # Real-time replay with live preview
python3 tools/eval_edits.py --limit 20 --runs 2 # Consistency, CER & latency regression
```

*This is a personal tool — no feature requests or maintenance guarantees. Fork it, or hand it to your AI to build your own.*

</details>

---

## Credits & License

Built on top of [CapsWriter-Offline](https://github.com/HaujetZhao/CapsWriter-Offline) (MIT), [Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR) (Apache-2.0), [Qwen3.5-4B](https://huggingface.co/Qwen/Qwen3.5-4B) (Apache-2.0), and [llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT). None are bundled in this repository.

Released under the [MIT License](LICENSE). Take the code, docs, and designs and make them yours.
