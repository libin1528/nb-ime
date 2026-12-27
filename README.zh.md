<p align="center">
  <img src="design/readme/app-icon.png" width="96" alt="NB 输入法图标">
</p>

<h1 align="center">NB 输入法</h1>

<p align="center">
  <b>按住说话，松开落字；双击或按 ✦ AI，直接出手。</b><br>
  隐私优先的原生 <b>macOS &amp; iPhone</b> 语音输入法与轻量化 AI Agent——双端统一「光影琴谱」默认质感、越用越懂你的个人记忆、自然语言输入习惯，以及指尖施法般的移动端手势体验。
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
  <a href="#1--ai-模式输出优先的轻量化-agent">✦ AI 模式</a> ·
  <a href="#2-个人记忆与自然语言输入习惯">记忆与习惯</a> ·
  <a href="#3-隐私优先与统一模型接口">隐私与模型</a> ·
  <a href="#4-iphone-移动版光影琴谱与魔法手势">iPhone 版</a> ·
  <a href="#5-原生-macos-质感与远程-windows">macOS 与远程</a> ·
  <a href="#交给-ai-当上下文">交给 AI 用</a> ·
  <a href="#工作架构">工作架构</a>
</p>

<br>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/ios-showcase-en-dark.png">
    <img src="design/readme/ios-showcase-en.png" width="880" alt="NB 输入法 iPhone 版：语音看板与随手试说、魔法手势与 ✦ AI 模式、多套自适应皮肤">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/skins-showcase-en-dark.png">
    <img src="design/readme/skins-showcase-en.png" width="880" alt="原生 macOS 胶囊皮肤与光影琴谱、小幽灵伴侣">
  </picture>
</p>

---

## 1. ✦ AI 模式：输出优先的轻量化 Agent

「改稿」全面升级为 **✦ AI**——不做臃肿的聊天窗口，而是专为输入法打造的**输出优先轻量化 Agent**，**macOS 与 iPhone 共享同一套产品逻辑、提示词协议与视觉语言**。

- **按上下文自动切换形态** —
  - **输入框为空 / 未选中文字**：iPhone 按住 `✦ AI`、Mac **双击长按**快捷键即可直接提问、起草内容或下达指令，结果直接落入输入框，配合极简无边框状态条即时反馈。
  - **已有文本 / 选中文字**：自动把当前文本作为上下文进行改写、精简、翻译或生成多候选版本（Mac 支持 `D` 对照 Diff、`1–5` 选候选、`←` 回退、长按追改；iPhone 支持全框无选区改写与右滑一键撤回）。
- **边改字，边沉淀记忆与习惯** — 说一句*「把我老婆名字改成玲并记住」*或*「以后记账都按输入框这个格式」*，AI 会在同一轮请求中**并行修正当前文本**并**提炼个人记忆、热词或输入习惯**，内置同音字拆字辅助，减少语音记错字的尴尬。
- **诚实的工具边界，拒绝幻觉** — 通过显式 `available_tools` 工具清单约束模型：遇到需要实时汇率、定闹钟、联网搜索等当前未接入工具的需求时，绝不编造答案，而是如实说明并自动记录到按频次统计的**缺工具日志**（`missing_tools.json`），持续指导后续工具接入。
- **双端统一的视觉暗号** — 普通语音听写呈现**暖阳落日金**琴弦，进入 `✦ AI` 或选区改写即平滑切为**雪青蓝 + 四角星**，一眼区分说话与施令。

---

## 2. 个人记忆与自然语言输入习惯

传统语音输入法要越用越准，往往需要手动维护冗长的词库和僵硬规则。**NB 输入法用本机一份纯文本 `memory.md` + 自然语言「输入习惯」彻底取代传统词库。**

- **记住人名、语气与近期工作** — 模型在语境槽位中理解你的协作伙伴与项目背景，实现精准消歧，不误伤日常词。
- **自然语言「输入习惯」（场景规则）** — 告别一堆复杂表单：在键盘里按 `✦ AI` 直接口述，或在 App 内按住说话即可创建和修改习惯策略（例如记账格式、会议纪要模板、中英混排规范）。普通听写先走 **0 ms 本地关键词预筛**，不命中零开销，命中则自动按你的规范排版输出。
- **Mac ↔ iPhone 双向记忆闭环** — iPhone 确认后的改稿与 AI 记忆建议会沉淀至「记忆」页，并可通过 [`tools/ios_sync_server.py`](tools/ios_sync_server.py) 与 Mac 双向同步，双端共用同一套个人大脑。
- **双引擎前缀缓存** — `memory.md` 固定注入 `system` 前缀以命中 Prompt Cache，几乎不增加推理延迟。

| 维度 | 传统词库 | NB 个人记忆与输入习惯 |
|---|---|---|
| **知识形态** | 孤立词条与硬替换规则 | 人名与角色、表达习惯、近期工作语境、场景格式规范 |
| **维护方式** | 手动加词、去重、删旧词 | AI 并行提炼 + 按住说话自然语言编辑 |
| **安全性** | 全局替换易误伤 | 同槽位人名白名单 + 机械保真护栏 |

---

## 3. 隐私优先与统一模型接口

**录音始终归你掌控，本地与云端模型统一调度。**

- **自建语音识别与 Voice V2 传输** — 配对后的 iPhone 与 Mac 可通过 SSH 加密隧道或 **Voice V2（WSS + Opus 断线续传）**将音频发到自己的显卡机（`CapsWriter-Offline` + `Qwen3-ASR-1.7B`），也可零显卡直接使用 macOS 26 自带离线语音识别。
- **润色与 ✦ AI 统一云端配置** — 云端润色与 `✦ AI` 全面统一到同一套通用模型接口：默认内置最新 **DeepSeek V4 Flash**（`deepseek-flash`），也支持任意 **OpenAI 兼容 API**，并可与本地 **Qwen3.5-4B (Q4)** 一键自由搭配。音频只走自建服务，干净短句可跳过模型直出。
- **双端共享确定性护栏** — macOS 与 iPhone 共享同一套纯 Foundation Swift 护栏（防抄热词重认、[`VoiceEditCommand.swift`](client-mac/Sources/VoiceEditCommand.swift) 0 ms 字面改稿解析、机械保真校验），严禁模型凭空补字、删否定词或篡改数字。
- **亚秒级响应打磨** — 自适应尾音缩短、首段静音裁剪、128 窗 LRU 前端编码缓存（长句实省 100–345 ms）与 `temperature = 0.0` 确定性解码。

---

## 4. iPhone 移动版：光影琴谱与魔法手势

零跳出原生 iOS 键盘扩展（[`client-ios/`](client-ios/)），围绕移动端直觉与空气感全面精修。

- **「光影琴谱」默认皮肤** — 120 Hz 三弦物理琴谱，移除待机常亮光晕与冗余边框，扩大至 46 pt 舒适按键区；语音听写为落日金琴弦，`✦ AI` 切为雪青蓝琴弦，顶部无边框状态条零跳动反馈。
- **0 ms 键盘内热待机直录** — 隐藏音频桥在键盘弹起时静默预热并维持 120 ms 环形起音缓冲，手指按住画布任意位置即可同步开口，不吞字、不跳宿主 App。
- **内置 Rime 补充键盘** — 不方便开口时，一键切入等高内置 26 键拼音、九宫格或英文键盘，切回语音零高度跳变。
- **可自定义「手势与法术」** — 在待机画布直接划出趋势变色魔法轨迹：
  - **四向划动**：`←` 全部删除 · `→` 撤销恢复 · `↑` 发送 · `↓` 粘贴文本
  - **五种几何**：`↵` 镜像 L 智能换行 · `∟` 正 L 复制全文 · `○` 圆圈 · `△` 正三角 · `▽` 倒三角（支持在 **设置 → 手势与法术** 重绑自定义文本等动作）。
- **皮肤中心** — 支持 **光影琴谱**、**艾泽拉斯 · 奥术**（锻造斜切键帽 + GPU 升腾魔法粒子）与 **绒云粉龙 · 梦境**，全套适配浅色 / 深色模式。

---

## 5. 原生 macOS 质感与远程 Windows

纯 Swift 与 AppKit 零依赖打造，从同心圆角、光学基线到 120 Hz 物理琴弦动效逐项打磨。

- **一快捷键，双模式切换** — 单击长按进入语音听写（选中文字时自动切为 AI 选区改写）；0.45 秒内**双击长按**随时直达 `✦ AI` 模式；连续三次短按一键重输上一句。
- **「光影琴谱」、小幽灵与经典皮肤** — 默认启用与 iPhone 同源的**光影琴谱**悬浮胶囊（落日金语音 / 雪青蓝 + 四角星 AI），同时保留常驻桌角的**小幽灵**桌面伴侣、**Antigravity**、**AI 流光**、**通透玻璃**与**极简平面**。
- **统一雪青蓝选区改写预览** — 选中任意文字按住快捷键说出修改要求，雪青蓝磨砂浮窗内嵌 60 fps 迷你琴谱实时预览 Diff，按 `D` 对照原文、`1–5` 选候选、`←` 回退上一稿、长按追改、短按或回车确认。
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
https://github.com/libin1528/nb-ime 是一款支持 macOS 与 iPhone 的个人语音输入法与轻量化 AI Agent，
具备个人记忆、自然语言输入习惯、统一本地/云端模型与移动端魔法手势。请先 clone 到本地，
阅读 README.md 与 docs/setup-with-agent.md，一次把要问我的问清楚，再替我选一条
最省事的路（没有显卡机就用 macOS 26 自带离线识别），编译、配置、自己验证每一步，
只有授权这类必须我亲手做的事再交给我。
```

| 先看 | 内容 |
|---|---|
| [`docs/setup-with-agent.md`](docs/setup-with-agent.md) | 给 AI 看的搭建剧本：选型、验收与常见坑 |
| [`client-mac/Sources/`](client-mac/Sources/) | 按功能拆分的原生 Swift / AppKit macOS 客户端（零依赖） |
| [`client-ios/`](client-ios/) | 原生 iOS 主 App 与键盘扩展，与 Mac 共享纯 Foundation AI 核心与护栏 |
| [`tools/ios_sync_server.py`](tools/ios_sync_server.py) | 零依赖局域网 Mac ↔ iPhone 双向记忆与改稿同步服务 |
| [`server/`](server/) | 自建识别服务、Voice V2 网关、128 窗编码器缓存与模型代理脚本 |

---

## 工作架构

Mac 与 iPhone 客户端负责收音、光影琴谱 / 键盘动效、确定性护栏、个人记忆与轻量化 AI Agent 协议，经局域网 / SSH 隧道或 Voice V2 连接自建识别与本地/云端模型服务。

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
| 跨端统一 AI Agent 核心 | [`NBAICore.swift`](client-mac/Sources/NBAICore.swift) · [`AIAssistant.swift`](client-mac/Sources/AIAssistant.swift) · [`NBAISystem.swift`](client-ios/Shared/NBAISystem.swift) · [`CustomLLM.swift`](client-mac/Sources/CustomLLM.swift) | 输出优先提示词与复合 JSON 协议（`candidates` + `proposal` + `missing_tool`）、同音字拆字辅助、0 ms 场景规则预筛、防幻觉缺工具日志与统一 OpenAI 兼容 / DeepSeek V4 Flash 调度 |
| iPhone 键盘、AI 与补充打字 | [`KeyboardViewController.swift`](client-ios/Keyboard/KeyboardViewController.swift) · [`NBAIPanelView.swift`](client-ios/Keyboard/NBAIPanelView.swift) · [`NBHabitStrategyView.swift`](client-ios/App/NBHabitStrategyView.swift) · [`NBTypingKeyboardView.swift`](client-ios/Keyboard/NBTypingKeyboardView.swift) · [`GestureSpell.swift`](client-ios/Shared/GestureSpell.swift) | 0 ms 热待机 `WKWebView` 收音、光影琴谱画布、顶部无边框 AI 状态条、按住说话习惯编辑器、等高 Rime 26 键/九宫格键盘与 9+ 魔法手势 |
| macOS 悬浮胶囊、皮肤与选区 | [`VoiceStaff.swift`](client-mac/Sources/VoiceStaff.swift) · [`CapsuleSkin.swift`](client-mac/Sources/CapsuleSkin.swift) · [`Capsule.swift`](client-mac/Sources/Capsule.swift) · [`SelectionPreview.swift`](client-mac/Sources/SelectionPreview.swift) · [`SelectionSession.swift`](client-mac/Sources/SelectionSession.swift) · [`GhostCompanion.swift`](client-mac/Sources/GhostCompanion.swift) | 120 Hz 三弦物理**光影琴谱**默认皮肤（落日金语音 / 雪青蓝 AI）、统一雪青蓝选区 Diff 与多候选浮窗、60 FPS 二次贝塞尔追焦**小幽灵**伴侣与 `NSGlassEffectView` |
| 全局快捷键与音频 | [`Hotkey.swift`](client-mac/Sources/Hotkey.swift) · [`ShortTapRepeat.swift`](client-mac/Sources/ShortTapRepeat.swift) · [`Audio.swift`](client-mac/Sources/Audio.swift) · [`AdaptiveTail.swift`](client-mac/Sources/AdaptiveTail.swift) · [`AudioPreprocess.swift`](client-mac/Sources/AudioPreprocess.swift) | 单击长按听写、双击长按直达 AI 模式、三短按重输、`CGEventTap` 键鼠触发、插拔恢复与 +12 dB 软限幅 AGC |
| 记忆与确定性护栏 | [`MemoryStore.swift`](client-mac/Sources/MemoryStore.swift) · [`VoiceEditCommand.swift`](client-mac/Sources/VoiceEditCommand.swift) · [`Polish.swift`](client-mac/Sources/Polish.swift) · [`PolishFidelity.swift`](client-mac/Sources/PolishFidelity.swift) · [`HotwordEcho.swift`](client-mac/Sources/HotwordEcho.swift) | 热加载 `memory.md`、跨平台确定性改稿解析、前缀缓存润色、同槽位人名白名单与机械保真校验 |
| 流式缓存、Voice V2 与投递 | [`AppController.swift`](client-mac/Sources/AppController.swift) · [`NBVoiceGateway.swift`](client-ios/Shared/NBVoiceGateway.swift) · [`gateway.py`](server/voice_v2/gateway.py) · [`encoder_cache.py`](server/encoder_cache.py) · [`NativeTextDelivery.swift`](client-mac/Sources/NativeTextDelivery.swift) | Voice V2 WSS + Opus 断线续传、预览与定稿单次上传共享、128 窗 LRU Mel 缓存与保留剪贴板的焦点核验投递 |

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

选择 Apple Development 团队并配置两个目标的 App Group 后安装到真机。按[远程配对说明](client-ios/REMOTE.md)配置 SSH 后，可以在外网听写、润色与使用 `✦ AI` 模式。需要双向记忆同步时，在可信内网切回直连，并在 Mac 上运行 `python3 tools/ios_sync_server.py --port 16119`。

**服务端（可选局域网显卡机）**：见 [`server/README.md`](server/README.md)。

**本地数据**：全部保存在本机 `~/Library/Application Support/NBIME/`（含 `memory.md`、`config.json`、`missing_tools.json` 等）与 `~/Library/Logs/NBIME.log`。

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
