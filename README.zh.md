<p align="center">
  <img src="design/readme/app-icon.png" width="96" alt="NB 输入法图标">
</p>

<h1 align="center">NB 输入法</h1>

<p align="center">
  <b>按住说话，松开落字。</b><br>
  隐私优先的原生 <b>macOS &amp; iPhone</b> 语音输入法——拥有越用越懂你的个人记忆、可自由组合的本地/云端模型，以及指尖施法般的移动端手势改稿体验。
</p>

<p align="center">
  <a href="README.md">English</a> · <b>简体中文</b> · <a href="README.ja.md">日本語</a>
</p>

<p align="center">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="iOS 17+" src="https://img.shields.io/badge/iOS-17%2B-111111?style=flat-square&logo=apple&logoColor=white">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-AppKit%20%26%20SwiftUI-111111?style=flat-square&logo=swift&logoColor=white">
  <img alt="无第三方依赖" src="https://img.shields.io/badge/dependencies-none-111111?style=flat-square">
  <img alt="MIT 协议" src="https://img.shields.io/badge/license-MIT-111111?style=flat-square">
</p>

<p align="center">
  <a href="#1-个人记忆取代手动词库">个人记忆</a> ·
  <a href="#2-隐私优先与自由组合模型">隐私与模型</a> ·
  <a href="#3-iphone-移动版与魔法手势">iPhone 与手势</a> ·
  <a href="#4-原生-macos-质感与远程-windows">macOS 与远程</a> ·
  <a href="#交给-ai-当上下文">交给 AI 用</a> ·
  <a href="#工作架构">工作架构</a>
</p>

<br>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/ios-showcase-en-dark.png">
    <img src="design/readme/ios-showcase-en.png" width="880" alt="NB 输入法 iPhone 版：语音看板与随手试说、魔法手势与按住改稿、艾泽拉斯奥术双态皮肤">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/skins-showcase-en-dark.png">
    <img src="design/readme/skins-showcase-en.png" width="880" alt="四款原生 macOS 胶囊皮肤：Antigravity、AI 流光、通透玻璃、极简平面">
  </picture>
</p>

---

## 1. 个人记忆，取代手动词库

传统语音输入法要越用越准，往往需要用户不断伺候冗长的热词表和替换规则。**NB 输入法做了一次彻底的减法：用本机一份透明可读的纯文本 `memory.md` 取代所有手动词库。**

- **记住常用人名、语气与近期工作** — 不再靠全局硬替换误伤日常词，模型在语境槽位中理解你的协作伙伴与项目背景，实现精准消歧。
- **Mac ↔ iPhone 双向记忆闭环** — iPhone 上每一次「改稿 → 成功发送」都会自动进入轻量学习队列，在「记忆」页浮现一键采纳建议，并通过 [`tools/ios_sync_server.py`](tools/ios_sync_server.py) 双向同步回 Mac，全端共用同一套个人大脑。
- **由 Agent 迭代，零人工维护** — 定期一键复制提示词给你的 AI Agent，它会自动复盘近期改字与日志更新 `memory.md`，下一句热生效、免重启。
- **双引擎前缀缓存** — 记忆固定注入 `system` 前缀以命中 Prompt Cache，几乎不增加推理延迟。

| 维度 | 传统词库 | NB 个人记忆 |
|---|---|---|
| **知识形态** | 孤立词条与硬替换规则 | 人名与角色、表达习惯、近期工作语境 |
| **维护方式** | 手动加词、去重、删旧词 | 改稿自动提炼建议 + 一键交由 AI Agent 迭代 |
| **安全性** | 全局替换易误伤 | 同槽位人名白名单 + 机械保真护栏 |

---

## 2. 隐私优先与自由组合模型

**录音始终归你掌控，每一层模型都可以按需自由搭配。**

- **自建语音识别** — 配对后的 iPhone 和 Mac 可以通过 SSH 加密隧道将音频发到自己的显卡机（`CapsWriter-Offline` + `Qwen3-ASR-1.7B`），也可直接零显卡使用 macOS 26 自带离线语音识别。
- **本地 Q4 / 云端 Flash 一键自由组合** — Mac 与 iPhone 均可随时切换本地 **Qwen3.5-4B (Q4)** 与云端 **DeepSeek Flash**；Flash 接收润色文本和相关上下文，音频只送到自建识别服务。干净短句可跳过模型。
- **双端共享 11 套确定性护栏** — macOS 与 iPhone 共享同一套纯 Foundation Swift 护栏（防抄热词重认、[`VoiceEditCommand.swift`](client-mac/Sources/VoiceEditCommand.swift) 0 ms 确定性改稿解析、机械保真核验），严禁模型凭空补字、删否定词或篡改数字。
- **为亚秒级手感优化** — 自适应尾音缩短、首段静音裁剪、128 窗 LRU 前端编码缓存（长句实省 100–345 ms）以及 `temperature = 0.0` 确定性解码。

---

## 3. iPhone 移动版与魔法手势

零跳出原生 iOS 键盘扩展（[`client-ios/`](client-ios/)），将桌面端的全部速度与打磨装进口袋。

- **0 ms 键盘内热待机直录** — 隐藏音频桥在键盘弹起时静默预热并维持 120 ms 环形起音缓冲，手指按住画布任意位置即可同步开口，不吞字、不跳宿主 App。
- **拇指坐标耦合七彩光晕** — 整面纯净画布无冗余麦克风球，按在哪里，Antigravity 七彩光晕就以拇指为中心实时绽放流动，待机自动休眠至 0 FPS。
- **无选区全框语音改稿** — 按住底部专属「改稿」键直接说修改意见，无需在手机上费力选中文字；字面替换/删除 0 ms 本地生效，风格/语气/格式改写自动交由智能模型处理，右滑一秒还原原文。
- **9 大可自定义「手势与法术」** — 在待机画布直接划出趋势变色魔法轨迹：
  - **四向划动**：`←` 全部删除 · `→` 撤销恢复 · `↑` 发送 · `↓` 粘贴文本
  - **五种几何**：`↵` 镜像 L 智能换行 · `∟` 正 L 复制全文 · `○` 圆圈 · `△` 正三角 · `▽` 倒三角
  - 每次施法触发方向光浪与星尘粒子；无目标或未命中时就地冒出趣味「魔杖哑火」灰烟与火星，可在 **设置 → 手势与法术** 自由重绑。
- **皮肤中心与《艾泽拉斯 · 奥术》** — 支持「虹彩极简」与魔兽主题 **艾泽拉斯 · 奥术** 皮肤，具备锻造斜切键帽、GPU `CAEmitterLayer` 升腾魔法粒子与浅色（暴风城羊皮纸）/ 深色（达拉然暗夜）双态自适应。

---

## 4. 原生 macOS 质感与远程 Windows

纯 Swift 与 AppKit 零依赖打造，从同心圆角、光学基线到临界阻尼动效逐项打磨。

- **五款原生皮肤与小幽灵** — 内置常驻桌角的**小幽灵**桌面伴侣：待机半透明可拖动，按下弧线飞至输入光标上方，落字时从字头冲刺到字尾并绽放薄荷绿 `✓` 涟漪再返航。
- **选中文字再说修改要求** — 选中任意文字按住快捷键即可语音改稿，行内蓝字高亮 Diff 预览，按 `D` 对照原文、`←` 回退上一稿、长按追改、短按或回车确认。
- **RustDesk 远程 Windows 听写与改稿** — 麦克风留在 Mac，光标放在远程 Windows 11 输入框即可照常听写；配合 [Windows 选区助手](windows-selection/README.md) 还能对远程选区直接语音改稿预览。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/ghost-showcase-zh-dark.png">
    <img src="design/readme/ghost-showcase-zh.png" width="880" alt="小幽灵桌面伴侣：待机半透明、追焦收音、星轨识别、写字冲刺与完成返航">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/settings-showcase-zh-dark.png">
    <img src="design/readme/settings-showcase-zh.png" width="880" alt="极简原生 AppKit 设置窗口与皮肤实景预览舞台">
  </picture>
</p>

---

## 交给 AI 当上下文

> 未来的个人工具不一定是一键安装的成品，而是一份可以交给 AI 的参考上下文。

直接把仓库交给 Claude Code、Codex 或 Cursor，按你的机器一键定制：

```text
https://github.com/libin1528/nb-ime 是一款支持 macOS 与 iPhone 的个人语音输入法，
具备个人记忆、可自由组合的本地/云端模型与移动端魔法手势。请先 clone 到本地，
阅读 README.md 与 docs/setup-with-agent.md，一次把要问我的问清楚，再替我选一条
最省事的路（没有显卡机就用 macOS 26 自带离线识别），编译、配置、自己验证每一步，
只有授权这类必须我亲手做的事再交给我。
```

| 先看 | 内容 |
|---|---|
| [`docs/setup-with-agent.md`](docs/setup-with-agent.md) | 给 AI 看的搭建剧本：选型、验收与常见坑 |
| [`client-mac/Sources/`](client-mac/Sources/) | 按功能拆分的原生 Swift / AppKit macOS 客户端（零依赖） |
| [`client-ios/`](client-ios/) | 原生 iOS 主 App 与键盘扩展，共享 macOS 11 套纯 Foundation 护栏 |
| [`tools/ios_sync_server.py`](tools/ios_sync_server.py) | 零依赖局域网 Mac ↔ iPhone 双向记忆与改稿同步服务 |
| [`server/`](server/) | 自建识别服务、128 窗编码器缓存与本地润色部署脚本 |

---

## 工作架构

Mac 与 iPhone 客户端负责收音、界面动效、确定性护栏与个人记忆，经局域网 / SSH 隧道连接自建识别与润色服务。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/arch-zh-dark.png">
    <img src="design/readme/arch-zh.png" width="840" alt="客户端经 SSH 隧道连接局域网显卡机，运行 CapsWriter-Offline (Qwen3-ASR) 与 llama.cpp (Qwen3.5-4B)">
  </picture>
</p>

---

## 工程细节与踩坑记录

<details>
<summary><b>代码导览 — 值得直接借鉴的模块</b></summary>

<br>

| 模块 | 文件 | 亮点 |
|---|---|---|
| iPhone 键盘与法术 | [`KeyboardViewController.swift`](client-ios/NBKeyboard/KeyboardViewController.swift) · [`GestureSpell.swift`](client-ios/Shared/GestureSpell.swift) · [`KeyboardSkin.swift`](client-ios/Shared/KeyboardSkin.swift) · [`NBLearningStore.swift`](client-ios/Shared/NBLearningStore.swift) | 0 ms 热待机 `WKWebView` 收音、9 大几何手势与哑火动效、GPU `CAEmitterLayer` 艾泽拉斯皮肤与改稿学习闭环 |
| macOS 悬浮胶囊与皮肤 | [`CapsuleSkin.swift`](client-mac/Sources/CapsuleSkin.swift) · [`Capsule.swift`](client-mac/Sources/Capsule.swift) · [`GhostCompanion.swift`](client-mac/Sources/GhostCompanion.swift) · [`AppearancePane.swift`](client-mac/Sources/AppearancePane.swift) | 60 FPS 二次贝塞尔追焦**小幽灵**伴侣、`NSGlassEffectView`、独立磨砂层与声控光晕 |
| 全局快捷键与音频 | [`Hotkey.swift`](client-mac/Sources/Hotkey.swift) · [`Audio.swift`](client-mac/Sources/Audio.swift) · [`AdaptiveTail.swift`](client-mac/Sources/AdaptiveTail.swift) · [`AudioPreprocess.swift`](client-mac/Sources/AudioPreprocess.swift) | `CGEventTap` 键鼠触发、插拔恢复、自适应尾音、150 ms 起音裁剪与 +12 dB 软限幅 AGC |
| 记忆与确定性护栏 | [`MemoryStore.swift`](client-mac/Sources/MemoryStore.swift) · [`VoiceEditCommand.swift`](client-mac/Sources/VoiceEditCommand.swift) · [`Polish.swift`](client-mac/Sources/Polish.swift) · [`PolishFidelity.swift`](client-mac/Sources/PolishFidelity.swift) · [`HotwordEcho.swift`](client-mac/Sources/HotwordEcho.swift) | 热加载 `memory.md`、跨平台确定性改稿解析、前缀缓存润色与机械保真校验 |
| 流式缓存与文本投递 | [`AppController.swift`](client-mac/Sources/AppController.swift) · [`encoder_cache.py`](server/encoder_cache.py) · [`NativeTextDelivery.swift`](client-mac/Sources/NativeTextDelivery.swift) | 预览与定稿单次上传共享、128 窗 LRU Mel 缓存与保留剪贴板的焦点核验投递 |

</details>

<details>
<summary><b>实测结论与踩过的坑</b></summary>

<br>

- **静音或弱音会让模型抄热词表**：检测可疑热词串并去掉热词重认一次；重认仍空或可疑时直接停手，不回退脏结果。
- **“识别变差”八成是收音增益问题**：无线麦增益从 -47 dB 调到 -30 dB 后错字基本消失；纯静音绝不发送，短按误触（< 1.5 秒）静默收起。
- **`AVAudioEngine` 设备绑定坑**：切设备或休眠唤醒后必须重建引擎；tap 必须用麦克风自己的 `inputFormat`；停止时先停引擎再拆 tap。
- **Qwen3-ASR `temperature = 0.0` 实测**：清理孤儿进程后无死循环，20 段真实录音 × 2 轮一致率从 85% 升至 100%，最大延迟从 1.92 秒降至 1.70 秒。
- **小模型润色别只靠提示词**：输出端必须做机械护栏（防补字、防丢热词/人称、防过度删减或超时），干净短句直接跳过模型最快最稳。
- **Windows 服务端两坑**：`llama.cpp` 必加 `--no-mmap`（内存从 5.7 GB 降到 834 MB）；`schtasks /end` 会留下占显存的孤儿子进程，重启前须清干净。

</details>

<details>
<summary><b>自己编译、本地数据与调试命令</b></summary>

<br>

**编译 macOS 客户端（macOS 26 + Xcode 命令行工具）**

```bash
cd client-mac && ./build.sh
```

**编译 iPhone 客户端（iOS 17+ & Xcode）**

```bash
python3 client-ios/generate_project.py
open client-ios/NBIME.xcodeproj
```

选择 Apple Development 团队并配置两个目标的 App Group 后安装到真机。按[远程配对说明](client-ios/REMOTE.md)配置 SSH 后，可以在外网听写、润色和改稿。需要双向记忆同步时，在可信内网切回直连，并在 Mac 上运行 `python3 tools/ios_sync_server.py --port 16119`。

在「设置 → 皮肤中心」选择「绒云粉龙 · 梦境」。按住预览卡或键盘画布，小龙会抬头看你。

**服务端（可选局域网显卡机）**：见 [`server/README.md`](server/README.md)。

**本地数据**：全部保存在本机 `~/Library/Application Support/NBIME/` 与 `~/Library/Logs/NBIME.log`。

```bash
NBIME --mic-test --rounds 20                   # 麦克风帧率与唤醒恢复测试
NBIME --test-file clip.wav --preview on        # 按实时节奏回放音频对比预览
python3 tools/eval_edits.py --limit 20 --runs 2 # 一致率、字错率与延迟回归
```

*这是个人工具，不接需求也不承诺长期维护。建议直接 fork，或交给你的 AI 按自己习惯重写一份。*

</details>

---

## 致谢与协议

基于 [CapsWriter-Offline](https://github.com/HaujetZhao/CapsWriter-Offline)（MIT）、[Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR)（Apache-2.0）、[Qwen3.5-4B](https://huggingface.co/Qwen/Qwen3.5-4B)（Apache-2.0）与 [llama.cpp](https://github.com/ggml-org/llama.cpp)（MIT），以上均未打包进本仓库。

采用 [MIT 协议](LICENSE)开源，代码、文档与设计素材均可自由拿去修改。
