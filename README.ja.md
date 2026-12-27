<p align="center"><img src="design/readme/app-icon.png" alt="" width="60"></p>

<h1 align="center">NB 音声入力</h1>

<p align="center">
  <strong>Mac と iPhone のためのオープンソース音声入力。</strong><br>
  自分の機器で音声認識を動かし、入力欄でそのまま書き直しや翻訳を頼めます。
</p>

<p align="center"><a href="docs/guide.md#first-dictation"><strong>ソースからビルド</strong></a> · <a href="docs/guide.md#code-map">コード案内</a></p>

## アーキテクチャとプライバシー

音声認識サーバーとゲートウェイを自分で運用すれば、音声の処理を自分の機器で完結できます。外出先からは SSH トンネルを使うか、Voice V2 ゲートウェイを自分で運用して、暗号化された WebSocket で Opus 音声を送信できます。

<p align="center">
  <picture>
    <source media="(max-width: 640px) and (prefers-color-scheme: dark)" srcset="design/readme/architecture-mobile-dark.png">
    <source media="(max-width: 640px)" srcset="design/readme/architecture-mobile.png">
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/architecture-dark.png">
    <img src="design/readme/architecture.png" width="820" alt="Swift クライアントが音声と登録語を自前の Qwen3-ASR に送り、文字起こしを受け取ります。そのまま入力するか、テキストと文脈をローカルモデルまたはクラウド API に送って書き直せます。">
  </picture>
</p>

文字起こしをそのまま入力することも、言語モデルで整えることもできます。Mac では整文と AI 編集に自前のモデルを使えます。iPhone ではローカルでの整文と ✦ AI の接続先を別々に設定します。

クラウドへのリクエストには、本文、保存したメモリ、クリップボードの一部が含まれる場合があります。 [データの流れとコードを見る](docs/guide.md#where-your-data-goes)

## 声で書き直す

Mac では文章を選んでショートカットキーを長押し。iPhone では下書きを入力欄に残したまま **✦ AI** を長押しします。

> 「スペイン語で、気軽に誘う感じにして」

<p align="center">
  <picture>
    <source media="(max-width: 640px) and (prefers-color-scheme: dark)" srcset="design/readme/edit-mobile-dark.png">
    <source media="(max-width: 640px)" srcset="design/readme/edit-mobile.png">
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/edit-dark.png">
    <img src="design/readme/edit.png" width="820" alt="Mac での編集例。金色の波形で入力した Coffee at ten. を、紫色の AI モードで ¿Tomamos un café a las diez? に書き換えます。">
  </picture>
</p>

クリップボードの内容をもとに返信の下書きを作ったり、いつもの議事録の書式を覚えさせたりできます。 [AI ツールと今後の予定](docs/guide.md#ai-tools)

## 自分好みに仕立てる

iPhone で丸を描くと署名が入るように設定できます。キーボードをマーロックに着せ替えると、話すたびに首をかしげて耳をすませます。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/murloc-dark.png">
    <img src="design/readme/murloc.png" width="292" alt="iPhone のマーロックキーボード。声を出すとマーロックが首をかしげ、耳に手を当てます。">
  </picture>
</p>

---

<p align="center"><a href="README.md">English</a> · <a href="README.zh.md">简体中文</a> · <b>日本語</b> · <a href="LICENSE">MIT ライセンス</a><br><sub>アプリの表示言語は中国語です。図では英語表記を使用しています。</sub></p>
