# Engineering notes

[Home](../README.md) · [Setup](guide.md#first-dictation) · [Data and privacy](guide.md#where-your-data-goes) · [Code map](guide.md#code-map)

## Follow one dictation

1. On Mac, [hotkeys](../client-mac/Sources/Hotkey.swift) start [capture](../client-mac/Sources/Audio.swift). Check the input device, its format and the [audio preprocessing](../client-mac/Sources/AudioPreprocess.swift) before changing the recognizer. Device changes and wake events can require rebuilding the audio engine. On iPhone, start with the [keyboard bridge](../client-ios/Keyboard/WebAudioBridge.swift).
2. Recognition uses the configured speech server. Watch for [hotword echoes](../client-mac/Sources/HotwordEcho.swift) on weak recordings. The recognizer can repeat its vocabulary hints. Retrying without hints helps distinguish an echo from real speech.
3. Text cleanup can skip a model call for a clean short phrase. [Fidelity checks](../client-mac/Sources/PolishFidelity.swift) can reject changes to names, numbers and negations. Compare the raw transcript, the model output and the inserted text when diagnosing errors.
4. On Mac, inspect the [selection session](../client-mac/Sources/SelectionSession.swift), [preview](../client-mac/Sources/SelectionPreview.swift) and [paste flow](../client-mac/Sources/PasteFlow.swift) separately. See the [delivery postmortem](2026-12-09-delivery-postmortem.md) and [RustDesk helper](../windows-selection/README.md) for host-specific behavior.

## Check quiet speech

Both clients use [the same detector and gain control](../client-mac/Sources/AudioPreprocess.swift). The Mac still starts sending when the original input level rises above zero. The keyboard still finishes a turn when its original level reaches 0.04. Below those thresholds, three consecutive 20 ms frames with evidence of voiced speech can qualify the turn. The display level never decides whether to send audio.

Run the [preprocessing](../client-mac/Tests/AudioPreprocessTests.swift) and [tail](../client-mac/Tests/AdaptiveTailTests.swift) checks from `client-mac` using the commands at the top of each file. They exercise the audio before recognition. On a device, compare the same short phrases at ordinary volume, at low volume, and while changing volume in both directions. Include a pause, a quiet final word and a fan with no speech. Check missed turns, unwanted text, the raw transcript and time from release to final text separately.

For an iPhone comparison, keep the microphone route, distance and speech server fixed. The keyboard requests system automatic gain, noise suppression and echo cancellation off. Verify which settings the audio track actually reports before comparing a test build with one request changed. Check ordinary speech and background noise on each phone before changing the defaults.

## Customize the clients

Mac uses the [voice waveform](../client-mac/Sources/VoiceStaff.swift) by default. [Appearance settings](../client-mac/Sources/AppearancePane.swift) also offer Antigravity, AI Glow, Frosted Glass and Minimal Flat. The [capsule](../client-mac/Sources/Capsule.swift) can sit at the bottom of the screen or near the insertion point. The [AI panel](../client-ios/Keyboard/NBAIPanelView.swift), [shared AI conversation](../client-mac/Sources/NBChatView.swift), [profile import preview](../client-ios/App/NBProfileSyncView.swift), [typing keyboard](../client-ios/Keyboard/NBTypingKeyboardView.swift) and [gesture recognizer](../client-ios/Keyboard/NBCanvasGesture.swift) are useful entry points on iPhone.

## Mac diagnostics

The app stores configuration, memory, history, recordings and edit data in `~/Library/Application Support/NBIME/`. Its log is at `~/Library/Logs/NBIME.log`. Use synthetic or public material and review the configured endpoints first. The microphone probe counts audio frames locally. The replay command sends the sample through the configured recognition pipeline.

```sh
app="$HOME/Applications/NB 输入法.app/Contents/MacOS/NBIME"
"$app" --mic-test --rounds 20
"$app" --test-file sample.wav --preview on
```

[Evaluation tooling](../tools/eval_edits.py) supports synthetic fixtures and saved replays. Its default evaluation mode reads corrected recordings and vocabulary from the Mac and sends them to the configured speech endpoint. Use a dedicated test directory with public samples if you want to compare repeated runs.

## Historical observations

These measurements describe individual setups. The linked notes contain the original conditions in Chinese.

- In a [wireless microphone investigation](2026-10-29-mic-silence.md), peak levels improved from about −47 dB to −30 dB after adjusting gain. Check the recording before tuning model parameters.
- In the [December 2 recognition comparison](../server/README.md), each of 20 clips ran twice per setting. Matching transcripts rose from 17/20 to 20/20 at temperature zero. Maximum latency fell from 1,923 to 1,705 ms while median latency rose from 722 to 748 ms. Repeatability does not measure accuracy.
- In one [Windows llama.cpp setup](2026-10-28-polish.md), reported process memory fell from 5.7 GB to 834 MB with `--no-mmap`. Before restarting a scheduled service, check for child processes that still hold GPU memory.
- For recent transport comparisons, see [Voice V2 measurements](2026-12-25-voice-v2-performance.md) and the [end-to-end dictation comparison](2026-12-25-voice-product-ab.md).
