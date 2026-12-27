<p align="center"><img src="design/readme/app-icon.png" alt="" width="60"></p>

<h1 align="center">NB Voice Input</h1>

<p align="center">
  <strong>Open-source voice input for Mac and iPhone.</strong><br>
  Host speech recognition on your own hardware. Rewrite and translate where you type.
</p>

<p align="center"><a href="docs/guide.md#first-dictation"><strong>Build from source</strong></a> · <a href="docs/guide.md#code-map">Code map</a></p>

## Architecture & privacy

Host the speech server and any gateway yourself to keep audio on hardware you control. Remote dictation supports SSH or Voice V2 (Opus over secure WebSockets).

<p align="center">
  <picture>
    <source media="(max-width: 640px) and (prefers-color-scheme: dark)" srcset="design/readme/architecture-mobile-dark.png">
    <source media="(max-width: 640px)" srcset="design/readme/architecture-mobile.png">
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/architecture-dark.png">
    <img src="design/readme/architecture.png" width="820" alt="The Swift client sends audio and vocabulary hints to self-hosted Qwen3-ASR and gets a transcript back. It can insert the text directly or send text and context to a local model or cloud API for revision.">
  </picture>
</p>

NB can insert the transcript directly or send it to a text model. Mac can use a self-hosted model for cleanup and AI edits. On iPhone, choosing local cleanup leaves the ✦ AI provider unchanged.

Cloud models may receive your text, saved memories and clipboard excerpts. [Privacy details](docs/guide.md#where-your-data-goes)

## Edit by voice

On Mac, select text and hold your shortcut. On iPhone, hold **✦ AI** with your draft in the text field.

> “Make this a friendly invitation in Spanish.”

<p align="center">
  <picture>
    <source media="(max-width: 640px) and (prefers-color-scheme: dark)" srcset="design/readme/edit-mobile-dark.png">
    <source media="(max-width: 640px)" srcset="design/readme/edit-mobile.png">
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/edit-dark.png">
    <img src="design/readme/edit.png" width="820" alt="Example on Mac. The gold dictation waveform shows “Coffee at ten.” The purple AI waveform shows “¿Tomamos un café a las diez?”">
  </picture>
</p>

Ask NB to draft a reply to a copied message, or teach it your format for meeting notes. [AI tools and what’s next](docs/guide.md#ai-tools)

## Make it yours

On iPhone, set a circle gesture to insert your signature. Pick a Murloc that leans in when you speak.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/murloc-dark.png">
    <img src="design/readme/murloc.png" width="292" alt="Murloc theme on the iPhone keyboard. The character tilts its head and cups its ear as you speak.">
  </picture>
</p>

---

<p align="center"><b>English</b> · <a href="README.zh.md">简体中文</a> · <a href="README.ja.md">日本語</a> · <a href="LICENSE">MIT license</a><br><sub>App interface in Chinese. Illustrations in English.</sub></p>
