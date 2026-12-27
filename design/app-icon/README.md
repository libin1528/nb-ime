# NB 输入法图标

[四段音波母稿](nb-wave.svg)采用 1024 × 1024 满幅白底。两侧长音波与中间逐级下降的两段短音波组成 N。图标沿用键盘 AI 键的紫色 `#6B5CE0`，明暗两层共用同一组轮廓。

四段的原始宽度依次为 116、80、80、116，间距均为 20。整组以 (440, 512) 为中心等比放大到 1.34 倍，居中放置在画布上。

## 更新应用资源

在 Mac 上从仓库根目录运行以下命令。只生成图标，不安装应用。

```sh
cd client-mac
mkdir -p build
swiftc -O IconTool/main.swift -o build/make_icon
build/make_icon --all
```

- Mac 的 [AppIcon.icns](../../client-mac/AppIcon.icns) 包含 16、32、128、256、512 点的标准和 Retina 图。图标本体宽度占画布的 824/1024，圆角和投影由生成器绘制。
- iPhone 的 [AppIcon.png](../../client-ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png) 使用满幅不透明 RGB 图。生成项目时如果缺图，脚本会从 [同源备份](NB-Wave-iOS.png) 恢复。
- 三份 README 共用 Mac 展示图。省略 `--all` 时只生成 Mac 图标包。

## Mac 菜单栏

[Glyph.swift](../../client-mac/Sources/Glyph.swift) 在 26 × 15 点内单独绘制，去除底色并加大笔画间隙。[MenuBar.swift](../../client-mac/Sources/MenuBar.swift) 负责状态选择和辅助功能说明。

| 状态 | 图形 | 减少动态效果 |
| --- | --- | --- |
| 就绪 | 四段单色音波居中显示 | 不变 |
| 听写 | 浅色栏用黑色音波，深色栏用白色音波。中间两段随音量变化，仅右侧常亮圆点用红色 | 音波静止，保留红点 |
| 处理文字 | 四列依次提亮 | 中间两段收成浅色圆点 |
| 暂停 | 左侧淡化，右侧双竖线 | 不变 |
| 断连 | 左侧淡化，右侧短横 | 不变 |
| 缺少权限 | 左侧淡化，右侧感叹号。悬停或打开菜单查看具体权限 | 不变 |

听写及收尾时优先显示红点，连接中断也保留听写提示。结束后先显示暂停、权限或断连提示，再显示文字处理和就绪状态。
