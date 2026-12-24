<p align="center">
  <img src="design/readme/app-icon.png" width="96" alt="NB Voice Input icon">
</p>

<h1 align="center">NB Voice Input</h1>

<p align="center">
  Hold to talk, release to type — a native <b>macOS &amp; iPhone</b> voice IME with personal memory that learns your habits, people, and active work.<br>
  <b>No manual word lists to maintain: your AI agent evolves its memory over time, syncing seamlessly across Mac, iPhone, and remote Windows via RustDesk.</b>
</p>

<p align="center">
  <b>English</b> · <a href="README.zh.md">简体中文</a> · <a href="README.ja.md">日本語</a>
</p>

<p align="center">
  <img alt="v0.4.0" src="https://img.shields.io/badge/version-0.4.0-111111?style=flat-square">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="iOS 17+" src="https://img.shields.io/badge/iOS-17%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-AppKit%20%26%20SwiftUI-111111?style=flat-square&logo=swift&logoColor=white">
  <img alt="Zero Dependencies" src="https://img.shields.io/badge/dependencies-none-111111?style=flat-square">
  <img alt="MIT License" src="https://img.shields.io/badge/license-MIT-111111?style=flat-square">
</p>

<p align="center">
  <a href="#iphone-edition">iPhone Edition</a> ·
  <a href="#an-ime-with-memory">Memory</a> ·
  <a href="#voice-input-on-windows-over-rustdesk">Remote Desktop</a> ·
  <a href="#skins--interface">Skins &amp; UI</a> ·
  <a href="#use-with-your-ai-agent">Use with AI</a> ·
  <a href="#architecture">Architecture</a> ·
  <a href="#deep-dives">Engineering Notes</a>
</p>

<br>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/skins-showcase-en-dark.png">
    <img src="design/readme/skins-showcase-en.png" width="880" alt="Four native macOS capsule skins: Antigravity, AI Glow, Frosted Glass, and Minimal Flat">
  </picture>
</p>

## iPhone Edition

> Bring the full desktop dictation craft, guardrails, and personal memory right into a zero-app-switching iOS keyboard extension ([`client-ios/`](client-ios/)).

- **0 ms In-Keyboard Direct Capture**: A warm-standby hidden `WKWebView` audio bridge pre-warms the mic stream when the keyboard appears and keeps a 120 ms ring pre-roll buffer — press anywhere on the canvas and speak immediately without waiting or jumping to a host app.
- **Touch-Coupled Iridescent Halo**: No floating mic button needed. Press anywhere on the full-bleed canvas and the Antigravity spectral aura blooms and flows directly beneath your thumb, dropping to 0 FPS when idle for zero background drain.
- **Selection-Free Full-Box Voice Editing**: Hold the dedicated **Edit** key and speak your change — no awkward mobile text selection required. Powered by a cross-platform deterministic parser shared with macOS ([`VoiceEditCommand.swift`](client-mac/Sources/VoiceEditCommand.swift)), literal replacements and deletions execute locally in 0 ms, while stylistic and format rewrites route automatically to the LLM with full one-swipe undo.
- **9 Customizable Gesture Spells & "Fizzle" Physics**: Draw directly on the idle canvas with trend-tinted luminous trails that shift color as your stroke forms:
  - **Directional**: `←` Clear All · `→` Undo / Restore · `↑` Send · `↓` Paste Text
  - **Geometric**: `↵` Mirror-L Newline (smart soft-break in chat apps so it never misfires Send) · `∟` Forward-L Copy All · `○` Circle · `△` Up Triangle · `▽` Down Triangle
  - Every gesture triggers a custom directional spell wave with stardust particles — and a playful **"wand fizzle"** smoke-and-sparks animation when a gesture has no target or fails to match. Rebind any gesture in **Settings → Gestures & Spells**.
- **Skin Center & *Azeroth Arcane* Theme**: Switch between the minimalist iridescent default and a World of Warcraft-inspired **Azeroth Arcane** skin — featuring forged bevel keycaps, automatic Light (**Stormwind Illuminated Parchment**) / Dark (**Dalaran Starlight**) adaptation, and hardware-accelerated `CAEmitterLayer` rising magic particles.
- **Two-Way Personal Memory Loop**: Confirmed *"edit → send"* cycles automatically queue learning samples on-device, surface non-intrusive one-tap suggestions in the **Memory** tab, and sync back to your Mac via [`tools/ios_sync_server.py`](tools/ios_sync_server.py) so both devices share one evolving brain.

---

## An IME with memory

> Traditional voice IMEs memorize words. **0.4.0 remembers how you speak, who you work with, and what you are working on.**

Keeping a voice IME accurate usually means babysitting a growing list of hotwords and replacement rules. In **0.4.0**, NB takes a radical subtraction step: all manual word-list management UI is removed from Settings and replaced by a single, plain-text, human-readable memory file on your Mac — [`memory.md`](docs/tune-with-agent.md).

| | Traditional word lists | 0.4.0 personal memory |
|---|---|---|
| **What it stores** | Isolated tokens & rigid string rules | **People & roles**, **speaking habits & tone**, **active projects & disambiguation** |
| **How it works** | Global blind find-and-replace that risks false positives | Context-aware slot disambiguation — knowing someone is a collaborator lets the model fix near-homophones in name slots without touching normal words |
| **How it evolves** | Manual editing, deduplication, pruning stale words | One click to copy your local usage prompt to your AI agent; it updates `memory.md` and hot-reloads on the next utterance |
| **Interface** | Input boxes, tables, dedupe & suggestion lists | A quiet **Memory** tab with just two cards: live preview/edit of `memory.md` and one-click agent update |

- **Prefix-cached across both engines**: Both local **Qwen3.5-4B** (`llama-server`) and **DeepSeek Flash** place `memory.md` in the fixed `system` prefix to hit prompt caching with virtually zero extra latency.
- **Strict fidelity guardrails**: Memory guides disambiguation without inventing new facts. A tight slot-level allowlist permits near-homophone fixes only for people/roles registered in `memory.md`, while blocking insertions, number changes, and dropped negations.

---

## Voice input on Windows over RustDesk

**Keep the microphone on your Mac.** Enable clipboard sync in RustDesk, put the cursor in a remote text field, and dictate as usual. Release the shortcut to type. Ordinary dictation requires no NB software on Windows or microphone forwarding.

**Select what you want to change.** With the [Windows selection helper](windows-selection/README.md) connected, select *"We meet tomorrow at 3 pm."* Hold the shortcut until your Mac shows the selection and prompts for your edit. Say *"Change 3 pm to 5 pm"* and release. The Mac highlights the revision while the original stays selected in Windows.

Another change of plans? **Hold again** to revise the draft from 5 pm to 6 pm. **Tap the shortcut or press Return** to replace the selection. NB checks the window, selection, and document again before sending the edit.

Remote editing requires an SSH connection to the paired Windows 11 PC and a field that exposes an editable selection. Replacements are currently single-line. If the HUD stays in listening mode, ordinary dictation is active.

---

## Why build your own?

> Tomorrow's personal utilities may not be off-the-shelf installers — they may be reference repos you hand to an AI.

- **Private & self-hosted** — Audio streams over an SSH tunnel to a LAN GPU box running local speech recognition (`CapsWriter-Offline` + `Qwen3-ASR-1.7B`) and optional local Q4 polishing. Choosing DeepSeek Flash sends only draft text, never audio.
- **Faster release-to-paste** — Adaptive VAD tail trimming, leading-silence crop, a 128-window LRU frontend encoder cache (saving 100–345 ms on longer clips), deterministic `temperature = 0.0` decoding (100% run-to-run consistency), and a fast path that skips LLM polishing on clean short sentences.
- **Memory-driven simplicity** — Replaces manual hotword management with a single local `memory.md` capturing your people, speaking style, and active work context; updated periodically by your AI agent and hot-reloaded without restart.
- **Zero-dependency native AppKit** — Pure Swift, resident in the menu bar, built with zero third-party packages and tuned down to concentric corner radii, optical baseline alignment, and critically damped motion.

---

## Edit selected text by voice

Select text, hold your dictation shortcut, and wait for the edit prompt. Dictate a replacement or say *"make this more concise"*. Release to preview. Tap the shortcut or press Return to confirm, or hold again to refine the draft. Releasing without speaking leaves the original or previous draft intact.

For alternatives, try *"give me three more poetic options"*. Pick a candidate by number and confirm after reviewing it. Press `D` to compare, `←` to go back one draft, or `Esc` to cancel. The preview expires after 60 seconds without changing the original.

Both macOS and iOS share [`VoiceEditCommand.swift`](client-mac/Sources/VoiceEditCommand.swift) to handle explicit literal replacements and deletions locally in 0 ms. Edits that require semantic rewriting send the selection (or full input box on iPhone) and spoken instruction to your self-hosted Q4 endpoint, even when Flash is selected for dictation. In local Mac editors, for selections of up to 24 characters, the request may also include up to 20 characters on each side from the same sentence.

Select up to 1,500 characters in a field of up to 32,768 UTF-16 code units. Changes to the focus, selection, or text cancel the edit. Some custom editors and remote desktops cannot expose a selection. If the indicator stays in standard listening mode, ordinary dictation is active. You can toggle selection voice editing under **General** settings.

## Skins & Interface

Five purpose-built native skins — **Little Ghost** (a persistent desktop companion that stays softly translucent in any draggable corner, exposes the full menu on right-click, flies above your caret on key-down, expresses every state purely through graphics, dashes from text head to tail as words land, pops a mint-green `✓` ripple, and glides back home), **Antigravity** (waveform-free card with a voice-reactive arched glow), **AI Glow** (Liquid Glass with continuous orbital dispersion), **Frosted Glass** (real `NSVisualEffectView` blur + directional Fresnel rim), and **Minimal Flat** (1px hairline contour + live red dot) — paired with a minimalist sidebar Settings window and a live preview stage.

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

- **Menu bar as status** — Turns red while recording, pulses while recognizing, dims when offline. Click the latest entry to retype it; click any history item to copy.
- **Quick retype** — Triple short-tap the input hotkey within 1 second to retype the latest result (with automatic focus verification before pasting).
- **Audio ducking** — Optional smooth fade-down of other apps' playback while holding the hotkey, restoring gently on release without sending media-player commands.

> [!NOTE]
> The default runtime UI strings and iteration notes in `docs/` are currently authored in Chinese, while the English README and architecture visuals serve as the global entry point. Modern AI coding agents can localize the runtime UI to any language cleanly — hand them the whole repo.

---

## Use with your AI agent

Cloned as-is, this repo targets **my** hardware (`macOS 26`, a LAN Windows GPU box, bilingual Chinese/English speech). The fastest way to get **your** version is to hand the repo to Claude Code, Codex, or Cursor:

```text
https://github.com/libin1528/nb-ime is a native macOS voice input method built for
one person's setup (hold a hotkey to talk, release to type). Clone it, read README.md
and docs/setup-with-agent.md first, ask me everything you need in one go, then pick
the simplest path for my machine (use macOS 26's built-in offline speech recognition
if I don't have a GPU box). Build, configure, and verify each step yourself — only
hand me manual steps like granting permissions or pressing the hotkey.
```

> No GPU box required: macOS 26's built-in offline speech recognition supports English, Mandarin, Cantonese, Japanese, Korean, and five European languages. [`docs/setup-with-agent.md`](docs/setup-with-agent.md) covers how to wire it in.

### Reading order (humans & agents)

| Start here | What you'll find |
|---|---|
| [`docs/setup-with-agent.md`](docs/setup-with-agent.md) | Agent setup playbook: questions to ask, backend choices, verification steps, pitfalls |
| [`docs/`](docs/) | Design briefs, A/B benchmarks, and root-cause logs for every iteration |
| [`client-mac/Sources/`](client-mac/Sources/) | Feature-per-file Swift / AppKit macOS client (zero dependencies) |
| [`client-ios/`](client-ios/) | Native iOS app & keyboard extension sharing 11 pure-Foundation guardrails from macOS |
| [`tools/ios_sync_server.py`](tools/ios_sync_server.py) | Zero-dependency LAN two-way sync bridge for `memory.md` and confirmed mobile edits |
| [`server/`](server/) | Self-hosted ASR, encoder cache, and local LLM polishing scripts |

---

## Architecture

The Mac client handles audio capture, floating preview, post-processing guardrails, and focus-checked pasting. An SSH tunnel connects it to recognition and polishing on a LAN GPU box.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/arch-en-dark.png">
    <img src="design/readme/arch-en.png" width="840" alt="Mac client communicates over SSH tunnel with LAN GPU box running CapsWriter-Offline (Qwen3-ASR) and llama.cpp (Qwen3.5-4B)">
  </picture>
</p>

---

## Deep dives

<details>
<summary><b>Code map — what's worth borrowing</b></summary>

<br>

| Area | Files | Highlights |
|---|---|---|
| Floating HUD & skins | [`CapsuleSkin.swift`](client-mac/Sources/CapsuleSkin.swift) · [`Capsule.swift`](client-mac/Sources/Capsule.swift) · [`GhostCompanion.swift`](client-mac/Sources/GhostCompanion.swift) · [`AppearancePane.swift`](client-mac/Sources/AppearancePane.swift) | Five skins including the persistent **Little Ghost** companion (60 FPS Bézier caret-chasing, head-to-tail writing dash, strict high-confidence Electron/Chromium/Flutter caret resolver with remote-desktop pass-through, click-through flight, uniform idle translucency, pure graphical states) plus `NSGlassEffectView`, layered `NSVisualEffectView`, voice-reactive glow, and 1px hairline |
| Global hotkeys | [`Hotkey.swift`](client-mac/Sources/Hotkey.swift) | `CGEventTap` across keyboard & mouse: lone modifiers, F-keys, or mouse side buttons (up to two); auto-resyncs if macOS disables the tap; clean pass-through in RustDesk |
| Audio & VAD frontend | [`Audio.swift`](client-mac/Sources/Audio.swift) · [`AdaptiveTail.swift`](client-mac/Sources/AdaptiveTail.swift) · [`AudioPreprocess.swift`](client-mac/Sources/AudioPreprocess.swift) | Explicit mic selection with plug/unplug recovery, short-tap silence guard, adaptive tail trimming, leading-silence crop (150 ms pre-roll), +12 dB soft-limiting AGC, last 20 WAV clips kept locally |
| Streaming & encoder cache | [`AppController.swift`](client-mac/Sources/AppController.swift) · [`encoder_cache.py`](server/encoder_cache.py) | Single audio upload shared between live preview and final pass; 128-window LRU mel cache reuses encoded preview windows bit-identically on finalization |
| Personal memory & UI | [`MemoryStore.swift`](client-mac/Sources/MemoryStore.swift) · [`WordsPane.swift`](client-mac/Sources/WordsPane.swift) · [`InputContext.swift`](client-mac/Sources/InputContext.swift) · [`Tuning.swift`](client-mac/Sources/Tuning.swift) | Hot-reloading `memory.md` loader (800-char cap + registered people/role extraction); minimalist two-card Memory tab replacing manual lexicon UI; async active-app/window context |
| Deterministic guards | [`Replace.swift`](client-mac/Sources/Replace.swift) · [`Hotfix.swift`](client-mac/Sources/Hotfix.swift) · [`HotwordEcho.swift`](client-mac/Sources/HotwordEcho.swift) · [`Spelling.swift`](client-mac/Sources/Spelling.swift) · [`Polish.swift`](client-mac/Sources/Polish.swift) · [`PolishFidelity.swift`](client-mac/Sources/PolishFidelity.swift) | Longest-first exact rules, tone-aware homophone fix, hotword-echo retry guard, clean short-sentence fast path, prefix-cached memory, slot-level name allowlist, and mechanical post-polish verification |
| Text delivery and recovery | [NativeTextDelivery.swift](client-mac/Sources/NativeTextDelivery.swift) · [History.swift](client-mac/Sources/History.swift) | ClawChat and Codex receive a targeted system text event. Other supported local fields use direct selection replacement. Automatic input preserves the clipboard. Unsent results can be retyped in a supported editor. History offers a copy action when the outcome is uncertain. |

</details>

<details>
<summary><b>Hard-won engineering notes & benchmarks</b></summary>

<br>

- **Hotword echo on silence/weak audio**: ASR models will hallucinate their own hotword prompt verbatim when speech is quiet. Detect suspicious runs and retry once without hotwords; reject empty/suspicious retries instead of falling back.
- **"Bad recognition" is usually microphone gain**: Fixing wireless mic gain from -47 dB to -30 dB eliminated most errors. Pure silence is never sent; short accidental taps (< 1.5 s hold) dismiss silently without false mic alerts.
- **`AVAudioEngine` quirks**: Locks onto its creation device (rebuild on device change/wake), must tap with the mic's `inputFormat`, and must stop before removing the tap.
- **Hotkeys & Accessibility**: `NSEvent` global monitors miss lone modifiers — use `CGEventTap`. Sign with a consistent keychain certificate (`client-mac/sign-identity.local`) so rebuilds don't reset Accessibility permissions.
- **Deterministic Qwen3-ASR (`temperature = 0.0`)**: Once orphan Windows server processes are cleaned up, `temperature = 0.0` runs loop-free — 20 real clips × 2 runs jumped from 85% → 100% consistency, with max latency dropping from 1.92 s → 1.70 s.
- **Small LLM polishing guardrails**: Never rely on prompt engineering alone. Mechanically reject outputs that invent words, drop hotwords/pronouns, over-delete, or time out — and skip the model entirely on clean short sentences.
- **Vulkan speculative decoding (`Qwen3.5-4B`)**: Draftless `ngram-mod` / `ngram-simple` slowed down punctuation edits (18% accept rate) due to hybrid linear-attention rollback overhead; standard decoding measured fastest.
- **Windows server pitfalls**: Always pass `--no-mmap` to `llama.cpp` on Windows (RAM drops from 5.7 GB → 834 MB); kill child `start_server` processes explicitly since `schtasks /end` orphans GPU memory; raise scheduled task priority from 7 → 2.

</details>

<details>
<summary><b>Build from source, local data & debug CLI</b></summary>

<br>

**Build (macOS 26 + Xcode Command Line Tools)**

```bash
cd client-mac && ./build.sh
```

Installs the signed macOS app bundle to `~/Applications/` and launches it (`--no-run` builds without launching; `--icon` regenerates `AppIcon.icns`). Add a single line with your keychain developer certificate name to `client-mac/sign-identity.local` to preserve Accessibility permission across rebuilds.

**Build iOS (iOS 17+ & Xcode)**

```bash
python3 client-ios/generate_project.py
open client-ios/NBIME.xcodeproj
```

Select your Apple Development Team and install to a connected iPhone. Start `python3 tools/ios_sync_server.py --port 16119` on your Mac for two-way LAN `memory.md` & edit feedback sync.

**Server (optional LAN GPU box)** — see [`server/README.md`](server/README.md) for `CapsWriter-Offline`, `Qwen3-ASR`, and `llama-server` setup.

**Local data** — Stored only on this Mac under `~/Library/Application Support/NBIME/` (`memory.md`, `config.json`, `hotwords.txt`, `history.json`, `recordings/`, `edits/edits.jsonl`, `tuning.md`) and `~/Library/Logs/NBIME.log`.

**Debug & benchmark commands**

```bash
# Count captured frames over 20 rounds. Change the device or sleep/wake the test Mac between rounds.
NBIME --mic-test --rounds 20

# Replay an audio file at real-time pace with or without live preview
NBIME --test-file clip.wav --preview on

# Run consistency, CER, and latency regression against local edited clips
python3 tools/eval_edits.py --limit 20 --runs 2
```

*This is a personal tool — no feature requests or maintenance guarantees. Fork it, or hand it to your AI to build your own.*

</details>

---

## Credits & License

Built on top of [CapsWriter-Offline](https://github.com/HaujetZhao/CapsWriter-Offline) (MIT), [Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR) (Apache-2.0), [Qwen3.5-4B](https://huggingface.co/Qwen/Qwen3.5-4B) (Apache-2.0), and [llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT). None are bundled in this repository.

Released under the [MIT License](LICENSE). Take the code, docs, and designs and make them yours.
