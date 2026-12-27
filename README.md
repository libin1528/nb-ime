<p align="center">
  <img src="design/readme/app-icon.png" width="96" alt="NB Voice Input icon">
</p>

<h1 align="center">NB Voice Input</h1>

<p align="center">
  <b>Hold to speak. Release to write. Double-tap or tap ✦ AI to act.</b><br>
  A privacy-first native voice IME &amp; lightweight AI Agent for <b>macOS &amp; iPhone</b> — unified by the <i>Light &amp; Voice Staff</i> visual language, living personal memory, natural-language input habits, and gesture-driven mobile editing.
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
  <a href="#1--ai-mode-output-first-lightweight-agent">✦ AI Mode</a> ·
  <a href="#2-personal-memory--natural-language-habits">Memory &amp; Habits</a> ·
  <a href="#3-privacy-first--unified-models">Privacy &amp; Models</a> ·
  <a href="#4-iphone-edition-voice-staff--spells">iPhone Edition</a> ·
  <a href="#5-native-macos-craft--remote-windows">macOS &amp; Remote</a> ·
  <a href="#build-yours-with-an-ai-agent">Use with AI</a> ·
  <a href="#architecture">Architecture</a>
</p>

<br>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/ios-showcase-en-dark.png">
    <img src="design/readme/ios-showcase-en.png" width="880" alt="NB Voice Input for iPhone: Voice Dashboard & Playground, Gesture Spells & AI Mode, and adaptive themes">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/skins-showcase-en-dark.png">
    <img src="design/readme/skins-showcase-en.png" width="880" alt="Native macOS skins alongside Light & Voice Staff and Little Ghost">
  </picture>
</p>

---

## 1. ✦ AI Mode: Output-First Lightweight Agent

Voice editing has evolved into **✦ AI** — not a cluttered chat window, but a lightweight, output-first Agent built to put finished text directly at your cursor across both **macOS** and **iPhone**.

- **One Gesture, Context-Aware Action** —
  - **Empty input / no selection**: Hold `✦ AI` on iPhone or **double-tap-hold** your hotkey on Mac to ask questions, draft copy, or run commands — the result drops straight into your input box with a minimal borderless feedback strip.
  - **Existing input / selected text**: Hold `✦ AI` (iPhone) or single-tap-hold on selected text (Mac) to rewrite, tighten, translate, or request multiple candidates (`1–5` choices, `D` diff toggle, `←` step back, long-press refine).
- **Parallel Fix + Memory & Habit Extraction** — Tell AI *"fix my wife's name and remember it"* or *"format expense entries like this from now on"*. In a single pass, it corrects your current text **and** proposes a memory entry, hotword, or reusable formatting habit (with voice homophone spelling hints so characters are never misheard).
- **Honest Tool Boundaries (Zero Hallucination)** — Guided by an explicit `available_tools` manifest, AI refuses tasks that require live tools it doesn't have yet (such as real-time exchange rates, setting alarms, or web lookups) instead of guessing — and automatically logs each unmet request into a frequency-ranked **Missing Tools Log** (`missing_tools.json`) to prioritize future capabilities.
- **Cross-Platform Unified Core** — Both macOS and iPhone run the same system prompt, composite JSON protocol (`candidates` + `proposal` + `missing_tool`), and visual language: warm **sunset gold** for dictation, shifting to **lilac-blue + four-point star** for AI mode and selection rewrites.

---

## 2. Personal Memory & Natural-Language Habits

Most voice IMEs ask you to babysit endless hotword tables and brittle find-and-replace rules. **NB replaces them with one living, plain-text `memory.md` plus natural-language Input Habits.**

- **Remembers people, tone, and active work** — Instead of blind string substitution, the model understands who you collaborate with and what you are building, disambiguating names in context without corrupting ordinary words.
- **Natural-Language Input Habits (Scene Rules)** — Skip complex rule forms: hold to speak how you want a category formatted (e.g., expense logging, meeting takeaways, bilingual replies). A **0 ms local keyword pre-filter** checks every dictation — normal sentences pay zero extra latency, while matching scenes auto-format to your habit.
- **Mac ↔ iPhone Two-Way Learning Loop** — Confirmed edits and AI proposals surface in the **Memory** tab and sync back to your Mac via [`tools/ios_sync_server.py`](tools/ios_sync_server.py) so both devices evolve together.
- **Zero Latency Tax** — `memory.md` sits in the fixed `system` prefix to hit prompt caching on both local Q4 and cloud Flash engines.

| | Traditional word lists | NB Memory & Input Habits |
|---|---|---|
| **Knowledge model** | Isolated tokens & global string rules | People & roles, speaking habits, active project context, scene formatting rules |
| **Maintenance** | Manual entry, dedupe, pruning | Parallel AI extraction + hold-to-speak natural-language editing |
| **Safety** | Blind global replacement risks false positives | Slot-level allowlist + mechanical fidelity guardrails |

---

## 3. Privacy-First & Unified Models

**Your voice stays yours — and every cloud & local layer is cleanly unified.**

- **Self-hosted speech recognition** — Paired iPhones and Macs stream audio over encrypted SSH / **Voice V2 (WSS + Opus with resume)** to your own GPU box (`CapsWriter-Offline` + `Qwen3-ASR-1.7B`), or run completely offline with macOS 26's built-in on-device speech recognition.
- **Unified Cloud Model Interface** — Dictation polishing and `✦ AI` share a single cloud configuration: built-in **DeepSeek V4 Flash** (`deepseek-flash`) or any **OpenAI-compatible API**, freely paired with local **Qwen3.5-4B (Q4)**. Audio stays on your own infrastructure; clean short sentences can skip the model.
- **Shared Deterministic Guardrails** — macOS and iPhone share the same pure-Foundation Swift guardrails: hotword-echo retry, literal 0 ms voice-edit parsing ([`VoiceEditCommand.swift`](client-mac/Sources/VoiceEditCommand.swift)), and mechanical post-polish verification that rejects hallucinated insertions, dropped negations, or altered numbers.
- **Built for Sub-Second Feel** — Adaptive VAD tail trimming, leading-silence crop, a 128-window LRU mel encoder cache (saving 100–345 ms on longer utterances), and deterministic `temperature = 0.0` decoding.

---

## 4. iPhone Edition: Voice Staff & Spells

A zero-app-switching native iOS keyboard extension ([`client-ios/`](client-ios/)) refined for mobile ergonomics, airiness, and speed.

- **Light & Voice Staff Default Skin** — A calm 120 Hz 3-string physics voice staff with zero idle halo clutter, spacious 46 pt keys, sunset-gold strings for dictation, and lilac-blue strings for `✦ AI` — plus a borderless top-bar AI feedback strip with zero layout shift.
- **0 ms In-Keyboard Direct Capture** — A warm-standby audio bridge pre-warms the mic when the keyboard opens and keeps a 120 ms ring pre-roll buffer. Press anywhere on the canvas and speak immediately without jumping to a host app.
- **Built-in Rime Companion Typing Keyboard** — Switch effortlessly to an integrated 26-key Pinyin, T9, or English keyboard at the exact same canvas height whenever talking out loud isn't convenient.
- **Customizable Gesture Spells** — Draw directly on the idle canvas with trend-tinted luminous trails:
  - **Swipes**: `←` Clear All · `→` Undo / Restore · `↑` Send · `↓` Paste Text
  - **Shapes**: `↵` Mirror-L Soft Newline · `∟` Forward-L Copy All · `○` Circle · `△` Up Triangle · `▽` Down Triangle (plus customizable text snippets & actions in **Settings → Gestures & Spells**).
- **Theme Center** — Switch between **Light & Voice Staff**, **Azeroth Arcane** (forged bevel keycaps + GPU `CAEmitterLayer` magic particles), and **Rose Dragon**, all adapting automatically to Light and Dark Mode.

---

## 5. Native macOS Craft & Remote Windows

Pure Swift & AppKit with zero third-party dependencies, tuned down to concentric corner radii, optical baselines, and 120 Hz physics motion.

- **One Hotkey, Two Modes** — Single-tap-hold to dictate (or AI-edit selected text); **double-tap-hold** within 0.45 s to open `✦ AI` mode directly anywhere; triple short-tap to repeat your last result.
- **Light & Voice Staff, Little Ghost & Classic Skins** — Defaults to the unified **Light & Voice Staff** floating capsule (sunset gold for voice, lilac-blue + four-point star for AI & selection edits), alongside **Little Ghost** (a persistent caret-chasing desktop companion), **Antigravity**, **AI Glow**, **Frosted Glass**, and **Minimal Flat**.
- **Inline Selection Preview & Multi-Choice AI** — Select text in any Mac app, hold your shortcut, and speak the change. Preview diffs inline in the unified lilac-blue frosted panel, press `D` to compare, `1–5` to pick a candidate, `←` to step back, or hold again to refine before confirming.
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
and lightweight AI agent with personal memory, natural-language input habits,
unified local/cloud models, and mobile gesture spells. Clone it, read README.md
and docs/setup-with-agent.md first, ask me everything you need in one go, then pick
the simplest path for my machine (use macOS 26's built-in offline speech recognition
if I don't have a GPU box). Build, configure, and verify each step yourself — only
hand me manual steps like granting permissions.
```

| Start here | What you'll find |
|---|---|
| [`docs/setup-with-agent.md`](docs/setup-with-agent.md) | Agent setup playbook: backend choices, verification steps, pitfalls |
| [`client-mac/Sources/`](client-mac/Sources/) | Feature-per-file Swift / AppKit macOS client (zero dependencies) |
| [`client-ios/`](client-ios/) | Native iOS app & keyboard extension sharing pure-Foundation AI & guardrail cores |
| [`tools/ios_sync_server.py`](tools/ios_sync_server.py) | Zero-dependency LAN two-way sync bridge for `memory.md` & edit feedback |
| [`server/`](server/) | Self-hosted ASR, Voice V2 WSS+Opus gateway, 128-window encoder cache & LLM proxy |

---

## Architecture

Mac and iPhone clients handle audio capture, Light & Voice Staff HUD / keyboard UX, deterministic guardrails, personal memory, and the lightweight AI Agent protocol — connecting over LAN / SSH tunnel (or Voice V2 WSS) to optional self-hosted ASR and local/cloud LLM endpoints.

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
| Unified AI Agent core | [`NBAICore.swift`](client-mac/Sources/NBAICore.swift) · [`AIAssistant.swift`](client-mac/Sources/AIAssistant.swift) · [`NBAISystem.swift`](client-ios/Shared/NBAISystem.swift) · [`CustomLLM.swift`](client-mac/Sources/CustomLLM.swift) | Cross-platform output-first AI prompt & composite JSON protocol (`candidates` + `proposal` + `missing_tool`), homophone spelling hints, 0 ms scene-rule matcher, anti-hallucination missing-tool logger, and unified OpenAI-compatible / DeepSeek V4 Flash routing |
| iPhone keyboard, AI & typing | [`KeyboardViewController.swift`](client-ios/Keyboard/KeyboardViewController.swift) · [`NBAIPanelView.swift`](client-ios/Keyboard/NBAIPanelView.swift) · [`NBHabitStrategyView.swift`](client-ios/App/NBHabitStrategyView.swift) · [`NBTypingKeyboardView.swift`](client-ios/Keyboard/NBTypingKeyboardView.swift) · [`GestureSpell.swift`](client-ios/Shared/GestureSpell.swift) | 0 ms warm-standby `WKWebView` audio capture, Light & Voice Staff canvas, borderless AI feedback strip, hold-to-speak habit editor, integrated Rime 26-key/T9 typing keyboard, and 9+ geometric gesture spells |
| macOS HUD, skins & selection | [`VoiceStaff.swift`](client-mac/Sources/VoiceStaff.swift) · [`CapsuleSkin.swift`](client-mac/Sources/CapsuleSkin.swift) · [`Capsule.swift`](client-mac/Sources/Capsule.swift) · [`SelectionPreview.swift`](client-mac/Sources/SelectionPreview.swift) · [`SelectionSession.swift`](client-mac/Sources/SelectionSession.swift) · [`GhostCompanion.swift`](client-mac/Sources/GhostCompanion.swift) | 120 Hz 3-string physics **Light & Voice Staff** default skin (gold voice / lilac-blue AI), unified lilac-blue selection diff & multi-choice overlay, 60 FPS Bézier **Little Ghost**, and `NSGlassEffectView` |
| Global hotkeys & audio | [`Hotkey.swift`](client-mac/Sources/Hotkey.swift) · [`ShortTapRepeat.swift`](client-mac/Sources/ShortTapRepeat.swift) · [`Audio.swift`](client-mac/Sources/Audio.swift) · [`AdaptiveTail.swift`](client-mac/Sources/AdaptiveTail.swift) · [`AudioPreprocess.swift`](client-mac/Sources/AudioPreprocess.swift) | Single-tap-hold dictation, double-tap-hold direct AI mode, triple short-tap repeat, `CGEventTap` keyboard/mouse triggers, plug/unplug mic recovery, and +12 dB soft-limiting AGC |
| Memory & guardrails | [`MemoryStore.swift`](client-mac/Sources/MemoryStore.swift) · [`VoiceEditCommand.swift`](client-mac/Sources/VoiceEditCommand.swift) · [`Polish.swift`](client-mac/Sources/Polish.swift) · [`PolishFidelity.swift`](client-mac/Sources/PolishFidelity.swift) · [`HotwordEcho.swift`](client-mac/Sources/HotwordEcho.swift) | Hot-reloading `memory.md`, cross-platform literal voice-edit parser, prefix-cached polishing, slot-level allowlist, and mechanical fidelity checks |
| Streaming, Voice V2 & delivery | [`AppController.swift`](client-mac/Sources/AppController.swift) · [`NBVoiceGateway.swift`](client-ios/Shared/NBVoiceGateway.swift) · [`gateway.py`](server/voice_v2/gateway.py) · [`encoder_cache.py`](server/encoder_cache.py) · [`NativeTextDelivery.swift`](client-mac/Sources/NativeTextDelivery.swift) | Voice V2 WSS + Opus transport with resume, single-upload preview/final sharing, 128-window LRU mel cache, and clipboard-preserving focus-verified text delivery |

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

Select your Apple Development Team, configure the shared App Group for both targets and install to a connected iPhone. [Pair the phone for SSH](client-ios/REMOTE.md) to use dictation, polishing and AI mode away from the office. For two-way memory sync, switch to direct mode on a trusted LAN and start `python3 tools/ios_sync_server.py --port 16119` on your Mac.

**Server (optional LAN GPU box)** — see [`server/README.md`](server/README.md) for `CapsWriter-Offline`, `Qwen3-ASR`, Voice V2 gateway, and `llama-server` setup.

**Local data** — Stored locally under `~/Library/Application Support/NBIME/` (`memory.md`, `config.json`, `missing_tools.json`, `history.json`, `recordings/`, `edits/edits.jsonl`) and `~/Library/Logs/NBIME.log`.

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
