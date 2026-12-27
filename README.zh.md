<p align="center"><img src="design/readme/app-icon.png" alt="" width="60"></p>

<h1 align="center">NB 输入法</h1>

<p align="center">
  <strong>为 Mac 和 iPhone 打造的开源语音输入法。</strong><br>
  用自己的设备运行语音识别，在输入框里直接说出改写和翻译要求。
</p>

<p align="center"><a href="docs/guide.md#first-dictation"><strong>从源码搭建</strong></a> · <a href="docs/guide.md#code-map">源码导览</a></p>

## 架构与隐私

自己部署语音识别服务和网关，录音就留在自己掌控的设备上。远程听写支持 SSH 隧道，也可以用 Voice V2 通过加密的 WebSocket 传输 Opus 音频。

<p align="center">
  <picture>
    <source media="(max-width: 640px) and (prefers-color-scheme: dark)" srcset="design/readme/architecture-mobile-dark.png">
    <source media="(max-width: 640px)" srcset="design/readme/architecture-mobile.png">
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/architecture-dark.png">
    <img src="design/readme/architecture.png" width="820" alt="Swift 客户端把音频和热词发给自托管的 Qwen3-ASR，收到转写结果后可以直接上屏，也可将文字和上下文交给本地模型或云端接口处理。">
  </picture>
</p>

转写结果回到设备后，可以直接上屏，也可以交给文字模型。Mac 上，润色和 AI 改写都能用自托管模型。iPhone 上，本地润色与 ✦ AI 需要分别设置。

使用云端模型时，请求可能包含正文、个人记忆和剪贴板片段。 [查看数据流向与源码](docs/guide.md#where-your-data-goes)

## 说一句，改好眼前的文字

在 Mac 上，选中文字后按住快捷键。在 iPhone 上，保留输入框里的草稿，按住 **✦ AI**。

> 「改成一句友好的邀请，用西班牙语。」

<p align="center">
  <picture>
    <source media="(max-width: 640px) and (prefers-color-scheme: dark)" srcset="design/readme/edit-mobile-dark.png">
    <source media="(max-width: 640px)" srcset="design/readme/edit-mobile.png">
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/edit-dark.png">
    <img src="design/readme/edit.png" width="820" alt="Mac 改写示例。暖金色听写得到 Coffee at ten.，雪青色 AI 将它改写为 ¿Tomamos un café a las diez?">
  </picture>
</p>

还可以让 NB 根据剪贴板里的消息起草回复，或记住你写会议纪要的格式。 [AI 工具与后续计划](docs/guide.md#ai-tools)

## 把输入法变成你喜欢的样子

在 iPhone 上，可以把画圈设成插入签名，再给键盘换上小鱼人。你一开口，它就歪着头听。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="design/readme/murloc-dark.png">
    <img src="design/readme/murloc.png" width="292" alt="iPhone 小鱼人键盘。听写时，毛绒小鱼人歪头举手，侧耳听你说。">
  </picture>
</p>

---

<p align="center"><a href="README.md">English</a> · <b>简体中文</b> · <a href="README.ja.md">日本語</a> · <a href="LICENSE">MIT 许可证</a><br><sub>应用界面使用中文，示意图采用英文标注。</sub></p>
