<p align="center">
  <img src="design/readme/app-icon.png" width="96" alt="NB 音声入力のアイコン">
</p>

<h1 align="center">NB Voice Input</h1>

<p align="center">
  <b>押して話し、離すと入力。ダブルタップや ✦ AI でその場ですぐ実行。</b><br>
  プライバシー重視の <b>macOS &amp; iPhone</b> ネイティブ音声入力 &amp; 軽量 AI エージェント——両 OS 共通の「光影琴譜（Light &amp; Voice Staff）」デザイン、パーソナルメモリ、自然言語の入力習慣、ジェスチャー編集をひとつに。
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh.md">简体中文</a> · <b>日本語</b>
</p>

<p align="center">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="iOS 17+" src="https://img.shields.io/badge/iOS-17%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-AppKit%20%26%20SwiftUI-111111?style=flat-square&logo=swift&logoColor=white">
  <img alt="依存なし" src="https://img.shields.io/badge/dependencies-none-111111?style=flat-square">
  <img alt="MIT ライセンス" src="https://img.shields.io/badge/license-MIT-111111?style=flat-square">
</p>

<p align="center">
  <a href="#1--ai-モード出力優先の軽量エージェント">✦ AI モード</a> ·
  <a href="#2-パーソナルメモリと自然言語の入力習慣">メモリ・習慣</a> ·
  <a href="#3-プライバシー重視と統一モデル構成">モデル構成</a> ·
  <a href="#4-iphone-版と-macos-の統一デザイン">iPhone &amp; macOS</a> ·
  <a href="#ai-エージェントに渡す">AI と使う</a> ·
  <a href="#アーキテクチャ">構成</a>
</p>

<br>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/ios-showcase-en-dark.png">
    <img src="design/readme/ios-showcase-en.png" width="880" alt="NB Voice Input iPhone 版：音声ダッシュボード、ジェスチャー編集と ✦ AI モード、適応テーマ">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/skins-showcase-en-dark.png">
    <img src="design/readme/skins-showcase-en.png" width="880" alt="ネイティブ macOS スキン：光影琴譜、Little Ghost、Antigravity、AI Glow、Frosted Glass、Minimal Flat">
  </picture>
</p>

---

## 1. ✦ AI モード：出力優先の軽量エージェント

音声リライト機能が **✦ AI** へと進化しました。複雑なチャット画面ではなく、**カーソル位置へ完成テキストを届けること**に集中した軽量エージェントを、**macOS と iPhone で統一設計**しています。

- **文脈に応じて自動で動作を切替** —
  - **入力欄が空／未選択のとき**：iPhone では `✦ AI` を長押し、Mac ではホットキーを**ダブルタップ長押し**（0.45 秒以内）して質問・下書き・指示を話すと、結果をそのまま入力欄へ出力します。
  - **入力中／選択テキストがあるとき**：現在の文章を文脈として推敲・要約・翻訳・複数候補生成（Mac は `D` で差分比較、`1–5` で候補選択、`←` で戻る、長押しで再編集）を行います。
- **修正と同時にメモリ・習慣を学習** — 「妻の名前を直して覚えておいて」「家計メモは今後この形式で」と一度話すだけで、**現在の文章を修正しつつ**、パーソナルメモリや再利用可能な**入力習慣（シーンルール）**の提案を並列生成します。
- **ハルシネーションを防ぐ誠実なツール境界** — 明示的な `available_tools` マニフェストに基づき、リアルタイム為替やアラーム設定など未搭載のツールが必要な依頼は推測で答えず正直に断り、頻度集計付きの**未搭載ツールログ**（`missing_tools.json`）へ記録します。

---

## 2. パーソナルメモリと自然言語の入力習慣

増え続ける辞書や置換表の代わりに、ローカルのプレーンテキスト 1 ファイル **`memory.md`** と自然言語の**入力習慣**を採用しています。

- **よく呼ぶ人名・話し方・最近の仕事を文脈理解** — 固定置換で日常語を壊すことなく、役割と文脈から高精度に曖昧さ解消。Prompt Cache により遅延増も最小限です。
- **自然言語の入力習慣（0 ms 事前フィルタ）** — フォーム入力は不要。声で希望フォーマットを伝えるだけでルール化でき、通常の音声入力は 0 ms のローカルキーワード判定を通過するため、該当シーンだけ自動整形されます。
- **Mac ↔ iPhone 双方向同期** — [`tools/ios_sync_server.py`](tools/ios_sync_server.py) 経由で両端末のメモリと学習フィードバックを同期します。

---

## 3. プライバシー重視と統一モデル構成

- **セルフホスト音声認識 &amp; Voice V2** — SSH トンネルや **Voice V2（WSS + Opus レジューム対応）**で LAN 内の GPU マシン（`CapsWriter-Offline` + `Qwen3-ASR-1.7B`）へ送信可能。GPU なしでも macOS 26 内蔵オフライン認識が使えます。
- **整形と ✦ AI の統一クラウド設定** — 内蔵 **DeepSeek V4 Flash**（`deepseek-flash`）や任意の **OpenAI 互換 API** を 1 か所で設定し、ローカル **Qwen3.5-4B (Q4)** と自由に組み合わせ可能。音声自体はローカル／自前サーバーに留まります。
- **両 OS 共通の決定論的ガードレール** — ホットワード反響リトライ、0 ms 文字置換パーサー（[`VoiceEditCommand.swift`](client-mac/Sources/VoiceEditCommand.swift)）、機械的忠実度検証、128 窓 LRU エンコーダキャッシュ、決定的 `temperature = 0.0` デコードを搭載。

---

## 4. iPhone 版と macOS の統一デザイン

- **共通デフォルトスキン「光影琴譜（Light &amp; Voice Staff）」** — 120 Hz の 3 弦物理ウェーブフォーム。通常入力はサンセットゴールド、`✦ AI` と選択編集ではライラックブルー（雪青）＋四芒星へと切り替わり、モードを一目で判別できます。
- **Mac の単一ホットキー操作 &amp; RustDesk リモート編集** — シングル長押しで音声入力（選択時は AI 編集）、ダブルタップ長押しで直接 `✦ AI`、3 回短押しで直前結果を再入力。常駐コンパニオン **Little Ghost（小幽灵）** や [Windows 選択範囲ヘルパー](windows-selection/README.md) 経由の RustDesk 編集も引き続き対応。
- **iPhone ネイティブ体験の磨き込み** — 0 ms ホットスタンバイ録音、余白と視認性を高めた 46 pt キー、枠なしの極薄 AI フィードバックバー、声を出せない場面でも同じ高さで切り替えられる内蔵 **Rime 26 キー／9 キー／英語キーボード**、そして 9 種以上のカスタマイズ可能なジェスチャー魔法を搭載。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/ghost-showcase-en-dark.png">
    <img src="design/readme/ghost-showcase-en.png" width="880" alt="Little Ghost デスクトップコンパニオン：半透明待機、カーソル追従録音、星軌認識、書き抜きダッシュ、完了リップル">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/settings-showcase-en-dark.png">
    <img src="design/readme/settings-showcase-en.png" width="880" alt="サイドバーとライブスキンプレビューを備えたネイティブ AppKit 設定ウィンドウ">
  </picture>
</p>

> [!NOTE]
> 実行時のデフォルト UI 文言や `docs/` の記録は中国語です。最新の AI コーディングエージェントにリポジトリを渡せば、日本語を含む任意の言語へきれいにローカライズできます。

---

## AI エージェントに渡す

Claude Code、Codex、Cursor などにリポジトリごと渡して自分の環境用を作らせてください：

```text
https://github.com/libin1528/nb-ime は macOS & iPhone 対応のネイティブ音声入力 & 軽量 AI エージェントです。
まず clone して README.md と docs/setup-with-agent.md を読み、必要な確認を一度にまとめて質問してください。
GPU マシンがない場合は macOS 26 標準のオフライン音声認識を選び、ビルド・設定・検証まで自動で進めて、
権限許可など手動が必要な部分だけ私に渡してください。
```

| 入口 | 内容 |
|---|---|
| [`docs/setup-with-agent.md`](docs/setup-with-agent.md) | AI 向け構築ガイド：構成選択、検証手順、ハマりどころ |
| [`client-mac/Sources/`](client-mac/Sources/) | 機能ごとの純 Swift / AppKit macOS クライアント（依存ゼロ） |
| [`client-ios/`](client-ios/) | ネイティブ iOS アプリ &amp; キーボード拡張（純 Foundation AI コア共有） |
| [`server/`](server/) | セルフホスト認識・Voice V2 ゲートウェイ・エンコーダキャッシュ |

---

## アーキテクチャ

Mac と iPhone クライアントが録音・光影琴譜 UI・ガードレール・軽量 AI エージェントプロトコルを担い、SSH トンネル／Voice V2 経由で自前の認識・整形サーバーやクラウドモデルと連携します。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/arch-ja-dark.png">
    <img src="design/readme/arch-ja.png" width="840" alt="クライアントが SSH トンネル経由で LAN 内 GPU マシンの CapsWriter-Offline (Qwen3-ASR) と llama.cpp (Qwen3.5-4B) に接続">
  </picture>
</p>

---

## 詳細メモとビルド

<details>
<summary><b>コードマップ・実測の知見・ビルド手順</b></summary>

<br>

詳細なモジュール一覧（`NBAICore.swift`、`VoiceStaff.swift`、`NBAISystem.swift`、`NBVoiceGateway.swift` など）と実測ベンチマークは英語版 [README.md](README.md#deep-dives) または中国語版 [README.zh.md](README.zh.md#工程细节与踩坑记录) をご覧ください。

**macOS ビルド（macOS 26 + Xcode Command Line Tools）**

```bash
cd client-mac && ./build.sh
```

**iPhone ビルド（iOS 17+ &amp; Xcode）**

```bash
python3 client-ios/generate_project.py
open client-ios/NBIME.xcodeproj
```

</details>

---

## クレジットとライセンス

[CapsWriter-Offline](https://github.com/HaujetZhao/CapsWriter-Offline) (MIT)、[Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR) (Apache-2.0)、[Qwen3.5-4B](https://huggingface.co/Qwen/Qwen3.5-4B) (Apache-2.0)、[llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT) を利用しています（本リポジトリには同梱していません）。

[MIT ライセンス](LICENSE)で公開しています。コードもドキュメントも自由に改変してください。
